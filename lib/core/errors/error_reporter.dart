import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_error.dart';
import 'atomic_error_queue.dart';
import 'error_type.dart';
import 'queue_store_contract.dart';
import 'queue_store_io.dart' if (dart.library.html) 'queue_store_web.dart'
    as queue_storage;

@visibleForTesting
bool shouldBatchRepeatedError(ErrorSeverity severity) {
  return severity == ErrorSeverity.low || severity == ErrorSeverity.medium;
}

@visibleForTesting
AppError mergeRepeatedErrors(AppError earlier, AppError latest) {
  return latest.copyWith(
    occurrences: earlier.occurrences + latest.occurrences,
    createdAt: earlier.createdAt.isBefore(latest.createdAt)
        ? earlier.createdAt
        : latest.createdAt,
  );
}

enum _DeliveryResult { delivered, deferred, failed }

class _PendingAdd {
  _PendingAdd(this.id, this.error);
  final String id;
  AppError error;
  bool ready = false;
}

class _PendingAck {
  _PendingAck(this.id, this.version, this.nonce);
  final String id;
  final int version;
  final String nonce;
}

class ErrorReporter {
  ErrorReporter({
    @visibleForTesting Future<bool> Function(AppError)? send,
    @visibleForTesting
    Future<List<ConnectivityResult>> Function()? connectivity,
    @visibleForTesting DateTime Function()? clock,
    @visibleForTesting SupabaseClient? client,
    @visibleForTesting Future<SharedPreferences> Function()? preferences,
    @visibleForTesting QueueStore? store,
  })  : _sendOverride = send,
        _connectivityOverride = connectivity,
        _clientOverride = client,
        _preferences = preferences ?? SharedPreferences.getInstance,
        _clock = clock ?? DateTime.now,
        _atomicQueue =
            AtomicErrorQueue(store ?? queue_storage.createQueueStore());

  static const String _queueStorageKey = 'error_reporter.queue.v1';
  static const int _maxQueueSize = 300;
  static const Duration _duplicateBatchWindow = Duration(seconds: 10);
  final Connectivity _connectivity = Connectivity();
  final Future<bool> Function(AppError)? _sendOverride;
  final Future<List<ConnectivityResult>> Function()? _connectivityOverride;
  final SupabaseClient? _clientOverride;
  final Future<SharedPreferences> Function() _preferences;
  final DateTime Function() _clock;
  final AtomicErrorQueue _atomicQueue;
  final List<_PendingAdd> _pendingAdds = <_PendingAdd>[];
  final List<_PendingAck> _pendingAcks = <_PendingAck>[];
  final Map<String, DateTime> _lastDelivered = <String, DateTime>{};
  Future<void>? _initialization;
  Future<void> _pendingPersistence = Future<void>.value();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  Timer? _flushTimer;
  Timer? _duplicateFlushTimer;
  bool _initialized = false;
  bool _flushInFlight = false;
  bool _storageLoaded = false;
  List<ConnectivityResult> _lastConnectivity = <ConnectivityResult>[
    ConnectivityResult.none
  ];

