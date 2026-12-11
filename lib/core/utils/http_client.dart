import 'dart:convert';
import 'dart:io' as io;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'doh_resolver.dart';
import 'json_comment_stripper.dart';

/// Unified cross-platform HTTP client built on [Dio] with pooled keep-alive
/// sockets, shared [DohResolver] cache, redirect support, standard
/// mobile/desktop User-Agents, `CancelToken` cancellation, and background-isolate
/// lenient JSON decoding for large payloads.
class HttpClient {
  HttpClient({Dio? dio, DohResolver? dohResolver})
      : dohResolver = dohResolver ?? DohResolver.shared,
        _customDio = dio;

  static const int isolateJsonThresholdChars = 49152; // 48 KiB

  static const String desktopUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static const String mobileUserAgent =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 '
      'Mobile/15E148 Safari/604.1';

  /// Shared pooled [Dio] instance reused in production (`HttpOverrides.current == null`),
  /// plus an `HttpOverrides.current`-keyed pool so test zones (`_RealHttpOverrides`
  /// vs `TestWidgetsFlutterBinding` `FakeAsync`) never leak a real `dart:io`
  /// `HttpClient` across zone boundaries.
  static final Dio _nullOverridesDefaultDio = _createPooledDefaultDio();
  static io.HttpOverrides? _cachedHttpOverrides;
  static Dio? _cachedOverridesDio;

  static Dio _resolveDefaultDio() {
    final current = io.HttpOverrides.current;
    if (current == null) return _nullOverridesDefaultDio;
    if (identical(_cachedHttpOverrides, current) &&
        _cachedOverridesDio != null) {
      return _cachedOverridesDio!;
    }
    _cachedOverridesDio?.close(force: true);
    _cachedHttpOverrides = current;
    final created = _createPooledDefaultDio();
    _cachedOverridesDio = created;
    return created;
  }

