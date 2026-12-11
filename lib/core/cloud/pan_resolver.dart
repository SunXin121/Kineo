import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';

import '../history/play_record_matcher.dart';
import '../models/playback_models.dart';
import '../models/vod_item.dart';
import '../player/m3u8_ad_filter.dart';
import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';
import 'baidu_drive.dart';
import 'cloud_subtitle_matcher.dart';
import 'local_stream_proxy.dart';
import 'quark_drive.dart';
import 'uc_drive.dart';

enum PanProvider {
  quark,
  uc,
  baidu;

  String get id => name;

  String get displayName => switch (this) {
        PanProvider.quark => '夸克网盘',
        PanProvider.uc => 'UC 网盘',
        PanProvider.baidu => '百度网盘',
      };
}

class ParsedPanLink {
  const ParsedPanLink({
    required this.provider,
    required this.pwdId,
    required this.canonicalUrl,
    this.passcode = '',
  });

  final PanProvider provider;
  final String pwdId;
  final String canonicalUrl;
  final String passcode;
}

class PanAuthRequiredException implements Exception {
  const PanAuthRequiredException({
    required this.provider,
    required this.message,
  });

  final PanProvider provider;
  final String message;

  @override
  String toString() => message;
}

class PreparedPlaybackStream {
  const PreparedPlaybackStream({
    required this.url,
    required this.headers,
    required this.qualityLabel,
    this.proxyToken,
    this.isProxied = false,
  });

  final String url;
  final Map<String, String> headers;
  final String qualityLabel;
  final String? proxyToken;
  final bool isProxied;
}

/// Unified cloud-drive share link recognizer, episode expander, and direct
/// stream resolver for Quark (`pan.quark.cn`), UC (`drive.uc.cn`), and
/// Baidu (`pan.baidu.com` / `yun.baidu.com`).
class PanResolver {
  PanResolver({
    required this.storage,
    QuarkDriveEngine? quarkDrive,
    UcDriveEngine? ucDrive,
    BaiduDriveEngine? baiduDrive,
    LocalStreamProxy? streamProxy,
  })  : quark = quarkDrive ?? QuarkDriveEngine(),
        uc = ucDrive ?? UcDriveEngine(),
        baidu = baiduDrive ?? BaiduDriveEngine(),
        streamProxy = streamProxy ?? LocalStreamProxy();

  final StorageService storage;
  final QuarkDriveEngine quark;
  final UcDriveEngine uc;
  final BaiduDriveEngine baidu;
  final LocalStreamProxy streamProxy;

  /// Remembers matched cloud subtitles discovered when an unexpanded share
  /// episode is expanded on-demand inside [resolvePlayableStream] (bounded LRU).
  static const int _maxDiscoveredSubtitleEntries = 64;
  static const int _maxExpandedShareCacheEntries = 32;
  static const int _expandedShareCacheTtlMs = 45 * 1000;

  final LinkedHashMap<String, List<CloudSubtitleRef>>
      _discoveredSubtitlesCache =
      LinkedHashMap<String, List<CloudSubtitleRef>>();
  final LinkedHashMap<String, ({List<PlayEpisode> episodes, int expiresAtMs})>
      _expandedShareCache =
      LinkedHashMap<String, ({List<PlayEpisode> episodes, int expiresAtMs})>();
  final Map<String, Future<List<PlayEpisode>>> _inFlightExpansions =
      <String, Future<List<PlayEpisode>>>{};

  static final RegExp _anyPanUrlRegex = RegExp(
    r'''(?:https?://|//|(?<![A-Za-z0-9.-]))(?:(?:pan\.quark\.cn|drive\.uc\.cn)/s/[A-Za-z0-9]+|(?:pan|yun)\.baidu\.com/(?:s/[A-Za-z0-9_-]+|share/init\?[^\s"'<>)\]\uff09,\uff0c\u4e00-\u9fff\\]*))(?:\?[^\s"'<>)\]\uff09,\uff0c\u4e00-\u9fff\\]*)?(?:#[^\s"'<>)\]\uff09,\uff0c\u4e00-\u9fff\\]*)?''',
    caseSensitive: false,
  );
  static final RegExp _nearbyPasscodeRegex = RegExp(
    r'''(?:(?:提取码|访问码|密码)\s*[:：=]?\s*|(?:pwd|code)["']?\s*[:：=]\s*["']?)([A-Za-z0-9]{4,8})''',
    caseSensitive: false,
  );
  static final RegExp _pathSplitRegex = RegExp(r'[/\\]+');
  static final RegExp _sxxExxOnlyRegex =
      RegExp(r'^(?:S\d{1,2})?E(?:P)?\d+$', caseSensitive: false);
  static final RegExp _cnEpOnlyRegex = RegExp(r'^第?\d+[集话期]?$');
  static final RegExp _pureQualityOrSeasonRegex = RegExp(
    r'^(?:4k|2k|2160p|1440p|1080p|720p|480p|hdr|hdr10\+?|sdr|dv|dovi|remux|bluray|web-?dl|高码版?|杜比视界|臻彩|蓝光|原盘|国语版?|粤语版?|双语版?|中字版?|第?[一二三四五六七八九十\d]+季|s\d{1,2}|正片|全集|合集|剧集|电影|动画|番剧|资源|视频|share|video|movies?)+$',
    caseSensitive: false,
  );
  static final RegExp _sepCollapseRegex = RegExp(r'[\s._\-+]+');
  static final RegExp _bracketedTagRegex = RegExp(r'[【\[\(（].*?[】\]\)）]');
  static final RegExp _multiSpaceRegex = RegExp(r'\s+');
  static final RegExp _genericLeafDirRegex =
      RegExp(r'^(?:正片|视频|剧集|合集|video|videos)$', caseSensitive: false);
  static final RegExp _promoBracketRegex =
      RegExp(r'[【\[](?:更多|关注|微信|资源|分享)[^】\]]*[】\]]');
  static final RegExp _siblingStripTechRegex = RegExp(
    r'(?:^|[\s._\-])(?:2160p|4k|uhd|1440p|2k|1080p|1080i|720p|480p|hdr10\+?|hdr|sdr|dv|dovi|dolby|remux|bluray|blu-ray|web-?dl|hevc|x26[45]|h\.?26[45]|10bit|60fps|高码率?|杜比视界|臻彩|蓝光|原盘|国语|粤语|双语|中字)(?:[\s._\-].*)?$',
    caseSensitive: false,
  );
  static final RegExp _trailingSmallNumRegex = RegExp(r'^(.*?)[\s._\-]+0*(\d{1,3})$');
  static final RegExp _siblingBracketRegex =
      RegExp(r'[\[\(（【][^\]\)）】]*[\]\)）】]');
  static final RegExp _res4kTokenRegex =
      RegExp(r'(?:^|[^A-Z0-9])4K(?:$|[^A-Z0-9])');
  static final RegExp _res2kTokenRegex =
      RegExp(r'(?:^|[^A-Z0-9])2K(?:$|[^A-Z0-9])');
  static final RegExp _resFhdTokenRegex =
      RegExp(r'(?:^|[^A-Z0-9])FHD(?:$|[^A-Z0-9])');
  static final RegExp _dvTokenRegex =
      RegExp(r'(?:^|[^A-Z0-9])DV(?:$|[^A-Z0-9])');
  static final RegExp _hdrTokenRegex =
      RegExp(r'(?:^|[^A-Z0-9])HDR(?:10)?(?:$|[^A-Z0-9])');
  static final RegExp _sdrTokenRegex =
      RegExp(r'(?:^|[^A-Z0-9])SDR(?:$|[^A-Z0-9])');
  static final RegExp _hqTokenRegex =
      RegExp(r'(?:^|[^A-Z0-9])HQ(?:$|[^A-Z0-9])');
  static final RegExp _videoExtStripRegex =
      RegExp(r'\.(mkv|mp4|ts|mov|avi|flv|m4v)$', caseSensitive: false);

