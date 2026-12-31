import '../../utils/serial_executor.dart';

/// Serializes writes; reads, downloads and probes stay outside. A stop
/// invalidates earlier requested starts at submission.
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
