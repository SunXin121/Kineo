import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/playback_models.dart';
import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';
import 'cloud_subtitle_matcher.dart';
import 'quark_drive.dart';

class BaiduQrSession {
  const BaiduQrSession({
    required this.sign,
    required this.qrImageUrl,
    required this.gid,
    this.baiduidCookie = '',
  });

  final String sign;
  final String qrImageUrl;
  final String gid;
  final String baiduidCookie;
}

enum BaiduQrStatus {
  pending,
  scanned,
  confirmed,
  expired,
  error,
}

class BaiduQrPollResult {
  const BaiduQrPollResult({
    required this.status,
    this.cookie = '',
    this.message = '',
  });

  final BaiduQrStatus status;
  final String cookie;
  final String message;
}

class BaiduShareFile {
  const BaiduShareFile({
    required this.fsId,
    required this.fileName,
    required this.path,
    this.size = 0,
    this.isDir = false,
  });

  final String fsId;
  final String fileName;
  final String path;
  final int size;
  final bool isDir;
}

class BaiduShareListResult {
  const BaiduShareListResult({
    required this.shareId,
    required this.uk,
    required this.files,
    this.subtitles = const [],
    this.shareCookie = '',
    this.sekey = '',
  });

  final String shareId;
  final String uk;
  final List<BaiduShareFile> files;
  final List<BaiduShareFile> subtitles;
  final String shareCookie;
  final String sekey;
}

class BaiduDriveException implements Exception {
  const BaiduDriveException(this.message);
  final String message;

  @override
  String toString() => 'BaiduDriveException: $message';
}

/// Zero-AppKey official Baidu Netdisk (`pan.baidu.com` / `passport.baidu.com`)
/// QR login, Cookie verification (`vip_type` detection), share parsing,
/// `/Kineo_Temp/<series>` auto-managed transfer, and dual-channel stream engine:
/// - SVIP (`vip_type >= 2`): prioritizes lossless original (`dlink`/`locatedownload`)
///   via 8-way accelerated Range proxy, with official HLS fallback.
/// - Free / non-SVIP (`vip_type < 2`): automatically switches to official
///   rate-limit-free `M3U8_AUTO_1080` -> `720` -> `480` HLS proxied with Cookie/UA/Referer.
class BaiduDriveEngine {
  BaiduDriveEngine({HttpClient? httpClient})
      : _http = httpClient ?? HttpClient();

  static const String tempFolderName = 'Kineo_Temp';
  static const String tempFolderPath = '/Kineo_Temp';
  static const String _subtitleTempSubfolder = '_subs';
  static const int _maxTempSeriesDirs = 4;
  static const int _maxSubtitleTempDirs = 12;
  static const int _maxFilesPerSeries = 8;
  static const int _transferredCacheTtlMs = 20 * 60 * 1000;
  static const int _maxTransferredCacheEntries = 64;
  static const int _maxDirDepth = 6;
  static const int _maxVisitedDirs = 40;
  static const int _maxParallelDirWalks = 4;
  static const int _tokenCacheTtlMs = 60 * 1000;
  static const int _accountCacheTtlMs = 60 * 1000;
  static const int _shareListCacheTtlMs = 45 * 1000;
  static const String _diskReferer = 'https://pan.baidu.com/disk/home';
  static const String _panOrigin = 'https://pan.baidu.com';
  static const String netdiskUserAgent = 'netdisk;pan.baidu.com';
  static const String svipPcsUserAgent =
      'netdisk;P2SP;3.0.10.22;netdisk;12.11.2;PC;PC-Windows;10.0.22631;WindowsBaiduNetdisk';

  static final RegExp _shareUrlRegex = RegExp(
    r'(?:https?:)?//?(?:pan|yun)\.baidu\.com/s/([A-Za-z0-9_-]+)',
    caseSensitive: false,
  );
  static final RegExp _shareInitRegex = RegExp(
    r'(?:https?:)?//?(?:pan|yun)\.baidu\.com/share/init\?[^\s"<>]*\bsurl=([A-Za-z0-9_-]+)',
    caseSensitive: false,
  );
  static final RegExp _pwdParamRegex = RegExp(
    r'(?:[?&#]pwd=)([A-Za-z0-9]{4,8})',
    caseSensitive: false,
  );
  static final RegExp _cookieNewlineRegex = RegExp(r'[\r\n]+');
  static final RegExp _bdussRegex =
      RegExp(r'(?:^|;\s*)BDUSS=[^;\s]+', caseSensitive: false);
  static final RegExp _invalidFolderCharsRegex =
      RegExp(r'[\\/:*?"<>|\r\n\t]+');
  static final RegExp _nonAsciiFolderCharsRegex = RegExp(r'[^A-Za-z0-9_-]+');
  static final RegExp _baiduCopySuffixRegex = RegExp(r'\s*\(\d+\)$');
  static final RegExp _htmlBdstokenRegex =
      RegExp(r'''"bdstoken"\s*:\s*"([A-Za-z0-9]+)"''');
  static final List<RegExp> _inlineHtmlJsonPatterns = <RegExp>[
    RegExp(r'locals\.mset\((\{[\s\S]*?\})\)\s*;'),
    RegExp(r'yunData\.setData\((\{[\s\S]*?\})\)\s*;'),
  ];

  final HttpClient _http;
  final Random _random = Random();

  final LinkedHashMap<
      String,
      ({
        String bdstoken,
        String cookie,
        int expiresAtMs,
      })> _bdstokenCache = LinkedHashMap<
      String,
      ({
        String bdstoken,
        String cookie,
        int expiresAtMs,
      })>();
  final Map<String, Future<({String bdstoken, String cookie})>>
      _inFlightBdstoken =
      <String, Future<({String bdstoken, String cookie})>>{};

  final LinkedHashMap<String, ({CloudAccountInfo? info, int expiresAtMs})>
      _accountCache =
      LinkedHashMap<String, ({CloudAccountInfo? info, int expiresAtMs})>();
  final Map<String, Future<CloudAccountInfo?>> _inFlightAccount =
      <String, Future<CloudAccountInfo?>>{};

  final LinkedHashMap<
      String,
      ({
        BaiduShareListResult result,
        String updatedCookie,
        int expiresAtMs,
      })> _shareListCache = LinkedHashMap<
      String,
      ({
        BaiduShareListResult result,
        String updatedCookie,
        int expiresAtMs,
      })>();
  final Map<
      String,
      Future<({BaiduShareListResult result, String updatedCookie})>>
      _inFlightShareList = <String,
          Future<({BaiduShareListResult result, String updatedCookie})>>{};
  final LinkedHashMap<
      String,
      ({BaiduShareFile file, String dirPath, int expiresAtMs})>
      _transferredFileCache = LinkedHashMap<
          String, ({BaiduShareFile file, String dirPath, int expiresAtMs})>();

  static ({String surl, String passcode})? parseShareUrl(String url) {
    final trimmed = url
        .trim()
        .replaceAll('&amp;', '&')
        .replaceAll(r'\/', '/')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\u002f', '/')
        .replaceAll(r'\u002F', '/');
    var surl = '';
    final m1 = _shareUrlRegex.firstMatch(trimmed);
    if (m1 != null) {
      surl = m1.group(1) ?? '';
    } else {
      final m2 = _shareInitRegex.firstMatch(trimmed);
      if (m2 != null) {
        final raw = m2.group(1) ?? '';
        if (raw.isNotEmpty) {
          surl = raw.startsWith('1') ? raw : '1$raw';
        }
      }
    }
    if (surl.isEmpty) return null;

    final pwdMatch = _pwdParamRegex.firstMatch(trimmed);
    final passcode = pwdMatch?.group(1) ?? '';
    return (surl: surl, passcode: passcode);
  }

  static String shortSurlForApi(String surl) {
    final s = surl.trim();
    if (s.startsWith('1') && s.length > 1) {
      return s.substring(1);
    }
    return s;
  }

  static String canonicalSurlForUrl(String surl) {
    final s = surl.trim();
    if (s.isEmpty) return s;
    return s.startsWith('1') ? s : '1$s';
  }

  /// Preserves an already percent-encoded `randsk` from Baidu `/share/verify`
  /// without double-encoding (`%252B`), encoding only if raw.
  static String formatBdclndCookieValue(String randsk) {
    final trimmed = randsk.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.contains('%') ? trimmed : Uri.encodeComponent(trimmed);
  }

  /// Decodes Baidu's `randsk` (or `BDCLND` cookie value) into raw `sekey`.
  static String decodeRandskToSekey(String randsk) {
    final trimmed = randsk.trim();
    if (trimmed.isEmpty) return '';
    try {
      return Uri.decodeComponent(trimmed);
    } catch (_) {
      return trimmed;
    }
  }

  static String _extractCookiePair(String cookie, String name) {
    final target = name.toLowerCase();
    for (final part in cookie.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      if (part.substring(0, idx).trim().toLowerCase() == target) {
        return part.substring(idx + 1).trim();
      }
    }
    return '';
  }

  /// Retains only share-scoped anonymous session cookies (`BAIDUID`,
  /// `BAIDUID_BFESS`, `BDCLND`, `PANPSC`, `csrfToken`) and strips logged-in
  /// account credentials (`BDUSS`, `STOKEN`, etc.) so share APIs that return
  /// `9019` under account risk control can retry cleanly as an anonymous guest.
  static String stripAuthCookiesForShare(String cookie) {
    const allowed = {
      'baiduid',
      'baiduid_bfess',
      'bdclnd',
      'panpsc',
      'csrftoken',
    };
    final kept = <String>[];
    for (final part in normalizeCookieInput(cookie).split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final k = part.substring(0, idx).trim();
      final v = part.substring(idx + 1).trim();
      if (allowed.contains(k.toLowerCase()) && v.isNotEmpty) {
        kept.add('$k=$v');
      }
    }
    return kept.join('; ');
  }

  static Map<String, String> originalHeadersFor(
    String cookie, {
    String? userAgent,
  }) =>
      {
        'Cookie': cookie.trim(),
        'User-Agent': (userAgent != null && userAgent.trim().isNotEmpty)
            ? userAgent.trim()
            : netdiskUserAgent,
        'Referer': _diskReferer,
      };

  /// Ranks and deduplicates `baidupcs.com` CDN mirror URLs:
  /// - Always deprioritizes throttled `qdall*.baidupcs.com` nodes (dropping them
  ///   whenever at least one non-`qdall` high-speed CDN node is available).
  /// - Prefers regional telecom/unicom/mobile/BGP nodes (`bd-*`, `xad*`,
  ///   `bjdd*`, `xafj*`, `gz*`, etc.) ahead of `allall*`, deduplicating hosts
  ///   first so striped workers spread evenly across distinct servers.
  static List<String> rankPcsDownloadMirrors(List<String> rawUrls) {
    final cleaned = <String>[];
    final seenUrl = <String>{};
    for (final raw in rawUrls) {
      final u = raw.trim();
      if (u.isEmpty || (!u.startsWith('http://') && !u.startsWith('https://'))) {
        continue;
      }
      if (seenUrl.add(u)) {
        cleaned.add(u);
      }
    }
    if (cleaned.length <= 1) return cleaned;

    int tierForHost(String host) {
      final h = host.toLowerCase();
      if (h.startsWith('qdall')) return 2; // Globally throttled (~190 KB/s/conn)
      if (h.startsWith('allall')) return 1; // Shared BGP fallback
      return 0; // High-speed regional/carrier CDN nodes (bd-*, xad*, bjdd*, etc.)
    }

    final indexed = cleaned.asMap().entries.map((e) {
      final host = (Uri.tryParse(e.value)?.host ?? '').toLowerCase();
      return (
        idx: e.key,
        url: e.value,
        host: host,
        tier: tierForHost(host),
      );
    }).toList();

    final hasNonQdall = indexed.any((e) => e.tier < 2);
    final filtered =
        hasNonQdall ? indexed.where((e) => e.tier < 2).toList() : indexed;

    filtered.sort((a, b) {
      final t = a.tier.compareTo(b.tier);
      return t != 0 ? t : a.idx.compareTo(b.idx);
    });

    // Emit distinct hosts first so round-robin stripes across unique CDN nodes,
    // then append any alternate paths on already-seen hosts.
    final primaryByHost = <String>[];
    final secondaryByHost = <String>[];
    final seenHosts = <String>{};
    for (final item in filtered) {
      if (item.host.isNotEmpty && seenHosts.add(item.host)) {
        primaryByHost.add(item.url);
      } else {
        secondaryByHost.add(item.url);
      }
    }
    return [...primaryByHost, ...secondaryByHost];
  }

  static Map<String, String> hlsHeadersFor(String cookie) => {
        'Cookie': cookie.trim(),
        'Referer': _diskReferer,
        'Origin': _panOrigin,
        'User-Agent': HttpClient.desktopUserAgent,
      };

