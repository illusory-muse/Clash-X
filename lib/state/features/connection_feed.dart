import 'package:flutter/foundation.dart';

import '../../domain/connection_parser.dart';
import '../../models/models.dart';
import '../../services/mihomo_api.dart';
import '../../utils/format.dart';

class ConnectionFeed extends ChangeNotifier {
  ConnectionFeed({
    required MihomoApi? Function() apiProvider,
    required OutboundTypes Function() outboundTypes,
    required void Function(String message) onToast,
  }) : _apiProvider = apiProvider,
       _outboundTypes = outboundTypes,
       _onToast = onToast;

  final MihomoApi? Function() _apiProvider;
  final OutboundTypes Function() _outboundTypes;
  final void Function(String message) _onToast;
  final _count = ValueNotifier(0);
  List<ConnectionItem> _items = const [];
  Map<String, String> _resolvedTypes = const {};
  List<ConnectionItem>? _visible;
  String _filter = 'all';
  String _search = '';
  int _epoch = 0;
  int _revision = 0;
  bool _fetching = false;

  ValueListenable<int> get count => _count;
  String get filter => _filter;
  String get search => _search;
  List<ConnectionItem> get visible => _visible ??= _project();

  List<ConnectionItem> _project() {
    final q = search.trim().toLowerCase();
    final result = _items.where((item) {
      if (filter != 'all' && item.route.name != filter) return false;
      return q.isEmpty ||
          item.host.toLowerCase().contains(q) ||
          item.chain.toLowerCase().contains(q) ||
          item.route.label.contains(q);
    }).toList();
    result.sort(
      (a, b) => (b.start?.microsecondsSinceEpoch ?? 0).compareTo(
        a.start?.microsecondsSinceEpoch ?? 0,
      ),
    );
    return result;
  }

  void _invalidate() {
    _visible = null;
    notifyListeners();
  }

  void _replace(List<ConnectionItem> items) {
    _items = items;
    _count.value = items.length;
    _invalidate();
  }

  void accept(Map<String, dynamic> data) {
    // A hot reload can reuse an outbound name while its old sockets survive.
    // Keep only known types for IDs still in this snapshot; retry unknowns.
    final resolved = <String, String>{};
    final next = parseConnections(
      data,
      types: _outboundTypes(),
      resolveType: (id, current) {
        if (id.isEmpty) return current;
        final type = _resolvedTypes[id] ?? current;
        if (type != null && type.isNotEmpty) resolved[id] = type;
        return type;
      },
    );
    _resolvedTypes = resolved;
    if (next.length == _items.length) {
      var i = 0;
      while (i < next.length && next[i].sameAs(_items[i])) {
        i++;
      }
      if (i == next.length) return;
    }
    _replace(next);
  }

  Future<void> fetch({bool silent = false}) async {
    final api = _apiProvider();
    if (api == null || _fetching) return;
    final epoch = _epoch;
    final revision = _revision;
    _fetching = true;
    try {
      final data = await api.getConnections();
      if (epoch == _epoch && revision == _revision) accept(data);
    } catch (e, st) {
      if (epoch != _epoch) return;
      debugPrint('fetchConnections failed: $e\n$st');
      if (!silent) _onToast(errorText(e));
    } finally {
      if (epoch == _epoch) _fetching = false;
    }
  }

  Future<void> close(ConnectionItem item) async {
    final api = _apiProvider();
    if (api == null) return;
    final epoch = _epoch;
    try {
      await api.closeConnection(item.id);
      if (epoch != _epoch) return;
      _revision++;
      _replace(_items.where((c) => c.id != item.id).toList());
    } catch (e) {
      if (epoch == _epoch) _onToast(errorText(e));
    }
  }

  Future<void> clear() async {
    final api = _apiProvider();
    if (api == null) return;
    final epoch = _epoch;
    try {
      await api.clearConnections();
      if (epoch != _epoch) return;
      _revision++;
      _resolvedTypes = const {};
      _replace(const []);
    } catch (e) {
      if (epoch == _epoch) _onToast(errorText(e));
    }
  }

  void setFilter(String value) {
    if (_filter == value) return;
    _filter = value;
    _invalidate();
  }

  void setSearch(String value) {
    if (_search == value) return;
    _search = value;
    _invalidate();
  }

  void pause() {
    _epoch++;
    _fetching = false;
  }

  void reset({bool keepSnapshot = false}) {
    pause();
    _resolvedTypes = const {};
    if (!keepSnapshot && _items.isNotEmpty) _replace(const []);
  }

  @override
  void dispose() {
    _count.dispose();
    super.dispose();
  }
}
