import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../cloud/local_stream_proxy.dart';
import '../cloud/pan_resolver.dart';
import '../danmaku/danmaku_models.dart';
import '../danmaku/danmaku_service.dart';
import '../metadata/media_meta_service.dart';
import '../models/live_models.dart';
import '../models/playback_models.dart';
import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../pansou/pancheck_service.dart';
import '../pansou/pansou_models.dart';
import '../pansou/pansou_service.dart';
import '../player/download_manager.dart';
import '../player/m3u8_ad_filter.dart';
import '../player/player_preferences.dart';
import '../storage/config_backup_service.dart';
import '../storage/storage_service.dart';
import '../update/app_update_service.dart';
import '../utils/http_client.dart';
import '../utils/poster_url_sanitizer.dart';
import '../utils/title_cleaner.dart';
import 'cms_source_engine.dart';
import 'douban_discovery_engine.dart';
import 'duanju_engine.dart';
import 'epg_service.dart';
import 'live_engine.dart';
import 'pan_site_engine.dart';
import 'pinyin_suggest_service.dart';
import 'subscription_loader.dart';

/// Unified application controller (`ChangeNotifier`) coordinating subscriptions,
/// instant 0.1s Stale-While-Revalidate home snapshots, category paging, detail
/// loading with automatic cloud share expansion, live TV playlists, and
/// concurrent multi-site aggregate search (always ranking pan/wogg sites first).
class SourceManager extends ChangeNotifier {
  SourceManager({
    required this.storage,
    HttpClient? httpClient,
    CmsSourceEngine? cmsEngine,
    PanSiteEngine? panSiteEngine,
    PanResolver? panResolver,
    SubscriptionLoader? subscriptionLoader,
    LiveEngine? liveEngine,
    EpgService? epgService,
    DuanjuEngine? duanjuEngine,
    MediaMetaService? mediaMetaService,
    DoubanDiscoveryEngine? doubanDiscoveryEngine,
    PinyinSuggestService? pinyinSuggestService,
    DanmakuService? danmakuService,
    PansouService? pansouService,
    PancheckService? pancheckService,
    ConfigBackupService? configBackupService,
    DownloadManager? downloadManager,
    AppUpdateService? appUpdateService,
  }) : _http = httpClient ?? HttpClient() {
    _cmsEngine = cmsEngine ?? CmsSourceEngine(httpClient: _http);
    _panResolver = panResolver ??
        PanResolver(
          storage: storage,
          streamProxy: LocalStreamProxy(dohResolver: _http.dohResolver),
        );
    _panSiteEngine = panSiteEngine ??
        PanSiteEngine(
          httpClient: _http,
          imageProxy: _panResolver.streamProxy,
        );
    _subscriptionLoader =
        subscriptionLoader ?? SubscriptionLoader(httpClient: _http);
    _liveEngine = liveEngine ?? LiveEngine(httpClient: _http);
    _epgService = epgService ?? EpgService(storage: storage, httpClient: _http);
    _duanjuEngine = duanjuEngine ??
        DuanjuEngine(
          storage: storage,
          cmsEngine: _cmsEngine,
          panSiteEngine: _panSiteEngine,
        );
    _mediaMetaService = mediaMetaService ??
        MediaMetaService(storage: storage, httpClient: _http);
    _doubanDiscovery =
        doubanDiscoveryEngine ?? DoubanDiscoveryEngine(httpClient: _http);
    _pinyinSuggest =
        pinyinSuggestService ?? PinyinSuggestService(httpClient: _http);
    _danmakuService =
        danmakuService ?? DanmakuService(storage: storage, httpClient: _http);
    _pansouService =
        pansouService ?? PansouService(storage: storage, httpClient: _http);
    _pancheckService =
        pancheckService ?? PancheckService(storage: storage, httpClient: _http);
    _configBackupService = configBackupService ?? const ConfigBackupService();
    _downloadManager = downloadManager ?? DownloadManager(storage: storage);
    _appUpdateService = appUpdateService ?? AppUpdateService(httpClient: _http);
  }

  final StorageService storage;
  final HttpClient _http;
  late final CmsSourceEngine _cmsEngine;
  late final PanSiteEngine _panSiteEngine;
  late final PanResolver _panResolver;
  late final SubscriptionLoader _subscriptionLoader;
  late final LiveEngine _liveEngine;
  late final EpgService _epgService;
  late final DuanjuEngine _duanjuEngine;
  late final MediaMetaService _mediaMetaService;
  late final DoubanDiscoveryEngine _doubanDiscovery;
  late final PinyinSuggestService _pinyinSuggest;
  late final DanmakuService _danmakuService;
  late final PansouService _pansouService;
  late final PancheckService _pancheckService;
  late final ConfigBackupService _configBackupService;
  late final DownloadManager _downloadManager;
  late final AppUpdateService _appUpdateService;

  List<SiteConfig> _sites = const [];
  List<SiteConfig>? _unmodifiableSitesCache;
  List<SiteConfig>? _allBrowsableSitesCache;
  Map<String, SiteConfig>? _sitesByKeyCache;
  List<SiteConfig> _duanjuSources = const [];
  List<SiteConfig>? _unmodifiableDuanjuSourcesCache;
  Map<String, SiteConfig>? _duanjuSourcesByKeyCache;
  List<LiveSourceConfig> _liveSources = const [];
  List<LiveSourceConfig>? _unmodifiableLiveSourcesCache;
  String _activeSiteKey = '';
  HomePageData _homeData = const HomePageData();
  bool _isLoadingHome = false;
  String _homeError = '';
  bool _initialized = false;
  KineoThemeMode _themeMode = KineoThemeMode.dark;
  static const int _maxPosterBackfillTrackingEntries = 512;
  static final RegExp _genericCloudTitleRe = RegExp(
    r'^(?:夸克|UC|百度)(?:\s*网盘)?\s*分享(?:\s+[A-Za-z0-9_-]+)?$',
    caseSensitive: false,
  );
  final Set<String> _brokenHistoryPosterUrls = {};
  final Set<String> _historyPosterBackfillAttempted = {};
  final Set<String> _historyPosterBackfillInFlight = {};

  void _updateSites(List<SiteConfig> next) {
    _sites = next;
    _unmodifiableSitesCache = null;
    _allBrowsableSitesCache = null;
    _sitesByKeyCache = null;
  }

  void _updateDuanjuSources(List<SiteConfig> next) {
    _duanjuSources = next;
    _unmodifiableDuanjuSourcesCache = null;
    _duanjuSourcesByKeyCache = null;
    _duanjuEngine.invalidateCache();
    _duanjuCacheVersion++;
  }

  void _updateLiveSources(List<LiveSourceConfig> next) {
    _liveSources = next;
    _unmodifiableLiveSourcesCache = null;
  }

  Map<String, SiteConfig> get _sitesByKey =>
      _sitesByKeyCache ??= <String, SiteConfig>{
        for (final s in _sites) s.key: s,
      };

  Map<String, SiteConfig> get _duanjuSourcesByKey =>
      _duanjuSourcesByKeyCache ??= <String, SiteConfig>{
        for (final s in _duanjuSources) s.key: s,
      };

  PanResolver get panResolver => _panResolver;
  LiveEngine get liveEngine => _liveEngine;
  EpgService get epgService => _epgService;
  DuanjuEngine get duanjuEngine => _duanjuEngine;
  MediaMetaService get mediaMetaService => _mediaMetaService;
  SubscriptionLoader get subscriptionLoader => _subscriptionLoader;
  PinyinSuggestService get pinyinSuggest => _pinyinSuggest;
  DanmakuService get danmakuService => _danmakuService;
  PansouService get pansouService => _pansouService;
  PancheckService get pancheckService => _pancheckService;
  ConfigBackupService get configBackupService => _configBackupService;
  DownloadManager get downloadManager => _downloadManager;
  AppUpdateService get appUpdateService => _appUpdateService;

  /// Set of canonical PanSou cloud codes (`quark`, `uc`, `baidu`) that currently
  /// have user credentials configured in storage.
  Set<String> get configuredPanCloudCodes {
    if (!storage.isInitialized) return const {};
    return {
      if (storage.quarkCookie.trim().isNotEmpty) 'quark',
      if (storage.ucCookie.trim().isNotEmpty) 'uc',
      if (storage.baiduCookie.trim().isNotEmpty) 'baidu',
    };
  }

