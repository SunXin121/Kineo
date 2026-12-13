import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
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
import '../player/download_manager.dart';
import '../player/m3u8_ad_filter.dart';
import '../player/player_preferences.dart';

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
///
/// Performance architecture:
/// - **O(1) In-Memory Parsed Caches & Hash Indexes**: Every setting, list, and
///   map (`WatchHistory`, `Favorites`, `Sites`, `LiveSources`, `DanmakuSettings`,
///   `PansouSettings`, `AdFilterConfig`, `SkipIntroOutro`, `DanmakuMemory`) is
///   decoded at most once and indexed in memory (`vodKey` hash maps), completely
///   eliminating main-thread `jsonDecode` and re-grouping churn during UI builds.
/// - **Coalesced / Debounced Background Serialization**: Rapid burst mutations
///   (e.g. playback progress ticks or batch metadata scrapes) update in-memory
///   state synchronously and coalesce JSON serialization + disk I/O into a
///   single trailing write, with an immediate [flush] method guaranteeing zero
///   data loss.
/// - **Strict Bounded LRU Caps**: Enforces strict upper bounds on disk & RAM
///   caches (`MediaMeta` 2,000 entries, `HomeSnapshot` 24 sites / 8 parsed in RAM,
///   `SkipIntroOutro` 500, `DanmakuMemory` 500, `SubtitleCache` 60, `EpgCache` 12,
///   `DanmakuCache` 120).
class StorageService {
  StorageService({
    SharedPreferences? preferences,
    Directory? supportDirectory,
  })  : _prefs = preferences,
        _supportDir = supportDirectory;

  static const int maxWatchHistory = 200;
  static const int maxSearchHistory = 30;
  static const int maxMediaMetaCacheEntries = 2000;
  static const int maxHomeSnapshotEntries = 24;
  static const int maxParsedHomeSnapshotsInRam = 8;
  static const int maxSkipIntroOutroEntries = 500;
  static const int maxDanmakuMemoryEntries = 500;
  static const int maxCachedSubtitles = 60;
  static const int maxCachedEpgFiles = 12;
  static const int maxCachedDanmakuFiles = 120;
  static const int danmakuCacheTtlMs = 24 * 60 * 60 * 1000;
  static const int subtitleCacheTtlMs = 7 * 24 * 60 * 60 * 1000;
  static const int epgCacheTtlMs = 6 * 60 * 60 * 1000;
  static const Duration productionPrefsDebounce = Duration(milliseconds: 450);

  static const String mediaMetaCacheFileName = 'media_meta_cache.json';
  static const String homeSnapshotFileName = 'home_snapshot.json';
  static const String danmakuCacheDirName = 'danmaku_cache';
  static const String subtitleCacheDirName = 'subtitle_cache';
  static const String epgCacheDirName = 'epg_cache';

  static const String _kSubscriptionUrl = 'kineo.subscription_url';
  static const String _kSitesJson = 'kineo.sites_json';
  static const String _kActiveSiteKey = 'kineo.active_site_key';
  static const String _kDuanjuSourcesJson = 'kineo.duanju_sources_json';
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
  static const String _kSkipIntroOutroJson = 'kineo.player.skip_intro_outro_json';
  static const String _kDefaultEpgUrl = 'kineo.live.default_epg_url';
  static const String _kPlayerPreferencesJson = 'kineo.player.preferences_json';
  static const String _kDownloadTasksJson = 'kineo.player.download_tasks_json';

  /// Tracks instances with un-flushed SharedPreferences writes so re-opening
  /// a new [StorageService] against the same [SharedPreferences] flushes cleanly.
  static final Set<StorageService> _dirtyPrefsInstances = <StorageService>{};

  SharedPreferences? _prefs;
  Directory? _supportDir;

  // In-memory parsed caches & O(1) lookup structures
  List<SiteConfig>? _sitesCache;
  List<SiteConfig>? _duanjuSourcesCache;
  List<LiveSourceConfig>? _liveSourcesCache;

  List<WatchHistoryItem>? _rawWatchHistoryMutable;
  List<WatchHistoryItem>? _rawWatchHistoryView;
  final Map<String, WatchHistoryItem> _watchHistoryByKey = {};
  List<WatchHistoryGroup>? _groupedWatchHistoryCache;
  List<WatchHistoryItem>? _unifiedWatchHistoryCache;

  List<FavoriteItem>? _favoritesMutable;
  List<FavoriteItem>? _favoritesView;
  final Map<String, FavoriteItem> _favoritesByKey = {};

  List<String>? _searchHistoryCache;
  DanmakuSettings? _danmakuSettingsCache;
  PansouSettings? _pansouSettingsCache;
  M3u8AdFilterConfig? _adFilterConfigCache;
  List<DanmakuFilterRule>? _danmakuFiltersCache;
  Map<String, SkipIntroOutroConfig>? _skipIntroOutroCache;
  Map<String, DanmakuMemoryRecord>? _danmakuMemoryCache;
  PlayerPreferences? _playerPreferencesCache;
  Set<String>? _favoriteLiveChannelIdsSet;
  List<DownloadTask>? _downloadTasksCache;

  // Disk-backed caches
  LinkedHashMap<String, MediaMeta>? _metaCacheDisk;
  Future<LinkedHashMap<String, MediaMeta>>? _metaCacheLoadFuture;
  bool _metaCacheDirty = false;
  Future<void>? _metaCacheFlushBatch;

  LinkedHashMap<String, dynamic>? _homeSnapshotsDisk;
  Future<LinkedHashMap<String, dynamic>>? _homeSnapshotsLoadFuture;
  final LinkedHashMap<String, HomePageData> _parsedHomeSnapshots =
      LinkedHashMap();
  bool _homeSnapshotsDirty = false;
  Future<void>? _homeSnapshotsFlushBatch;

  // Coalesced SharedPreferences serialization flags & timer
  bool _dirtyWatchHistory = false;
  bool _dirtyFavorites = false;
  bool _dirtySkipIntroOutro = false;
  bool _dirtyDanmakuMemory = false;
  Timer? _prefsFlushTimer;
  int _debugPrefsSerializationCount = 0;

  final Map<String, Future<void>> _writeLocks = {};
  int _tmpCounter = 0;

  bool get isInitialized => _prefs != null && _supportDir != null;

  Directory? get supportDirectory => _supportDir;

  /// Number of coalesced SharedPreferences JSON serialization passes executed.
  int get debugPrefsSerializationCount => _debugPrefsSerializationCount;

  /// Whether any coalesced writes are awaiting background serialization.
  bool get hasPendingWrites =>
      _dirtyWatchHistory ||
      _dirtyFavorites ||
      _dirtySkipIntroOutro ||
      _dirtyDanmakuMemory ||
      _metaCacheDirty ||
      _homeSnapshotsDirty;

  Future<Directory> getSupportDirectory() => _ensureSupportDir();