  static Dio _createPooledDefaultDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 18),
        sendTimeout: const Duration(seconds: 12),
        followRedirects: true,
        maxRedirects: 6,
        responseType: ResponseType.plain,
        headers: const {
          'User-Agent': desktopUserAgent,
          'Accept': 'application/json, text/plain, text/html, */*',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        },
        validateStatus: (status) =>
            status != null && status >= 200 && status < 400,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => io.HttpClient()
        ..idleTimeout = const Duration(seconds: 25)
        ..maxConnectionsPerHost = 8,
    );
    return dio;
  }

  final Dio? _customDio;
  final DohResolver dohResolver;

  Dio get dio => _customDio ?? _resolveDefaultDio();

  Future<Response<String>> getResponse(
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, String>? headers,
    bool mobileUa = false,
    Duration? receiveTimeout,
    bool followRedirects = true,
    bool Function(int?)? validateStatus,
    CancelToken? cancelToken,
  }) async {
    final mergedHeaders = <String, dynamic>{
      'User-Agent': mobileUa ? mobileUserAgent : desktopUserAgent,
      ...?headers,
    };
    return dio.get<String>(
      url,
      queryParameters: queryParameters,
      cancelToken: cancelToken,
      options: Options(
        headers: mergedHeaders,
        responseType: ResponseType.plain,
        receiveTimeout: receiveTimeout,
        followRedirects: followRedirects,
        validateStatus: validateStatus,
      ),
    );
  }

  Future<String> getText(
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, String>? headers,
    bool mobileUa = false,
    Duration? receiveTimeout,
    CancelToken? cancelToken,
  }) async {
    final response = await getResponse(
      url,
      queryParameters: queryParameters,
      headers: headers,
      mobileUa: mobileUa,
      receiveTimeout: receiveTimeout,
      cancelToken: cancelToken,
    );
    return response.data ?? '';
  }

  /// Fetches raw binary response bytes (used for cloud subtitles and `.xml.gz`
  /// XMLTV EPG payloads).
  Future<Uint8List> getBytes(
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, String>? headers,
    bool mobileUa = false,
    Duration? receiveTimeout,
    int? maxBytes,
    CancelToken? cancelToken,
  }) async {
    final mergedHeaders = <String, dynamic>{
      'User-Agent': mobileUa ? mobileUserAgent : desktopUserAgent,
      ...?headers,
    };
    final response = await dio.get<List<int>>(
      url,
      queryParameters: queryParameters,
      cancelToken: cancelToken,
      options: Options(
        headers: mergedHeaders,
        responseType: ResponseType.bytes,
        receiveTimeout: receiveTimeout,
      ),
    );
    final raw = response.data;
    if (raw == null) return Uint8List(0);
    if (maxBytes != null && raw.length > maxBytes) {
      throw FormatException('响应体积超过限制 (${raw.length} > $maxBytes 字节)');
    }
    return raw is Uint8List ? raw : Uint8List.fromList(raw);
  }

  /// Fetches text via the normal system/VPN path first (fast timeout), then
  /// automatically fails over to [dohResolver] (DoH IP + physical `pdp_ip0`/`en0`
  /// TLS SNI + Darwin `IP_BOUND_IF = 25`) when the VPN/system path is blocked,
  /// geo-restricted, or times out.
  Future<String> getTextWithVpnOrDirectFallback(
    String url, {
    Map<String, String>? headers,
    bool mobileUa = false,
    Duration primaryTimeout = const Duration(milliseconds: 4500),
    Duration fallbackTimeout = const Duration(seconds: 5),
    CancelToken? cancelToken,
  }) async {
    try {
      final text = await getText(
        url,
        headers: headers,
        mobileUa: mobileUa,
        receiveTimeout: primaryTimeout,
        cancelToken: cancelToken,
      ).timeout(primaryTimeout);
      if (text.trim().isNotEmpty &&
          !DohResolver.isBlockedResponse(statusCode: 200, body: text)) {
        return text;
      }
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
    } catch (_) {
      // Fall through to DoH + physical NIC direct bypass.
    }
    return getTextWithDohBypass(
      url,
      headers: headers,
      receiveTimeout: fallbackTimeout,
      forceBypass: true,
      cancelToken: cancelToken,
    );
  }

  /// Resilient JSON fetch that tries the system/VPN path first (for GFW-blocked
  /// APIs) and fails over cleanly to DoH + physical NIC TLS SNI direct bypass
  /// (for domestic-only or VPN-throttled APIs), decoding large payloads off the
  /// UI thread via [Isolate.run].
  Future<dynamic> getJsonWithVpnOrDirectFallback(
    String url, {
    Map<String, String>? headers,
    bool mobileUa = false,
    bool allowComments = false,
    Duration primaryTimeout = const Duration(milliseconds: 4500),
    Duration fallbackTimeout = const Duration(seconds: 5),
    CancelToken? cancelToken,
  }) async {
    final text = await getTextWithVpnOrDirectFallback(
      url,
      headers: headers,
      mobileUa: mobileUa,
      primaryTimeout: primaryTimeout,
      fallbackTimeout: fallbackTimeout,
      cancelToken: cancelToken,
    );
    return decodeLenientJsonAsync(text, allowComments: allowComments);
  }

  /// Fetches text via [dohResolver], automatically bypassing Clash Fake-IP
  /// (`198.18.0.0/15`), EdgeOne `567`, `404 MCP_VCLOUD_LIVE`, or timeouts.
  Future<String> getTextWithDohBypass(
    String url, {
    Map<String, String>? headers,
    Duration? receiveTimeout,
    bool forceBypass = false,
    CancelToken? cancelToken,
  }) {
    return dohResolver.getTextWithBypass(
      url,
      headers: headers,
      receiveTimeout: receiveTimeout,
      forceBypass: forceBypass,
      cancelToken: cancelToken,
    );
  }

  Future<dynamic> getJson(
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, String>? headers,
    bool mobileUa = false,
    bool allowComments = false,
    Duration? receiveTimeout,
    CancelToken? cancelToken,
  }) async {
    final text = await getText(
      url,
      queryParameters: queryParameters,
      headers: headers,
      mobileUa: mobileUa,
      receiveTimeout: receiveTimeout,
      cancelToken: cancelToken,
    );
    return decodeLenientJsonAsync(text, allowComments: allowComments);
  }

  Future<Response<String>> postResponse(
    String url, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Map<String, String>? headers,
    String contentType = Headers.jsonContentType,
    bool mobileUa = false,
    Duration? receiveTimeout,
    bool Function(int?)? validateStatus,
    CancelToken? cancelToken,
  }) async {
    final mergedHeaders = <String, dynamic>{
      'User-Agent': mobileUa ? mobileUserAgent : desktopUserAgent,
      ...?headers,
    };
    final body = (contentType == Headers.jsonContentType &&
            data != null &&
            data is! String)
        ? jsonEncode(data)
        : data;
    return dio.post<String>(
      url,
      data: body,
      queryParameters: queryParameters,
      cancelToken: cancelToken,
      options: Options(
        headers: mergedHeaders,
        contentType: contentType,
        responseType: ResponseType.plain,
        receiveTimeout: receiveTimeout,
        validateStatus: validateStatus,
      ),
    );
  }

  Future<dynamic> postJson(
    String url, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Map<String, String>? headers,
    bool mobileUa = false,
    bool allowComments = false,
    Duration? receiveTimeout,
    CancelToken? cancelToken,
  }) async {
    final response = await postResponse(
      url,
      data: data,
      queryParameters: queryParameters,
      headers: headers,
      mobileUa: mobileUa,
      receiveTimeout: receiveTimeout,
      cancelToken: cancelToken,
    );
    return decodeLenientJsonAsync(
      response.data ?? '',
      allowComments: allowComments,
    );
  }

  /// Offloads lenient JSON decoding to a background [Isolate.run] when payload
  /// length exceeds [isolateThresholdChars] (48 KiB), keeping UI frame times smooth.
  static Future<dynamic> decodeLenientJsonAsync(
    String raw, {
    bool allowComments = false,
    int isolateThresholdChars = isolateJsonThresholdChars,
  }) {
    if (raw.length >= isolateThresholdChars) {
      return Isolate.run(
        () => decodeLenientJson(raw, allowComments: allowComments),
      );
    }
    return Future<dynamic>.sync(
      () => decodeLenientJson(raw, allowComments: allowComments),
    );
  }

  /// Lenient JSON decoder handling UTF-8 BOM, `text/plain` bodies, optional
  /// comments, and leading/trailing garbage outside the outermost JSON braces.
  static dynamic decodeLenientJson(String raw, {bool allowComments = false}) {
    var text = raw;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = allowComments ? JsonCommentStripper.strip(text).trim() : text.trim();
    if (text.isEmpty) {
      throw const FormatException('Empty JSON response');
    }
    try {
      return jsonDecode(text);
    } on FormatException {
      // Some CMS endpoints prepend PHP warnings before the JSON object/array.
      final objStart = text.indexOf('{');
      final arrStart = text.indexOf('[');
      int start = -1;
      String closeChar = '}';
      if (objStart >= 0 && (arrStart < 0 || objStart < arrStart)) {
        start = objStart;
        closeChar = '}';
      } else if (arrStart >= 0) {
        start = arrStart;
        closeChar = ']';
      }
      if (start >= 0) {
        final end = text.lastIndexOf(closeChar);
        if (end > start) {
          final slice = text.substring(start, end + 1);
          return jsonDecode(slice);
        }
      }
      rethrow;
    }
  }

  /// Extracts `name=value` cookie pairs from `Set-Cookie` response headers and
  /// merges them with an optional existing cookie string.
  static String mergeSetCookieHeaders(
    List<String>? setCookies, {
    String existingCookie = '',
  }) {
    final jar = <String, String>{};
    if (existingCookie.trim().isNotEmpty) {
      for (final part in existingCookie.split(';')) {
        final idx = part.indexOf('=');
        if (idx > 0) {
          final k = part.substring(0, idx).trim();
          final v = part.substring(idx + 1).trim();
          if (k.isNotEmpty) jar[k] = v;
        }
      }
    }
    if (setCookies != null) {
      for (final header in setCookies) {
        final firstSemi = header.indexOf(';');
        final pair =
            (firstSemi >= 0 ? header.substring(0, firstSemi) : header).trim();
        final idx = pair.indexOf('=');
        if (idx > 0) {
          final k = pair.substring(0, idx).trim();
          final v = pair.substring(idx + 1).trim();
          if (k.isNotEmpty) jar[k] = v;
        }
      }
    }
    return jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }
}