  /// Cleans user-pasted Cookie strings (strips `Cookie:` prefix and newlines).
  static String normalizeCookieInput(String raw) {
    var cleaned = raw.contains('\n') || raw.contains('\r')
        ? raw.replaceAll(_cookieNewlineRegex, '; ').trim()
        : raw.trim();
    if (cleaned.length >= 7 &&
        cleaned.substring(0, 7).toLowerCase() == 'cookie:') {
      cleaned = cleaned.substring(7).trim();
    }
    return cleaned;
  }

  static bool hasBduss(String cookie) => _bdussRegex.hasMatch(cookie);

  static String sanitizeSeriesFolderName(String raw) {
    final cleaned = TitleCleaner.cleanTitle(raw)
        .replaceAll(_invalidFolderCharsRegex, '_')
        .trim();
    if (cleaned.isEmpty) return 'default';
    return cleaned.length > 48 ? cleaned.substring(0, 48).trim() : cleaned;
  }

  /// Builds a collision-free ASCII `/Kineo_Temp` subfolder name scoped strictly
  /// to a single cloud share file (`surl` + `fsId`), preventing different shows,
  /// shares, or quality/season folders with generic filenames like `11.mkv` or
  /// `01.mp4` from ever colliding and replaying a previously watched video.
  static String buildScopedTempFolderName({
    required String surl,
    required String fsId,
    String shareId = '',
    bool isSubtitle = false,
  }) {
    final prefix = isSubtitle ? 'sub' : 'v';
    final rawShare = shortSurlForApi(canonicalSurlForUrl(surl))
        .replaceAll(_nonAsciiFolderCharsRegex, '');
    final fallbackShare =
        shareId.trim().replaceAll(_nonAsciiFolderCharsRegex, '');
    final shareToken = rawShare.isNotEmpty
        ? rawShare
        : (fallbackShare.isNotEmpty ? fallbackShare : 'share');
    final fileToken = fsId.trim().replaceAll(_nonAsciiFolderCharsRegex, '');
    final rawName = fileToken.isNotEmpty
        ? '${prefix}_${shareToken}_$fileToken'
        : '${prefix}_$shareToken';
    if (rawName.length <= 48) return rawName;
    final digest = _stableHexHash('$shareToken|$fileToken');
    if (fileToken.isEmpty) {
      final maxShare = (48 - prefix.length - digest.length - 2).clamp(4, shareToken.length);
      return '${prefix}_${shareToken.substring(0, maxShare)}_$digest';
    }
    final availableForShare = 48 - prefix.length - fileToken.length - digest.length - 3;
    if (availableForShare >= 4) {
      final trimmedShare = shareToken.substring(0, min(availableForShare, shareToken.length));
      return '${prefix}_${trimmedShare}_${fileToken}_$digest';
    }
    final fallback = '${prefix}_${fileToken}_$digest';
    return fallback.length <= 48 ? fallback : '${prefix}_$digest';
  }

