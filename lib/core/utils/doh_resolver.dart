import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'json_comment_stripper.dart';

/// Host lookup callback signature (injectable for deterministic unit tests).
typedef HostLookupFn = Future<List<InternetAddress>> Function(String host);

class _DohCacheEntry {
  _DohCacheEntry({
    required this.ips,
    required this.expiresAt,
  });

  final List<String> ips;
  final DateTime expiresAt;
  int cursor = 0;
}

class _WorkingBypassProfile {
  const _WorkingBypassProfile({
    required this.ip,
    required this.userAgent,
    required this.expiresAt,
  });

  final String ip;
  final String userAgent;
  final DateTime expiresAt;
}

/// Generic DNS-over-HTTPS (`dns.alidns.com` + `doh.pub`) & Clash Fake-IP /
/// EdgeOne WAF (`567` / `MCP_VCLOUD_LIVE`) bypass resolver for HTML pan sites
/// and same-host poster assets.
///
/// Zero hardcoded domains: operates strictly on host/IP inspection and standard
/// HTTP response signals (`198.18.0.0/15`, `567`, `404 MCP_VCLOUD_LIVE`, timeouts).
class DohResolver {
  DohResolver({
    Dio? directDio,
    Dio? dohDio,
    HostLookupFn? lookupHost,
    DateTime Function()? clock,
  })  : _directDio = directDio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 16),
                sendTimeout: const Duration(seconds: 10),
                followRedirects: false,
                validateStatus: (_) => true,
              ),
            ),
        _dohDio = dohDio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 4),
                receiveTimeout: const Duration(seconds: 4),
                sendTimeout: const Duration(seconds: 4),
                responseType: ResponseType.plain,
                validateStatus: (status) =>
                    status != null && status >= 200 && status < 400,
              ),
            ),
        _lookupHost = lookupHost ??
            ((host) =>
                InternetAddress.lookup(host).timeout(const Duration(milliseconds: 1200))),
        _clock = clock ?? DateTime.now;

  static const String alidnsResolveUrl = 'https://dns.alidns.com/resolve';
  static const String dohPubResolveUrl = 'https://doh.pub/resolve';

  static const String defaultUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static const String compatUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKlt/537.36 '
      '(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';

  static const Duration cacheTtl = Duration(minutes: 10);
  static const int maxIpsToTry = 4;

  final Dio _directDio;
  final Dio _dohDio;
  final HostLookupFn _lookupHost;
  final DateTime Function() _clock;

  final Map<String, _DohCacheEntry> _ipCache = {};
  final Map<String, _WorkingBypassProfile> _workingProfiles = {};

  /// Returns true when [ip] falls inside common VPN/TUN Fake-IP CIDRs:
  /// - `198.18.0.0/15` (Clash / Mihomo)
  /// - `240.0.0.0/4` (Shadowrocket / Surge / Loon / Quantumult X)
  /// - `100.64.0.0/10` (CGNAT / VPN TUN)
  static bool isFakeIp(String ip) {
    final parts = ip.trim().split('.');
    if (parts.length != 4) return false;
    final b0 = int.tryParse(parts[0]);
    final b1 = int.tryParse(parts[1]);
    final b2 = int.tryParse(parts[2]);
    final b3 = int.tryParse(parts[3]);
    if (b0 == null || b1 == null || b2 == null || b3 == null) return false;
    if (b0 < 0 || b0 > 255 || b1 < 0 || b1 > 255 || b2 < 0 || b2 > 255 || b3 < 0 || b3 > 255) {
      return false;
    }
    if (b0 == 198 && (b1 == 18 || b1 == 19)) return true;
    if (b0 >= 240) return true;
    if (b0 == 100 && b1 >= 64 && b1 <= 127) return true;
    return false;
  }

  /// Returns true for valid, globally routable IPv4 literals (rejecting
  /// Fake-IP, CGNAT, RFC1918 private, loopback, and link-local addresses).
  static bool isPublicIpv4(String ip) {
    final parts = ip.trim().split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final p in parts) {
      final v = int.tryParse(p);
      if (v == null || v < 0 || v > 255) return false;
      octets.add(v);
    }
    final a = octets[0];
    final b = octets[1];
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
  /// challenge bodies so invalid responses are never cached or returned.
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

  /// Returns true when [host] currently has an active DoH bypass profile.
  bool isHostBypassed(String host) {
    final key = host.trim().toLowerCase();
    final profile = _workingProfiles[key];
    if (profile == null) return false;
    if (_clock().isAfter(profile.expiresAt)) {
      _workingProfiles.remove(key);
      return false;
    }
    return true;
  }

  /// Checks via system DNS whether [host] currently resolves into `198.18.0.0/15`.
  Future<bool> isHostHijackedToFakeIp(String host) async {
    final clean = host.trim();
    if (clean.isEmpty || isPublicIpv4(clean)) return false;
    if (isFakeIp(clean)) return true;
    try {
      final addrs = await _lookupHost(clean);
      for (final addr in addrs) {
        if (addr.type == InternetAddressType.IPv4 && isFakeIp(addr.address)) {
          return true;
        }
      }
    } catch (_) {
      // Ignore DNS lookup failure; caller can still fall back on request error.
    }
    return false;
  }

  /// Resolves [host] A records via AliDoH (`dns.alidns.com`) with `doh.pub`
  /// fallback, caching results for 10 minutes and rotating cursor on retry.
  Future<List<String>> resolveA(
    String host, {
    bool forceRefresh = false,
  }) async {
    final key = host.trim().toLowerCase();
    if (key.isEmpty) return const [];
    if (isPublicIpv4(key)) return [key];

    final now = _clock();
    final cached = _ipCache[key];
    if (!forceRefresh && cached != null && now.isBefore(cached.expiresAt)) {
      return _rotatedIps(cached);
    }

    var ips = await _queryDohEndpoint(alidnsResolveUrl, key);
    if (ips.isEmpty) {
      ips = await _queryDohEndpoint(dohPubResolveUrl, key);
    }
    if (ips.isNotEmpty) {
      _ipCache[key] = _DohCacheEntry(
        ips: ips,
        expiresAt: now.add(cacheTtl),
      );
    }
    return ips;
  }

  Future<List<String>> _queryDohEndpoint(String endpoint, String host) async {
    try {
      final resp = await _dohDio.get<String>(
        endpoint,
        queryParameters: {'name': host, 'type': 'A'},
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

  /// Fetches UTF-8 text from [url], automatically bypassing Clash Fake-IP
  /// (`198.18.0.0/15`), `567`, `404 MCP_VCLOUD_LIVE`, or timeouts via AliDoH.
  Future<String> getTextWithBypass(
    String url, {
    Map<String, String>? headers,
    Duration? receiveTimeout,
    bool forceBypass = false,
  }) async {
    final result = await _requestWithBypass<String>(
      url,
      responseType: ResponseType.plain,
      headers: headers,
      receiveTimeout: receiveTimeout,
      forceBypass: forceBypass,
    );
    return result.data;
  }

  /// Fetches raw bytes (e.g. poster images) from [url] with DoH bypass support.
  Future<({Uint8List bytes, String contentType, int statusCode})>
      getBytesWithBypass(
    String url, {
    Map<String, String>? headers,
    Duration? receiveTimeout,
    bool forceBypass = false,
  }) async {
    final result = await _requestWithBypass<List<int>>(
      url,
      responseType: ResponseType.bytes,
      headers: headers,
      receiveTimeout: receiveTimeout,
      forceBypass: forceBypass,
    );
    return (
      bytes: Uint8List.fromList(result.data),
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
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) {
      return _executeDirect<T>(
        url,
        responseType: responseType,
        headers: headers ?? const {},
        receiveTimeout: receiveTimeout,
      );
    }

    final hostKey = uri.host.toLowerCase();
    final now = _clock();
    final callerHeaders = Map<String, String>.from(headers ?? const {});

    // 1. Fast path: reuse verified working (IP, User-Agent) profile for 10 min.
    final cachedProfile = _workingProfiles[hostKey];
    if (cachedProfile != null && now.isBefore(cachedProfile.expiresAt)) {
      try {
        final res = await _executeIpRequest<T>(
          originalUri: uri,
          ip: cachedProfile.ip,
          userAgent: callerHeaders['User-Agent'] ?? cachedProfile.userAgent,
          callerHeaders: callerHeaders,
          responseType: responseType,
          receiveTimeout: receiveTimeout,
        );
        return res;
      } catch (_) {
        _workingProfiles.remove(hostKey);
        _advanceCursor(hostKey);
      }
    }

    // 2. Try normal domain request unless Fake-IP or forceBypass is detected.
    final hijacked = forceBypass || await isHostHijackedToFakeIp(uri.host);
    Object? directError;
    if (!hijacked) {
      try {
        return await _executeDirect<T>(
          url,
          responseType: responseType,
          headers: callerHeaders,
          receiveTimeout: receiveTimeout,
        );
      } on _DohBlockedException catch (e) {
        directError = e;
        // Immediately retry direct domain once with compatUserAgent before
        // rotating DoH IPs (handles direct CN connections hitting WAF UA block).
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
            );
          } catch (e2) {
            directError = e2;
          }
        }
      } catch (e) {
        directError = e;
      }
    }

    // 3. DoH IP resolution + rotation (up to 3 IPs), prioritizing compatUserAgent.
    var ips = await resolveA(uri.host);
    if (ips.isEmpty) {
      ips = await resolveA(uri.host, forceRefresh: true);
    }
    if (ips.isEmpty) {
      if (directError != null) throw directError;
      throw DioException(
        requestOptions: RequestOptions(path: url),
        message: 'DoH resolution returned no public IP for ${uri.host}',
      );
    }

    Object? lastError = directError;
    final limit = min(ips.length, maxIpsToTry);
    final callerUa = (callerHeaders['User-Agent'] ?? '').trim();
    for (var i = 0; i < limit; i++) {
      final ip = ips[i];
      final uaCandidates = <String>[
        compatUserAgent,
        if (callerUa.isNotEmpty && callerUa != compatUserAgent)
          callerUa
        else if (callerUa.isEmpty)
          defaultUserAgent,
      ];

      for (final ua in uaCandidates) {
        try {
          final res = await _executeIpRequest<T>(
            originalUri: uri,
            ip: ip,
            userAgent: ua,
            callerHeaders: callerHeaders,
            responseType: responseType,
            receiveTimeout: receiveTimeout,
          );
          _workingProfiles[hostKey] = _WorkingBypassProfile(
            ip: ip,
            userAgent: ua,
            expiresAt: _clock().add(cacheTtl),
          );
          return res;
        } catch (e) {
          lastError = e;
          // Only retry compatUserAgent on the same IP if blocked by WAF/HTTP status.
          final isBlock = e is _DohBlockedException;
          if (!isBlock) break;
        }
      }
      _advanceCursor(hostKey);
    }

    if (lastError != null) throw lastError;
    throw DioException(
      requestOptions: RequestOptions(path: url),
      message: 'All DoH candidate IPs failed for ${uri.host}',
    );
  }

  Future<({T data, String contentType, int statusCode})> _executeDirect<T>(
    String url, {
    required ResponseType responseType,
    required Map<String, String> headers,
    Duration? receiveTimeout,
  }) async {
    var currentUrl = url;
    for (var hop = 0; hop < 4; hop++) {
      final mergedHeaders = <String, dynamic>{
        'User-Agent': defaultUserAgent,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        ...headers,
      };
      final resp = await _directDio.get<T>(
        currentUrl,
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
    Duration? receiveTimeout,
  }) async {
    var targetUri = originalUri;
    for (var hop = 0; hop < 4; hop++) {
      final path = targetUri.path.isEmpty ? '/' : targetUri.path;
      final pathAndQuery =
          targetUri.hasQuery ? '$path?${targetUri.query}' : path;
      final portPart =
          (targetUri.hasPort && targetUri.port != 80 && targetUri.port != 443)
              ? ':${targetUri.port}'
              : '';
      final directIpUrl = 'http://$ip$portPart$pathAndQuery';

      final mergedHeaders = <String, dynamic>{
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        ...callerHeaders,
        'Host': targetUri.authority,
        'User-Agent': userAgent,
      };

      final resp = await _directDio.get<T>(
        directIpUrl,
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
      return _validateResponse<T>(directIpUrl, resp, responseType);
    }
    throw DioException(
      requestOptions: RequestOptions(path: originalUri.toString()),
      message: 'Too many redirects via DoH IP $ip',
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

class _DohBlockedException implements Exception {
  const _DohBlockedException({required this.statusCode, required this.url});

  final int statusCode;
  final String url;

  @override
  String toString() => 'Blocked HTTP $statusCode from $url';
}
