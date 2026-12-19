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

  void addSystem(String message) {
    entries.add(LogEntry(time: nowClock(), level: 'INFO', message: message));
    _trim();
  }

  void clear() => entries.clear();

  void _trim() {
    if (entries.length > maxEntries) {
      entries.removeRange(0, entries.length - maxEntries);
    }
  }
}