  static String _stableHexHash(String input) {
    var hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  // ---------------------------------------------------------------------------
  // 1. Zero-AppKey Official QR Login & Account (`vip_type`) Verification
  // ---------------------------------------------------------------------------

  Future<BaiduQrSession> createQrLoginSession() async {
    final gid = _generateGid();
    final tt = DateTime.now().millisecondsSinceEpoch;
    final url =
        'https://passport.baidu.com/v2/api/getqrcode'
        '?lp=pc&qrloginfrom=pc&gid=$gid&apiver=v3&tt=$tt&tpl=netdisk';
    final res = await _http.getResponse(
      url,
      headers: const {
        'Referer': 'https://pan.baidu.com/',
      },
    );
    final baiduidCookie = HttpClient.mergeSetCookieHeaders(
      res.headers['set-cookie'],
    );
    final json = HttpClient.decodeLenientJson(res.data ?? '');
    if (json is! Map) {
      throw const BaiduDriveException('百度网盘登录二维码接口返回格式异常');
    }
    final errno = _toInt(json['errno'], fallback: -1);
    final sign = (json['sign'] ?? '').toString().trim();
    final rawImgUrl = (json['imgurl'] ?? '').toString().trim();
    if (errno != 0 || sign.isEmpty || rawImgUrl.isEmpty) {
      final msg = (json['errmsg'] ?? json['prompt'] ?? '获取百度网盘二维码失败').toString();
      throw BaiduDriveException(msg);
    }

    final qrImageUrl = rawImgUrl.startsWith('http://') ||
            rawImgUrl.startsWith('https://')
        ? rawImgUrl
        : 'https://$rawImgUrl';

    return BaiduQrSession(
      sign: sign,
      qrImageUrl: qrImageUrl,
      gid: gid,
      baiduidCookie: baiduidCookie,
    );
  }

  Future<BaiduQrPollResult> pollQrLogin(BaiduQrSession session) async {
    final tt = DateTime.now().millisecondsSinceEpoch;
    final urls = [
      'https://passport.baidu.com/channel/unicast'
          '?channel_id=${Uri.encodeQueryComponent(session.sign)}'
          '&gid=${Uri.encodeQueryComponent(session.gid)}'
          '&tpl=netdisk&_sdkFrom=1&apiver=v3&tt=$tt',
      'https://channel.v3.baidu.com/v2/api/unicast'
          '?channel_id=${Uri.encodeQueryComponent(session.sign)}'
          '&gid=${Uri.encodeQueryComponent(session.gid)}'
          '&tpl=netdisk&apiver=v3&tt=$tt',
    ];

    dynamic json;
    Object? lastErr;
    for (final url in urls) {
      try {
        final raw = await _http.getText(
          url,
          headers: {
            'Referer': 'https://pan.baidu.com/',
            if (session.baiduidCookie.isNotEmpty)
              'Cookie': session.baiduidCookie,
          },
          receiveTimeout: const Duration(seconds: 4),
        );
        json = _decodeJsonOrJsonp(raw);
        if (json is Map) break;
      } on DioException catch (e) {
        if (e.type == DioExceptionType.receiveTimeout) {
          return const BaiduQrPollResult(
            status: BaiduQrStatus.pending,
            message: '请使用手机百度 / 百度网盘 App 扫码',
          );
        }
        lastErr = e;
      } catch (e) {
        lastErr = e;
      }
    }

    if (json is! Map) {
      return BaiduQrPollResult(
        status: BaiduQrStatus.error,
        message: lastErr != null ? '轮询百度登录状态失败: $lastErr' : '百度扫码状态响应格式异常',
      );
    }

    final errno = _toInt(json['errno'], fallback: -1);
    if (errno == 1) {
      return const BaiduQrPollResult(
        status: BaiduQrStatus.pending,
        message: '请使用手机百度 / 百度网盘 App 扫码',
      );
    }
    if (errno == 2) {
      return const BaiduQrPollResult(
        status: BaiduQrStatus.expired,
        message: '二维码已过期，请刷新重试',
      );
    }
    if (errno != 0) {
      return BaiduQrPollResult(
        status: BaiduQrStatus.error,
        message: (json['errmsg'] ?? '扫码状态异常 ($errno)').toString(),
      );
    }

    final channelV = _parseChannelV(json['channel_v']);
    if (channelV == null || channelV.isEmpty) {
      return const BaiduQrPollResult(
        status: BaiduQrStatus.pending,
        message: '请使用手机百度 / 百度网盘 App 扫码',
      );
    }

    final vStatus = _toInt(channelV['status'], fallback: -1);
    if (vStatus == 1) {
      return const BaiduQrPollResult(
        status: BaiduQrStatus.scanned,
        message: '已扫码，请在手机上点击确认登录',
      );
    }
    if (vStatus == 2 || vStatus == 3) {
      return const BaiduQrPollResult(
        status: BaiduQrStatus.expired,
        message: '二维码已失效，请刷新重试',
      );
    }
    if (vStatus == 0) {
      final bdussToken = (channelV['v'] ?? '').toString().trim();
      if (bdussToken.isEmpty) {
        return const BaiduQrPollResult(
          status: BaiduQrStatus.error,
          message: '确认成功但未返回登录凭证',
        );
      }
      final cookie = await _exchangeBdussTokenForCookie(
        bdussToken,
        baiduidCookie: session.baiduidCookie,
      );
      if (!hasBduss(cookie)) {
        return const BaiduQrPollResult(
          status: BaiduQrStatus.error,
          message: '换取百度网盘 BDUSS 失败',
        );
      }
      return BaiduQrPollResult(
        status: BaiduQrStatus.confirmed,
        cookie: cookie,
        message: '百度网盘扫码登录成功',
      );
    }

    return const BaiduQrPollResult(
      status: BaiduQrStatus.pending,
      message: '请使用手机百度 / 百度网盘 App 扫码',
    );
  }

  Future<String> _exchangeBdussTokenForCookie(
    String bdussToken, {
    String baiduidCookie = '',
  }) async {
    final tt = DateTime.now().millisecondsSinceEpoch;
    final url =
        'https://passport.baidu.com/v3/login/main/qrbdusslogin'
        '?v=$tt&bduss=${Uri.encodeQueryComponent(bdussToken)}'
        '&u=${Uri.encodeQueryComponent(_diskReferer)}'
        '&loginVersion=v4&qrcode=1&tpl=netdisk&apiver=v3&tt=$tt';
    final res = await _http.getResponse(
      url,
      headers: {
        'Referer': 'https://pan.baidu.com/',
        if (baiduidCookie.isNotEmpty) 'Cookie': baiduidCookie,
      },
    );
    var cookie = HttpClient.mergeSetCookieHeaders(
      res.headers['set-cookie'],
      existingCookie: baiduidCookie,
    );

    // Exchange SSO BDUSS for pan.baidu.com's own `STOKEN` / `PANPSC` via
    // passport `auth?return_type=5&tpl=netdisk`, then warm `gettemplatevariable`.
    if (cookie.isNotEmpty) {
      cookie = await _refreshNetdiskAuthCookie(cookie);
      try {
        final tplRes = await _http.getResponse(
          'https://pan.baidu.com/api/gettemplatevariable'
          '?fields=${Uri.encodeQueryComponent('["bdstoken","token","uk","isdocuser","servertime"]')}'
          '&channel=chunlei&web=1&app_id=250528&clienttype=0',
          headers: hlsHeadersFor(cookie),
        );
        cookie = HttpClient.mergeSetCookieHeaders(
          tplRes.headers['set-cookie'],
          existingCookie: cookie,
        );
      } catch (_) {
        // Keep cookies already collected from qrbdusslogin / auth.
      }
    }
    return cookie;
  }

  Future<({String cookie, String body, String finalUrl})>
      _collectCookiesAlongRedirects(
    String startUrl, {
    required String initialCookie,
    int maxHops = 6,
  }) async {
    var cookie = normalizeCookieInput(initialCookie);
    var currentUrl = startUrl;
    var body = '';

    for (var hop = 0; hop <= maxHops; hop++) {
      final res = await _http.getResponse(
        currentUrl,
        followRedirects: false,
        validateStatus: (s) => s != null && s < 400,
        headers: {
          if (cookie.isNotEmpty) 'Cookie': cookie,
          'Referer': _diskReferer,
        },
      );
      cookie = HttpClient.mergeSetCookieHeaders(
        res.headers['set-cookie'],
        existingCookie: cookie,
      );
      final status = res.statusCode ?? 200;
      if (status >= 300 && status < 400) {
        final loc = (res.headers.value('location') ?? '').trim();
        if (loc.isEmpty) break;
        final nextUrl = Uri.parse(currentUrl).resolve(loc).toString();
        final lowerNext = nextUrl.toLowerCase();
        if (lowerNext.contains('/login') &&
            !lowerNext.contains('/v3/login/api/auth')) {
          break;
        }
        currentUrl = nextUrl;
        continue;
      }
      body = res.data ?? '';
      break;
    }

    return (cookie: cookie, body: body, finalUrl: currentUrl);
  }

  /// Exchanges passport `BDUSS` for `pan.baidu.com`-scoped `STOKEN` / `PANPSC`.
  Future<String> _refreshNetdiskAuthCookie(String cookie) async {
    final clean = normalizeCookieInput(cookie);
    if (clean.isEmpty || !hasBduss(clean)) return clean;
    try {
      final authUrl =
          'https://passport.baidu.com/v3/login/api/auth/'
          '?return_type=5&tpl=netdisk'
          '&u=${Uri.encodeQueryComponent(_diskReferer)}';
      final result = await _collectCookiesAlongRedirects(
        authUrl,
        initialCookie: clean,
        maxHops: 6,
      );
      return result.cookie;
    } catch (_) {
      return clean;
    }
  }

  void _invalidateCookieCaches(String cookie) {
    final clean = normalizeCookieInput(cookie);
    _bdstokenCache.remove(clean);
    _accountCache.remove(clean);
  }

  Future<({String bdstoken, String cookie})> _fetchBdstokenAndCookie(
    String cookie, {
    bool forceRefresh = false,
  }) async {
    final initialClean = normalizeCookieInput(cookie);
    if (initialClean.isEmpty) return (bdstoken: '', cookie: initialClean);

    if (forceRefresh) {
      _bdstokenCache.remove(initialClean);
    } else {
      final hit = _bdstokenCache.remove(initialClean);
      if (hit != null &&
          hit.expiresAtMs > DateTime.now().millisecondsSinceEpoch) {
        _bdstokenCache[initialClean] = hit;
        return (bdstoken: hit.bdstoken, cookie: hit.cookie);
      }
      final inflight = _inFlightBdstoken[initialClean];
      if (inflight != null) return inflight;
    }

    final future = _doFetchBdstokenAndCookie(initialClean);
    _inFlightBdstoken[initialClean] = future;
    try {
      final res = await future;
      if (res.bdstoken.isNotEmpty) {
        final exp = DateTime.now().millisecondsSinceEpoch + _tokenCacheTtlMs;
        while (_bdstokenCache.length >= 16) {
          _bdstokenCache.remove(_bdstokenCache.keys.first);
        }
        _bdstokenCache[initialClean] = (
          bdstoken: res.bdstoken,
          cookie: res.cookie,
          expiresAtMs: exp,
        );
        if (res.cookie != initialClean && res.cookie.isNotEmpty) {
          _bdstokenCache[res.cookie] = (
            bdstoken: res.bdstoken,
            cookie: res.cookie,
            expiresAtMs: exp,
          );
        }
      }
      return res;
    } finally {
      _inFlightBdstoken.remove(initialClean);
    }
  }

  Future<({String bdstoken, String cookie})> _doFetchBdstokenAndCookie(
    String activeCookie,
  ) async {
    Future<(int errno, String token)> queryTemplate(String c) async {
      try {
        final json = await _http.getJson(
          'https://pan.baidu.com/api/gettemplatevariable'
          '?fields=${Uri.encodeQueryComponent('["bdstoken","token","uk"]')}'
          '&channel=chunlei&web=1&app_id=250528&clienttype=0',
          headers: hlsHeadersFor(c),
        );
        if (json is Map) {
          final errno = _toInt(json['errno'], fallback: -1);
          final result = json['result'];
          if (errno == 0 && result is Map) {
            final token = (result['bdstoken'] ?? '').toString().trim();
            if (token.isNotEmpty) return (0, token);
          }
          return (errno, '');
        }
      } catch (_) {}
      return (-1, '');
    }

    var (tplErrno, tplToken) = await queryTemplate(activeCookie);
    if (tplToken.isNotEmpty) {
      return (bdstoken: tplToken, cookie: activeCookie);
    }

    // `errno == -6` on `gettemplatevariable` happens when cookie only carries
    // passport SSO `STOKEN` rather than `pan.baidu.com` `STOKEN`; refresh SSO.
    if (tplErrno == -6 && hasBduss(activeCookie)) {
      final refreshed = await _refreshNetdiskAuthCookie(activeCookie);
      if (refreshed != activeCookie) {
        activeCookie = refreshed;
        final retry = await queryTemplate(activeCookie);
        if (retry.$2.isNotEmpty) {
          return (bdstoken: retry.$2, cookie: activeCookie);
        }
      }
    }

    // Fallback 1: `/api/loginStatus` returns `login_info.bdstoken`.
    try {
      final loginJson = await _http.getJson(
        'https://pan.baidu.com/api/loginStatus'
        '?clienttype=0&app_id=250528&web=1&channel=chunlei',
        headers: hlsHeadersFor(activeCookie),
      );
      if (loginJson is Map && _toInt(loginJson['errno'], fallback: -1) == 0) {
        final info = loginJson['login_info'];
        if (info is Map) {
          final token = (info['bdstoken'] ?? '').toString().trim();
          if (token.isNotEmpty) {
            return (bdstoken: token, cookie: activeCookie);
          }
        }
      }
    } catch (_) {}

    // Fallback 2: `pan.baidu.com/disk/main` HTML `"bdstoken":"..."`.
    try {
      final page = await _collectCookiesAlongRedirects(
        'https://pan.baidu.com/disk/main',
        initialCookie: activeCookie,
        maxHops: 4,
      );
      activeCookie = page.cookie;
      final match = _htmlBdstokenRegex.firstMatch(page.body);
      if (match != null) {
        final token = (match.group(1) ?? '').trim();
        if (token.isNotEmpty) {
          return (bdstoken: token, cookie: activeCookie);
        }
      }
    } catch (_) {}

    return (bdstoken: '', cookie: activeCookie);
  }

  Future<String> fetchBdstoken(String cookie) async {
    final res = await _fetchBdstokenAndCookie(cookie);
    return res.bdstoken;
  }

  /// Pure parser for Baidu `xpan/nas?method=uinfo` + optional `api/quota` JSON.
  static CloudAccountInfo? parseUinfoResponse(
    dynamic uinfoJson, {
    dynamic quotaJson,
  }) {
    if (uinfoJson is! Map) return null;
    final errno = _toInt(uinfoJson['errno'], fallback: 0);
    if (errno != 0) return null;

    final nickname = (uinfoJson['netdisk_name'] ??
            uinfoJson['baidu_name'] ??
            uinfoJson['uname'] ??
            '')
        .toString()
        .trim();
    final hasVipField = uinfoJson.containsKey('vip_type');
    if (nickname.isEmpty && !hasVipField) return null;

    final vipType = _toInt(uinfoJson['vip_type'], fallback: 0);
    var totalBytes = 0;
    var usedBytes = 0;
    if (quotaJson is Map && _toInt(quotaJson['errno'], fallback: -1) == 0) {
      totalBytes = _toInt(quotaJson['total']);
      usedBytes = _toInt(quotaJson['used']);
    }

    return CloudAccountInfo(
      nickname: nickname.isNotEmpty ? nickname : '百度网盘用户',
      totalBytes: totalBytes,
      usedBytes: usedBytes,
      isVip: vipType >= 1,
      vipType: vipType,
    );
  }

  Future<CloudAccountInfo?> verifyCookie(String cookie) async {
    final clean = normalizeCookieInput(cookie);
    if (clean.isEmpty) return null;

    final now = DateTime.now().millisecondsSinceEpoch;
    final hit = _accountCache.remove(clean);
    if (hit != null && hit.expiresAtMs > now) {
      _accountCache[clean] = hit;
      return hit.info;
    }
    final inflight = _inFlightAccount[clean];
    if (inflight != null) return inflight;

    final future = () async {
      try {
        // Fetch uinfo (`vip_type`) and quota concurrently instead of serially.
        final results = await Future.wait<dynamic>([
          _http.getJson(
            'https://pan.baidu.com/rest/2.0/xpan/nas?method=uinfo',
            headers: {
              'Cookie': clean,
              'Referer': _diskReferer,
              'User-Agent': netdiskUserAgent,
            },
          ),
          _http
              .getJson(
                'https://pan.baidu.com/api/quota?checkexpire=1&checkfree=1',
                headers: hlsHeadersFor(clean),
              )
              .catchError((Object _) => null),
        ]);
        final info = parseUinfoResponse(results[0], quotaJson: results[1]);
        if (info != null) {
          if (_accountCache.length >= 16) {
            _accountCache.remove(_accountCache.keys.first);
          }
          _accountCache[clean] = (
            info: info,
            expiresAtMs:
                DateTime.now().millisecondsSinceEpoch + _accountCacheTtlMs,
          );
        }
        return info;
      } catch (_) {
        return null;
      }
    }();

    _inFlightAccount[clean] = future;
    try {
      return await future;
    } finally {
      _inFlightAccount.remove(clean);
    }
  }

  // ---------------------------------------------------------------------------
  // 2. Share Verification (`BDCLND`) & Recursive Video Listing
  // ---------------------------------------------------------------------------

  Future<({
    String cookie,
    String shareId,
    String uk,
    String bdstoken,
    List<BaiduShareFile> inlineFiles,
    List<BaiduShareFile> inlineSubtitles,
    List<String> subDirs,
  })> _warmupSharePage(
    String surl, {
    String cookie = '',
    bool preserveExistingAuthOnAnonFallback = true,
  }) async {
    final clean = normalizeCookieInput(cookie);
    final canonicalSurl = canonicalSurlForUrl(surl);
    final shortSurl = shortSurlForApi(surl);

    Future<({String cookie, String body, String finalUrl})> fetchSafe(
      String startUrl,
      String c,
    ) async {
      try {
        return await _collectCookiesAlongRedirects(
          startUrl,
          initialCookie: c,
          maxHops: 5,
        );
      } catch (_) {
        return (cookie: c, body: '', finalUrl: startUrl);
      }
    }

    var page = await fetchSafe(
      'https://pan.baidu.com/s/$canonicalSurl',
      clean,
    );
    var mergedCookie = page.cookie;

    // If user cookies caused a redirect straight to `/login`, retry cleanly
    // without account auth tokens (keeping `BAIDUID` + `BDCLND`) so we harvest
    // `locals.mset` and share cookies without triggering login loops.
    if (page.body.isEmpty ||
        page.finalUrl.toLowerCase().contains('/login')) {
      final anonSeed = stripAuthCookiesForShare(mergedCookie);
      final target = _extractCookiePair(anonSeed, 'BDCLND').isNotEmpty
          ? 'https://pan.baidu.com/s/$canonicalSurl'
          : 'https://pan.baidu.com/share/init?surl=$shortSurl';
      final anonPage = await fetchSafe(target, anonSeed);
      if (preserveExistingAuthOnAnonFallback) {
        mergedCookie = HttpClient.mergeSetCookieHeaders(
          anonPage.cookie
              .split(';')
              .map((e) => e.trim())
              .where((e) => e.contains('='))
              .toList(),
          existingCookie: mergedCookie,
        );
      } else {
        mergedCookie = anonPage.cookie;
      }
      if (anonPage.body.isNotEmpty) {
        page = (
          cookie: mergedCookie,
          body: anonPage.body,
          finalUrl: anonPage.finalUrl,
        );
      }
    }

    final parsed = parseInlineSharePageHtml(page.body);
    return (
      cookie: mergedCookie,
      shareId: parsed.shareId,
      uk: parsed.uk,
      bdstoken: parsed.bdstoken,
      inlineFiles: parsed.files,
      inlineSubtitles: parsed.subtitles,
      subDirs: parsed.subDirs,
    );
  }

  /// Extracts `shareid`, `uk`, `bdstoken`, video files, subtitles, and
  /// subdirectory paths embedded in Baidu share HTML (`locals.mset({...})` /
  /// `yunData.setData({...})`).
  static ({
    String shareId,
    String uk,
    String bdstoken,
    List<BaiduShareFile> files,
    List<BaiduShareFile> subtitles,
    List<String> subDirs,
  }) parseInlineSharePageHtml(String html) {
    if (html.trim().isEmpty) {
      return (
        shareId: '',
        uk: '',
        bdstoken: '',
        files: const [],
        subtitles: const [],
        subDirs: const [],
      );
    }
    var shareId = '';
    var uk = '';
    var bdstoken = '';
    final files = <BaiduShareFile>[];
    final subtitles = <BaiduShareFile>[];
    final subDirs = <String>[];

    for (final pattern in _inlineHtmlJsonPatterns) {
      for (final match in pattern.allMatches(html)) {
        final rawJson = match.group(1);
        if (rawJson == null || rawJson.isEmpty) continue;
        try {
          final decoded = HttpClient.decodeLenientJson(rawJson);
          if (decoded is! Map) continue;
          if (shareId.isEmpty) {
            shareId = (decoded['shareid'] ?? decoded['share_id'] ?? '')
                .toString()
                .trim();
          }
          if (bdstoken.isEmpty) {
            bdstoken = (decoded['bdstoken'] ?? '').toString().trim();
          }
          if (uk.isEmpty) {
            // In `locals.mset`, `uk` is the *logged-in viewer* (`loginstate == 1`),
            // whereas the share owner's UK is `share_uk` / `author_uk`!
            final ownerUk =
                (decoded['share_uk'] ?? decoded['author_uk'] ?? '')
                    .toString()
                    .trim();
            if (ownerUk.isNotEmpty && ownerUk != '0') {
              uk = ownerUk;
            } else if (_toInt(decoded['loginstate'], fallback: 0) == 0 &&
                (decoded['file_list'] is List ||
                    (decoded['file_list'] is Map &&
                        (decoded['file_list'] as Map)['list'] is List))) {
              final anonUk = (decoded['uk'] ?? '').toString().trim();
              if (anonUk.isNotEmpty && anonUk != '0') uk = anonUk;
            }
          }
          final fileList = decoded['file_list'] ??
              (decoded['file_list'] is Map
                  ? (decoded['file_list'] as Map)['list']
                  : null);
          final entries = fileList is List
              ? fileList
              : (fileList is Map && fileList['list'] is List
                  ? fileList['list'] as List
                  : const []);
          for (final item in entries) {
            if (item is! Map) continue;
            final fsId = (item['fs_id'] ?? '').toString().trim();
            final fileName =
                (item['server_filename'] ?? item['filename'] ?? '')
                    .toString()
                    .trim();
            final path = (item['path'] ?? '').toString().trim();
            final size = _toInt(item['size']);
            final isDir = _toInt(item['isdir']) == 1;
            if (fsId.isEmpty) continue;
            if (isDir && path.isNotEmpty) {
              if (!subDirs.contains(path)) subDirs.add(path);
            } else if (!isDir && QuarkDriveEngine.isVideoFileName(fileName)) {
              files.add(
                BaiduShareFile(
                  fsId: fsId,
                  fileName: fileName,
                  path: path,
                  size: size,
                ),
              );
            } else if (!isDir &&
                CloudSubtitleMatcher.isSubtitleFileName(fileName)) {
              subtitles.add(
                BaiduShareFile(
                  fsId: fsId,
                  fileName: fileName,
                  path: path,
                  size: size,
                ),
              );
            }
          }
        } catch (_) {
          // Ignore malformed inline script blobs.
        }
      }
    }
    return (
      shareId: shareId,
      uk: uk,
      bdstoken: bdstoken,
      files: files,
      subtitles: subtitles,
      subDirs: subDirs,
    );
  }

  Future<({String cookie, String sekey})> _verifyShareSession({
    required String surl,
    required String passcode,
    String cookie = '',
  }) async {
    final shortSurl = shortSurlForApi(surl);
    var activeCookie = normalizeCookieInput(cookie);
    var existingBdclnd = _extractCookiePair(activeCookie, 'BDCLND');
    var sekey = decodeRandskToSekey(existingBdclnd);

    if (passcode.trim().isEmpty) {
      return (cookie: activeCookie, sekey: sekey);
    }

    final tt = DateTime.now().millisecondsSinceEpoch;
    final res = await _http.postResponse(
      'https://pan.baidu.com/share/verify'
      '?surl=${Uri.encodeQueryComponent(shortSurl)}'
      '&t=$tt&channel=chunlei&web=1&app_id=250528&clienttype=0',
      contentType: Headers.formUrlEncodedContentType,
      headers: {
        'Referer': 'https://pan.baidu.com/share/init?surl=$shortSurl',
        'Origin': _panOrigin,
        if (activeCookie.isNotEmpty) 'Cookie': activeCookie,
      },
      data: {
        'pwd': passcode.trim(),
        'vcode': '',
        'vcode_str': '',
      },
    );

    activeCookie = HttpClient.mergeSetCookieHeaders(
      res.headers['set-cookie'],
      existingCookie: activeCookie,
    );

    final json = HttpClient.decodeLenientJson(res.data ?? '');
    if (json is! Map) {
      throw const BaiduDriveException('[验证提取码] 百度网盘提取码校验响应格式异常');
    }
    final errno = _toInt(json['errno'], fallback: -1);
    if (errno != 0) {
      throw BaiduDriveException(
        '[验证提取码] ${_mapBaiduErrno(errno, fallback: '提取码错误或分享已失效 (errno=$errno)')}',
      );
    }

    final randsk = (json['randsk'] ?? '').toString().trim();
    if (randsk.isNotEmpty) {
      sekey = decodeRandskToSekey(randsk);
      final formattedBdclnd = formatBdclndCookieValue(randsk);
      if (formattedBdclnd.isNotEmpty) {
        activeCookie = HttpClient.mergeSetCookieHeaders(
          ['BDCLND=$formattedBdclnd'],
          existingCookie: activeCookie,
        );
      }
    } else if (sekey.isEmpty) {
      existingBdclnd = _extractCookiePair(activeCookie, 'BDCLND');
      sekey = decodeRandskToSekey(existingBdclnd);
    }
    return (cookie: activeCookie, sekey: sekey);
  }

  Future<String> verifySharePasscode({
    required String surl,
    required String passcode,
    String cookie = '',
  }) async {
    final session = await _verifyShareSession(
      surl: surl,
      passcode: passcode,
      cookie: cookie,
    );
    return session.cookie;
  }

  Future<BaiduShareListResult> listShareVideos(
    String surl, {
    String passcode = '',
    String cookie = '',
    Future<void> Function(String updatedCookie)? onCookieUpdated,
  }) async {
    final canonicalSurl = canonicalSurlForUrl(surl);
    final cleanCookie = normalizeCookieInput(cookie);
    final cleanPwd = passcode.trim();
    final cacheKey = '$canonicalSurl|$cleanPwd|${cleanCookie.hashCode}';

    final hit = _shareListCache.remove(cacheKey);
    if (hit != null &&
        hit.expiresAtMs > DateTime.now().millisecondsSinceEpoch) {
      _shareListCache[cacheKey] = hit;
      if (onCookieUpdated != null &&
          hit.updatedCookie.isNotEmpty &&
          hit.updatedCookie != cleanCookie) {
        await onCookieUpdated(hit.updatedCookie);
      }
      return hit.result;
    }

    final inflight = _inFlightShareList[cacheKey];
    if (inflight != null) {
      final shared = await inflight;
      if (onCookieUpdated != null &&
          shared.updatedCookie.isNotEmpty &&
          shared.updatedCookie != cleanCookie) {
        await onCookieUpdated(shared.updatedCookie);
      }
      return shared.result;
    }

    final future = _doListShareVideos(
      canonicalSurl: canonicalSurl,
      passcode: cleanPwd,
      initialCleanCookie: cleanCookie,
    );
    _inFlightShareList[cacheKey] = future;
    try {
      final out = await future;
      if (_shareListCache.length >= 24) {
        _shareListCache.remove(_shareListCache.keys.first);
      }
      _shareListCache[cacheKey] = (
        result: out.result,
        updatedCookie: out.updatedCookie,
        expiresAtMs:
            DateTime.now().millisecondsSinceEpoch + _shareListCacheTtlMs,
      );
      if (onCookieUpdated != null &&
          out.updatedCookie.isNotEmpty &&
          out.updatedCookie != cleanCookie) {
        await onCookieUpdated(out.updatedCookie);
      }
      return out.result;
    } finally {
      _inFlightShareList.remove(cacheKey);
    }
  }

  Future<({BaiduShareListResult result, String updatedCookie})>
      _doListShareVideos({
    required String canonicalSurl,
    required String passcode,
    required String initialCleanCookie,
  }) async {
    final shortSurl = shortSurlForApi(canonicalSurl);

    // 1. Heal passport STOKEN -> pan.baidu.com STOKEN & resolve `bdstoken` up-front
    //    so share-list requests carry valid pan-scoped credentials.
    var activeCookie = initialCleanCookie;
    var bdstoken = '';
    if (activeCookie.isNotEmpty && hasBduss(activeCookie)) {
      final tokenState = await _fetchBdstokenAndCookie(activeCookie);
      bdstoken = tokenState.bdstoken;
      if (tokenState.cookie.isNotEmpty && tokenState.cookie != activeCookie) {
        activeCookie = tokenState.cookie;
      }
    }

    // 2. Warmup `/s/$surl` / `/share/init` for BAIDUID -> verify passcode ->
    //    re-fetch `/s/$surl` WITH `BDCLND` so `locals.mset` renders full share metadata!
    final preWarmup = await _warmupSharePage(canonicalSurl, cookie: activeCookie);
    final verified = await _verifyShareSession(
      surl: canonicalSurl,
      passcode: passcode,
      cookie: preWarmup.cookie,
    );
    var shareCookie = verified.cookie;
    final sekey = verified.sekey;

    var warmup = preWarmup;
    if (passcode.trim().isNotEmpty || preWarmup.inlineFiles.isEmpty) {
      final postWarmup = await _warmupSharePage(
        canonicalSurl,
        cookie: shareCookie,
      );
      warmup = postWarmup;
      shareCookie = postWarmup.cookie;
      if (bdstoken.isEmpty && postWarmup.bdstoken.isNotEmpty) {
        bdstoken = postWarmup.bdstoken;
      }
    }

    final videos = <BaiduShareFile>[];
    final subtitles = <BaiduShareFile>[];
    final visitedDirs = <String>{};
    var shareId = warmup.shareId;
    var uk = warmup.uk;
    var inlineFallbackFiles = warmup.inlineFiles;
    var inlineFallbackSubtitles = warmup.inlineSubtitles;
    var inlineFallbackDirs = warmup.subDirs;
    var useAnonCookie = false;
    var anonShareCookie = stripAuthCookiesForShare(shareCookie);
    int? rootListErrno;
    String rootListErrMsg = '';

    Future<void> refreshAnonInlineShare() async {
      final anonWarm = await _warmupSharePage(
        canonicalSurl,
        cookie: anonShareCookie,
        preserveExistingAuthOnAnonFallback: false,
      );
      if (anonWarm.cookie.isNotEmpty) {
        anonShareCookie = anonWarm.cookie;
      }
      if (shareId.isEmpty && anonWarm.shareId.isNotEmpty) {
        shareId = anonWarm.shareId;
      }
      if (uk.isEmpty && anonWarm.uk.isNotEmpty) {
        uk = anonWarm.uk;
      }
      if (inlineFallbackFiles.isEmpty && anonWarm.inlineFiles.isNotEmpty) {
        inlineFallbackFiles = anonWarm.inlineFiles;
      }
      if (inlineFallbackSubtitles.isEmpty &&
          anonWarm.inlineSubtitles.isNotEmpty) {
        inlineFallbackSubtitles = anonWarm.inlineSubtitles;
      }
      if (inlineFallbackDirs.isEmpty && anonWarm.subDirs.isNotEmpty) {
        inlineFallbackDirs = anonWarm.subDirs;
      }
    }

    late Future<void> Function(
      String dirPath, {
      required bool isRoot,
      int depth,
    }) walkDir;

    Future<({bool ok, int errno, String errMsg, int itemCount})>
        fetchViaEndpoint({
      required bool useWxList,
      required String dirPath,
      required bool isRoot,
      required int currentDepth,
      required int page,
      required int num,
      required bool anonymousMode,
    }) async {
      final cookieToUse = anonymousMode ? anonShareCookie : shareCookie;
      final url = useWxList
          ? 'https://pan.baidu.com/share/wxlist'
          : 'https://pan.baidu.com/share/list';
      final query = useWxList
          ? <String, dynamic>{
              'channel': 'weixin',
              'version': '2.2.2',
              'clienttype': '25',
              'web': '1',
              'shorturl': shortSurl,
              'root': isRoot ? '1' : '0',
              if (!isRoot) 'dir': dirPath,
              if (passcode.trim().isNotEmpty) 'pwd': passcode.trim(),
              if (shareId.isNotEmpty) 'shareid': shareId,
              if (uk.isNotEmpty) 'uk': uk,
              if (sekey.isNotEmpty) 'randsk': sekey,
              'page': '$page',
              'num': '$num',
              'order': 'name',
            }
          : <String, dynamic>{
              'shorturl': shortSurl,
              'root': isRoot ? '1' : '0',
              if (!isRoot) 'dir': dirPath,
              if (shareId.isNotEmpty) 'shareid': shareId,
              if (uk.isNotEmpty) 'uk': uk,
              if (sekey.isNotEmpty) 'sekey': sekey,
              if (!anonymousMode && bdstoken.isNotEmpty) 'bdstoken': bdstoken,
              'page': '$page',
              'num': '$num',
              'order': 'name',
              'desc': '0',
              'web': '1',
              'app_id': '250528',
              'channel': 'chunlei',
              'clienttype': '0',
            };

      final json = await _http.getJson(
        url,
        queryParameters: query,
        headers: {
          'Referer': useWxList
              ? 'https://pan.baidu.com/'
              : 'https://pan.baidu.com/s/$canonicalSurl',
          'X-Requested-With': 'XMLHttpRequest',
          if (cookieToUse.isNotEmpty) 'Cookie': cookieToUse,
        },
      );
      if (json is! Map) {
        return (ok: false, errno: -1, errMsg: '', itemCount: 0);
      }
      final payload =
          (useWxList && json['data'] is Map) ? json['data'] as Map : json;
      final errno = _toInt(payload['errno'] ?? json['errno'], fallback: -1);
      if (errno != 0) {
        final msg =
            (payload['show_msg'] ?? json['show_msg'] ?? payload['errmsg'] ?? '')
                .toString()
                .trim();
        return (ok: false, errno: errno, errMsg: msg, itemCount: 0);
      }

      final apiShareId =
          (payload['share_id'] ?? payload['shareid'] ?? '').toString().trim();
      if (apiShareId.isNotEmpty) {
        shareId = apiShareId;
      }
      final apiUk =
          (payload['share_uk'] ?? payload['uk'] ?? '').toString().trim();
      if (apiUk.isNotEmpty && apiUk != '0') {
        uk = apiUk;
      }

      final list = payload['list'];
      if (list is! List || list.isEmpty) {
        return (ok: true, errno: 0, errMsg: '', itemCount: 0);
      }

      final subDirs = <String>[];
      for (final raw in list) {
        if (raw is! Map) continue;
        final fsId = (raw['fs_id'] ?? '').toString().trim();
        final fileName =
            (raw['server_filename'] ?? raw['filename'] ?? '').toString().trim();
        final path = (raw['path'] ?? '').toString().trim();
        final size = _toInt(raw['size']);
        final isDir = _toInt(raw['isdir']) == 1;
        if (fsId.isEmpty) continue;

        if (isDir && path.isNotEmpty) {
          subDirs.add(path);
        } else if (!isDir && QuarkDriveEngine.isVideoFileName(fileName)) {
          videos.add(
            BaiduShareFile(
              fsId: fsId,
              fileName: fileName,
              path: path,
              size: size,
            ),
          );
        } else if (!isDir &&
            CloudSubtitleMatcher.isSubtitleFileName(fileName)) {
          subtitles.add(
            BaiduShareFile(
              fsId: fsId,
              fileName: fileName,
              path: path,
              size: size,
            ),
          );
        }
      }

      if (subDirs.isNotEmpty &&
          currentDepth + 1 <= _maxDirDepth &&
          visitedDirs.length < _maxVisitedDirs) {
        var cursor = 0;
        Future<void> worker() async {
          while (cursor < subDirs.length) {
            if (visitedDirs.length >= _maxVisitedDirs) break;
            final subPath = subDirs[cursor++];
            await walkDir(subPath, isRoot: false, depth: currentDepth + 1);
          }
        }

        final workerCount = min(_maxParallelDirWalks, subDirs.length);
        await Future.wait([for (var w = 0; w < workerCount; w++) worker()]);
      }
      return (ok: true, errno: 0, errMsg: '', itemCount: list.length);
    }

    walkDir = (
      String dirPath, {
      required bool isRoot,
      int depth = 0,
    }) async {
      if (depth > _maxDirDepth || visitedDirs.length >= _maxVisitedDirs) return;
      final visitKey = isRoot ? '__root__' : dirPath;
      if (!visitedDirs.add(visitKey)) return;

      var page = 1;
      const num = 100;
      while (page <= 10) {
        var step = (ok: false, errno: -1, errMsg: '', itemCount: 0);
        try {
          step = await fetchViaEndpoint(
            useWxList: false,
            dirPath: dirPath,
            isRoot: isRoot,
            currentDepth: depth,
            page: page,
            num: num,
            anonymousMode: useAnonCookie,
          );
        } catch (_) {}

        // On `9019` (need verify) or `-6`, immediately strip `BDUSS`/`STOKEN`
        // into pure share-session cookies (`BAIDUID + BDCLND`) and retry!
        if (!step.ok &&
            !useAnonCookie &&
            (step.errno == 9019 || step.errno == -6)) {
          useAnonCookie = true;
          await refreshAnonInlineShare();
          try {
            step = await fetchViaEndpoint(
              useWxList: false,
              dirPath: dirPath,
              isRoot: isRoot,
              currentDepth: depth,
              page: page,
              num: num,
              anonymousMode: true,
            );
          } catch (_) {}
        }

        if (!step.ok) {
          // Fallback cleanly to Baidu WeChat mini-app endpoint (`/share/wxlist`)
          var wxStep = (ok: false, errno: -1, errMsg: '', itemCount: 0);
          try {
            wxStep = await fetchViaEndpoint(
              useWxList: true,
              dirPath: dirPath,
              isRoot: isRoot,
              currentDepth: depth,
              page: page,
              num: num,
              anonymousMode: useAnonCookie,
            );
          } catch (_) {}

          if (!wxStep.ok &&
              !useAnonCookie &&
              (wxStep.errno == 9019 || wxStep.errno == -6)) {
            useAnonCookie = true;
            await refreshAnonInlineShare();
            try {
              wxStep = await fetchViaEndpoint(
                useWxList: true,
                dirPath: dirPath,
                isRoot: isRoot,
                currentDepth: depth,
                page: page,
                num: num,
                anonymousMode: true,
              );
            } catch (_) {}
          }

          if (wxStep.ok) {
            step = wxStep;
          } else if (isRoot && page == 1 && rootListErrno == null) {
            if (step.errno != -1) {
              rootListErrno = step.errno;
              rootListErrMsg = step.errMsg;
            } else if (wxStep.errno != -1) {
              rootListErrno = wxStep.errno;
              rootListErrMsg = wxStep.errMsg;
            }
          }
        }

        if (!step.ok && isRoot && page == 1 && rootListErrno == null && step.errno != -1) {
          rootListErrno = step.errno;
          rootListErrMsg = step.errMsg;
        }

        if (!step.ok || step.itemCount < num) break;
        page++;
      }
    };

    await walkDir('', isRoot: true);

    // If web/wxlist endpoints returned nothing, fall back to HTML `locals.mset`
    // parsed during `/s/$surl` warmup and walk any inline subdirectories.
    if (videos.isEmpty && inlineFallbackFiles.isNotEmpty) {
      videos.addAll(inlineFallbackFiles);
    }
    if (subtitles.isEmpty && inlineFallbackSubtitles.isNotEmpty) {
      subtitles.addAll(inlineFallbackSubtitles);
    }
    if (videos.isEmpty && inlineFallbackDirs.isNotEmpty) {
      for (final subPath in inlineFallbackDirs) {
        if (visitedDirs.length >= _maxVisitedDirs) break;
        await walkDir(subPath, isRoot: false, depth: 1);
      }
    }

    if (videos.isEmpty && rootListErrno != null && rootListErrno != 0) {
      final errCode = rootListErrno!;
      final detail = switch (errCode) {
        -9 => '分享链接无效、已失效或提取码校验未通过 (errno=-9)',
        -21 => '该百度分享链接已失效、违规或已被取消分享 (errno=-21)',
        -62 => '提取码错误，请核对后重试',
        116 || 117 || 118 => '该百度分享链接已失效或已取消分享',
        9019 => '百度安全校验拦截，已尝试切换匿名凭据仍未通过 (errno=9019)',
        _ => rootListErrMsg.isNotEmpty
            ? '$rootListErrMsg (errno=$errCode)'
            : _mapBaiduErrno(errCode, fallback: '百度分享列表拉取失败 (errno=$errCode)'),
      };
      throw BaiduDriveException('[读取分享列表] $detail');
    }

    // Fallback metadata probe if `share_id`/`uk` were omitted on an edge share.
    if (shareId.isEmpty || uk.isEmpty) {
      try {
        final infoCookie = useAnonCookie ? anonShareCookie : shareCookie;
        final info = await _http.getJson(
          'https://pan.baidu.com/api/shorturlinfo'
          '?shorturl=${Uri.encodeQueryComponent(canonicalSurl)}&root=1',
          headers: {
            'Referer': 'https://pan.baidu.com/s/$canonicalSurl',
            if (infoCookie.isNotEmpty) 'Cookie': infoCookie,
          },
        );
        if (info is Map) {
          shareId = shareId.isNotEmpty
              ? shareId
              : (info['shareid'] ?? info['share_id'] ?? '').toString().trim();
          uk = uk.isNotEmpty ? uk : (info['uk'] ?? '').toString().trim();
        }
      } catch (_) {}
    }

    videos.sort(
      (a, b) => TitleCleaner.naturalEpisodeCompare(a.fileName, b.fileName),
    );
    return (
      result: BaiduShareListResult(
        shareId: shareId,
        uk: uk,
        files: videos,
        subtitles: subtitles,
        shareCookie: useAnonCookie ? anonShareCookie : shareCookie,
        sekey: sekey,
      ),
      updatedCookie: activeCookie,
    );
  }

  // ---------------------------------------------------------------------------
  // 3. `/Kineo_Temp/<series>` Transfer, Auto-Cleanup & Dual-Channel Playback
  // ---------------------------------------------------------------------------

  /// Pure dual-channel decision helper:
  /// - SVIP (`vipType >= 2`) prioritizes original `dlink` (via 8-way Range proxy),
  ///   with official rate-limit-free `M3U8_AUTO_1080` / `720` / `480` fallbacks.
  /// - Free / regular VIP (`vipType < 2`) automatically routes to official
  ///   rate-limit-free `1080P` (`M3U8_AUTO_1080` -> `720P` -> `480P`) HLS proxy,
  ///   while keeping manual `原画` at the tail for user switching.
  static PlayableStream buildDualChannelStream({
    required String title,
    required int vipType,
    required String? originalUrl,
    required String cookie,
    required List<({String type, String label, String url})> hlsCandidates,
    List<String> originalMirrorUrls = const [],
    String? originalUserAgent,
  }) {
    final origHeaders = originalHeadersFor(cookie, userAgent: originalUserAgent);
    final hlsHeaders = hlsHeadersFor(cookie);
    final isSvip = vipType >= 2;
    final rankedMirrors = rankPcsDownloadMirrors([
      ...originalMirrorUrls,
      if (originalUrl != null && originalUrl.trim().isNotEmpty) originalUrl.trim(),
    ]);
    final primaryOrigUrl = rankedMirrors.isNotEmpty
        ? rankedMirrors.first
        : (originalUrl?.trim() ?? '');
    final hasOriginal = primaryOrigUrl.isNotEmpty;

    final hlsVariants = hlsCandidates
        .map(
          (c) => StreamVariant(
            label: c.label,
            url: c.url,
            headers: hlsHeaders,
            useLocalProxy: true,
          ),
        )
        .toList();

    if (isSvip && hasOriginal) {
      final primaryLabel = '自动 · 原画 (SVIP)';
      final variants = <StreamVariant>[
        StreamVariant(
          label: primaryLabel,
          url: primaryOrigUrl,
          headers: origHeaders,
          useLocalProxy: true,
          mirrorUrls: rankedMirrors,
        ),
        ...hlsVariants,
      ];
      return PlayableStream(
        url: primaryOrigUrl,
        headers: origHeaders,
        title: title,
        qualityLabel: primaryLabel,
        variants: variants,
        useLocalProxy: true,
        mirrorUrls: rankedMirrors,
      );
    }

    if (hlsVariants.isNotEmpty) {
      final firstHls = hlsVariants.first;
      final primaryLabel = '自动 · ${firstHls.label}';
      final variants = <StreamVariant>[
        firstHls.copyWith(label: primaryLabel),
        ...hlsVariants.skip(1),
        if (hasOriginal)
          StreamVariant(
            label: '原画',
            url: primaryOrigUrl,
            headers: origHeaders,
            useLocalProxy: true,
            mirrorUrls: rankedMirrors,
          ),
      ];
      return PlayableStream(
        url: firstHls.url,
        headers: firstHls.headers,
        title: title,
        qualityLabel: primaryLabel,
        variants: variants,
        useLocalProxy: true,
      );
    }

    if (hasOriginal) {
      return PlayableStream(
        url: primaryOrigUrl,
        headers: origHeaders,
        title: title,
        qualityLabel: '原画',
        variants: [
          StreamVariant(
            label: '原画',
            url: primaryOrigUrl,
            headers: origHeaders,
            useLocalProxy: true,
            mirrorUrls: rankedMirrors,
          ),
        ],
        useLocalProxy: true,
        mirrorUrls: rankedMirrors,
      );
    }

    throw const BaiduDriveException('[获取播放流] 百度网盘未能获取有效播放流，请检查登录状态或文件权限');
  }

  Future<PlayableStream> resolveDirectStream({
    required String surl,
    required String passcode,
    required String fsId,
    required String fileName,
    required String cookie,
    String shareId = '',
    String uk = '',
    String seriesTitle = '',
    int expectedSize = 0,
    String initialShareCookie = '',
    String initialSekey = '',
    Future<void> Function(String updatedCookie)? onCookieUpdated,
  }) async {
    var activeCookie = normalizeCookieInput(cookie);
    if (activeCookie.isEmpty || !hasBduss(activeCookie)) {
      throw const BaiduDriveException('未绑定有效的百度网盘 Cookie（需包含 BDUSS）');
    }

    var effectiveFsId = fsId.trim();
    var effectiveShareId = shareId.trim();
    var effectiveUk = uk.trim();

    final bdstokenState = await _fetchBdstokenAndCookie(activeCookie);
    var bdstoken = bdstokenState.bdstoken;
    if (bdstokenState.cookie != activeCookie) {
      activeCookie = bdstokenState.cookie;
      if (onCookieUpdated != null) {
        await onCookieUpdated(activeCookie);
      }
    }

    // Seed shareCookie from cached BAIDUID/BDCLND (from expansion) while
    // ensuring live `activeCookie` BDUSS/STOKEN win.
    var shareCookie = activeCookie;
    if (initialShareCookie.trim().isNotEmpty) {
      final shareTokens = initialShareCookie
          .split(';')
          .map((e) => e.trim())
          .where((e) {
            final lower = e.toLowerCase();
            return lower.startsWith('bdclnd=') ||
                lower.startsWith('baiduid=') ||
                lower.startsWith('baiduid_bfess=') ||
                lower.startsWith('panpsc=');
          })
          .toList();
      if (shareTokens.isNotEmpty) {
        shareCookie = HttpClient.mergeSetCookieHeaders(
          shareTokens,
          existingCookie: activeCookie,
        );
      }
    }
    var sekey = initialSekey.trim().isNotEmpty
        ? initialSekey.trim()
        : decodeRandskToSekey(_extractCookiePair(shareCookie, 'BDCLND'));

    if (effectiveShareId.isEmpty ||
        effectiveUk.isEmpty ||
        effectiveFsId.isEmpty) {
      final listed = await listShareVideos(
        surl,
        passcode: passcode,
        cookie: activeCookie,
      );
      effectiveShareId = listed.shareId;
      effectiveUk = listed.uk;
      shareCookie = HttpClient.mergeSetCookieHeaders(
        listed.shareCookie
            .split(';')
            .map((e) => e.trim())
            .where((e) => e.contains('='))
            .toList(),
        existingCookie: activeCookie,
      );
      // Ensure activeCookie's freshly refreshed BDUSS/STOKEN win over stale auth.
      shareCookie = HttpClient.mergeSetCookieHeaders(
        activeCookie
            .split(';')
            .map((e) => e.trim())
            .where((e) {
              final lower = e.toLowerCase();
              return lower.startsWith('bduss=') || lower.startsWith('stoken=');
            })
            .toList(),
        existingCookie: shareCookie,
      );
      sekey = listed.sekey.isNotEmpty
          ? listed.sekey
          : decodeRandskToSekey(_extractCookiePair(shareCookie, 'BDCLND'));
      final matched = _matchShareFile(listed.files, effectiveFsId, fileName);
      if (matched != null) {
        effectiveFsId = matched.fsId;
      }
    } else if (passcode.trim().isNotEmpty && sekey.isEmpty) {
      final warmup = await _warmupSharePage(surl, cookie: activeCookie);
      final verified = await _verifyShareSession(
        surl: surl,
        passcode: passcode,
        cookie: warmup.cookie,
      );
      shareCookie = HttpClient.mergeSetCookieHeaders(
        verified.cookie
            .split(';')
            .map((e) => e.trim())
            .where((e) => e.contains('='))
            .toList(),
        existingCookie: activeCookie,
      );
      sekey = verified.sekey.isNotEmpty ? verified.sekey : sekey;
    }

    if (effectiveShareId.isEmpty ||
        effectiveUk.isEmpty ||
        effectiveFsId.isEmpty) {
      throw const BaiduDriveException('[读取分享列表] 无法获取百度分享元数据 (shareid/uk/fs_id)');
    }

    if (bdstoken.isEmpty) {
      final retryToken = await _fetchBdstokenAndCookie(activeCookie);
      bdstoken = retryToken.bdstoken;
      if (retryToken.cookie != activeCookie) {
        activeCookie = retryToken.cookie;
        if (onCookieUpdated != null) {
          await onCookieUpdated(activeCookie);
        }
      }
    }

    final scopedFolder = buildScopedTempFolderName(
      surl: surl,
      fsId: effectiveFsId,
      shareId: effectiveShareId,
    );
    final requestedSeriesDir = '$tempFolderPath/$scopedFolder';

    final dirInfo = await _ensureTempSeriesDirAndCleanup(
      seriesDirPath: requestedSeriesDir,
      cookie: activeCookie,
      bdstoken: bdstoken,
    );
    final resolvedDestDir = dirInfo.dirPath;
    final transferCacheKey = _transferredFileCacheKey(
      cookie: activeCookie,
      surl: surl,
      fsId: effectiveFsId,
    );

    BaiduShareFile? transferred;
    if (dirInfo.isIsolated) {
      transferred = _pickMatchingFile(
        dirInfo.files,
        fileName: fileName,
        expectedSize: expectedSize,
        allowSingleFileFallback: true,
      );
    } else {
      transferred = _matchVerifiedCachedFileInDir(
        cacheKey: transferCacheKey,
        dirPath: resolvedDestDir,
        files: dirInfo.files,
        expectedSize: expectedSize,
      );
    }

    if (transferred == null) {
      final preExistingConflictingFsIds = <String>{};
      if (!dirInfo.isIsolated) {
        final staleConflicts = dirInfo.files
            .where(
              (item) =>
                  !item.isDir &&
                  QuarkDriveEngine.matchesFileName(item.fileName, fileName),
            )
            .toList();
        if (staleConflicts.isNotEmpty) {
          for (final item in staleConflicts) {
            preExistingConflictingFsIds.add(item.fsId);
          }
          try {
            await _deletePaths(
              staleConflicts
                  .map((e) => e.path)
                  .where((p) => p.isNotEmpty)
                  .toList(),
              activeCookie,
              bdstoken,
            );
          } catch (_) {}
        }
      }

      ({String? targetPath, String? targetFsId}) transferMeta;
      try {
        transferMeta = await _transferShareFile(
          surl: surl,
          shareId: effectiveShareId,
          uk: effectiveUk,
          fsId: effectiveFsId,
          destDirPath: resolvedDestDir,
          shareCookie: shareCookie,
          sekey: sekey,
          bdstoken: bdstoken,
          onSetCookies: (setCookies) async {
            if (setCookies == null || setCookies.isEmpty) return;
            final merged = HttpClient.mergeSetCookieHeaders(
              setCookies,
              existingCookie: activeCookie,
            );
            if (merged.isNotEmpty && merged != activeCookie) {
              activeCookie = merged;
              if (onCookieUpdated != null) {
                await onCookieUpdated(activeCookie);
              }
            }
          },
        );
      } on BaiduDriveException catch (e) {
        // Auto-heal once if `-6` indicates `STOKEN` needs pan SSO refresh.
        if (e.message.contains('errno=-6') || e.message.contains('登录已失效')) {
          _invalidateCookieCaches(activeCookie);
          final healed = await _refreshNetdiskAuthCookie(activeCookie);
          if (healed != activeCookie) {
            activeCookie = healed;
            final healedToken =
                await _fetchBdstokenAndCookie(activeCookie, forceRefresh: true);
            bdstoken = healedToken.bdstoken;
            shareCookie = HttpClient.mergeSetCookieHeaders(
              activeCookie
                  .split(';')
                  .map((x) => x.trim())
                  .where((x) => x.contains('='))
                  .toList(),
              existingCookie: shareCookie,
            );
            if (onCookieUpdated != null) {
              await onCookieUpdated(activeCookie);
            }
            transferMeta = await _transferShareFile(
              surl: surl,
              shareId: effectiveShareId,
              uk: effectiveUk,
              fsId: effectiveFsId,
              destDirPath: resolvedDestDir,
              shareCookie: shareCookie,
              sekey: sekey,
              bdstoken: bdstoken,
            );
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }
      transferred = await _findFileInDir(
        resolvedDestDir,
        fileName,
        activeCookie,
        preferredPath: transferMeta.targetPath,
        preferredFsId: transferMeta.targetFsId,
        expectedSize: expectedSize,
        excludedFsIds: preExistingConflictingFsIds,
        allowSingleFileFallback: dirInfo.isIsolated,
      );
      if (transferred == null) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        transferred = await _findFileInDir(
          resolvedDestDir,
          fileName,
          activeCookie,
          preferredPath: transferMeta.targetPath,
          preferredFsId: transferMeta.targetFsId,
          expectedSize: expectedSize,
          excludedFsIds: preExistingConflictingFsIds,
          allowSingleFileFallback: dirInfo.isIsolated,
        );
      }
    }

    if (transferred == null || transferred.path.isEmpty) {
      throw BaiduDriveException(
        '[获取播放流] 转存后未能在 $resolvedDestDir 找到视频文件，请确认网盘空间是否充足',
      );
    }
    _rememberTransferredFile(
      cacheKey: _transferredFileCacheKey(
        cookie: activeCookie,
        surl: surl,
        fsId: effectiveFsId,
      ),
      dirPath: resolvedDestDir,
      file: transferred,
    );

    // Detect membership level (`vip_type`: 2 = SVIP, 1 = VIP, 0 = Free) and
    // resolve original download link + official M3U8 streaming candidates.
    final accountFuture = verifyCookie(activeCookie);
    final originalFuture = _fetchOriginalDownloadUrls(
      fsId: transferred.fsId,
      targetPath: transferred.path,
      cookie: activeCookie,
    );
    final hlsFuture = _probeAvailableHlsCandidates(
      targetPath: transferred.path,
      cookie: activeCookie,
    );

    final account = await accountFuture;
    final orig = await originalFuture;
    final hlsCandidates = await hlsFuture;

    if (orig.urls.isEmpty && hlsCandidates.isEmpty) {
      throw const BaiduDriveException('[获取播放流] 百度网盘未返回可用直链或转码流');
    }

    return buildDualChannelStream(
      title: fileName,
      vipType: account?.vipType ?? 0,
      originalUrl: orig.urls.isNotEmpty ? orig.urls.first : null,
      originalMirrorUrls: orig.urls,
      originalUserAgent: orig.userAgent,
      cookie: activeCookie,
      hlsCandidates: hlsCandidates,
    );
  }

  /// Lazily transfers (or reuses) a Baidu share subtitle file inside
  /// `/Kineo_Temp/_subs/<scoped>` and downloads its raw bytes (max 32 MiB).
  Future<Uint8List?> downloadShareSubtitle({
    required String surl,
    required String passcode,
    required String fsId,
    required String fileName,
    required String cookie,
    String shareId = '',
    String uk = '',
    String seriesTitle = '',
    int expectedSize = 0,
    String initialShareCookie = '',
    String initialSekey = '',
    Future<void> Function(String updatedCookie)? onCookieUpdated,
  }) async {
    var activeCookie = normalizeCookieInput(cookie);
    if (activeCookie.isEmpty || !hasBduss(activeCookie) || fsId.trim().isEmpty) {
      return null;
    }

    final tokenState = await _fetchBdstokenAndCookie(activeCookie);
    var bdstoken = tokenState.bdstoken;
    if (tokenState.cookie.isNotEmpty && tokenState.cookie != activeCookie) {
      activeCookie = tokenState.cookie;
      if (onCookieUpdated != null) {
        await onCookieUpdated(activeCookie);
      }
    }

    var effectiveShareId = shareId.trim();
    var effectiveUk = uk.trim();
    var shareCookie =
        initialShareCookie.trim().isNotEmpty ? initialShareCookie.trim() : activeCookie;
    var sekey = initialSekey.trim();
    if (effectiveShareId.isEmpty || effectiveUk.isEmpty) {
      final listed = await listShareVideos(
        surl,
        passcode: passcode,
        cookie: activeCookie,
        onCookieUpdated: onCookieUpdated,
      );
      effectiveShareId = listed.shareId;
      effectiveUk = listed.uk;
      if (listed.shareCookie.isNotEmpty) shareCookie = listed.shareCookie;
      if (listed.sekey.isNotEmpty) sekey = listed.sekey;
    }
    if (effectiveShareId.isEmpty || effectiveUk.isEmpty) return null;

    shareCookie = HttpClient.mergeSetCookieHeaders(
      activeCookie
          .split(';')
          .map((x) => x.trim())
          .where((x) => x.contains('='))
          .toList(),
      existingCookie: shareCookie,
    );

    final scopedSubFolder = buildScopedTempFolderName(
      surl: surl,
      fsId: fsId.trim(),
      shareId: effectiveShareId,
      isSubtitle: true,
    );
    final requestedSubDir =
        '$tempFolderPath/$_subtitleTempSubfolder/$scopedSubFolder';
    final dirInfo = await _ensureTempSeriesDirAndCleanup(
      seriesDirPath: requestedSubDir,
      cookie: activeCookie,
      bdstoken: bdstoken,
      isSubtitle: true,
    );
    final resolvedDestDir = dirInfo.dirPath;
    final subCacheKey = _transferredFileCacheKey(
      cookie: activeCookie,
      surl: surl,
      fsId: fsId.trim(),
    );

    BaiduShareFile? transferred;
    if (dirInfo.isIsolated) {
      transferred = _pickMatchingFile(
        dirInfo.files,
        fileName: fileName,
        expectedSize: expectedSize,
        allowSingleFileFallback: true,
      );
    } else {
      transferred = _matchVerifiedCachedFileInDir(
        cacheKey: subCacheKey,
        dirPath: resolvedDestDir,
        files: dirInfo.files,
        expectedSize: expectedSize,
      );
    }
    if (transferred == null) {
      final preExistingConflictingFsIds = <String>{};
      if (!dirInfo.isIsolated) {
        final staleConflicts = dirInfo.files
            .where(
              (item) =>
                  !item.isDir &&
                  QuarkDriveEngine.matchesFileName(item.fileName, fileName),
            )
            .toList();
        if (staleConflicts.isNotEmpty) {
          for (final item in staleConflicts) {
            preExistingConflictingFsIds.add(item.fsId);
          }
          try {
            await _deletePaths(
              staleConflicts
                  .map((e) => e.path)
                  .where((p) => p.isNotEmpty)
                  .toList(),
              activeCookie,
              bdstoken,
            );
          } catch (_) {}
        }
      }
      final transferMeta = await _transferShareFile(
        surl: surl,
        shareId: effectiveShareId,
        uk: effectiveUk,
        fsId: fsId.trim(),
        destDirPath: resolvedDestDir,
        shareCookie: shareCookie,
        sekey: sekey,
        bdstoken: bdstoken,
      );
      transferred = await _findFileInDir(
        resolvedDestDir,
        fileName,
        activeCookie,
        preferredPath: transferMeta.targetPath,
        preferredFsId: transferMeta.targetFsId,
        expectedSize: expectedSize,
        excludedFsIds: preExistingConflictingFsIds,
        allowSingleFileFallback: dirInfo.isIsolated,
      );
    }
    if (transferred == null || transferred.path.isEmpty) return null;
    _rememberTransferredFile(
      cacheKey: subCacheKey,
      dirPath: resolvedDestDir,
      file: transferred,
    );

    final orig = await _fetchOriginalDownloadUrls(
      fsId: transferred.fsId,
      targetPath: transferred.path,
      cookie: activeCookie,
    );
    if (orig.urls.isEmpty) return null;

    final headers = originalHeadersFor(activeCookie, userAgent: orig.userAgent);
    for (final url in orig.urls.take(3)) {
      try {
        final bytes = await _http.getBytes(
          url,
          headers: headers,
          receiveTimeout: const Duration(seconds: 15),
          maxBytes: 32 * 1024 * 1024,
        );
        if (bytes.isNotEmpty) return bytes;
      } catch (_) {
        // Try next mirror URL.
      }
    }
    return null;
  }

  /// Deletes everything under `/Kineo_Temp` and returns deleted item count.
  Future<int> clearTempFolder(String cookie) async {
    var clean = normalizeCookieInput(cookie);
    if (clean.isEmpty) {
      throw const BaiduDriveException('未绑定百度网盘 Cookie');
    }
    final tokenState = await _fetchBdstokenAndCookie(clean);
    clean = tokenState.cookie;
    final bdstoken = tokenState.bdstoken;
    final accountPrefix = '${_accountScopeKey(clean)}|';
    _transferredFileCache.removeWhere((k, _) => k.startsWith(accountPrefix));
    final items = await _listPersonalDir(tempFolderPath, clean);
    if (items.isEmpty) return 0;
    final paths = items.map((e) => e.path).where((p) => p.isNotEmpty).toList();
    if (paths.isEmpty) return 0;
    await _deletePaths(paths, clean, bdstoken);
    return paths.length;
  }

  Future<({String dirPath, bool isIsolated, List<BaiduShareFile> files})>
      _ensureTempSeriesDirAndCleanup({
    required String seriesDirPath,
    required String cookie,
    required String bdstoken,
    bool isSubtitle = false,
  }) async {
    // Returns both existence confirmation AND the directory's listed files so
    // callers never issue a duplicate back-to-back `api/list` HTTP roundtrip!
    Future<({bool ok, List<BaiduShareFile> files})> ensureDirVerified(
      String targetDir,
    ) async {
      final probe = await _listPersonalDirWithStatus(targetDir, cookie);
      if (probe.errno == -6) {
        throw const BaiduDriveException(
          '[创建临时目录] 百度网盘登录状态已失效 (errno=-6)，请重新扫码或刷新 Cookie',
        );
      }
      if (probe.errno == 0) {
        return (ok: true, files: probe.files);
      }
      await _createDir(targetDir, cookie, bdstoken);
      final verify = await _listPersonalDirWithStatus(targetDir, cookie);
      return (ok: verify.errno == 0, files: verify.files);
    }

    // 1. Ensure `/Kineo_Temp` exists (with honest errno check & cleanup).
    final rootState = await ensureDirVerified(tempFolderPath);
    if (!rootState.ok) {
      // Fallback cleanly to `/` root so transfer never hits `-9` on nonexistent path.
      return (dirPath: '/', isIsolated: false, files: const <BaiduShareFile>[]);
    }

    const subsRootPath = '$tempFolderPath/$_subtitleTempSubfolder';
    if (isSubtitle) {
      ({bool ok, List<BaiduShareFile> files}) subsRootState;
      try {
        subsRootState = await ensureDirVerified(subsRootPath);
        if (!subsRootState.ok) {
          return (
            dirPath: tempFolderPath,
            isIsolated: false,
            files: rootState.files,
          );
        }
      } catch (_) {
        return (
          dirPath: tempFolderPath,
          isIsolated: false,
          files: rootState.files,
        );
      }
      if (subsRootState.files.length > _maxSubtitleTempDirs) {
        final stale = subsRootState.files
            .skip(_maxSubtitleTempDirs)
            .map((e) => e.path)
            .where((p) => p != seriesDirPath && p.isNotEmpty)
            .toList();
        if (stale.isNotEmpty) {
          try {
            await _deletePaths(stale, cookie, bdstoken);
          } catch (_) {}
        }
      }
      try {
        final subState = await ensureDirVerified(seriesDirPath);
        if (!subState.ok) {
          return (
            dirPath: subsRootPath,
            isIsolated: false,
            files: subsRootState.files,
          );
        }
        return (
          dirPath: seriesDirPath,
          isIsolated: true,
          files: subState.files,
        );
      } catch (_) {
        return (
          dirPath: subsRootPath,
          isIsolated: false,
          files: subsRootState.files,
        );
      }
    }

    final videoEntries =
        rootState.files.where((e) => e.path != subsRootPath).toList();
    if (videoEntries.length > _maxTempSeriesDirs) {
      final stale = videoEntries
          .skip(_maxTempSeriesDirs)
          .map((e) => e.path)
          .where((p) => p != seriesDirPath && p.isNotEmpty)
          .toList();
      if (stale.isNotEmpty) {
        try {
          await _deletePaths(stale, cookie, bdstoken);
        } catch (_) {}
      }
    }

    // 2. Ensure `/Kineo_Temp/<scoped>` exists and verify after creation;
    //    if subfolder creation fails, safely fall back to `/Kineo_Temp`.
    ({bool ok, List<BaiduShareFile> files}) seriesState;
    try {
      seriesState = await ensureDirVerified(seriesDirPath);
      if (!seriesState.ok) {
        return (
          dirPath: tempFolderPath,
          isIsolated: false,
          files: rootState.files,
        );
      }
    } catch (_) {
      return (
        dirPath: tempFolderPath,
        isIsolated: false,
        files: rootState.files,
      );
    }

    if (seriesState.files.length > _maxFilesPerSeries) {
      final stale = seriesState.files
          .skip(_maxFilesPerSeries)
          .map((e) => e.path)
          .where((p) => p.isNotEmpty)
          .toList();
      if (stale.isNotEmpty) {
        try {
          await _deletePaths(stale, cookie, bdstoken);
        } catch (_) {}
      }
    }
    return (
      dirPath: seriesDirPath,
      isIsolated: true,
      files: seriesState.files,
    );
  }

  Future<({int errno, List<BaiduShareFile> files})> _listPersonalDirWithStatus(
    String dirPath,
    String cookie,
  ) async {
    try {
      final json = await _http.getJson(
        'https://pan.baidu.com/api/list',
        queryParameters: {
          'dir': dirPath,
          'order': 'time',
          'desc': '1',
          'num': '100',
          'page': '1',
          'web': '1',
          'app_id': '250528',
          'channel': 'chunlei',
          'clienttype': '0',
        },
        headers: hlsHeadersFor(cookie),
      );
      if (json is! Map) {
        return (errno: -1, files: const <BaiduShareFile>[]);
      }
      final errno = _toInt(json['errno'], fallback: -1);
      if (errno != 0) {
        return (errno: errno, files: const <BaiduShareFile>[]);
      }
      final list = json['list'];
      if (list is! List) return (errno: 0, files: const <BaiduShareFile>[]);
      final out = <BaiduShareFile>[];
      for (final raw in list) {
        if (raw is! Map) continue;
        final fsId = (raw['fs_id'] ?? '').toString().trim();
        final fileName =
            (raw['server_filename'] ?? raw['filename'] ?? '').toString().trim();
        final path = (raw['path'] ?? '').toString().trim();
        final size = _toInt(raw['size']);
        final isDir = _toInt(raw['isdir']) == 1;
        if (fsId.isNotEmpty && path.isNotEmpty) {
          out.add(
            BaiduShareFile(
              fsId: fsId,
              fileName: fileName,
              path: path,
              size: size,
              isDir: isDir,
            ),
          );
        }
      }
      return (errno: 0, files: out);
    } catch (_) {
      return (errno: -1, files: const <BaiduShareFile>[]);
    }
  }

  Future<List<BaiduShareFile>> _listPersonalDir(
    String dirPath,
    String cookie,
  ) async {
    final res = await _listPersonalDirWithStatus(dirPath, cookie);
    return res.files;
  }

  Future<void> _createDir(
    String dirPath,
    String cookie,
    String bdstoken,
  ) async {
    final res = await _http.postResponse(
      'https://pan.baidu.com/api/create'
      '?a=commit&channel=chunlei&web=1&app_id=250528&clienttype=0'
      '${bdstoken.isNotEmpty ? '&bdstoken=${Uri.encodeQueryComponent(bdstoken)}' : ''}',
      contentType: Headers.formUrlEncodedContentType,
      headers: hlsHeadersFor(cookie),
      data: {
        'path': dirPath,
        'isdir': '1',
        'block_list': '[]',
      },
    );
    final json = HttpClient.decodeLenientJson(res.data ?? '');
    if (json is! Map) {
      throw BaiduDriveException('[创建临时目录] 创建目录 $dirPath 响应格式异常');
    }
    final errno = _toInt(json['errno'], fallback: -1);
    // `0` = created, `-8` = directory already exists.
    if (errno != 0 && errno != -8) {
      throw BaiduDriveException(
        '[创建临时目录] ${_mapBaiduErrno(errno, fallback: '创建临时目录 $dirPath 失败 (errno=$errno)')} (errno=$errno)',
      );
    }
  }

  Future<void> _deletePaths(
    List<String> paths,
    String cookie,
    String bdstoken,
  ) async {
    if (paths.isEmpty) return;
    await _http.postResponse(
      'https://pan.baidu.com/api/filemanager'
      '?opera=delete&async=2&onnest=fail&channel=chunlei&web=1&app_id=250528&clienttype=0'
      '${bdstoken.isNotEmpty ? '&bdstoken=${Uri.encodeQueryComponent(bdstoken)}' : ''}',
      contentType: Headers.formUrlEncodedContentType,
      headers: hlsHeadersFor(cookie),
      data: {
        'filelist': jsonEncode(paths),
      },
    );
  }

  static String _accountScopeKey(String cookie) {
    final bduss = _extractCookiePair(cookie, 'BDUSS');
    return bduss.isNotEmpty ? bduss : '${cookie.trim().hashCode}';
  }

  static String _transferredFileCacheKey({
    required String cookie,
    required String surl,
    required String fsId,
  }) =>
      '${_accountScopeKey(cookie)}|${canonicalSurlForUrl(surl)}|${fsId.trim()}';

  BaiduShareFile? _matchVerifiedCachedFileInDir({
    required String cacheKey,
    required String dirPath,
    required List<BaiduShareFile> files,
    int expectedSize = 0,
  }) {
    final hit = _transferredFileCache.remove(cacheKey);
    if (hit == null) return null;
    if (hit.expiresAtMs <= DateTime.now().millisecondsSinceEpoch) return null;
    _transferredFileCache[cacheKey] = hit;
    if (hit.dirPath != dirPath) return null;
    for (final item in files) {
      if (!item.isDir &&
          item.fsId == hit.file.fsId &&
          item.path == hit.file.path &&
          (expectedSize <= 0 || item.size <= 0 || item.size == expectedSize)) {
        return item;
      }
    }
    return null;
  }

  void _rememberTransferredFile({
    required String cacheKey,
    required String dirPath,
    required BaiduShareFile file,
  }) {
    _transferredFileCache.remove(cacheKey);
    while (_transferredFileCache.length >= _maxTransferredCacheEntries) {
      _transferredFileCache.remove(_transferredFileCache.keys.first);
    }
    _transferredFileCache[cacheKey] = (
      file: file,
      dirPath: dirPath,
      expiresAtMs:
          DateTime.now().millisecondsSinceEpoch + _transferredCacheTtlMs,
    );
  }

  static ({String base, String ext}) _splitFileNameAndExt(String raw) {
    final trimmed = raw.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot <= 0 || dot == trimmed.length - 1) {
      return (base: trimmed, ext: '');
    }
    return (
      base: trimmed.substring(0, dot),
      ext: trimmed.substring(dot).toLowerCase(),
    );
  }

  static BaiduShareFile? _pickMatchingFile(
    List<BaiduShareFile> items, {
    required String fileName,
    String? preferredPath,
    String? preferredFsId,
    int expectedSize = 0,
    Set<String> excludedFsIds = const {},
    bool allowSingleFileFallback = false,
  }) {
    final candidates = items
        .where((item) => !item.isDir && !excludedFsIds.contains(item.fsId))
        .toList();
    if (candidates.isEmpty) return null;

    bool sizeMatches(BaiduShareFile f) =>
        expectedSize <= 0 || f.size <= 0 || f.size == expectedSize;

    final cleanPrefPath = (preferredPath ?? '').trim();
    if (cleanPrefPath.isNotEmpty) {
      for (final item in candidates) {
        if (item.path == cleanPrefPath && sizeMatches(item)) return item;
      }
    }
    final cleanPrefFsId = (preferredFsId ?? '').trim();
    if (cleanPrefFsId.isNotEmpty) {
      for (final item in candidates) {
        if (item.fsId == cleanPrefFsId && sizeMatches(item)) return item;
      }
    }

    final targetLower = fileName.trim().toLowerCase();
    for (final item in candidates) {
      if (item.fileName.trim().toLowerCase() == targetLower &&
          sizeMatches(item)) {
        return item;
      }
    }
    for (final item in candidates) {
      if (QuarkDriveEngine.matchesFileName(item.fileName, fileName) &&
          sizeMatches(item)) {
        return item;
      }
    }
    if (excludedFsIds.isNotEmpty) {
      final targetParts = _splitFileNameAndExt(fileName);
      for (final item in candidates) {
        final itemParts = _splitFileNameAndExt(item.fileName);
        if (targetParts.ext.isNotEmpty &&
            itemParts.ext.isNotEmpty &&
            targetParts.ext != itemParts.ext) {
          continue;
        }
        final strippedCopy =
            itemParts.base.replaceFirst(_baiduCopySuffixRegex, '');
        if (strippedCopy.isNotEmpty &&
            strippedCopy.toLowerCase() == targetParts.base.toLowerCase() &&
            sizeMatches(item)) {
          return item;
        }
      }
    }
    if (allowSingleFileFallback &&
        candidates.length == 1 &&
        sizeMatches(candidates.first)) {
      return candidates.first;
    }
    return null;
  }

  Future<BaiduShareFile?> _findFileInDir(
    String dirPath,
    String fileName,
    String cookie, {
    String? preferredPath,
    String? preferredFsId,
    int expectedSize = 0,
    Set<String> excludedFsIds = const {},
    bool allowSingleFileFallback = false,
  }) async {
    final items = await _listPersonalDir(dirPath, cookie);
    return _pickMatchingFile(
      items,
      fileName: fileName,
      preferredPath: preferredPath,
      preferredFsId: preferredFsId,
      expectedSize: expectedSize,
      excludedFsIds: excludedFsIds,
      allowSingleFileFallback: allowSingleFileFallback,
    );
  }

  Future<({String? targetPath, String? targetFsId})> _transferShareFile({
    required String surl,
    required String shareId,
    required String uk,
    required String fsId,
    required String destDirPath,
    required String shareCookie,
    String sekey = '',
    required String bdstoken,
    Future<void> Function(List<String>? setCookies)? onSetCookies,
  }) async {
    final canonicalSurl = canonicalSurlForUrl(surl);
    final res = await _http.postResponse(
      'https://pan.baidu.com/share/transfer'
      '?shareid=${Uri.encodeQueryComponent(shareId)}'
      '&from=${Uri.encodeQueryComponent(uk)}'
      '&ondup=overwrite&async=1&channel=chunlei&web=1&app_id=250528&clienttype=0'
      '${sekey.isNotEmpty ? '&sekey=${Uri.encodeQueryComponent(sekey)}' : ''}'
      '${bdstoken.isNotEmpty ? '&bdstoken=${Uri.encodeQueryComponent(bdstoken)}' : ''}',
      contentType: Headers.formUrlEncodedContentType,
      headers: {
        'Cookie': shareCookie,
        'Referer': 'https://pan.baidu.com/s/$canonicalSurl',
        'Origin': _panOrigin,
      },
      data: {
        'fsidlist': '[$fsId]',
        'path': destDirPath,
      },
    );
    if (onSetCookies != null) {
      await onSetCookies(res.headers['set-cookie']);
    }
    final json = HttpClient.decodeLenientJson(res.data ?? '');
    if (json is! Map) {
      throw const BaiduDriveException('[转存至网盘] 百度网盘转存响应格式异常');
    }
    final errno = _toInt(json['errno'], fallback: -1);
    if (errno != 0) {
      final msg = switch (errno) {
        -9 => '分享源文件已失效或目标目录不存在 ($destDirPath)',
        _ => _mapBaiduErrno(errno, fallback: '百度网盘转存失败 (errno=$errno)'),
      };
      throw BaiduDriveException('[转存至网盘] $msg (errno=$errno)');
    }

    String? targetPath;
    String? targetFsId;
    final extra = json['extra'];
    if (extra is Map &&
        extra['list'] is List &&
        (extra['list'] as List).isNotEmpty) {
      final first = (extra['list'] as List).first;
      if (first is Map) {
        final to = (first['to'] ?? '').toString().trim();
        if (to.isNotEmpty) targetPath = to;
      }
    }
    final info = json['info'];
    if (info is List && info.isNotEmpty && info.first is Map) {
      final first = info.first as Map;
      final p = (first['path'] ?? '').toString().trim();
      if (p.isNotEmpty && (targetPath == null || targetPath.isEmpty)) {
        targetPath = p;
      }
      final f = (first['fsid'] ?? first['fs_id'] ?? '').toString().trim();
      if (f.isNotEmpty && f != '0') targetFsId = f;
    }
    return (targetPath: targetPath, targetFsId: targetFsId);
  }

  Future<({List<String> urls, String userAgent})> _fetchOriginalDownloadUrls({
    required String fsId,
    required String targetPath,
    required String cookie,
  }) async {
    Future<List<String>> queryLocatedownload(
      Map<String, dynamic> qp,
      String ua,
    ) async {
      try {
        final pcsJson = await _http.getJson(
          'https://d.pcs.baidu.com/rest/2.0/pcs/file',
          queryParameters: qp,
          headers: originalHeadersFor(cookie, userAgent: ua),
        );
        if (pcsJson is! Map) return const [];
        final extracted = <String>[];
        final urls = pcsJson['urls'];
        if (urls is List) {
          for (final item in urls) {
            if (item is Map) {
              final u = (item['url'] ?? '').toString().trim();
              if (u.isNotEmpty) extracted.add(u);
            }
          }
        }
        final direct = (pcsJson['url'] ?? '').toString().trim();
        if (direct.isNotEmpty) extracted.add(direct);
        return rankPcsDownloadMirrors(extracted);
      } catch (_) {
        return const [];
      }
    }

    // 1. Primary (SVIP high-speed multi-mirror): PC P2SP UA + `ver=2.0&vip=2&clienttype=8`
    //    Returns 4-5 distinct regional CDN nodes (`bd-*`, `xad*`, `bjdd*`, `allall*`)
    //    free of `qdall01` throttling.
    final v2Mirrors = await queryLocatedownload(
      {
        'method': 'locatedownload',
        'app_id': '250528',
        'path': targetPath,
        'ver': '2.0',
        'vip': '2',
        'clienttype': '8',
      },
      svipPcsUserAgent,
    );
    if (v2Mirrors.any((u) => !(Uri.tryParse(u)?.host.toLowerCase().startsWith('qdall') ?? true))) {
      return (urls: v2Mirrors, userAgent: svipPcsUserAgent);
    }

    // 2. Secondary (`sl=0` v4.0 multi-mirror with `vip=2&esl=1&ehps=1&dtype=1`).
    final v4WinMirrors = await queryLocatedownload(
      {
        'method': 'locatedownload',
        'app_id': '250528',
        'path': targetPath,
        'ver': '4.0',
        'vip': '2',
        'esl': '1',
        'ehps': '1',
        'dtype': '1',
      },
      svipPcsUserAgent,
    );
    if (v4WinMirrors.isNotEmpty) {
      final merged = rankPcsDownloadMirrors([...v4WinMirrors, ...v2Mirrors]);
      return (urls: merged, userAgent: svipPcsUserAgent);
    }

    // 3. Fallback: xpan multimedia filemetas (`dlink=1`)
    try {
      final metaJson = await _http.getJson(
        'https://pan.baidu.com/rest/2.0/xpan/multimedia',
        queryParameters: {
          'method': 'filemetas',
          'fsids': '[$fsId]',
          'dlink': '1',
        },
        headers: originalHeadersFor(cookie),
      );
      if (metaJson is Map && _toInt(metaJson['errno'], fallback: -1) == 0) {
        final list = metaJson['list'];
        if (list is List && list.isNotEmpty && list.first is Map) {
          final dlink = ((list.first as Map)['dlink'] ?? '').toString().trim();
          if (dlink.isNotEmpty) {
            return (urls: [dlink], userAgent: netdiskUserAgent);
          }
        }
      }
    } catch (_) {}

    if (v2Mirrors.isNotEmpty) {
      return (urls: v2Mirrors, userAgent: svipPcsUserAgent);
    }
    return const (urls: <String>[], userAgent: netdiskUserAgent);
  }

  static String buildStreamingUrl(String targetPath, String streamType) {
    return Uri.https(
      'pan.baidu.com',
      '/api/streaming',
      {
        'path': targetPath,
        'type': streamType,
        'app_id': '250528',
        'clienttype': '0',
      },
    ).toString();
  }

  Future<List<({String type, String label, String url})>>
      _probeAvailableHlsCandidates({
    required String targetPath,
    required String cookie,
  }) async {
    const specs = [
      (type: 'M3U8_AUTO_1080', label: '1080P(免限速)'),
      (type: 'M3U8_AUTO_720', label: '720P'),
      (type: 'M3U8_AUTO_480', label: '480P'),
    ];
    final all = specs
        .map(
          (s) => (
            type: s.type,
            label: s.label,
            url: buildStreamingUrl(targetPath, s.type),
          ),
        )
        .toList();

    // Probe highest tier first; if 1080P is unavailable for this video, promote
    // the highest valid transcode tier to front so free users play immediately.
    final probedOk = <({String type, String label, String url})>[];
    for (final item in all) {
      try {
        final res = await _http.getResponse(
          item.url,
          headers: hlsHeadersFor(cookie),
          receiveTimeout: const Duration(seconds: 8),
        );
        final body = (res.data ?? '').trimLeft();
        if (body.startsWith('#EXTM3U')) {
          probedOk.add(item);
          // Once 1080P is confirmed live, keep 720P/480P directly behind it.
          if (item.type == 'M3U8_AUTO_1080') {
            return [
              item,
              ...all.where((e) => e.type != 'M3U8_AUTO_1080'),
            ];
          }
        }
      } catch (_) {
        // Try next resolution tier.
      }
    }
    return probedOk.isNotEmpty ? probedOk : all;
  }

  static BaiduShareFile? _matchShareFile(
    List<BaiduShareFile> files,
    String targetFsId,
    String targetFileName,
  ) {
    if (files.isEmpty) return null;
    for (final f in files) {
      if (targetFsId.isNotEmpty && f.fsId == targetFsId) return f;
    }
    for (final f in files) {
      if (QuarkDriveEngine.matchesFileName(f.fileName, targetFileName)) {
        return f;
      }
    }
    return files.first;
  }

  static String _mapBaiduErrno(int errno, {required String fallback}) {
    return switch (errno) {
      -6 => '百度网盘登录已失效，请重新扫码或更新 Cookie',
      -9 => '分享文件或目录不存在',
      -21 => '该百度分享链接已失效、违规或已被取消分享',
      -62 => '分享提取码错误，请核对后重试',
      105 => '转存目录异常或空间不足，请清理 /Kineo_Temp 后重试',
      111 => '百度访问令牌已过期，请刷新重试',
      116 || 117 || 118 => '该百度分享链接已失效或已取消分享',
      9019 => '百度安全校验拦截，请刷新重试',
      12 => '批量转存或请求过于频繁，请稍后再试',
      _ => fallback,
    };
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  String _generateGid() {
    String hex(int n) {
      final buf = StringBuffer();
      for (var i = 0; i < n; i++) {
        buf.write(_random.nextInt(16).toRadixString(16).toUpperCase());
      }
      return buf.toString();
    }

    return '${hex(7)}-${hex(4)}-4${hex(3)}-${hex(4)}-${hex(12)}';
  }

  static dynamic _decodeJsonOrJsonp(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) {
      final open = trimmed.indexOf('(');
      final close = trimmed.lastIndexOf(')');
      if (open >= 0 && close > open) {
        trimmed = trimmed.substring(open + 1, close).trim();
      }
    }
    return HttpClient.decodeLenientJson(trimmed);
  }

  static Map<dynamic, dynamic>? _parseChannelV(dynamic raw) {
    if (raw is Map) return raw;
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw.trim());
        if (decoded is Map) return decoded;
      } catch (_) {}
    }
    return null;
  }

  static int _toInt(dynamic val, {int fallback = 0}) {
    if (val is int) return val;
    if (val is num) return val.toInt();
    return int.tryParse((val ?? '').toString().trim()) ?? fallback;
  }
}
