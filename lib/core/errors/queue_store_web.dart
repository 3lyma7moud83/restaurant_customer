// IndexedDB read/write transactions serialize across tabs and workers for the
// same object store. They remain subject to browser eviction and durability
// guarantees; completion does not guarantee survival of device power loss.
// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter

import 'dart:html' as html;

import 'queue_store_contract.dart';

QueueStore createQueueStore() => WebQueueStore();

class WebQueueStore implements QueueStore {
  WebQueueStore({String databaseName = 'customer_error_queue_v2'})
      : _databaseName = databaseName;

  final String _databaseName;
  static const _storeName = 'queue';
  static const _stateKey = 'state';

  Future<dynamic> _open() async {
    final factory = html.window.indexedDB;
    if (factory == null) {
      throw StateError('IndexedDB is unavailable');
    }
    return factory.open(
      _databaseName,
      version: 1,
      onUpgradeNeeded: (event) {
        final request = event.target as dynamic;
        final database = request.result as dynamic;
        if (!database.objectStoreNames!.contains(_storeName)) {
          database.createObjectStore(_storeName);
        }
      },
    );
  }

  @override
  Future<String?> read() async {
    final database = await _open();
    try {
      final transaction = database.transaction(_storeName, 'readonly');
      final completed = transaction.completed;
      try {
        final value =
            await transaction.objectStore(_storeName).getObject(_stateKey);
        await completed;
        if (value != null && value is! String) {
          throw StateError('Unexpected queue state type');
        }
        return value as String?;
      } catch (_) {
        // Consume the transaction's failure as well as the request's failure.
        try {
          await completed;
        } catch (_) {}
        rethrow;
      }
    } finally {
      database.close();
    }
  }

  @override
  Future<String> transact(String Function(String?) update) async {
    final database = await _open();
    try {
      final transaction = database.transaction(_storeName, 'readwrite');
      final completed = transaction.completed;
      try {
        final store = transaction.objectStore(_storeName);
        final oldValue = await store.getObject(_stateKey);
        if (oldValue != null && oldValue is! String) {
          throw StateError('Unexpected queue state type');
        }
        // No asynchronous work is allowed between reading and queuing the put:
        // the IndexedDB transaction must remain active throughout the callback.
        final newValue = update(oldValue as String?);
        await store.put(newValue, _stateKey);
        await completed;
        return newValue;
      } catch (_) {
        try {
          transaction.abort();
        } catch (_) {}
        try {
          await completed;
        } catch (_) {}
        rethrow;
      }
    } finally {
      database.close();
    }
  }
}
