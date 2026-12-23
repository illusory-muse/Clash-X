import '../../utils/serial_executor.dart';

/// One asynchronous writer per client. CoreLifecycle, ProfileLibrary and
/// ProxyStore submit to this queue. Reads, downloads and probes stay outside.
/// A stop invalidates previously requested starts at submission, not only when
/// it eventually reaches the front of the queue. A user start after it is new.
class CoreOperationQueue extends SerialExecutor {
  int _epoch = 0;
  bool _wanted = false;

  int get epoch => _epoch;
  bool accepts(int epoch) => _wanted && epoch == _epoch;

  void requestStart() => _wanted = true;

  // A lost write retires commands submitted against the same session. Keep
  // recovery enabled, and never cancel a newer explicit stop/start pair.
  void retireSession(int epoch) {
    if (epoch == _epoch) _epoch++;
  }

  void requestStop() {
    _wanted = false;
    _epoch++;
  }

  Future<void> start(int epoch, Future<void> Function() action) =>
      run(() async {
        if (accepts(epoch)) await action();
      });
}
