import '../../models/models.dart';
import '../../utils/format.dart';

class LogStore {
  static const int maxEntries = 800;

  final List<LogEntry> entries = [];
  String filter = 'all';
  bool paused = false;

  void add(LogEntry entry) {
    entries.add(entry);
    _trim();
  }

  bool accept(Map<String, dynamic> event) {
    if (paused) return false;
    final payload = event['payload'];
    if (payload is! String || payload.isEmpty) return false;
    final type = event['type']?.toString().toLowerCase() ?? 'info';
    final level = switch (type) {
      'warning' || 'warn' => 'WARN',
      'error' || 'err' => 'ERROR',
      _
          when payload.contains(' match ') ||
              (payload.contains('-->') && payload.contains(' using ')) =>
        'MATCH',
      _ => 'INFO',
    };
    add(LogEntry(time: nowClock(), level: level, message: payload));
    return true;
  }

  void addSystem(String message) =>
      add(LogEntry(time: nowClock(), level: 'INFO', message: message));

  void clear() => entries.clear();

  void _trim() {
    if (entries.length > maxEntries) {
      entries.removeRange(0, entries.length - maxEntries);
    }
  }
}
