import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'darwin_bound_http.dart';
import 'json_comment_stripper.dart';

/// Host lookup callback signature (injectable for deterministic unit tests).
typedef HostLookupFn = Future<List<InternetAddress>> Function(String host);

/// Physical IPv4 interface descriptor.
typedef PhysicalInterfaceInfo = ({String name, InternetAddress address});

/// Physical interface discovery callback (injectable for unit tests).
typedef PhysicalInterfacesFn = Future<List<PhysicalInterfaceInfo>> Function();

/// Darwin `IP_BOUND_IF` HTTP fetch callback (injectable for unit tests).
typedef DarwinBoundFetchFn = Future<DarwinRawHttpResponse> Function({
  required String ip,
  required int port,
  required String hostHeader,
  required String pathAndQuery,
  required String interfaceName,
  required Map<String, String> headers,
  Duration connectTimeout,
  Duration receiveTimeout,
});

/// Darwin `IP_BOUND_IF` HTTPS (TLS 1.3 + SNI) fetch callback (injectable for unit tests).
typedef DarwinBoundTlsFetchFn = Future<DarwinRawHttpResponse> Function({
  required String ip,
  required int port,
  required String hostHeader,
  required String tlsHost,
  required String pathAndQuery,
  required String interfaceName,
  required Map<String, String> headers,
  Duration connectTimeout,
  Duration receiveTimeout,
});

class _DohCacheEntry {
  _DohCacheEntry({
    required this.ips,
    required this.expiresAt,
  });

  final List<String> ips;
  final DateTime expiresAt;
  int cursor = 0;

  bool get isNegative => ips.isEmpty;
}

class _WorkingBypassProfile {
  const _WorkingBypassProfile({
    required this.ip,
    required this.userAgent,
    required this.expiresAt,
    this.sourceAddress,
    this.useDarwinBoundIf = false,
    this.useSystemProxy = false,
    this.boundInterfaceName,
  });

  final String ip;
  final String userAgent;
  final DateTime expiresAt;
  final InternetAddress? sourceAddress;
  final bool useDarwinBoundIf;
  final bool useSystemProxy;
  final String? boundInterfaceName;
}

/// 3-layer zero-config DNS-over-HTTPS & physical NIC bypass resolver:
/// 1. **Layer 1 (`findProxy = DIRECT`)**: All DoH & bypass `Dio` clients ignore
///    OS HTTP proxy ports (immune to Shadowrocket/Surge/Clash HTTP sniffing),
///    resolving via `dns.alidns.com` (with `edns_client_subnet` + `doh.pub` +
///    `223.5.5.5` fallback).
/// 2. **Layer 2 (`sourceAddress` binding)**: On all platforms, binds
///    `HttpClient.connectionFactory` (`Socket.startConnect`) to an active
///    physical LAN/cellular IPv4 interface (`en0`/`pdp_ip0`/`wlan0`/`eth*`)
///    to bypass TUN routing hijacks without FFI.
/// 3. **Layer 3 (Darwin `IP_BOUND_IF = 25`)**: On iOS / macOS, if Layer 2 still
///    hits `utun` (`567`/timeout), falls back to non-blocking POSIX socket in
///    `Isolate.run` bound to `en0`/`pdp_ip0` at the XNU kernel layer and caches
///    the working profile for 10 minutes.
class DohResolver {
  DohResolver({
    Dio? directDio,
    Dio? systemDio,
    Dio? dohDio,
    HostLookupFn? lookupHost,
    PhysicalInterfacesFn? discoverInterfaces,
    DarwinBoundFetchFn? darwinBoundFetch,
    DarwinBoundTlsFetchFn? darwinBoundTlsFetch,
    bool? enableDarwinBoundIf,
    DateTime Function()? clock,
  })  : _hasCustomDirectDio = directDio != null,
        _hasCustomSystemDio = systemDio != null,
        _hasCustomDiscoverInterfaces = discoverInterfaces != null,
        _customDirectDio = directDio,
        _customSystemDio = systemDio,
        _customDohDio = dohDio,
        _lookupHost = lookupHost ??
            ((host) => InternetAddress.lookup(host)
                .timeout(const Duration(milliseconds: 1200))),
        _discoverInterfaces =
            discoverInterfaces ?? discoverPhysicalIpv4Interfaces,
        _darwinBoundFetch = darwinBoundFetch ??
            ((enableDarwinBoundIf ?? (Platform.isIOS || Platform.isMacOS))
                ? DarwinBoundHttp.fetch
                : null),
        _darwinBoundTlsFetch = darwinBoundTlsFetch ??
            ((enableDarwinBoundIf ?? (Platform.isIOS || Platform.isMacOS))
                ? DarwinBoundHttp.fetchTls
                : null),
        _clock = clock ?? DateTime.now;

  /// Shared default singleton resolver with pooled sockets & unified DoH cache.
  static final DohResolver shared = DohResolver();

  static final Dio _sharedDirectDio = _createDirectDio();
  static final Dio _sharedSystemDio = _createSystemDio();
  static final Dio _sharedDohDio = _createDohDio();
  static HttpOverrides? _cachedOverrides;
  static Dio? _overridesDirectDio;
  static Dio? _overridesSystemDio;
  static Dio? _overridesDohDio;

  static void _syncOverridesStatic() {
    final current = HttpOverrides.current;
    if (current == null) return;
    if (identical(_cachedOverrides, current)) return;
    _overridesDirectDio?.close(force: true);
    _overridesSystemDio?.close(force: true);
    _overridesDohDio?.close(force: true);
    _cachedOverrides = current;
    _overridesDirectDio = _createDirectDio();
    _overridesSystemDio = _createSystemDio();
    _overridesDohDio = _createDohDio();
  }

  static const String alidnsResolveUrl = 'https://dns.alidns.com/resolve';
  static const String alidnsDirectIpUrl = 'https://223.5.5.5/resolve';
  static const String dohPubResolveUrl = 'https://doh.pub/resolve';
  static const String defaultChinaEcs = '223.5.5.0/24';

  static const String defaultUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static const String compatUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKlt/537.36 '
      '(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';

