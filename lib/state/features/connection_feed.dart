import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../domain/connection_parser.dart';
import '../../services/mihomo_api.dart';
import '../../utils/format.dart';

class ConnectionFeed {
  ConnectionFeed({
    required MihomoApi? Function() apiProvider,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
  }) : _apiProvider = apiProvider,
       _onChanged = onChanged,
       _onToast = onToast;

  final MihomoApi? Function() _apiProvider;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;

  List<ConnectionItem> items = [];
  String filter = 'all';
  String search = '';
  int _epoch = 0;
  int _revision = 0;
  bool _fetching = false;
  String _signature = '';

  Future<void> fetch({bool silent = false}) async {
    final api = _apiProvider();
    final epoch = _epoch;
    if (api == null || _fetching) return;
    final revision = _revision;
    _fetching = true;
    try {
      final data = await api.getConnections();
      if (epoch != _epoch || revision != _revision) return;
      final parsed = parseConnections(data);
      final signature = connectionsSignature(parsed);
      if (signature != _signature) {
        _signature = signature;
        items = parsed;
        _onChanged();
      }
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
    final epoch = _epoch;
    if (api == null) return;
    try {
      await api.closeConnection(item.id);
      if (epoch != _epoch) return;
      items = items.where((c) => c.id != item.id).toList();
      _revision++;
      _signature = connectionsSignature(items);
      _onChanged();
    } catch (e) {
      if (epoch == _epoch) _onToast(errorText(e));
    }
  }

  Future<void> clear() async {
    final api = _apiProvider();
    final epoch = _epoch;
    if (api == null) return;
    try {
      await api.clearConnections();
      if (epoch != _epoch) return;
      items = [];
      _revision++;
      _signature = '';
      _onChanged();
    } catch (e) {
      if (epoch == _epoch) _onToast(errorText(e));
    }
  }

  void setFilter(String value) {
    filter = value;
    _onChanged();
  }

  void setSearch(String value) {
    search = value;
    _onChanged();
  }

  void reset() {
    _epoch++;
    _fetching = false;
    items = [];
    _signature = '';
  }
}
