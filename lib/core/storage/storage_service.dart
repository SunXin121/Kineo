import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../danmaku/danmaku_models.dart';
import '../history/play_record_matcher.dart';
import '../models/media_meta.dart';
import '../models/playback_models.dart';
import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../pansou/pansou_models.dart';
import '../player/m3u8_ad_filter.dart';

/// Persisted appearance preference for Kineo.
enum KineoThemeMode {
  dark('dark'),
  light('light'),
  system('system');

  const KineoThemeMode(this.storageKey);

  final String storageKey;

  static KineoThemeMode fromStorageKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'light' => KineoThemeMode.light,
      'system' => KineoThemeMode.system,
      _ => KineoThemeMode.dark,
    };
  }
}

/// Cross-platform persistence and local JSON disk cache layer backed by
/// [SharedPreferences] + `path_provider` (`getApplicationSupportDirectory()`).
class StorageService {
  StorageService({
    SharedPreferences? preferences,
    Directory? supportDirectory,
  })  : _prefs = preferences,
        _supportDir = supportDirectory;

  static const int maxWatchHistory = 200;
  static const int maxSearchHistory = 30;
  static const int danmakuCacheTtlMs = 24 * 60 * 60 * 1000;
  static const String mediaMetaCacheFileName = 'media_meta_cache.json';
  static const String homeSnapshotFileName = 'home_snapshot.json';
  static const String danmakuCacheDirName = 'danmaku_cache';
  static const String subtitleCacheDirName = 'subtitle_cache';
  static const String epgCacheDirName = 'epg_cache';
  static const int subtitleCacheTtlMs = 7 * 24 * 60 * 60 * 1000;
  static const int epgCacheTtlMs = 6 * 60 * 60 * 1000;
  static const int maxCachedSubtitles = 60;

  static const String _kSubscriptionUrl = 'kineo.subscription_url';
  static const String _kSitesJson = 'kineo.sites_json';
  static const String _kActiveSiteKey = 'kineo.active_site_key';
  static const String _kLiveSourcesJson = 'kineo.live_sources_json';
  static const String _kWatchHistoryJson = 'kineo.watch_history_json';
  static const String _kFavoritesJson = 'kineo.favorites_json';
  static const String _kSearchHistory = 'kineo.search_history';
  static const String _kQuarkCookie = 'kineo.quark_cookie';
  static const String _kUcCookie = 'kineo.uc_cookie';
  static const String _kBaiduCookie = 'kineo.baidu_cookie';
  static const String _kDoubanScrapeEnabled = 'kineo.douban_scrape_enabled';
  static const String _kTmdbToken = 'kineo.tmdb_token';
  static const String _kHardwareDecode = 'kineo.player.hardware_decode';
  static const String _kDefaultSpeed = 'kineo.player.default_speed';
  static const String _kAspectRatioMode = 'kineo.player.aspect_ratio_mode';
  static const String _kThemeMode = 'kineo.ui.theme_mode';
  static const String _kDanmakuSettingsJson = 'kineo.danmaku.settings_json';
  static const String _kDanmakuFiltersJson = 'kineo.danmaku.filters_json';
  static const String _kDanmakuMemoryJson = 'kineo.danmaku.memory_json';
  static const String _kPansouSettingsJson = 'kineo.pansou.settings_json';
  static const String _kAdFilterConfigJson = 'kineo.player.ad_filter_json';
  static const String _kDefaultEpgUrl = 'kineo.live.default_epg_url';
  static const String _kDuanjuSourcesCacheJson = 'kineo.duanju.sources_cache_json';

  SharedPreferences? _prefs;
  Directory? _supportDir;
  Map<String, MediaMeta>? _metaCacheDisk;
  Future<Map<String, MediaMeta>>? _metaCacheLoadFuture;
  Map<String, dynamic>? _homeSnapshotsDisk;
  Future<Map<String, dynamic>>? _homeSnapshotsLoadFuture;
  final Map<String, Future<void>> _writeLocks = {};
  int _tmpCounter = 0;

  bool get isInitialized => _prefs != null && _supportDir != null;

  Directory? get supportDirectory => _supportDir;

  Future<Directory> getSupportDirectory() => _ensureSupportDir();

  Future<void> init() async {
    _prefs ??= await SharedPreferences.getInstance();
    _supportDir ??= await getApplicationSupportDirectory();
    if (!_supportDir!.existsSync()) {
      _supportDir!.createSync(recursive: true);
    }
  }

  SharedPreferences get _requirePrefs {
    final p = _prefs;
    if (p == null) {
      throw StateError('StorageService.init() must be called before use.');
    }
    return p;
  }

  Future<Directory> _ensureSupportDir() async {
    _supportDir ??= await getApplicationSupportDirectory();
    if (!_supportDir!.existsSync()) {
      _supportDir!.createSync(recursive: true);
    }
    return _supportDir!;
  }

  // ---------------------------------------------------------------------------
  // Subscription & Sites
  // ---------------------------------------------------------------------------

  String get subscriptionUrl => _requirePrefs.getString(_kSubscriptionUrl) ?? '';

  Future<void> setSubscriptionUrl(String url) async {
    await _requirePrefs.setString(_kSubscriptionUrl, url.trim());
  }