  Future<void> saveDanmakuSettings(DanmakuSettings settings) async {
    if (storage.isInitialized) {
      await storage.saveDanmakuSettings(settings);
    }
    _danmakuService.clearMemoryCache();
    notifyListeners();
  }

  Future<void> savePansouSettings(PansouSettings settings) async {
    if (storage.isInitialized) {
      await storage.savePansouSettings(settings);
    }
    _pansouService.clearToken();
    _pancheckService.clearCache();
    notifyListeners();
  }

  Future<void> saveAdFilterConfig(M3u8AdFilterConfig config) async {
    if (storage.isInitialized) {
      await storage.saveAdFilterConfig(config);
    }
    notifyListeners();
  }

  Future<void> savePlayerPreferences(PlayerPreferences prefs) async {
    if (storage.isInitialized) {
      await storage.savePlayerPreferences(prefs);
    }
    notifyListeners();
  }

  Future<bool> toggleFavoriteLiveChannel(String channelId) async {
    if (!storage.isInitialized) return false;
    final isFav = await storage.toggleFavoriteLiveChannel(channelId);
    notifyListeners();
    return isFav;
  }

  Future<void> setDefaultEpgUrl(String url) async {
    if (storage.isInitialized) {
      await storage.setDefaultEpgUrl(url);
    }
    _epgService.clearMemoryCache();
    notifyListeners();
  }

  /// Resolves the effective XMLTV EPG URL for [source] using priority:
  /// 1. Per-source `source.epgUrl`
  /// 2. Playlist header `x-tvg-url` / `url-tvg`
  /// 3. Global default EPG URL in settings
  String resolveEffectiveEpgUrl({
    LiveSourceConfig? source,
    String playlistTvgUrl = '',
  }) {
    final sUrl = source?.epgUrl.trim() ?? '';
    if (sUrl.isNotEmpty) return sUrl;
    final pUrl = playlistTvgUrl.trim();
    if (pUrl.isNotEmpty) return pUrl;
    return storage.isInitialized ? storage.defaultEpgUrl.trim() : '';
  }

  Future<List<SubtitleTrack>> resolveEpisodeSubtitles(
    PlayEpisode episode, {
    int maxTracks = 3,
  }) {
    return _panResolver.resolveEpisodeSubtitles(episode, maxTracks: maxTracks);
  }

  int _duanjuCacheVersion = 0;
  int get duanjuCacheVersion => _duanjuCacheVersion;

  Future<HomePageData> loadDuanjuSourceHome(
    SiteConfig source, {
    bool forceRefresh = false,
    bool allowNetwork = true,
  }) {
    return _duanjuEngine.fetchSourceHome(
      source,
      forceRefresh: forceRefresh,
      allowNetwork: allowNetwork,
    );
  }

  Future<List<VodItem>> loadDuanjuRecommends({
    int limit = 24,
    bool forceRefresh = false,
    bool allowNetworkProbe = true,
  }) {
    return _duanjuEngine.fetchRecommends(
      _duanjuSources,
      limit: limit,
      forceRefresh: forceRefresh,
      allowNetworkProbe: allowNetworkProbe,
    );
  }

  Future<List<VodItem>> loadDuanjuPage(
    SiteConfig source, {
    String typeId = '',
    int page = 1,
  }) {
    return _duanjuEngine.fetchPage(source, typeId, page: page);
  }

