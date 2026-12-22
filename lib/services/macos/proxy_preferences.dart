part of 'system_proxy.dart';

// All CF objects are opaque pointers. Only Create/Copy results are owned;
// Get results are borrowed until their containing object is released.
typedef _Ref = Pointer<Void>;

DynamicLibrary _framework(String name) =>
    DynamicLibrary.open('/System/Library/Frameworks/$name.framework/$name');

final _sc = _framework('SystemConfiguration');
final _cf = _framework('CoreFoundation');
final _security = _framework('Security');

class _Preferences {
  _Preferences(this.arena);
  final Arena arena;
  static const _utf8 = 0x08000100;
  static const _int32 = 3; // kCFNumberSInt32Type

  void _check(bool ok) {
    if (!ok) throw CoreException('无法读取或修改 macOS 网络服务，请检查授权后重试');
  }

  _Ref _own(_Ref value) {
    _check(value != nullptr);
    arena.onReleaseAll(
      () => _cf.lookupFunction<Void Function(_Ref), void Function(_Ref)>(
        'CFRelease',
      )(value),
    );
    return value;
  }

  _Ref _string(String value) => _own(
    _cf.lookupFunction<
      _Ref Function(_Ref, Pointer<Utf8>, Uint32),
      _Ref Function(_Ref, Pointer<Utf8>, int)
    >('CFStringCreateWithCString')(
      nullptr,
      value.toNativeUtf8(allocator: arena),
      _utf8,
    ),
  );

  String _text(_Ref value) {
    _check(value != nullptr);
    final buffer = arena<Uint8>(4096).cast<Utf8>();
    _check(
      _cf.lookupFunction<
            Uint8 Function(_Ref, Pointer<Utf8>, IntPtr, Uint32),
            int Function(_Ref, Pointer<Utf8>, int, int)
          >('CFStringGetCString')(value, buffer, 4096, _utf8) !=
          0,
    );
    return buffer.toDartString();
  }

  _Ref _number(int value) => _own(
    _cf.lookupFunction<
      _Ref Function(_Ref, IntPtr, Pointer<Int32>),
      _Ref Function(_Ref, int, Pointer<Int32>)
    >('CFNumberCreate')(nullptr, _int32, arena<Int32>()..value = value),
  );

  _Ref _emptyDictionary() => _own(
    _cf.lookupFunction<
      _Ref Function(_Ref, IntPtr, _Ref, _Ref),
      _Ref Function(_Ref, int, _Ref, _Ref)
    >('CFDictionaryCreateMutable')(
      nullptr,
      0,
      _cf.lookup<Uint8>('kCFTypeDictionaryKeyCallBacks').cast(),
      _cf.lookup<Uint8>('kCFTypeDictionaryValueCallBacks').cast(),
    ),
  );

  _Ref _get(_Ref config, String key) =>
      _cf.lookupFunction<_Ref Function(_Ref, _Ref), _Ref Function(_Ref, _Ref)>(
        'CFDictionaryGetValue',
      )(config, _string(key));

  Object? _value(_Ref config, String key) {
    final ref = _get(config, key);
    if (ref == nullptr) return null;
    final text = key.endsWith('Proxy');
    final type = _cf.lookupFunction<UintPtr Function(_Ref), int Function(_Ref)>(
      'CFGetTypeID',
    )(ref);
    _check(
      type ==
          _cf.lookupFunction<UintPtr Function(), int Function()>(
            text ? 'CFStringGetTypeID' : 'CFNumberGetTypeID',
          )(),
    );
    if (text) return _text(ref);
    final number = arena<Int32>();
    _check(
      _cf.lookupFunction<
            Uint8 Function(_Ref, IntPtr, Pointer<Int32>),
            int Function(_Ref, int, Pointer<Int32>)
          >('CFNumberGetValue')(ref, _int32, number) !=
          0,
    );
    return number.value;
  }

  _Ref _open(bool write) {
    final name = _string('Clash-X');
    if (!write) {
      return _own(
        _sc.lookupFunction<
          _Ref Function(_Ref, _Ref, _Ref),
          _Ref Function(_Ref, _Ref, _Ref)
        >('SCPreferencesCreate')(nullptr, name, nullptr),
      );
    }
    final auth = arena<_Ref>();
    _check(
      _security.lookupFunction<
            Int32 Function(_Ref, _Ref, Uint32, Pointer<_Ref>),
            int Function(_Ref, _Ref, int, Pointer<_Ref>)
          >('AuthorizationCreate')(nullptr, nullptr, 0, auth) ==
          0,
    );
    arena.onReleaseAll(
      () =>
          _security.lookupFunction<
            Int32 Function(_Ref, Uint32),
            int Function(_Ref, int)
          >('AuthorizationFree')(auth.value, 0),
    );
    final prefs = _own(
      _sc.lookupFunction<
        _Ref Function(_Ref, _Ref, _Ref, _Ref),
        _Ref Function(_Ref, _Ref, _Ref, _Ref)
      >('SCPreferencesCreateWithAuthorization')(
        nullptr,
        name,
        nullptr,
        auth.value,
      ),
    );
    _check(
      _sc.lookupFunction<Uint8 Function(_Ref, Uint8), int Function(_Ref, int)>(
            'SCPreferencesLock',
          )(prefs, 0) !=
          0,
    );
    arena.onReleaseAll(() => _call('SCPreferencesUnlock', prefs));
    return prefs;
  }