  List<SiteConfig> getSites() {
    final raw = _requirePrefs.getString(_kSitesJson);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => SiteConfig.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveSites(List<SiteConfig> sites) async {
    final encoded = jsonEncode(sites.map((s) => s.toJson()).toList());
    await _requirePrefs.setString(_kSitesJson, encoded);
  }

  String get activeSiteKey => _requirePrefs.getString(_kActiveSiteKey) ?? '';

  Future<void> setActiveSiteKey(String key) async {
    await _requirePrefs.setString(_kActiveSiteKey, key.trim());
  }

  List<LiveSourceConfig> getLiveSources() {
    final raw = _requirePrefs.getString(_kLiveSourcesJson);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => LiveSourceConfig.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveLiveSources(List<LiveSourceConfig> sources) async {
    final encoded = jsonEncode(sources.map((s) => s.toJson()).toList());
    await _requirePrefs.setString(_kLiveSourcesJson, encoded);
  }

  // ---------------------------------------------------------------------------
  // Watch History (max 200, unified per movie/season matching moontv-desktop)
  // ---------------------------------------------------------------------------

  /// Returns raw ungrouped watch history rows persisted in storage.
  List<WatchHistoryItem> getRawWatchHistory() {
    final raw = _requirePrefs.getString(_kWatchHistoryJson);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final items = decoded
          .whereType<Map>()
          .map((e) => WatchHistoryItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      items.sort(PlayRecordMatcher.compareRecency);
      return items;
    } catch (_) {
      return const [];
    }
  }

  /// Returns unified watch history grouped strictly per movie / series season
  /// (consistent with `moontv-desktop` `groupedPlayRecords`), collapsing any
  /// legacy or multi-source duplicate rows into a single entry.
  List<WatchHistoryItem> getWatchHistory() {
    final raw = getRawWatchHistory();
    if (raw.isEmpty) return const [];
    return PlayRecordMatcher.groupWatchHistory(raw)
        .map((g) => g.record)
        .toList();
  }

  /// Returns full per-movie watch history groups including all underlying
  /// source member keys.
  List<WatchHistoryGroup> getGroupedWatchHistory() {
    return PlayRecordMatcher.groupWatchHistory(getRawWatchHistory());
  }

  /// Finds matching watch history for a movie/series across ALL sources.
  /// Matches exact `siteKey::vodId` first, and when [title], [tmdbId], or
  /// [shareUrl] is provided, also finds cross-source records for the same film.
  WatchHistoryItem? findWatchHistory(
    String siteKey,
    String vodId, {
    String title = '',
    String year = '',
    String tmdbId = '',
    String mediaType = '',
    String shareUrl = '',
    String episodeName = '',
    int totalEpisodes = 1,
  }) {
    final raw = getRawWatchHistory();
    if (raw.isEmpty) return null;
    if (title.isEmpty && tmdbId.isEmpty && shareUrl.isEmpty) {
      final targetKey = '$siteKey::$vodId';
      for (final item in raw) {
        if (item.vodKey == targetKey ||
            (item.siteKey == siteKey && item.vodId == vodId)) {
          return item;
        }
      }
      return null;
    }
    return PlayRecordMatcher.findMatchingRecord(
      raw,
      siteKey: siteKey,
      vodId: vodId,
      title: title,
      year: year,
      tmdbId: tmdbId,
      mediaType: mediaType,
      shareUrl: shareUrl,
      episodeName: episodeName,
      totalEpisodes: totalEpisodes,
    );
  }

  /// Finds a watch history item matching [vod] across any source.
  WatchHistoryItem? findWatchHistoryForVod(
    VodItem vod, {
    String tmdbId = '',
    String mediaType = '',
  }) {
    final firstEp = vod.playSources.isNotEmpty &&
            vod.playSources.first.episodes.isNotEmpty
        ? vod.playSources.first.episodes.first
        : null;
    final totalEps = vod.playSources.isNotEmpty
        ? vod.playSources.first.episodes.length
        : 1;
    final shareUrl = (firstEp != null && firstEp.isPanLink) ? firstEp.url : '';
    return findWatchHistory(
      vod.siteKey,
      vod.id,
      title: vod.title,
      year: vod.year,
      tmdbId: tmdbId,
      mediaType: mediaType,
      shareUrl: shareUrl,
      episodeName: firstEp?.name ?? '',
      totalEpisodes: totalEps < 1 ? 1 : totalEps,
    );
  }

  Future<void> upsertWatchHistory(WatchHistoryItem item) async {
    final normalizedKey =
        item.vodKey.isNotEmpty ? item.vodKey : '${item.siteKey}::${item.vodId}';
    final incoming = item.copyWith(
      vodKey: normalizedKey,
      updatedAt: item.updatedAt > 0
          ? item.updatedAt
          : DateTime.now().millisecondsSinceEpoch,
    );

    final existing = getRawWatchHistory();
    final consolidated = PlayRecordMatcher.consolidateIncomingRecord(
      incoming,
      existing,
    );
    final merged = consolidated.mergedRecord;
    final superseded = consolidated.supersededVodKeys;

    final list = existing.toList()
      ..removeWhere(
        (e) =>
            e.vodKey == merged.vodKey ||
            (e.siteKey == merged.siteKey && e.vodId == merged.vodId) ||
            superseded.contains(e.vodKey),
      );
    list.insert(0, merged);
    list.sort(PlayRecordMatcher.compareRecency);
    if (list.length > maxWatchHistory) {
      list.removeRange(maxWatchHistory, list.length);
    }
    await _requirePrefs.setString(
      _kWatchHistoryJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> updateWatchProgress({
    required String siteKey,
    required String vodId,
    required int positionMs,
    required int durationMs,
    String? episodeName,
    int? episodeIndex,
    int? routeIndex,
    String title = '',
  }) async {
    final existing = findWatchHistory(siteKey, vodId, title: title);
    if (existing == null) return;
    await upsertWatchHistory(
      existing.copyWith(
        positionMs: positionMs,
        durationMs: durationMs,
        episodeName: episodeName ?? existing.episodeName,
        episodeIndex: episodeIndex ?? existing.episodeIndex,
        routeIndex: routeIndex ?? existing.routeIndex,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// Backfills scraped cover / year / TMDB metadata onto persisted watch
  /// history row(s) matching [vodKey] (and same-media sibling rows) without
  /// touching playback position, episode index, or recency timestamp.
  Future<bool> patchWatchHistoryMetadata({
    required String vodKey,
    String? posterUrl,
    String? year,
    String? tmdbId,
    String? mediaType,
    bool forceReplacePoster = false,
  }) async {
    final raw = getRawWatchHistory();
    if (raw.isEmpty) return false;

    final groups = PlayRecordMatcher.groupWatchHistory(raw);
    final targetKeys = <String>{vodKey};
    for (final g in groups) {
      if (g.record.vodKey == vodKey || g.memberVodKeys.contains(vodKey)) {
        targetKeys.addAll(g.memberVodKeys);
      }
    }

    final cleanPoster = (posterUrl ?? '').trim();
    final cleanYear = (year ?? '').trim();
    final cleanTmdb = (tmdbId ?? '').trim();
    final cleanMediaType = (mediaType ?? '').trim();

    var changed = false;
    final updated = <WatchHistoryItem>[];
    for (final item in raw) {
      if (!targetKeys.contains(item.vodKey)) {
        updated.add(item);
        continue;
      }
      final nextPoster = (cleanPoster.isNotEmpty &&
              (forceReplacePoster || item.posterUrl.trim().isEmpty))
          ? cleanPoster
          : item.posterUrl;
      final nextYear =
          (cleanYear.isNotEmpty && item.year.trim().isEmpty) ? cleanYear : item.year;
      final nextTmdb = (cleanTmdb.isNotEmpty && item.tmdbId.trim().isEmpty)
          ? cleanTmdb
          : item.tmdbId;
      final nextMediaType =
          (cleanMediaType.isNotEmpty && item.mediaType.trim().isEmpty)
              ? cleanMediaType
              : item.mediaType;

      if (nextPoster != item.posterUrl ||
          nextYear != item.year ||
          nextTmdb != item.tmdbId ||
          nextMediaType != item.mediaType) {
        changed = true;
        updated.add(
          item.copyWith(
            posterUrl: nextPoster,
            year: nextYear,
            tmdbId: nextTmdb,
            mediaType: nextMediaType,
          ),
        );
      } else {
        updated.add(item);
      }
    }

    if (!changed) return false;
    await _requirePrefs.setString(
      _kWatchHistoryJson,
      jsonEncode(updated.map((e) => e.toJson()).toList()),
    );
    return true;
  }

  /// Removes the movie identified by [vodKey] AND all same-media sibling rows
  /// across other sources so deleting a movie from history removes it cleanly.
  Future<void> removeWatchHistory(String vodKey) async {
    final raw = getRawWatchHistory();
    final groups = PlayRecordMatcher.groupWatchHistory(raw);
    final keysToRemove = <String>{vodKey};
    for (final g in groups) {
      if (g.record.vodKey == vodKey || g.memberVodKeys.contains(vodKey)) {
        keysToRemove.addAll(g.memberVodKeys);
      }
    }
    final list = raw.toList()
      ..removeWhere((e) => keysToRemove.contains(e.vodKey));
    await _requirePrefs.setString(
      _kWatchHistoryJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> clearWatchHistory() async {
    await _requirePrefs.remove(_kWatchHistoryJson);
  }

  /// Replaces the entire raw watch history table (sorted newest-first, capped
  /// at [maxWatchHistory]). Used by full configuration backup restore.
  Future<void> replaceWatchHistory(List<WatchHistoryItem> items) async {
    if (items.isEmpty) {
      await _requirePrefs.remove(_kWatchHistoryJson);
      return;
    }
    final deduped = <String, WatchHistoryItem>{};
    for (final raw in items) {
      final key =
          raw.vodKey.isNotEmpty ? raw.vodKey : '${raw.siteKey}::${raw.vodId}';
      if (key == '::' && raw.title.trim().isEmpty) continue;
      final normalized = raw.copyWith(vodKey: key);
      final prev = deduped[key];
      if (prev == null || normalized.updatedAt >= prev.updatedAt) {
        deduped[key] = normalized;
      }
    }
    final list = deduped.values.toList()..sort(PlayRecordMatcher.compareRecency);
    if (list.length > maxWatchHistory) {
      list.removeRange(maxWatchHistory, list.length);
    }
    await _requirePrefs.setString(
      _kWatchHistoryJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  // ---------------------------------------------------------------------------
  // Favorites
  // ---------------------------------------------------------------------------

  List<FavoriteItem> getFavorites() {
    final raw = _requirePrefs.getString(_kFavoritesJson);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final list = decoded
          .whereType<Map>()
          .map((e) => FavoriteItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      list.sort((a, b) => b.addedAt.compareTo(a.addedAt));
      return list;
    } catch (_) {
      return const [];
    }
  }

  bool isFavorite(String siteKey, String vodId) {
    final key = '$siteKey::$vodId';
    return getFavorites().any(
      (f) => f.vodKey == key || (f.siteKey == siteKey && f.vodId == vodId),
    );
  }

  Future<void> addFavorite(FavoriteItem item) async {
    final list = getFavorites().toList()
      ..removeWhere(
        (e) =>
            e.vodKey == item.vodKey ||
            (e.siteKey == item.siteKey && e.vodId == item.vodId),
      );
    list.insert(0, item);
    await _requirePrefs.setString(
      _kFavoritesJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> removeFavorite(String siteKey, String vodId) async {
    final key = '$siteKey::$vodId';
    final list = getFavorites().toList()
      ..removeWhere(
        (e) => e.vodKey == key || (e.siteKey == siteKey && e.vodId == vodId),
      );
    await _requirePrefs.setString(
      _kFavoritesJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  /// Backfills scraped cover poster onto a saved favorite item when missing or
  /// broken without changing its added timestamp or sort position.
  Future<bool> patchFavoritePoster({
    required String vodKey,
    required String posterUrl,
    bool forceReplace = false,
  }) async {
    final cleanPoster = posterUrl.trim();
    if (cleanPoster.isEmpty) return false;
    final list = getFavorites();
    if (list.isEmpty) return false;
    var changed = false;
    final updated = <FavoriteItem>[];
    for (final fav in list) {
      if (fav.vodKey == vodKey &&
          (forceReplace || fav.posterUrl.trim().isEmpty) &&
          fav.posterUrl.trim() != cleanPoster) {
        changed = true;
        updated.add(
          FavoriteItem(
            vodKey: fav.vodKey,
            siteKey: fav.siteKey,
            siteName: fav.siteName,
            vodId: fav.vodId,
            title: fav.title,
            posterUrl: cleanPoster,
            remarks: fav.remarks,
            year: fav.year,
            addedAt: fav.addedAt,
          ),
        );
      } else {
        updated.add(fav);
      }
    }
    if (!changed) return false;
    await _requirePrefs.setString(
      _kFavoritesJson,
      jsonEncode(updated.map((e) => e.toJson()).toList()),
    );
    return true;
  }

  Future<bool> toggleFavorite(FavoriteItem item) async {
    if (isFavorite(item.siteKey, item.vodId)) {
      await removeFavorite(item.siteKey, item.vodId);
      return false;
    } else {
      await addFavorite(item);
      return true;
    }
  }

  /// Replaces the entire favorites list (deduplicated by `vodKey`, sorted
  /// newest-first by `addedAt`). Used by full configuration backup restore.
  Future<void> replaceFavorites(List<FavoriteItem> items) async {
    if (items.isEmpty) {
      await _requirePrefs.remove(_kFavoritesJson);
      return;
    }
    final deduped = <String, FavoriteItem>{};
    for (final item in items) {
      final key = item.vodKey.isNotEmpty
          ? item.vodKey
          : '${item.siteKey}::${item.vodId}';
      if (key == '::' && item.title.trim().isEmpty) continue;
      final prev = deduped[key];
      if (prev == null || item.addedAt >= prev.addedAt) {
        deduped[key] = item;
      }
    }
    final list = deduped.values.toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    await _requirePrefs.setString(
      _kFavoritesJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  // ---------------------------------------------------------------------------
  // Search History (max 30)
  // ---------------------------------------------------------------------------

  List<String> getSearchHistory() {
    return List<String>.from(_requirePrefs.getStringList(_kSearchHistory) ?? const []);
  }

  Future<void> addSearchHistory(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    final list = getSearchHistory()..removeWhere((e) => e == kw);
    list.insert(0, kw);
    if (list.length > maxSearchHistory) {
      list.removeRange(maxSearchHistory, list.length);
    }
    await _requirePrefs.setStringList(_kSearchHistory, list);
  }

  Future<void> removeSearchHistory(String keyword) async {
    final list = getSearchHistory()..removeWhere((e) => e == keyword);
    await _requirePrefs.setStringList(_kSearchHistory, list);
  }

  Future<void> clearSearchHistory() async {
    await _requirePrefs.remove(_kSearchHistory);
  }

  /// Replaces the persisted search history list (trimmed, deduplicated,
  /// preserving order, capped at [maxSearchHistory]).
  Future<void> replaceSearchHistory(List<String> keywords) async {
    final seen = <String>{};
    final cleaned = <String>[];
    for (final raw in keywords) {
      final kw = raw.trim();
      if (kw.isEmpty || !seen.add(kw)) continue;
      cleaned.add(kw);
      if (cleaned.length >= maxSearchHistory) break;
    }
    if (cleaned.isEmpty) {
      await _requirePrefs.remove(_kSearchHistory);
      return;
    }
    await _requirePrefs.setStringList(_kSearchHistory, cleaned);
  }

  // ---------------------------------------------------------------------------
  // Cloud Drive Credentials & Scraper / Player Settings
  // ---------------------------------------------------------------------------

  String get quarkCookie => _requirePrefs.getString(_kQuarkCookie) ?? '';

  Future<void> setQuarkCookie(String cookie) async {
    await _requirePrefs.setString(_kQuarkCookie, cookie.trim());
  }

  String get ucCookie => _requirePrefs.getString(_kUcCookie) ?? '';

  Future<void> setUcCookie(String cookie) async {
    await _requirePrefs.setString(_kUcCookie, cookie.trim());
  }

  String get baiduCookie => _requirePrefs.getString(_kBaiduCookie) ?? '';

  Future<void> setBaiduCookie(String cookie) async {
    await _requirePrefs.setString(_kBaiduCookie, cookie.trim());
  }

  bool get doubanScrapeEnabled =>
      _requirePrefs.getBool(_kDoubanScrapeEnabled) ?? true;

  Future<void> setDoubanScrapeEnabled(bool enabled) async {
    await _requirePrefs.setBool(_kDoubanScrapeEnabled, enabled);
  }

  String get tmdbToken => _requirePrefs.getString(_kTmdbToken) ?? '';

  Future<void> setTmdbToken(String token) async {
    await _requirePrefs.setString(_kTmdbToken, token.trim());
  }

  bool get hardwareDecode => _requirePrefs.getBool(_kHardwareDecode) ?? true;

  Future<void> setHardwareDecode(bool enabled) async {
    await _requirePrefs.setBool(_kHardwareDecode, enabled);
  }

  double get defaultSpeed => _requirePrefs.getDouble(_kDefaultSpeed) ?? 1.0;

  Future<void> setDefaultSpeed(double speed) async {
    await _requirePrefs.setDouble(_kDefaultSpeed, speed.clamp(0.5, 4.0));
  }

  /// Supported values: `'fit'`, `'cover'`, `'fill'`, `'16:9'`, `'4:3'`.
  String get aspectRatioMode =>
      _requirePrefs.getString(_kAspectRatioMode) ?? 'fit';

  Future<void> setAspectRatioMode(String mode) async {
    await _requirePrefs.setString(_kAspectRatioMode, mode.trim());
  }

  /// Supported values: [KineoThemeMode.dark], [KineoThemeMode.light],
  /// [KineoThemeMode.system]. Defaults to [KineoThemeMode.dark].
  KineoThemeMode get themeMode =>
      KineoThemeMode.fromStorageKey(_requirePrefs.getString(_kThemeMode));

  Future<void> setThemeMode(KineoThemeMode mode) async {
    await _requirePrefs.setString(_kThemeMode, mode.storageKey);
  }

  // ---------------------------------------------------------------------------
  // Danmaku Settings, Filter Rules, Selection Memory & 24h Disk Cache
  // ---------------------------------------------------------------------------

  DanmakuSettings getDanmakuSettings() {
    final raw = _requirePrefs.getString(_kDanmakuSettingsJson);
    if (raw == null || raw.isEmpty) return DanmakuSettings.defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return DanmakuSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return DanmakuSettings.defaults;
  }

  Future<void> saveDanmakuSettings(DanmakuSettings settings) async {
    await _requirePrefs.setString(
      _kDanmakuSettingsJson,
      jsonEncode(settings.toJson()),
    );
  }

  // ---------------------------------------------------------------------------
  // PanSou Settings
  // ---------------------------------------------------------------------------

  PansouSettings getPansouSettings() {
    final raw = _requirePrefs.getString(_kPansouSettingsJson);
    if (raw == null || raw.isEmpty) return PansouSettings.defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return PansouSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return PansouSettings.defaults;
  }

  Future<void> savePansouSettings(PansouSettings settings) async {
    await _requirePrefs.setString(
      _kPansouSettingsJson,
      jsonEncode(settings.toJson()),
    );
  }

  // ---------------------------------------------------------------------------
  // VOD M3U8 Ad Filter Settings
  // ---------------------------------------------------------------------------

  M3u8AdFilterConfig getAdFilterConfig() {
    final raw = _requirePrefs.getString(_kAdFilterConfigJson);
    if (raw == null || raw.isEmpty) return M3u8AdFilterConfig.defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return M3u8AdFilterConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return M3u8AdFilterConfig.defaults;
  }

  Future<void> saveAdFilterConfig(M3u8AdFilterConfig config) async {
    await _requirePrefs.setString(
      _kAdFilterConfigJson,
      jsonEncode(config.toJson()),
    );
  }

  // ---------------------------------------------------------------------------
  // Live TV Default EPG URL & Disk Cache (`epg_cache/`)
  // ---------------------------------------------------------------------------

  String get defaultEpgUrl => _requirePrefs.getString(_kDefaultEpgUrl) ?? '';

  Future<void> setDefaultEpgUrl(String url) async {
    await _requirePrefs.setString(_kDefaultEpgUrl, url.trim());
  }

  Future<Directory> _ensureEpgCacheDir() async {
    final root = await _ensureSupportDir();
    final dir = Directory('${root.path}${Platform.pathSeparator}$epgCacheDirName');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  String _epgCacheFileName(String epgUrl) {
    var hash = 0xcbf29ce484222325;
    for (final unit in utf8.encode(epgUrl.trim())) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0x7FFFFFFFFFFFFFFF;
    }
    return 'epg_${hash.toRadixString(16).padLeft(16, '0')}.json';
  }

  Future<String?> readEpgCacheJson(String epgUrl) async {
    if (epgUrl.trim().isEmpty) return null;
    final dir = await _ensureEpgCacheDir();
    final file = File('${dir.path}${Platform.pathSeparator}${_epgCacheFileName(epgUrl)}');
    if (!file.existsSync()) return null;
    try {
      final stat = file.statSync();
      final ageMs = DateTime.now().millisecondsSinceEpoch -
          stat.modified.millisecondsSinceEpoch;
      if (ageMs > epgCacheTtlMs) {
        await file.delete();
        return null;
      }
      final raw = await file.readAsString();
      return raw.isEmpty ? null : raw;
    } catch (_) {
      return null;
    }
  }

  Future<void> writeEpgCacheJson(String epgUrl, String jsonPayload) async {
    if (epgUrl.trim().isEmpty) return;
    final dir = await _ensureEpgCacheDir();
    final file = File('${dir.path}${Platform.pathSeparator}${_epgCacheFileName(epgUrl)}');
    await _atomicWriteString(file, jsonPayload);
  }

  Future<void> clearEpgCache() async {
    final dir = await _ensureEpgCacheDir();
    if (!dir.existsSync()) return;
    for (final f in dir.listSync().whereType<File>()) {
      try {
        await f.delete();
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------------------
  // Short Drama (短剧) Detected Sources Cache
  // ---------------------------------------------------------------------------

  String getDuanjuSourcesCacheRaw() =>
      _requirePrefs.getString(_kDuanjuSourcesCacheJson) ?? '';

  Future<void> saveDuanjuSourcesCacheRaw(String jsonPayload) async {
    await _requirePrefs.setString(_kDuanjuSourcesCacheJson, jsonPayload);
  }

  Future<void> clearDuanjuSourcesCache() async {
    await _requirePrefs.remove(_kDuanjuSourcesCacheJson);
  }

  List<DanmakuFilterRule> getDanmakuFilters() {
    final raw = _requirePrefs.getString(_kDanmakuFiltersJson);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => DanmakuFilterRule.fromJson(Map<String, dynamic>.from(e)))
          .where((r) => r.pattern.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveDanmakuFilters(List<DanmakuFilterRule> rules) async {
    await _requirePrefs.setString(
      _kDanmakuFiltersJson,
      jsonEncode(rules.map((r) => r.toJson()).toList()),
    );
  }

  Future<DanmakuFilterRule> addDanmakuFilter({
    required String pattern,
    bool isRegex = false,
    String note = '',
  }) async {
    final pat = pattern.trim();
    if (pat.isEmpty) {
      throw const FormatException('屏蔽关键词不能为空');
    }
    if (isRegex) {
      try {
        RegExp(pat);
      } catch (e) {
        throw FormatException('正则表达式语法无效：$e');
      }
    }
    final list = getDanmakuFilters().toList();
    final existingIdx = list.indexWhere((r) => r.pattern == pat);
    if (existingIdx >= 0) {
      final updated = list[existingIdx].copyWith(
        isRegex: isRegex,
        enabled: true,
        note: note.isNotEmpty ? note : list[existingIdx].note,
      );
      list[existingIdx] = updated;
      await saveDanmakuFilters(list);
      return updated;
    }
    var maxId = 0;
    for (final r in list) {
      if (r.id > maxId) maxId = r.id;
    }
    final added = DanmakuFilterRule(
      id: maxId + 1,
      pattern: pat,
      isRegex: isRegex,
      enabled: true,
      note: note.trim(),
    );
    list.insert(0, added);
    await saveDanmakuFilters(list);
    return added;
  }

  Future<void> toggleDanmakuFilter(int id, bool enabled) async {
    final list = getDanmakuFilters()
        .map((r) => r.id == id ? r.copyWith(enabled: enabled) : r)
        .toList();
    await saveDanmakuFilters(list);
  }

  Future<void> deleteDanmakuFilter(int id) async {
    final list = getDanmakuFilters().where((r) => r.id != id).toList();
    await saveDanmakuFilters(list);
  }

  Future<void> clearDanmakuFilters() async {
    await _requirePrefs.remove(_kDanmakuFiltersJson);
  }

  Future<int> importDanmakuFilters(
    List<({String pattern, bool isRegex, bool enabled, String note})> incoming, {
    bool replace = false,
  }) async {
    final list = replace ? <DanmakuFilterRule>[] : getDanmakuFilters().toList();
    var maxId = 0;
    for (final r in list) {
      if (r.id > maxId) maxId = r.id;
    }
    var addedCount = 0;
    for (final item in incoming) {
      final pat = item.pattern.trim();
      if (pat.isEmpty) continue;
      final exists =
          list.any((r) => r.pattern == pat && r.isRegex == item.isRegex);
      if (exists) continue;
      list.add(
        DanmakuFilterRule(
          id: ++maxId,
          pattern: pat,
          isRegex: item.isRegex,
          enabled: item.enabled,
          note: item.note,
        ),
      );
      addedCount++;
    }
    await saveDanmakuFilters(list);
    return addedCount;
  }

  Map<String, DanmakuMemoryRecord> _loadDanmakuMemoryMap() {
    final raw = _requirePrefs.getString(_kDanmakuMemoryJson);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <String, DanmakuMemoryRecord>{};
      decoded.forEach((k, v) {
        if (v is Map) {
          final rec =
              DanmakuMemoryRecord.fromJson(Map<String, dynamic>.from(v));
          if (rec.animeId > 0) {
            out[k.toString()] = rec;
          }
        }
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Map<String, DanmakuMemoryRecord> getAllDanmakuMemory() =>
      _loadDanmakuMemoryMap();

  DanmakuMemoryRecord? getDanmakuMemory(String mediaKey) {
    final key = mediaKey.trim();
    if (key.isEmpty) return null;
    return _loadDanmakuMemoryMap()[key];
  }

  Future<void> replaceDanmakuMemory(
    Map<String, DanmakuMemoryRecord> records,
  ) async {
    final map = <String, DanmakuMemoryRecord>{};
    records.forEach((rawKey, rec) {
      final key = (rec.mediaKey.trim().isNotEmpty ? rec.mediaKey : rawKey).trim();
      if (key.isEmpty || rec.animeId <= 0) return;
      map[key] = DanmakuMemoryRecord(
        mediaKey: key,
        animeId: rec.animeId,
        animeTitle: rec.animeTitle,
        updatedAt: rec.updatedAt,
      );
    });
    if (map.isEmpty) {
      await _requirePrefs.remove(_kDanmakuMemoryJson);
      return;
    }
    if (map.length > 500) {
      final entries = map.entries.toList()
        ..sort((a, b) => a.value.updatedAt.compareTo(b.value.updatedAt));
      for (var i = 0; i < map.length - 500; i++) {
        map.remove(entries[i].key);
      }
    }
    await _requirePrefs.setString(
      _kDanmakuMemoryJson,
      jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))),
    );
  }

  Future<void> mergeDanmakuMemory(
    Map<String, DanmakuMemoryRecord> incoming,
  ) async {
    if (incoming.isEmpty) return;
    final map = _loadDanmakuMemoryMap();
    incoming.forEach((rawKey, rec) {
      final key = (rec.mediaKey.trim().isNotEmpty ? rec.mediaKey : rawKey).trim();
      if (key.isEmpty || rec.animeId <= 0) return;
      final prev = map[key];
      if (prev == null || rec.updatedAt >= prev.updatedAt) {
        map[key] = DanmakuMemoryRecord(
          mediaKey: key,
          animeId: rec.animeId,
          animeTitle: rec.animeTitle,
          updatedAt: rec.updatedAt,
        );
      }
    });
    await replaceDanmakuMemory(map);
  }

  Future<void> saveDanmakuMemory(DanmakuMemoryRecord record) async {
    final key = record.mediaKey.trim();
    if (key.isEmpty || record.animeId <= 0) return;
    final map = _loadDanmakuMemoryMap();
    map[key] = record;
    if (map.length > 500) {
      final entries = map.entries.toList()
        ..sort((a, b) => a.value.updatedAt.compareTo(b.value.updatedAt));
      for (var i = 0; i < map.length - 400; i++) {
        map.remove(entries[i].key);
      }
    }
    await _requirePrefs.setString(
      _kDanmakuMemoryJson,
      jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))),
    );
  }

  Future<Directory> _ensureDanmakuCacheDir() async {
    final base = await _ensureSupportDir();
    final dir = Directory('${base.path}${Platform.pathSeparator}$danmakuCacheDirName');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  Future<List<DanmakuComment>?> readDanmakuCache(int episodeId) async {
    final dir = await _ensureDanmakuCacheDir();
    final file = File('${dir.path}${Platform.pathSeparator}ep_$episodeId.json');
    if (!file.existsSync()) return null;
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final expiresAt =
          decoded['expiresAt'] is num ? (decoded['expiresAt'] as num).toInt() : 0;
      if (expiresAt > 0 && DateTime.now().millisecondsSinceEpoch > expiresAt) {
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      final list = decoded['comments'];
      if (list is! List) return null;
      return list
          .whereType<Map>()
          .map((e) => DanmakuComment.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> writeDanmakuCache(
    int episodeId,
    List<DanmakuComment> comments,
  ) async {
    if (comments.isEmpty) return;
    final dir = await _ensureDanmakuCacheDir();
    final file = File('${dir.path}${Platform.pathSeparator}ep_$episodeId.json');
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = {
      'episodeId': episodeId,
      'updatedAt': now,
      'expiresAt': now + danmakuCacheTtlMs,
      'comments': comments.map((c) => c.toJson()).toList(),
    };
    await _atomicWriteString(file, jsonEncode(payload));
  }

  Future<DanmakuCacheStats> getDanmakuCacheStats() async {
    final dir = await _ensureDanmakuCacheDir();
    var count = 0;
    var totalBytes = 0;
    if (dir.existsSync()) {
      for (final entity in dir.listSync()) {
        if (entity is File && entity.path.endsWith('.json')) {
          count++;
          try {
            totalBytes += entity.lengthSync();
          } catch (_) {}
        }
      }
    }
    return DanmakuCacheStats(count: count, totalBytes: totalBytes);
  }

  Future<int> clearDanmakuCache({bool expiredOnly = false}) async {
    final dir = await _ensureDanmakuCacheDir();
    if (!dir.existsSync()) return 0;
    var removed = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      if (!expiredOnly) {
        try {
          await entity.delete();
          removed++;
        } catch (_) {}
        continue;
      }
      try {
        final decoded = jsonDecode(await entity.readAsString());
        final exp = decoded is Map && decoded['expiresAt'] is num
            ? (decoded['expiresAt'] as num).toInt()
            : 0;
        if (exp > 0 && now > exp) {
          await entity.delete();
          removed++;
        }
      } catch (_) {
        try {
          await entity.delete();
          removed++;
        } catch (_) {}
      }
    }
    return removed;
  }

  // ---------------------------------------------------------------------------
  // 30-day MediaMeta Disk Cache (`media_meta_cache.json`)
  // ---------------------------------------------------------------------------

  Future<Map<String, MediaMeta>> _loadMetaCacheMap() {
    if (_metaCacheDisk != null) return Future.value(_metaCacheDisk!);
    return _metaCacheLoadFuture ??= _loadMetaCacheMapInternal();
  }

  Future<Map<String, MediaMeta>> _loadMetaCacheMapInternal() async {
    final dir = await _ensureSupportDir();
    final file = File('${dir.path}${Platform.pathSeparator}$mediaMetaCacheFileName');
    final map = <String, MediaMeta>{};
    if (file.existsSync()) {
      try {
        final raw = file.readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final now = DateTime.now().millisecondsSinceEpoch;
          decoded.forEach((key, value) {
            if (value is Map) {
              final meta = MediaMeta.fromJson(Map<String, dynamic>.from(value));
              if (!meta.isExpired(now)) {
                map[key.toString()] = meta;
              }
            }
          });
        }
      } catch (_) {
        // Ignore corrupted cache and rebuild cleanly.
      }
    }
    _metaCacheDisk = map;
    return map;
  }

  Future<void> _flushMetaCacheMap() async {
    final map = _metaCacheDisk;
    if (map == null) return;
    final dir = await _ensureSupportDir();
    final file = File('${dir.path}${Platform.pathSeparator}$mediaMetaCacheFileName');
    final payload = map.map((k, v) => MapEntry(k, v.toJson()));
    await _atomicWriteString(file, jsonEncode(payload));
  }

  Future<MediaMeta?> readMediaMeta(String cacheKey) async {
    final map = await _loadMetaCacheMap();
    final meta = map[cacheKey];
    if (meta == null) return null;
    if (meta.isExpired()) {
      map.remove(cacheKey);
      return null;
    }
    return meta;
  }

  Future<void> writeMediaMeta(String cacheKey, MediaMeta meta) async {
    if (meta.isTempFailure) return; // Never persist transient network failures.
    final map = await _loadMetaCacheMap();
    map[cacheKey] = meta;
    // Cap disk cache at 2000 entries by evicting oldest entries.
    if (map.length > 2000) {
      final entries = map.entries.toList()
        ..sort((a, b) => a.value.cachedAt.compareTo(b.value.cachedAt));
      final removeCount = map.length - 1800;
      for (var i = 0; i < removeCount; i++) {
        map.remove(entries[i].key);
      }
    }
    await _flushMetaCacheMap();
  }

  Future<int> getMediaMetaCacheCount() async {
    final map = await _loadMetaCacheMap();
    final now = DateTime.now().millisecondsSinceEpoch;
    map.removeWhere((_, v) => v.isExpired(now));
    return map.length;
  }

  Future<void> pruneExpiredMediaMeta() async {
    final map = await _loadMetaCacheMap();
    final now = DateTime.now().millisecondsSinceEpoch;
    final before = map.length;
    map.removeWhere((_, v) => v.isExpired(now));
    if (map.length != before) {
      await _flushMetaCacheMap();
    }
  }

  Future<void> clearMediaMetaCache() async {
    _metaCacheDisk = <String, MediaMeta>{};
    _metaCacheLoadFuture = null;
    final dir = await _ensureSupportDir();
    final file = File('${dir.path}${Platform.pathSeparator}$mediaMetaCacheFileName');
    await _runSerializedWrite(file.path, () async {
      if (file.existsSync()) {
        await file.delete();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Home Stale-While-Revalidate Local Snapshot (`home_snapshot.json`)
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _loadHomeSnapshots() {
    if (_homeSnapshotsDisk != null) return Future.value(_homeSnapshotsDisk!);
    return _homeSnapshotsLoadFuture ??= _loadHomeSnapshotsInternal();
  }

  Future<Map<String, dynamic>> _loadHomeSnapshotsInternal() async {
    final dir = await _ensureSupportDir();
    final file = File('${dir.path}${Platform.pathSeparator}$homeSnapshotFileName');
    final map = <String, dynamic>{};
    if (file.existsSync()) {
      try {
        final raw = file.readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) => map[k.toString()] = v);
        }
      } catch (_) {
        // Ignore corrupted snapshot.
      }
    }
    _homeSnapshotsDisk = map;
    return map;
  }

  Future<HomePageData?> readHomeSnapshot(String siteKey) async {
    if (siteKey.isEmpty) return null;
    final map = await _loadHomeSnapshots();
    final entry = map[siteKey];
    if (entry is! Map) return null;
    final data = entry['data'];
    if (data is! Map) return null;
    try {
      return HomePageData.fromJson(Map<String, dynamic>.from(data));
    } catch (_) {
      return null;
    }
  }

  Future<void> writeHomeSnapshot(String siteKey, HomePageData data) async {
    if (siteKey.isEmpty) return;
    final map = await _loadHomeSnapshots();
    map[siteKey] = {
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'data': data.toJson(),
    };
    final dir = await _ensureSupportDir();
    final file = File('${dir.path}${Platform.pathSeparator}$homeSnapshotFileName');
    await _atomicWriteString(file, jsonEncode(map));
  }

  Future<void> clearHomeSnapshots() async {
    _homeSnapshotsDisk = <String, dynamic>{};
    _homeSnapshotsLoadFuture = null;
    final dir = await _ensureSupportDir();
    final file = File('${dir.path}${Platform.pathSeparator}$homeSnapshotFileName');
    await _runSerializedWrite(file.path, () async {
      if (file.existsSync()) {
        await file.delete();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Cloud External Subtitle Local Disk Cache (`subtitle_cache/`)
  // ---------------------------------------------------------------------------

  Future<Directory> _ensureSubtitleCacheDir() async {
    final root = await _ensureSupportDir();
    final dir = Directory('${root.path}${Platform.pathSeparator}$subtitleCacheDirName');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  String _subtitleCacheFileName(String cacheKey, String ext) {
    final safeExt = ext.startsWith('.') ? ext.toLowerCase() : '.$ext'.toLowerCase();
    var hash = 0xcbf29ce484222325;
    for (final unit in utf8.encode(cacheKey)) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0x7FFFFFFFFFFFFFFF;
    }
    final hex = hash.toRadixString(16).padLeft(16, '0');
    return 'sub_$hex$safeExt';
  }

  Future<File?> readCachedSubtitleFile(String cacheKey, String ext) async {
    if (cacheKey.trim().isEmpty || ext.trim().isEmpty) return null;
    final dir = await _ensureSubtitleCacheDir();
    final file = File('${dir.path}${Platform.pathSeparator}${_subtitleCacheFileName(cacheKey, ext)}');
    if (!file.existsSync()) return null;
    try {
      final stat = file.statSync();
      if (stat.size <= 0) return null;
      final ageMs = DateTime.now().millisecondsSinceEpoch -
          stat.modified.millisecondsSinceEpoch;
      if (ageMs > subtitleCacheTtlMs) {
        await file.delete();
        return null;
      }
      return file;
    } catch (_) {
      return null;
    }
  }

  Future<File> writeCachedSubtitleFile(
    String cacheKey,
    String ext,
    Uint8List bytes,
  ) async {
    final dir = await _ensureSubtitleCacheDir();
    final file = File('${dir.path}${Platform.pathSeparator}${_subtitleCacheFileName(cacheKey, ext)}');
    await _runSerializedWrite(file.path, () async {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final tmp = File('${file.path}.$stamp.${_tmpCounter++}.tmp');
      try {
        await tmp.writeAsBytes(bytes, flush: true);
        if (file.existsSync()) {
          await file.delete();
        }
        await tmp.rename(file.path);
      } catch (_) {
        if (tmp.existsSync()) {
          try {
            await tmp.delete();
          } catch (_) {}
        }
        rethrow;
      }
    });
    return file;
  }

  Future<int> clearSubtitleCache({bool expiredOnly = false}) async {
    final dir = await _ensureSubtitleCacheDir();
    if (!dir.existsSync()) return 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final files = dir.listSync().whereType<File>().toList();
    var removed = 0;

    if (!expiredOnly) {
      for (final f in files) {
        try {
          await f.delete();
          removed++;
        } catch (_) {}
      }
      return removed;
    }

    final kept = <({File file, int modifiedMs})>[];
    for (final f in files) {
      try {
        final modifiedMs = f.statSync().modified.millisecondsSinceEpoch;
        if (now - modifiedMs > subtitleCacheTtlMs) {
          await f.delete();
          removed++;
        } else {
          kept.add((file: f, modifiedMs: modifiedMs));
        }
      } catch (_) {}
    }

    if (kept.length > maxCachedSubtitles) {
      kept.sort((a, b) => a.modifiedMs.compareTo(b.modifiedMs));
      final excess = kept.length - maxCachedSubtitles;
      for (var i = 0; i < excess; i++) {
        try {
          await kept[i].file.delete();
          removed++;
        } catch (_) {}
      }
    }
    return removed;
  }

  Future<void> _runSerializedWrite(
    String lockKey,
    Future<void> Function() action,
  ) {
    final prev = _writeLocks[lockKey] ?? Future<void>.value();
    final next = prev.catchError((_) {}).then((_) => action());
    _writeLocks[lockKey] = next;
    return next.whenComplete(() {
      if (identical(_writeLocks[lockKey], next)) {
        _writeLocks.remove(lockKey);
      }
    });
  }

  Future<void> _atomicWriteString(File target, String content) {
    return _runSerializedWrite(target.path, () async {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final tmp = File('${target.path}.$stamp.${_tmpCounter++}.tmp');
      try {
        await tmp.writeAsString(content, flush: true);
        if (target.existsSync()) {
          await target.delete();
        }
        await tmp.rename(target.path);
      } catch (_) {
        if (tmp.existsSync()) {
          try {
            await tmp.delete();
          } catch (_) {
            // Ignore temp cleanup failure.
          }
        }
        rethrow;
      }
    });
  }
}
