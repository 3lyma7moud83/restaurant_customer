import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';

import 'queue_store_contract.dart';

/// A private, lock-protected snapshot. This never reads or changes the legacy
/// SharedPreferences value. All participants must use this same lock protocol.
QueueStore createQueueStore() => _FileQueueStore();

/// Allows independent isolates to open the same store in tests.
QueueStore createQueueStoreForDirectory(String path) =>
    _FileQueueStore(directory: Directory(path));

class _FileQueueStore implements QueueStore {
  _FileQueueStore({Directory? directory}) : _testDirectory = directory;

  final Directory? _testDirectory;

  Future<Directory> _directory() async {
    final directory = _testDirectory ??
        Directory('${(await getApplicationSupportDirectory()).path}'
            '${Platform.pathSeparator}customer_error_queue_v2');
    await directory.create(recursive: true);
    return directory;
  }

  @override
  Future<String?> read() => _locked((directory) async {
        final file = File(_path(directory, 'snapshot.json'));
        if (!await file.exists()) return null;
        return file.readAsString();
      });

  @override
  Future<String> transact(String Function(String?) update) =>
      _locked((directory) async {
        final snapshot = File(_path(directory, 'snapshot.json'));
        final current =
            await snapshot.exists() ? await snapshot.readAsString() : null;
        // The caller validates the contents and may throw. In particular, a
        // corrupt snapshot must never be replaced by an empty default.
        final next = update(current);
        // This reserved staging file is never a committed snapshot. A crash
        // before rename can leave it behind; reusing it under the lock avoids
        // unbounded files without touching any other file in the directory.
        final temp = File(_path(directory, 'snapshot.staging'));
        final stagingType =
            await FileSystemEntity.type(temp.path, followLinks: false);
        if (stagingType != FileSystemEntityType.notFound &&
            stagingType != FileSystemEntityType.file) {
          throw FileSystemException('Invalid queue staging file');
        }
        final output = await temp.open(mode: FileMode.writeOnly);
        try {
          await output.writeString(next);
          await output.flush();
        } finally {
          await output.close();
        }
        _replaceAtomically(temp.path, snapshot.path);
        return next;
      });

  String _path(Directory directory, String name) =>
      '${directory.path}${Platform.pathSeparator}$name';

  Future<T> _locked<T>(Future<T> Function(Directory) operation) async {
    final directory = await _directory();
    final lockPath = _path(directory, 'queue.lock');
    if (Platform.isWindows) {
      final lock = await File(lockPath).open(mode: FileMode.append);
      var held = false;
      try {
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (!held) {
          try {
            await lock.lock(FileLock.exclusive);
            held = true;
          } on FileSystemException {
            if (DateTime.now().isAfter(deadline)) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
        return await operation(directory);
      } finally {
        try {
          if (held) await lock.unlock();
        } finally {
          await lock.close();
        }
      }
    }

    if (!(Platform.isAndroid ||
        Platform.isLinux ||
        Platform.isMacOS ||
        Platform.isIOS)) {
      throw UnsupportedError('Atomic error queue storage is unsupported here');
    }
    final api = _UnixApi.instance;
    final path = lockPath.toNativeUtf8();
    final mode = 'a+'.toNativeUtf8();
    Pointer<Void> handle = nullptr;
    var held = false;
    try {
      handle = api.fopen(path, mode);
      if (handle == nullptr) {
        throw FileSystemException('Cannot open queue lock');
      }
      final fd = api.fileno(handle);
      if (fd < 0) throw FileSystemException('Cannot access queue lock');
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      // flock locks independent open-file descriptions, including separate
      // isolates in the same Linux process. Dart's File.lock uses process-wide
      // fcntl locks on Linux and is not sufficient for that case.
      while (api.flock(fd, 2 | 4) != 0) {
        if (DateTime.now().isAfter(deadline)) {
          throw FileSystemException('Timed out acquiring queue lock');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      held = true;
      return await operation(directory);
    } finally {
      if (handle != nullptr) {
        if (held) api.flock(api.fileno(handle), 8);
        api.fclose(handle);
      }
      malloc.free(path);
      malloc.free(mode);
    }
  }
}

void _replaceAtomically(String source, String destination) {
  if (Platform.isWindows) {
    final sourcePath = source.toNativeUtf16();
    final destinationPath = destination.toNativeUtf16();
    try {
      final kernel = DynamicLibrary.open('kernel32.dll');
      final move = kernel.lookupFunction<
          Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
          int Function(Pointer<Utf16>, Pointer<Utf16>, int)>('MoveFileExW');
      // REPLACE_EXISTING | WRITE_THROUGH. Both paths reside in one directory.
      if (move(sourcePath, destinationPath, 0x1 | 0x8) == 0) {
        throw FileSystemException('Could not replace queue snapshot');
      }
    } finally {
      malloc.free(sourcePath);
      malloc.free(destinationPath);
    }
    return;
  }
  final sourcePath = source.toNativeUtf8();
  final destinationPath = destination.toNativeUtf8();
  try {
    if (_UnixApi.instance.rename(sourcePath, destinationPath) != 0) {
      throw FileSystemException('Could not replace queue snapshot');
    }
  } finally {
    malloc.free(sourcePath);
    malloc.free(destinationPath);
  }
}

class _UnixApi {
  _UnixApi._() {
    // iOS loads system symbols from the app process. This path has not been
    // exercised on a physical iOS device and needs platform validation.
    final library = Platform.isIOS
        ? DynamicLibrary.process()
        : DynamicLibrary.open(Platform.isAndroid
            ? 'libc.so'
            : Platform.isMacOS
                ? '/usr/lib/libSystem.B.dylib'
                : 'libc.so.6');
    fopen = library.lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>)>('fopen');
    fileno = library.lookupFunction<Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)>('fileno');
    fclose = library.lookupFunction<Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)>('fclose');
    flock = library.lookupFunction<Int32 Function(Int32, Int32),
        int Function(int, int)>('flock');
    rename = library.lookupFunction<
        Int32 Function(Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Utf8>, Pointer<Utf8>)>('rename');
  }

  static final _UnixApi instance = _UnixApi._();
  late final Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>) fopen;
  late final int Function(Pointer<Void>) fileno;
  late final int Function(Pointer<Void>) fclose;
  late final int Function(int, int) flock;
  late final int Function(Pointer<Utf8>, Pointer<Utf8>) rename;
}
