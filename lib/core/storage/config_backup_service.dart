import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../cloud/baidu_drive.dart';
import '../danmaku/danmaku_models.dart';
import '../history/play_record_matcher.dart';
import '../models/playback_models.dart';
import '../models/site_config.dart';
import '../pansou/pansou_models.dart';
import '../player/m3u8_ad_filter.dart';
import '../player/player_preferences.dart';
import '../sources/douban_discovery_engine.dart';
import '../sources/source_manager.dart';
import '../sources/subscription_loader.dart';
import '../utils/json_comment_stripper.dart';
import 'storage_service.dart';

/// How an imported configuration backup should be applied onto local storage.
enum ConfigImportMode {
  /// Merge sites, live sources, filters, history, favorites, and non-empty
  /// credentials while preserving existing local entries.
  merge,

  /// Replace every section present in the backup with the imported values.
  replace;

  static ConfigImportMode parse(String? raw) {
    final lower = (raw ?? '').trim().toLowerCase();
    return switch (lower) {
      'replace' || 'overwrite' || 'override' => ConfigImportMode.replace,
      _ => ConfigImportMode.merge,
    };
  }
}

/// Options controlling what gets serialized during configuration export.
class ConfigExportOptions {
  const ConfigExportOptions({
    this.includeCredentials = true,
    this.includeUserData = true,
    this.prettyPrint = true,
  });

  final bool includeCredentials;
  final bool includeUserData;
  final bool prettyPrint;
}

/// Options controlling how a parsed [ConfigBackupBundle] is applied.
class ConfigImportOptions {
  const ConfigImportOptions({
    this.mode = ConfigImportMode.merge,
    this.importCredentials = true,
    this.importUserData = true,
    this.refreshHome = false,
  });

  final ConfigImportMode mode;
  final bool importCredentials;
  final bool importUserData;
  final bool refreshHome;
}

/// Metadata for a discovered local `kineo_config_*.json` backup file.
class LocalBackupFileInfo {
  const LocalBackupFileInfo({
    required this.path,
    required this.fileName,
    required this.sizeBytes,
    required this.modifiedAt,
  });

  final String path;
  final String fileName;
  final int sizeBytes;
  final DateTime modifiedAt;
}

/// Structured preview summary of a parsed [ConfigBackupBundle].
class ConfigBackupSummary {
  const ConfigBackupSummary({
    required this.schemaVersion,
    required this.exportedAt,
    required this.isLegacySubscriptionOnly,
    required this.includesCredentials,
    required this.includesUserData,
    required this.siteCount,
    this.duanjuCount = 0,
    required this.liveCount,
    required this.hasSubscriptionUrl,
    required this.hasDefaultEpgUrl,
    required this.hasPansou,
    required this.hasDanmaku,
    required this.danmakuFilterCount,
    required this.hasAdFilter,
    required this.hasPlayerPrefs,
    required this.hasThemeMode,
    required this.credentialCount,
    required this.watchHistoryCount,
    required this.favoritesCount,
    required this.searchHistoryCount,
    required this.danmakuMemoryCount,
    required this.warnings,
  });

  final int schemaVersion;
  final String exportedAt;
  final bool isLegacySubscriptionOnly;
  final bool includesCredentials;
  final bool includesUserData;
  final int siteCount;
  final int duanjuCount;
  final int liveCount;
  final bool hasSubscriptionUrl;
  final bool hasDefaultEpgUrl;
  final bool hasPansou;
  final bool hasDanmaku;
  final int danmakuFilterCount;
  final bool hasAdFilter;
  final bool hasPlayerPrefs;
  final bool hasThemeMode;
  final int credentialCount;
  final int watchHistoryCount;
  final int favoritesCount;
  final int searchHistoryCount;
  final int danmakuMemoryCount;
  final List<String> warnings;

  bool get hasUserDataItems =>
      watchHistoryCount > 0 ||
      favoritesCount > 0 ||
      searchHistoryCount > 0 ||
      danmakuMemoryCount > 0;

  bool get isEmpty =>
      siteCount == 0 &&
      duanjuCount == 0 &&
      liveCount == 0 &&
      !hasSubscriptionUrl &&
      !hasDefaultEpgUrl &&
      !hasPansou &&
      !hasDanmaku &&
      danmakuFilterCount == 0 &&
      !hasAdFilter &&
      !hasPlayerPrefs &&
      !hasThemeMode &&
      credentialCount == 0 &&
      !hasUserDataItems;

  String toCompactSummary() {
    final parts = <String>[];
    if (siteCount > 0) parts.add('$siteCount 个站源');
    if (duanjuCount > 0) parts.add('$duanjuCount 个短剧源');
    if (liveCount > 0) parts.add('$liveCount 个直播源');
    if (hasSubscriptionUrl) parts.add('订阅地址');
    if (hasDefaultEpgUrl) parts.add('EPG');
    if (hasPansou) parts.add('PanSou 盘搜');
    if (hasDanmaku || danmakuFilterCount > 0) {
      parts.add(
        danmakuFilterCount > 0 ? '弹幕 ($danmakuFilterCount 条屏蔽)' : '弹幕设置',
      );
    }
    if (hasAdFilter) parts.add('去广告规则');
    if (hasPlayerPrefs || hasThemeMode) parts.add('主题/播放偏好');
    if (credentialCount > 0) parts.add('$credentialCount 项凭据/密钥');
    if (watchHistoryCount > 0) parts.add('$watchHistoryCount 条观影历史');
    if (favoritesCount > 0) parts.add('$favoritesCount 条收藏');
    if (searchHistoryCount > 0) parts.add('$searchHistoryCount 条搜索记录');
    if (parts.isEmpty) return '空配置包';
    return parts.join(' · ');
  }
}

/// Parsed, strongly-typed Kineo configuration backup payload.
///
/// Any `null` field means the field/section was omitted in the backup file and
/// will be left untouched when importing.
class ConfigBackupBundle {
  const ConfigBackupBundle({
    this.schemaVersion = ConfigBackupService.currentSchemaVersion,
    this.exportedAt = '',
    this.isLegacySubscriptionOnly = false,
    this.includesCredentials = false,
    this.includesUserData = false,
    this.subscriptionUrl,
    this.activeSiteKey,
    this.sites,
    this.duanjuSources,
    this.liveSources,
    this.defaultEpgUrl,
    this.themeMode,
    this.doubanScrapeEnabled,
    this.hardwareDecode,
    this.defaultSpeed,
    this.aspectRatioMode,
    this.playerPreferences,
    this.pansouSettings,
    this.danmakuSettings,
    this.danmakuFilters,
    this.adFilterConfig,
    this.quarkCookie,
    this.ucCookie,
    this.baiduCookie,
    this.tmdbToken,
    this.watchHistory,
    this.favorites,
    this.favoriteLiveChannelIds,
    this.searchHistory,
    this.danmakuMemory,
    this.warnings = const [],
  });

