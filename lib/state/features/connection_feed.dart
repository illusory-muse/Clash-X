import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/connection_parser.dart';
import '../../services/mihomo_api.dart';

class ConnectionFeed {
  ConnectionFeed({
    required MihomoApi? Function() apiProvider,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    required String Function(Object error) describeError,
  }) : _apiProvider = apiProvider,
       _onChanged = onChanged,
       _onToast = onToast,
       _describeError = describeError;

  final MihomoApi? Function() _apiProvider;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final String Function(Object error) _describeError;

  List<ConnectionItem> items = [];
  String filter = 'all';
  String search = '';
  bool _fetching = false;
  String _signature = '';

  Future<void> fetch({bool silent = false}) async {
    final api = _apiProvider();
    if (api == null || _fetching) return;
    _fetching = true;
    try {
      final data = await api.getConnections();
      final parsed = parseConnections(data);
      final signature = connectionsSignature(parsed);
      if (signature != _signature) {
        _signature = signature;
        items = parsed;
        _onChanged();
      }
    } catch (e, st) {
      debugPrint('fetchConnections failed: $e\n$st');
      if (!silent) _onToast(_describeError(e));
    } finally {
      _fetching = false;
    }
  }

  Future<void> close(ConnectionItem item) async {
    final api = _apiProvider();
    if (api == null) return;
    try {
      await api.closeConnection(item.id);
      items = items.where((c) => c.id != item.id).toList();
      _signature = '';
      _onChanged();
      _onToast('已断开连接');
    } catch (e) {
      _onToast(_describeError(e));
    }
  }

  Future<void> clear() async {
    final api = _apiProvider();
    if (api == null) return;
    try {
      await api.clearConnections();
      items = [];
      _signature = '';
      _onChanged();
      _onToast('已清空全部连接');
    } catch (e) {
      _onToast(_describeError(e));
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
    items = [];
    _signature = '';
  }
}
