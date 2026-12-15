import 'dart:convert';

import 'error_type.dart';
import 'queue_store_contract.dart';

/// A record identity and its revision. Acknowledgement must use both values.
class QueueRecord {
  QueueRecord({
    required this.id,
    required this.version,
    required this.report,
    this.lease,
  });

  final String id;
  final int version;
  final Map<String, dynamic> report;
  final QueueLease? lease;
}

/// A bounded claim on the specific revision sent by one reporter.
class QueueLease {
  const QueueLease({
    required this.nonce,
    required this.version,
    required this.expiresAt,
  });

  final String nonce;
  final int version;
  final DateTime expiresAt;
}

class _Claim {
  _Claim(this.recordId, this.lease, this.identity);

  final String recordId;
  final QueueLease lease;
  final Map<String, dynamic> identity;
}

/// Queue operations against a storage backend with atomic transactions.
///
/// This class does not authenticate users or deliver reports. Its caller must
/// freeze the owner before asynchronous work, and retry failed writes with the
/// *same* operation ID. The last 600 IDs are retained as a bounded idempotency
/// window; retrying an older evicted ID is not guaranteed to be idempotent.
class AtomicErrorQueue {
  AtomicErrorQueue(this._store);

  final QueueStore _store;
  static const int capacity = 300;
  static const int operationHistoryLimit = 600;
  static const Duration maximumLeaseDuration = Duration(minutes: 2);

  /// Migrate once in a single transaction. The caller must not delete legacy
  /// data: opaque rows are counted here but are retained only in legacy storage.
  /// If there are already over 300 opaque rows, preserving them necessarily
  /// exceeds the nominal capacity and leaves no room for parsed records.
  Future<void> initialize(List<String> legacyRows) async {
    final snapshot = List<String>.of(legacyRows);
    await _store.transact((raw) {
      if (raw != null) {
        _State.parse(raw); // Reject corruption; never overwrite unknown data.
        return raw;
      }
      final state = _State.empty();
      for (var index = 0; index < snapshot.length; index++) {
        Map<String, dynamic>? report;
        try {
          final decoded = jsonDecode(snapshot[index]);
          if (decoded is Map<String, dynamic>) {
            report = _sanitizeReport(decoded);
          }
        } catch (_) {
          // Leave malformed data exclusively in the legacy store.
        }
        if (report == null) {
          state.opaqueLegacyCount++;
        } else {
          state.addOrMerge(report, 'legacy:$index');
        }
      }
      state.enforceCapacity();
      return state.encode();
    });
  }

  /// Add a report with a caller-generated unique ID shared across retries.
  /// At capacity only unclaimed records are eviction candidates: lowest
  /// severity first, then oldest. This includes the incoming report; if all
  /// 300 existing records are claimed, the incoming report is discarded.
  /// Claims remain protected until released, acknowledged or expired through
  /// a subsequent claim attempt. No secrets or raw error payloads are copied.
  Future<void> add(String operationId, Map<String, dynamic> safeReport) async {
    if (!_isSafeLabel(operationId)) {
      throw ArgumentError('Invalid queue operation ID');
    }
    final report = _sanitizeReport(safeReport);
    if (report == null) throw ArgumentError('Invalid queue report');
    await _store.transact((raw) {
      final state = _State.require(raw);
      if (state.operations.contains(operationId) ||
          state.records.any((record) => record.id == 'new:$operationId')) {
        return state.encode();
      }
      state.addOrMerge(report, 'new:$operationId');
      state.operations.add(operationId);
      if (state.operations.length > operationHistoryLimit) {
        state.operations
            .removeRange(0, state.operations.length - operationHistoryLimit);
      }
      state.enforceCapacity();
      return state.encode();
    });
  }

  Future<List<QueueRecord>> read() async {
    final state = _State.require(await _store.read());
    return List<QueueRecord>.unmodifiable(state.records);
  }