  final int schemaVersion;
  final String exportedAt;
  final bool isLegacySubscriptionOnly;
  final bool includesCredentials;
  final bool includesUserData;

  final String? subscriptionUrl;
  final String? activeSiteKey;
  final List<SiteConfig>? sites;
  final List<SiteConfig>? duanjuSources;
  final List<LiveSourceConfig>? liveSources;
  final String? defaultEpgUrl;
  final KineoThemeMode? themeMode;
  final bool? doubanScrapeEnabled;
  final bool? hardwareDecode;
  final double? defaultSpeed;
  final String? aspectRatioMode;
  final PlayerPreferences? playerPreferences;
  final PansouSettings? pansouSettings;
  final DanmakuSettings? danmakuSettings;
  final List<DanmakuFilterRule>? danmakuFilters;
  final M3u8AdFilterConfig? adFilterConfig;

  final String? quarkCookie;
  final String? ucCookie;
  final String? baiduCookie;
  final String? tmdbToken;

  final List<WatchHistoryItem>? watchHistory;
  final List<FavoriteItem>? favorites;
  final List<String>? favoriteLiveChannelIds;
  final List<String>? searchHistory;
  final Map<String, DanmakuMemoryRecord>? danmakuMemory;

  final List<String> warnings;

  bool get hasCredentialsSection =>
      quarkCookie != null ||
      ucCookie != null ||
      baiduCookie != null ||
      tmdbToken != null ||
      (pansouSettings != null &&
          (pansouSettings!.username.trim().isNotEmpty ||
              pansouSettings!.password.isNotEmpty)) ||
      (danmakuSettings != null && danmakuSettings!.hasCredentials);

  bool get hasUserDataSection =>
      watchHistory != null ||
      favorites != null ||
      favoriteLiveChannelIds != null ||
      searchHistory != null ||
      danmakuMemory != null;

  int get nonEmptyCredentialCount {
    var count = 0;
    if ((quarkCookie ?? '').trim().isNotEmpty) count++;
    if ((ucCookie ?? '').trim().isNotEmpty) count++;
    if ((baiduCookie ?? '').trim().isNotEmpty) count++;
    if ((tmdbToken ?? '').trim().isNotEmpty) count++;
    if (pansouSettings != null &&
        (pansouSettings!.username.trim().isNotEmpty ||
            pansouSettings!.password.isNotEmpty)) {
      count++;
    }
    if (danmakuSettings != null && danmakuSettings!.hasCredentials) {
      count++;
    }
    return count;
  }

  ConfigBackupSummary get summary => ConfigBackupSummary(
        schemaVersion: schemaVersion,
        exportedAt: exportedAt,
        isLegacySubscriptionOnly: isLegacySubscriptionOnly,
        includesCredentials: includesCredentials || nonEmptyCredentialCount > 0,
        includesUserData: includesUserData || hasUserDataSection,
        siteCount: sites?.length ?? 0,
        duanjuCount: duanjuSources?.length ?? 0,
        liveCount: liveSources?.length ?? 0,
        hasSubscriptionUrl: (subscriptionUrl ?? '').trim().isNotEmpty,
        hasDefaultEpgUrl: (defaultEpgUrl ?? '').trim().isNotEmpty,
        hasPansou: pansouSettings != null,
        hasDanmaku: danmakuSettings != null,
        danmakuFilterCount: danmakuFilters?.length ?? 0,
        hasAdFilter: adFilterConfig != null,
        hasPlayerPrefs: hardwareDecode != null ||
            defaultSpeed != null ||
            aspectRatioMode != null ||
            doubanScrapeEnabled != null ||
            playerPreferences != null,
        hasThemeMode: themeMode != null,
        credentialCount: nonEmptyCredentialCount,
        watchHistoryCount: watchHistory?.length ?? 0,
        favoritesCount: favorites?.length ?? 0,
        searchHistoryCount: searchHistory?.length ?? 0,
        danmakuMemoryCount: danmakuMemory?.length ?? 0,
        warnings: warnings,
      );
}

/// Summary returned after applying a [ConfigBackupBundle] to [SourceManager].
class ConfigImportResult {
  const ConfigImportResult({
    required this.mode,
    required this.sitesImported,
    this.duanjuSourcesImported = 0,
    required this.liveSourcesImported,
    required this.credentialsImported,
    required this.danmakuFiltersImported,
    required this.watchHistoryImported,
    required this.favoritesImported,
    required this.searchHistoryImported,
    required this.danmakuMemoryImported,
    required this.appliedSections,
    required this.warnings,
  });

  final ConfigImportMode mode;
  final int sitesImported;
  final int duanjuSourcesImported;
  final int liveSourcesImported;
  final int credentialsImported;
  final int danmakuFiltersImported;
  final int watchHistoryImported;
  final int favoritesImported;
  final int searchHistoryImported;
  final int danmakuMemoryImported;
  final List<String> appliedSections;
  final List<String> warnings;

  String get summaryMessage {
    final modeLabel = mode == ConfigImportMode.replace ? '覆盖导入' : '合并导入';
    final parts = <String>[];
    if (sitesImported > 0) parts.add('$sitesImported 个站源');
    if (duanjuSourcesImported > 0) parts.add('$duanjuSourcesImported 个短剧源');
    if (liveSourcesImported > 0) parts.add('$liveSourcesImported 个直播源');
    if (credentialsImported > 0) parts.add('$credentialsImported 项凭据/密钥');
    if (danmakuFiltersImported > 0) {
      parts.add('$danmakuFiltersImported 条弹幕屏蔽');
    }
    if (watchHistoryImported > 0) parts.add('$watchHistoryImported 条历史');
    if (favoritesImported > 0) parts.add('$favoritesImported 条收藏');
    if (parts.isEmpty) {
      if (appliedSections.isNotEmpty) {
        return '$modeLabel完成（已同步 ${appliedSections.join('、')}）';
      }
      return '$modeLabel完成（配置无变更）';
    }
    return '$modeLabel完成：${parts.join('、')}';
  }
}

/// Unified one-click configuration export, parsing, restoration, and local
/// backup file management for Kineo across all 6 platforms.
class ConfigBackupService {
  const ConfigBackupService({
    this.backupDirectoryOverride,
  });

  static const String appName = 'Kineo';
  static const String formatId = 'kineo_config_backup';
  static const int currentSchemaVersion = 1;
  static const int maxBackupBytes = 8 * 1024 * 1024;
  static const String backupFilePrefix = 'kineo_config_';
  static const Set<String> validAspectRatios =
      PlayerPreferences.validAspectRatioModes;

  /// Optional directory override used in deterministic tests.
  final Directory? backupDirectoryOverride;

  // ---------------------------------------------------------------------------
  // Export
  // ---------------------------------------------------------------------------

