import 'package:dio/dio.dart';

import '../models/playback_models.dart';
import '../models/vod_item.dart';
import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';
import 'local_stream_proxy.dart';
import 'quark_drive.dart';
import 'uc_drive.dart';

enum PanProvider {
  quark,
  uc;

  String get id => name;

  String get displayName => switch (this) {
        PanProvider.quark => '夸克网盘',
        PanProvider.uc => 'UC 网盘',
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
/// stream resolver for Quark (`pan.quark.cn`) and UC (`drive.uc.cn`).
class PanResolver {
  PanResolver({
    required this.storage,
    QuarkDriveEngine? quarkDrive,
    UcDriveEngine? ucDrive,
    LocalStreamProxy? streamProxy,
  })  : quark = quarkDrive ?? QuarkDriveEngine(),
        uc = ucDrive ?? UcDriveEngine(),
        streamProxy = streamProxy ?? LocalStreamProxy();

  final StorageService storage;
  final QuarkDriveEngine quark;
  final UcDriveEngine uc;
  final LocalStreamProxy streamProxy;

  static final RegExp _anyPanUrlRegex = RegExp(
    r'https?://(?:pan\.quark\.cn|drive\.uc\.cn)/s/[A-Za-z0-9]+(?:\?[^\s"<>\u4e00-\u9fff]*)?',
    caseSensitive: false,
  );
  static final RegExp _nearbyPasscodeRegex = RegExp(
    r'(?:提取码|访问码|密码|pwd|code)\s*[:：=]?\s*([A-Za-z0-9]{4,6})',
    caseSensitive: false,
  );

  static PanProvider? detectProvider(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('pan.quark.cn/s/')) return PanProvider.quark;
    if (lower.contains('drive.uc.cn/s/')) return PanProvider.uc;
    return null;
  }

  static bool isPanUrl(String url) => detectProvider(url) != null;

  static ParsedPanLink? parsePanUrl(String url, {String fallbackPasscode = ''}) {
    final quarkParsed = QuarkDriveEngine.parseShareUrl(url);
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

    final ucParsed = UcDriveEngine.parseShareUrl(url);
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
    return null;
  }

  /// Extracts all Quark/UC share links along with nearby passcodes from raw
  /// HTML/text snippets (deduplicated by `provider + pwdId`).
  static List<ParsedPanLink> extractPanLinksFromText(String text) {
    final results = <ParsedPanLink>[];
    final seen = <String>{};

    for (final match in _anyPanUrlRegex.allMatches(text)) {
      final rawUrl = match.group(0) ?? '';
      var parsed = parsePanUrl(rawUrl);
      if (parsed == null) continue;

      if (parsed.passcode.isEmpty) {
        final windowStart = match.end;
        final windowEnd =
            (match.end + 60) > text.length ? text.length : (match.end + 60);
        final trailing = text.substring(windowStart, windowEnd);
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
      if (seen.add(key)) {
        results.add(parsed);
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
  /// by recursively enumerating video files in the share.
  Future<List<PlayEpisode>> expandShareEpisodes(
    PlayEpisode shareEpisode,
  ) async {
    final parsed = parsePanUrl(
      shareEpisode.url,
      fallbackPasscode: shareEpisode.passcode,
    );
    if (parsed == null) return [shareEpisode];

    final List<CloudShareFile> files;
    final String stoken;
    if (parsed.provider == PanProvider.quark) {
      final cookie = storage.quarkCookie;
      stoken = await quark.getShareStoken(
        parsed.pwdId,
        passcode: parsed.passcode,
        cookie: cookie,
      );
      files = await quark.listShareVideos(
        parsed.pwdId,
        stoken,
        cookie: cookie,
      );
    } else {
      final cookie = storage.ucCookie;
      stoken = await uc.getShareStoken(
        parsed.pwdId,
        passcode: parsed.passcode,
        cookie: cookie,
      );
      files = await uc.listShareVideos(
        parsed.pwdId,
        stoken,
        cookie: cookie,
      );
    }

    if (files.isEmpty) return [shareEpisode];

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
          ),
        )
        .toList();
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

  /// Prepares a resolved [PlayableStream] (or selected [StreamVariant]) for
  /// `libmpv`: automatically routes non-playlist cloud original streams through
  /// the 8-way concurrent [LocalStreamProxy] and returns a clean playback target
  /// plus the proxy token to unregister on switch/exit.
  Future<PreparedPlaybackStream> prepareStreamForPlayback({
    required String url,
    required Map<String, String> headers,
    required String qualityLabel,
    required bool useLocalProxy,
    String? fileName,
  }) async {
    if (!useLocalProxy || LocalStreamProxy.isPlaylistUrl(url)) {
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
    return name.replaceFirst(
      RegExp(r'\.(mkv|mp4|ts|mov|avi|flv|m4v)$', caseSensitive: false),
      '',
    );
  }
}