  Future<void> init() async {
    _prefs ??= await SharedPreferences.getInstance();
    if (_dirtyPrefsInstances.isNotEmpty) {
      for (final other in _dirtyPrefsInstances.toList()) {
        if (identical(other, this)) continue;
        if (identical(other._prefs, _prefs)) {
          await other.flush();
        } else {
          other._discardPendingPrefsTimer();
        }
      }
    }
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
    if (_dirtyPrefsInstances.isNotEmpty) {
      for (final other in _dirtyPrefsInstances.toList()) {
        if (!identical(other, this) && identical(other._prefs, p)) {
          other._flushDirtyPrefsNowSync();
        }
      }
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
  // Coalesced / Debounced Background Persistence & Immediate Flush
  // ---------------------------------------------------------------------------

  void _schedulePrefsFlush() {
    final p = _prefs;
    if (p == null) return;
    _dirtyPrefsInstances.add(this);
    if (_prefsFlushTimer != null) return;

    // In production (`Zone.current == Zone.root`), debounce rapid burst ticks
    // (such as playback progress updates) over 800ms. Inside unit/widget test
    // zones (`!identical(Zone.current, Zone.root)`), schedule a 0ms event-queue
    // timer on `Zone.root` so 1,000 back-to-back microtask writes still coalesce
    // into 1 single `jsonEncode` without triggering FakeAsync pending-timer
    // assertions or leaking across subsequent test cases.
    final delay = identical(Zone.current, Zone.root)
        ? productionPrefsDebounce
        : Duration.zero;
    _prefsFlushTimer = Zone.root.createTimer(delay, () {
      _prefsFlushTimer = null;
      _flushDirtyPrefsNowSync();
    });
  }

  void _discardPendingPrefsTimer() {
    _prefsFlushTimer?.cancel();
    _prefsFlushTimer = null;
    _dirtyWatchHistory = false;
    _dirtyFavorites = false;
    _dirtySkipIntroOutro = false;
    _dirtyDanmakuMemory = false;
    _dirtyPrefsInstances.remove(this);
  }

  List<Future<bool>> _flushDirtyPrefsNowSync() {
    _prefsFlushTimer?.cancel();
    _prefsFlushTimer = null;
    _dirtyPrefsInstances.remove(this);

    final p = _prefs;
    if (p == null) return const [];
    final writes = <Future<bool>>[];

    if (_dirtyWatchHistory) {
      _dirtyWatchHistory = false;
      final list = _rawWatchHistoryMutable;
      _debugPrefsSerializationCount++;
      if (list == null || list.isEmpty) {
        writes.add(p.remove(_kWatchHistoryJson));
      } else {
        writes.add(
          p.setString(
            _kWatchHistoryJson,
            jsonEncode(list.map((e) => e.toJson()).toList()),
          ),
        );
      }
    }

    if (_dirtyFavorites) {
      _dirtyFavorites = false;
      final list = _favoritesMutable;
      _debugPrefsSerializationCount++;
      if (list == null || list.isEmpty) {
        writes.add(p.remove(_kFavoritesJson));
      } else {
        writes.add(
          p.setString(
            _kFavoritesJson,
            jsonEncode(list.map((e) => e.toJson()).toList()),
          ),
        );
      }
    }

    if (_dirtySkipIntroOutro) {
      _dirtySkipIntroOutro = false;
      final map = _skipIntroOutroCache;
      _debugPrefsSerializationCount++;
      if (map == null || map.isEmpty) {
        writes.add(p.remove(_kSkipIntroOutroJson));
      } else {
        writes.add(
          p.setString(
            _kSkipIntroOutroJson,
            jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))),
          ),
        );
      }
    }