  @visibleForTesting
  bool get hasPendingStorageWrite =>
      _pendingAdds.isNotEmpty || _pendingAcks.isNotEmpty;
  @visibleForTesting
  Future<List<QueueRecord>> readStoredRecords() => _atomicQueue.read();
  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    await _loadStorage();
    await _persistPending();
    try {
      _lastConnectivity = await _safeCheckConnectivity();
      _connectivitySubscription = _connectivity.onConnectivityChanged.listen(
        (results) {
          _lastConnectivity = results;
          if (_hasInternet(results)) unawaited(flushQueue());
        },
        onError: (_) {},
      );
    } catch (_) {}
    _flushTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      unawaited(flushQueue());
    });
    _initialized = true;
  }

  Future<void> dispose() async {
    await _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    _flushTimer?.cancel();
    _flushTimer = null;
    _duplicateFlushTimer?.cancel();
    _duplicateFlushTimer = null;
    await flushQueue();
  }

  Future<String> resolveInternetStatus() async {
    final results = await _safeCheckConnectivity();
    _lastConnectivity = results;
    return _internetStatusFrom(results);
  }

  String get cachedInternetStatus => _internetStatusFrom(_lastConnectivity);

  /// Enqueue before dispatch; retries use the same ID after a storage failure.
  Future<void> enqueue(AppError error) async {
    final id = _newOperationId();
    final pending = _PendingAdd(id, error);
    _pendingAdds.add(pending);
    _enforcePendingRetention();
    try {
      if (!_initialized) await initialize();
      final status = await resolveInternetStatus();
      pending.error = error.copyWith(internetStatus: status);
    } catch (_) {
      // Preserve the original diagnostics if status detection fails.
    } finally {
      pending.ready = true;
    }
    try {
      await _persistPending();
    } catch (_) {
      // Preserve the bounded memory queue when storage is unavailable.
    }
  }

  /// Dispatch separately from the awaited persistence in background handlers.
  void dispatch(AppError error) {
    if (shouldBatchRepeatedError(error.severity)) {
      _scheduleRepeatedFlush();
    } else {
      unawaited(flushQueue());
    }
  }

  Future<void> report(AppError error) async {
    await enqueue(error);
    if (shouldBatchRepeatedError(error.severity)) {
      _scheduleRepeatedFlush();
    } else {
      await flushQueue();
    }
  }

  Future<void> flushQueue() async {
    if (_flushInFlight) return;
    _flushInFlight = true;
    try {
      await _persistPending();
      if (!_storageLoaded || _pendingAcks.isNotEmpty) return;
      if (!_hasInternet(await _safeCheckConnectivity())) return;
      final records = await _atomicQueue.read();
      for (final record in records) {
        final current = AppError.fromLocalJson(record.report);
        final owner = _ownerId(current);
        if (owner == null) continue;
        if (!_sessionOwns(owner)) continue;
        final nonce = _newOperationId();
        final claimed = await _atomicQueue.tryClaim(
          id: record.id,
          version: record.version,
          ownerId: owner,
          nonce: nonce,
          now: _clock(),
          leaseDuration: const Duration(seconds: 30),
        );
        if (claimed == null) continue;
        // The session may have changed while waiting for the storage lock.
        if (!_sessionOwns(owner)) {
          await _atomicQueue.releaseClaim(record.id, record.version, nonce);
          continue;
        }
        final result =
            await _upsertRemote(AppError.fromLocalJson(claimed.report));
        if (result == _DeliveryResult.delivered) {
          _pendingAcks.add(_PendingAck(record.id, record.version, nonce));
          await _persistPending();
          if (_pendingAcks.isNotEmpty) break;
        } else {
          await _atomicQueue.releaseClaim(record.id, record.version, nonce);
          if (result == _DeliveryResult.failed) break;
        }
      }
    } catch (_) {
      // Storage and network errors leave pending reports available for retry.
    } finally {
      _flushInFlight = false;
    }
  }

  void _enforcePendingRetention() {
    while (_pendingAdds.length > _maxQueueSize) {
      _pendingAdds.sort((a, b) {
        final priority =
            a.error.severity.index.compareTo(b.error.severity.index);
        return priority != 0
            ? priority
            : a.error.createdAt.compareTo(b.error.createdAt);
      });
      final evicted = _pendingAdds.removeAt(0);
      debugPrint(
          '[ERROR_REPORTER] Retention limit: evicted ${evicted.error.severity.name} pending report.');
    }
  }

  void _scheduleRepeatedFlush() {
    _duplicateFlushTimer ??= Timer(_duplicateBatchWindow, () {
      _duplicateFlushTimer = null;
      unawaited(flushQueue());
    });
  }

  Future<void> _persistPending() {
    _pendingPersistence = _pendingPersistence.then((_) async {
      if (!_storageLoaded) await _loadStorage();
      if (!_storageLoaded) return;
      try {
        while (_pendingAcks.isNotEmpty) {
          final pending = _pendingAcks.first;
          await _atomicQueue.ackClaim(
              pending.id, pending.version, pending.nonce);
          _pendingAcks.remove(pending);
        }
        while (_pendingAdds.isNotEmpty) {
          // A slow connectivity check must not prevent a later ready report
          // from reaching durable storage before a background handler returns.
          final index = _pendingAdds.indexWhere((item) => item.ready);
          if (index == -1) break;
          final pending = _pendingAdds[index];
          await _atomicQueue.add(pending.id, _safeReport(pending.error));
          _pendingAdds.remove(pending);
        }
      } catch (_) {
        // Leave the same operation IDs in memory for later retries.
      }
    });
    return _pendingPersistence;
  }

  Future<void> _loadStorage() async {
    if (_storageLoaded) return;
    try {
      // A verified migrated state no longer depends on legacy availability.
      await _atomicQueue.read();
      _storageLoaded = true;
      return;
    } catch (_) {
      // A missing or unreadable state still needs a guarded migration attempt.
    }
    try {
      final prefs = await _preferences();
      await prefs.reload();
      final values = prefs.getStringList(_queueStorageKey) ?? const <String>[];
      await _atomicQueue.initialize(values);
      _storageLoaded = true;
    } catch (_) {
      // Do not treat a failed read as an empty legacy queue.
    }
  }

  Map<String, dynamic> _safeReport(AppError error) => <String, dynamic>{
        'code': _safeLabel(error.code) ?? 'ERR-UNK-001',
        'type': error.type.name,
        'severity': error.severity.name,
        if (_safeLabel(error.screen) case final value?) 'screen': value,
        if (_safeLabel(error.action) case final value?) 'action': value,
        'module': _safeLabel(error.module) ?? 'unknown',
        'appName': _safeLabel(error.appName) ?? 'customer_app',
        if (_ownerId(error) case final value?) 'userId': value,
        'appVersion': _safeLabel(error.appVersion) ?? 'unknown',
        'internetStatus': _safeLabel(error.internetStatus) ?? 'unknown',
        'createdAt': error.createdAt.toUtc().toIso8601String(),
        // A digest preserves distinction without persisting an unsafe value.
        'fingerprint': _safeLabel(error.fingerprint) ??
            sha256.convert(utf8.encode(error.fingerprint)).toString(),
        'occurrences': error.occurrences,
      };

  String? _ownerId(AppError error) => _safeLabel(error.userId?.trim());
  String _repeatedErrorKey(AppError error) =>
      '${error.appName}:${_ownerId(error)}:${error.fingerprint}:${error.code}:${error.severity.name}';

  bool _sessionOwns(String owner) {
    if (_sendOverride != null) return true;
    final session = _clientOrNull?.auth.currentSession;
    return session != null &&
        session.accessToken.isNotEmpty &&
        session.user.id == owner;
  }

  String _newOperationId() {
    Random random;
    try {
      random = Random.secure();
    } catch (_) {
      // These IDs are not credentials. Keep distinct event and claim IDs even
      // when the platform cannot provide a secure random generator.
      random = Random();
    }
    return List<int>.generate(16, (_) => random.nextInt(256))
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  Future<_DeliveryResult> _upsertRemote(AppError error) async {
    final key = _repeatedErrorKey(error);
    final now = _clock();
    _lastDelivered.removeWhere(
        (_, time) => now.difference(time) >= _duplicateBatchWindow);
    if (_lastDelivered.containsKey(key)) return _DeliveryResult.deferred;
    final success = await _sendSafely(error);
    if (success) {
      _lastDelivered[key] = _clock();
      while (_lastDelivered.length > _maxQueueSize) {
        _lastDelivered.remove(_lastDelivered.keys.first);
      }
    }
    return success ? _DeliveryResult.delivered : _DeliveryResult.failed;
  }

  Future<bool> _sendSafely(AppError error) async {
    try {
      final owner = _ownerId(error);
      if (owner == null) return false;
      if (_sendOverride != null) return await _sendOverride(error);
      final client = _clientOrNull;
      final session = client?.auth.currentSession;
      if (client == null ||
          session == null ||
          session.accessToken.isEmpty ||
          owner != session.user.id) {
        return false;
      }
      return await sendErrorReport(client, session.accessToken, error);
    } catch (_) {
      return false;
    }
  }

  SupabaseClient? get _clientOrNull {
    if (_clientOverride != null) return _clientOverride;
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  Future<List<ConnectivityResult>> _safeCheckConnectivity() async {
    try {
      if (_connectivityOverride != null) return await _connectivityOverride();
      return await _connectivity.checkConnectivity();
    } catch (_) {
      return _lastConnectivity;
    }
  }

  bool _hasInternet(List<ConnectivityResult> results) =>
      results.isNotEmpty && !results.contains(ConnectivityResult.none);
  String _internetStatusFrom(List<ConnectivityResult> results) {
    if (results.isEmpty || results.contains(ConnectivityResult.none)) {
      return 'offline';
    }
    return results.map((e) => e.name).join(',');
  }
}

final RegExp _jwtPattern =
    RegExp(r'eyJ[a-zA-Z0-9_-]*\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+');
final RegExp _secretPattern =
    RegExp(r'sb_secret_|service[_-]?role', caseSensitive: false);
final RegExp _labelPattern = RegExp(r'^[a-zA-Z0-9_.+\-]+$');

bool _containsCredential(String value) =>
    _jwtPattern.hasMatch(value) || _secretPattern.hasMatch(value);

String? _safeLabel(String? value) {
  if (value == null ||
      value.isEmpty ||
      value.length > 128 ||
      !_labelPattern.hasMatch(value) ||
      _containsCredential(value)) {
    return null;
  }
  return value;
}

/// Sends only the documented diagnostic fields. Never sends raw errors or stacks.
@visibleForTesting
Future<bool> sendErrorReport(
  SupabaseClient client,
  String accessToken,
  AppError error,
) async {
  final fingerprint = _safeLabel(error.fingerprint);
  final code = _safeLabel(error.code);
  if (accessToken.isEmpty || fingerprint == null || code == null) {
    return false;
  }
  try {
    final response = await client.functions.invoke(
      'report-system-error',
      method: HttpMethod.post,
      headers: {'Authorization': 'Bearer $accessToken'},
      body: {
        'app_name': 'customer_app',
        'fingerprint': fingerprint,
        'error_code': code,
        'error_type': error.type.name,
        'severity': error.severity.name,
        if (_safeLabel(error.module) case final value?) 'module': value,
        if (_safeLabel(error.screen) case final value?) 'screen': value,
        if (_safeLabel(error.action) case final value?) 'action': value,
        if (_safeLabel(error.appVersion) case final value?)
          'app_version': value,
        if (_safeLabel(error.internetStatus) case final value?)
          'internet_status': value,
      },
    ).timeout(const Duration(seconds: 10));
    return response.status >= 200 && response.status < 300;
  } catch (_) {
    return false;
  }
}