  /// Unescapes common JSON/JS string escapes and HTML entity escapes emitted by
  /// MacCMS templates (`\/`, `\u002f`, `\u0026`, `&amp;`, etc.).
  static String normalizeEscapedUrls(String raw) {
    if (raw.isEmpty) return raw;
    final hasBackslash = raw.contains(r'\');
    final hasAmp = raw.contains('&');
    final hasPercent = raw.contains('%');
    // Zero-allocation fast-path when no escape characters exist at all!
    if (!hasBackslash && !hasAmp && !hasPercent) return raw;

    var out = raw;
    if (hasBackslash) {
      out = out
          .replaceAll(r'\/', '/')
          .replaceAll(r'\u002f', '/')
          .replaceAll(r'\u002F', '/')
          .replaceAll(r'\u0026', '&')
          .replaceAll(r'\u003f', '?')
          .replaceAll(r'\u003F', '?')
          .replaceAll(r'\u003d', '=')
          .replaceAll(r'\u003D', '=');
    }
    if (hasAmp) {
      out = out
          .replaceAll('&#x2F;', '/')
          .replaceAll('&#x2f;', '/')
          .replaceAll('&#47;', '/')
          .replaceAll('&amp;', '&');
    }
    if (hasPercent) {
      out = out
          .replaceAll('%3A', ':')
          .replaceAll('%3a', ':')
          .replaceAll('%2F', '/')
          .replaceAll('%2f', '/')
          .replaceAll('%3F', '?')
          .replaceAll('%3f', '?')
          .replaceAll('%3D', '=')
          .replaceAll('%3d', '=')
          .replaceAll('%26', '&');
    }
    return out;
  }

  static PanProvider? detectProvider(String url) {
    final lower = normalizeEscapedUrls(url).toLowerCase();
    if (lower.contains('pan.quark.cn/s/')) return PanProvider.quark;
    if (lower.contains('drive.uc.cn/s/')) return PanProvider.uc;
    if (lower.contains('pan.baidu.com/s/') ||
        lower.contains('yun.baidu.com/s/') ||
        lower.contains('pan.baidu.com/share/init') ||
        lower.contains('yun.baidu.com/share/init')) {
      return PanProvider.baidu;
    }
    return null;
  }

  static bool isPanUrl(String url) => detectProvider(url) != null;

  static ParsedPanLink? parsePanUrl(String url, {String fallbackPasscode = ''}) {
    var normalized = normalizeEscapedUrls(url).trim();
    if (normalized.startsWith('//')) {
      normalized = 'https:$normalized';
    } else if (!normalized.startsWith('http://') &&
        !normalized.startsWith('https://')) {
      normalized = 'https://$normalized';
    }

    final quarkParsed = QuarkDriveEngine.parseShareUrl(normalized);
    if (quarkParsed != null) {
      final pwd = quarkParsed.passcode.isNotEmpty
          ? quarkParsed.passcode
          : fallbackPasscode;
      return ParsedPanLink(
        provider: PanProvider.quark,
        pwdId: quarkParsed.pwdId,
        canonicalUrl: 'https://pan.quark.cn/s/${quarkParsed.pwdId}',
        passcode: pwd,
      );
    }

    final ucParsed = UcDriveEngine.parseShareUrl(normalized);
    if (ucParsed != null) {
      final pwd =
          ucParsed.passcode.isNotEmpty ? ucParsed.passcode : fallbackPasscode;
      return ParsedPanLink(
        provider: PanProvider.uc,
        pwdId: ucParsed.pwdId,
        canonicalUrl: 'https://drive.uc.cn/s/${ucParsed.pwdId}',
        passcode: pwd,
      );
    }

    final baiduParsed = BaiduDriveEngine.parseShareUrl(normalized);
    if (baiduParsed != null) {
      final pwd = baiduParsed.passcode.isNotEmpty
          ? baiduParsed.passcode
          : fallbackPasscode;
      return ParsedPanLink(
        provider: PanProvider.baidu,
        pwdId: baiduParsed.surl,
        canonicalUrl: 'https://pan.baidu.com/s/${baiduParsed.surl}',
        passcode: pwd,
      );
    }
    return null;
  }

  /// Extracts all Quark/UC/Baidu share links along with nearby passcodes from
  /// raw HTML/text/JS snippets (deduplicated by `provider + pwdId`, merging passcodes).
  static List<ParsedPanLink> extractPanLinksFromText(String text) {
    final normalizedText = normalizeEscapedUrls(text);
    final results = <ParsedPanLink>[];
    final indexByKey = <String, int>{};

    for (final match in _anyPanUrlRegex.allMatches(normalizedText)) {
      final rawUrl = match.group(0) ?? '';
      var parsed = parsePanUrl(rawUrl);
      if (parsed == null) continue;

      if (parsed.passcode.isEmpty) {
        final windowStart = match.end;
        final windowEnd = (match.end + 100) > normalizedText.length
            ? normalizedText.length
            : (match.end + 100);
        final trailing = normalizedText.substring(windowStart, windowEnd);
        final pwdMatch = _nearbyPasscodeRegex.firstMatch(trailing);
        if (pwdMatch != null) {
          parsed = ParsedPanLink(
            provider: parsed.provider,
            pwdId: parsed.pwdId,
            canonicalUrl: parsed.canonicalUrl,
            passcode: pwdMatch.group(1) ?? '',
          );
        }
      }

      final key = '${parsed.provider.id}:${parsed.pwdId}';
      final existingIdx = indexByKey[key];
      if (existingIdx == null) {
        indexByKey[key] = results.length;
        results.add(parsed);
      } else if (results[existingIdx].passcode.isEmpty &&
          parsed.passcode.isNotEmpty) {
        results[existingIdx] = ParsedPanLink(
          provider: parsed.provider,
          pwdId: parsed.pwdId,
          canonicalUrl: parsed.canonicalUrl,
          passcode: parsed.passcode,
        );
      }
    }
    return results;
  }

  /// Sorts a list of [PlayEpisode]s using natural numeric episode order.
  static List<PlayEpisode> sortEpisodesNaturally(List<PlayEpisode> episodes) {
    final sorted = List<PlayEpisode>.from(episodes);
    sorted.sort((a, b) => TitleCleaner.naturalEpisodeCompare(a.name, b.name));
    return sorted;
  }

  /// Expands a single cloud-drive share link episode into its full episode list
  /// by recursively enumerating video files and associating any external
  /// subtitle files discovered in the share.
  ///
  /// Uses short-TTL bounded caching + in-flight request coalescing so simultaneous
  /// or back-to-back share expansions (DetailPage -> PlayerPage / subtitle lookup)
  /// never re-fetch the entire share folder tree.
  Future<List<PlayEpisode>> expandShareEpisodes(
    PlayEpisode shareEpisode,
  ) async {
    final parsed = parsePanUrl(
      shareEpisode.url,
      fallbackPasscode: shareEpisode.passcode,
    );
    if (parsed == null) return [shareEpisode];

    final activeCookie = switch (parsed.provider) {
      PanProvider.quark => storage.quarkCookie,
      PanProvider.uc => storage.ucCookie,
      PanProvider.baidu => storage.baiduCookie,
    };
    final cacheKey =
        '${parsed.provider.id}|${parsed.pwdId}|${parsed.passcode.trim()}|${activeCookie.trim().hashCode}';

    final hit = _expandedShareCache.remove(cacheKey);
    if (hit != null &&
        hit.expiresAtMs > DateTime.now().millisecondsSinceEpoch) {
      _expandedShareCache[cacheKey] = hit;
      return List<PlayEpisode>.of(hit.episodes);
    }

    final inflight = _inFlightExpansions[cacheKey];
    if (inflight != null) {
      final shared = await inflight;
      return List<PlayEpisode>.of(shared);
    }

    final future = _doExpandShareEpisodes(shareEpisode, parsed);
    _inFlightExpansions[cacheKey] = future;
    try {
      final expanded = await future;
      if (expanded.isNotEmpty && expanded.first.isExpandedPanFile) {
        if (_expandedShareCache.length >= _maxExpandedShareCacheEntries) {
          _expandedShareCache.remove(_expandedShareCache.keys.first);
        }
        _expandedShareCache[cacheKey] = (
          episodes: List<PlayEpisode>.unmodifiable(expanded),
          expiresAtMs:
              DateTime.now().millisecondsSinceEpoch + _expandedShareCacheTtlMs,
        );
      }
      return expanded;
    } finally {
      _inFlightExpansions.remove(cacheKey);
    }
  }

  Future<List<PlayEpisode>> _doExpandShareEpisodes(
    PlayEpisode shareEpisode,
    ParsedPanLink parsed,
  ) async {
    if (parsed.provider == PanProvider.baidu) {
      final res = await baidu.listShareVideos(
        parsed.pwdId,
        passcode: parsed.passcode,
        cookie: storage.baiduCookie,
        onCookieUpdated: (updated) => storage.setBaiduCookie(updated),
      );
      if (res.files.isEmpty) return [shareEpisode];
      final matchedSubtitles = CloudSubtitleMatcher.matchSubtitlesForVideos(
        videos: [
          for (final f in res.files)
            VideoSubtitleCandidate(
              fid: f.fsId,
              fileName: f.fileName,
              pdir: _parentDirPath(f.path),
            ),
        ],
        subtitles: [
          for (final s in res.subtitles)
            CloudSubtitleRef(
              provider: parsed.provider.id,
              fid: s.fsId,
              fileName: s.fileName,
              fileToken: s.path,
              pdir: _parentDirPath(s.path),
              size: s.size,
            ),
        ],
      );
      final metaToken = '${res.shareId}|${res.uk}|${res.sekey}';
      return res.files
          .map(
            (f) => PlayEpisode(
              name: _stripVideoExtension(f.fileName),
              url: parsed.canonicalUrl,
              passcode: parsed.passcode,
              panProvider: parsed.provider.id,
              panFid: f.fsId,
              panFileToken: res.shareCookie,
              panFileName: f.fileName,
              panStoken: metaToken,
              panFolderPath: _parentDirPath(f.path),
              panFileSize: f.size,
              panSubtitles: matchedSubtitles[f.fsId] ?? const [],
            ),
          )
          .toList();
    }

    final List<CloudShareFile> files;
    final List<CloudShareFile> subtitleFiles;
    final String stoken;
    if (parsed.provider == PanProvider.quark) {
      final cookie = storage.quarkCookie;
      stoken = await quark.getShareStoken(
        parsed.pwdId,
        passcode: parsed.passcode,
        cookie: cookie,
      );
      final media = await quark.listShareMedia(
        parsed.pwdId,
        stoken,
        cookie: cookie,
      );
      files = media.videos;
      subtitleFiles = media.subtitles;
    } else {
      final cookie = storage.ucCookie;
      stoken = await uc.getShareStoken(
        parsed.pwdId,
        passcode: parsed.passcode,
        cookie: cookie,
      );
      final media = await uc.listShareMedia(
        parsed.pwdId,
        stoken,
        cookie: cookie,
      );
      files = media.videos;
      subtitleFiles = media.subtitles;
    }

    if (files.isEmpty) return [shareEpisode];

    final matchedSubtitles = CloudSubtitleMatcher.matchSubtitlesForVideos(
      videos: [
        for (final f in files)
          VideoSubtitleCandidate(
            fid: f.fid,
            fileName: f.fileName,
            pdir: f.pdir,
          ),
      ],
      subtitles: [
        for (final s in subtitleFiles)
          CloudSubtitleRef(
            provider: parsed.provider.id,
            fid: s.fid,
            fileName: s.fileName,
            fileToken: s.shareFidToken,
            pdir: s.pdir,
            size: s.size,
          ),
      ],
    );

    return files
        .map(
          (f) => PlayEpisode(
            name: _stripVideoExtension(f.fileName),
            url: parsed.canonicalUrl,
            passcode: parsed.passcode,
            panProvider: parsed.provider.id,
            panFid: f.fid,
            panFileToken: f.shareFidToken,
            panFileName: f.fileName,
            panStoken: stoken,
            panFolderPath: f.folderPath,
            panFileSize: f.size,
            panSubtitles: matchedSubtitles[f.fid] ?? const [],
          ),
        )
        .toList();
  }

  /// Expands [shareEpisode] and splits multi-resolution / multi-version /
  /// multi-season colliding files into cleanly deduplicated [PlaySource] routes
  /// sorted highest quality first.
  Future<List<PlaySource>> expandShareToSources(
    PlayEpisode shareEpisode, {
    required String baseSourceName,
    String fallbackVersionLabel = '',
  }) async {
    final expanded = await expandShareEpisodes(shareEpisode);
    return groupEpisodesByVersion(
      expanded,
      baseSourceName: baseSourceName,
      fallbackVersionLabel: fallbackVersionLabel,
    );
  }

  static final RegExp _decoyClipRegex = RegExp(
    r'(?:防失联|公众号|二维码|扫码关注|微信群|加群|进群|广告片)',
    caseSensitive: false,
  );
  static final RegExp _genericShareNameRegex = RegExp(
    r'^(?:(?:夸克|UC|百度)(?:网盘)?\s*(?:分享|资源)?\s*#?\d*|资源\d*|全集|合集|正片|直链)$',
    caseSensitive: false,
  );

  /// Groups expanded cloud-drive [episodes] by quality / folder / season when
  /// multiple versions of the same episodes coexist in one share (preventing
  /// duplicate `1 1 2 2` buttons), deduplicates identical-episode copies inside
  /// each route by keeping the highest-quality/largest file, and orders routes
  /// highest quality first.
  static List<PlaySource> groupEpisodesByVersion(
    List<PlayEpisode> episodes, {
    required String baseSourceName,
    String fallbackVersionLabel = '',
  }) {
    final cleanBase = baseSourceName.trim().isNotEmpty
        ? baseSourceName.trim()
        : '网盘资源';
    final cleanFallback = _cleanVersionTag(fallbackVersionLabel);

    if (episodes.isEmpty) return const [];
    if (episodes.length == 1) {
      return [
        PlaySource(
          name: _composeSourceName(cleanBase, cleanFallback),
          episodes: episodes,
        ),
      ];
    }

    // 1. Filter obvious decoy/ad clips when substantial videos exist.
    final hasSubstantial = episodes.any((e) => e.panFileSize >= 20 * 1024 * 1024);
    final kept = <PlayEpisode>[];
    for (final ep in episodes) {
      final raw = ep.panFileName.isNotEmpty ? ep.panFileName : ep.name;
      if (_decoyClipRegex.hasMatch(raw)) continue;
      if (hasSubstantial &&
          ep.panFileSize > 0 &&
          ep.panFileSize < 2 * 1024 * 1024) {
        final parsed = PlayRecordMatcher.parseEpisodeFromName(raw);
        if (parsed.episode == null) continue;
      }
      kept.add(ep);
    }
    final working = kept.isNotEmpty ? kept : episodes;

    // 2. Strip common directory prefix so relative folder names cleanly identify
    //    sub-version folders like `4K臻彩`, `1080P`, `第一季`, `国语版`.
    final relFolders = _computeRelativeFolders(working);

    // 3. Parse episode number, season, OVA flag, and quality profile for each file.
    final rawMetas = <_PanFileMeta>[];
    for (var i = 0; i < working.length; i++) {
      final ep = working[i];
      final rawName = ep.panFileName.isNotEmpty ? ep.panFileName : ep.name;
      final parsed = PlayRecordMatcher.parseEpisodeFromName(rawName);
      final season = parsed.season ??
          PlayRecordMatcher.extractSeasonHint(relFolders[i]) ??
          PlayRecordMatcher.extractSeasonHint(ep.panFolderPath);
      final q = _extractQualityProfile(
        folderPath: relFolders[i],
        fileName: rawName,
      );
      rawMetas.add(
        _PanFileMeta(
          episode: ep,
          originalIndex: i,
          rawName: rawName,
          season: season,
          episodeNumber: parsed.episode,
          isOva: parsed.isOva,
          qualityLabel: q.label,
          qualityScore: q.score,
          editionTag: q.editionTag,
          relativeFolder: relFolders[i],
          containerScore: _containerScore(rawName),
        ),
      );
    }

    // Share-level fallback for space-separated single-digit episodes like
    // `剧名 1 4K.mkv`, `剧名 2 4K.mkv`, `剧名 1 1080P.mkv` when sibling files
    // share the same cleaned title prefix.
    final metas = _applySiblingNumberFallback(rawMetas);

    final regular = metas.where((m) => !m.isOva).toList();
    final numberedRegular = regular.where((m) => m.episodeNumber != null).toList();

    // 4. Check for colliding episode numbers (e.g. two ep 1s -> `1 1 2 2`).
    final epNumCounts = <int, int>{};
    final seasonsByEpNum = <int, Set<int>>{};
    final sameSeasonEpCounts = <(int, int), int>{};
    for (final m in numberedRegular) {
      final n = m.episodeNumber!;
      epNumCounts[n] = (epNumCounts[n] ?? 0) + 1;
      if (m.season != null) {
        seasonsByEpNum.putIfAbsent(n, () => <int>{}).add(m.season!);
      }
      final key = (m.season ?? 0, n);
      sameSeasonEpCounts[key] = (sameSeasonEpCounts[key] ?? 0) + 1;
    }

    final collidingEpNums = <int>{
      for (final e in epNumCounts.entries)
        if (e.value >= 2) e.key,
    };
    final hasAnyEpCollision = collidingEpNums.isNotEmpty;
    final hasSeasonCollision = seasonsByEpNum.values.any((s) => s.length >= 2);
    final hasSameSeasonCollision =
        sameSeasonEpCounts.values.any((count) => count >= 2);

    // Multi-version movie (no numbered episodes, multiple files with distinct quality/folder)
    final isMultiQualityMovie = numberedRegular.isEmpty &&
        regular.length > 1 &&
        regular
                .map((m) => _movieVersionKey(m))
                .where((k) => k.isNotEmpty)
                .toSet()
                .length >=
            2;

    if (!hasAnyEpCollision && !isMultiQualityMovie) {
      // No colliding episode numbers: keep all episodes together in one route!
      final deduped = _deduplicateAndSortBucket(metas);
      return [
        PlaySource(
          name: _composeSourceName(cleanBase, cleanFallback),
          episodes: deduped,
        ),
      ];
    }

    // 5. Decide cleanest discriminator across colliding episodes.
    final collidingMetas = hasAnyEpCollision
        ? numberedRegular
            .where((m) => collidingEpNums.contains(m.episodeNumber))
            .toList()
        : regular;

    final distinctQualities = collidingMetas
        .map((m) => m.qualityLabel)
        .where((l) => l.isNotEmpty)
        .toSet();
    final distinctFolders = collidingMetas
        .map((m) => _cleanFolderTag(m.relativeFolder))
        .where((l) => l.isNotEmpty)
        .toSet();
    final distinctEditions = collidingMetas
        .map((m) => m.editionTag)
        .where((l) => l.isNotEmpty)
        .toSet();

    // Check whether two colliding files within the same season share the same
    // qualityLabel while sitting in distinct folders (e.g. `4K_版本A` vs `4K_版本B`).
    var sameQualityDiffFolderCollision = false;
    if (hasSameSeasonCollision && distinctFolders.length >= 2) {
      final foldersBySeasonEpQuality = <(int, int, String), Set<String>>{};
      for (final m in collidingMetas) {
        final f = _cleanFolderTag(m.relativeFolder);
        if (f.isEmpty) continue;
        final key = (m.season ?? 0, m.episodeNumber ?? -1, m.qualityLabel);
        final set = foldersBySeasonEpQuality.putIfAbsent(key, () => <String>{});
        set.add(f);
        if (set.length >= 2) {
          sameQualityDiffFolderCollision = true;
          break;
        }
      }
    }

    // Check whether same-season colliding files share quality & folder but differ
    // by edition tag (e.g. 国语 vs 粤语, H265 vs H264).
    var sameQualityDiffEditionCollision = false;
    if (hasSameSeasonCollision && distinctEditions.length >= 2) {
      final editionsBySlot = <(int, int, String, String), Set<String>>{};
      for (final m in collidingMetas) {
        if (m.editionTag.isEmpty) continue;
        final key = (
          m.season ?? 0,
          m.episodeNumber ?? -1,
          m.qualityLabel,
          sameQualityDiffFolderCollision
              ? _cleanFolderTag(m.relativeFolder)
              : '',
        );
        final set = editionsBySlot.putIfAbsent(key, () => <String>{});
        set.add(m.editionTag);
        if (set.length >= 2) {
          sameQualityDiffEditionCollision = true;
          break;
        }
      }
    }

    final useQualityAxis = distinctQualities.length >= 2 ||
        (distinctQualities.length == 1 &&
            collidingMetas.any((m) => m.qualityLabel.isEmpty));
    final useFolderAxis = sameQualityDiffFolderCollision ||
        (!useQualityAxis && distinctFolders.length >= 2);
    final useEditionAxis = sameQualityDiffEditionCollision ||
        (!useQualityAxis && !useFolderAxis && distinctEditions.length >= 2);

    String versionPartFor(_PanFileMeta m) {
      final parts = <String>[];
      if (hasSeasonCollision && m.season != null) {
        parts.add('第${m.season}季');
      }
      if (useQualityAxis) {
        if (m.qualityLabel.isNotEmpty) {
          parts.add(m.qualityLabel);
        } else {
          final f = _cleanFolderTag(m.relativeFolder);
          if (f.isNotEmpty) {
            parts.add(f);
          } else if (m.editionTag.isNotEmpty) {
            parts.add(m.editionTag);
          } else {
            parts.add('标准');
          }
        }
      }
      if (useFolderAxis) {
        final f = _cleanFolderTag(m.relativeFolder);
        if (f.isNotEmpty &&
            !parts.any((p) => p.toLowerCase() == f.toLowerCase())) {
          // If quality label already fully describes the folder, keep label concise.
          final folderQual = _extractQualityProfile(folderPath: f, fileName: '');
          if (parts.isEmpty ||
              folderQual.label.isEmpty ||
              sameQualityDiffFolderCollision) {
            parts.add(f);
          }
        }
      }
      if (useEditionAxis && m.editionTag.isNotEmpty) {
        if (!parts.any((p) => p.contains(m.editionTag))) {
          parts.add(m.editionTag);
        }
      }
      return parts.join(' ');
    }

    // 6. Partition regular episodes into version buckets.
    final buckets = <String, _VersionBucket>{};
    for (final m in regular) {
      final label = versionPartFor(m);
      final key = label.toLowerCase();
      final bucket = buckets.putIfAbsent(
        key,
        () => _VersionBucket(
          key: key,
          label: label,
          season: hasSeasonCollision ? m.season : null,
        ),
      );
      bucket.items.add(m);
    }

    // Sort buckets: season ascending (when multi-season), then highest quality
    // score descending, then episode count descending, then total size descending.
    final sortedBuckets = buckets.values.toList()
      ..sort((a, b) {
        if (hasSeasonCollision) {
          final sa = a.season ?? 999;
          final sb = b.season ?? 999;
          if (sa != sb) return sa.compareTo(sb);
        }
        final qa = a.bestQualityScore;
        final qb = b.bestQualityScore;
        if (qa != qb) return qb.compareTo(qa);
        final ca = a.uniqueRegularEpisodeCount;
        final cb = b.uniqueRegularEpisodeCount;
        if (ca != cb) return cb.compareTo(ca);
        final sizeCmp = b.totalFileSize.compareTo(a.totalFileSize);
        if (sizeCmp != 0) return sizeCmp;
        return TitleCleaner.naturalEpisodeCompare(a.label, b.label);
      });

    // Attach OVAs/extras to their matching bucket if one exists, otherwise to
    // the primary (highest-quality) bucket.
    final ovas = metas.where((m) => m.isOva).toList();
    if (ovas.isNotEmpty && sortedBuckets.isNotEmpty) {
      for (final ova in ovas) {
        final key = versionPartFor(ova).toLowerCase();
        final target = buckets[key] ?? sortedBuckets.first;
        target.items.add(ova);
      }
    } else if (sortedBuckets.isEmpty) {
      return [
        PlaySource(
          name: _composeSourceName(cleanBase, cleanFallback),
          episodes: _deduplicateAndSortBucket(metas),
        ),
      ];
    }

    // 7. Deduplicate each bucket strictly by episode number & emit PlaySources.
    final out = <PlaySource>[];
    final usedNames = <String>{};
    for (var i = 0; i < sortedBuckets.length; i++) {
      final b = sortedBuckets[i];
      final cleanEps = _deduplicateAndSortBucket(b.items);
      if (cleanEps.isEmpty) continue;
      final suffix = sortedBuckets.length == 1
          ? cleanFallback
          : (b.label.isNotEmpty ? b.label : cleanFallback);
      var routeName = _composeSourceName(cleanBase, suffix);
      if (!usedNames.add(routeName)) {
        routeName = '$routeName #${i + 1}';
        usedNames.add(routeName);
      }
      out.add(PlaySource(name: routeName, episodes: cleanEps));
    }

    return out.isNotEmpty
        ? out
        : [
            PlaySource(
              name: _composeSourceName(cleanBase, cleanFallback),
              episodes: working,
            ),
          ];
  }

  /// Infers a clean media title from expanded cloud-drive episodes (folder name
  /// or first video filename) when the user pasted a bare share link without a
  /// title.
  static String inferTitleFromEpisodes(List<PlayEpisode> episodes) {
    if (episodes.isEmpty) return '';
    // Prefer common root folder segment when present (e.g. `/三体 4K/4K/E01.mkv`).
    for (final ep in episodes) {
      final segments = ep.panFolderPath
          .split(_pathSplitRegex)
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      for (final seg in segments) {
        final cleaned = PlayRecordMatcher.cleanMediaTitle(seg);
        final candidate = TitleCleaner.cleanTitle(
          cleaned.isNotEmpty ? cleaned : seg,
        );
        if (candidate.isNotEmpty &&
            !_isPureQualityOrSeasonTag(candidate) &&
            !_genericShareNameRegex.hasMatch(candidate)) {
          return candidate;
        }
      }
    }
    for (final ep in episodes) {
      final raw = ep.panFileName.isNotEmpty ? ep.panFileName : ep.name;
      final cleaned = PlayRecordMatcher.cleanMediaTitle(raw);
      final candidate = TitleCleaner.cleanTitle(
        cleaned.isNotEmpty ? cleaned : raw,
      );
      if (candidate.isNotEmpty &&
          !_sxxExxOnlyRegex.hasMatch(candidate) &&
          !_cnEpOnlyRegex.hasMatch(candidate) &&
          !_isPureQualityOrSeasonTag(candidate) &&
          !_genericShareNameRegex.hasMatch(candidate)) {
        return candidate;
      }
    }
    return '';
  }

  static bool _isPureQualityOrSeasonTag(String text) {
    final t = text.trim();
    if (t.isEmpty) return true;
    return _pureQualityOrSeasonRegex
        .hasMatch(t.replaceAll(_sepCollapseRegex, ''));
  }

  static String _composeSourceName(String base, String versionTag) {
    final b = base.trim();
    final v = versionTag.trim();
    if (v.isEmpty) return b;
    if (b.toLowerCase().contains(v.toLowerCase())) return b;
    return '$b · $v';
  }

  static String _cleanVersionTag(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || _genericShareNameRegex.hasMatch(trimmed)) return '';
    final q = _extractQualityProfile(folderPath: trimmed, fileName: '');
    if (q.label.isNotEmpty) return q.label;
    final cleaned = trimmed
        .replaceAll(_bracketedTagRegex, ' ')
        .replaceAll(_multiSpaceRegex, ' ')
        .trim();
    if (cleaned.isEmpty || _genericShareNameRegex.hasMatch(cleaned)) return '';
    return cleaned.length > 18 ? cleaned.substring(0, 18).trim() : cleaned;
  }

