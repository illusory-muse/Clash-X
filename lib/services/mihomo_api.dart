import 'package:dio/dio.dart';

import '../client/api_exception.dart';
import '../client/control_client.dart';
import '../client/runtime_snapshot.dart';
import '../models/models.dart';
import '../models/profile_catalog.dart';
import 'dio_errors.dart';
import 'loopback_http.dart' if (dart.library.io) 'loopback_http_io.dart';

export '../client/api_exception.dart';

class ProbeLeafResult {
  ProbeLeafResult({
    required this.name,
    required this.provider,
    required this.kind,
    required this.delay,
    required this.outcome,
  });

  factory ProbeLeafResult.fromJson(Map<String, dynamic> json) {
    final ref = json['ref'];
    if (ref is! Map) throw ApiException('测速响应格式不正确');
    final name = ref['name'];
    final delay = json['delay'];
    final outcome = json['outcome'];
    if (name is! String || delay is! num || outcome is! String) {
      throw ApiException('测速响应格式不正确');
    }
    return ProbeLeafResult(
      name: name,
      provider: ref['provider']?.toString() ?? '',
      kind: ref['kind']?.toString() ?? 'leaf',
      delay: delay.toInt(),
      outcome: outcome,
    );
  }

  final String name;
  final String provider;
  final String kind;
  final int delay;
  final String outcome;
}

class ProbeGroupResult {
  ProbeGroupResult({required this.name, required this.delay});

  factory ProbeGroupResult.fromJson(Map<String, dynamic> json) {
    final name = json['name'];
    final delay = json['delay'];
    if (name is! String || (delay != null && delay is! num)) {
      throw ApiException('测速响应格式不正确');
    }
    return ProbeGroupResult(name: name, delay: (delay as num?)?.toInt());
  }

  final String name;
  final int? delay;
}

class ProbeJobSnapshot {
  ProbeJobSnapshot({
    required this.id,
    required this.state,
    required this.leaves,
    required this.groups,
  });

  factory ProbeJobSnapshot.fromJson(Object? data) {
    if (data is! Map) throw ApiException('测速响应格式不正确');
    final json = Map<String, dynamic>.from(data);
    final id = json['id'];
    final state = json['state'];
    final leaves = json['leaves'];
    final groups = json['groups'];
    if (id is! String || state is! String || leaves is! List || groups is! List) {
      throw ApiException('测速响应格式不正确');
    }
    return ProbeJobSnapshot(
      id: id,
      state: state,
      leaves: [
        for (final item in leaves)
          if (item is Map)
            ProbeLeafResult.fromJson(Map<String, dynamic>.from(item)),
      ],
      groups: [
        for (final item in groups)
          if (item is Map)
            ProbeGroupResult.fromJson(Map<String, dynamic>.from(item)),
      ],
    );
  }

  final String id;
  final String state;
  final List<ProbeLeafResult> leaves;
  final List<ProbeGroupResult> groups;

  bool get running => state == 'running';
}

class MihomoApi {
  MihomoApi({required String baseUrl, required this.secret})
    : baseUrl = _normalizeBase(baseUrl) {
    _dio = Dio(
      BaseOptions(
        baseUrl: this.baseUrl,
        connectTimeout: const Duration(seconds: 4),
        receiveTimeout: const Duration(seconds: 12),
        sendTimeout: const Duration(seconds: 8),
        headers: {if (secret.isNotEmpty) 'Authorization': 'Bearer $secret'},
        validateStatus: (status) =>
            status != null && status >= 200 && status < 300,
      ),
    );
    if (secret.isNotEmpty) useLoopbackTransport(_dio);
    _dio.interceptors.add(
      InterceptorsWrapper(
        onError: (error, handler) {
          if (error.response?.statusCode == 401) {
            onUnauthorized?.call(ApiException('登录已过期', statusCode: 401));
          }
          handler.next(error);
        },
      ),
    );
  }

  final String baseUrl;
  final String secret;
  late final Dio _dio;

  void Function(ApiException error)? onUnauthorized;

  void close() {
    onUnauthorized = null;
    _dio.close(force: true);
  }

  static String _normalizeBase(String value) {
    var url = value.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  Uri wsUri(String path) {
    final base = Uri.parse(baseUrl);
    return base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '${base.path}$path',
    );
  }