  /// Atomically claims a revision for one authenticated owner. The nonce must
  /// be independently generated for each attempt and never contain a token.
  /// A lease is deliberately bounded so a crashed reporter cannot strand it.
  Future<QueueRecord?> tryClaim({
    required String id,
    required int version,
    required String ownerId,
    required String nonce,
    required DateTime now,
    Duration leaseDuration = const Duration(seconds: 30),
  }) async {
    if (!_isSafeLabel(ownerId) ||
        !_isSafeLabel(nonce) ||
        leaseDuration <= Duration.zero ||
        leaseDuration > maximumLeaseDuration) {
      throw ArgumentError('Invalid queue claim');
    }
    final instant = now.toUtc();
    QueueRecord? claimed;
    await _store.transact((raw) {
      final state = _State.require(raw);
      state.expireClaims(instant);
      final index = state.records.indexWhere((record) => record.id == id);
      if (index < 0) return state.encode();
      final record = state.records[index];
      if (record.version != version || record.report['userId'] != ownerId) {
        return state.encode();
      }
      if (state.claims.length >= capacity ||
          state.claims.any(
              (claim) => _sameRepeatedError(claim.identity, record.report))) {
        return state.encode();
      }
      final lease = QueueLease(
        nonce: nonce,
        version: version,
        expiresAt: instant.add(leaseDuration),
      );
      final result = QueueRecord(
        id: record.id,
        version: record.version,
        report: record.report,
        lease: lease,
      );
      state.records[index] = result;
      state.claims
          .add(_Claim(record.id, lease, _reportIdentity(record.report)));
      claimed = result;
      return state.encode();
    });
    return claimed;
  }

  /// Only the owner of the current lease may acknowledge it. If a duplicate
  /// arrived during the request its newer revision remains in the queue.
  Future<void> ackClaim(String recordId, int version, String nonce) async {
    await _store.transact((raw) {
      final state = _State.require(raw);
      final claimIndex = state.findClaim(recordId, version, nonce);
      if (claimIndex < 0) return state.encode();
      state.claims.removeAt(claimIndex);
      final index = state.records.indexWhere((record) => record.id == recordId);
      if (index < 0) return state.encode();
      final record = state.records[index];
      if (record.lease?.nonce != nonce || record.lease?.version != version) {
        return state.encode();
      }
      if (record.version == version) {
        state.records.removeAt(index);
      } else {
        state.records[index] = QueueRecord(
          id: record.id,
          version: record.version,
          report: record.report,
        );
      }
      return state.encode();
    });
  }

  /// Releases a failed or abandoned claim without deleting the report.
  Future<void> releaseClaim(String recordId, int version, String nonce) async {
    await _store.transact((raw) {
      final state = _State.require(raw);
      final claimIndex = state.findClaim(recordId, version, nonce);
      if (claimIndex < 0) return state.encode();
      state.claims.removeAt(claimIndex);
      final index = state.records.indexWhere((record) => record.id == recordId);
      if (index < 0) return state.encode();
      final record = state.records[index];
      if (record.lease?.nonce == nonce && record.lease?.version == version) {
        state.records[index] = QueueRecord(
          id: record.id,
          version: record.version,
          report: record.report,
        );
      }
      return state.encode();
    });
  }

  /// An old acknowledgement cannot erase a later revision of the same record.
  Future<void> ack(String recordId, int version) async {
    await _store.transact((raw) {
      final state = _State.require(raw);
      state.records.removeWhere((record) =>
          record.id == recordId &&
          record.version == version &&
          record.lease == null &&
          !state.claims.any(
              (claim) => _sameRepeatedError(claim.identity, record.report)));
      return state.encode();
    });
  }
}

bool _sameRepeatedError(
        Map<String, dynamic> first, Map<String, dynamic> next) =>
    first['appName'] == next['appName'] &&
    first['userId'] == next['userId'] &&
    first['fingerprint'] == next['fingerprint'] &&
    first['code'] == next['code'] &&
    first['severity'] == next['severity'];

Map<String, dynamic> _reportIdentity(Map<String, dynamic> report) =>
    <String, dynamic>{
      if (report['appName'] != null) 'appName': report['appName'],
      'userId': report['userId'],
      'fingerprint': report['fingerprint'],
      'code': report['code'],
      'severity': report['severity'],
    };

final _labelPattern = RegExp(r'^[a-zA-Z0-9_.+\-]+$');
final _jwtPattern =
    RegExp(r'eyJ[a-zA-Z0-9_-]*\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+');
