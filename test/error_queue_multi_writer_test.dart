import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/errors/app_error.dart';
import 'package:restaurant_customer/core/errors/error_reporter.dart';
import 'package:restaurant_customer/core/errors/error_type.dart';
import 'package:restaurant_customer/core/errors/queue_store_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppError _record(String fingerprint) => AppError(
      code: 'ERR-001',
      type: ErrorType.network,
      severity: ErrorSeverity.critical,
      message: '',
      userMessage: '',
      rawError: '',
      stackTrace: StackTrace.empty,
      screen: null,
      action: null,
      module: 'test',
      appName: 'customer_app',
      userId: 'user-a',
      restaurantId: null,
      driverId: null,
      deviceInfo: '',
      osInfo: '',
      appVersion: '1',
      internetStatus: 'offline',
      createdAt: DateTime.utc(2026),
      fingerprint: fingerprint,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late List<ErrorReporter> reporters;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final build = Directory('build');
    await build.create(recursive: true);
    directory = await build.createTemp('error_queue_multi_writer_');
    reporters = <ErrorReporter>[];
  });

  tearDown(() async {
    for (final reporter in reporters) {
      await reporter.dispose();
    }
    if (await directory.exists()) {
      final workspace = await Directory.current.resolveSymbolicLinks();
      final build = await Directory('build').resolveSymbolicLinks();
      final target = await directory.resolveSymbolicLinks();
      String normalize(String path) =>
          Platform.isWindows ? path.toLowerCase() : path;
      final normalizedWorkspace = normalize(workspace);
      final normalizedBuild = normalize(build);
      final normalizedTarget = normalize(target);
      final separator = Platform.pathSeparator;
      final workspacePrefix = '$normalizedWorkspace$separator';
      final buildPrefix = '$normalizedBuild$separator';
      final child = normalizedTarget.startsWith(buildPrefix)
          ? normalizedTarget.substring(buildPrefix.length)
          : '';
      if (!normalizedBuild.startsWith(workspacePrefix) ||
          !normalizedTarget.startsWith(buildPrefix) ||
          !child.startsWith('error_queue_multi_writer_') ||
          child.contains(separator)) {
        throw StateError(
            'Refusing to remove a directory outside the test build');
      }
      await Directory(target).delete(recursive: true);
    }
  });

  test('independent reporters preserve first and second', () async {
    final first = ErrorReporter(
      store: createQueueStoreForDirectory(directory.path),
      connectivity: () async => [ConnectivityResult.none],
    );
    final second = ErrorReporter(
      store: createQueueStoreForDirectory(directory.path),
      connectivity: () async => [ConnectivityResult.none],
    );
    reporters.addAll([first, second]);
    await first.initialize();
    await second.initialize();
    await first.report(_record('first'));
    await second.report(_record('second'));
    final records = await first.readStoredRecords();
    expect(records.map((item) => item.report['fingerprint']),
        unorderedEquals(['first', 'second']));
  });

  test('two reporters keep concurrent inserts while an earlier POST is acked',
      () async {
    final started = Completer<void>();
    final finishPost = Completer<bool>();
    var online = true;
    final first = ErrorReporter(
      store: createQueueStoreForDirectory(directory.path),
      connectivity: () async =>
          [online ? ConnectivityResult.wifi : ConnectivityResult.none],
      send: (_) {
        if (!started.isCompleted) started.complete();
        return finishPost.future;
      },
    );
    final second = ErrorReporter(
      store: createQueueStoreForDirectory(directory.path),
      connectivity: () async => [ConnectivityResult.none],
    );
    reporters.addAll([first, second]);
    await first.initialize();
    await second.initialize();
    final delivery = first.report(_record('sending'));
    await started.future;
    await Future.wait(List.generate(40, (index) {
      final reporter = index.isEven ? first : second;
      return reporter.report(_record('concurrent-$index'));
    }));
    online = false;
    finishPost.complete(true);
    await delivery;
    final records = await second.readStoredRecords();
    expect(records.map((item) => item.report['fingerprint']),
        unorderedEquals(List.generate(40, (index) => 'concurrent-$index')));
  });

  test('two reporters cannot send the same pending report concurrently',
      () async {
    var online = false;
    var calls = 0;
    final firstStarted = Completer<void>();
    final secondStarted = Completer<void>();
    final release = Completer<bool>();
    Future<bool> send(AppError _) {
      calls++;
      if (calls == 1) firstStarted.complete();
      if (calls == 2) secondStarted.complete();
      return release.future;
    }

    final first = ErrorReporter(
      store: createQueueStoreForDirectory(directory.path),
      connectivity: () async =>
          [online ? ConnectivityResult.wifi : ConnectivityResult.none],
      send: send,
    );
    final second = ErrorReporter(
      store: createQueueStoreForDirectory(directory.path),
      connectivity: () async =>
          [online ? ConnectivityResult.wifi : ConnectivityResult.none],
      send: send,
    );
    reporters.addAll([first, second]);
    await first.initialize();
    await second.initialize();
    await first.report(_record('shared'));
    online = true;
    final firstFlush = first.flushQueue();
    await firstStarted.future.timeout(const Duration(seconds: 5));
    final secondFlush = second.flushQueue();
    await Future.any<void>([
      secondStarted.future,
      secondFlush,
      Future<void>.delayed(const Duration(seconds: 2)),
    ]);
    release.complete(true);
    await Future.wait([firstFlush, secondFlush])
        .timeout(const Duration(seconds: 15));
    online = false;
    expect(calls, 1);
  });
}