  Never _fail(Object error, String fallback) {
    if (error is DioException) {
      final responseMessage = dioResponseErrorMessage(
        error,
        allowPlainText: true,
      );
      var message = responseMessage ?? fallback;
      if (responseMessage == null) {
        if (isDioTimeout(error)) {
          throw ApiException.timeout();
        } else if (error.type == DioExceptionType.connectionError) {
          message = '无法连接到内核';
        }
      }
      throw ApiException(message, statusCode: error.response?.statusCode);
    }
    throw ApiException(error.toString());
  }

  Future<String> getVersion() async {
    try {
      final res = await _controlRequest('/version', seconds: 3);
      final data = res.data;
      if (data case {'version': String version} when version.isNotEmpty) {
        return version;
      }
      throw ApiException('内核版本响应格式不正确');
    } on DioException catch (e) {
      _fail(e, '无法获取内核版本');
    }
  }

  Future<Map<String, dynamic>> getConfigs() async {
    try {
      final res = await _dio.get('/configs');
      if (res.data is! Map) throw ApiException('内核配置响应格式不正确');
      return Map<String, dynamic>.from(res.data as Map);
    } on DioException catch (e) {
      _fail(e, '获取内核配置失败');
    }
  }

  late final control = ControlClient(read: getSnapshot, send: sendCommand);

  // Dio's receive timeout restarts on incoming data. Bound the whole exchange
  // too, so a partial response cannot hold the client's only writer forever.
  // Cancelling HTTP does not undo a server-side commit. Callers reconcile it.
  Future<Response<dynamic>> _controlRequest(
    String path, {
    String method = 'GET',
    Object? data,
    Map<String, dynamic>? queryParameters,
    String? revision,
    Map<String, String>? headers,
    int seconds = 12,
  }) {
    final cancel = CancelToken();
    final timeout = Duration(seconds: seconds);
    return _dio
        .request<dynamic>(
          path,
          data: data,
          queryParameters: queryParameters,
          cancelToken: cancel,
          options: Options(
            method: method,
            headers: {
              ...?headers,
              if (revision != null) 'If-Match': '"$revision"',
            },
            receiveTimeout: timeout,
          ),
        )
        .timeout(
          timeout,
          onTimeout: () {
            cancel.cancel();
            throw ApiException.timeout();
          },
        );
  }

  Future<RuntimeSnapshot> getSnapshot() async {
    try {
      final response = await _controlRequest('/cx/v1/snapshot');
      return RuntimeSnapshot.fromJson(response.data);
    } on FormatException catch (error) {
      throw ApiException(error.message);
    } on DioException catch (error) {
      _fail(error, '读取运行快照失败');
    }
  }

  Future<ControlState> sendCommand(Map<String, dynamic> command) async {
    try {
      final response = await _controlRequest(
        '/cx/v1/runtime',
        method: 'PUT',
        data: command,
        seconds: 20,
      );
      return parseControl(response.data);
    } on DioException catch (error) {
      _fail(error, '应用运行命令失败');
    }
  }

  Future<String> patchRuntime(
    Map<String, dynamic> patch, {
    required String revision,
  }) async {
    try {
      final response = await _controlRequest(
        '/configs',
        method: 'PATCH',
        data: patch,
        revision: revision,
        seconds: 30,
      );
      final tag = response.headers.value('etag');
      final match = tag == null
          ? null
          : RegExp(r'^"([A-Za-z0-9_-]{1,128})"$').firstMatch(tag);
      if (match == null) throw ApiException('服务未确认设置版本，请刷新后重试');
      return match[1]!;
    } on DioException catch (error) {
      _fail(error, '服务器设置未保存');
    }
  }

  Future<ProfileCatalog?> getProfiles({String? revision}) async {
    try {
      final response = await _controlRequest(
        '/cx/profiles',
        // Establish the browser's HTTPS origin before opening WebSockets.
        // A reverse proxy may have replaced Host with the container address.
        headers: Uri.base.scheme == 'https'
            ? {'X-ClashX-Origin': Uri.base.origin}
            : null,
        queryParameters: {if (revision != null) 'revision': revision},
      );
      if (revision != null && response.statusCode == 204) return null;
      return ProfileCatalog.fromJson(response.data);
    } on FormatException catch (error) {
      throw ApiException(error.message);
    } on DioException catch (error) {
      _fail(error, '读取服务器配置列表失败');
    }
  }