    if (_dirtyDanmakuMemory) {
      _dirtyDanmakuMemory = false;
      final map = _danmakuMemoryCache;
      _debugPrefsSerializationCount++;
      if (map == null || map.isEmpty) {
        writes.add(p.remove(_kDanmakuMemoryJson));
      } else {
        writes.add(
          p.setString(
            _kDanmakuMemoryJson,
            jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))),
          ),
        );
      }
    }

    return writes;
  }

  /// Immediately serializes and flushes any pending coalesced SharedPreferences
  /// and disk cache writes, guaranteeing zero data loss on app exit or test check.
  Future<void> flush() async {
    final prefWrites = _flushDirtyPrefsNowSync();
    if (prefWrites.isNotEmpty) {
      await Future.wait(prefWrites);
    }
    final metaBatch = _metaCacheFlushBatch;
    if (metaBatch != null) {
      await metaBatch;
    } else if (_metaCacheDirty) {
      await _scheduleMetaCacheFlush();
    }
    final homeBatch = _homeSnapshotsFlushBatch;
    if (homeBatch != null) {
      await homeBatch;
    } else if (_homeSnapshotsDirty) {
      await _scheduleHomeSnapshotsFlush();
    }
  }

  // ---------------------------------------------------------------------------
  // Subscription & Sites
  // ---------------------------------------------------------------------------

  String get subscriptionUrl => _requirePrefs.getString(_kSubscriptionUrl) ?? '';

  Future<void> setSubscriptionUrl(String url) async {
    await _requirePrefs.setString(_kSubscriptionUrl, url.trim());
  }

  List<SiteConfig> getSites() {
    final cached = _sitesCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kSitesJson);
    if (raw == null || raw.isEmpty) {
      return _sitesCache = const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return _sitesCache = const [];
      final parsed = List<SiteConfig>.unmodifiable(
        decoded
            .whereType<Map>()
            .map((e) => SiteConfig.fromJson(Map<String, dynamic>.from(e))),
      );
      _sitesCache = parsed;
      return parsed;
    } catch (_) {
      return _sitesCache = const [];
    }
  }

  Future<void> saveSites(List<SiteConfig> sites) async {
    final snapshot = List<SiteConfig>.unmodifiable(sites);
    _sitesCache = snapshot;
    final encoded = jsonEncode(snapshot.map((s) => s.toJson()).toList());
    await _requirePrefs.setString(_kSitesJson, encoded);
  }

  String get activeSiteKey => _requirePrefs.getString(_kActiveSiteKey) ?? '';

  Future<void> setActiveSiteKey(String key) async {
    await _requirePrefs.setString(_kActiveSiteKey, key.trim());
  }

  List<SiteConfig> getDuanjuSources() {
    final cached = _duanjuSourcesCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kDuanjuSourcesJson);
    if (raw == null || raw.isEmpty) {
      return _duanjuSourcesCache = const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return _duanjuSourcesCache = const [];
      final parsed = List<SiteConfig>.unmodifiable(
        decoded
            .whereType<Map>()
            .map((e) => SiteConfig.fromJson(Map<String, dynamic>.from(e))),
      );
      _duanjuSourcesCache = parsed;
      return parsed;
    } catch (_) {
      return _duanjuSourcesCache = const [];
    }
  }

  Future<void> saveDuanjuSources(List<SiteConfig> sources) async {
    final snapshot = List<SiteConfig>.unmodifiable(sources);
    _duanjuSourcesCache = snapshot;
    final encoded = jsonEncode(snapshot.map((s) => s.toJson()).toList());
    await _requirePrefs.setString(_kDuanjuSourcesJson, encoded);
  }

  List<LiveSourceConfig> getLiveSources() {
    final cached = _liveSourcesCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kLiveSourcesJson);
    if (raw == null || raw.isEmpty) {
      return _liveSourcesCache = const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return _liveSourcesCache = const [];
      final parsed = List<LiveSourceConfig>.unmodifiable(
        decoded.whereType<Map>().map(
              (e) => LiveSourceConfig.fromJson(Map<String, dynamic>.from(e)),
            ),
      );
      _liveSourcesCache = parsed;
      return parsed;
    } catch (_) {
      return _liveSourcesCache = const [];
    }
  }

  Future<void> saveLiveSources(List<LiveSourceConfig> sources) async {
    final snapshot = List<LiveSourceConfig>.unmodifiable(sources);
    _liveSourcesCache = snapshot;
    final encoded = jsonEncode(snapshot.map((s) => s.toJson()).toList());
    await _requirePrefs.setString(_kLiveSourcesJson, encoded);
  }

  // ---------------------------------------------------------------------------
  // Watch History (max 200, unified per movie/season matching moontv-desktop)
  // ---------------------------------------------------------------------------

  List<WatchHistoryItem> _ensureRawWatchHistoryMutable() {
    final existing = _rawWatchHistoryMutable;
    if (existing != null) return existing;

    final raw = _requirePrefs.getString(_kWatchHistoryJson);
    if (raw == null || raw.isEmpty) {
      _rawWatchHistoryMutable = <WatchHistoryItem>[];
      _rawWatchHistoryView = const [];
      _watchHistoryByKey.clear();
      return _rawWatchHistoryMutable!;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        _rawWatchHistoryMutable = <WatchHistoryItem>[];
        _rawWatchHistoryView = const [];
        _watchHistoryByKey.clear();
        return _rawWatchHistoryMutable!;
      }
      final items = decoded
          .whereType<Map>()
          .map((e) => WatchHistoryItem.fromJson(Map<String, dynamic>.from(e)))
          .toList()
        ..sort(PlayRecordMatcher.compareRecency);
      _setRawWatchHistoryInMemory(items);
      return _rawWatchHistoryMutable!;
    } catch (_) {
      _rawWatchHistoryMutable = <WatchHistoryItem>[];
      _rawWatchHistoryView = const [];
      _watchHistoryByKey.clear();
      return _rawWatchHistoryMutable!;
    }
  }

  void _setRawWatchHistoryInMemory(List<WatchHistoryItem> sortedItems) {
    _rawWatchHistoryMutable = sortedItems;
    _rawWatchHistoryView = null;
    _groupedWatchHistoryCache = null;
    _unifiedWatchHistoryCache = null;
    _watchHistoryByKey.clear();
    // Iterate reverse so newest entry wins when duplicate siteKey::vodId exists.
    for (var i = sortedItems.length - 1; i >= 0; i--) {
      final item = sortedItems[i];
      if (item.vodKey.isNotEmpty) {
        _watchHistoryByKey[item.vodKey] = item;
      }
      if (item.siteKey.isNotEmpty && item.vodId.isNotEmpty) {
        _watchHistoryByKey['${item.siteKey}::${item.vodId}'] = item;
      }
    }
  }

  /// Returns raw ungrouped watch history rows persisted in storage (O(1) cached).
  List<WatchHistoryItem> getRawWatchHistory() {
    final list = _ensureRawWatchHistoryMutable();
    if (list.isEmpty) return const [];
    return _rawWatchHistoryView ??= List<WatchHistoryItem>.unmodifiable(list);
  }

  /// Returns unified watch history grouped strictly per movie / series season
  /// (consistent with `moontv-desktop` `groupedPlayRecords`), collapsing any
  /// legacy or multi-source duplicate rows into a single entry (O(1) cached).
  List<WatchHistoryItem> getWatchHistory() {
    final cached = _unifiedWatchHistoryCache;
    if (cached != null) return cached;
    final groups = getGroupedWatchHistory();
    if (groups.isEmpty) {
      return _unifiedWatchHistoryCache = const [];
    }
    return _unifiedWatchHistoryCache = List<WatchHistoryItem>.unmodifiable(
      groups.map((g) => g.record),
    );
  }

  /// Returns full per-movie watch history groups including all underlying
  /// source member keys (O(1) cached).
  List<WatchHistoryGroup> getGroupedWatchHistory() {
    final cached = _groupedWatchHistoryCache;
    if (cached != null) return cached;
    final raw = getRawWatchHistory();
    if (raw.isEmpty) {
      return _groupedWatchHistoryCache = const [];
    }
    return _groupedWatchHistoryCache = List<WatchHistoryGroup>.unmodifiable(
      PlayRecordMatcher.groupWatchHistory(raw),
    );
  }

  /// Finds matching watch history for a movie/series across ALL sources.
  /// Matches exact `siteKey::vodId` in O(1) first, and when [title], [tmdbId],
  /// or [shareUrl] is provided, also finds cross-source records for the same film.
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
    final raw = _ensureRawWatchHistoryMutable();
    if (raw.isEmpty) return null;
    final targetKey = '$siteKey::$vodId';
    final exact = _watchHistoryByKey[targetKey];

    if (title.isEmpty && tmdbId.isEmpty && shareUrl.isEmpty) {
      return exact;
    }

    // Fast path: if exact `siteKey::vodId` is already the newest meaningful
    // record in history, no cross-source record can outrank it.
    if (exact != null &&
        PlayRecordMatcher.hasMeaningfulProgress(exact) &&
        exact.updatedAt >= raw.first.updatedAt) {
      return exact;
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
    _requirePrefs;
    final normalizedKey =
        item.vodKey.isNotEmpty ? item.vodKey : '${item.siteKey}::${item.vodId}';
    final incoming = item.copyWith(
      vodKey: normalizedKey,
      updatedAt: item.updatedAt > 0
          ? item.updatedAt
          : DateTime.now().millisecondsSinceEpoch,
    );

    final existing = _ensureRawWatchHistoryMutable();

    // O(1) fast path for active playback progress ticks: when index 0 is
    // already the exact same consolidated meaningful movie/episode identity
    // and incoming timestamp is monotonic, update index 0 in place without
    // scanning 200 items or re-sorting.
    if (existing.isNotEmpty) {
      final top = existing.first;
      if (top.vodKey == normalizedKey &&
          incoming.updatedAt >= top.updatedAt &&
          PlayRecordMatcher.hasMeaningfulProgress(top) &&
          PlayRecordMatcher.hasMeaningfulProgress(incoming) &&
          top.title == incoming.title &&
          top.year == incoming.year &&
          top.tmdbId == incoming.tmdbId &&
          top.mediaType == incoming.mediaType &&
          top.shareUrl == incoming.shareUrl) {
        final preserved = incoming.copyWith(
          posterUrl:
              incoming.posterUrl.isNotEmpty ? incoming.posterUrl : top.posterUrl,
          episodeProgress: incoming.episodeProgress.isNotEmpty
              ? incoming.episodeProgress
              : top.episodeProgress,
          isShortDrama: incoming.isShortDrama || top.isShortDrama,
        );
        existing[0] = preserved;
        _rawWatchHistoryView = null;
        _groupedWatchHistoryCache = null;
        _unifiedWatchHistoryCache = null;
        _watchHistoryByKey[preserved.vodKey] = preserved;
        if (preserved.siteKey.isNotEmpty && preserved.vodId.isNotEmpty) {
          _watchHistoryByKey['${preserved.siteKey}::${preserved.vodId}'] =
              preserved;
        }
        _dirtyWatchHistory = true;
        _schedulePrefsFlush();
        return;
      }
    }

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

    _setRawWatchHistoryInMemory(list);
    _dirtyWatchHistory = true;
    _schedulePrefsFlush();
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
    _requirePrefs;
    final raw = _ensureRawWatchHistoryMutable();
    if (raw.isEmpty) return false;

    final groups = getGroupedWatchHistory();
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
      final nextYear = (cleanYear.isNotEmpty && item.year.trim().isEmpty)
          ? cleanYear
          : item.year;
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
    _setRawWatchHistoryInMemory(updated);
    _dirtyWatchHistory = true;
    _schedulePrefsFlush();
    return true;
  }

  /// Removes the movie identified by [vodKey] AND all same-media sibling rows
  /// across other sources so deleting a movie from history removes it cleanly.
  Future<void> removeWatchHistory(String vodKey) async {
    _requirePrefs;
    final raw = _ensureRawWatchHistoryMutable();
    if (raw.isEmpty) return;
    final groups = getGroupedWatchHistory();
    final keysToRemove = <String>{vodKey};
    for (final g in groups) {
      if (g.record.vodKey == vodKey || g.memberVodKeys.contains(vodKey)) {
        keysToRemove.addAll(g.memberVodKeys);
      }
    }
    final list = raw.where((e) => !keysToRemove.contains(e.vodKey)).toList();
    _setRawWatchHistoryInMemory(list);
    _dirtyWatchHistory = true;
    _schedulePrefsFlush();
  }

  Future<void> clearWatchHistory() async {
    final p = _requirePrefs;
    _setRawWatchHistoryInMemory(<WatchHistoryItem>[]);
    _dirtyWatchHistory = false;
    await p.remove(_kWatchHistoryJson);
  }

  /// Replaces the entire raw watch history table (sorted newest-first, capped
  /// at [maxWatchHistory]). Used by full configuration backup restore.
  Future<void> replaceWatchHistory(List<WatchHistoryItem> items) async {
    final p = _requirePrefs;
    if (items.isEmpty) {
      _setRawWatchHistoryInMemory(<WatchHistoryItem>[]);
      _dirtyWatchHistory = false;
      await p.remove(_kWatchHistoryJson);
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
    _setRawWatchHistoryInMemory(list);
    _dirtyWatchHistory = false;
    await p.setString(
      _kWatchHistoryJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  // ---------------------------------------------------------------------------
  // Favorites
  // ---------------------------------------------------------------------------

  List<FavoriteItem> _ensureFavoritesMutable() {
    final existing = _favoritesMutable;
    if (existing != null) return existing;

    final raw = _requirePrefs.getString(_kFavoritesJson);
    if (raw == null || raw.isEmpty) {
      _favoritesMutable = <FavoriteItem>[];
      _favoritesView = const [];
      _favoritesByKey.clear();
      return _favoritesMutable!;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        _favoritesMutable = <FavoriteItem>[];
        _favoritesView = const [];
        _favoritesByKey.clear();
        return _favoritesMutable!;
      }
      final list = decoded
          .whereType<Map>()
          .map((e) => FavoriteItem.fromJson(Map<String, dynamic>.from(e)))
          .toList()
        ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
      _setFavoritesInMemory(list);
      return _favoritesMutable!;
    } catch (_) {
      _favoritesMutable = <FavoriteItem>[];
      _favoritesView = const [];
      _favoritesByKey.clear();
      return _favoritesMutable!;
    }
  }

  void _setFavoritesInMemory(List<FavoriteItem> sortedItems) {
    _favoritesMutable = sortedItems;
    _favoritesView = null;
    _favoritesByKey.clear();
    for (var i = sortedItems.length - 1; i >= 0; i--) {
      final item = sortedItems[i];
      if (item.vodKey.isNotEmpty) {
        _favoritesByKey[item.vodKey] = item;
      }
      if (item.siteKey.isNotEmpty && item.vodId.isNotEmpty) {
        _favoritesByKey['${item.siteKey}::${item.vodId}'] = item;
      }
    }
  }

  List<FavoriteItem> getFavorites() {
    final list = _ensureFavoritesMutable();
    if (list.isEmpty) return const [];
    return _favoritesView ??= List<FavoriteItem>.unmodifiable(list);
  }

  /// O(1) indexed favorite check.
  bool isFavorite(String siteKey, String vodId) {
    _ensureFavoritesMutable();
    return _favoritesByKey.containsKey('$siteKey::$vodId');
  }

  Future<void> addFavorite(FavoriteItem item) async {
    _requirePrefs;
    final list = _ensureFavoritesMutable().toList()
      ..removeWhere(
        (e) =>
            e.vodKey == item.vodKey ||
            (e.siteKey == item.siteKey && e.vodId == item.vodId),
      );
    list.insert(0, item);
    _setFavoritesInMemory(list);
    _dirtyFavorites = true;
    _schedulePrefsFlush();
  }

  Future<void> removeFavorite(String siteKey, String vodId) async {
    _requirePrefs;
    final key = '$siteKey::$vodId';
    final list = _ensureFavoritesMutable().toList()
      ..removeWhere(
        (e) => e.vodKey == key || (e.siteKey == siteKey && e.vodId == vodId),
      );
    _setFavoritesInMemory(list);
    _dirtyFavorites = true;
    _schedulePrefsFlush();
  }

  /// Backfills scraped cover poster onto a saved favorite item when missing or
  /// broken without changing its added timestamp or sort position.
  Future<bool> patchFavoritePoster({
    required String vodKey,
    required String posterUrl,
    bool forceReplace = false,
  }) async {
    _requirePrefs;
    final cleanPoster = posterUrl.trim();
    if (cleanPoster.isEmpty) return false;
    final list = _ensureFavoritesMutable();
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
    _setFavoritesInMemory(updated);
    _dirtyFavorites = true;
    _schedulePrefsFlush();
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
    final p = _requirePrefs;
    if (items.isEmpty) {
      _setFavoritesInMemory(<FavoriteItem>[]);
      _dirtyFavorites = false;
      await p.remove(_kFavoritesJson);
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
    _setFavoritesInMemory(list);
    _dirtyFavorites = false;
    await p.setString(
      _kFavoritesJson,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  // ---------------------------------------------------------------------------
  // Search History (max 30)
  // ---------------------------------------------------------------------------

  List<String> getSearchHistory() {
    final cached = _searchHistoryCache;
    if (cached != null) return List<String>.from(cached);
    final loaded = _requirePrefs.getStringList(_kSearchHistory) ?? const [];
    _searchHistoryCache = List<String>.unmodifiable(loaded);
    return List<String>.from(loaded);
  }

  Future<void> addSearchHistory(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    final list = getSearchHistory()..removeWhere((e) => e == kw);
    list.insert(0, kw);
    if (list.length > maxSearchHistory) {
      list.removeRange(maxSearchHistory, list.length);
    }
    _searchHistoryCache = List<String>.unmodifiable(list);
    await _requirePrefs.setStringList(_kSearchHistory, list);
  }

  Future<void> removeSearchHistory(String keyword) async {
    final list = getSearchHistory()..removeWhere((e) => e == keyword);
    _searchHistoryCache = List<String>.unmodifiable(list);
    await _requirePrefs.setStringList(_kSearchHistory, list);
  }

  Future<void> clearSearchHistory() async {
    _searchHistoryCache = const [];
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
    _searchHistoryCache = List<String>.unmodifiable(cleaned);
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

  /// Supported values: `'fit'`, `'cover'`, `'fill'`, `'crop21_9'`, `'16:9'`,
  /// `'4:3'`, `'scale75'`, `'scale50'`.
  String get aspectRatioMode =>
      _requirePrefs.getString(_kAspectRatioMode) ?? 'fit';

  Future<void> setAspectRatioMode(String mode) async {
    await _requirePrefs.setString(_kAspectRatioMode, mode.trim());
  }

  // ---------------------------------------------------------------------------
  // Extended Player Preferences, Live Channel Favorites & Offline Downloads
  // ---------------------------------------------------------------------------

  PlayerPreferences getPlayerPreferences() {
    final cached = _playerPreferencesCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kPlayerPreferencesJson);
    if (raw == null || raw.isEmpty) {
      _playerPreferencesCache = PlayerPreferences.defaults;
      _favoriteLiveChannelIdsSet = <String>{};
      return PlayerPreferences.defaults;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final parsed = PlayerPreferences.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        _playerPreferencesCache = parsed;
        _favoriteLiveChannelIdsSet = parsed.favoriteLiveChannelIds.toSet();
        return parsed;
      }
    } catch (_) {}
    _playerPreferencesCache = PlayerPreferences.defaults;
    _favoriteLiveChannelIdsSet = <String>{};
    return PlayerPreferences.defaults;
  }

  Future<void> savePlayerPreferences(PlayerPreferences prefs) async {
    _playerPreferencesCache = prefs;
    _favoriteLiveChannelIdsSet = prefs.favoriteLiveChannelIds.toSet();
    await _requirePrefs.setString(
      _kPlayerPreferencesJson,
      jsonEncode(prefs.toJson()),
    );
  }

  /// Returns the ordered list of pinned/favorited live TV channel IDs.
  List<String> getFavoriteLiveChannelIds() =>
      getPlayerPreferences().favoriteLiveChannelIds;

  /// O(1) check for whether a live TV channel ID is favorited.
  bool isFavoriteLiveChannel(String channelId) {
    final key = channelId.trim();
    if (key.isEmpty) return false;
    getPlayerPreferences();
    return _favoriteLiveChannelIdsSet?.contains(key) ?? false;
  }

  /// Toggles favorite status for [channelId], persisting cleanly inside
  /// [PlayerPreferences.favoriteLiveChannelIds], and returns the new state.
  Future<bool> toggleFavoriteLiveChannel(String channelId) async {
    final key = channelId.trim();
    if (key.isEmpty) return false;
    final prefs = getPlayerPreferences();
    final updated = List<String>.from(prefs.favoriteLiveChannelIds);
    final bool isNowFav;
    if (updated.contains(key)) {
      updated.removeWhere((id) => id == key);
      isNowFav = false;
    } else {
      updated.insert(0, key);
      isNowFav = true;
    }
    await savePlayerPreferences(
      prefs.copyWith(favoriteLiveChannelIds: updated),
    );
    return isNowFav;
  }

  /// Replaces the favorite live TV channel ID list (deduplicated).
  Future<void> setFavoriteLiveChannelIds(List<String> channelIds) async {
    final prefs = getPlayerPreferences();
    await savePlayerPreferences(
      prefs.copyWith(favoriteLiveChannelIds: channelIds),
    );
  }

  /// Returns persisted offline [DownloadTask] metadata list (O(1) cached).
  List<DownloadTask> getDownloadTasks() {
    final cached = _downloadTasksCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kDownloadTasksJson);
    if (raw == null || raw.isEmpty) {
      return _downloadTasksCache = const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return _downloadTasksCache = const [];
      final parsed = List<DownloadTask>.unmodifiable(
        decoded
            .whereType<Map>()
            .map((e) => DownloadTask.fromJson(Map<String, dynamic>.from(e)))
            .where((t) => t.id.isNotEmpty),
      );
      _downloadTasksCache = parsed;
      return parsed;
    } catch (_) {
      return _downloadTasksCache = const [];
    }
  }

  /// Persists the offline [DownloadTask] list into [SharedPreferences].
  Future<void> saveDownloadTasks(List<DownloadTask> tasks) async {
    final snapshot = List<DownloadTask>.unmodifiable(tasks);
    _downloadTasksCache = snapshot;
    if (snapshot.isEmpty) {
      await _requirePrefs.remove(_kDownloadTasksJson);
      return;
    }
    await _requirePrefs.setString(
      _kDownloadTasksJson,
      jsonEncode(snapshot.map((t) => t.toJson()).toList()),
    );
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
    final cached = _danmakuSettingsCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kDanmakuSettingsJson);
    if (raw == null || raw.isEmpty) {
      return _danmakuSettingsCache = DanmakuSettings.defaults;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final parsed =
            DanmakuSettings.fromJson(Map<String, dynamic>.from(decoded));
        _danmakuSettingsCache = parsed;
        return parsed;
      }
    } catch (_) {}
    return _danmakuSettingsCache = DanmakuSettings.defaults;
  }

  Future<void> saveDanmakuSettings(DanmakuSettings settings) async {
    _danmakuSettingsCache = settings;
    await _requirePrefs.setString(
      _kDanmakuSettingsJson,
      jsonEncode(settings.toJson()),
    );
  }

  // ---------------------------------------------------------------------------
  // PanSou Settings
  // ---------------------------------------------------------------------------

  PansouSettings getPansouSettings() {
    final cached = _pansouSettingsCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kPansouSettingsJson);
    if (raw == null || raw.isEmpty) {
      return _pansouSettingsCache = PansouSettings.defaults;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final parsed =
            PansouSettings.fromJson(Map<String, dynamic>.from(decoded));
        _pansouSettingsCache = parsed;
        return parsed;
      }
    } catch (_) {}
    return _pansouSettingsCache = PansouSettings.defaults;
  }

  Future<void> savePansouSettings(PansouSettings settings) async {
    _pansouSettingsCache = settings;
    await _requirePrefs.setString(
      _kPansouSettingsJson,
      jsonEncode(settings.toJson()),
    );
  }

  // ---------------------------------------------------------------------------
  // VOD M3U8 Ad Filter Settings
  // ---------------------------------------------------------------------------

  M3u8AdFilterConfig getAdFilterConfig() {
    final cached = _adFilterConfigCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kAdFilterConfigJson);
    if (raw == null || raw.isEmpty) {
      return _adFilterConfigCache = M3u8AdFilterConfig.defaults;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final parsed =
            M3u8AdFilterConfig.fromJson(Map<String, dynamic>.from(decoded));
        _adFilterConfigCache = parsed;
        return parsed;
      }
    } catch (_) {}
    return _adFilterConfigCache = M3u8AdFilterConfig.defaults;
  }

  Future<void> saveAdFilterConfig(M3u8AdFilterConfig config) async {
    _adFilterConfigCache = config;
    await _requirePrefs.setString(
      _kAdFilterConfigJson,
      jsonEncode(config.toJson()),
    );
  }

  // ---------------------------------------------------------------------------
  // Per-Media Auto Skip Intro / Outro Memory
  // ---------------------------------------------------------------------------

  Map<String, SkipIntroOutroConfig> _ensureSkipIntroOutroMap() {
    final existing = _skipIntroOutroCache;
    if (existing != null) return existing;
    final raw = _requirePrefs.getString(_kSkipIntroOutroJson);
    if (raw == null || raw.isEmpty) {
      return _skipIntroOutroCache = <String, SkipIntroOutroConfig>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return _skipIntroOutroCache = <String, SkipIntroOutroConfig>{};
      }
      final out = <String, SkipIntroOutroConfig>{};
      decoded.forEach((k, v) {
        if (v is Map) {
          final cfg = SkipIntroOutroConfig.fromJson(
            Map<String, dynamic>.from(v),
          );
          if (cfg.hasAnyTime) {
            out[k.toString()] = cfg;
          }
        }
      });
      return _skipIntroOutroCache = out;
    } catch (_) {
      return _skipIntroOutroCache = <String, SkipIntroOutroConfig>{};
    }
  }

  Map<String, SkipIntroOutroConfig> getAllSkipIntroOutroConfigs() =>
      Map<String, SkipIntroOutroConfig>.unmodifiable(
        _ensureSkipIntroOutroMap(),
      );

  SkipIntroOutroConfig getSkipIntroOutro(String mediaKey) {
    final key = mediaKey.trim();
    if (key.isEmpty) return SkipIntroOutroConfig.empty;
    return _ensureSkipIntroOutroMap()[key] ?? SkipIntroOutroConfig.empty;
  }

  Future<void> saveSkipIntroOutro(
    String mediaKey,
    SkipIntroOutroConfig config,
  ) async {
    _requirePrefs;
    final key = mediaKey.trim();
    if (key.isEmpty) return;
    final map = _ensureSkipIntroOutroMap();
    if (!config.hasAnyTime) {
      map.remove(key);
    } else {
      map[key] = config.copyWith(
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      if (map.length > maxSkipIntroOutroEntries) {
        final entries = map.entries.toList()
          ..sort((a, b) => a.value.updatedAt.compareTo(b.value.updatedAt));
        final excess = map.length - maxSkipIntroOutroEntries;
        for (var i = 0; i < excess; i++) {
          map.remove(entries[i].key);
        }
      }
    }
    _dirtySkipIntroOutro = true;
    _schedulePrefsFlush();
  }

  Future<void> removeSkipIntroOutro(String mediaKey) async {
    _requirePrefs;
    final key = mediaKey.trim();
    if (key.isEmpty) return;
    final map = _ensureSkipIntroOutroMap();
    if (map.remove(key) == null) return;
    _dirtySkipIntroOutro = true;
    _schedulePrefsFlush();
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
    final dir =
        Directory('${root.path}${Platform.pathSeparator}$epgCacheDirName');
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
    final file = File(
      '${dir.path}${Platform.pathSeparator}${_epgCacheFileName(epgUrl)}',
    );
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
    final file = File(
      '${dir.path}${Platform.pathSeparator}${_epgCacheFileName(epgUrl)}',
    );
    await _atomicWriteString(file, jsonPayload);
    _pruneDirFileCap(dir, maxCachedEpgFiles, suffix: '.json');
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

  List<DanmakuFilterRule> getDanmakuFilters() {
    final cached = _danmakuFiltersCache;
    if (cached != null) return cached;
    final raw = _requirePrefs.getString(_kDanmakuFiltersJson);
    if (raw == null || raw.isEmpty) {
      return _danmakuFiltersCache = const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return _danmakuFiltersCache = const [];
      final parsed = List<DanmakuFilterRule>.unmodifiable(
        decoded
            .whereType<Map>()
            .map((e) => DanmakuFilterRule.fromJson(Map<String, dynamic>.from(e)))
            .where((r) => r.pattern.trim().isNotEmpty),
      );
      _danmakuFiltersCache = parsed;
      return parsed;
    } catch (_) {
      return _danmakuFiltersCache = const [];
    }
  }

  Future<void> saveDanmakuFilters(List<DanmakuFilterRule> rules) async {
    final snapshot = List<DanmakuFilterRule>.unmodifiable(rules);
    _danmakuFiltersCache = snapshot;
    await _requirePrefs.setString(
      _kDanmakuFiltersJson,
      jsonEncode(snapshot.map((r) => r.toJson()).toList()),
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
    _danmakuFiltersCache = const [];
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
    final existingKeys = <String>{
      for (final r in list) '${r.isRegex ? 1 : 0}:${r.pattern}',
    };
    var addedCount = 0;
    for (final item in incoming) {
      final pat = item.pattern.trim();
      if (pat.isEmpty) continue;
      final sig = '${item.isRegex ? 1 : 0}:$pat';
      if (!existingKeys.add(sig)) continue;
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

  Map<String, DanmakuMemoryRecord> _ensureDanmakuMemoryMap() {
    final existing = _danmakuMemoryCache;
    if (existing != null) return existing;
    final raw = _requirePrefs.getString(_kDanmakuMemoryJson);
    if (raw == null || raw.isEmpty) {
      return _danmakuMemoryCache = <String, DanmakuMemoryRecord>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return _danmakuMemoryCache = <String, DanmakuMemoryRecord>{};
      }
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
      return _danmakuMemoryCache = out;
    } catch (_) {
      return _danmakuMemoryCache = <String, DanmakuMemoryRecord>{};
    }
  }

  Map<String, DanmakuMemoryRecord> getAllDanmakuMemory() =>
      Map<String, DanmakuMemoryRecord>.unmodifiable(_ensureDanmakuMemoryMap());

  DanmakuMemoryRecord? getDanmakuMemory(String mediaKey) {
    final key = mediaKey.trim();
    if (key.isEmpty) return null;
    return _ensureDanmakuMemoryMap()[key];
  }

  Future<void> replaceDanmakuMemory(
    Map<String, DanmakuMemoryRecord> records,
  ) async {
    final p = _requirePrefs;
    final map = <String, DanmakuMemoryRecord>{};
    records.forEach((rawKey, rec) {
      final key =
          (rec.mediaKey.trim().isNotEmpty ? rec.mediaKey : rawKey).trim();
      if (key.isEmpty || rec.animeId <= 0) return;
      map[key] = DanmakuMemoryRecord(
        mediaKey: key,
        animeId: rec.animeId,
        animeTitle: rec.animeTitle,
        updatedAt: rec.updatedAt,
      );
    });
    if (map.isEmpty) {
      _danmakuMemoryCache = <String, DanmakuMemoryRecord>{};
      _dirtyDanmakuMemory = false;
      await p.remove(_kDanmakuMemoryJson);
      return;
    }
    if (map.length > maxDanmakuMemoryEntries) {
      final entries = map.entries.toList()
        ..sort((a, b) => a.value.updatedAt.compareTo(b.value.updatedAt));
      final excess = map.length - maxDanmakuMemoryEntries;
      for (var i = 0; i < excess; i++) {
        map.remove(entries[i].key);
      }
    }
    _danmakuMemoryCache = map;
    _dirtyDanmakuMemory = false;
    await p.setString(
      _kDanmakuMemoryJson,
      jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))),
    );
  }

  Future<void> mergeDanmakuMemory(
    Map<String, DanmakuMemoryRecord> incoming,
  ) async {
    if (incoming.isEmpty) return;
    final map = Map<String, DanmakuMemoryRecord>.from(_ensureDanmakuMemoryMap());
    incoming.forEach((rawKey, rec) {
      final key =
          (rec.mediaKey.trim().isNotEmpty ? rec.mediaKey : rawKey).trim();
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
    _requirePrefs;
    final key = record.mediaKey.trim();
    if (key.isEmpty || record.animeId <= 0) return;
    final map = _ensureDanmakuMemoryMap();
    map[key] = record;
    if (map.length > maxDanmakuMemoryEntries) {
      final entries = map.entries.toList()
        ..sort((a, b) => a.value.updatedAt.compareTo(b.value.updatedAt));
      final removeCount = map.length - 400;
      for (var i = 0; i < removeCount; i++) {
        map.remove(entries[i].key);
      }
    }
    _dirtyDanmakuMemory = true;
    _schedulePrefsFlush();
  }

  Future<Directory> _ensureDanmakuCacheDir() async {
    final base = await _ensureSupportDir();
    final dir =
        Directory('${base.path}${Platform.pathSeparator}$danmakuCacheDirName');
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
      final now = DateTime.now().millisecondsSinceEpoch;
      if (raw.length >= 65536) {
        final result = await Isolate.run(
          () => _decodeDanmakuCachePayload(raw, now),
        );
        if (result.expired) {
          try {
            await file.delete();
          } catch (_) {}
          return null;
        }
        return result.comments;
      }
      final result = _decodeDanmakuCachePayload(raw, now);
      if (result.expired) {
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      return result.comments;
    } catch (_) {
      return null;
    }
  }

  static ({List<DanmakuComment>? comments, bool expired})
      _decodeDanmakuCachePayload(String raw, int nowMs) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return (comments: null, expired: false);
    final expiresAt = decoded['expiresAt'] is num
        ? (decoded['expiresAt'] as num).toInt()
        : 0;
    if (expiresAt > 0 && nowMs > expiresAt) {
      return (comments: null, expired: true);
    }
    final list = decoded['comments'];
    if (list is! List) return (comments: null, expired: false);
    final comments = list
        .whereType<Map>()
        .map((e) => DanmakuComment.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return (comments: comments, expired: false);
  }

  Future<void> writeDanmakuCache(
    int episodeId,
    List<DanmakuComment> comments,
  ) async {
    if (comments.isEmpty) return;
    final dir = await _ensureDanmakuCacheDir();
    final file = File('${dir.path}${Platform.pathSeparator}ep_$episodeId.json');
    final now = DateTime.now().millisecondsSinceEpoch;
    final String encoded;
    if (comments.length >= 1500) {
      encoded = await Isolate.run(() {
        final payload = {
          'episodeId': episodeId,
          'updatedAt': now,
          'expiresAt': now + danmakuCacheTtlMs,
          'comments': comments.map((c) => c.toJson()).toList(),
        };
        return jsonEncode(payload);
      });
    } else {
      final payload = {
        'episodeId': episodeId,
        'updatedAt': now,
        'expiresAt': now + danmakuCacheTtlMs,
        'comments': comments.map((c) => c.toJson()).toList(),
      };
      encoded = jsonEncode(payload);
    }
    await _atomicWriteString(file, encoded);
    _pruneDirFileCap(dir, maxCachedDanmakuFiles, suffix: '.json');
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
    final kept = <({File file, int modifiedMs})>[];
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
        final stat = entity.statSync();
        if (now - stat.modified.millisecondsSinceEpoch > danmakuCacheTtlMs) {
          await entity.delete();
          removed++;
          continue;
        }
        // Fast header peek for explicit `expiresAt` without decoding 50,000 comments!
        final raw = await entity.readAsString();
        final expIdx = raw.indexOf('"expiresAt":');
        if (expIdx >= 0) {
          var pos = expIdx + 12;
          while (pos < raw.length && raw.codeUnitAt(pos) <= 0x20) {
            pos++;
          }
          var end = pos;
          while (end < raw.length &&
              raw.codeUnitAt(end) >= 0x30 &&
              raw.codeUnitAt(end) <= 0x39) {
            end++;
          }
          final exp = end > pos ? (int.tryParse(raw.substring(pos, end)) ?? 0) : 0;
          if (exp > 0 && now > exp) {
            await entity.delete();
            removed++;
            continue;
          }
        }
        kept.add((file: entity, modifiedMs: stat.modified.millisecondsSinceEpoch));
      } catch (_) {
        try {
          await entity.delete();
          removed++;
        } catch (_) {}
      }
    }
    if (expiredOnly && kept.length > maxCachedDanmakuFiles) {
      kept.sort((a, b) => a.modifiedMs.compareTo(b.modifiedMs));
      final excess = kept.length - maxCachedDanmakuFiles;
      for (var i = 0; i < excess; i++) {
        try {
          await kept[i].file.delete();
          removed++;
        } catch (_) {}
      }
    }
    return removed;
  }

  // ---------------------------------------------------------------------------
  // 30-day MediaMeta Disk Cache (`media_meta_cache.json`) with Coalesced Writes
  // ---------------------------------------------------------------------------

  Future<LinkedHashMap<String, MediaMeta>> _loadMetaCacheMap() {
    if (_metaCacheDisk != null) return Future.value(_metaCacheDisk!);
    return _metaCacheLoadFuture ??= _loadMetaCacheMapInternal();
  }

  Future<LinkedHashMap<String, MediaMeta>> _loadMetaCacheMapInternal() async {
    final dir = await _ensureSupportDir();
    final file =
        File('${dir.path}${Platform.pathSeparator}$mediaMetaCacheFileName');
    final LinkedHashMap<String, MediaMeta> map = LinkedHashMap();
    if (file.existsSync()) {
      try {
        final raw = await file.readAsString();
        if (raw.isNotEmpty) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final parsed = raw.length >= 65536
              ? await Isolate.run(() => _parseMetaCacheJson(raw, now))
              : _parseMetaCacheJson(raw, now);
          map.addAll(parsed);
          while (map.length > maxMediaMetaCacheEntries) {
            map.remove(map.keys.first);
          }
        }
      } catch (_) {
        // Ignore corrupted cache and rebuild cleanly.
      }
    }
    _metaCacheDisk = map;
    return map;
  }

  static Map<String, MediaMeta> _parseMetaCacheJson(String raw, int nowMs) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const {};
    final out = <String, MediaMeta>{};
    decoded.forEach((key, value) {
      if (value is Map) {
        final meta = MediaMeta.fromJson(Map<String, dynamic>.from(value));
        if (!meta.isExpired(nowMs)) {
          out[key.toString()] = meta;
        }
      }
    });
    return out;
  }

  /// Coalesces concurrent `writeMediaMeta` calls into a single JSON encode &
  /// atomic file write per microtask/I/O cycle while still completing the
  /// returned Future only after the disk write finishes.
  Future<void> _scheduleMetaCacheFlush() {
    _metaCacheDirty = true;
    final existing = _metaCacheFlushBatch;
    if (existing != null) return existing;

    late final Future<void> batch;
    batch = () async {
      try {
        while (_metaCacheDirty) {
          // Yield one microtask so back-to-back concurrent writes join this single batch.
          await Future<void>.value();
          if (!_metaCacheDirty) break;
          _metaCacheDirty = false;
          final map = _metaCacheDisk;
          if (map == null) break;
          final dir = await _ensureSupportDir();
          final file = File(
            '${dir.path}${Platform.pathSeparator}$mediaMetaCacheFileName',
          );
          final payload = <String, Map<String, dynamic>>{
            for (final entry in map.entries) entry.key: entry.value.toJson(),
          };
          final encoded = payload.length >= 250
              ? await Isolate.run(() => jsonEncode(payload))
              : jsonEncode(payload);
          await _atomicWriteString(file, encoded);
        }
      } finally {
        if (identical(_metaCacheFlushBatch, batch)) {
          _metaCacheFlushBatch = null;
        }
      }
    }();
    _metaCacheFlushBatch = batch;
    return batch;
  }

  Future<MediaMeta?> readMediaMeta(String cacheKey) async {
    final map = await _loadMetaCacheMap();
    final meta = map.remove(cacheKey);
    if (meta == null) return null;
    if (meta.isExpired()) {
      return null;
    }
    // Touch LRU position in O(1).
    map[cacheKey] = meta;
    return meta;
  }

  Future<void> writeMediaMeta(String cacheKey, MediaMeta meta) async {
    if (meta.isTempFailure) return; // Never persist transient network failures.
    final map = await _loadMetaCacheMap();
    map.remove(cacheKey);
    map[cacheKey] = meta;
    // Strict O(1) LRU eviction at 2,000 entries.
    while (map.length > maxMediaMetaCacheEntries) {
      map.remove(map.keys.first);
    }
    await _scheduleMetaCacheFlush();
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
      await _scheduleMetaCacheFlush();
    }
  }

  Future<void> clearMediaMetaCache() async {
    _metaCacheDisk = LinkedHashMap<String, MediaMeta>();
    _metaCacheLoadFuture = null;
    _metaCacheDirty = false;
    final dir = await _ensureSupportDir();
    final file =
        File('${dir.path}${Platform.pathSeparator}$mediaMetaCacheFileName');
    await _runSerializedWrite(file.path, () async {
      if (file.existsSync()) {
        await file.delete();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Home Stale-While-Revalidate Local Snapshot (`home_snapshot.json`)
  // ---------------------------------------------------------------------------

  Future<LinkedHashMap<String, dynamic>> _loadHomeSnapshots() {
    if (_homeSnapshotsDisk != null) return Future.value(_homeSnapshotsDisk!);
    return _homeSnapshotsLoadFuture ??= _loadHomeSnapshotsInternal();
  }

  Future<LinkedHashMap<String, dynamic>> _loadHomeSnapshotsInternal() async {
    final dir = await _ensureSupportDir();
    final file =
        File('${dir.path}${Platform.pathSeparator}$homeSnapshotFileName');
    final LinkedHashMap<String, dynamic> map = LinkedHashMap();
    if (file.existsSync()) {
      try {
        final raw = await file.readAsString();
        if (raw.isNotEmpty) {
          final decoded = raw.length >= 65536
              ? await Isolate.run(() => jsonDecode(raw))
              : jsonDecode(raw);
          if (decoded is Map) {
            decoded.forEach((k, v) => map[k.toString()] = v);
            while (map.length > maxHomeSnapshotEntries) {
              map.remove(map.keys.first);
            }
          }
        }
      } catch (_) {
        // Ignore corrupted snapshot.
      }
    }
    _homeSnapshotsDisk = map;
    return map;
  }

  void _putParsedHomeSnapshot(String siteKey, HomePageData data) {
    _parsedHomeSnapshots.remove(siteKey);
    _parsedHomeSnapshots[siteKey] = data;
    while (_parsedHomeSnapshots.length > maxParsedHomeSnapshotsInRam) {
      _parsedHomeSnapshots.remove(_parsedHomeSnapshots.keys.first);
    }
  }

  Future<HomePageData?> readHomeSnapshot(String siteKey) async {
    if (siteKey.isEmpty) return null;
    final memHit = _parsedHomeSnapshots.remove(siteKey);
    if (memHit != null) {
      _parsedHomeSnapshots[siteKey] = memHit;
      return memHit;
    }
    final map = await _loadHomeSnapshots();
    final entry = map.remove(siteKey);
    if (entry == null) return null;
    map[siteKey] = entry; // LRU touch
    if (entry is! Map) return null;
    final data = entry['data'];
    if (data is! Map) return null;
    try {
      final parsed = HomePageData.fromJson(Map<String, dynamic>.from(data));
      _putParsedHomeSnapshot(siteKey, parsed);
      return parsed;
    } catch (_) {
      return null;
    }
  }

  Future<void> _scheduleHomeSnapshotsFlush() {
    _homeSnapshotsDirty = true;
    final existing = _homeSnapshotsFlushBatch;
    if (existing != null) return existing;

    late final Future<void> batch;
    batch = () async {
      try {
        while (_homeSnapshotsDirty) {
          await Future<void>.value();
          if (!_homeSnapshotsDirty) break;
          _homeSnapshotsDirty = false;
          final map = _homeSnapshotsDisk;
          if (map == null) break;
          final dir = await _ensureSupportDir();
          final file = File(
            '${dir.path}${Platform.pathSeparator}$homeSnapshotFileName',
          );
          final copy = Map<String, dynamic>.from(map);
          final encoded = copy.length >= 6
              ? await Isolate.run(() => jsonEncode(copy))
              : jsonEncode(copy);
          await _atomicWriteString(file, encoded);
        }
      } finally {
        if (identical(_homeSnapshotsFlushBatch, batch)) {
          _homeSnapshotsFlushBatch = null;
        }
      }
    }();
    _homeSnapshotsFlushBatch = batch;
    return batch;
  }

  Future<void> writeHomeSnapshot(String siteKey, HomePageData data) async {
    if (siteKey.isEmpty) return;
    _putParsedHomeSnapshot(siteKey, data);
    final map = await _loadHomeSnapshots();
    map.remove(siteKey);
    map[siteKey] = {
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'data': data.toJson(),
    };
    while (map.length > maxHomeSnapshotEntries) {
      final evictedKey = map.keys.first;
      map.remove(evictedKey);
      _parsedHomeSnapshots.remove(evictedKey);
    }
    await _scheduleHomeSnapshotsFlush();
  }

  Future<void> clearHomeSnapshots() async {
    _homeSnapshotsDisk = LinkedHashMap<String, dynamic>();
    _homeSnapshotsLoadFuture = null;
    _parsedHomeSnapshots.clear();
    _homeSnapshotsDirty = false;
    final dir = await _ensureSupportDir();
    final file =
        File('${dir.path}${Platform.pathSeparator}$homeSnapshotFileName');
    await _runSerializedWrite(file.path, () async {
      if (file.existsSync()) {
        await file.delete();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Cloud External Subtitle Local Disk Cache (`subtitle_cache/`)
  // ---------------------------------------------------------------------------

  Future<Directory> getSubtitleCacheDirectory() => _ensureSubtitleCacheDir();

  Future<Directory> _ensureSubtitleCacheDir() async {
    final root = await _ensureSupportDir();
    final dir =
        Directory('${root.path}${Platform.pathSeparator}$subtitleCacheDirName');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  String _subtitleCacheFileName(String cacheKey, String ext) {
    final safeExt =
        ext.startsWith('.') ? ext.toLowerCase() : '.$ext'.toLowerCase();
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
    final file = File(
      '${dir.path}${Platform.pathSeparator}${_subtitleCacheFileName(cacheKey, ext)}',
    );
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
    final file = File(
      '${dir.path}${Platform.pathSeparator}${_subtitleCacheFileName(cacheKey, ext)}',
    );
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

  static void _pruneDirFileCap(
    Directory dir,
    int maxFiles, {
    String suffix = '',
  }) {
    try {
      if (!dir.existsSync()) return;
      final entities = dir
          .listSync()
          .whereType<File>()
          .where(
            (f) =>
                !f.path.endsWith('.tmp') &&
                (suffix.isEmpty || f.path.endsWith(suffix)),
          )
          .toList();
      if (entities.length <= maxFiles) return;
      final stamped = <({File file, int modifiedMs})>[];
      for (final f in entities) {
        try {
          stamped.add((
            file: f,
            modifiedMs: f.statSync().modified.millisecondsSinceEpoch,
          ));
        } catch (_) {}
      }
      if (stamped.length <= maxFiles) return;
      stamped.sort((a, b) => a.modifiedMs.compareTo(b.modifiedMs));
      final excess = stamped.length - maxFiles;
      for (var i = 0; i < excess; i++) {
        try {
          stamped[i].file.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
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
