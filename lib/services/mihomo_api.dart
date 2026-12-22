import 'package:dio/dio.dart';

import '../models/models.dart';
import '../models/profile_catalog.dart';
import 'dio_errors.dart';
import 'loopback_http.dart' if (dart.library.io) 'loopback_http_io.dart';

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode}) : isTimeout = false;
  ApiException.timeout()
    : message = '请求超时',
      statusCode = null,
      isTimeout = true;
  final bool isTimeout;
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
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

  Uri wsUri(String path, [Map<String, String>? query]) {
    final base = Uri.parse(baseUrl);
    final basePath = base.path.replaceAll(RegExp(r'/+$'), '');
    final params = <String, String>{
      ...?query,
      if (secret.isNotEmpty) 'token': secret,
    };
    return base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '$basePath$path',
      queryParameters: params.isEmpty ? null : params,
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
      final res = await _dio.get(
        '/version',
        options: Options(receiveTimeout: const Duration(seconds: 3)),
      );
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

  Future<void> patchConfigs(Map<String, dynamic> patch) async {
    try {
      await _dio.patch('/configs', data: patch);
    } catch (e) {
      _fail(e, '更新内核设置失败');
    }
  }

  Future<String> patchRuntime(
    Map<String, dynamic> patch, {
    required String revision,
  }) async {
    try {
      final response = await _dio.patch(
        '/configs',
        data: patch,
        options: Options(
          headers: {'If-Match': '"$revision"'},
          receiveTimeout: const Duration(seconds: 30),
        ),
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
      final response = await _dio.get(
        '/cx/profiles',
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

  Future<String> putProfile(ProfileChange change, String? payload) async {
    try {
      final response = await _dio.put(
        '/cx/profiles',
        data: change.toJson(payload),
        options: Options(receiveTimeout: const Duration(seconds: 45)),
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

  Future<void> putConfigsPayload(String payload) async {
    try {
      await _dio.put(
        '/configs',
        queryParameters: {'force': 'true'},
        data: {'payload': payload},
        options: Options(receiveTimeout: const Duration(seconds: 20)),
      );
    } catch (e) {
      _fail(e, '应用配置失败');
    }
  }

  Future<Map<String, dynamic>> getProxies() async {
    try {
      final res = await _dio.get('/proxies');
      final data = res.data;
      if (data is Map && data['proxies'] is Map) {
        return Map<String, dynamic>.from(data['proxies'] as Map);
      }
      return {};
    } catch (e) {
      _fail(e, '获取节点列表失败');
    }
  }

  Future<Map<String, dynamic>> getProviderProxies() async {
    try {
      final res = await _dio.get('/providers/proxies');
      final data = res.data;
      if (data is Map && data['providers'] is Map) {
        return Map<String, dynamic>.from(data['providers'] as Map);
      }
      return {};
    } catch (e) {
      if (e is DioException && e.response?.statusCode == 404) return {};
      _fail(e, '获取提供者节点失败');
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

  Future<void> selectProxy(String group, String name) async {
    try {
      await _dio.put(
        '/proxies/${Uri.encodeComponent(group)}',
        data: {'name': name},
      );
    } catch (e) {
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

  Future<Map<String, dynamic>?> getCxInfo() async {
    try {
      final res = await _dio.get(
        '/cx/info',
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );
      if (res.data is Map) {
        return Map<String, dynamic>.from(res.data as Map);
      }
      return null;
    } catch (_) {
      return null;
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
      final code = e.response?.statusCode;
      if (code == 404) {
        throw ExitIpException('该后端不支持出口检测');
      }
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
