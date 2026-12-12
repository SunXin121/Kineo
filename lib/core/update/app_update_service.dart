import 'dart:async';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../utils/http_client.dart';

/// Current lifecycle status of a GitHub release update check.
enum AppUpdateStatus {
  idle,
  checking,
  upToDate,
  updateAvailable,
  error,
}

/// Downloadable binary asset attached to a GitHub release.
@immutable
class AppReleaseAsset {
  const AppReleaseAsset({
    required this.name,
    required this.downloadUrl,
    this.sizeBytes = 0,
  });

  final String name;
  final String downloadUrl;
  final int sizeBytes;

  factory AppReleaseAsset.fromGitHubJson(Map<String, dynamic> json) {
    final rawSize = json['size'];
    return AppReleaseAsset(
      name: (json['name'] ?? '').toString().trim(),
      downloadUrl: (json['browser_download_url'] ?? '').toString().trim(),
      sizeBytes: rawSize is num ? rawSize.toInt() : 0,
    );
  }

  String get formattedSize => formatSizeBytes(sizeBytes);

  static String formatSizeBytes(int bytes) {
    if (bytes <= 0) return '';
    const kb = 1024.0;
    const mb = kb * 1024.0;
    const gb = mb * 1024.0;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(1)} KB';
    return '$bytes B';
  }
}

/// Parsed GitHub release metadata.
@immutable
class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.title,
    required this.htmlUrl,
    this.body = '',
    this.publishedAt,
    this.prerelease = false,
    this.assets = const [],
  });

  final String tagName;
  final String version;
  final String title;
  final String htmlUrl;
  final String body;
  final DateTime? publishedAt;
  final bool prerelease;
  final List<AppReleaseAsset> assets;

  /// Canonical display tag, ensuring a leading `v` (e.g. `v1.0.21`).
  String get displayTag {
    final trimmed = tagName.trim();
    if (trimmed.isNotEmpty) {
      return trimmed.startsWith('v') || trimmed.startsWith('V')
          ? 'v${trimmed.substring(1)}'
          : 'v$trimmed';
    }
    return version.isNotEmpty ? 'v$version' : '';
  }

  /// Selects the most appropriate release binary for the active OS platform.
  AppReleaseAsset? preferredAssetForPlatform({String? platformOverride}) {
    if (assets.isEmpty) return null;
    final platform = (platformOverride ?? _currentPlatformKey()).toLowerCase();

    AppReleaseAsset? firstWhere(bool Function(String lowerName) test) {
      for (final asset in assets) {
        if (asset.downloadUrl.isEmpty) continue;
        final lower = asset.name.toLowerCase();
        if (lower.contains('sha256')) continue;
        if (test(lower)) return asset;
      }
      return null;
    }

    return switch (platform) {
      'macos' => firstWhere((n) => n.endsWith('.dmg')) ??
          firstWhere((n) => n.contains('macos')),
      'windows' => firstWhere(
            (n) =>
                n.contains('windows') &&
                (n.endsWith('.exe') || n.endsWith('.msi')),
          ) ??
          firstWhere((n) => n.endsWith('.exe') || n.endsWith('.msi')) ??
          firstWhere((n) => n.contains('windows') && n.endsWith('.zip')) ??
          firstWhere((n) => n.contains('windows')),
      'linux' => firstWhere((n) => n.endsWith('.appimage')) ??
          firstWhere((n) => n.endsWith('.deb')) ??
          firstWhere((n) => n.contains('linux') && n.endsWith('.tar.gz')),
      'android' => firstWhere((n) => n.contains('arm64') && n.endsWith('.apk')) ??
          firstWhere((n) => n.endsWith('.apk')),
      'ios' => firstWhere((n) => n.endsWith('.ipa')),
      _ => null,
    };
  }

  static String _currentPlatformKey() {
    if (kIsWeb) return 'web';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return 'unknown';
  }

  static AppReleaseInfo? fromGitHubJson(
    Map<String, dynamic> json, {
    required String fallbackHtmlUrl,
  }) {
    final tagName = (json['tag_name'] ?? '').toString().trim();
    if (tagName.isEmpty) return null;

    final normalized = AppUpdateService.normalizeVersion(tagName);
    final rawName = (json['name'] ?? '').toString().trim();
    final rawHtmlUrl = (json['html_url'] ?? '').toString().trim();
    final rawBody = (json['body'] ?? '').toString().trim();
    final rawPublished = (json['published_at'] ?? '').toString().trim();

    final parsedAssets = <AppReleaseAsset>[];
    final rawAssets = json['assets'];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is Map) {
          final asset = AppReleaseAsset.fromGitHubJson(
            Map<String, dynamic>.from(item),
          );
          if (asset.name.isNotEmpty && asset.downloadUrl.isNotEmpty) {
            parsedAssets.add(asset);
          }
        }
      }
    }

    return AppReleaseInfo(
      tagName: tagName,
      version: normalized,
      title: rawName.isNotEmpty ? rawName : 'Kineo $tagName',
      htmlUrl: rawHtmlUrl.isNotEmpty ? rawHtmlUrl : fallbackHtmlUrl,
      body: rawBody,
      publishedAt: rawPublished.isNotEmpty ? DateTime.tryParse(rawPublished) : null,
      prerelease: json['prerelease'] == true,
      assets: List<AppReleaseAsset>.unmodifiable(parsedAssets),
    );
  }
}

