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

  /// Applies the compile-time Base64 offline fallback when local sites are empty.
  /// Never overwrites existing sites once the user has imported or added any.
  Future<bool> applyOfflineFallbackIfNeeded(SourceManager manager) async {
    final b64 = defaultSubB64.trim();
    if (b64.isEmpty) return false;
    if (manager.sites.isNotEmpty) return false;

    final url = defaultSubUrl.trim();
    try {
      final result = manager.subscriptionLoader.parseSubscriptionText(
        b64,
        baseUrl: url.isNotEmpty ? url : null,
      );
      if (result.sites.isEmpty) return false;
      await manager.applySubscriptionResult(
        result,
        subscriptionUrl: url.isNotEmpty ? url : null,
      );
      return true;
    } catch (_) {
      return false;
    }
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
