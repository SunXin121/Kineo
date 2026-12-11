import 'package:dio/dio.dart';

import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import 'pansou_models.dart';

class _CachedAuthToken {
  const _CachedAuthToken({
    required this.apiUrl,
    required this.username,
    required this.token,
    required this.expiresAtSec,
  });

  final String apiUrl;
  final String username;
  final String token;
  final int expiresAtSec;
}

class PansouException implements Exception {
  const PansouException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Complete PanSou API client ported from `moontv-desktop/src-tauri/src/pansou.rs`:
/// - `POST /api/auth/login` with cached Bearer token, in-flight login deduplication & 401 single retry
/// - `POST /api/search` (`res: "merge"`, `cloud_types`, `refresh`) with in-flight deduplication & background-isolate JSON decoding
/// - `GET /api/health` (10s timeout)
/// - Keyword blacklist & enabled cloud-type filtering
class PansouService {
  PansouService({
    required this.storage,
    HttpClient? httpClient,
  }) : _http = httpClient ?? HttpClient();

  static final RegExp _trailingSlashRe = RegExp(r'/+$');

  final StorageService storage;
  final HttpClient _http;
  _CachedAuthToken? _cachedToken;
  Future<String?>? _loginInFlight;
  final Map<String, Future<PansouSearchResult>> _searchInFlight = {};

  void clearToken() {
    _cachedToken = null;
  }

  static String normalizeBaseUrl(String raw) {
    var s = raw.trim().replaceAll(_trailingSlashRe, '');
    if (s.isEmpty) {
      throw const PansouException('请先在设置页配置 PanSou 盘搜 API 地址');
    }
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    return s;
  }

  PansouSettings get _effectiveSettings =>
      storage.isInitialized ? storage.getPansouSettings() : PansouSettings.defaults;