  static const Duration cacheTtl = Duration(minutes: 10);
  static const Duration negativeCacheTtl = Duration(seconds: 45);
  static const Duration fakeIpCacheTtl = Duration(seconds: 60);
  static const Duration interfaceCacheTtl = Duration(seconds: 15);
  static const int maxIpsToTry = 4;
  static const int maxCachedHosts = 512;
  static const int maxBoundDios = 8;
  static const int maxSniIpDios = 32;

  static const List<String> _virtualIfacePrefixes = [
    'utun',
    'tun',
    'tap',
    'ppp',
    'wg',
    'ipsec',
    'lo',
    'awdl',
    'llw',
    'bridge',
    'anpi',
    'ap',
    'veth',
    'docker',
    'vmnet',
    'vbox',
    'zt',
    'tailscale',
    'gif',
    'stf',
  ];

  final bool _hasCustomDirectDio;
  final bool _hasCustomSystemDio;
  final bool _hasCustomDiscoverInterfaces;
  final Dio? _customDirectDio;
  final Dio? _customSystemDio;
  final Dio? _customDohDio;
  HttpOverrides? _instanceLastOverrides;

  void _syncInstanceOverridesIfNeeded() {
    final current = HttpOverrides.current;
    if (identical(_instanceLastOverrides, current)) return;
    _instanceLastOverrides = current;
    if (!_hasCustomDirectDio && !_hasCustomSystemDio && _customDohDio == null) {
      _ipCache.clear();
      _fakeIpCache.clear();
      _workingProfiles.clear();
      for (final d in _boundDios.values) {
        d.close(force: true);
      }
      _boundDios.clear();
      for (final d in _sniIpDios.values) {
        d.close(force: true);
      }
      _sniIpDios.clear();
    }
  }

  Dio get _directDio {
    if (_customDirectDio != null) return _customDirectDio;
    _syncInstanceOverridesIfNeeded();
    if (HttpOverrides.current == null) return _sharedDirectDio;
    _syncOverridesStatic();
    return _overridesDirectDio!;
  }

  Dio get _systemDio {
    if (_customSystemDio != null) return _customSystemDio;
    _syncInstanceOverridesIfNeeded();
    if (HttpOverrides.current == null) return _sharedSystemDio;
    _syncOverridesStatic();
    return _overridesSystemDio!;
  }

  Dio get _dohDio {
    if (_customDohDio != null) return _customDohDio;
    _syncInstanceOverridesIfNeeded();
    if (HttpOverrides.current == null) return _sharedDohDio;
    _syncOverridesStatic();
    return _overridesDohDio!;
  }
  final HostLookupFn _lookupHost;
  final PhysicalInterfacesFn _discoverInterfaces;
  final DarwinBoundFetchFn? _darwinBoundFetch;
  final DarwinBoundTlsFetchFn? _darwinBoundTlsFetch;
  final DateTime Function() _clock;

  final LinkedHashMap<String, _DohCacheEntry> _ipCache = LinkedHashMap();
  final Map<String, Future<List<String>>> _inFlightResolveA = {};
  final LinkedHashMap<String, ({bool hijacked, DateTime expiresAt})>
      _fakeIpCache = LinkedHashMap();
  final Map<String, Future<bool>> _inFlightFakeIp = {};
  final LinkedHashMap<String, _WorkingBypassProfile> _workingProfiles =
      LinkedHashMap();
  final LinkedHashMap<String, Dio> _boundDios = LinkedHashMap();
  final LinkedHashMap<String, Dio> _sniIpDios = LinkedHashMap();

  List<PhysicalInterfaceInfo>? _cachedInterfaces;
  DateTime? _interfacesExpiresAt;
  Future<List<PhysicalInterfaceInfo>>? _inFlightInterfaces;