/// Immutable snapshot of the latest update check state.
@immutable
class AppUpdateCheckState {
  const AppUpdateCheckState({
    required this.status,
    required this.currentVersion,
    this.latestRelease,
    this.checkedAt,
    this.errorMessage = '',
  });

  const AppUpdateCheckState.idle({required String currentVersion})
      : this(
          status: AppUpdateStatus.idle,
          currentVersion: currentVersion,
        );

  final AppUpdateStatus status;
  final String currentVersion;
  final AppReleaseInfo? latestRelease;
  final DateTime? checkedAt;
  final String errorMessage;

  bool get isChecking => status == AppUpdateStatus.checking;
  bool get hasUpdate =>
      status == AppUpdateStatus.updateAvailable && latestRelease != null;
  bool get isUpToDate => status == AppUpdateStatus.upToDate;
  bool get hasError => status == AppUpdateStatus.error;

  String get currentVersionTag => 'v$currentVersion';
  String get currentAppLabel => 'Kineo v$currentVersion';
}

/// Automatic GitHub Releases update checker for Kineo.
///
/// Queries `https://api.github.com/repos/SunXin121/Kineo/releases/latest` first,
/// gracefully falling back to the unauthenticated web redirect endpoint
/// (`https://github.com/SunXin121/Kineo/releases/latest`) if GitHub API rate
/// limits (`403` / `429`) are hit, and caches successful checks for [cacheTtl]
/// while deduplicating concurrent requests.
class AppUpdateService extends ChangeNotifier {
  AppUpdateService({
    HttpClient? httpClient,
    String currentVersion = defaultCurrentVersion,
    this.repoOwner = defaultRepoOwner,
    this.repoName = defaultRepoName,
    this.cacheTtl = const Duration(minutes: 10),
    this.requestTimeout = const Duration(seconds: 10),
    DateTime Function()? clock,
  })  : _http = httpClient ?? HttpClient(),
        currentVersion = normalizeVersion(currentVersion),
        _clock = clock ?? DateTime.now {
    _state = AppUpdateCheckState.idle(currentVersion: this.currentVersion);
  }

  /// Current application semantic version (must stay synced with `pubspec.yaml`).
  static const String defaultCurrentVersion = '1.0.21';

  /// Official Kineo GitHub repository coordinates.
  static const String defaultRepoOwner = 'SunXin121';
  static const String defaultRepoName = 'Kineo';

  final HttpClient _http;
  final String currentVersion;
  final String repoOwner;
  final String repoName;
  final Duration cacheTtl;
  final Duration requestTimeout;
  final DateTime Function() _clock;

  late AppUpdateCheckState _state;
  Future<AppUpdateCheckState>? _inFlight;
  CancelToken? _activeCancelToken;
  bool _disposed = false;

