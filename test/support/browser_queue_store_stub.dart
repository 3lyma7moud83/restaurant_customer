// The browser backend is unavailable on the Dart VM. Tests select this stub
// there and report an explicit skip; Chrome uses the real IndexedDB backend.
import 'package:restaurant_customer/core/errors/queue_store_contract.dart';

class WebQueueStore implements QueueStore {
  WebQueueStore({String? databaseName});

  @override
  Future<String?> read() => throw UnsupportedError('Requires a browser');

  @override
  Future<String> transact(String Function(String?) update) =>
      throw UnsupportedError('Requires a browser');
}