  /// Serializes the current [storage] configuration into a structured Map.
  Map<String, dynamic> buildBackupMap(
    StorageService storage, {
    ConfigExportOptions options = const ConfigExportOptions(),
    DateTime? exportedAt,
  }) {
    if (!storage.isInitialized) {
      throw StateError('StorageService must be initialized before exporting.');
    }

    final sites = storage
        .getSites()
        .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
        .toList();
    final duanjuSources = storage
        .getDuanjuSources()
        .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
        .toList();
    final liveSources = storage.getLiveSources();
    final pansou = storage.getPansouSettings();
    final danmaku = storage.getDanmakuSettings();
    final danmakuFilters = storage.getDanmakuFilters();
    final adFilter = storage.getAdFilterConfig();
    final playerPrefs = storage.getPlayerPreferences();

    final exportedPlayerPrefs = options.includeUserData
        ? playerPrefs
        : playerPrefs.copyWith(favoriteLiveChannelIds: const []);

    final exportedPansou = options.includeCredentials
        ? pansou
        : pansou.copyWith(username: '', password: '');
    final exportedDanmaku = options.includeCredentials
        ? danmaku
        : danmaku.copyWith(
            bilibiliCookie: '',
            doubanCookie: '',
            dandanplayAccount: '',
            dandanplayPassword: '',
          );

    final configMap = <String, dynamic>{
      'subscriptionUrl': storage.subscriptionUrl,
      'activeSiteKey': storage.activeSiteKey,
      'sites': sites.map((s) => s.toJson()).toList(),
      'duanjuSources': duanjuSources.map((s) => s.toJson()).toList(),
      'liveSources': liveSources.map((l) => l.toJson()).toList(),
      'defaultEpgUrl': storage.defaultEpgUrl,
      'themeMode': storage.themeMode.storageKey,
      'doubanScrapeEnabled': storage.doubanScrapeEnabled,
      'hardwareDecode': storage.hardwareDecode,
      'defaultSpeed': storage.defaultSpeed,
      'aspectRatioMode': storage.aspectRatioMode,
      'playerPreferences': exportedPlayerPrefs.toJson(),
      'pansou': exportedPansou.toJson(),
      'danmaku': exportedDanmaku.toJson(),
      'danmakuFilters': danmakuFilters.map((f) => f.toJson()).toList(),
      'adFilter': adFilter.toJson(),
    };

    final payload = <String, dynamic>{
      'app': appName,
      'format': formatId,
      'schemaVersion': currentSchemaVersion,
      'exportedAt': (exportedAt ?? DateTime.now().toUtc()).toIso8601String(),
      'includesCredentials': options.includeCredentials,
      'includesUserData': options.includeUserData,
      'config': configMap,
    };

    if (options.includeCredentials) {
      payload['credentials'] = {
        'quarkCookie': storage.quarkCookie,
        'ucCookie': storage.ucCookie,
        'baiduCookie': storage.baiduCookie,
        'tmdbToken': storage.tmdbToken,
      };
    }

    if (options.includeUserData) {
      final rawHistory = storage.getRawWatchHistory();
      final favorites = storage.getFavorites();
      final searchHistory = storage.getSearchHistory();
      final danmakuMemory = storage.getAllDanmakuMemory();
      payload['userData'] = {
        'watchHistory': rawHistory.map((h) => h.toJson()).toList(),
        'favorites': favorites.map((f) => f.toJson()).toList(),
        'favoriteLiveChannelIds': playerPrefs.favoriteLiveChannelIds,
        'searchHistory': searchHistory,
        'danmakuMemory':
            danmakuMemory.map((k, v) => MapEntry(k, v.toJson())),
      };
    }

    return payload;
  }

  /// Exports the current [storage] configuration as UTF-8 JSON text.
  String exportJson(
    StorageService storage, {
    ConfigExportOptions options = const ConfigExportOptions(),
    DateTime? exportedAt,
  }) {
    final map = buildBackupMap(
      storage,
      options: options,
      exportedAt: exportedAt,
    );
    if (options.prettyPrint) {
      return const JsonEncoder.withIndent('  ').convert(map);
    }
    return jsonEncode(map);
  }

  /// Quick summary counts of the current local [storage] state for Settings UI.
  static ({
    int sites,
    int duanjuSources,
    int lives,
    int credentials,
    int danmakuFilters,
    int watchHistory,
    int favorites,
    int searchHistory,
  }) inspectCurrentStorage(StorageService storage) {
    if (!storage.isInitialized) {
      return (
        sites: 0,
        duanjuSources: 0,
        lives: 0,
        credentials: 0,
        danmakuFilters: 0,
        watchHistory: 0,
        favorites: 0,
        searchHistory: 0,
      );
    }
    var credCount = 0;
    if (storage.quarkCookie.trim().isNotEmpty) credCount++;
    if (storage.ucCookie.trim().isNotEmpty) credCount++;
    if (storage.baiduCookie.trim().isNotEmpty) credCount++;
    if (storage.tmdbToken.trim().isNotEmpty) credCount++;
    final ps = storage.getPansouSettings();
    if (ps.username.trim().isNotEmpty || ps.password.isNotEmpty) credCount++;
    final dm = storage.getDanmakuSettings();
    if (dm.hasCredentials) credCount++;

    return (
      sites: storage
          .getSites()
          .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
          .length,
      duanjuSources: storage
          .getDuanjuSources()
          .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
          .length,
      lives: storage.getLiveSources().length,
      credentials: credCount,
      danmakuFilters: storage.getDanmakuFilters().length,
      watchHistory: storage.getWatchHistory().length,
      favorites: storage.getFavorites().length,
      searchHistory: storage.getSearchHistory().length,
    );
  }

  // ---------------------------------------------------------------------------
  // Format Detection & Tolerant Parsing
  // ---------------------------------------------------------------------------

  /// Returns `true` if [rawText] decodes to a Kineo full configuration backup
  /// JSON object (as opposed to a plain TVBox / `kineo_sources.json` list).
  static bool isKineoConfigBackupText(String rawText) {
    final decoded = _tryDecodeJsonObject(rawText);
    if (decoded == null) return false;
    return _looksLikeKineoBackupMap(decoded);
  }

  static Map<String, dynamic>? _tryDecodeJsonObject(String rawText) {
    final cleaned = JsonCommentStripper.decodeSubscriptionPayload(rawText);
    if (cleaned.isEmpty || !cleaned.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(cleaned);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return null;
  }

  static bool _looksLikeKineoBackupMap(Map<String, dynamic> root) {
    final fmt = (root['format'] ?? '').toString().trim().toLowerCase();
    if (fmt == formatId || fmt == 'cupo_config_backup') {
      return true;
    }
    if (root['config'] is Map) return true;
    if (root['credentials'] is Map || root['userData'] is Map) return true;
    const kineoKeys = {
      'pansou',
      'danmaku',
      'danmakuFilters',
      'adFilter',
      'themeMode',
      'hardwareDecode',
      'defaultSpeed',
      'aspectRatioMode',
      'playerPreferences',
      'favoriteLiveChannelIds',
      'defaultEpgUrl',
      'doubanScrapeEnabled',
      'quarkCookie',
      'ucCookie',
      'baiduCookie',
      'tmdbToken',
    };
    return root.keys.any(kineoKeys.contains);
  }

  /// Parses either a Kineo full configuration backup (JSON, commented JSON, or
  /// Base64-wrapped JSON) OR a plain TVBox / `kineo_sources.json` subscription
  /// payload into a validated [ConfigBackupBundle].
  ConfigBackupBundle parseBackupText(
    String rawText, {
    SubscriptionLoader? subscriptionLoader,
  }) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('配置内容不能为空');
    }