  AppUpdateCheckState get state => _state;

  String get repoUrl => 'https://github.com/$repoOwner/$repoName';
  String get releasesPageUrl => '$repoUrl/releases';
  String get latestReleaseWebUrl => '$repoUrl/releases/latest';
  String get latestReleaseApiUrl =>
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';
  String get releasesListApiUrl =>
      'https://api.github.com/repos/$repoOwner/$repoName/releases?per_page=5';

  Map<String, String> get _githubApiHeaders => <String, String>{
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'Kineo/$currentVersion',
      };

  /// Checks GitHub for a newer release.
  ///
  /// When [force] is `false` (default for automatic checks), a recent non-error
  /// result within [cacheTtl] is reused immediately and concurrent calls share
  /// the same in-flight request.
  Future<AppUpdateCheckState> checkForUpdates({bool force = false}) {
    if (_disposed) return Future<AppUpdateCheckState>.value(_state);

    if (_inFlight != null) {
      return _inFlight!;
    }

    if (!force &&
        _state.checkedAt != null &&
        (_state.status == AppUpdateStatus.upToDate ||
            _state.status == AppUpdateStatus.updateAvailable)) {
      final elapsed = _clock().difference(_state.checkedAt!);
      if (elapsed >= Duration.zero && elapsed < cacheTtl) {
        return Future<AppUpdateCheckState>.value(_state);
      }
    }

    final future = _runCheck();
    _inFlight = future;
    future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
    return future;
  }

  Future<AppUpdateCheckState> _runCheck() async {
    final cancelToken = CancelToken();
    _activeCancelToken = cancelToken;

    _emit(
      AppUpdateCheckState(
        status: AppUpdateStatus.checking,
        currentVersion: currentVersion,
        latestRelease: _state.latestRelease,
        checkedAt: _state.checkedAt,
      ),
    );

    try {
      final release = await _fetchLatestRelease(cancelToken);
      if (_disposed || cancelToken.isCancelled) return _state;

      final checkedAt = _clock();
      if (release == null) {
        return _emit(
          AppUpdateCheckState(
            status: AppUpdateStatus.upToDate,
            currentVersion: currentVersion,
            checkedAt: checkedAt,
          ),
        );
      }

      final cmp = compareVersions(release.version, currentVersion);
      return _emit(
        AppUpdateCheckState(
          status: cmp > 0
              ? AppUpdateStatus.updateAvailable
              : AppUpdateStatus.upToDate,
          currentVersion: currentVersion,
          latestRelease: release,
          checkedAt: checkedAt,
        ),
      );
    } on DioException catch (e) {
      if (_disposed || e.type == DioExceptionType.cancel) return _state;
      return _emit(
        AppUpdateCheckState(
          status: AppUpdateStatus.error,
          currentVersion: currentVersion,
          latestRelease: _state.latestRelease,
          checkedAt: _clock(),
          errorMessage: _formatDioError(e),
        ),
      );
    } on _UpdateCheckException catch (e) {
      if (_disposed || cancelToken.isCancelled) return _state;
      return _emit(
        AppUpdateCheckState(
          status: AppUpdateStatus.error,
          currentVersion: currentVersion,
          latestRelease: _state.latestRelease,
          checkedAt: _clock(),
          errorMessage: e.message,
        ),
      );
    } catch (_) {
      if (_disposed || cancelToken.isCancelled) return _state;
      return _emit(
        AppUpdateCheckState(
          status: AppUpdateStatus.error,
          currentVersion: currentVersion,
          latestRelease: _state.latestRelease,
          checkedAt: _clock(),
          errorMessage: '检查更新失败，请稍后重试',
        ),
      );
    } finally {
      if (identical(_activeCancelToken, cancelToken)) {
        _activeCancelToken = null;
      }
    }
  }

