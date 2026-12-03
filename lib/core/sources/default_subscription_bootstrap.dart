import '../models/site_config.dart';
import 'source_manager.dart';

/// Optional compile-time default subscription URL injected via
/// `--dart-define=CUPO_DEFAULT_SUB_URL=...` for private builds.
/// Defaults to empty string so public builds stay 100% clean with zero network calls.
const String kDefaultSubUrl = String.fromEnvironment('CUPO_DEFAULT_SUB_URL');

/// Optional compile-time Base64-encoded fallback subscription JSON injected via
/// `--dart-define=CUPO_DEFAULT_SUB_B64=...` for offline-first private builds.
const String kDefaultSubB64 = String.fromEnvironment('CUPO_DEFAULT_SUB_B64');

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

  /// Applies the compile-time Base64 offline fallback on cold start, and on
  /// app upgrades (when no third-party custom subscription URL is set) merges
  /// any new or updated built-in sites/lives into local storage immediately
  /// while preserving existing custom sites and `activeSiteKey`.
  Future<bool> applyOfflineFallbackIfNeeded(SourceManager manager) async {
    final b64 = defaultSubB64.trim();
    if (b64.isEmpty) return false;

    final url = defaultSubUrl.trim();
    final currentSub = manager.storage.subscriptionUrl.trim();
    if (currentSub.isNotEmpty && currentSub != url) {
      // User explicitly switched to their own subscription URL; respect it.
      return false;
    }

    try {
      final result = manager.subscriptionLoader.parseSubscriptionText(
        b64,
        baseUrl: url.isNotEmpty ? url : null,
      );
      if (result.sites.isEmpty) return false;

      if (manager.sites.isEmpty) {
        await manager.applySubscriptionResult(
          result,
          subscriptionUrl: url.isNotEmpty ? url : null,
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
          mergedSites.add(builtin);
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

      final existingLiveUrls = {for (final l in manager.liveSources) l.url};
      final mergedLives = List<LiveSourceConfig>.from(manager.liveSources);
      var livesChanged = false;
      for (final live in result.lives) {
        if (existingLiveUrls.add(live.url)) {
          mergedLives.add(live);
          livesChanged = true;
        }
      }

      if (!changed && !livesChanged) return false;

      await manager.applyMergedBuiltinSubscription(
        sites: mergedSites,
        lives: livesChanged ? mergedLives : null,
        subscriptionUrl: url.isNotEmpty ? url : null,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _siteDiffers(SiteConfig a, SiteConfig b) {
    return a.name != b.name ||
        a.type != b.type ||
        a.apiUrl != b.apiUrl ||
        a.searchable != b.searchable ||
        a.quickSearch != b.quickSearch ||
        a.ext != b.ext ||
        a.order != b.order ||
        a.enabled != b.enabled;
  }

  /// Silently refreshes sites & live sources from [defaultSubUrl] in the
  /// background when the user has not replaced it with a custom subscription URL.
  /// Never clears local sites on network failure or empty remote results.
  Future<bool> refreshRemoteSilently(
    SourceManager manager, {
    Future<SubscriptionImportResult> Function(String url)? remoteFetcher,
  }) async {
    final url = defaultSubUrl.trim();
    if (url.isEmpty) return false;

    final currentSub = manager.storage.subscriptionUrl.trim();
    if (currentSub.isNotEmpty && currentSub != url) {
      // User explicitly switched to their own subscription URL; respect it.
      return false;
    }

    try {
      final fetcher = remoteFetcher ?? manager.subscriptionLoader.loadFromUrl;
      final result = await fetcher(url);
      if (result.sites.isEmpty) {
        return false;
      }
      await manager.applySubscriptionResult(result, subscriptionUrl: url);
      return true;
    } catch (_) {
      return false;
    }
  }
}