  Future<bool> runtimeDiff({
    required String revision,
    required String profileId,
    required String payload,
  }) async {
    try {
      final response = await _controlRequest(
        '/cx/profiles/diff',
        method: 'POST',
        data: {
          'revision': revision,
          'activeProfileId': profileId,
          'payload': payload,
        },
        seconds: 30,
      );
      if (response.data case {'same': bool same}) return same;
      throw ApiException('服务器配置比较响应格式不正确');
    } on DioException catch (e) {
      _fail(e, '比较服务器配置失败');
    }
  }

  Future<String> putProfile(ProfileChange change, String? payload) async {
    try {
      final response = await _controlRequest(
        '/cx/profiles',
        method: 'PUT',
        data: change.toJson(payload),
        seconds: 45,
      );
      if (response.data case {
        'revision': String revision,
      } when revision.isNotEmpty) {
        return revision;
      }
      throw ApiException('服务器未确认配置版本，请刷新后重试');
    } on DioException catch (error) {
      _fail(error, '保存服务器配置失败');
    }
  }

  Future<Map<String, dynamic>> getProxies() async {
    try {
      final res = await _controlRequest('/proxies');
      final data = res.data;
      if (data case {'proxies': Map<String, dynamic> proxies}) {
        return proxies;
      }
      throw ApiException('节点列表响应格式不正确');
    } on DioException catch (e) {
      _fail(e, '获取节点列表失败');
    }
  }

  Future<Map<String, dynamic>> getProviderProxies() async {
    try {
      final res = await _controlRequest('/providers/proxies');
      final data = res.data;
      if (data case {'providers': Map<String, dynamic> providers}) {
        return providers;
      }
      throw ApiException('提供者节点响应格式不正确');
    } on DioException catch (e) {
      _fail(e, '获取提供者节点失败');
    }
  }

  /// Force-refreshes the running config's HTTP proxy/rule providers through
  /// the core's batch endpoint. The core bounds one download at 20s and the
  /// whole batch at 100s, so the client deadline sits just past that; a
  /// client timeout does not cancel an admitted batch on the core.
  Future<ProviderRefreshResult> refreshProviders() async {
    try {
      final res = await _controlRequest(
        '/cx/v1/providers/refresh',
        method: 'POST',
        seconds: 110,
      );
      return ProviderRefreshResult.fromJson(res.data);
    } on DioException catch (e) {
      _fail(e, '刷新 Provider 失败');
    }
  }

  Future<ProbeJobSnapshot> startProbe(
    String group, {
    String url = 'https://www.gstatic.com/generate_204',
    int timeout = 6000,
  }) async {
    try {
      final res = await _controlRequest(
        '/cx/v1/probes',
        method: 'POST',
        data: {
          'group': group,
          'url': url,
          'timeout': timeout,
          'expected': '204',
        },
        seconds: 12,
      );
      return ProbeJobSnapshot.fromJson(res.data);
    } on DioException catch (e) {
      _fail(e, '测速失败');
    }
  }

  Future<ProbeJobSnapshot> getProbe(String id) async {
    try {
      final res = await _controlRequest(
        '/cx/v1/probes/${Uri.encodeComponent(id)}',
        seconds: 12,
      );
      return ProbeJobSnapshot.fromJson(res.data);
    } on DioException catch (e) {
      _fail(e, '读取测速结果失败');
    }
  }

  Future<void> cancelProbe(String id) async {
    try {
      await _controlRequest(
        '/cx/v1/probes/${Uri.encodeComponent(id)}',
        method: 'DELETE',
        seconds: 5,
      );
    } on DioException {
      // Cancellation is best-effort; the server also aborts jobs on reload.
    } on ApiException {
      // The job may already have completed or the session may be gone.
    }
  }

  Future<int?> getProviderDelay(
    String providerName,
    String proxyName, {
    String url = 'https://www.gstatic.com/generate_204',
    int timeout = 6000,
  }) => _probeDelay(
    '/providers/proxies/${Uri.encodeComponent(providerName)}/${Uri.encodeComponent(proxyName)}/healthcheck',
    url,
    timeout,
    graceMs: 2000,
  );

  Future<void> selectProxy(
    String group,
    String name, {
    String? revision,
  }) async {
    try {
      await _controlRequest(
        '/proxies/${Uri.encodeComponent(group)}',
        method: 'PUT',
        data: {'name': name},
        revision: revision,
        seconds: 5,
      );
    } on DioException catch (e) {
      _fail(e, '切换节点失败');
    }
  }

  Future<int?> getDelay(
    String proxyName, {
    String url = 'https://www.gstatic.com/generate_204',
    int timeout = 6000,
  }) => _probeDelay(
    '/proxies/${Uri.encodeComponent(proxyName)}/delay',
    url,
    timeout,
    graceMs: 1500,
  );