final _secretPattern =
    RegExp(r'sb_secret_|service[_-]?role', caseSensitive: false);

bool _isSafeLabel(Object? value) =>
    value is String &&
    value.isNotEmpty &&
    value.length <= 128 &&
    _labelPattern.hasMatch(value) &&
    !_jwtPattern.hasMatch(value) &&
    !_secretPattern.hasMatch(value);

bool _validRecordId(String id) =>
    id.length <= 135 &&
    (id.startsWith('legacy:')
        ? RegExp(r'^legacy:[0-9]+$').hasMatch(id)
        : id.startsWith('new:') && _isSafeLabel(id.substring(4)));

/// Accept only fields already used by the v1 queue. Unsafe optional labels are
/// removed; unknown legacy fields (including raw errors and stacks) stay solely
/// in the existing preferences entry and never enter the new store.
Map<String, dynamic>? _sanitizeReport(Map<String, dynamic> source) {
  final code = source['code'];
  final fingerprint = source['fingerprint'];
  final severity = source['severity'];
  final createdAt = source['createdAt'];
  if (!_isSafeLabel(code) ||
      !_isSafeLabel(fingerprint) ||
      severity is! String ||
      !ErrorSeverity.values.any((value) => value.name == severity) ||
      createdAt is! String ||
      DateTime.tryParse(createdAt) == null) {
    return null;
  }
  final type = source['type'];
  final occurrences = source['occurrences'];
  final result = <String, dynamic>{
    'code': code,
    'fingerprint': fingerprint,
    'severity': severity,
    'createdAt': DateTime.parse(createdAt).toUtc().toIso8601String(),
    'type': type is String && ErrorType.values.any((v) => v.name == type)
        ? type
        : ErrorType.unknown.name,
    'occurrences': occurrences is int && occurrences > 0 ? occurrences : 1,
  };
  for (final name in <String>[
    'screen',
    'action',
    'module',
    'appName',
    'userId',
    'appVersion',
    'internetStatus',
  ]) {
    final value = source[name];
    if (_isSafeLabel(value)) result[name] = value;
  }
  return result;
}

class _State {
  _State(this.opaqueLegacyCount, this.records, this.operations,
      this.nextVersion, this.claims);

  factory _State.empty() =>
      _State(0, <QueueRecord>[], <String>[], 1, <_Claim>[]);

  static _State require(String? raw) {
    if (raw == null) throw StateError('Queue migration has not completed');
    return _State.parse(raw);
  }