  Future<String?> _getAuthToken(
    String baseUrl,
    PansouSettings cfg, {
    bool forceRefresh = false,
  }) async {
    final user = cfg.username.trim();
    final pass = cfg.password;
    if (user.isEmpty || pass.isEmpty) return null;

    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cached = _cachedToken;
    if (!forceRefresh &&
        cached != null &&
        cached.apiUrl == baseUrl &&
        cached.username == user &&
        cached.expiresAtSec - nowSec > 300) {
      return cached.token;
    }

    if (!forceRefresh && _loginInFlight != null) {
      return _loginInFlight!;
    }

    final future = () async {
      final resp = await _http.postResponse(
        '$baseUrl/api/auth/login',
        data: {'username': user, 'password': pass},
        receiveTimeout: const Duration(seconds: 15),
        validateStatus: (_) => true,
      );

      final status = resp.statusCode ?? 0;
      final rawText = resp.data ?? '';
      dynamic parsed;
      try {
        parsed = HttpClient.decodeLenientJson(rawText);
      } catch (_) {
        parsed = null;
      }

      if (status < 200 || status >= 300) {
        final errMsg =
            _extractErrorString(parsed) ?? 'PanSou 登录失败 (HTTP $status)';
        throw PansouException(errMsg);
      }

      final map = parsed is Map
          ? Map<String, dynamic>.from(parsed)
          : <String, dynamic>{};
      final inner = map['data'] is Map
          ? Map<String, dynamic>.from(map['data'] as Map)
          : map;
      final token = (inner['token'] ?? '').toString().trim();
      if (token.isEmpty) {
        throw const PansouException('PanSou 登录未返回 token');
      }
      final exp = inner['expires_at'] is num
          ? (inner['expires_at'] as num).toInt()
          : (inner['expiresAt'] is num
              ? (inner['expiresAt'] as num).toInt()
              : nowSec + 3600);

      _cachedToken = _CachedAuthToken(
        apiUrl: baseUrl,
        username: user,
        token: token,
        expiresAtSec: exp,
      );
      return token;
    }();

    _loginInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_loginInFlight, future)) {
        _loginInFlight = null;
      }
    }
  }

  /// Returns all natively supported cloud drives that currently have credentials
  /// configured in [storage]. Falls back to all supported drives (`quark`, `uc`,
  /// `baidu`) when no cloud account has been bound yet.
  List<String> resolveDefaultCloudTypes() {
    if (storage.isInitialized) {
      final configured = <String>[
        if (storage.quarkCookie.trim().isNotEmpty) 'quark',
        if (storage.ucCookie.trim().isNotEmpty) 'uc',
        if (storage.baiduCookie.trim().isNotEmpty) 'baidu',
      ];
      if (configured.isNotEmpty) {
        return configured;
      }
    }
    return PansouCloudCatalog.supportedCloudCodes.toList();
  }

  /// Searches PanSou (`POST {baseUrl}/api/search`) and applies keyword blacklist
  /// & cloud-type filtering. Defaults to all configured cloud drives when
  /// [cloudTypes] is omitted.
  Future<PansouSearchResult> search(
    String keyword, {
    List<String>? cloudTypes,
    bool refresh = false,
    PansouSettings? settingsOverride,
  }) {
    return _searchInternal(
      keyword,
      cloudTypes: cloudTypes,
      refresh: refresh,
      settingsOverride: settingsOverride,
    );
  }

  /// Cancellation-aware companion to [search] that delegates to [search] on
  /// subclasses so test overrides remain 100% compatible.
  Future<PansouSearchResult> searchCancelable(
    String keyword, {
    List<String>? cloudTypes,
    bool refresh = false,
    PansouSettings? settingsOverride,
    CancelToken? cancelToken,
  }) {
    if (runtimeType != PansouService || cancelToken == null) {
      return search(
        keyword,
        cloudTypes: cloudTypes,
        refresh: refresh,
        settingsOverride: settingsOverride,
      );
    }
    return _searchInternal(
      keyword,
      cloudTypes: cloudTypes,
      refresh: refresh,
      settingsOverride: settingsOverride,
      cancelToken: cancelToken,
    );
  }

  Future<PansouSearchResult> _searchInternal(
    String keyword, {
    List<String>? cloudTypes,
    bool refresh = false,
    PansouSettings? settingsOverride,
    CancelToken? cancelToken,
  }) async {
    final cfg = settingsOverride ?? _effectiveSettings;
    if (!cfg.enabled) {
      throw const PansouException('PanSou 盘搜已在设置中关闭');
    }
    final kw = keyword.trim();
    if (kw.isEmpty) return PansouSearchResult.empty;

    final baseUrl = normalizeBaseUrl(cfg.apiUrl);
    final effectiveClouds = (cloudTypes != null && cloudTypes.isNotEmpty)
        ? cloudTypes
            .map(PansouCloudCatalog.normalizeCloudCode)
            .where(PansouCloudCatalog.supportedCloudCodes.contains)
            .toSet()
            .toList()
        : resolveDefaultCloudTypes();
    if (effectiveClouds.isEmpty) {
      throw const PansouException('请选择至少一个支持的网盘进行搜索');
    }

    final inflightKey =
        '$baseUrl|$kw|${effectiveClouds.join(",")}|${cfg.keywordBlacklist.join(",")}';
    if (!refresh && cancelToken == null) {
      final existing = _searchInFlight[inflightKey];
      if (existing != null) return existing;
    }

    final future = _executeSearch(
      baseUrl: baseUrl,
      kw: kw,
      effectiveClouds: effectiveClouds,
      refresh: refresh,
      cfg: cfg,
      cancelToken: cancelToken,
    );
    if (!refresh && cancelToken == null) {
      _searchInFlight[inflightKey] = future;
    }
    try {
      return await future;
    } finally {
      if (identical(_searchInFlight[inflightKey], future)) {
        _searchInFlight.remove(inflightKey);
      }
    }
  }

  Future<PansouSearchResult> _executeSearch({
    required String baseUrl,
    required String kw,
    required List<String> effectiveClouds,
    required bool refresh,
    required PansouSettings cfg,
    CancelToken? cancelToken,
  }) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final token = await _getAuthToken(
        baseUrl,
        cfg,
        forceRefresh: attempt > 0,
      );
      final headers = <String, String>{
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };
      final body = <String, dynamic>{
        'kw': kw,
        'res': 'merge',
        if (refresh) 'refresh': true,
        'cloud_types': effectiveClouds,
      };

      Response<String> resp;
      try {
        resp = await _http.postResponse(
          '$baseUrl/api/search',
          data: body,
          headers: headers,
          receiveTimeout: const Duration(seconds: 30),
          validateStatus: (_) => true,
          cancelToken: cancelToken,
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        throw PansouException(_formatDioError(e));
      }

      final status = resp.statusCode ?? 0;
      if (status == 401 && attempt == 0 && token != null) {
        clearToken();
        continue;
      }

      final rawText = resp.data ?? '';
      dynamic decoded;
      try {
        decoded = await HttpClient.decodeLenientJsonAsync(rawText);
      } catch (_) {
        decoded = null;
      }

      if (status < 200 || status >= 300) {
        final errMsg =
            _extractErrorString(decoded) ?? 'PanSou 搜索失败 (HTTP $status)';
        throw PansouException(errMsg);
      }

      var result = parseSearchResponse(decoded);
      result = applyKeywordBlacklist(result, cfg.keywordBlacklist);
      result = filterByEnabledClouds(result, effectiveClouds.toSet());
      return result;
    }

    throw const PansouException('PanSou 认证失败，请检查用户名与密码');
  }

  /// Tests connectivity via `GET {baseUrl}/api/health` (10s timeout).
  Future<String> healthCheck(String apiUrl) async {
    final baseUrl = normalizeBaseUrl(apiUrl);
    Response<String> resp;
    try {
      resp = await _http.getResponse(
        '$baseUrl/api/health',
        receiveTimeout: const Duration(seconds: 10),
        validateStatus: (_) => true,
      );
    } on DioException catch (e) {
      throw PansouException(_formatDioError(e));
    }

    final statusCode = resp.statusCode ?? 0;
    if (statusCode < 200 || statusCode >= 300) {
      throw PansouException('PanSou 健康检查失败 (HTTP $statusCode)');
    }

    String healthStatus = 'ok';
    try {
      final decoded = HttpClient.decodeLenientJson(resp.data ?? '');
      if (decoded is Map) {
        final dataObj = decoded['data'];
        final raw = decoded['status'] ??
            (dataObj is Map ? dataObj['status'] : null);
        if (raw != null && raw.toString().trim().isNotEmpty) {
          healthStatus = raw.toString().trim();
        }
      }
    } catch (_) {
      // Plain 2xx response without JSON body still counts as healthy.
    }

    final lower = healthStatus.toLowerCase();
    if (lower == 'ok' || lower == 'healthy') {
      return 'PanSou 服务连接正常';
    }
    throw PansouException('PanSou 状态异常: $healthStatus');
  }

  /// Parses PanSou `/api/search` JSON payload (`data.merged_by_type` or root `merged_by_type`).
  static PansouSearchResult parseSearchResponse(dynamic raw) {
    if (raw is! Map) return PansouSearchResult.empty;
    final root = Map<String, dynamic>.from(raw);
    final inner = root['data'] is Map
        ? Map<String, dynamic>.from(root['data'] as Map)
        : root;

    final rawMerged = inner['merged_by_type'] ?? inner['mergedByType'];
    final merged = <String, List<PansouLink>>{};
    var computedTotal = 0;

    if (rawMerged is Map) {
      rawMerged.forEach((rawKey, rawVal) {
        if (rawVal is! List) return;
        final cloud = PansouCloudCatalog.normalizeCloudCode(rawKey.toString());
        if (cloud.isEmpty) return;
        final links = <PansouLink>[];
        for (final item in rawVal) {
          if (item is Map) {
            final parsed = PansouLink.fromJson(Map<String, dynamic>.from(item));
            if (parsed.url.isNotEmpty) {
              links.add(parsed);
            }
          }
        }
        if (links.isNotEmpty) {
          merged.putIfAbsent(cloud, () => []).addAll(links);
          computedTotal += links.length;
        }
      });
    }

    final reportedTotal =
        inner['total'] is num ? (inner['total'] as num).toInt() : computedTotal;
    return PansouSearchResult(
      total: reportedTotal > computedTotal ? reportedTotal : computedTotal,
      mergedByType: merged,
    );
  }

  /// Drops links whose lowercased `"{note} {source} {url}"` contains any
  /// blacklist keyword (ported from `pansou.rs:apply_keyword_blacklist`).
  static PansouSearchResult applyKeywordBlacklist(
    PansouSearchResult input,
    List<String> blacklist,
  ) {
    final terms = blacklist
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();
    if (terms.isEmpty) return input;

    final filtered = <String, List<PansouLink>>{};
    var total = 0;
    input.mergedByType.forEach((cloud, links) {
      final kept = links.where((link) {
        final hay = '${link.note} ${link.source} ${link.url}'.toLowerCase();
        return !terms.any(hay.contains);
      }).toList();
      if (kept.isNotEmpty) {
        filtered[cloud] = kept;
        total += kept.length;
      }
    });
    return PansouSearchResult(total: total, mergedByType: filtered);
  }

  static PansouSearchResult filterByEnabledClouds(
    PansouSearchResult input,
    Set<String> enabledClouds,
  ) {
    final filtered = <String, List<PansouLink>>{};
    var total = 0;
    input.mergedByType.forEach((cloud, links) {
      final norm = PansouCloudCatalog.normalizeCloudCode(cloud);
      if (enabledClouds.contains(norm) && links.isNotEmpty) {
        filtered[norm] = links;
        total += links.length;
      }
    });
    return PansouSearchResult(total: total, mergedByType: filtered);
  }

  static String? _extractErrorString(dynamic decoded) {
    if (decoded is! Map) return null;
    final err = decoded['error'] ?? decoded['message'] ?? decoded['msg'];
    if (err != null && err.toString().trim().isNotEmpty) {
      return err.toString().trim();
    }
    return null;
  }

  static String _formatDioError(DioException e) {
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout) {
      return 'PanSou 请求超时，请检查服务地址或网络连接';
    }
    if (e.type == DioExceptionType.connectionError) {
      return '无法连接到 PanSou 服务，请检查 API 地址是否正确';
    }
    final status = e.response?.statusCode;
    if (status != null) {
      return 'PanSou 服务异常 (HTTP $status)';
    }
    return 'PanSou 网络错误：${e.message ?? e}';
  }
}