  Future<int?> _probeDelay(
    String path,
    String url,
    int timeout, {
    required int graceMs,
  }) async {
    try {
      final res = await _dio.get(
        path,
        queryParameters: {'url': url, 'timeout': '$timeout', 'expected': '204'},
        options: Options(
          receiveTimeout: Duration(milliseconds: timeout + graceMs),
        ),
      );
      return switch (res.data) {
        {'delay': num delay} => delay.toInt(),
        _ => null,
      };
    } on DioException {
      return null;
    }
  }

  Future<Map<String, dynamic>> getConnections() async {
    try {
      final res = await _dio.get('/connections');
      if (res.data is Map) {
        return Map<String, dynamic>.from(res.data as Map);
      }
      return {};
    } catch (e) {
      _fail(e, '获取连接失败');
    }
  }

  Future<void> closeConnection(String id) async {
    try {
      await _dio.delete('/connections/${Uri.encodeComponent(id)}');
    } catch (e) {
      _fail(e, '断开连接失败');
    }
  }

  Future<void> clearConnections() async {
    try {
      await _dio.delete('/connections');
    } catch (e) {
      _fail(e, '清空连接失败');
    }
  }

  Future<ExitIpInfo> checkExitIp({bool direct = false}) async {
    try {
      final res = await _dio.get(
        '/cx/exit-ip',
        queryParameters: direct ? {'direct': '1'} : null,
        options: Options(receiveTimeout: const Duration(seconds: 14)),
      );
      final data = res.data;
      if (data is Map) {
        return ExitIpInfo(
          ip: data['ip']?.toString() ?? '未知',
          region: data['region']?.toString() ?? '未知地区',
        );
      }
      throw ExitIpException('出口探测返回了无效数据');
    } on DioException catch (e) {
      final message = dioResponseErrorMessage(e);
      if (message != null) throw ExitIpException(message);
      if (e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionTimeout) {
        throw ExitIpException('出口检测超时');
      }
      if (e.type == DioExceptionType.connectionError) {
        throw ExitIpException('无法连接到内核');
      }
      throw ExitIpException('出口检测失败');
    }
  }
}

/// One provider in a [ProviderRefreshResult]. [kind] is `proxy` or `rule`;
/// a proxy provider and a rule provider may share a name.
class ProviderRefreshEntry {
  const ProviderRefreshEntry({required this.kind, required this.name});

  final String kind;
  final String name;
}

class ProviderRefreshFailure extends ProviderRefreshEntry {
  const ProviderRefreshFailure({
    required super.kind,
    required super.name,
    required this.reason,
  });

  /// One of `download`, `parse`, `write`, `unsupported`. The core never
  /// returns raw error text, which could carry a provider URL or token.
  final String reason;
}

/// Outcome of a forced provider refresh. `aborted` entries were not applied
/// because the config changed or the core stopped mid-refresh; they are not
/// failures and the caller keeps the refresh intent pending.
class ProviderRefreshResult {
  const ProviderRefreshResult({
    this.updated = const [],
    this.failed = const [],
    this.aborted = const [],
  });

  final List<ProviderRefreshEntry> updated;
  final List<ProviderRefreshFailure> failed;
  final List<ProviderRefreshEntry> aborted;

  static ProviderRefreshResult fromJson(Object? data) {
    if (data is! Map) {
      throw ApiException('Provider 刷新响应格式不正确');
    }
    List<T> entries<T>(
      String key,
      T Function(String kind, String name, Object? reason) build,
    ) {
      final raw = data[key];
      if (raw is! List) {
        throw ApiException('Provider 刷新响应格式不正确');
      }
      return [
        for (final entry in raw)
          if (entry case {'kind': String kind, 'name': String name})
            build(kind, name, entry['reason'])
          else
            throw ApiException('Provider 刷新响应格式不正确'),
      ];
    }

    return ProviderRefreshResult(
      updated: entries(
        'updated',
        (kind, name, _) => ProviderRefreshEntry(kind: kind, name: name),
      ),
      failed: entries(
        'failed',
        (kind, name, reason) => ProviderRefreshFailure(
          kind: kind,
          name: name,
          reason: reason is String ? reason : 'download',
        ),
      ),
      aborted: entries(
        'aborted',
        (kind, name, _) => ProviderRefreshEntry(kind: kind, name: name),
      ),
    );
  }
}
