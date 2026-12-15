/// An atomic read/modify/write of the complete local queue state.
abstract interface class QueueStore {
  Future<String?> read();

  /// Runs [update] against the latest committed state in one transaction.
  Future<String> transact(String Function(String?) update);
}