  static _State parse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          (decoded['schema'] != 1 && decoded['schema'] != 2) ||
          decoded['migrationCompleted'] != true ||
          decoded['opaqueLegacyCount'] is! int ||
          (decoded['opaqueLegacyCount'] as int) < 0 ||
          decoded['nextVersion'] is! int ||
          (decoded['nextVersion'] as int) < 1 ||
          decoded['records'] is! List ||
          decoded['operations'] is! List) {
        throw const FormatException('Invalid queue state');
      }
      final records = <QueueRecord>[];
      final ids = <String>{};
      for (final entry in decoded['records'] as List) {
        if (entry is! Map<String, dynamic> ||
            entry['id'] is! String ||
            entry['version'] is! int ||
            (entry['version'] as int) < 1 ||
            entry['report'] is! Map<String, dynamic>) {
          throw const FormatException('Invalid queue record');
        }
        final id = entry['id'] as String;
        if (!_validRecordId(id) ||
            (entry['version'] as int) >= (decoded['nextVersion'] as int) ||
            !ids.add(id)) {
          throw const FormatException('Invalid queue record identity');
        }
        final source = entry['report'] as Map<String, dynamic>;
        final report = _sanitizeReport(source);
        if (report == null ||
            report.length != source.length ||
            report.entries.any((item) => source[item.key] != item.value)) {
          throw const FormatException('Invalid queue report');
        }
        QueueLease? lease;
        final rawLease = entry['lease'];
        if (rawLease != null) {
          if (rawLease is! Map<String, dynamic> ||
              !_isSafeLabel(rawLease['nonce']) ||
              rawLease['version'] is! int ||
              (rawLease['version'] as int) < 1 ||
              (rawLease['version'] as int) > (entry['version'] as int) ||
              rawLease['expiresAt'] is! int) {
            throw const FormatException('Invalid queue lease');
          }
          lease = QueueLease(
            nonce: rawLease['nonce'] as String,
            version: rawLease['version'] as int,
            expiresAt: DateTime.fromMillisecondsSinceEpoch(
              rawLease['expiresAt'] as int,
              isUtc: true,
            ),
          );
        }
        records.add(QueueRecord(
            id: id,
            version: entry['version'] as int,
            report: report,
            lease: lease));
      }
      final operations = <String>[];
      for (final id in decoded['operations'] as List) {
        if (!_isSafeLabel(id) || operations.contains(id)) {
          throw const FormatException('Invalid queue operation');
        }
        operations.add(id as String);
      }
      final claims = <_Claim>[];
      final rawClaims = decoded['claims'];
      if (decoded['schema'] == 1 &&
          rawClaims == null &&
          !decoded.containsKey('claims')) {
        // Upgrade snapshots written before claims were stored independently.
        for (final record in records) {
          if (record.lease case final lease?) {
            if (!_isSafeLabel(record.report['userId'])) {
              throw const FormatException('Invalid claimed owner');
            }
            final claim =
                _Claim(record.id, lease, _reportIdentity(record.report));
            if (claims.any((other) =>
                other.recordId == claim.recordId ||
                _sameRepeatedError(other.identity, claim.identity))) {
              throw const FormatException('Duplicate legacy claim');
            }
            claims.add(claim);
          }
        }
      } else {
        if (rawClaims is! List) throw const FormatException('Invalid claims');
        for (final entry in rawClaims) {
          if (entry is! Map<String, dynamic> ||
              entry['id'] is! String ||
              !_validRecordId(entry['id'] as String) ||
              !_isSafeLabel(entry['nonce']) ||
              entry['version'] is! int ||
              (entry['version'] as int) < 1 ||
              (entry['version'] as int) >= (decoded['nextVersion'] as int) ||
              entry['expiresAt'] is! int ||
              entry['identity'] is! Map<String, dynamic>) {
            throw const FormatException('Invalid claim');
          }
          final identity = entry['identity'] as Map<String, dynamic>;
          if (identity.keys.any((key) => !const <String>{
                    'appName',
                    'userId',
                    'fingerprint',
                    'code',
                    'severity'
                  }.contains(key)) ||
              !_isSafeLabel(identity['userId']) ||
              !_isSafeLabel(identity['fingerprint']) ||
              !_isSafeLabel(identity['code']) ||
              (identity.containsKey('appName') &&
                  !_isSafeLabel(identity['appName'])) ||
              identity['severity'] is! String ||
              !ErrorSeverity.values
                  .any((v) => v.name == identity['severity'])) {
            throw const FormatException('Invalid claim identity');
          }
          final claim = _Claim(
            entry['id'] as String,
            QueueLease(
              nonce: entry['nonce'] as String,
              version: entry['version'] as int,
              expiresAt: DateTime.fromMillisecondsSinceEpoch(
                  entry['expiresAt'] as int,
                  isUtc: true),
            ),
            identity,
          );
          if (claims.any((other) =>
              other.recordId == claim.recordId ||
              _sameRepeatedError(other.identity, claim.identity))) {
            throw const FormatException('Duplicate claim');
          }
          claims.add(claim);
        }
        for (final record in records) {
          if (record.lease case final lease?) {
            if (!claims.any((claim) =>
                claim.recordId == record.id &&
                claim.lease.version == lease.version &&
                claim.lease.nonce == lease.nonce &&
                claim.lease.expiresAt == lease.expiresAt &&
                _sameRepeatedError(claim.identity, record.report))) {
              throw const FormatException('Unmatched record lease');
            }
          }
        }
      }
      if (operations.length > AtomicErrorQueue.operationHistoryLimit ||
          claims.length > AtomicErrorQueue.capacity ||
          (decoded['opaqueLegacyCount'] as int) + records.length >
                  AtomicErrorQueue.capacity &&
              records.isNotEmpty) {
        throw const FormatException('Invalid queue size');
      }
      return _State(decoded['opaqueLegacyCount'] as int, records, operations,
          decoded['nextVersion'] as int, claims);
    } catch (_) {
      throw const FormatException('Unreadable error queue state');
    }
  }

  int opaqueLegacyCount;
  final List<QueueRecord> records;
  final List<String> operations;
  final List<_Claim> claims;
  int nextVersion;

  int findClaim(String id, int version, String nonce) =>
      claims.indexWhere((claim) =>
          claim.recordId == id &&
          claim.lease.version == version &&
          claim.lease.nonce == nonce);

  void expireClaims(DateTime now) {
    // An extreme backwards clock jump must not strand reports indefinitely.
    // As with a normal expiry, a retry can then result in at-least-once delivery.
    final latestPlausible = now.add(AtomicErrorQueue.maximumLeaseDuration * 2);
    final expired = claims
        .where((claim) =>
            !claim.lease.expiresAt.isAfter(now) ||
            claim.lease.expiresAt.isAfter(latestPlausible))
        .toList();
    for (final claim in expired) {
      final index = records.indexWhere((record) => record.id == claim.recordId);
      if (index >= 0) {
        final record = records[index];
        if (record.lease?.nonce == claim.lease.nonce &&
            record.lease?.version == claim.lease.version) {
          records[index] = QueueRecord(
              id: record.id, version: record.version, report: record.report);
        }
      }
      claims.remove(claim);
    }
  }

  void addOrMerge(Map<String, dynamic> report, String newId) {
    final existing = records
        .indexWhere((record) => _sameRepeatedError(record.report, report));
    if (existing == -1) {
      records
          .add(QueueRecord(id: newId, version: nextVersion++, report: report));
      return;
    }
    final earlier = records[existing];
    final oldTime = DateTime.parse(earlier.report['createdAt'] as String);
    final newTime = DateTime.parse(report['createdAt'] as String);
    records[existing] = QueueRecord(
      id: earlier.id,
      version: nextVersion++,
      lease: earlier.lease,
      report: <String, dynamic>{
        ...report,
        'createdAt': oldTime.isBefore(newTime)
            ? earlier.report['createdAt']
            : report['createdAt'],
        'occurrences': (earlier.report['occurrences'] as int) +
            (report['occurrences'] as int),
      },
    );
  }

  void enforceCapacity() {
    while (opaqueLegacyCount + records.length > AtomicErrorQueue.capacity &&
        records.isNotEmpty) {
      final candidates =
          records.where((record) => record.lease == null).toList();
      if (candidates.isEmpty) {
        // There is no safe eviction candidate. Do not drop an in-flight report.
        throw StateError('Queue capacity has no unclaimed eviction candidate');
      }
      candidates.sort((a, b) {
        final severityA = ErrorSeverity.values
            .indexWhere((v) => v.name == a.report['severity']);
        final severityB = ErrorSeverity.values
            .indexWhere((v) => v.name == b.report['severity']);
        final priority = severityA.compareTo(severityB);
        if (priority != 0) return priority;
        final time = DateTime.parse(a.report['createdAt'] as String)
            .compareTo(DateTime.parse(b.report['createdAt'] as String));
        return time != 0 ? time : a.version.compareTo(b.version);
      });
      records.remove(candidates.first);
    }
  }

  String encode() => jsonEncode(<String, dynamic>{
        // Older clients fail closed instead of discarding claims they cannot
        // understand when web tabs run different application versions.
        'schema': 2,
        'migrationCompleted': true,
        'opaqueLegacyCount': opaqueLegacyCount,
        'nextVersion': nextVersion,
        'records': records
            .map((record) => <String, dynamic>{
                  'id': record.id,
                  'version': record.version,
                  'report': record.report,
                  if (record.lease case final lease?)
                    'lease': <String, dynamic>{
                      'nonce': lease.nonce,
                      'version': lease.version,
                      'expiresAt': lease.expiresAt.millisecondsSinceEpoch,
                    },
                })
            .toList(),
        'operations': operations,
        'claims': claims
            .map((claim) => <String, dynamic>{
                  'id': claim.recordId,
                  'nonce': claim.lease.nonce,
                  'version': claim.lease.version,
                  'expiresAt': claim.lease.expiresAt.millisecondsSinceEpoch,
                  'identity': claim.identity,
                })
            .toList(),
      });
}