  static String _cleanFolderTag(String relFolder) {
    final trimmed = relFolder.trim();
    if (trimmed.isEmpty) return '';
    final segments = trimmed
        .split(_pathSplitRegex)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) return '';
    // Pick the most informative leaf segment (skip generic wrappers like `视频`).
    var candidate = segments.last;
    if (segments.length > 1 && _genericLeafDirRegex.hasMatch(candidate)) {
      candidate = segments[segments.length - 2];
    }
    candidate = candidate
        .replaceAll(_promoBracketRegex, '')
        .replaceAll(_multiSpaceRegex, ' ')
        .trim();
    if (candidate.length > 18) {
      final q = _extractQualityProfile(folderPath: candidate, fileName: '');
      if (q.label.isNotEmpty) return q.label;
      return '${candidate.substring(0, 16).trim()}…';
    }
    return candidate;
  }

  static List<String> _computeRelativeFolders(List<PlayEpisode> episodes) {
    final segLists = [
      for (final ep in episodes)
        ep.panFolderPath
            .split(_pathSplitRegex)
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(),
    ];
    final nonEmpty = segLists.where((l) => l.isNotEmpty).toList();
    if (nonEmpty.length < episodes.length || nonEmpty.isEmpty) {
      return [for (final s in segLists) s.join('/')];
    }
    var prefixLen = nonEmpty.first.length;
    for (var i = 1; i < nonEmpty.length; i++) {
      final other = nonEmpty[i];
      var j = 0;
      while (j < prefixLen &&
          j < other.length &&
          nonEmpty.first[j] == other[j]) {
        j++;
      }
      prefixLen = j;
      if (prefixLen == 0) break;
    }
    return [
      for (final segs in segLists)
        segs.length > prefixLen ? segs.sublist(prefixLen).join('/') : '',
    ];
  }

  static List<_PanFileMeta> _applySiblingNumberFallback(
    List<_PanFileMeta> metas,
  ) {
    // Only run when some non-OVA files still have `episodeNumber == null` and
    // multiple files share a common title prefix followed by a small integer
    // (e.g., `三体 1 4K.mkv`, `三体 2 4K.mkv`, `三体 1 1080P.mkv`).
    final candidates = <int, ({String prefix, int num})>{};
    final prefixCounts = <String, Set<int>>{};

    for (var i = 0; i < metas.length; i++) {
      final m = metas[i];
      if (m.isOva || m.episodeNumber != null) continue;
      final stem = _stripVideoExtension(m.rawName)
          .replaceAll(_siblingBracketRegex, ' ')
          .replaceAll(_siblingStripTechRegex, ' ')
          .replaceAll(_multiSpaceRegex, ' ')
          .trim();
      final match = _trailingSmallNumRegex.firstMatch(stem);
      if (match == null) continue;
      final prefix = PlayRecordMatcher.normalizeMediaTitle(match.group(1) ?? '');
      final n = int.tryParse(match.group(2) ?? '');
      if (prefix.isEmpty || n == null || n <= 0 || n >= 1000) continue;
      candidates[i] = (prefix: prefix, num: n);
      prefixCounts.putIfAbsent(prefix, () => <int>{}).add(n);
    }

    if (candidates.isEmpty) return metas;
    final out = List<_PanFileMeta>.from(metas);
    candidates.forEach((idx, c) {
      // Only treat as episode numbers if the same prefix appears with >= 2
      // distinct numbers (rules out standalone sequel movies like `沙丘 2`).
      if ((prefixCounts[c.prefix]?.length ?? 0) >= 2) {
        out[idx] = out[idx].copyWith(episodeNumber: c.num);
      }
    });
    return out;
  }

  static String _movieVersionKey(_PanFileMeta m) {
    if (m.qualityLabel.isNotEmpty) return m.qualityLabel.toLowerCase();
    final f = _cleanFolderTag(m.relativeFolder);
    if (f.isNotEmpty) return f.toLowerCase();
    return m.editionTag.toLowerCase();
  }

  static ({String label, int score, String editionTag}) _extractQualityProfile({
    required String folderPath,
    required String fileName,
  }) {
    final raw = '$folderPath $fileName'.trim();
    final upper = raw.toUpperCase();

    var score = 0;
    final parts = <String>[];

    if (upper.contains('REMUX') ||
        upper.contains('BDMV') ||
        raw.contains('蓝光原盘') ||
        raw.contains('原盘')) {
      parts.add('原盘');
      score += 500;
    } else if (upper.contains('2160P') ||
        upper.contains('UHD') ||
        _res4kTokenRegex.hasMatch(upper)) {
      parts.add('4K');
      score += 400;
    } else if (upper.contains('1440P') || _res2kTokenRegex.hasMatch(upper)) {
      parts.add('2K');
      score += 300;
    } else if (upper.contains('1080P') ||
        upper.contains('1080I') ||
        _resFhdTokenRegex.hasMatch(upper)) {
      parts.add('1080P');
      score += 200;
    } else if (upper.contains('720P')) {
      parts.add('720P');
      score += 100;
    } else if (upper.contains('480P') || upper.contains('576P')) {
      parts.add('480P');
      score += 50;
    }

    if (raw.contains('杜比视界') ||
        upper.contains('DOLBY VISION') ||
        upper.contains('DOVI') ||
        _dvTokenRegex.hasMatch(upper)) {
      parts.add('杜比视界');
      score += 40;
    } else if (upper.contains('HDR10+')) {
      parts.add('HDR10+');
      score += 30;
    } else if (raw.contains('臻彩') ||
        raw.contains('菁彩') ||
        upper.contains('HDR VIVID')) {
      parts.add('臻彩');
      score += 25;
    } else if (_hdrTokenRegex.hasMatch(upper)) {
      parts.add('HDR');
      score += 20;
    } else if (_sdrTokenRegex.hasMatch(upper)) {
      parts.add('SDR');
      score += 5;
    }

    if (upper.contains('60FPS') ||
        upper.contains('120FPS') ||
        raw.contains('60帧') ||
        raw.contains('高帧率')) {
      parts.add('60帧');
      score += 15;
    } else if (raw.contains('高码率') ||
        raw.contains('高码版') ||
        raw.contains('高码') ||
        _hqTokenRegex.hasMatch(upper)) {
      parts.add('高码');
      score += 10;
    }

    // Secondary edition tag for same-resolution variants (e.g. 国语 vs 粤语).
    var edition = '';
    if (raw.contains('国粤双语') || raw.contains('国英双语')) {
      edition = '双语';
    } else if (raw.contains('国语') || raw.contains('国配')) {
      edition = '国语';
    } else if (raw.contains('粤语') || raw.contains('粤配')) {
      edition = '粤语';
    } else if (raw.contains('未删减') || raw.contains('无删减')) {
      edition = '未删减';
    } else if (raw.contains('导演剪辑') || raw.contains('导剪版')) {
      edition = '导剪版';
    } else if (upper.contains('IMAX')) {
      edition = 'IMAX';
    } else if (raw.contains('蓝光') ||
        upper.contains('BLURAY') ||
        upper.contains('BLU-RAY')) {
      edition = '蓝光';
    }

    return (
      label: parts.take(3).join(' '),
      score: score,
      editionTag: edition,
    );
  }

  static int _containerScore(String fileName) {
    final lower = fileName.trim().toLowerCase();
    if (lower.endsWith('.mkv')) return 3;
    if (lower.endsWith('.mp4')) return 2;
    if (lower.endsWith('.m4v') || lower.endsWith('.mov')) return 1;
    return 0;
  }

  static bool _isBetterCandidate(_PanFileMeta candidate, _PanFileMeta current) {
    if (candidate.qualityScore != current.qualityScore) {
      return candidate.qualityScore > current.qualityScore;
    }
    if (candidate.episode.panFileSize != current.episode.panFileSize) {
      return candidate.episode.panFileSize > current.episode.panFileSize;
    }
    if (candidate.containerScore != current.containerScore) {
      return candidate.containerScore > current.containerScore;
    }
    return candidate.originalIndex < current.originalIndex;
  }

  static List<PlayEpisode> _deduplicateAndSortBucket(List<_PanFileMeta> items) {
    if (items.isEmpty) return const [];
    final bestByEpKey = <(bool, int, int), _PanFileMeta>{};
    final unnumberedByStem = <String, _PanFileMeta>{};

    for (final m in items) {
      if (m.episodeNumber != null) {
        final key = (m.isOva, m.season ?? 0, m.episodeNumber!);
        final existing = bestByEpKey[key];
        if (existing == null || _isBetterCandidate(m, existing)) {
          bestByEpKey[key] = m;
        }
      } else {
        final stemKey = PlayRecordMatcher.normalizeMediaTitle(
          _stripVideoExtension(m.rawName),
        );
        final key = stemKey.isNotEmpty ? stemKey : 'idx_${m.originalIndex}';
        final existing = unnumberedByStem[key];
        if (existing == null || _isBetterCandidate(m, existing)) {
          unnumberedByStem[key] = m;
        }
      }
    }

    final merged = <_PanFileMeta>[
      ...bestByEpKey.values,
      ...unnumberedByStem.values,
    ];
    merged.sort((a, b) {
      if (a.isOva != b.isOva) return a.isOva ? 1 : -1;
      final sa = a.season ?? 0;
      final sb = b.season ?? 0;
      if (sa != sb) return sa.compareTo(sb);
      final ea = a.episodeNumber;
      final eb = b.episodeNumber;
      if (ea != null && eb != null && ea != eb) return ea.compareTo(eb);
      if (ea != null && eb == null) return -1;
      if (ea == null && eb != null) return 1;
      return TitleCleaner.naturalEpisodeCompare(a.rawName, b.rawName);
    });
    return [for (final m in merged) m.episode];
  }

  static String _parentDirPath(String path) {
    final trimmed = path.trim();
    final idx = trimmed.lastIndexOf('/');
    if (idx <= 0) return '';
    return trimmed.substring(0, idx);
  }

  /// Resolves any [PlayEpisode] into a [PlayableStream] ready for `media_kit`.
  /// Throws [PanAuthRequiredException] with clear Chinese instructions if the
  /// corresponding cloud drive cookie has not been configured yet.
  Future<PlayableStream> resolvePlayableStream(PlayEpisode episode) async {
    final parsed = parsePanUrl(
      episode.url,
      fallbackPasscode: episode.passcode,
    );
    if (parsed == null) {
      return PlayableStream(
        url: episode.url,
        title: episode.name,
      );
    }

    final cookie = _requireCookie(parsed.provider);

    var targetEpisode = episode;
    if (!episode.isExpandedPanFile) {
      final expanded = await expandShareEpisodes(episode);
      if (expanded.isEmpty || !expanded.first.isExpandedPanFile) {
        throw QuarkDriveException(
          '${parsed.provider.displayName}分享链接内未找到可播放视频文件',
        );
      }
      targetEpisode = expanded.first;
      if (targetEpisode.panSubtitles.isNotEmpty) {
        final subKey = '${parsed.canonicalUrl}::${episode.name}';
        _discoveredSubtitlesCache.remove(subKey);
        if (_discoveredSubtitlesCache.length >= _maxDiscoveredSubtitleEntries) {
          _discoveredSubtitlesCache.remove(_discoveredSubtitlesCache.keys.first);
        }
        _discoveredSubtitlesCache[subKey] = targetEpisode.panSubtitles;
      }
    }

    final targetFileName = targetEpisode.panFileName.isNotEmpty
        ? targetEpisode.panFileName
        : targetEpisode.name;

    if (parsed.provider == PanProvider.quark) {
      return quark.resolveDirectStream(
        pwdId: parsed.pwdId,
        passcode: parsed.passcode,
        fid: targetEpisode.panFid,
        shareFidToken: targetEpisode.panFileToken,
        fileName: targetFileName,
        cookie: cookie,
        stoken: targetEpisode.panStoken,
        onCookieUpdated: (updated) => storage.setQuarkCookie(updated),
      );
    }

    if (parsed.provider == PanProvider.baidu) {
      final parts = targetEpisode.panStoken.split('|');
      final shareId = parts.isNotEmpty ? parts[0] : '';
      final uk = parts.length > 1 ? parts[1] : '';
      final sekey = parts.length > 2 ? parts.sublist(2).join('|') : '';
      return baidu.resolveDirectStream(
        surl: parsed.pwdId,
        passcode: parsed.passcode,
        fsId: targetEpisode.panFid,
        fileName: targetFileName,
        cookie: cookie,
        shareId: shareId,
        uk: uk,
        seriesTitle: targetEpisode.name,
        expectedSize: targetEpisode.panFileSize,
        initialShareCookie: targetEpisode.panFileToken,
        initialSekey: sekey,
        onCookieUpdated: (updated) => storage.setBaiduCookie(updated),
      );
    }

    return uc.resolveDirectStream(
      pwdId: parsed.pwdId,
      passcode: parsed.passcode,
      fid: targetEpisode.panFid,
      shareFidToken: targetEpisode.panFileToken,
      fileName: targetFileName,
      cookie: cookie,
      stoken: targetEpisode.panStoken,
      onCookieUpdated: (updated) => storage.setUcCookie(updated),
    );
  }

  /// Resolves and locally caches matched external subtitle files for a cloud
  /// [episode], returning ready-to-mount local file [SubtitleTrack] entries
  /// ordered by [CloudSubtitleMatcher.subtitlePriorityScore].
  Future<List<SubtitleTrack>> resolveEpisodeSubtitles(
    PlayEpisode episode, {
    int maxTracks = 3,
  }) async {
    final parsed = parsePanUrl(
      episode.url,
      fallbackPasscode: episode.passcode,
    );
    if (parsed == null) return const [];

    var refs = episode.panSubtitles;
    if (refs.isEmpty) {
      refs = _discoveredSubtitlesCache['${parsed.canonicalUrl}::${episode.name}'] ??
          const [];
    }
    if (refs.isEmpty) return const [];

    String cookie;
    try {
      cookie = _requireCookie(parsed.provider);
    } catch (_) {
      return const [];
    }

    final limited = refs.take(maxTracks.clamp(1, 5)).toList();
    // Resolve matched subtitle tracks concurrently (bounded to maxTracks <= 5)
    // while preserving priority order, cutting multi-subtitle mount latency ~3x.
    final resolved = await Future.wait<SubtitleTrack?>(
      limited.map((sub) async {
        try {
          final ext = CloudSubtitleMatcher.subtitleExtension(sub.fileName);
          if (ext.isEmpty) return null;
          final cacheKey =
              '${parsed.provider.id}_${parsed.pwdId}_${sub.fid}_${sub.fileName}';
          var cachedFile = storage.isInitialized
              ? await storage.readCachedSubtitleFile(cacheKey, ext)
              : null;
          if (cachedFile == null) {
            final rawBytes = switch (parsed.provider) {
              PanProvider.quark => await quark.downloadShareSubtitle(
                  pwdId: parsed.pwdId,
                  passcode: parsed.passcode,
                  fid: sub.fid,
                  shareFidToken: sub.fileToken,
                  fileName: sub.fileName,
                  cookie: cookie,
                  stoken: episode.panStoken,
                  onCookieUpdated: (updated) => storage.setQuarkCookie(updated),
                ),
              PanProvider.uc => await uc.downloadShareSubtitle(
                  pwdId: parsed.pwdId,
                  passcode: parsed.passcode,
                  fid: sub.fid,
                  shareFidToken: sub.fileToken,
                  fileName: sub.fileName,
                  cookie: cookie,
                  stoken: episode.panStoken,
                  onCookieUpdated: (updated) => storage.setUcCookie(updated),
                ),
              PanProvider.baidu => await () {
                  final parts = episode.panStoken.split('|');
                  final shareId = parts.isNotEmpty ? parts[0] : '';
                  final uk = parts.length > 1 ? parts[1] : '';
                  final sekey =
                      parts.length > 2 ? parts.sublist(2).join('|') : '';
                  return baidu.downloadShareSubtitle(
                    surl: parsed.pwdId,
                    passcode: parsed.passcode,
                    fsId: sub.fid,
                    fileName: sub.fileName,
                    cookie: cookie,
                    shareId: shareId,
                    uk: uk,
                    seriesTitle: episode.name,
                    expectedSize: sub.size,
                    initialShareCookie: episode.panFileToken,
                    initialSekey: sekey,
                    onCookieUpdated: (updated) =>
                        storage.setBaiduCookie(updated),
                  );
                }(),
            };
            if (rawBytes == null || rawBytes.isEmpty) return null;
            final normalized = CloudSubtitleMatcher.normalizeSubtitleBytes(
              rawBytes,
              sub.fileName,
            );
            if (!storage.isInitialized) return null;
            cachedFile = await storage.writeCachedSubtitleFile(
              cacheKey,
              ext,
              normalized,
            );
          }

          final format = ext.replaceFirst('.', '').toUpperCase();
          final label = sub.label.isNotEmpty
              ? sub.label
              : CloudSubtitleMatcher.buildDisplayLabel(sub.fileName);
          final lang = sub.language.isNotEmpty
              ? sub.language
              : CloudSubtitleMatcher.inferLanguageCode(sub.fileName);
          return SubtitleTrack(
            title: label,
            url: cachedFile.path,
            language: lang,
            format: format,
            isExternal: true,
          );
        } catch (_) {
          // Best-effort: skip a failed subtitle without breaking others or video playback.
          return null;
        }
      }),
    );
    return [
      for (final track in resolved) ?track,
    ];
  }

  /// Prepares a resolved [PlayableStream] (or selected [StreamVariant]) for
  /// `libmpv` / Apple `AVPlayer`:
  /// - When [useLocalProxy] is true for binary direct links, routes through the
  ///   8-way concurrent [LocalStreamProxy] (`/s/<token>/media.<ext>`).
  /// - When [useLocalProxy] is true for authenticated HLS playlists (such as
  ///   Baidu `/api/streaming?...&type=M3U8_AUTO_1080`), routes through
  ///   `/hls.m3u8?token=<token>` + `/hls/seg` with Cookie/UA/Referer forwarding.
  /// - When [enableVodAdFilter] is true for VOD `.m3u8` playlists, routes
  ///   through `/hls.m3u8?token=<token>` with [M3u8AdFilter] active.
  Future<PreparedPlaybackStream> prepareStreamForPlayback({
    required String url,
    required Map<String, String> headers,
    required String qualityLabel,
    required bool useLocalProxy,
    String? fileName,
    List<String> mirrorUrls = const [],
    bool enableVodAdFilter = false,
  }) async {
    final lowerUrl = url.toLowerCase();
    final isPlaylist = LocalStreamProxy.isPlaylistUrl(url);
    final isM3u8 = isPlaylist && !lowerUrl.contains('.mpd');
    final isBaiduHls = isPlaylist &&
        (lowerUrl.contains('/api/streaming') ||
            lowerUrl.contains('baidu.com'));
    final adConfig = storage.isInitialized
        ? storage.getAdFilterConfig()
        : M3u8AdFilterConfig.defaults;
    final shouldFilterVodM3u8 =
        enableVodAdFilter && isM3u8 && adConfig.enabled;

    if ((!useLocalProxy && !shouldFilterVodM3u8) ||
        (isPlaylist && !isBaiduHls && !shouldFilterVodM3u8)) {
      return PreparedPlaybackStream(
        url: url,
        headers: headers,
        qualityLabel: qualityLabel,
      );
    }

    try {
      final proxyUri = await streamProxy.registerStream(
        upstreamUrl: url,
        headers: headers,
        fileName: fileName,
        mirrorUrls: mirrorUrls,
        enableAdFilter: shouldFilterVodM3u8 || isBaiduHls,
        adFilterConfig: adConfig,
      );
      final token = LocalStreamProxy.tokenFromUrl(proxyUri.toString());
      return PreparedPlaybackStream(
        url: proxyUri.toString(),
        headers: const {},
        qualityLabel: qualityLabel,
        proxyToken: token,
        isProxied: true,
      );
    } catch (_) {
      // Fallback safely to direct URL if loopback binding fails in restricted tests.
      return PreparedPlaybackStream(
        url: url,
        headers: headers,
        qualityLabel: qualityLabel,
      );
    }
  }

  Future<void> releaseProxyStream(String? token) => streamProxy.unregister(token);

  Future<ProxyStreamStats> probeProxyStats(String? token) =>
      streamProxy.probeStream(token);

  String? buildMp4ProxyUrl(String? token) =>
      streamProxy.buildMp4StreamUrl(token);

  ProxyStreamStats getProxyStats(String? token) => streamProxy.getStats(token);

  /// Translates raw [DioException] or cloud exceptions into concise, readable
  /// Chinese messages so the player UI never dumps raw English HTTP traces.
  static String formatErrorMessage(
    Object error, {
    String providerName = '网盘',
  }) {
    if (error is PanAuthRequiredException) return error.message;
    if (error is QuarkDriveException) return error.message;
    if (error is UcDriveException) return error.message;
    if (error is BaiduDriveException) return error.message;

    if (error is DioException) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return '连接$providerName超时，请检查网络或代理后重试';
      }
      if (error.type == DioExceptionType.connectionError) {
        return '网络连接失败，无法访问$providerName服务器';
      }

      final status = error.response?.statusCode ?? 0;
      var serverCode = 0;
      var serverMsg = '';
      final rawData = error.response?.data;
      if (rawData != null) {
        try {
          final parsed = rawData is Map
              ? rawData
              : HttpClient.decodeLenientJson(rawData.toString());
          if (parsed is Map) {
            final c = parsed['code'];
            serverCode = c is num ? c.toInt() : int.tryParse('$c') ?? 0;
            serverMsg = (parsed['message'] ?? parsed['msg'] ?? '')
                .toString()
                .trim();
          }
        } catch (_) {
          // Ignore non-JSON error payloads.
        }
      }

      if (status == 401 || serverCode == 41001 || serverCode == 31001) {
        return '$providerName登录已失效，请前往「设置 → 网盘绑定」重新扫码登录';
      }
      if (serverCode == 41020) {
        return '$providerName分享校验令牌已刷新，请点击重试或返回详情页重新进入';
      }
      if (status == 404 ||
          serverCode == 41004 ||
          serverCode == 41008 ||
          serverCode == 41010 ||
          serverCode == 41011) {
        return '该分享链接已失效、被取消或提取码错误';
      }
      if (status == 403) {
        if (serverMsg.isNotEmpty) {
          return '$providerName拒绝访问 (403)：$serverMsg';
        }
        return '$providerName触发风控或权限限制 (403)，请确认登录状态或切换其他片源';
      }
      if (status == 429) {
        return '请求过于频繁 (429)，请稍等几秒后点击重试';
      }
      if (serverMsg.isNotEmpty) {
        return '$providerName解析失败：$serverMsg';
      }
      if (status > 0) {
        return '$providerName服务返回异常 (HTTP $status)，请稍后重试或切换线路';
      }
      return '$providerName网络请求异常，请检查网络后重试';
    }

    return error.toString();
  }

  String _requireCookie(PanProvider provider) {
    if (provider == PanProvider.quark) {
      final cookie = storage.quarkCookie.trim();
      if (cookie.isEmpty) {
        throw const PanAuthRequiredException(
          provider: PanProvider.quark,
          message: '请先前往「设置 → 网盘绑定」扫码登录夸克网盘（或粘贴 Cookie）后再播放 4K 原画资源。',
        );
      }
      return cookie;
    }

    if (provider == PanProvider.baidu) {
      final cookie = storage.baiduCookie.trim();
      if (cookie.isEmpty) {
        throw const PanAuthRequiredException(
          provider: PanProvider.baidu,
          message: '请先前往「设置 → 网盘绑定」扫码登录百度网盘（或粘贴 BDUSS Cookie）后再播放百度网盘资源。',
        );
      }
      return cookie;
    }

    final cookie = storage.ucCookie.trim();
    if (cookie.isEmpty) {
      throw const PanAuthRequiredException(
        provider: PanProvider.uc,
        message: '请先前往「设置 → 网盘绑定」配置 UC 网盘 Cookie 后再播放 UC 网盘资源。',
      );
    }
    return cookie;
  }

  static String _stripVideoExtension(String name) {
    final dot = name.lastIndexOf('.');
    if (dot > 0 && QuarkDriveEngine.isVideoFileName(name)) {
      return name.substring(0, dot);
    }
    return name.replaceFirst(_videoExtStripRegex, '');
  }
}

