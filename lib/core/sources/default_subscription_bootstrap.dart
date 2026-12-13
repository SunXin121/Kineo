import '../models/site_config.dart';
import 'source_manager.dart';

/// Optional compile-time default subscription URL injected via
/// `--dart-define=KINEO_DEFAULT_SUB_URL=...` for private builds.
/// Defaults to empty string so public builds stay 100% clean with zero network calls.
const String kDefaultSubUrl = String.fromEnvironment('KINEO_DEFAULT_SUB_URL');

/// Optional compile-time Base64-encoded fallback subscription JSON injected via
/// `--dart-define=KINEO_DEFAULT_SUB_B64=...` for offline-first private builds.
const String kDefaultSubB64 = String.fromEnvironment('KINEO_DEFAULT_SUB_B64');

/// Zero-hardcode compile-time default subscription bootstrapper:
/// - Does nothing when both [defaultSubUrl] and [defaultSubB64] are empty.
/// - On first cold start (when local `sites` is empty), decodes [defaultSubB64]
///   offline without network dependency and persists [defaultSubUrl] as the active
///   subscription URL.
/// - In the background, silently fetches [defaultSubUrl] ONLY when the user has
///   not switched to a different custom subscription URL; if fetching fails or
///   yields 0 valid sites, keeps existing local sites completely untouched.
class DefaultSubscriptionBootstrap {
  const DefaultSubscriptionBootstrap({
    this.defaultSubUrl = kDefaultSubUrl,
    this.defaultSubB64 = kDefaultSubB64,
  });

  final String defaultSubUrl;
  final String defaultSubB64;

  bool get isEnabled =>
      defaultSubUrl.trim().isNotEmpty || defaultSubB64.trim().isNotEmpty;

  /// Unconditionally merges built-in [defaultSubB64] sites & lives into local
  /// storage (both on cold start and on app upgrades), preserving user custom
  /// sites and `activeSiteKey`. Migrates historical official `subscriptionUrl`
  /// entries to the latest [defaultSubUrl].
  Future<bool> applyOfflineFallbackIfNeeded(SourceManager manager) async {
    final b64 = defaultSubB64.trim();
    if (b64.isEmpty) return false;

    final url = defaultSubUrl.trim();
    try {
      final result = manager.subscriptionLoader.parseSubscriptionText(
        b64,
        baseUrl: url.isNotEmpty ? url : null,
      );
      if (result.sites.isEmpty &&
          result.duanjuSources.isEmpty &&
          result.lives.isEmpty) {
        return false;
      }
      return await _mergeBuiltinSubscription(manager, result, url: url);
    } catch (_) {
      return false;
    }
  }

  static final RegExp _gistIdRegex = RegExp(r'[a-f0-9]{20,}');

  /// Returns true when [currentSub] is empty or belongs to any current
  /// official Kineo built-in subscription URL.
  static bool isOfficialBuiltinSubUrl(String currentSub, String targetUrl) {
    final cur = currentSub.trim();
    if (cur.isEmpty) return true;
    final target = targetUrl.trim();
    if (target.isNotEmpty && cur == target) return true;
    final lower = cur.toLowerCase();
    if (lower.contains('kineo_sources')) return true;
    final gistIdMatch = _gistIdRegex.firstMatch(target.toLowerCase());
    if (gistIdMatch != null && lower.contains(gistIdMatch.group(0)!)) {
      return true;
    }
    return false;
  }