  Future<AppReleaseInfo?> _fetchLatestRelease(CancelToken cancelToken) async {
    final response = await _http.getResponse(
      latestReleaseApiUrl,
      headers: _githubApiHeaders,
      receiveTimeout: requestTimeout,
      validateStatus: (status) => status != null && status >= 200 && status < 500,
      cancelToken: cancelToken,
    );

    final statusCode = response.statusCode ?? 0;
    if (statusCode == 200) {
      final decoded = await HttpClient.decodeLenientJsonAsync(
        response.data ?? '',
      );
      if (decoded is Map) {
        final release = AppReleaseInfo.fromGitHubJson(
          Map<String, dynamic>.from(decoded),
          fallbackHtmlUrl: latestReleaseWebUrl,
        );
        if (release != null) return release;
      }
      throw const _UpdateCheckException('解析 GitHub 版本信息失败');
    }

    // API rate limit (403/429): fall back to GitHub web redirect, which does
    // not consume the unauthenticated REST API quota.
    if (statusCode == 403 || statusCode == 429) {
      final redirected = await _fetchLatestReleaseFromWebRedirect(cancelToken);
      if (redirected != null) return redirected;
      throw const _UpdateCheckException('GitHub 请求频率受限，请稍后重试');
    }

    // 404 on `/releases/latest` occurs when a repository only has pre-releases
    // or has no releases yet; inspect recent releases list before giving up.
    if (statusCode == 404) {
      return _fetchLatestFromReleasesList(cancelToken);
    }

    throw _UpdateCheckException('无法连接 GitHub（HTTP $statusCode）');
  }

