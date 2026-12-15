import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/errors/queue_store_io.dart';

List<String> _decode(String? value) => value == null
    ? <String>[]
    : (jsonDecode(value) as List<dynamic>).cast<String>();

/// Runs in another Dart isolate. The start message is a barrier so every
/// independent store attempts to transact against the same files at once.
Future<void> _writer(List<Object> arguments) async {
  final directory = arguments[0] as String;
  final number = arguments[1] as int;
  final events = arguments[2] as SendPort;
  final commands = ReceivePort();
  events.send(commands.sendPort);
  await commands.first;
  commands.close();
  try {
    final store = createQueueStoreForDirectory(directory);
    for (var i = 0; i < 20; i++) {
      await store.transact((current) {
        final values = _decode(current)..add('$number-$i');
        return jsonEncode(values);
      });
    }
    events.send('done');
  } catch (error, stack) {
    events.send('failed: $error\n$stack');
  }
}

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late bool safeToDelete;

  setUp(() async {
    final build = Directory('build');
    await build.create(recursive: true);
    directory = await build.createTemp('error_store_concurrency_');
    safeToDelete = true;
  });

  tearDown(() async {
    if (!safeToDelete || !await directory.exists()) return;
    final root = await Directory('build').resolveSymbolicLinks();
    final resolved = await directory.resolveSymbolicLinks();
    final target = Directory(resolved);
    final name = target.uri.pathSegments.where((part) => part.isNotEmpty).last;
    if (await target.parent.resolveSymbolicLinks() != root ||
        !name.startsWith('error_store_concurrency_')) {
      throw StateError('Refusing to remove an unexpected test directory');
    }
    await target.delete(recursive: true);
  });

  test('independent stores retain both concurrent transactions', () async {
    final first = createQueueStoreForDirectory(directory.path);
    final second = createQueueStoreForDirectory(directory.path);
    await Future.wait([
      first.transact((current) => jsonEncode([..._decode(current), 'first'])),
      second.transact((current) => jsonEncode([..._decode(current), 'second'])),
    ]);
    expect(_decode(await first.read()), unorderedEquals(['first', 'second']));
    expect(_decode(await second.read()), unorderedEquals(['first', 'second']));
  });

  test('independent stores do not lose updates under contention', () async {
    const writers = 8;
    const writes = 30;
    final stores = List.generate(
        writers, (_) => createQueueStoreForDirectory(directory.path));
    await Future.wait(List.generate(writers, (worker) async {
      for (var i = 0; i < writes; i++) {
        await stores[worker].transact(
            (current) => jsonEncode([..._decode(current), '$worker-$i']));
      }
    }));
    final result = _decode(await stores.first.read());
    expect(result, hasLength(writers * writes));
    expect(result.toSet(), {
      for (var worker = 0; worker < writers; worker++)
        for (var i = 0; i < writes; i++) '$worker-$i',
    });
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('separate isolates retain every committed transaction', () async {
    const writers = 6;
    final events = ReceivePort();
    final isolates = <Isolate>[];
    final exitPorts = <ReceivePort>[];
    final errorPorts = <ReceivePort>[];
    final exitSubscriptions = <StreamSubscription<dynamic>>[];
    final errorSubscriptions = <StreamSubscription<dynamic>>[];
    final exited = <Completer<void>>[];
    final ready = <SendPort>[];
    final finished = Completer<void>();
    finished.future.ignore();
    var succeeded = false;
    var done = 0;
    final subscription = events.listen((message) {
      if (message is SendPort) {
        ready.add(message);
        if (ready.length == writers) {
          for (final port in ready) {
            port.send(true);
          }
        }
      } else if (message == 'done') {
        done++;
        if (done == writers && !finished.isCompleted) finished.complete();
      } else if (!finished.isCompleted) {
        finished.completeError(StateError('Isolate failed: $message'));
      }
    });
    try {
      for (var i = 0; i < writers; i++) {
        final exitPort = ReceivePort();
        final errorPort = ReceivePort();
        final exitCompleter = Completer<void>();
        exitPorts.add(exitPort);
        errorPorts.add(errorPort);
        exitSubscriptions.add(exitPort.listen((_) {
          if (!exitCompleter.isCompleted) exitCompleter.complete();
        }));
        errorSubscriptions.add(errorPort.listen((error) {
          if (!finished.isCompleted) {
            finished.completeError(
              StateError(
                  'Isolate failed: ${error is List ? error.join('\n') : error}'),
            );
          }
        }));
        isolates.add(await Isolate.spawn(
          _writer,
          <Object>[directory.absolute.path, i, events.sendPort],
          onExit: exitPort.sendPort,
          onError: errorPort.sendPort,
        ));
        exited.add(exitCompleter);
        safeToDelete = false;
      }
      await finished.future.timeout(const Duration(seconds: 90));
      await Future.wait(exited.map((completer) => completer.future))
          .timeout(const Duration(seconds: 10));
      safeToDelete = true;
      final result =
          _decode(await createQueueStoreForDirectory(directory.path).read());
      expect(result, hasLength(writers * 20));
      expect(result.toSet(), {
        for (var worker = 0; worker < writers; worker++)
          for (var i = 0; i < 20; i++) '$worker-$i',
      });
      succeeded = true;
    } finally {
      if (!succeeded) {
        for (final isolate in isolates) {
          isolate.kill(priority: Isolate.immediate);
        }
      }
      try {
        await Future.wait(exited.map((completer) => completer.future))
            .timeout(const Duration(seconds: 10));
        safeToDelete = true;
      } finally {
        for (final port in [...exitPorts, ...errorPorts, events]) {
          port.close();
        }
        await Future.wait([
          for (final listener in [...exitSubscriptions, ...errorSubscriptions])
            listener.cancel(),
          subscription.cancel(),
        ]);
      }
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('acknowledgment racing an insertion preserves the new record', () async {
    final first = createQueueStoreForDirectory(directory.path);
    final second = createQueueStoreForDirectory(directory.path);
    await first.transact((_) => jsonEncode(['old']));
    await Future.wait([
      first.transact((current) =>
          jsonEncode(_decode(current)..removeWhere((value) => value == 'old'))),
      second.transact((current) => jsonEncode([..._decode(current), 'new'])),
    ]);
    expect(_decode(await first.read()), ['new']);
  });

  test('failed transaction does not replace previously committed state',
      () async {
    final store = createQueueStoreForDirectory(directory.path);
    await store.transact((_) => jsonEncode(['committed']));
    await expectLater(
      store.transact((_) => throw StateError('simulated failure')),
      throwsStateError,
    );
    final restored = createQueueStoreForDirectory(directory.path);
    expect(_decode(await restored.read()), ['committed']);
  });
}