  static Dio _createSystemDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 5),
        sendTimeout: const Duration(seconds: 3),
        followRedirects: false,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()
        ..idleTimeout = const Duration(seconds: 20)
        ..maxConnectionsPerHost = 6,
    );
    return dio;
  }

  static Dio _createDirectDio({InternetAddress? sourceAddress}) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(milliseconds: 2800),
        receiveTimeout: const Duration(seconds: 6),
        sendTimeout: const Duration(milliseconds: 2800),
        followRedirects: false,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient()
          ..idleTimeout = const Duration(seconds: 20)
          ..maxConnectionsPerHost = 6;
        client.findProxy = (_) => 'DIRECT';
        if (sourceAddress != null) {
          client.connectionFactory = (uri, proxyHost, proxyPort) async {
            final port =
                uri.port > 0 ? uri.port : (uri.scheme == 'https' ? 443 : 80);
            final task = await Socket.startConnect(
              uri.host,
              port,
              sourceAddress: sourceAddress,
            );
            if (uri.scheme.toLowerCase() == 'https') {
              return ConnectionTask.fromSocket(
                task.socket.then(
                  (sock) => SecureSocket.secure(sock, host: uri.host),
                ),
                task.cancel,
              );
            }
            return task;
          };
        }
        return client;
      },
    );
    return dio;
  }

  /// Creates a `Dio` instance whose `HttpClient.connectionFactory` dials the
  /// DoH-resolved [ip] directly (optionally bound to physical [sourceAddress],
  /// e.g. `pdp_ip0` `100.64.x.x` or `en0`), while preserving the original
  /// `https://domain/...` TLS SNI and certificate verification via
  /// `SecureSocket.secure(..., host: uri.host)`.
  static Dio createSniIpDio({
    required String host,
    required String ip,
    InternetAddress? sourceAddress,
  }) {
    final targetHostLower = host.trim().toLowerCase();
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(milliseconds: 2800),
        receiveTimeout: const Duration(seconds: 6),
        sendTimeout: const Duration(milliseconds: 2800),
        followRedirects: false,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient()
          ..idleTimeout = const Duration(seconds: 20)
          ..maxConnectionsPerHost = 6;
        client.findProxy = (_) => 'DIRECT';
        client.connectionFactory = (uri, proxyHost, proxyPort) async {
          final port =
              uri.port > 0 ? uri.port : (uri.scheme == 'https' ? 443 : 80);
          final connectTarget =
              uri.host.toLowerCase() == targetHostLower ? ip : uri.host;
          final task = await Socket.startConnect(
            connectTarget,
            port,
            sourceAddress: sourceAddress,
          );
          if (uri.scheme.toLowerCase() == 'https') {
            return ConnectionTask.fromSocket(
              task.socket.then(
                (sock) => SecureSocket.secure(sock, host: uri.host),
              ),
              task.cancel,
            );
          }
          return task;
        };
        return client;
      },
    );
    return dio;
  }

  static Dio _createDohDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 3),
        sendTimeout: const Duration(seconds: 3),
        responseType: ResponseType.plain,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 400,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()
        ..findProxy = ((_) => 'DIRECT')
        ..idleTimeout = const Duration(seconds: 30)
        ..maxConnectionsPerHost = 4,
    );
    return dio;
  }

  Dio _getBoundDio(InternetAddress sourceAddress) {
    final key = sourceAddress.address;
    final existing = _boundDios.remove(key);
    if (existing != null) {
      _boundDios[key] = existing;
      return existing;
    }
    while (_boundDios.length >= maxBoundDios) {
      final oldestKey = _boundDios.keys.first;
      final evicted = _boundDios.remove(oldestKey);
      evicted?.close();
    }
    final created = _createDirectDio(sourceAddress: sourceAddress);
    _boundDios[key] = created;
    return created;
  }

  Dio _getSniIpDio({
    required String host,
    required String ip,
    InternetAddress? sourceAddress,
  }) {
    final key = '${host.toLowerCase()}|$ip|${sourceAddress?.address ?? ""}';
    final existing = _sniIpDios.remove(key);
    if (existing != null) {
      _sniIpDios[key] = existing;
      return existing;
    }
    while (_sniIpDios.length >= maxSniIpDios) {
      final oldestKey = _sniIpDios.keys.first;
      final evicted = _sniIpDios.remove(oldestKey);
      evicted?.close();
    }
    final created = createSniIpDio(
      host: host,
      ip: ip,
      sourceAddress: sourceAddress,
    );
    _sniIpDios[key] = created;
    return created;
  }

  void _putIpCache(String key, _DohCacheEntry entry) {
    _ipCache.remove(key);
    _ipCache[key] = entry;
    while (_ipCache.length > maxCachedHosts) {
      _ipCache.remove(_ipCache.keys.first);
    }
  }

  void _putWorkingProfile(String hostKey, _WorkingBypassProfile profile) {
    _workingProfiles.remove(hostKey);
    _workingProfiles[hostKey] = profile;
    while (_workingProfiles.length > maxCachedHosts) {
      _workingProfiles.remove(_workingProfiles.keys.first);
    }
  }

  Future<List<PhysicalInterfaceInfo>> _getPhysicalInterfacesCached() async {
    final now = _clock();
    final cached = _cachedInterfaces;
    final exp = _interfacesExpiresAt;
    if (cached != null && exp != null && now.isBefore(exp)) {
      return cached;
    }
    final existing = _inFlightInterfaces;
    if (existing != null) return existing;

    final future = _discoverInterfaces();
    _inFlightInterfaces = future;
    try {
      final res = await future;
      _cachedInterfaces = res;
      _interfacesExpiresAt = _clock().add(interfaceCacheTtl);
      return res;
    } finally {
      if (identical(_inFlightInterfaces, future)) {
        _inFlightInterfaces = null;
      }
    }
  }

  /// Zero-allocation IPv4 literal parser returning packed 32-bit unsigned int
  /// `(b0 << 24) | (b1 << 16) | (b2 << 8) | b3`, or `-1` when invalid.
  static int _tryParseIpv4Packed(String raw) {
    var start = 0;
    var end = raw.length;
    while (start < end && raw.codeUnitAt(start) <= 0x20) {
      start++;
    }
    while (end > start && raw.codeUnitAt(end - 1) <= 0x20) {
      end--;
    }
    final len = end - start;
    if (len < 7 || len > 15) return -1;

    var packed = 0;
    var octet = 0;
    var digits = 0;
    var dots = 0;

    for (var i = start; i < end; i++) {
      final c = raw.codeUnitAt(i);
      if (c >= 0x30 && c <= 0x39) {
        octet = octet * 10 + (c - 0x30);
        digits++;
        if (digits > 3 || octet > 255) return -1;
      } else if (c == 0x2E /* . */) {
        if (digits == 0 || dots >= 3) return -1;
        packed = (packed << 8) | octet;
        octet = 0;
        digits = 0;
        dots++;
      } else {
        return -1;
      }
    }
    if (dots != 3 || digits == 0) return -1;
    return (packed << 8) | octet;
  }

  /// Returns `true` when [ip] is a valid local IPv4 address for a physical
  /// network interface (`en0`, `pdp_ip0`, `wlan0`, `eth*`).
  /// Crucially preserves `100.64.0.0/10` (RFC 6598 CGNAT) used by Chinese
  /// 4G/5G/5GA mobile carriers on `pdp_ip0`, while rejecting loopback,
  /// link-local, multicast, and VPN Fake-IP pools (`198.18.0.0/15`, `240.0.0.0/4`).
  static bool isUsablePhysicalInterfaceIp(String ip) {
    final packed = _tryParseIpv4Packed(ip);
    if (packed < 0) return false;
    final b0 = (packed >> 24) & 0xFF;
    final b1 = (packed >> 16) & 0xFF;
    if (b0 == 0 || b0 == 127) return false;
    if (b0 == 169 && b1 == 254) return false;
    if (b0 == 198 && (b1 == 18 || b1 == 19)) return false;
    if (b0 >= 224) return false;
    return true;
  }

  /// Filters and priority-ranks raw IPv4 interface records, excluding virtual
  /// VPN/tunnel adapters (`utun*`, `tun*`, `wg*`, etc.) while retaining
  /// cellular CGNAT interfaces like `pdp_ip0` (`100.64.x.x`).
  static List<PhysicalInterfaceInfo> filterPhysicalIpv4Interfaces(
    Iterable<PhysicalInterfaceInfo> rawInterfaces,
  ) {
    final candidates = <PhysicalInterfaceInfo>[];
    for (final entry in rawInterfaces) {
      final nameLower = entry.name.trim().toLowerCase();
      if (nameLower.isEmpty) continue;
      if (_virtualIfacePrefixes.any(nameLower.startsWith)) continue;
      if (entry.address.type != InternetAddressType.IPv4) continue;
      final ip = entry.address.address.trim();
      if (!isUsablePhysicalInterfaceIp(ip)) continue;
      candidates.add(entry);
    }
    candidates.sort(
      (a, b) => _ifaceRank(a.name).compareTo(_ifaceRank(b.name)),
    );
    return candidates;
  }

  /// Discovers active physical IPv4 interfaces (excluding VPN `utun`/`tun`/`wg`,
  /// loopback, link-local, and Fake-IP ranges, while preserving 5G/4G CGNAT
  /// `100.64.0.0/10` on `pdp_ip0`), ordered by priority
  /// (`en0` -> `pdp_ip0` -> `wlan0` -> `eth*` -> others).
  static Future<List<PhysicalInterfaceInfo>> discoverPhysicalIpv4Interfaces() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final flattened = <PhysicalInterfaceInfo>[];
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          flattened.add((name: iface.name, address: addr));
        }
      }
      return filterPhysicalIpv4Interfaces(flattened);
    } catch (_) {
      return const [];
    }
  }

  static int _ifaceRank(String name) {
    final lower = name.trim().toLowerCase();
    if (lower == 'en0') return 0;
    if (lower == 'pdp_ip0') return 1;
    if (lower == 'wlan0') return 2;
    if (lower.startsWith('eth')) return 3;
    if (lower == 'en1') return 4;
    if (lower.contains('wi-fi') || lower.contains('wifi')) return 5;
    if (lower.contains('ethernet')) return 6;
    if (lower.startsWith('en')) return 7;
    if (lower.startsWith('pdp_ip')) return 8;
    return 20;
  }

  /// Returns true when [ip] falls inside common VPN/TUN Fake-IP CIDRs:
  /// - `198.18.0.0/15` (Clash / Mihomo)
  /// - `240.0.0.0/4` (Shadowrocket / Surge / Loon / Quantumult X)
  /// - `100.64.0.0/10` (CGNAT / VPN TUN)
  static bool isFakeIp(String ip) {
    final packed = _tryParseIpv4Packed(ip);
    if (packed < 0) return false;
    final b0 = (packed >> 24) & 0xFF;
    final b1 = (packed >> 16) & 0xFF;
    if (b0 == 198 && (b1 == 18 || b1 == 19)) return true;
    if (b0 >= 240) return true;
    if (b0 == 100 && b1 >= 64 && b1 <= 127) return true;
    return false;
  }

  /// Returns true for valid, globally routable IPv4 literals (rejecting
  /// Fake-IP, CGNAT, RFC1918 private, loopback, and link-local addresses).
  static bool isPublicIpv4(String ip) {
    final packed = _tryParseIpv4Packed(ip);
    if (packed < 0) return false;
    final a = (packed >> 24) & 0xFF;
    final b = (packed >> 16) & 0xFF;
    if (a == 0 || a == 10 || a == 127) return false;
    if (a == 100 && b >= 64 && b <= 127) return false;
    if (a == 169 && b == 254) return false;
    if (a == 172 && b >= 16 && b <= 31) return false;
    if (a == 192 && b == 168) return false;
    if (a == 198 && (b == 18 || b == 19)) return false;
    if (a >= 224) return false;
    return true;
  }

  /// Parses AliDoH / DNSPod JSON (`{"Answer":[{"type":1,"data":"..."}]}`)
  /// into deduplicated public IPv4 strings.
  static List<String> parseDohJson(dynamic decoded) {
    if (decoded is! Map) return const [];
    final answers = decoded['Answer'];
    if (answers is! List || answers.isEmpty) return const [];

    final ips = <String>[];
    final seen = <String>{};
    for (final item in answers) {
      if (item is! Map) continue;
      final type = item['type'];
      if (type != 1 && type?.toString() != '1') continue;
      final data = (item['data'] ?? '').toString().trim();
      if (isPublicIpv4(data) && seen.add(data)) {
        ips.add(data);
      }
    }
    return ips;
  }

  /// Detects any HTTP error/WAF status (`< 200` or `>= 400`, including
  /// `404`, `500`, `502`, `567`, `403`) as well as EdgeOne / `MCP_VCLOUD_LIVE`
  /// challenge bodies so drifted-DNS / WAF blocks are never cached.
  static bool isBlockedResponse({int? statusCode, String? body}) {
    if (statusCode == null || statusCode < 200 || statusCode >= 400) {
      return true;
    }
    final text = body ?? '';
    if (text.contains('MCP_VCLOUD_LIVE')) return true;
    if (text.contains('TencentEdgeOne')) return true;
    if (text.contains('EdgeOne') && text.contains('567')) return true;
    return false;
  }

  /// Returns true when [host] currently has an active DoH / physical-NIC bypass profile.
  bool isHostBypassed(String host) {
    final key = host.trim().toLowerCase();
    final profile = _workingProfiles[key];
    if (profile == null || profile.useSystemProxy) return false;
    if (_clock().isAfter(profile.expiresAt)) {
      _workingProfiles.remove(key);
      return false;
    }
    return true;
  }

  /// Checks via system DNS whether [host] currently resolves into a Fake-IP range,
  /// with 60s bounded TTL caching and in-flight lookup deduplication.
  Future<bool> isHostHijackedToFakeIp(String host) async {
    final clean = host.trim();
    if (clean.isEmpty || isPublicIpv4(clean)) return false;
    if (isFakeIp(clean)) return true;

    final key = clean.toLowerCase();
    final now = _clock();
    final cached = _fakeIpCache[key];
    if (cached != null && now.isBefore(cached.expiresAt)) {
      return cached.hijacked;
    }

    final existing = _inFlightFakeIp[key];
    if (existing != null) return existing;

    final future = () async {
      var hijacked = false;
      try {
        final addrs = await _lookupHost(clean);
        for (final addr in addrs) {
          if (addr.type == InternetAddressType.IPv4 && isFakeIp(addr.address)) {
            hijacked = true;
            break;
          }
        }
      } catch (_) {
        // Ignore DNS lookup failure; caller can still fall back on request error.
      }
      _fakeIpCache.remove(key);
      _fakeIpCache[key] = (
        hijacked: hijacked,
        expiresAt: _clock().add(fakeIpCacheTtl),
      );
      while (_fakeIpCache.length > maxCachedHosts) {
        _fakeIpCache.remove(_fakeIpCache.keys.first);
      }
      return hijacked;
    }();

    _inFlightFakeIp[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightFakeIp[key], future)) {
        _inFlightFakeIp.remove(key);
      }
    }
  }

  /// Resolves [host] A records via AliDoH (`dns.alidns.com`, plus domestic ECS
  /// & `223.5.5.5` direct IP fallback) and `doh.pub`, caching positive hits for
  /// 10 minutes, negative misses for 45 seconds, and deduplicating concurrent
  /// in-flight DoH queries for the same host.
  Future<List<String>> resolveA(
    String host, {
    bool forceRefresh = false,
  }) async {
    final key = host.trim().toLowerCase();
    if (key.isEmpty) return const [];
    if (isPublicIpv4(key)) return [key];

    final now = _clock();
    if (!forceRefresh) {
      final cached = _ipCache[key];
      if (cached != null && now.isBefore(cached.expiresAt)) {
        return cached.isNegative ? const [] : _rotatedIps(cached);
      }
      final inflight = _inFlightResolveA[key];
      if (inflight != null) {
        return inflight;
      }
    }

    final future = _resolveAInternal(key);
    if (!forceRefresh) {
      _inFlightResolveA[key] = future;
    }
    try {
      return await future;
    } finally {
      if (identical(_inFlightResolveA[key], future)) {
        _inFlightResolveA.remove(key);
      }
    }
  }

  Future<List<String>> _resolveAInternal(String key) async {
    var ips = await _queryDohEndpoint(alidnsResolveUrl, key);
    if (ips.isEmpty) {
      ips = await _queryDohEndpoint(
        alidnsResolveUrl,
        key,
        extraParams: const {'edns_client_subnet': defaultChinaEcs},
      );
    }
    if (ips.isEmpty) {
      ips = await _queryDohEndpoint(dohPubResolveUrl, key);
    }
    if (ips.isEmpty) {
      ips = await _queryDohEndpoint(alidnsDirectIpUrl, key);
    }

    final now = _clock();
    _putIpCache(
      key,
      _DohCacheEntry(
        ips: ips,
        expiresAt: now.add(ips.isNotEmpty ? cacheTtl : negativeCacheTtl),
      ),
    );
    return ips;
  }

  Future<List<String>> _queryDohEndpoint(
    String endpoint,
    String host, {
    Map<String, String>? extraParams,
  }) async {
    try {
      final resp = await _dohDio.get<String>(
        endpoint,
        queryParameters: {
          'name': host,
          'type': 'A',
          ...?extraParams,
        },
        options: Options(responseType: ResponseType.plain),
      );
      final raw = resp.data ?? '';
      if (raw.trim().isEmpty) return const [];
      final decoded = _decodeJsonLenient(raw);
      return parseDohJson(decoded);
    } catch (_) {
      return const [];
    }
  }

  dynamic _decodeJsonLenient(String raw) {
    var s = raw.trim();
    if (s.startsWith('\uFEFF')) s = s.substring(1);
    s = JsonCommentStripper.strip(s).trim();
    if (s.isEmpty) return null;
    return jsonDecode(s);
  }

  List<String> _rotatedIps(_DohCacheEntry entry) {
    final len = entry.ips.length;
    if (len <= 1) return entry.ips;
    final start = entry.cursor % len;
    return [
      for (var i = 0; i < len; i++) entry.ips[(start + i) % len],
    ];
  }

  void _advanceCursor(String hostKey) {
    final entry = _ipCache[hostKey];
    if (entry != null && entry.ips.isNotEmpty) {
      entry.cursor = (entry.cursor + 1) % entry.ips.length;
    }
  }

  /// Fetches UTF-8 text from [url] using 3-layer bypass (`findProxy = DIRECT`,
  /// physical `sourceAddress` binding, and Darwin `IP_BOUND_IF` fallback).
  Future<String> getTextWithBypass(
    String url, {
    Map<String, String>? headers,
    Duration? receiveTimeout,
    bool forceBypass = false,
    CancelToken? cancelToken,
  }) async {
    final result = await _requestWithBypass<String>(
      url,
      responseType: ResponseType.plain,
      headers: headers,
      receiveTimeout: receiveTimeout,
      forceBypass: forceBypass,
      cancelToken: cancelToken,
    );
    return result.data;
  }

  /// Fetches raw bytes (e.g. poster images) from [url] with 3-layer bypass.
  Future<({Uint8List bytes, String contentType, int statusCode})>
      getBytesWithBypass(
    String url, {
    Map<String, String>? headers,
    Duration? receiveTimeout,
    bool forceBypass = false,
    CancelToken? cancelToken,
  }) async {
    final result = await _requestWithBypass<List<int>>(
      url,
      responseType: ResponseType.bytes,
      headers: headers,
      receiveTimeout: receiveTimeout,
      forceBypass: forceBypass,
      cancelToken: cancelToken,
    );
    final raw = result.data;
    return (
      bytes: raw is Uint8List ? raw : Uint8List.fromList(raw),
      contentType: result.contentType,
      statusCode: result.statusCode,
    );
  }

  Future<({T data, String contentType, int statusCode})> _requestWithBypass<T>(
    String url, {
    required ResponseType responseType,
    Map<String, String>? headers,
    Duration? receiveTimeout,
    bool forceBypass = false,
    CancelToken? cancelToken,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) {
      return _executeDirect<T>(
        url,
        responseType: responseType,
        headers: headers ?? const {},
        receiveTimeout: receiveTimeout,
        cancelToken: cancelToken,
      );
    }

    final hostKey = uri.host.toLowerCase();
    final now = _clock();
    final callerHeaders = Map<String, String>.from(headers ?? const {});

    // 1. Fast path: reuse verified working profile (system proxy, Layer 2 IP+SNI, or Layer 3 IP_BOUND_IF).
    final cachedProfile = _workingProfiles[hostKey];
    if (cachedProfile != null && now.isBefore(cachedProfile.expiresAt)) {
      try {
        final ua = callerHeaders['User-Agent'] ?? cachedProfile.userAgent;
        if (cachedProfile.useSystemProxy) {
          return await _executeDirect<T>(
            url,
            dio: _systemDio,
            responseType: responseType,
            headers: {...callerHeaders, 'User-Agent': ua},
            receiveTimeout: receiveTimeout,
            cancelToken: cancelToken,
          );
        }
        if (cachedProfile.useDarwinBoundIf &&
            cachedProfile.boundInterfaceName != null) {
          final isHttps = uri.scheme.toLowerCase() == 'https';
          if ((!isHttps && _darwinBoundFetch != null) ||
              (isHttps && _darwinBoundTlsFetch != null)) {
            return await _executeDarwinBoundRequest<T>(
              originalUri: uri,
              ip: cachedProfile.ip,
              interfaceName: cachedProfile.boundInterfaceName!,
              userAgent: ua,
              callerHeaders: callerHeaders,
              responseType: responseType,
              receiveTimeout: receiveTimeout,
            );
          }
        }
        return await _executeIpRequest<T>(
          originalUri: uri,
          ip: cachedProfile.ip,
          userAgent: ua,
          callerHeaders: callerHeaders,
          responseType: responseType,
          sourceAddress: cachedProfile.sourceAddress,
          receiveTimeout: receiveTimeout,
          cancelToken: cancelToken,
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        _workingProfiles.remove(hostKey);
        _advanceCursor(hostKey);
      } on DohRouteNotFoundException {
        rethrow;
      } on _DohBlockedException catch (e) {
        // Cached profile already verified the host IP works; a 404/410 sub-route
        // is a genuine route miss, not WAF blocking — keep the working profile.
        if (e.statusCode == 404 || e.statusCode == 410) {
          throw DohRouteNotFoundException(statusCode: e.statusCode, url: e.url);
        }
        _workingProfiles.remove(hostKey);
        _advanceCursor(hostKey);
      } catch (_) {
        _workingProfiles.remove(hostKey);
        _advanceCursor(hostKey);
      }
    }

    // 2. Fast-try normal or system/VPN path unless `forceBypass` is set.
    final isHttps = uri.scheme.toLowerCase() == 'https';
    final hijacked = forceBypass || await isHostHijackedToFakeIp(uri.host);
    Object? directError;
    if (!hijacked) {
      try {
        return await _executeDirect<T>(
          url,
          responseType: responseType,
          headers: callerHeaders,
          receiveTimeout: receiveTimeout,
          cancelToken: cancelToken,
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        directError = e;
      } on DohRouteNotFoundException {
        rethrow;
      } on _DohBlockedException catch (e) {
        // Raw IP hosts cannot suffer DNS drift, and un-hijacked HTTPS sites
        // that return 404/410 via TLS are genuine route misses.
        if ((e.statusCode == 404 || e.statusCode == 410) &&
            (isPublicIpv4(uri.host) || isHttps)) {
          throw DohRouteNotFoundException(statusCode: e.statusCode, url: e.url);
        }
        directError = e;
        final callerUa = (callerHeaders['User-Agent'] ?? '').trim();
        if (callerUa != compatUserAgent) {
          try {
            return await _executeDirect<T>(
              url,
              responseType: responseType,
              headers: {
                ...callerHeaders,
                'User-Agent': compatUserAgent,
              },
              receiveTimeout: receiveTimeout,
              cancelToken: cancelToken,
            );
          } on DioException catch (e2) {
            if (e2.type == DioExceptionType.cancel) rethrow;
            directError = e2;
          } on DohRouteNotFoundException {
            rethrow;
          } catch (e2) {
            directError = e2;
          }
        }
      } catch (e) {
        directError = e;
      }
    } else if (!forceBypass &&
        isHttps &&
        (!_hasCustomDirectDio || _hasCustomSystemDio)) {
      // Under VPN Fake-IP (e.g. 5G + Shadowrocket/Clash/Surge), many HTTPS
      // sites (including GFW-blocked APIs & Cloudflare mirrors) respond in
      // 0.8–2.5s over the user's fast system proxy/VPN channel. Fast-try it
      // once before switching to DoH + physical NIC (`pdp_ip0`/`en0`) + SNI.
      try {
        final ua = (callerHeaders['User-Agent'] ?? '').trim().isNotEmpty
            ? callerHeaders['User-Agent']!.trim()
            : compatUserAgent;
        final res = await _executeDirect<T>(
          url,
          dio: _systemDio,
          responseType: responseType,
          headers: {...callerHeaders, 'User-Agent': ua},
          receiveTimeout: receiveTimeout ?? const Duration(seconds: 5),
          cancelToken: cancelToken,
        );
        _putWorkingProfile(
          hostKey,
          _WorkingBypassProfile(
            ip: '',
            userAgent: ua,
            useSystemProxy: true,
            expiresAt: _clock().add(cacheTtl),
          ),
        );
        return res;
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        directError = e;
      } on DohRouteNotFoundException {
        rethrow;
      } on _DohBlockedException catch (e) {
        if (e.statusCode == 404 || e.statusCode == 410) {
          throw DohRouteNotFoundException(statusCode: e.statusCode, url: e.url);
        }
        directError = e;
      } catch (e) {
        directError = e;
      }
    }

    // 3. DoH IP resolution + Layer 2 (physical `pdp_ip0`/`en0` + full TLS SNI)
    //    + Layer 3 (Darwin `IP_BOUND_IF = 25` for both HTTP & HTTPS).
    final hadPositiveCachedIps = _ipCache[hostKey]?.ips.isNotEmpty ?? false;
    var ips = await resolveA(uri.host);
    if (ips.isEmpty && hadPositiveCachedIps) {
      ips = await resolveA(uri.host, forceRefresh: true);
    }
    if (ips.isEmpty) {
      if (directError != null) throw directError;
      throw DioException(
        requestOptions: RequestOptions(path: url),
        message: 'DoH resolution returned no public IP for ${uri.host}',
      );
    }

    final physicalIfaces =
        (_hasCustomDirectDio && !_hasCustomDiscoverInterfaces)
            ? const <PhysicalInterfaceInfo>[]
            : await _getPhysicalInterfacesCached();
    final sourceAddrs = <InternetAddress>[];
    final seenAddrs = <String>{};
    for (final p in physicalIfaces) {
      if (seenAddrs.add(p.address.address)) {
        sourceAddrs.add(p.address);
        if (sourceAddrs.length >= 2) break;
      }
    }

    Object? lastError = directError;
    final limit = min(ips.length, maxIpsToTry);
    final callerUa = (callerHeaders['User-Agent'] ?? '').trim();
    final uaCandidates = <String>[
      compatUserAgent,
      if (callerUa.isNotEmpty && callerUa != compatUserAgent)
        callerUa
      else if (callerUa.isEmpty)
        defaultUserAgent,
    ];

    // Layer 2 pass: DoH IP + physical sourceAddress (`pdp_ip0` / `en0`) with
    // full HTTPS TLS SNI, falling back to unbound direct IP if needed.
    for (var i = 0; i < limit; i++) {
      final ip = ips[i];
      for (final ua in uaCandidates) {
        for (final sourceAddr in sourceAddrs) {
          if (cancelToken?.isCancelled ?? false) {
            throw DioException.requestCancelled(
              requestOptions: RequestOptions(path: url),
              reason: cancelToken?.cancelError,
            );
          }
          try {
            final res = await _executeIpRequest<T>(
              originalUri: uri,
              ip: ip,
              userAgent: ua,
              callerHeaders: callerHeaders,
              responseType: responseType,
              sourceAddress: sourceAddr,
              receiveTimeout: receiveTimeout,
              cancelToken: cancelToken,
            );
            _putWorkingProfile(
              hostKey,
              _WorkingBypassProfile(
                ip: ip,
                userAgent: ua,
                sourceAddress: sourceAddr,
                expiresAt: _clock().add(cacheTtl),
              ),
            );
            return res;
          } on DioException catch (e) {
            if (e.type == DioExceptionType.cancel) rethrow;
            lastError = e;
          } on DohRouteNotFoundException {
            rethrow;
          } catch (e) {
            lastError = e;
          }
        }

        // When Step 2 already tried unbound direct on the exact same raw IPv4
        // (and failed/timed out through utun), don't burn another connect timeout
        // repeating the identical unbound socket — move straight to Layer 3 IP_BOUND_IF.
        if (!hijacked && isPublicIpv4(uri.host) && sourceAddrs.isNotEmpty) {
          continue;
        }

        try {
          final res = await _executeIpRequest<T>(
            originalUri: uri,
            ip: ip,
            userAgent: ua,
            callerHeaders: callerHeaders,
            responseType: responseType,
            receiveTimeout: receiveTimeout,
            cancelToken: cancelToken,
          );
          _putWorkingProfile(
            hostKey,
            _WorkingBypassProfile(
              ip: ip,
              userAgent: ua,
              expiresAt: _clock().add(cacheTtl),
            ),
          );
          return res;
        } on DioException catch (e) {
          if (e.type == DioExceptionType.cancel) rethrow;
          lastError = e;
          break;
        } on DohRouteNotFoundException {
          rethrow;
        } catch (e) {
          lastError = e;
          if (e is! _DohBlockedException) break;
        }
      }
      _advanceCursor(hostKey);
    }

    // Layer 3 pass (Darwin iOS/macOS HTTP & HTTPS): kernel-level IP_BOUND_IF = 25.
    final canDarwinBound =
        isHttps ? _darwinBoundTlsFetch != null : _darwinBoundFetch != null;
    if (canDarwinBound) {
      final ifaceNames = physicalIfaces.isNotEmpty
          ? <String>{for (final p in physicalIfaces) p.name}.toList()
          : const <String>['en0', 'pdp_ip0'];

      for (final ifaceName in ifaceNames) {
        for (var i = 0; i < limit; i++) {
          final ip = ips[i];
          for (final ua in uaCandidates) {
            if (cancelToken?.isCancelled ?? false) {
              throw DioException.requestCancelled(
                requestOptions: RequestOptions(path: url),
                reason: cancelToken?.cancelError,
              );
            }
            try {
              final res = await _executeDarwinBoundRequest<T>(
                originalUri: uri,
                ip: ip,
                interfaceName: ifaceName,
                userAgent: ua,
                callerHeaders: callerHeaders,
                responseType: responseType,
                receiveTimeout: receiveTimeout,
              );
              _putWorkingProfile(
                hostKey,
                _WorkingBypassProfile(
                  ip: ip,
                  userAgent: ua,
                  useDarwinBoundIf: true,
                  boundInterfaceName: ifaceName,
                  expiresAt: _clock().add(cacheTtl),
                ),
              );
              return res;
            } on DohRouteNotFoundException {
              rethrow;
            } catch (e) {
              lastError = e;
              if (e is! _DohBlockedException) break;
            }
          }
        }
      }
    }

    if (lastError != null) throw lastError;
    throw DioException(
      requestOptions: RequestOptions(path: url),
      message: 'All DoH & physical NIC bypass attempts failed for ${uri.host}',
    );
  }

  Future<({T data, String contentType, int statusCode})> _executeDirect<T>(
    String url, {
    Dio? dio,
    required ResponseType responseType,
    required Map<String, String> headers,
    Duration? receiveTimeout,
    CancelToken? cancelToken,
  }) async {
    final client = dio ?? _directDio;
    var currentUrl = url;
    for (var hop = 0; hop < 4; hop++) {
      final mergedHeaders = <String, dynamic>{
        'User-Agent': defaultUserAgent,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        ...headers,
      };
      final resp = await client.get<T>(
        currentUrl,
        cancelToken: cancelToken,
        options: Options(
          headers: mergedHeaders,
          responseType: responseType,
          receiveTimeout: receiveTimeout,
          followRedirects: false,
          validateStatus: (_) => true,
        ),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 300 && code < 400) {
        final loc = resp.headers.value('location')?.trim() ?? '';
        if (loc.isNotEmpty) {
          currentUrl = Uri.parse(currentUrl).resolve(loc).toString();
          continue;
        }
      }
      return _validateResponse<T>(currentUrl, resp, responseType);
    }
    throw DioException(
      requestOptions: RequestOptions(path: url),
      message: 'Too many redirects for $url',
    );
  }

  Future<({T data, String contentType, int statusCode})> _executeIpRequest<T>({
    required Uri originalUri,
    required String ip,
    required String userAgent,
    required Map<String, String> callerHeaders,
    required ResponseType responseType,
    InternetAddress? sourceAddress,
    Duration? receiveTimeout,
    CancelToken? cancelToken,
  }) async {
    var targetUri = originalUri;
    for (var hop = 0; hop < 4; hop++) {
      final isHttps = targetUri.scheme.toLowerCase() == 'https';
      final path = targetUri.path.isEmpty ? '/' : targetUri.path;
      final pathAndQuery =
          targetUri.hasQuery ? '$path?${targetUri.query}' : path;
      final portPart =
          (targetUri.hasPort && targetUri.port != 80 && targetUri.port != 443)
              ? ':${targetUri.port}'
              : '';

      final Dio dio;
      final String requestUrl;
      if (isHttps) {
        // Preserve full `https://domain/...` URL so `SecureSocket.secure` sends
        // real TLS SNI & verifies certificates while dialing DoH `ip` directly.
        dio = _hasCustomDirectDio
            ? _directDio
            : _getSniIpDio(
                host: targetUri.host,
                ip: ip,
                sourceAddress: sourceAddress,
              );
        requestUrl = targetUri.toString();
      } else {
        dio = sourceAddress != null ? _getBoundDio(sourceAddress) : _directDio;
        requestUrl = 'http://$ip$portPart$pathAndQuery';
      }

      final mergedHeaders = <String, dynamic>{
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        ...callerHeaders,
        'Host': targetUri.authority,
        'User-Agent': userAgent,
      };

      final resp = await dio.get<T>(
        requestUrl,
        cancelToken: cancelToken,
        options: Options(
          headers: mergedHeaders,
          responseType: responseType,
          receiveTimeout: receiveTimeout,
          followRedirects: false,
          validateStatus: (_) => true,
        ),
      );

      final code = resp.statusCode ?? 0;
      if (code >= 300 && code < 400) {
        final loc = resp.headers.value('location')?.trim() ?? '';
        if (loc.isNotEmpty) {
          final next = targetUri.resolve(loc);
          if (next.host.toLowerCase() == originalUri.host.toLowerCase() ||
              next.host.isEmpty) {
            targetUri = next;
            continue;
          }
        }
      }
      return _validateResponse<T>(requestUrl, resp, responseType);
    }
    throw DioException(
      requestOptions: RequestOptions(path: originalUri.toString()),
      message: 'Too many redirects via DoH IP $ip',
    );
  }

  Future<({T data, String contentType, int statusCode})>
      _executeDarwinBoundRequest<T>({
    required Uri originalUri,
    required String ip,
    required String interfaceName,
    required String userAgent,
    required Map<String, String> callerHeaders,
    required ResponseType responseType,
    Duration? receiveTimeout,
  }) async {
    var targetUri = originalUri;
    for (var hop = 0; hop < 4; hop++) {
      final isHttps = targetUri.scheme.toLowerCase() == 'https';
      final path = targetUri.path.isEmpty ? '/' : targetUri.path;
      final pathAndQuery =
          targetUri.hasQuery ? '$path?${targetUri.query}' : path;
      final port = (targetUri.hasPort && targetUri.port > 0)
          ? targetUri.port
          : (isHttps ? 443 : 80);

      final mergedHeaders = <String, String>{
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        ...callerHeaders,
        'Host': targetUri.authority,
        'User-Agent': userAgent,
      };

      final DarwinRawHttpResponse resp;
      if (isHttps) {
        resp = await _darwinBoundTlsFetch!(
          ip: ip,
          port: port,
          hostHeader: targetUri.authority,
          tlsHost: targetUri.host,
          pathAndQuery: pathAndQuery,
          interfaceName: interfaceName,
          headers: mergedHeaders,
          connectTimeout: const Duration(seconds: 4),
          receiveTimeout: receiveTimeout ?? const Duration(seconds: 6),
        );
      } else {
        resp = await _darwinBoundFetch!(
          ip: ip,
          port: port,
          hostHeader: targetUri.authority,
          pathAndQuery: pathAndQuery,
          interfaceName: interfaceName,
          headers: mergedHeaders,
          connectTimeout: const Duration(seconds: 4),
          receiveTimeout: receiveTimeout ?? const Duration(seconds: 6),
        );
      }

      final code = resp.statusCode;
      if (code >= 300 && code < 400 && resp.location.isNotEmpty) {
        final next = targetUri.resolve(resp.location);
        if (next.host.toLowerCase() == originalUri.host.toLowerCase() ||
            next.host.isEmpty) {
          targetUri = next;
          continue;
        }
      }

      final schemePrefix = isHttps ? 'https' : 'http';
      if (responseType == ResponseType.plain) {
        final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
        final preview = text.length > 4096 ? text.substring(0, 4096) : text;
        if (isBlockedResponse(statusCode: code, body: preview)) {
          throw _DohBlockedException(
            statusCode: code,
            url: '$schemePrefix://$ip$pathAndQuery',
          );
        }
        return (
          data: text as T,
          contentType: resp.contentType,
          statusCode: code,
        );
      } else {
        if (isBlockedResponse(statusCode: code)) {
          throw _DohBlockedException(
            statusCode: code,
            url: '$schemePrefix://$ip$pathAndQuery',
          );
        }
        return (
          data: resp.bodyBytes as T,
          contentType: resp.contentType,
          statusCode: code,
        );
      }
    }
    throw DioException(
      requestOptions: RequestOptions(path: originalUri.toString()),
      message: 'Too many redirects via Darwin IP_BOUND_IF($interfaceName) $ip',
    );
  }

  ({T data, String contentType, int statusCode}) _validateResponse<T>(
    String url,
    Response<T> resp,
    ResponseType responseType,
  ) {
    final code = resp.statusCode ?? 0;
    final data = resp.data;
    final bodyPreview = responseType == ResponseType.plain && data is String
        ? (data.length > 4096 ? data.substring(0, 4096) : data)
        : null;

    if (isBlockedResponse(statusCode: code, body: bodyPreview)) {
      throw _DohBlockedException(
        statusCode: code,
        url: url,
      );
    }
    if (code < 200 || code >= 400 || data == null) {
      throw DioException.badResponse(
        statusCode: code,
        requestOptions: resp.requestOptions,
        response: resp,
      );
    }
    final ct = resp.headers.value(HttpHeaders.contentTypeHeader) ?? '';
    return (data: data, contentType: ct, statusCode: code);
  }
}

class DohRouteNotFoundException implements Exception {
  const DohRouteNotFoundException({required this.statusCode, required this.url});

  final int statusCode;
  final String url;

  @override
  String toString() => 'Route not found HTTP $statusCode at $url';
}

class _DohBlockedException implements Exception {
  const _DohBlockedException({required this.statusCode, required this.url});

  final int statusCode;
  final String url;

  @override
  String toString() => 'Blocked HTTP $statusCode from $url';
}
