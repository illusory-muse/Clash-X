/// Queues mutations in submission order. Only the caller of a failed operation
/// receives its error; later operations still run.
class SerialExecutor {
  Future<void> _tail = Future.value();
  Future<void> get pending => _tail;

  Future<T> run<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}