  Future<bool> _mergeBuiltinSubscription(
    SourceManager manager,
    SubscriptionImportResult result, {
    required String url,
  }) async {
    final currentSub = manager.storage.subscriptionUrl.trim();
    final shouldMigrateUrl =
        url.isNotEmpty && isOfficialBuiltinSubUrl(currentSub, url) && currentSub != url;

    if (manager.sites.isEmpty &&
        manager.duanjuSources.isEmpty &&
        manager.liveSources.isEmpty) {
      await manager.applySubscriptionResult(
        result,
        subscriptionUrl: shouldMigrateUrl || currentSub.isEmpty ? url : null,
      );
      return true;
    }

    final existingByKey = <String, SiteConfig>{
      for (final s in manager.sites) s.key: s,
    };
    var changed = false;
    final mergedSites = <SiteConfig>[];
    final builtinKeys = <String>{};

    for (final builtin in result.sites) {
      builtinKeys.add(builtin.key);
      final prev = existingByKey[builtin.key];
      if (prev == null) {
        changed = true;
        final isWogg = SourceManager.isWoggPrioritySite(
          siteName: builtin.name,
          siteKey: builtin.key,
        );
        mergedSites.add(isWogg ? builtin.copyWith(enabled: true) : builtin);
      } else {
        final updated = builtin.copyWith(enabled: prev.enabled);
        if (_siteDiffers(prev, updated)) {
          changed = true;
        }
        mergedSites.add(updated);
      }
    }
    for (final prev in manager.sites) {
      if (!builtinKeys.contains(prev.key)) {
        mergedSites.add(prev);
      }
    }

    final existingDuanjuByKey = <String, SiteConfig>{
      for (final s in manager.duanjuSources) s.key: s,
    };
    var duanjuChanged = false;
    final mergedDuanju = <SiteConfig>[];
    final builtinDuanjuKeys = <String>{};
    for (final builtin in result.duanjuSources) {
      builtinDuanjuKeys.add(builtin.key);
      final prev = existingDuanjuByKey[builtin.key];
      if (prev == null) {
        duanjuChanged = true;
        mergedDuanju.add(builtin);
      } else {
        final updated = builtin.copyWith(enabled: prev.enabled);
        if (_siteDiffers(prev, updated)) {
          duanjuChanged = true;
        }
        mergedDuanju.add(updated);
      }
    }
    for (final prev in manager.duanjuSources) {
      if (!builtinDuanjuKeys.contains(prev.key)) {
        mergedDuanju.add(prev);
      }
    }

    final existingLiveUrls = {for (final l in manager.liveSources) l.url};
    final mergedLives = List<LiveSourceConfig>.from(manager.liveSources);
    var livesChanged = false;
    for (final live in result.lives) {
      if (existingLiveUrls.add(live.url)) {
        mergedLives.add(live);
        livesChanged = true;
      }
    }

    if (!changed && !duanjuChanged && !livesChanged && !shouldMigrateUrl) {
      return false;
    }

    await manager.applyMergedBuiltinSubscription(
      sites: changed ? mergedSites : const [],
      duanjuSources: duanjuChanged ? mergedDuanju : null,
      lives: livesChanged ? mergedLives : null,
      subscriptionUrl: shouldMigrateUrl ? url : null,
    );
    return true;
  }

  static bool _siteDiffers(SiteConfig a, SiteConfig b) {
    return a.name != b.name ||
        a.type != b.type ||
        a.apiUrl != b.apiUrl ||
        a.danmakuUrl != b.danmakuUrl ||
        a.searchable != b.searchable ||
        a.quickSearch != b.quickSearch ||
        a.ext != b.ext ||
        a.order != b.order ||
        a.enabled != b.enabled;
  }

  /// Silently refreshes sites & live sources from [defaultSubUrl] in the
  /// background via incremental merge when the user has not replaced it with
  /// a third-party custom subscription URL.
  Future<bool> refreshRemoteSilently(
    SourceManager manager, {
    Future<SubscriptionImportResult> Function(String url)? remoteFetcher,
  }) async {
    final url = defaultSubUrl.trim();
    if (url.isEmpty) return false;

    final currentSub = manager.storage.subscriptionUrl.trim();
    if (!isOfficialBuiltinSubUrl(currentSub, url)) {
      // User explicitly switched to a third-party custom subscription URL.
      return false;
    }

    try {
      final fetcher = remoteFetcher ?? manager.subscriptionLoader.loadFromUrl;
      final result = await fetcher(url);
      if (result.sites.isEmpty &&
          result.duanjuSources.isEmpty &&
          result.lives.isEmpty) {
        return false;
      }
      return await _mergeBuiltinSubscription(manager, result, url: url);
    } catch (_) {
      return false;
    }
  }
}