class _PanFileMeta {
  const _PanFileMeta({
    required this.episode,
    required this.originalIndex,
    required this.rawName,
    required this.season,
    required this.episodeNumber,
    required this.isOva,
    required this.qualityLabel,
    required this.qualityScore,
    required this.editionTag,
    required this.relativeFolder,
    required this.containerScore,
  });

  final PlayEpisode episode;
  final int originalIndex;
  final String rawName;
  final int? season;
  final int? episodeNumber;
  final bool isOva;
  final String qualityLabel;
  final int qualityScore;
  final String editionTag;
  final String relativeFolder;
  final int containerScore;

  _PanFileMeta copyWith({int? episodeNumber}) {
    return _PanFileMeta(
      episode: episode,
      originalIndex: originalIndex,
      rawName: rawName,
      season: season,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      isOva: isOva,
      qualityLabel: qualityLabel,
      qualityScore: qualityScore,
      editionTag: editionTag,
      relativeFolder: relativeFolder,
      containerScore: containerScore,
    );
  }
}

class _VersionBucket {
  _VersionBucket({
    required this.key,
    required this.label,
    this.season,
  });

  final String key;
  final String label;
  final int? season;
  final List<_PanFileMeta> items = [];

  int get bestQualityScore {
    var best = -1;
    for (final m in items) {
      if (!m.isOva && m.qualityScore > best) best = m.qualityScore;
    }
    return best < 0 ? 0 : best;
  }

  int get uniqueRegularEpisodeCount {
    final seen = <String>{};
    for (final m in items) {
      if (m.isOva) continue;
      seen.add(
        m.episodeNumber != null
            ? '${m.season ?? 0}:${m.episodeNumber}'
            : 'u:${m.originalIndex}',
      );
    }
    return seen.length;
  }

  int get totalFileSize =>
      items.fold<int>(0, (sum, m) => sum + m.episode.panFileSize);
}