  bool _call(String method, _Ref ref) =>
      _sc.lookupFunction<Uint8 Function(_Ref), int Function(_Ref)>(method)(
        ref,
      ) !=
      0;

  _Ref _object(String method, _Ref ref) =>
      _sc.lookupFunction<_Ref Function(_Ref), _Ref Function(_Ref)>(method)(ref);

  Iterable<_Ref> _services(_Ref prefs, Set<String>? ids) sync* {
    if (ids != null) {
      // A service may have been disabled, renamed or moved to another location.
      // Never match it by display name, or modify a newly added service.
      for (final id in ids) {
        final service = _sc
            .lookupFunction<
              _Ref Function(_Ref, _Ref),
              _Ref Function(_Ref, _Ref)
            >('SCNetworkServiceCopy')(prefs, _string(id));
        if (service == nullptr) {
          _check(
            _sc.lookupFunction<Int32 Function(), int Function()>('SCError')() ==
                1004,
          ); // kSCStatusNoKey
          continue;
        }
        yield _own(service);
      }
      return;
    }
    final location = _own(_object('SCNetworkSetCopyCurrent', prefs));
    final array = _own(_object('SCNetworkSetCopyServices', location));
    final count = _cf.lookupFunction<IntPtr Function(_Ref), int Function(_Ref)>(
      'CFArrayGetCount',
    )(array);
    for (var index = 0; index < count; index++) {
      final service = _cf
          .lookupFunction<
            _Ref Function(_Ref, IntPtr),
            _Ref Function(_Ref, int)
          >('CFArrayGetValueAtIndex')(array, index);
      if (_call('SCNetworkServiceGetEnabled', service)) yield service;
    }
  }

  ProxyServices access(
    Set<String>? ids, {
    ProxyServices? expected,
    ProxyServices? next,
  }) {
    final prefs = _open(next != null);
    final result = <String, ProxyValues>{};
    final proxies = _string('Proxies');
    final backend = MacProxy();
    for (final service in _services(prefs, ids)) {
      final id = _text(_object('SCNetworkServiceGetServiceID', service));
      final protocol = _sc
          .lookupFunction<_Ref Function(_Ref, _Ref), _Ref Function(_Ref, _Ref)>(
            'SCNetworkServiceCopyProtocol',
          )(service, proxies);
      if (protocol == nullptr && ids == null) continue;
      _own(protocol);
      if (ids == null && !_call('SCNetworkProtocolGetEnabled', protocol)) {
        continue;
      }
      final existing = _object('SCNetworkProtocolGetConfiguration', protocol);
      // A newly enabled service can have a Proxies protocol but no dictionary yet.
      final config = existing == nullptr ? _emptyDictionary() : existing;
      final protected = {
        for (final name in MacProxy._protocols)
          if (_get(config, '${name}User') != nullptr ||
              _get(config, '${name}Password') != nullptr)
            '${name}Proxy',
      };
      // Never take over authenticated endpoints. During restore, mark only
      // the externally edited protocols as no longer ours, without reading secrets.
      if (ids == null) checkProxyState(protected.isEmpty);
      final current = result[id] = {
        for (final key in [
          ...backend.mode,
          ...backend.endpoints.expand((group) => group),
        ])
          key: protected.contains(key)
              ? MacProxyEndpoint.authenticated
              : _value(config, key),
      };
      if (next == null) continue;
      checkProxyUnchanged(mapEquals(current, expected![id]));
      final copy = _own(
        _cf.lookupFunction<
          _Ref Function(_Ref, IntPtr, _Ref),
          _Ref Function(_Ref, int, _Ref)
        >('CFDictionaryCreateMutableCopy')(nullptr, 0, config),
      );
      // Preserve PAC URLs, exceptions, FTP, etc., even if modified while active.
      for (final key in current.keys) {
        final value = next[id]![key];
        if (value == current[key]) continue;
        checkProxyUnchanged(!protected.contains(key));
        if (value == null) {
          _cf.lookupFunction<
            Void Function(_Ref, _Ref),
            void Function(_Ref, _Ref)
          >('CFDictionaryRemoveValue')(copy, _string(key));
        } else {
          _cf.lookupFunction<
            Void Function(_Ref, _Ref, _Ref),
            void Function(_Ref, _Ref, _Ref)
          >('CFDictionarySetValue')(
            copy,
            _string(key),
            value is int ? _number(value) : _string(value as String),
          );
        }
      }
      _check(
        _sc.lookupFunction<
              Uint8 Function(_Ref, _Ref),
              int Function(_Ref, _Ref)
            >('SCNetworkProtocolSetConfiguration')(protocol, copy) !=
            0,
      );
    }
    if (next != null) {
      checkProxyUnchanged(result.length == next.length);
      _check(_call('SCPreferencesCommitChanges', prefs));
      _check(_call('SCPreferencesApplyChanges', prefs));
    }
    return result;
  }
}