  /// Concurrently searches configured dedicated short-drama sources for [keyword].
  Stream<SearchChunk> searchDuanjuSources(
    String keyword, {
    List<SiteConfig>? sources,
    int concurrency = 4,
  }) {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return const Stream<SearchChunk>.empty();
    }
    return _duanjuEngine.searchSources(
      sources ?? _duanjuSources,
      kw,
      concurrency: concurrency,
    );
  }

  /// Expands a cloud share link (e.g. from PanSou or direct URL paste) into a
  /// playable [VodItem] ready for [PlayerPage] or [DetailPage].
  Future<VodItem> buildPlayableVodFromPanLink({
    required String shareUrl,
    String passcode = '',
    String title = '',
    String posterUrl = '',
    String year = '',
    String cloudCode = '',
  }) async {
    final parsed = PanResolver.parsePanUrl(
      shareUrl,
      fallbackPasscode: passcode,
    );
    if (parsed == null) {
      throw const FormatException('仅支持直接播放夸克、UC 或百度网盘分享链接');
    }
    final cleanTitle = TitleCleaner.cleanTitle(title);
    var displayTitle = cleanTitle.isNotEmpty
        ? cleanTitle
        : (title.trim().isNotEmpty ? title.trim() : '${parsed.provider.displayName}分享');

    final seedEp = PlayEpisode(
      name: displayTitle,
      url: parsed.canonicalUrl,
      passcode: parsed.passcode,
      panProvider: parsed.provider.id,
    );

    List<PlaySource> playSources = [
      PlaySource(
        name: parsed.provider.displayName,
        episodes: [seedEp],
      ),
    ];
    try {
      final expanded = await _panResolver.expandShareEpisodes(seedEp);
      if (expanded.isNotEmpty) {
        if (cleanTitle.isEmpty && title.trim().isEmpty) {
          final inferred = PanResolver.inferTitleFromEpisodes(expanded);
          if (inferred.isNotEmpty) {
            displayTitle = inferred;
          }
        }
        final grouped = PanResolver.groupEpisodesByVersion(
          expanded,
          baseSourceName: parsed.provider.displayName,
        );
        if (grouped.isNotEmpty) {
          playSources = grouped;
        }
      }
    } catch (_) {
      // Keep unexpanded share link so PlayerPage surfaces clear auth/error UI.
    }

    final primaryEpCount =
        playSources.isNotEmpty ? playSources.first.episodes.length : 1;
    final siteName = '盘搜 · ${parsed.provider.displayName}';
    final vodId = '${parsed.provider.id}_${parsed.pwdId}';
    return VodItem(
      id: vodId,
      siteKey: 'pansou',
      siteName: siteName,
      title: displayTitle,
      posterUrl: posterUrl,
      year: year,
      remarks: primaryEpCount > 1 ? '共 $primaryEpCount 集' : '网盘直链',
      playSources: playSources,
    );
  }

  List<SiteConfig> get sites =>
      _unmodifiableSitesCache ??= List<SiteConfig>.unmodifiable(_sites);

  /// Built-in Douban Discovery virtual site pinned #1 followed by all playable sites.
  List<SiteConfig> get allBrowsableSites => _allBrowsableSitesCache ??=
      List<SiteConfig>.unmodifiable([
        DoubanDiscoveryEngine.virtualSite,
        ..._sites,
      ]);

  /// Dedicated short-drama sources managed separately from regular VOD [sites].
  List<SiteConfig> get duanjuSources => _unmodifiableDuanjuSourcesCache ??=
      List<SiteConfig>.unmodifiable(_duanjuSources);

  List<LiveSourceConfig> get liveSources => _unmodifiableLiveSourcesCache ??=
      List<LiveSourceConfig>.unmodifiable(_liveSources);

  /// Returns `true` when [siteKey] belongs to a configured dedicated short-drama
  /// source in [duanjuSources].
  bool isDuanjuSiteKey(String siteKey) {
    final trimmed = siteKey.trim();
    if (trimmed.isEmpty) return false;
    return _duanjuSourcesByKey.containsKey(trimmed);
  }
  String get activeSiteKey => _activeSiteKey;
  HomePageData get homeData => _homeData;
  bool get isLoadingHome => _isLoadingHome;
  String get homeError => _homeError;
  bool get isInitialized => _initialized;
  KineoThemeMode get themeMode => _themeMode;

  /// Returns true once the user has bound Quark, UC, or Baidu cloud drive Cookie.
  bool get hasCloudDriveBound =>
      storage.isInitialized &&
      (storage.quarkCookie.trim().isNotEmpty ||
          storage.ucCookie.trim().isNotEmpty ||
          storage.baiduCookie.trim().isNotEmpty);

  /// Returns `true` when [siteKey] corresponds to a cloud-drive pan site,
  /// `false` for a direct CMS/HTTP streaming site, or `null` when unknown /
  /// Douban discovery meta wall.
  bool? isPanSiteKey(String siteKey) {
    final trimmed = siteKey.trim();
    if (trimmed.isEmpty || DoubanDiscoveryEngine.isDoubanSiteKey(trimmed)) {
      return null;
    }
    if (trimmed == 'pansou' || trimmed.startsWith('pansou:')) {
      return true;
    }
    final matched = _sitesByKey[trimmed] ?? _duanjuSourcesByKey[trimmed];
    if (matched != null) return matched.type == SiteType.panHtml;
    if (isWoggPrioritySite(siteName: trimmed, siteKey: trimmed)) {
      return true;
    }
    return null;
  }

  SiteConfig? get activeSite {
    if (_activeSiteKey.isEmpty ||
        DoubanDiscoveryEngine.isDoubanSiteKey(_activeSiteKey)) {
      return DoubanDiscoveryEngine.virtualSite;
    }
    final s = _sitesByKey[_activeSiteKey];
    if (s != null && s.enabled) return s;
    return DoubanDiscoveryEngine.virtualSite;
  }

  /// Initializes storage, restores persisted sites, and synchronously loads
  /// the cached home snapshot for instant 0.1s SWR startup.
  Future<void> init() async {
    if (!storage.isInitialized) {
      await storage.init();
    }
    _updateSites(
      _sortSitesByOrder(
        storage
            .getSites()
            .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
            .toList(),
      ),
    );
    _updateDuanjuSources(
      _sortSitesByOrder(
        storage
            .getDuanjuSources()
            .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
            .toList(),
      ),
    );
    _updateLiveSources(storage.getLiveSources());
    _themeMode = storage.themeMode;
    _activeSiteKey = storage.activeSiteKey;
    if (_activeSiteKey.isEmpty) {
      _activeSiteKey = DoubanDiscoveryEngine.siteKey;
    }

    final current = activeSite;
    if (current != null) {
      final cached = await storage.readHomeSnapshot(current.key);
      if (cached != null && !cached.isEmpty) {
        _homeData = cached;
      }
    }

    _initialized = true;
    await _downloadManager.init();
    unawaited(storage.clearDanmakuCache(expiredOnly: true).catchError((_) => 0));
    unawaited(storage.clearSubtitleCache(expiredOnly: true).catchError((_) => 0));
    notifyListeners();
  }

  /// Synchronizes all in-memory sites, live sources, theme mode, active site,
  /// and service caches with [storage] after a full configuration import.
  Future<void> reloadFromStorage({bool refreshHome = false}) async {
    if (!storage.isInitialized) {
      await storage.init();
    }
    final previousActiveKey = _activeSiteKey;
    _updateSites(
      _sortSitesByOrder(
        storage
            .getSites()
            .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
            .toList(),
      ),
    );
    _updateDuanjuSources(
      _sortSitesByOrder(
        storage
            .getDuanjuSources()
            .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
            .toList(),
      ),
    );
    _updateLiveSources(storage.getLiveSources());
    _themeMode = storage.themeMode;
    _activeSiteKey = storage.activeSiteKey.trim();
    if (_activeSiteKey.isEmpty ||
        (!DoubanDiscoveryEngine.isDoubanSiteKey(_activeSiteKey) &&
            !_sitesByKey.containsKey(_activeSiteKey))) {
      _activeSiteKey = DoubanDiscoveryEngine.siteKey;
      await storage.setActiveSiteKey(_activeSiteKey);
    }

    _danmakuService.clearMemoryCache();
    _pansouService.clearToken();
    _pancheckService.clearCache();
    _epgService.clearMemoryCache();

    final current = activeSite;
    if (current != null) {
      final cached = await storage.readHomeSnapshot(current.key);
      if (cached != null && !cached.isEmpty) {
        _homeData = cached;
      } else if (previousActiveKey != _activeSiteKey) {
        _homeData = const HomePageData();
      }
    }

    _initialized = true;
    notifyListeners();
    if (refreshHome) {
      unawaited(loadHome(forceRefresh: true));
    }
  }

  /// Imports a remote subscription / single CMS / Pan HTML URL and persists
  /// sites and live sources. By default ([replaceExisting] == false), new sites
  /// and live sources are appended without overwriting existing ones.
  Future<SubscriptionImportResult> importSubscription(
    String url, {
    bool replaceExisting = false,
  }) async {
    final result = await _subscriptionLoader.loadFromUrl(url);
    return _applyImportResult(
      result,
      subscriptionUrl: url,
      replaceExisting: replaceExisting,
    );
  }

  /// Imports from raw JSON subscription text directly. By default
  /// ([replaceExisting] == false), appends only new sites and live sources.
  Future<SubscriptionImportResult> importSubscriptionText(
    String rawText, {
    String? baseUrl,
    bool replaceExisting = false,
  }) async {
    final result =
        _subscriptionLoader.parseSubscriptionText(rawText, baseUrl: baseUrl);
    return _applyImportResult(
      result,
      subscriptionUrl: baseUrl,
      replaceExisting: replaceExisting,
    );
  }

  /// Applies a pre-parsed [SubscriptionImportResult]. By default
  /// ([replaceExisting] == false), preserves all existing local sites and live
  /// sources and appends only new entries.
  Future<SubscriptionImportResult> applySubscriptionResult(
    SubscriptionImportResult result, {
    String? subscriptionUrl,
    bool replaceExisting = false,
  }) =>
      _applyImportResult(
        result,
        subscriptionUrl: subscriptionUrl,
        replaceExisting: replaceExisting,
      );

  /// Merges updated built-in sites/duanju/lives during app upgrades while
  /// preserving the user's current `activeSiteKey` and any custom sources.
  Future<void> applyMergedBuiltinSubscription({
    required List<SiteConfig> sites,
    List<SiteConfig>? duanjuSources,
    List<LiveSourceConfig>? lives,
    String? subscriptionUrl,
  }) async {
    if (subscriptionUrl != null && subscriptionUrl.trim().isNotEmpty) {
      await storage.setSubscriptionUrl(subscriptionUrl.trim());
    }
    if (sites.isNotEmpty) {
      _updateSites(
        _sortSitesByOrder(
          sites
              .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
              .toList(),
        ),
      );
      await storage.saveSites(_sites);
    }
    if (duanjuSources != null && duanjuSources.isNotEmpty) {
      _updateDuanjuSources(
        _sortSitesByOrder(
          duanjuSources
              .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
              .toList(),
        ),
      );
      await storage.saveDuanjuSources(_duanjuSources);
    }
    if (lives != null && lives.isNotEmpty) {
      _updateLiveSources(lives);
      await storage.saveLiveSources(_liveSources);
    }
    notifyListeners();
  }

  /// Adds or replaces a single custom site manually.
  Future<void> addCustomSite(SiteConfig site) async {
    var effectiveSite = site;
    if (_duanjuSourcesByKey.containsKey(effectiveSite.key)) {
      var suffix = 2;
      while (_duanjuSourcesByKey.containsKey('${effectiveSite.key}_$suffix') ||
          _sitesByKey.containsKey('${effectiveSite.key}_$suffix')) {
        suffix++;
      }
      effectiveSite = effectiveSite.copyWith(key: '${effectiveSite.key}_$suffix');
    }
    final updated = List<SiteConfig>.from(_sites)
      ..removeWhere((s) => s.key == effectiveSite.key);
    updated.insert(0, effectiveSite);
    _updateSites(updated);
    await storage.saveSites(_sites);
    if (_activeSiteKey.isEmpty) {
      _activeSiteKey = effectiveSite.key;
      await storage.setActiveSiteKey(_activeSiteKey);
    }
    notifyListeners();
  }

  /// Adds or replaces a single dedicated short-drama source manually.
  Future<void> addCustomDuanjuSource(SiteConfig source) async {
    final normUrl = _normalizeSourceUrl(source.apiUrl);
    final updated = List<SiteConfig>.from(_duanjuSources)
      ..removeWhere(
        (s) =>
            s.key == source.key ||
            (normUrl.isNotEmpty && _normalizeSourceUrl(s.apiUrl) == normUrl),
      );
    final occupiedKeys = <String>{
      for (final s in _sites) s.key,
      for (final s in updated) s.key,
    };
    var uniqueKey = source.key.trim().isNotEmpty
        ? source.key.trim()
        : 'duanju_${updated.length}';
    if (occupiedKeys.contains(uniqueKey)) {
      var candidate = 'duanju_$uniqueKey';
      var suffix = 2;
      while (occupiedKeys.contains(candidate)) {
        candidate = 'duanju_${uniqueKey}_$suffix';
        suffix++;
      }
      uniqueKey = candidate;
    }
    final nextOrder = updated.isEmpty
        ? 0
        : updated.map((s) => s.order).reduce((a, b) => a > b ? a : b) + 1;
    updated.add(source.copyWith(key: uniqueKey, order: nextOrder));
    _updateDuanjuSources(updated);
    await storage.saveDuanjuSources(_duanjuSources);
    notifyListeners();
  }

  Future<void> addCustomLiveSource(LiveSourceConfig source) async {
    final updated = List<LiveSourceConfig>.from(_liveSources)
      ..removeWhere((l) => l.url == source.url);
    updated.add(source);
    _updateLiveSources(updated);
    await storage.saveLiveSources(_liveSources);
    notifyListeners();
  }

  Future<void> removeSite(String siteKey) async {
    final updated = List<SiteConfig>.from(_sites)
      ..removeWhere((s) => s.key == siteKey);
    _updateSites(updated);
    await storage.saveSites(_sites);
    if (_activeSiteKey == siteKey) {
      _activeSiteKey = _sites.isNotEmpty ? _sites.first.key : '';
      await storage.setActiveSiteKey(_activeSiteKey);
      _homeData = _activeSiteKey.isNotEmpty
          ? (await storage.readHomeSnapshot(_activeSiteKey) ??
              const HomePageData())
          : const HomePageData();
    }
    notifyListeners();
  }

  Future<void> removeDuanjuSource(String siteKey) async {
    final updated = List<SiteConfig>.from(_duanjuSources)
      ..removeWhere((s) => s.key == siteKey);
    _updateDuanjuSources(updated);
    await storage.saveDuanjuSources(_duanjuSources);
    notifyListeners();
  }

  /// Moves a site from regular VOD [sites] into dedicated [duanjuSources].
  Future<bool> moveSiteToDuanju(String siteKey) async {
    final target = _sitesByKey[siteKey];
    if (target == null) return false;

    final nextSites = List<SiteConfig>.from(_sites)
      ..removeWhere((s) => s.key == siteKey);
    _updateSites(nextSites);
    await storage.saveSites(_sites);

    if (_activeSiteKey == siteKey) {
      _activeSiteKey = _sites.isNotEmpty
          ? _sites.first.key
          : DoubanDiscoveryEngine.siteKey;
      await storage.setActiveSiteKey(_activeSiteKey);
      _homeData = await storage.readHomeSnapshot(_activeSiteKey) ??
          const HomePageData();
    }

    final normUrl = _normalizeSourceUrl(target.apiUrl);
    final nextDuanju = List<SiteConfig>.from(_duanjuSources)
      ..removeWhere(
        (s) =>
            s.key == target.key ||
            (normUrl.isNotEmpty && _normalizeSourceUrl(s.apiUrl) == normUrl),
      );
    final nextOrder = nextDuanju.isEmpty
        ? 0
        : nextDuanju.map((s) => s.order).reduce((a, b) => a > b ? a : b) + 1;
    nextDuanju.add(target.copyWith(order: nextOrder));
    _updateDuanjuSources(nextDuanju);
    await storage.saveDuanjuSources(_duanjuSources);
    notifyListeners();
    return true;
  }

  /// Moves a dedicated short-drama source from [duanjuSources] back to [sites].
  Future<bool> moveDuanjuToSite(String siteKey) async {
    final target = _duanjuSourcesByKey[siteKey];
    if (target == null) return false;

    final nextDuanju = List<SiteConfig>.from(_duanjuSources)
      ..removeWhere((s) => s.key == siteKey);
    _updateDuanjuSources(nextDuanju);
    await storage.saveDuanjuSources(_duanjuSources);

    final normUrl = _normalizeSourceUrl(target.apiUrl);
    final nextSites = List<SiteConfig>.from(_sites)
      ..removeWhere(
        (s) =>
            s.key == target.key ||
            (normUrl.isNotEmpty && _normalizeSourceUrl(s.apiUrl) == normUrl),
      );
    final nextOrder = nextSites.isEmpty
        ? 0
        : nextSites.map((s) => s.order).reduce((a, b) => a > b ? a : b) + 1;
    nextSites.add(target.copyWith(order: nextOrder));
    _updateSites(_sortSitesByOrder(nextSites));
    await storage.saveSites(_sites);
    notifyListeners();
    return true;
  }

  Future<void> removeLiveSource(String url) async {
    final updated = List<LiveSourceConfig>.from(_liveSources)
      ..removeWhere((l) => l.url == url);
    _updateLiveSources(updated);
    await storage.saveLiveSources(_liveSources);
    notifyListeners();
  }

  /// Suggests Chinese movie/TV titles for Pinyin-initial queries (e.g. `QYN`),
  /// combining loaded Douban/site catalogs, history, favorites, and live
  /// public suggest endpoints.
  Future<List<String>> suggestTitles(String query, {int limit = 8}) async {
    final candidates = <String>[
      for (final item in _homeData.items) item.title,
    ];
    if (storage.isInitialized) {
      for (final item in storage.getWatchHistory()) {
        candidates.add(item.title);
      }
      for (final item in storage.getFavorites()) {
        candidates.add(item.title);
      }
      candidates.addAll(storage.getSearchHistory());
      final doubanSnap =
          await storage.readHomeSnapshot(DoubanDiscoveryEngine.siteKey);
      if (doubanSnap != null) {
        for (final item in doubanSnap.items) {
          candidates.add(item.title);
        }
      }
    }
    return _pinyinSuggest.suggest(
      query,
      localTitles: candidates,
      limit: limit,
    );
  }

  /// Convenience alias for [aggregateSearch].
  Stream<SearchChunk> searchStream(
    String keyword, {
    int concurrency = 4,
    List<SiteConfig>? sitesOverride,
  }) =>
      aggregateSearch(
        keyword,
        concurrency: concurrency,
        sitesOverride: sitesOverride,
      );

  Future<void> setThemeMode(KineoThemeMode mode) async {
    if (_themeMode == mode &&
        (!storage.isInitialized || storage.themeMode == mode)) {
      return;
    }
    _themeMode = mode;
    if (storage.isInitialized) {
      await storage.setThemeMode(mode);
    }
    notifyListeners();
  }

  Future<void> toggleDarkLight({required bool isCurrentlyDark}) {
    return setThemeMode(
      isCurrentlyDark ? KineoThemeMode.light : KineoThemeMode.dark,
    );
  }

  /// Notifies listeners (HomePage "继续观看" & LibraryPage "观影历史") when
  /// watch history is updated, consolidated, or cleared.
  void notifyWatchHistoryChanged() {
    notifyListeners();
  }

  static bool _isGenericCloudTitle(String title) {
    final t = title.trim();
    if (t.isEmpty || t.contains('://')) return true;
    return _genericCloudTitleRe.hasMatch(t);
  }

  static void _addBoundedSetEntry(Set<String> set, String entry) {
    if (set.contains(entry)) return;
    while (set.length >= _maxPosterBackfillTrackingEntries) {
      set.remove(set.first);
    }
    set.add(entry);
  }

  /// Marks [badUrl] as broken for a history/favorite card and immediately
  /// attempts to replace it with a scraped Douban/TMDB cover poster.
  Future<void> reportBrokenHistoryPoster(String vodKey, String badUrl) async {
    final trimmed = badUrl.trim();
    if (trimmed.isNotEmpty) {
      _addBoundedSetEntry(_brokenHistoryPosterUrls, trimmed);
    }
    _historyPosterBackfillAttempted
        .removeWhere((sig) => sig.startsWith('$vodKey::'));
    await backfillMissingHistoryPosters();
  }

  /// Lazily scrapes and persists cover posters (via [MediaMetaService]) for any
  /// watch history or favorite items whose `posterUrl` is empty, a lazy-load
  /// placeholder, or failed to load at runtime (common for PanSou / cloud-drive
  /// items). Deduplicated and bounded so it never hammers remote metadata APIs.
  Future<void> backfillMissingHistoryPosters({int maxItems = 12}) async {
    if (!storage.isInitialized) return;
    final canScrape =
        storage.doubanScrapeEnabled || storage.tmdbToken.trim().isNotEmpty;
    if (!canScrape) return;

    final jobs = <({
      bool isHistory,
      String vodKey,
      String title,
      String year,
      String currentPoster,
      bool forceReplace,
    })>[];

    bool needsCover(String rawUrl) {
      final sanitized = PosterUrlSanitizer.sanitize(rawUrl);
      if (sanitized.isEmpty) return true;
      return _brokenHistoryPosterUrls.contains(sanitized) ||
          _brokenHistoryPosterUrls.contains(rawUrl.trim());
    }

    for (final h in storage.getWatchHistory()) {
      if (jobs.length >= maxItems) break;
      if (!needsCover(h.posterUrl)) continue;
      final cleanTitle = TitleCleaner.cleanTitle(h.title);
      if (_isGenericCloudTitle(cleanTitle)) continue;
      final sig = '${h.vodKey}::${h.posterUrl.trim()}';
      if (_historyPosterBackfillAttempted.contains(sig) ||
          _historyPosterBackfillInFlight.contains(sig)) {
        continue;
      }
      jobs.add((
        isHistory: true,
        vodKey: h.vodKey,
        title: cleanTitle,
        year: h.year,
        currentPoster: h.posterUrl.trim(),
        forceReplace: h.posterUrl.trim().isNotEmpty,
      ));
    }

    for (final f in storage.getFavorites()) {
      if (jobs.length >= maxItems) break;
      if (!needsCover(f.posterUrl)) continue;
      final cleanTitle = TitleCleaner.cleanTitle(f.title);
      if (_isGenericCloudTitle(cleanTitle)) continue;
      final sig = 'fav::${f.vodKey}::${f.posterUrl.trim()}';
      if (_historyPosterBackfillAttempted.contains(sig) ||
          _historyPosterBackfillInFlight.contains(sig)) {
        continue;
      }
      jobs.add((
        isHistory: false,
        vodKey: f.vodKey,
        title: cleanTitle,
        year: f.year,
        currentPoster: f.posterUrl.trim(),
        forceReplace: f.posterUrl.trim().isNotEmpty,
      ));
    }

    if (jobs.isEmpty) return;

    var nextIdx = 0;
    const concurrency = 2;
    final workerCount = jobs.length < concurrency ? jobs.length : concurrency;
    var anyUpdated = false;

    Future<void> worker() async {
      while (true) {
        if (nextIdx >= jobs.length) return;
        final job = jobs[nextIdx++];
        final sig = job.isHistory
            ? '${job.vodKey}::${job.currentPoster}'
            : 'fav::${job.vodKey}::${job.currentPoster}';
        if (!_historyPosterBackfillInFlight.add(sig)) continue;
        try {
          final meta = await _mediaMetaService.fetchMeta(
            job.title,
            rawYear: job.year,
          );
          final scrapedPoster = PosterUrlSanitizer.sanitize(
            meta?.posterUrl ?? '',
          );
          if (scrapedPoster.isNotEmpty &&
              !_brokenHistoryPosterUrls.contains(scrapedPoster)) {
            final changed = job.isHistory
                ? await storage.patchWatchHistoryMetadata(
                    vodKey: job.vodKey,
                    posterUrl: scrapedPoster,
                    year: meta?.year,
                    tmdbId: meta?.tmdbId?.toString(),
                    mediaType: meta?.mediaType,
                    forceReplacePoster: job.forceReplace,
                  )
                : await storage.patchFavoritePoster(
                    vodKey: job.vodKey,
                    posterUrl: scrapedPoster,
                    forceReplace: job.forceReplace,
                  );
            if (changed) anyUpdated = true;
          }
        } catch (_) {
          // Best-effort cover backfill; ignore transient scrape failures.
        } finally {
          _historyPosterBackfillInFlight.remove(sig);
          _addBoundedSetEntry(_historyPosterBackfillAttempted, sig);
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    if (anyUpdated) {
      notifyWatchHistoryChanged();
    }
  }

  Future<void> setActiveSite(String siteKey, {bool refreshHome = true}) async {
    if (siteKey == _activeSiteKey && !_homeData.isEmpty && !refreshHome) return;
    _activeSiteKey = siteKey;
    await storage.setActiveSiteKey(siteKey);

    final cached = await storage.readHomeSnapshot(siteKey);
    _homeData = cached ?? const HomePageData();
    _homeError = '';
    notifyListeners();

    if (refreshHome) {
      await loadHome(forceRefresh: true);
    }
  }

  /// Stale-While-Revalidate home loader: immediately surfaces cached snapshot,
  /// then asynchronously fetches fresh catalog data and updates the snapshot.
  Future<HomePageData> loadHome({bool forceRefresh = false}) async {
    final site = activeSite;
    if (site == null) {
      _homeData = const HomePageData();
      _homeError = '';
      notifyListeners();
      return _homeData;
    }

    if (!forceRefresh && _homeData.isEmpty) {
      final cached = await storage.readHomeSnapshot(site.key);
      if (cached != null && !cached.isEmpty) {
        _homeData = cached;
        notifyListeners();
      }
    }

    _isLoadingHome = true;
    _homeError = '';
    notifyListeners();

    try {
      final HomePageData fresh;
      if (DoubanDiscoveryEngine.isDoubanSiteKey(site.key)) {
        fresh = await _doubanDiscovery.fetchHome();
      } else if (site.type == SiteType.panHtml) {
        fresh = await _panSiteEngine.fetchHome(site);
      } else {
        fresh = await _cmsEngine.fetchHome(site);
      }
      if (!fresh.isEmpty) {
        _homeData = fresh;
        await storage.writeHomeSnapshot(site.key, fresh);
      }
      return _homeData;
    } catch (e) {
      _homeError = '加载站源「${site.name}」首页失败: $e';
      return _homeData;
    } finally {
      _isLoadingHome = false;
      notifyListeners();
    }
  }

  Future<List<BrowseFilterGroup>> loadCategoryFilters(
    VodCategory category, {
    SiteConfig? siteOverride,
  }) async {
    final site = siteOverride ?? activeSite;
    if (site == null) return BrowseFilterSelection.defaultGroups;
    if (site.type == SiteType.panHtml &&
        !DoubanDiscoveryEngine.isDoubanSiteKey(site.key)) {
      return _panSiteEngine.fetchCategoryFilters(
        site,
        category.typeId,
        showUrl: category.showUrl,
      );
    }
    return BrowseFilterSelection.defaultGroups;
  }

  Future<List<VodItem>> loadCategory(
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
    SiteConfig? siteOverride,
  }) async {
    final site = siteOverride ?? activeSite;
    if (site == null) return const [];
    if (DoubanDiscoveryEngine.isDoubanSiteKey(site.key)) {
      return _doubanDiscovery.fetchCategory(
        typeId,
        page: page,
        filters: filters,
      );
    }
    if (site.type == SiteType.panHtml) {
      return _panSiteEngine.fetchCategory(
        site,
        typeId,
        page: page,
        filters: filters,
      );
    }
    return _cmsEngine.fetchCategory(
      site,
      typeId,
      page: page,
      filters: filters,
    );
  }

  /// Fetches complete detail info for [item]. When [expandPanShares] is true,
  /// any unexpanded Quark / UC share link episode is automatically expanded
  /// into its full sorted episode list.
  Future<VodItem> loadDetail(
    VodItem item, {
    bool expandPanShares = true,
  }) async {
    final site = _findSiteByKey(item.siteKey);
    VodItem detailed = item;
    if (site != null) {
      final fetched = site.type == SiteType.panHtml
          ? await _panSiteEngine.fetchDetail(site, item.id)
          : await _cmsEngine.fetchDetail(site, item.id);
      if (fetched != null) {
        detailed = fetched.copyWith(
          posterUrl:
              fetched.posterUrl.isNotEmpty ? fetched.posterUrl : item.posterUrl,
          remarks: fetched.remarks.isNotEmpty ? fetched.remarks : item.remarks,
        );
      }
    }

    if (!expandPanShares || detailed.playSources.isEmpty) {
      return detailed;
    }

    final expandedSources = <PlaySource>[];
    final usedSourceNames = <String>{};
    void addUniqueSource(PlaySource src) {
      var name = src.name.trim().isNotEmpty ? src.name.trim() : '播放线路';
      if (!usedSourceNames.add(name)) {
        var suffix = 2;
        while (!usedSourceNames.add('$name #$suffix')) {
          suffix++;
        }
        name = '$name #$suffix';
      }
      expandedSources.add(src.copyWith(name: name));
    }

    for (final source in detailed.playSources) {
      final hasUnexpandedPan =
          source.episodes.any((ep) => ep.isPanLink && !ep.isExpandedPanFile);
      final hasExpandedPan =
          source.episodes.any((ep) => ep.isExpandedPanFile);

      if (!hasUnexpandedPan && !hasExpandedPan) {
        addUniqueSource(source);
        continue;
      }

      if (!hasUnexpandedPan && hasExpandedPan) {
        final grouped = PanResolver.groupEpisodesByVersion(
          source.episodes,
          baseSourceName: source.name,
        );
        for (final g in grouped) {
          addUniqueSource(g);
        }
        continue;
      }

      final unexpandedCount = source.episodes
          .where((ep) => ep.isPanLink && !ep.isExpandedPanFile)
          .length;
      final remainingEpisodes = <PlayEpisode>[];
      final splitSources = <PlaySource>[];

      for (final ep in source.episodes) {
        if (ep.isPanLink && !ep.isExpandedPanFile) {
          try {
            final children = await _panResolver.expandShareEpisodes(ep);
            final grouped = PanResolver.groupEpisodesByVersion(
              children,
              baseSourceName: source.name,
              fallbackVersionLabel: unexpandedCount > 1 ? ep.name : '',
            );
            if (grouped.length > 1 ||
                (unexpandedCount > 1 &&
                    grouped.length == 1 &&
                    grouped.first.episodes.length > 1)) {
              splitSources.addAll(grouped);
            } else if (grouped.isNotEmpty) {
              remainingEpisodes.addAll(grouped.first.episodes);
            }
          } catch (_) {
            // Keep unexpanded share link so user still sees it and gets a clear message on play.
            remainingEpisodes.add(ep);
          }
        } else {
          remainingEpisodes.add(ep);
        }
      }

      if (remainingEpisodes.isNotEmpty) {
        final groupedRemaining = remainingEpisodes.any((e) => e.isExpandedPanFile)
            ? PanResolver.groupEpisodesByVersion(
                remainingEpisodes,
                baseSourceName: source.name,
              )
            : [source.copyWith(episodes: remainingEpisodes)];
        splitSources.addAll(groupedRemaining);
      }

      if (splitSources.isEmpty) {
        addUniqueSource(source);
      } else {
        for (final s in splitSources) {
          addUniqueSource(s);
        }
      }
    }

    return detailed.copyWith(playSources: expandedSources);
  }

  Future<PlayableStream> resolveEpisodeStream(PlayEpisode episode) {
    return _panResolver.resolvePlayableStream(episode);
  }

  Future<List<LiveGroup>> loadLivePlaylist(LiveSourceConfig source) {
    return _liveEngine.fetchFromUrl(source.url);
  }

  Future<LivePlaylistData> loadLivePlaylistWithMeta(LiveSourceConfig source) {
    return _liveEngine.fetchWithMeta(source.url);
  }

  /// Concurrent multi-site real-time aggregate search.
  /// Pan / Wogg cloud-drive sites are ALWAYS scheduled first and marked with
  /// `isPanSite: true` so the UI keeps them pinned at the top of search results.
  Stream<SearchChunk> aggregateSearch(
    String keyword, {
    int concurrency = 4,
    List<SiteConfig>? sitesOverride,
  }) {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return const Stream<SearchChunk>.empty();
    }

    final preferPanFirst = hasCloudDriveBound;
    final candidates = _sortSitesForSearch(
      (sitesOverride ?? _sites)
          .where(
            (s) =>
                s.enabled &&
                s.searchable &&
                !DoubanDiscoveryEngine.isDoubanSiteKey(s.key),
          )
          .toList(),
      panFirst: preferPanFirst,
    );

    if (candidates.isEmpty) {
      return const Stream<SearchChunk>.empty();
    }

    final controller = StreamController<SearchChunk>();
    final cancelToken = CancelToken();
    var cancelled = false;
    controller.onCancel = () {
      cancelled = true;
      if (!cancelToken.isCancelled) {
        cancelToken.cancel('search_cancelled');
      }
    };

    () async {
      // Smart search priority:
      // - Top-priority pan directory sites (e.g. wogg/玩偶) ALWAYS run at t=0
      //   regardless of whether cloud-drive Cookie is bound.
      // - Bound Quark/UC -> remaining 4K cloud-drive sites before CMS
      // - Unbound -> instant-play CMS sites alongside wogg, then remaining pan
      final woggSites = candidates
          .where((s) => isWoggPrioritySite(siteName: s.name, siteKey: s.key))
          .toList();
      final otherPanSites = candidates
          .where(
            (s) =>
                isPanPrioritySite(s) &&
                !isWoggPrioritySite(siteName: s.name, siteKey: s.key),
          )
          .toList();
      final normalSites = candidates.where((s) => !isPanPrioritySite(s)).toList();

      final sharedPostersByTitle = <String, String>{};

      Future<void> runBatch(
        List<SiteConfig> batch,
        bool isPan, {
        int? batchConcurrency,
      }) async {
        if (batch.isEmpty || cancelled) return;
        final cap = (batchConcurrency ?? concurrency).clamp(1, 6);
        var nextIndex = 0;
        final workerCount = cap < batch.length ? cap : batch.length;

        Future<void> worker() async {
          while (!cancelled) {
            if (nextIndex >= batch.length) return;
            final site = batch[nextIndex++];
            try {
              final rawItems = await (site.type == SiteType.panHtml
                      ? _panSiteEngine.searchCancelable(
                          site,
                          kw,
                          cancelToken: cancelToken,
                        )
                      : _cmsEngine.searchCancelable(
                          site,
                          kw,
                          cancelToken: cancelToken,
                        ))
                  .timeout(const Duration(seconds: 10));
              final items = backfillMissingPostersInItems(
                rawItems,
                externalPosters: sharedPostersByTitle,
              );
              for (final item in items) {
                final key = posterLookupKey(item.title);
                final sanitized = PosterUrlSanitizer.sanitize(item.posterUrl);
                if (key.isEmpty || sanitized.isEmpty) continue;
                final existing = sharedPostersByTitle[key];
                if (existing == null ||
                    _posterQualityScore(sanitized) >
                        _posterQualityScore(existing)) {
                  sharedPostersByTitle[key] = sanitized;
                }
              }
              if (!cancelled && !controller.isClosed) {
                controller.add(
                  SearchChunk(
                    siteKey: site.key,
                    siteName: site.name,
                    isPanSite: isPan,
                    items: items,
                    completed: false,
                  ),
                );
              }
            } catch (e) {
              if (!cancelled && !controller.isClosed) {
                controller.add(
                  SearchChunk(
                    siteKey: site.key,
                    siteName: site.name,
                    isPanSite: isPan,
                    items: const [],
                    completed: false,
                    error: e.toString(),
                  ),
                );
              }
            }
          }
        }

        await Future.wait(List.generate(workerCount, (_) => worker()));
      }

      // Run woggSites, otherPanSites, and normalSites concurrently so slow/dead
      // pan mirrors NEVER starve fast CMS sites at "已聚合 0 条 · 0 站". The UI
      // sorts emitted chunks via sortSearchChunks() to keep 玩偶哥哥 4K pinned #1.
      await Future.wait([
        runBatch(
          woggSites,
          true,
          batchConcurrency: woggSites.length > 4 ? 4 : woggSites.length,
        ),
        runBatch(
          otherPanSites,
          true,
          batchConcurrency: preferPanFirst ? 3 : 2,
        ),
        runBatch(
          normalSites,
          false,
          batchConcurrency: concurrency.clamp(1, 6),
        ),
      ]);

      if (!cancelled && !controller.isClosed) {
        controller.add(
          const SearchChunk(
            siteKey: '',
            siteName: '',
            isPanSite: false,
            items: [],
            completed: true,
          ),
        );
        await controller.close();
      }
    }();

    return controller.stream;
  }

  /// Canonical normalized title key used to match sibling entries of the same
  /// movie/series across sites (e.g. `小城良方（臻彩）` and `小城良方` both map
  /// to `小城良方`).
  static String posterLookupKey(String rawTitle) {
    final cleaned = TitleCleaner.cleanTitle(rawTitle);
    return TitleCleaner.normalizeKey(cleaned.isNotEmpty ? cleaned : rawTitle);
  }

  static int _posterQualityScore(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('doubanio.com') || lower.contains('tmdb.org')) {
      return 3;
    }
    if (lower.contains('gimg0.baidu.com') ||
        lower.contains('gimg1.baidu.com') ||
        lower.contains('gimg2.baidu.com')) {
      return 1;
    }
    return 2;
  }

  static bool _isUsablePosterUrl(String url, Set<String> blockedUrls) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    if (blockedUrls.contains(trimmed)) return false;
    return !PosterUrlSanitizer.isPlaceholderUrl(trimmed);
  }

  /// Borrows valid posters among sibling items sharing the same cleaned title
  /// (plus optional [externalPosters], e.g. Douban fallback URLs), while
  /// replacing any empty, placeholder, or runtime-failed ([blockedUrls]) URL.
  static List<VodItem> backfillMissingPostersInItems(
    List<VodItem> items, {
    Set<String> blockedUrls = const {},
    Map<String, String> externalPosters = const {},
  }) {
    if (items.isEmpty) return items;

    final bestByKey = <String, String>{};
    void registerCandidate(String key, String rawUrl) {
      if (key.isEmpty) return;
      final url = PosterUrlSanitizer.sanitize(rawUrl);
      if (url.isEmpty || blockedUrls.contains(url)) return;
      final existing = bestByKey[key];
      if (existing == null ||
          _posterQualityScore(url) > _posterQualityScore(existing)) {
        bestByKey[key] = url;
      }
    }

    for (final entry in externalPosters.entries) {
      registerCandidate(entry.key, entry.value);
    }
    for (final item in items) {
      if (_isUsablePosterUrl(item.posterUrl, blockedUrls)) {
        registerCandidate(posterLookupKey(item.title), item.posterUrl);
      }
    }

    var changed = false;
    final out = <VodItem>[];
    for (final item in items) {
      final usable = _isUsablePosterUrl(item.posterUrl, blockedUrls);
      if (usable) {
        out.add(item);
        continue;
      }
      final key = posterLookupKey(item.title);
      final borrowed = bestByKey[key] ?? '';
      if (borrowed != item.posterUrl) {
        changed = true;
        out.add(item.copyWith(posterUrl: borrowed));
      } else {
        out.add(item);
      }
    }
    return changed ? out : items;
  }

  /// Cross-chunk sibling poster backfill for aggregated search results:
  /// whenever any card has an empty, placeholder, or runtime-broken poster URL,
  /// it inherits the best valid poster from any same-title entry across all
  /// accumulated [chunks] (or [externalPosters] from Douban fallback).
  static List<SearchChunk> backfillMissingPosters(
    List<SearchChunk> chunks, {
    Set<String> blockedUrls = const {},
    Map<String, String> externalPosters = const {},
  }) {
    if (chunks.isEmpty) return chunks;

    final bestByKey = <String, String>{};
    void registerCandidate(String key, String rawUrl) {
      if (key.isEmpty) return;
      final url = PosterUrlSanitizer.sanitize(rawUrl);
      if (url.isEmpty || blockedUrls.contains(url)) return;
      final existing = bestByKey[key];
      if (existing == null ||
          _posterQualityScore(url) > _posterQualityScore(existing)) {
        bestByKey[key] = url;
      }
    }

    for (final entry in externalPosters.entries) {
      registerCandidate(entry.key, entry.value);
    }
    for (final chunk in chunks) {
      for (final item in chunk.items) {
        if (_isUsablePosterUrl(item.posterUrl, blockedUrls)) {
          registerCandidate(posterLookupKey(item.title), item.posterUrl);
        }
      }
    }

    var anyChanged = false;
    final updatedChunks = <SearchChunk>[];
    for (final chunk in chunks) {
      var chunkChanged = false;
      final updatedItems = <VodItem>[];
      for (final item in chunk.items) {
        final usable = _isUsablePosterUrl(item.posterUrl, blockedUrls);
        if (usable) {
          updatedItems.add(item);
          continue;
        }
        final key = posterLookupKey(item.title);
        final borrowed = bestByKey[key] ?? '';
        if (borrowed != item.posterUrl) {
          chunkChanged = true;
          updatedItems.add(item.copyWith(posterUrl: borrowed));
        } else {
          updatedItems.add(item);
        }
      }
      if (chunkChanged) {
        anyChanged = true;
        updatedChunks.add(
          SearchChunk(
            siteKey: chunk.siteKey,
            siteName: chunk.siteName,
            isPanSite: chunk.isPanSite,
            items: updatedItems,
            completed: chunk.completed,
            error: chunk.error,
          ),
        );
      } else {
        updatedChunks.add(chunk);
      }
    }
    return anyChanged ? updatedChunks : chunks;
  }

  /// Deterministically sorts accumulated search chunks:
  /// - `wogg` / `玩偶` priority pan sites ALWAYS pin #1 regardless of Cookie.
  /// - When [panFirst] is true (cloud drive bound): remaining pan sites next.
  /// - When [panFirst] is false (no cloud drive bound): instant-play CMS next.
  static List<SearchChunk> sortSearchChunks(
    List<SearchChunk> chunks, {
    bool panFirst = true,
  }) {
    final copy = List<SearchChunk>.from(chunks);
    copy.sort((a, b) {
      final woggA = isWoggPrioritySite(siteName: a.siteName, siteKey: a.siteKey);
      final woggB = isWoggPrioritySite(siteName: b.siteName, siteKey: b.siteKey);
      if (woggA != woggB) {
        return woggA ? -1 : 1;
      }
      if (a.isPanSite != b.isPanSite) {
        if (panFirst) {
          return a.isPanSite ? -1 : 1;
        }
        return a.isPanSite ? 1 : -1;
      }
      return 0;
    });
    return copy;
  }

  static bool isWoggPrioritySite({
    required String siteName,
    required String siteKey,
  }) {
    final lowerName = siteName.toLowerCase();
    final lowerKey = siteKey.toLowerCase();
    return lowerName.contains('玩偶') ||
        lowerKey.contains('wogg') ||
        lowerKey.contains('wanou');
  }

  static bool isPanPrioritySite(SiteConfig site) {
    return site.type == SiteType.panHtml ||
        TitleCleaner.isPanPreferredSite(site.name, site.key);
  }

  static String _normalizeSourceUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    final uri = Uri.tryParse(s);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      final scheme = uri.scheme.toLowerCase();
      final host = uri.host.toLowerCase();
      final isDefaultPort = (scheme == 'http' && uri.port == 80) ||
          (scheme == 'https' && uri.port == 443);
      final portPart = uri.hasPort && !isDefaultPort ? ':${uri.port}' : '';
      var path = uri.path;
      while (path.endsWith('/') && path.length > 1) {
        path = path.substring(0, path.length - 1);
      }
      if (path == '/') path = '';
      final queryPart = uri.hasQuery ? '?${uri.query}' : '';
      return '$scheme://$host$portPart$path$queryPart';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s.toLowerCase();
  }

  Future<SubscriptionImportResult> _applyImportResult(
    SubscriptionImportResult result, {
    String? subscriptionUrl,
    bool replaceExisting = false,
  }) async {
    if (subscriptionUrl != null && subscriptionUrl.trim().isNotEmpty) {
      await storage.setSubscriptionUrl(subscriptionUrl.trim());
    }

    var addedSites = 0;
    var skippedDupSites = 0;
    var addedDuanju = 0;
    var skippedDupDuanju = 0;
    var addedLives = 0;
    var skippedDupLives = 0;

    if (replaceExisting) {
      if (result.sites.isNotEmpty) {
        final filtered = result.sites
            .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
            .toList();
        _updateSites(_sortSitesByOrder(filtered));
        addedSites = _sites.length;
        await storage.saveSites(_sites);
        if (_activeSiteKey.isEmpty) {
          _activeSiteKey = DoubanDiscoveryEngine.siteKey;
          await storage.setActiveSiteKey(_activeSiteKey);
        } else if (!DoubanDiscoveryEngine.isDoubanSiteKey(_activeSiteKey) &&
            !_sitesByKey.containsKey(_activeSiteKey)) {
          _activeSiteKey = DoubanDiscoveryEngine.siteKey;
          await storage.setActiveSiteKey(_activeSiteKey);
        }
      }
      if (result.duanjuSources.isNotEmpty) {
        final filtered = result.duanjuSources
            .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
            .toList();
        _updateDuanjuSources(_sortSitesByOrder(filtered));
        addedDuanju = _duanjuSources.length;
        await storage.saveDuanjuSources(_duanjuSources);
      }
      if (result.lives.isNotEmpty) {
        _updateLiveSources(result.lives);
        addedLives = _liveSources.length;
        await storage.saveLiveSources(_liveSources);
      }
    } else {
      final allOccupiedKeys = <String>{
        for (final s in _sites) s.key,
        for (final s in _duanjuSources) s.key,
      };

      if (result.sites.isNotEmpty) {
        final mergedSites = List<SiteConfig>.from(_sites);
        final existingSiteKeys = <String>{for (final s in mergedSites) s.key};
        final existingUrls = <String>{
          for (final s in mergedSites)
            if (_normalizeSourceUrl(s.apiUrl).isNotEmpty)
              _normalizeSourceUrl(s.apiUrl),
        };
        var nextOrder = mergedSites.isEmpty
            ? 0
            : mergedSites.map((s) => s.order).reduce((a, b) => a > b ? a : b) +
                1;

        for (final incoming in result.sites) {
          if (DoubanDiscoveryEngine.isDoubanSiteKey(incoming.key)) continue;
          final normUrl = _normalizeSourceUrl(incoming.apiUrl);
          final isDuplicate = normUrl.isNotEmpty
              ? existingUrls.contains(normUrl)
              : existingSiteKeys.contains(incoming.key);
          if (isDuplicate) {
            skippedDupSites++;
            continue;
          }

          var uniqueKey = incoming.key.trim().isNotEmpty
              ? incoming.key.trim()
              : 'site_$nextOrder';
          if (allOccupiedKeys.contains(uniqueKey)) {
            var suffix = 2;
            while (allOccupiedKeys.contains('${uniqueKey}_$suffix')) {
              suffix++;
            }
            uniqueKey = '${uniqueKey}_$suffix';
          }
          allOccupiedKeys.add(uniqueKey);
          existingSiteKeys.add(uniqueKey);
          if (normUrl.isNotEmpty) existingUrls.add(normUrl);
          mergedSites.add(incoming.copyWith(key: uniqueKey, order: nextOrder++));
          addedSites++;
        }

        if (addedSites > 0) {
          _updateSites(_sortSitesByOrder(mergedSites));
          await storage.saveSites(_sites);
          if (_activeSiteKey.isEmpty) {
            _activeSiteKey = DoubanDiscoveryEngine.siteKey;
            await storage.setActiveSiteKey(_activeSiteKey);
          }
        }
      }

      if (result.duanjuSources.isNotEmpty) {
        final mergedDuanju = List<SiteConfig>.from(_duanjuSources);
        final existingDuanjuKeys = <String>{for (final s in mergedDuanju) s.key};
        final existingDuanjuUrls = <String>{
          for (final s in mergedDuanju)
            if (_normalizeSourceUrl(s.apiUrl).isNotEmpty)
              _normalizeSourceUrl(s.apiUrl),
        };
        var nextOrder = mergedDuanju.isEmpty
            ? 0
            : mergedDuanju.map((s) => s.order).reduce((a, b) => a > b ? a : b) +
                1;

        for (final incoming in result.duanjuSources) {
          if (DoubanDiscoveryEngine.isDoubanSiteKey(incoming.key)) continue;
          final normUrl = _normalizeSourceUrl(incoming.apiUrl);
          final isDuplicate = normUrl.isNotEmpty
              ? existingDuanjuUrls.contains(normUrl)
              : existingDuanjuKeys.contains(incoming.key);
          if (isDuplicate) {
            skippedDupDuanju++;
            continue;
          }

          var uniqueKey = incoming.key.trim().isNotEmpty
              ? incoming.key.trim()
              : 'duanju_$nextOrder';
          if (allOccupiedKeys.contains(uniqueKey)) {
            var suffix = 2;
            while (allOccupiedKeys.contains('${uniqueKey}_$suffix')) {
              suffix++;
            }
            uniqueKey = '${uniqueKey}_$suffix';
          }
          allOccupiedKeys.add(uniqueKey);
          existingDuanjuKeys.add(uniqueKey);
          if (normUrl.isNotEmpty) existingDuanjuUrls.add(normUrl);
          mergedDuanju
              .add(incoming.copyWith(key: uniqueKey, order: nextOrder++));
          addedDuanju++;
        }

        if (addedDuanju > 0) {
          _updateDuanjuSources(_sortSitesByOrder(mergedDuanju));
          await storage.saveDuanjuSources(_duanjuSources);
        }
      }

      if (result.lives.isNotEmpty) {
        final mergedLives = List<LiveSourceConfig>.from(_liveSources);
        final existingLiveUrls = <String>{
          for (final l in mergedLives)
            if (_normalizeSourceUrl(l.url).isNotEmpty)
              _normalizeSourceUrl(l.url),
        };
        for (final live in result.lives) {
          final normUrl = _normalizeSourceUrl(live.url);
          if (normUrl.isNotEmpty && existingLiveUrls.contains(normUrl)) {
            skippedDupLives++;
            continue;
          }
          if (normUrl.isNotEmpty) existingLiveUrls.add(normUrl);
          mergedLives.add(live);
          addedLives++;
        }
        if (addedLives > 0) {
          _updateLiveSources(mergedLives);
          await storage.saveLiveSources(_liveSources);
        }
      }
    }

    notifyListeners();
    return result.copyWith(
      addedSitesCount: addedSites,
      skippedDuplicateSitesCount: skippedDupSites,
      addedDuanjuSourcesCount: addedDuanju,
      skippedDuplicateDuanjuSourcesCount: skippedDupDuanju,
      addedLivesCount: addedLives,
      skippedDuplicateLivesCount: skippedDupLives,
    );
  }

  SiteConfig? siteByKey(String key) =>
      _sitesByKey[key] ?? _duanjuSourcesByKey[key];

  SiteConfig? _findSiteByKey(String key) =>
      _sitesByKey[key] ?? _duanjuSourcesByKey[key];

  @override
  void dispose() {
    if (storage.isInitialized) {
      unawaited(storage.flush());
    }
    unawaited(_downloadManager.dispose());
    _appUpdateService.dispose();
    super.dispose();
  }

  static List<SiteConfig> _sortSitesByOrder(List<SiteConfig> list) {
    final copy = List<SiteConfig>.from(list);
    copy.sort((a, b) => a.order.compareTo(b.order));
    return copy;
  }

  static List<SiteConfig> _sortSitesForSearch(
    List<SiteConfig> list, {
    required bool panFirst,
  }) {
    final copy = List<SiteConfig>.from(list);
    copy.sort((a, b) {
      final woggA = isWoggPrioritySite(siteName: a.name, siteKey: a.key);
      final woggB = isWoggPrioritySite(siteName: b.name, siteKey: b.key);
      if (woggA != woggB) return woggA ? -1 : 1;
      final panA = isPanPrioritySite(a);
      final panB = isPanPrioritySite(b);
      if (panA != panB) {
        if (panFirst) return panA ? -1 : 1;
        return panA ? 1 : -1;
      }
      return a.order.compareTo(b.order);
    });
    return copy;
  }
}