    final decodedMap = _tryDecodeJsonObject(trimmed);
    if (decodedMap != null && _looksLikeKineoBackupMap(decodedMap)) {
      return _parseKineoBackupMap(decodedMap);
    }

    // Fallback: seamlessly support plain TVBox / kineo_sources.json files.
    final loader = subscriptionLoader ?? SubscriptionLoader();
    try {
      final sub = loader.parseSubscriptionText(trimmed);
      if (sub.sites.isNotEmpty ||
          sub.duanjuSources.isNotEmpty ||
          sub.lives.isNotEmpty) {
        final warnings = <String>[
          ...sub.warnings,
          if (sub.skippedJarCount > 0)
            '已自动跳过 ${sub.skippedJarCount} 个安卓 .jar 站源',
        ];
        return ConfigBackupBundle(
          schemaVersion: currentSchemaVersion,
          isLegacySubscriptionOnly: true,
          includesCredentials: false,
          includesUserData: false,
          sites: sub.sites.isNotEmpty ? sub.sites : null,
          duanjuSources:
              sub.duanjuSources.isNotEmpty ? sub.duanjuSources : null,
          liveSources: sub.lives.isNotEmpty ? sub.lives : null,
          warnings: warnings,
        );
      }
    } catch (_) {
      // Fall through to descriptive error below.
    }

