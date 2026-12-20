import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../utils/format.dart';

class LogStore extends ChangeNotifier {
  static const maxEntries = 800;
  static const batchInterval = Duration(milliseconds: 80);

  final _entries = ListQueue<LogEntry>();
  final _criteria = ValueNotifier((filter: 'all', search: ''));
  Timer? _batch;
  String _query = '';
  List<LogEntry>? _snapshot;

  Listenable get criteria => _criteria;
  String get filter => _criteria.value.filter;
  String get search => _criteria.value.search;
  String get query => _query;
  List<LogEntry> get visible => _snapshot ??= List.unmodifiable(
    filter == 'all' && _query.isEmpty ? _entries : _entries.where(_matches),
  );

  bool _matches(LogEntry entry) =>
      (filter == 'all' || entry.level == filter) && entry.matches(_query);

  void setFilter(String value) => _setCriteria(value, search);
  void setSearch(String value) => _setCriteria(filter, value);

  void _setCriteria(String level, String term) {
    if (filter == level && search == term) return;
    _query = term.trim().toLowerCase();
    _invalidate();
    _criteria.value = (filter: level, search: term);
    notifyListeners();
  }

  void add(LogEntry entry) {
    _entries.addLast(entry);
    final evicted = _entries.length > maxEntries
        ? _entries.removeFirst()
        : null;
    if (!hasListeners) {
      _snapshot = null;
    } else if (_batch == null &&
        (_matches(entry) || evicted != null && _matches(evicted))) {
      _batch = Timer(batchInterval, _refresh);
    }
  }

  void addAll(Iterable<LogEntry> entries) {
    for (final entry in entries) {
      add(entry);
    }
  }

  void accept(Map<String, dynamic> event) {
    final payload = event['payload'];
    if (payload is! String || payload.isEmpty) return;
    final level = switch (event['type']?.toString().toLowerCase()) {
      'warning' || 'warn' => 'WARN',
      'error' || 'err' => 'ERROR',
      _ => 'INFO',
    };
    add(LogEntry(time: nowClock(), level: level, message: payload));
  }

  void addSystem(String message) =>
      add(LogEntry(time: nowClock(), level: 'INFO', message: message));

  void clear() {
    _entries.clear();
    _refresh();
  }

  void _invalidate() {
    _batch?.cancel();
    _batch = null;
    _snapshot = null;
  }

  void _refresh() {
    _invalidate();
    notifyListeners();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _invalidate();
  }

  @override
  void dispose() {
    _invalidate();
    _criteria.dispose();
    super.dispose();
  }
}