  Future<AppReleaseInfo?> _fetchLatestFromReleasesList(
    CancelToken cancelToken,
  ) async {
    final response = await _http.getResponse(
      releasesListApiUrl,
      headers: _githubApiHeaders,
      receiveTimeout: requestTimeout,
      validateStatus: (status) => status != null && status >= 200 && status < 500,
      cancelToken: cancelToken,
    );

    if ((response.statusCode ?? 0) != 200) {
      return null;
    }

    final decoded = await HttpClient.decodeLenientJsonAsync(
      response.data ?? '',
    );
    if (decoded is! List) return null;

    for (final item in decoded) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      if (map['draft'] == true) continue;
      final release = AppReleaseInfo.fromGitHubJson(
        map,
        fallbackHtmlUrl: releasesPageUrl,
      );
      if (release != null) return release;
    }
    return null;
  }

  Future<AppReleaseInfo?> _fetchLatestReleaseFromWebRedirect(
    CancelToken cancelToken,
  ) async {
    try {
      final response = await _http.getResponse(
        latestReleaseWebUrl,
        headers: <String, String>{
          'User-Agent': 'Kineo/$currentVersion',
          'Accept': 'text/html,application/xhtml+xml,*/*',
        },
        followRedirects: false,
        receiveTimeout: requestTimeout,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 400,
        cancelToken: cancelToken,
      );

      final location = response.headers.value('location')?.trim() ?? '';
      final targetUrl =
          location.isNotEmpty ? location : response.realUri.toString();
      final tag = extractTagFromReleaseUrl(targetUrl);
      if (tag == null || tag.isEmpty) return null;

      final resolvedUrl = location.startsWith('http')
          ? location
          : '$repoUrl/releases/tag/${Uri.encodeComponent(tag)}';
      return AppReleaseInfo(
        tagName: tag,
        version: normalizeVersion(tag),
        title: 'Kineo $tag',
        htmlUrl: resolvedUrl,
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return null;
    } catch (_) {
      return null;
    }
  }

  AppUpdateCheckState _emit(AppUpdateCheckState next) {
    _state = next;
    if (!_disposed) {
      notifyListeners();
    }
    return next;
  }

  static String _formatDioError(DioException e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        '连接 GitHub 超时，请稍后重试',
      DioExceptionType.connectionError => '无法连接 GitHub，请检查网络',
      DioExceptionType.badResponse =>
        '无法连接 GitHub（HTTP ${e.response?.statusCode ?? '未知'}）',
      _ => '检查更新失败，请检查网络后重试',
    };
  }

  /// Extracts a release tag from a GitHub release URL such as
  /// `https://github.com/SunXin121/Kineo/releases/tag/v1.0.21`.
  static String? extractTagFromReleaseUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return null;
    final segments = uri.pathSegments;
    for (var i = 0; i < segments.length - 1; i++) {
      if (segments[i] == 'tag' && segments[i + 1].trim().isNotEmpty) {
        return Uri.decodeComponent(segments[i + 1]).trim();
      }
    }
    return null;
  }

  /// Normalizes a version/tag string by stripping a leading `v`/`V` and
  /// trailing `+build` metadata (e.g. `v1.0.20+21` -> `1.0.20`).
  static String normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1).trim();
    }
    final plusIdx = s.indexOf('+');
    if (plusIdx >= 0) {
      s = s.substring(0, plusIdx).trim();
    }
    return s;
  }

  /// Compares two semantic version strings (`a` vs `b`), returning:
  /// - `> 0` if `a` is newer than `b`
  /// - `0` if `a` and `b` represent the same version
  /// - `< 0` if `a` is older than `b`
  ///
  /// Handles optional leading `v`/`V`, `+build` metadata, multi-digit version
  /// segments, differing segment counts (`1.0` == `1.0.0`), and SemVer 2.0.0
  /// pre-release precedence (`1.0.21-rc.2` < `1.0.21-rc.10` < `1.0.21`).
  static int compareVersions(String a, String b) {
    final parsedA = _ParsedSemVer.tryParse(a);
    final parsedB = _ParsedSemVer.tryParse(b);
    if (parsedA == null || parsedB == null) {
      return 0;
    }

    final maxLen = parsedA.core.length > parsedB.core.length
        ? parsedA.core.length
        : parsedB.core.length;
    for (var i = 0; i < maxLen; i++) {
      final segA = i < parsedA.core.length ? parsedA.core[i] : 0;
      final segB = i < parsedB.core.length ? parsedB.core[i] : 0;
      if (segA != segB) return segA.compareTo(segB);
    }

    final preA = parsedA.prerelease;
    final preB = parsedB.prerelease;
    if (preA == null && preB == null) return 0;
    if (preA == null) return 1; // Stable release > pre-release
    if (preB == null) return -1;

    final minPre = preA.length < preB.length ? preA.length : preB.length;
    for (var i = 0; i < minPre; i++) {
      final idA = preA[i];
      final idB = preB[i];
      if (idA == idB) continue;
      final numA = int.tryParse(idA);
      final numB = int.tryParse(idB);
      if (numA != null && numB != null) {
        return numA.compareTo(numB);
      }
      if (numA != null) return -1; // Numeric identifiers have lower precedence
      if (numB != null) return 1;
      return idA.compareTo(idB);
    }
    return preA.length.compareTo(preB.length);
  }

  @override
  void dispose() {
    _disposed = true;
    _activeCancelToken?.cancel('AppUpdateService disposed');
    _activeCancelToken = null;
    super.dispose();
  }
}

class _ParsedSemVer {
  const _ParsedSemVer({
    required this.core,
    required this.prerelease,
  });

  final List<int> core;
  final List<String>? prerelease;

  static _ParsedSemVer? tryParse(String raw) {
    final normalized = AppUpdateService.normalizeVersion(raw);
    if (normalized.isEmpty) return null;

    final dashIdx = normalized.indexOf('-');
    final corePart =
        dashIdx >= 0 ? normalized.substring(0, dashIdx) : normalized;
    final prePart = dashIdx >= 0 ? normalized.substring(dashIdx + 1) : null;

    final segments = corePart.split('.');
    if (segments.isEmpty) return null;

    final coreNums = <int>[];
    for (final seg in segments) {
      final parsed = int.tryParse(seg);
      if (parsed == null || parsed < 0) return null;
      coreNums.add(parsed);
    }

    List<String>? preIds;
    if (prePart != null && prePart.isNotEmpty) {
      preIds = prePart.split('.').where((s) => s.isNotEmpty).toList();
      if (preIds.isEmpty) preIds = null;
    }

    return _ParsedSemVer(core: coreNums, prerelease: preIds);
  }
}

class _UpdateCheckException implements Exception {
  const _UpdateCheckException(this.message);
  final String message;
}