    if (decodedMap == null) {
      throw const FormatException('无法解析配置内容：不是合法的 JSON 或 Base64 配置文本');
    }
    throw const FormatException('未识别到有效的 Kineo 配置项或站源/短剧源/直播源数据');
  }

  ConfigBackupBundle _parseKineoBackupMap(Map<String, dynamic> root) {
    final warnings = <String>[];

    final schemaVersion = root['schemaVersion'] is num
        ? (root['schemaVersion'] as num).toInt()
        : currentSchemaVersion;
    if (schemaVersion > currentSchemaVersion) {
      warnings.add(
        '该备份由更新版本导出 (schema v$schemaVersion)，已尽力兼容解析已知配置项',
      );
    }
    final exportedAt = (root['exportedAt'] ?? '').toString().trim();

    final configMap = root['config'] is Map
        ? Map<String, dynamic>.from(root['config'] as Map)
        : root;
    final credsMap = root['credentials'] is Map
        ? Map<String, dynamic>.from(root['credentials'] as Map)
        : root;
    final userDataMap = root['userData'] is Map
        ? Map<String, dynamic>.from(root['userData'] as Map)
        : root;

    final hasExplicitCredSection = root['credentials'] is Map ||
        root.containsKey('quarkCookie') ||
        root.containsKey('ucCookie') ||
        root.containsKey('baiduCookie') ||
        root.containsKey('tmdbToken');
    final hasExplicitUserSection = root['userData'] is Map ||
        root.containsKey('watchHistory') ||
        root.containsKey('favorites') ||
        root.containsKey('favoriteLiveChannelIds') ||
        root.containsKey('searchHistory') ||
        root.containsKey('danmakuMemory');

    final includesCredentials = root['includesCredentials'] is bool
        ? root['includesCredentials'] as bool
        : hasExplicitCredSection;
    final includesUserData = root['includesUserData'] is bool
        ? root['includesUserData'] as bool
        : hasExplicitUserSection;

    final subscriptionUrl = configMap.containsKey('subscriptionUrl')
        ? (configMap['subscriptionUrl'] ?? '').toString().trim()
        : null;
    final activeSiteKey = configMap.containsKey('activeSiteKey')
        ? (configMap['activeSiteKey'] ?? '').toString().trim()
        : null;
    final defaultEpgUrl = configMap.containsKey('defaultEpgUrl')
        ? (configMap['defaultEpgUrl'] ?? '').toString().trim()
        : null;

    // Sites
    List<SiteConfig>? sites;
    if (configMap['sites'] is List) {
      final parsedSites = <SiteConfig>[];
      final seenKeys = <String>{};
      var idx = 0;
      for (final raw in configMap['sites'] as List) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        final site = SiteConfig.fromJson(m);
        final apiUrl = site.apiUrl.trim();
        if (apiUrl.isEmpty) continue;
        var key = site.key.trim();
        if (key.isEmpty) key = 'imported_site_$idx';
        idx++;
        if (DoubanDiscoveryEngine.isDoubanSiteKey(key)) continue;
        if (!seenKeys.add(key)) continue;
        parsedSites.add(
          site.copyWith(
            key: key,
            name: site.name.trim().isNotEmpty ? site.name.trim() : key,
            apiUrl: apiUrl,
          ),
        );
      }
      sites = parsedSites;
    }

    // Dedicated short-drama sources
    List<SiteConfig>? duanjuSources;
    final rawDuanju = configMap.containsKey('duanjuSources')
        ? configMap['duanjuSources']
        : (configMap['duanju_sources'] ??
            configMap['duanjus'] ??
            configMap['duanju'] ??
            configMap['shortDramas'] ??
            configMap['short_dramas']);
    if (rawDuanju is List) {
      final parsedDuanju = <SiteConfig>[];
      final seenKeys = <String>{};
      var idx = 0;
      for (final raw in rawDuanju) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        final site = SiteConfig.fromJson(m);
        final apiUrl = site.apiUrl.trim();
        if (apiUrl.isEmpty) continue;
        var key = site.key.trim();
        if (key.isEmpty) key = 'imported_duanju_$idx';
        idx++;
        if (DoubanDiscoveryEngine.isDoubanSiteKey(key)) continue;
        if (!seenKeys.add(key)) continue;
        parsedDuanju.add(
          site.copyWith(
            key: key,
            name: site.name.trim().isNotEmpty ? site.name.trim() : key,
            apiUrl: apiUrl,
          ),
        );
      }
      duanjuSources = parsedDuanju;
    }

    // Live sources
    List<LiveSourceConfig>? liveSources;
    final rawLives = configMap.containsKey('liveSources')
        ? configMap['liveSources']
        : configMap['lives'];
    if (rawLives is List) {
      final parsedLives = <LiveSourceConfig>[];
      final seenUrls = <String>{};
      for (final raw in rawLives) {
        if (raw is! Map) continue;
        final live = LiveSourceConfig.fromJson(Map<String, dynamic>.from(raw));
        final url = live.url.trim();
        if (url.isEmpty || !seenUrls.add(url)) continue;
        parsedLives.add(
          live.copyWith(
            name: live.name.trim().isNotEmpty ? live.name.trim() : '自定义直播源',
            url: url,
          ),
        );
      }
      liveSources = parsedLives;
    }

    // Theme & player preferences
    KineoThemeMode? themeMode;
    if (configMap.containsKey('themeMode') && configMap['themeMode'] != null) {
      themeMode =
          KineoThemeMode.fromStorageKey(configMap['themeMode'].toString());
    }

    final doubanScrapeEnabled = configMap['doubanScrapeEnabled'] is bool
        ? configMap['doubanScrapeEnabled'] as bool
        : null;
    final hardwareDecode = configMap['hardwareDecode'] is bool
        ? configMap['hardwareDecode'] as bool
        : null;

    double? defaultSpeed;
    if (configMap['defaultSpeed'] is num) {
      defaultSpeed =
          (configMap['defaultSpeed'] as num).toDouble().clamp(0.5, 4.0);
    }

    String? aspectRatioMode;
    if (configMap['aspectRatioMode'] is String) {
      final mode = (configMap['aspectRatioMode'] as String).trim();
      aspectRatioMode = validAspectRatios.contains(mode) ? mode : 'fit';
    }

    PlayerPreferences? playerPreferences;
    if (configMap['playerPreferences'] is Map) {
      playerPreferences = PlayerPreferences.fromJson(
        Map<String, dynamic>.from(configMap['playerPreferences'] as Map),
      );
    }

    // PanSou
    PansouSettings? pansouSettings;
    if (configMap['pansou'] is Map) {
      pansouSettings = PansouSettings.fromJson(
        Map<String, dynamic>.from(configMap['pansou'] as Map),
      );
    }

    // Danmaku settings
    DanmakuSettings? danmakuSettings;
    if (configMap['danmaku'] is Map) {
      danmakuSettings = DanmakuSettings.fromJson(
        Map<String, dynamic>.from(configMap['danmaku'] as Map),
      );
    }

    // Danmaku filters (validate regex patterns cleanly)
    List<DanmakuFilterRule>? danmakuFilters;
    if (configMap['danmakuFilters'] is List) {
      final parsedFilters = <DanmakuFilterRule>[];
      var skippedRegex = 0;
      for (final raw in configMap['danmakuFilters'] as List) {
        if (raw is! Map) continue;
        final rule = DanmakuFilterRule.fromJson(Map<String, dynamic>.from(raw));
        final pat = rule.pattern.trim();
        if (pat.isEmpty) continue;
        if (rule.isRegex) {
          try {
            RegExp(pat);
          } catch (_) {
            skippedRegex++;
            continue;
          }
        }
        parsedFilters.add(rule.copyWith(pattern: pat));
      }
      if (skippedRegex > 0) {
        warnings.add('已跳过 $skippedRegex 条无效正则弹幕屏蔽规则');
      }
      danmakuFilters = parsedFilters;
    }

    // Ad filter
    M3u8AdFilterConfig? adFilterConfig;
    if (configMap['adFilter'] is Map) {
      adFilterConfig = M3u8AdFilterConfig.fromJson(
        Map<String, dynamic>.from(configMap['adFilter'] as Map),
      );
    }

    // Credentials
    String? quarkCookie;
    String? ucCookie;
    String? baiduCookie;
    String? tmdbToken;
    if (hasExplicitCredSection) {
      if (credsMap.containsKey('quarkCookie')) {
        quarkCookie = (credsMap['quarkCookie'] ?? '').toString().trim();
      }
      if (credsMap.containsKey('ucCookie')) {
        ucCookie = (credsMap['ucCookie'] ?? '').toString().trim();
      }
      if (credsMap.containsKey('baiduCookie')) {
        final rawBd = (credsMap['baiduCookie'] ?? '').toString().trim();
        baiduCookie =
            rawBd.isEmpty ? '' : BaiduDriveEngine.normalizeCookieInput(rawBd);
      }
      if (credsMap.containsKey('tmdbToken')) {
        tmdbToken = (credsMap['tmdbToken'] ?? '').toString().trim();
      }
    }

    // User data
    List<WatchHistoryItem>? watchHistory;
    List<FavoriteItem>? favorites;
    List<String>? favoriteLiveChannelIds;
    List<String>? searchHistory;
    Map<String, DanmakuMemoryRecord>? danmakuMemory;
    if (hasExplicitUserSection) {
      if (userDataMap['favoriteLiveChannelIds'] is List) {
        final seen = <String>{};
        final parsed = <String>[];
        for (final raw in userDataMap['favoriteLiveChannelIds'] as List) {
          final id = raw.toString().trim();
          if (id.isEmpty || !seen.add(id)) continue;
          parsed.add(id);
        }
        favoriteLiveChannelIds = parsed;
      }
      if (userDataMap['watchHistory'] is List) {
        final parsed = <WatchHistoryItem>[];
        for (final raw in userDataMap['watchHistory'] as List) {
          if (raw is! Map) continue;
          final item = WatchHistoryItem.fromJson(Map<String, dynamic>.from(raw));
          if (item.title.trim().isEmpty && item.vodId.trim().isEmpty) continue;
          parsed.add(item);
        }
        watchHistory = parsed;
      }

      if (userDataMap['favorites'] is List) {
        final parsed = <FavoriteItem>[];
        for (final raw in userDataMap['favorites'] as List) {
          if (raw is! Map) continue;
          final item = FavoriteItem.fromJson(Map<String, dynamic>.from(raw));
          if (item.title.trim().isEmpty && item.vodId.trim().isEmpty) continue;
          parsed.add(item);
        }
        favorites = parsed;
      }

      if (userDataMap['searchHistory'] is List) {
        final seen = <String>{};
        final parsed = <String>[];
        for (final raw in userDataMap['searchHistory'] as List) {
          final kw = raw.toString().trim();
          if (kw.isEmpty || !seen.add(kw)) continue;
          parsed.add(kw);
          if (parsed.length >= StorageService.maxSearchHistory) break;
        }
        searchHistory = parsed;
      }

      if (userDataMap['danmakuMemory'] is Map) {
        final parsed = <String, DanmakuMemoryRecord>{};
        (userDataMap['danmakuMemory'] as Map).forEach((k, v) {
          if (v is! Map) return;
          final rec = DanmakuMemoryRecord.fromJson(Map<String, dynamic>.from(v));
          final key =
              (rec.mediaKey.trim().isNotEmpty ? rec.mediaKey : k.toString())
                  .trim();
          if (key.isEmpty || rec.animeId <= 0) return;
          parsed[key] = DanmakuMemoryRecord(
            mediaKey: key,
            animeId: rec.animeId,
            animeTitle: rec.animeTitle,
            updatedAt: rec.updatedAt,
          );
        });
        danmakuMemory = parsed;
      }
    }

    final bundle = ConfigBackupBundle(
      schemaVersion: schemaVersion,
      exportedAt: exportedAt,
      isLegacySubscriptionOnly: false,
      includesCredentials: includesCredentials,
      includesUserData: includesUserData,
      subscriptionUrl: subscriptionUrl,
      activeSiteKey: activeSiteKey,
      sites: sites,
      duanjuSources: duanjuSources,
      liveSources: liveSources,
      defaultEpgUrl: defaultEpgUrl,
      themeMode: themeMode,
      doubanScrapeEnabled: doubanScrapeEnabled,
      hardwareDecode: hardwareDecode,
      defaultSpeed: defaultSpeed,
      aspectRatioMode: aspectRatioMode,
      playerPreferences: playerPreferences,
      pansouSettings: pansouSettings,
      danmakuSettings: danmakuSettings,
      danmakuFilters: danmakuFilters,
      adFilterConfig: adFilterConfig,
      quarkCookie: quarkCookie,
      ucCookie: ucCookie,
      baiduCookie: baiduCookie,
      tmdbToken: tmdbToken,
      watchHistory: watchHistory,
      favorites: favorites,
      favoriteLiveChannelIds: favoriteLiveChannelIds,
      searchHistory: searchHistory,
      danmakuMemory: danmakuMemory,
      warnings: warnings,
    );

    if (bundle.summary.isEmpty &&
        sites == null &&
        duanjuSources == null &&
        liveSources == null &&
        subscriptionUrl == null &&
        defaultEpgUrl == null) {
      throw const FormatException('配置文件中不包含可恢复的配置项');
    }

    return bundle;
  }

  // ---------------------------------------------------------------------------
  // Apply / Restore
  // ---------------------------------------------------------------------------

  /// Applies [bundle] onto [manager]'s [StorageService] and immediately
  /// synchronizes all in-memory state & caches via [SourceManager.reloadFromStorage].
  Future<ConfigImportResult> applyBackup(
    SourceManager manager,
    ConfigBackupBundle bundle, {
    ConfigImportOptions options = const ConfigImportOptions(),
  }) async {
    final storage = manager.storage;
    if (!storage.isInitialized) {
      await storage.init();
    }

    final isReplace = options.mode == ConfigImportMode.replace;
    final appliedSections = <String>[];
    var sitesImported = 0;
    var duanjuImported = 0;
    var livesImported = 0;
    var credsImported = 0;
    var filtersImported = 0;
    var historyImported = 0;
    var favsImported = 0;
    var searchImported = 0;
    var memoryImported = 0;

    // 1. Subscription URL
    if (bundle.subscriptionUrl != null) {
      final incomingUrl = bundle.subscriptionUrl!.trim();
      if (isReplace || incomingUrl.isNotEmpty) {
        await storage.setSubscriptionUrl(incomingUrl);
        appliedSections.add('订阅地址');
      }
    }

    // 2. Sites
    if (bundle.sites != null) {
      final incomingSites = bundle.sites!
          .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
          .toList();
      if (isReplace) {
        final sorted = List<SiteConfig>.from(incomingSites)
          ..sort((a, b) => a.order.compareTo(b.order));
        await storage.saveSites(sorted);
        sitesImported = sorted.length;
      } else {
        final mergedByKey = <String, SiteConfig>{
          for (final s in storage.getSites())
            if (!DoubanDiscoveryEngine.isDoubanSiteKey(s.key)) s.key: s,
        };
        for (final s in incomingSites) {
          mergedByKey[s.key] = s;
        }
        final merged = mergedByKey.values.toList()
          ..sort((a, b) => a.order.compareTo(b.order));
        await storage.saveSites(merged);
        sitesImported = incomingSites.length;
      }
      appliedSections.add('站源');
    }

    // 2.5 Dedicated short-drama sources
    if (bundle.duanjuSources != null) {
      final incomingDuanju = bundle.duanjuSources!
          .where((s) => !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
          .toList();
      if (isReplace) {
        final sorted = List<SiteConfig>.from(incomingDuanju)
          ..sort((a, b) => a.order.compareTo(b.order));
        await storage.saveDuanjuSources(sorted);
        duanjuImported = sorted.length;
      } else {
        final mergedByKey = <String, SiteConfig>{
          for (final s in storage.getDuanjuSources())
            if (!DoubanDiscoveryEngine.isDoubanSiteKey(s.key)) s.key: s,
        };
        for (final s in incomingDuanju) {
          mergedByKey[s.key] = s;
        }
        final merged = mergedByKey.values.toList()
          ..sort((a, b) => a.order.compareTo(b.order));
        await storage.saveDuanjuSources(merged);
        duanjuImported = incomingDuanju.length;
      }
      appliedSections.add('短剧源');
    }

    // 3. Active site key
    if (bundle.activeSiteKey != null) {
      final incomingActive = bundle.activeSiteKey!.trim();
      if (isReplace || incomingActive.isNotEmpty) {
        await storage.setActiveSiteKey(incomingActive);
      }
    }

    // 4. Live sources & Default EPG
    if (bundle.liveSources != null) {
      final incomingLives = bundle.liveSources!;
      if (isReplace) {
        await storage.saveLiveSources(incomingLives);
        livesImported = incomingLives.length;
      } else {
        final merged = List<LiveSourceConfig>.from(storage.getLiveSources());
        for (final live in incomingLives) {
          final existingIdx = merged.indexWhere((l) => l.url == live.url);
          if (existingIdx >= 0) {
            merged[existingIdx] = live;
          } else {
            merged.add(live);
          }
        }
        await storage.saveLiveSources(merged);
        livesImported = incomingLives.length;
      }
      appliedSections.add('直播源');
    }

    if (bundle.defaultEpgUrl != null) {
      final incomingEpg = bundle.defaultEpgUrl!.trim();
      if (isReplace || incomingEpg.isNotEmpty) {
        await storage.setDefaultEpgUrl(incomingEpg);
        appliedSections.add('EPG');
      }
    }

    // 5. Theme & Player / Scraper preferences
    if (bundle.themeMode != null) {
      await storage.setThemeMode(bundle.themeMode!);
      appliedSections.add('外观主题');
    }
    if (bundle.doubanScrapeEnabled != null) {
      await storage.setDoubanScrapeEnabled(bundle.doubanScrapeEnabled!);
    }
    if (bundle.hardwareDecode != null) {
      await storage.setHardwareDecode(bundle.hardwareDecode!);
    }
    if (bundle.defaultSpeed != null) {
      await storage.setDefaultSpeed(bundle.defaultSpeed!);
    }
    if (bundle.aspectRatioMode != null) {
      await storage.setAspectRatioMode(bundle.aspectRatioMode!);
    }
    if (bundle.playerPreferences != null) {
      final existingLiveFavs = storage.getFavoriteLiveChannelIds();
      final incomingPrefs = bundle.playerPreferences!;
      final List<String> nextLiveFavs;
      if (!options.importUserData ||
          (!bundle.includesUserData &&
              bundle.favoriteLiveChannelIds == null &&
              incomingPrefs.favoriteLiveChannelIds.isEmpty)) {
        nextLiveFavs = existingLiveFavs;
      } else if (isReplace) {
        nextLiveFavs =
            bundle.favoriteLiveChannelIds ?? incomingPrefs.favoriteLiveChannelIds;
      } else {
        nextLiveFavs = [
          ...?bundle.favoriteLiveChannelIds,
          ...incomingPrefs.favoriteLiveChannelIds,
          ...existingLiveFavs,
        ];
      }
      await storage.savePlayerPreferences(
        incomingPrefs.copyWith(favoriteLiveChannelIds: nextLiveFavs),
      );
    }
    if (bundle.doubanScrapeEnabled != null ||
        bundle.hardwareDecode != null ||
        bundle.defaultSpeed != null ||
        bundle.aspectRatioMode != null ||
        bundle.playerPreferences != null) {
      appliedSections.add('播放器/刮削偏好');
    }

    // 6. PanSou settings
    if (bundle.pansouSettings != null) {
      final existing = storage.getPansouSettings();
      var next = bundle.pansouSettings!;
      if (!options.importCredentials) {
        next = next.copyWith(
          username: existing.username,
          password: existing.password,
        );
      } else if (!isReplace &&
          !bundle.includesCredentials &&
          next.username.trim().isEmpty &&
          next.password.isEmpty) {
        next = next.copyWith(
          username: existing.username,
          password: existing.password,
        );
      } else if (options.importCredentials &&
          (next.username.trim().isNotEmpty || next.password.isNotEmpty)) {
        credsImported++;
      }
      await storage.savePansouSettings(next);
      appliedSections.add('PanSou 盘搜');
    }

    // 7. Danmaku settings & filters
    if (bundle.danmakuSettings != null) {
      final existing = storage.getDanmakuSettings();
      var next = bundle.danmakuSettings!;
      if (!options.importCredentials) {
        next = next.copyWith(
          bilibiliCookie: existing.bilibiliCookie,
          doubanCookie: existing.doubanCookie,
          dandanplayAccount: existing.dandanplayAccount,
          dandanplayPassword: existing.dandanplayPassword,
        );
      } else if (!isReplace &&
          !bundle.includesCredentials &&
          !next.hasCredentials &&
          existing.hasCredentials) {
        next = next.copyWith(
          bilibiliCookie: existing.bilibiliCookie,
          doubanCookie: existing.doubanCookie,
          dandanplayAccount: existing.dandanplayAccount,
          dandanplayPassword: existing.dandanplayPassword,
        );
      } else if (options.importCredentials && next.hasCredentials) {
        credsImported++;
      }
      await storage.saveDanmakuSettings(next);
      appliedSections.add('弹幕设置');
    }

    if (bundle.danmakuFilters != null) {
      final incomingRules = bundle.danmakuFilters!
          .map(
            (r) => (
              pattern: r.pattern,
              isRegex: r.isRegex,
              enabled: r.enabled,
              note: r.note,
            ),
          )
          .toList();
      if (isReplace && incomingRules.isEmpty) {
        await storage.clearDanmakuFilters();
        filtersImported = 0;
      } else {
        filtersImported = await storage.importDanmakuFilters(
          incomingRules,
          replace: isReplace,
        );
      }
      appliedSections.add('弹幕屏蔽规则');
    }

    // 8. M3U8 Ad Filter
    if (bundle.adFilterConfig != null) {
      await storage.saveAdFilterConfig(bundle.adFilterConfig!);
      appliedSections.add('去广告规则');
    }

    // 9. Credentials (Cloud cookies & TMDB token)
    if (options.importCredentials) {
      if (bundle.quarkCookie != null) {
        final v = bundle.quarkCookie!.trim();
        if (isReplace || v.isNotEmpty) {
          await storage.setQuarkCookie(v);
          if (v.isNotEmpty) credsImported++;
        }
      }
      if (bundle.ucCookie != null) {
        final v = bundle.ucCookie!.trim();
        if (isReplace || v.isNotEmpty) {
          await storage.setUcCookie(v);
          if (v.isNotEmpty) credsImported++;
        }
      }
      if (bundle.baiduCookie != null) {
        final v = bundle.baiduCookie!.trim();
        if (isReplace || v.isNotEmpty) {
          await storage.setBaiduCookie(v);
          if (v.isNotEmpty) credsImported++;
        }
      }
      if (bundle.tmdbToken != null) {
        final v = bundle.tmdbToken!.trim();
        if (isReplace || v.isNotEmpty) {
          await storage.setTmdbToken(v);
          if (v.isNotEmpty) credsImported++;
        }
      }
      if (credsImported > 0) {
        appliedSections.add('网盘凭据/密钥');
      }
    }

    // 10. User Data (Watch history, Favorites, Search history, Danmaku memory)
    if (options.importUserData) {
      if (bundle.watchHistory != null) {
        if (isReplace) {
          await storage.replaceWatchHistory(bundle.watchHistory!);
          historyImported = bundle.watchHistory!.length;
        } else if (bundle.watchHistory!.isNotEmpty) {
          final combined = [
            ...storage.getRawWatchHistory(),
            ...bundle.watchHistory!,
          ];
          final grouped = PlayRecordMatcher.groupWatchHistory(combined)
              .map((g) => g.record)
              .toList();
          await storage.replaceWatchHistory(grouped);
          historyImported = bundle.watchHistory!.length;
        }
        appliedSections.add('观影历史');
      }

      if (bundle.favorites != null) {
        if (isReplace) {
          await storage.replaceFavorites(bundle.favorites!);
          favsImported = bundle.favorites!.length;
        } else if (bundle.favorites!.isNotEmpty) {
          final merged = [
            ...storage.getFavorites(),
            ...bundle.favorites!,
          ];
          await storage.replaceFavorites(merged);
          favsImported = bundle.favorites!.length;
        }
        appliedSections.add('我的收藏');
      }

      if (bundle.favoriteLiveChannelIds != null) {
        if (isReplace) {
          await storage.setFavoriteLiveChannelIds(bundle.favoriteLiveChannelIds!);
        } else if (bundle.favoriteLiveChannelIds!.isNotEmpty) {
          await storage.setFavoriteLiveChannelIds([
            ...bundle.favoriteLiveChannelIds!,
            ...storage.getFavoriteLiveChannelIds(),
          ]);
        }
        appliedSections.add('直播频道收藏');
      }

      if (bundle.searchHistory != null) {
        if (isReplace) {
          await storage.replaceSearchHistory(bundle.searchHistory!);
          searchImported = bundle.searchHistory!.length;
        } else if (bundle.searchHistory!.isNotEmpty) {
          await storage.replaceSearchHistory([
            ...bundle.searchHistory!,
            ...storage.getSearchHistory(),
          ]);
          searchImported = bundle.searchHistory!.length;
        }
        appliedSections.add('搜索记录');
      }

      if (bundle.danmakuMemory != null) {
        if (isReplace) {
          await storage.replaceDanmakuMemory(bundle.danmakuMemory!);
          memoryImported = bundle.danmakuMemory!.length;
        } else if (bundle.danmakuMemory!.isNotEmpty) {
          await storage.mergeDanmakuMemory(bundle.danmakuMemory!);
          memoryImported = bundle.danmakuMemory!.length;
        }
        appliedSections.add('弹幕匹配记忆');
      }
    }

    await manager.reloadFromStorage(refreshHome: options.refreshHome);

    return ConfigImportResult(
      mode: options.mode,
      sitesImported: sitesImported,
      duanjuSourcesImported: duanjuImported,
      liveSourcesImported: livesImported,
      credentialsImported: credsImported,
      danmakuFiltersImported: filtersImported,
      watchHistoryImported: historyImported,
      favoritesImported: favsImported,
      searchHistoryImported: searchImported,
      danmakuMemoryImported: memoryImported,
      appliedSections: appliedSections,
      warnings: bundle.warnings,
    );
  }

  // ---------------------------------------------------------------------------
  // Cross-Platform Local Backup File Export & Discovery
  // ---------------------------------------------------------------------------

  static String buildBackupFileName({DateTime? now}) {
    final dt = (now ?? DateTime.now()).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '$backupFilePrefix'
        '${dt.year}${two(dt.month)}${two(dt.day)}_'
        '${two(dt.hour)}${two(dt.minute)}${two(dt.second)}.json';
  }

  /// Writes a timestamped `kineo_config_YYYYMMDD_HHmmss.json` backup file to
  /// the best writable platform directory (`Downloads` -> `Documents` ->
  /// `<AppSupport>/backups`), guaranteeing sandbox-safe success on macOS,
  /// Windows, Linux, iOS, Android, and Android TV.
  Future<File> exportToFile(
    StorageService storage, {
    ConfigExportOptions options = const ConfigExportOptions(),
    Directory? directoryOverride,
    DateTime? now,
  }) async {
    final jsonContent = exportJson(
      storage,
      options: options,
      exportedAt: now?.toUtc(),
    );
    final fileName = buildBackupFileName(now: now);

    final candidates = await _candidateDirectories(
      storage: storage,
      directoryOverride: directoryOverride ?? backupDirectoryOverride,
    );

    Object? lastError;
    for (final dir in candidates) {
      try {
        if (!dir.existsSync()) {
          dir.createSync(recursive: true);
        }
        final target = File('${dir.path}${Platform.pathSeparator}$fileName');
        final tmp = File(
          '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
        );
        try {
          await tmp.writeAsString(jsonContent, flush: true);
          if (target.existsSync()) {
            await target.delete();
          }
          await tmp.rename(target.path);
          return target;
        } catch (e) {
          if (tmp.existsSync()) {
            try {
              await tmp.delete();
            } catch (_) {}
          }
          rethrow;
        }
      } catch (e) {
        lastError = e;
      }
    }

    throw FileSystemException(
      '无法写入配置备份文件：${lastError ?? '没有可用的可写目录'}',
    );
  }

  /// Discovers local `kineo_config_*.json` backup files across known platform
  /// export directories, sorted newest-first.
  Future<List<LocalBackupFileInfo>> listLocalBackupFiles({
    StorageService? storage,
    Directory? directoryOverride,
  }) async {
    final candidates = await _candidateDirectories(
      storage: storage,
      directoryOverride: directoryOverride ?? backupDirectoryOverride,
    );
    final seenPaths = <String>{};
    final out = <LocalBackupFileInfo>[];

    for (final dir in candidates) {
      if (!dir.existsSync()) continue;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } catch (_) {
        continue;
      }
      for (final entity in entries) {
        if (entity is! File) continue;
        final name = _fileNameOf(entity.path);
        final lower = name.toLowerCase();
        if (!lower.endsWith('.json')) continue;
        if (!lower.startsWith('kineo_config') &&
            !lower.startsWith('kineo-config') &&
            !lower.startsWith('kineo_backup') &&
            !lower.startsWith('kineo-backup')) {
          continue;
        }
        final canonical = entity.absolute.path;
        if (!seenPaths.add(canonical)) continue;
        try {
          final stat = entity.statSync();
          if (stat.size <= 0 || stat.size > maxBackupBytes) continue;
          out.add(
            LocalBackupFileInfo(
              path: canonical,
              fileName: name,
              sizeBytes: stat.size,
              modifiedAt: stat.modified,
            ),
          );
        } catch (_) {}
      }
    }

    out.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return out;
  }

  /// Reads and parses a local JSON backup file at [filePath].
  Future<ConfigBackupBundle> readBackupFile(
    String filePath, {
    SubscriptionLoader? subscriptionLoader,
  }) async {
    final cleaned = _stripSurroundingQuotes(filePath.trim());
    if (cleaned.isEmpty) {
      throw const FormatException('请先输入或选择配置文件路径');
    }
    final file = File(cleaned);
    if (!file.existsSync()) {
      throw FormatException('找不到配置文件：$cleaned');
    }
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file) {
      throw FormatException('目标路径不是文件：$cleaned');
    }
    if (stat.size <= 0) {
      throw const FormatException('配置文件为空');
    }
    if (stat.size > maxBackupBytes) {
      throw const FormatException('配置文件超过 8 MB 大小限制');
    }
    final content = await file.readAsString();
    return parseBackupText(content, subscriptionLoader: subscriptionLoader);
  }

  Future<List<Directory>> _candidateDirectories({
    StorageService? storage,
    Directory? directoryOverride,
  }) async {
    if (directoryOverride != null) {
      return [directoryOverride];
    }

    final dirs = <Directory>[];
    final seen = <String>{};
    void addDir(Directory? d) {
      if (d == null) return;
      final key = d.absolute.path;
      if (seen.add(key)) dirs.add(d);
    }

    // Prefer Downloads on desktop/Android so exported files are immediately
    // visible in Finder / Explorer / File Manager.
    try {
      addDir(await getDownloadsDirectory());
    } catch (_) {}

    // Documents is writable on iOS (Files app) & macOS sandbox & Android.
    try {
      addDir(await getApplicationDocumentsDirectory());
    } catch (_) {}

    // Always include `<AppSupport>/backups` as a guaranteed writable fallback.
    try {
      final support = storage?.supportDirectory ??
          (storage != null
              ? await storage.getSupportDirectory()
              : await getApplicationSupportDirectory());
      addDir(Directory('${support.path}${Platform.pathSeparator}backups'));
    } catch (_) {}

    return dirs;
  }

  static final RegExp _pathSepRegex = RegExp(r'[/\\]');

  static String _fileNameOf(String path) {
    final sepIdx = path.lastIndexOf(_pathSepRegex);
    return sepIdx >= 0 ? path.substring(sepIdx + 1) : path;
  }

  static String _stripSurroundingQuotes(String value) {
    if (value.length >= 2) {
      final first = value[0];
      final last = value[value.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        return value.substring(1, value.length - 1).trim();
      }
    }
    return value;
  }
}
