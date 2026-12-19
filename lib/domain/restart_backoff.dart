class RestartBackoff {
  int _attempt = 0;

  Duration nextDelay() {
    final shift = _attempt > 4 ? 4 : _attempt;
    _attempt++;
    return Duration(milliseconds: 800 * (1 << shift));
  }

  void reset() => _attempt = 0;
}
