import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/playback_models.dart';
import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';
import 'cloud_subtitle_matcher.dart';
import 'local_stream_proxy.dart';

class CloudShareFile {
  const CloudShareFile({
    required this.fid,
    required this.fileName,
    required this.shareFidToken,
    this.size = 0,
    this.isDir = false,
    this.pdir = '',
    this.folderPath = '',
  });

  final String fid;
  final String fileName;
  final String shareFidToken;
  final int size;
  final bool isDir;
  final String pdir;
  final String folderPath;
}

class CloudAccountInfo {
  const CloudAccountInfo({
    required this.nickname,
    this.totalBytes = 0,
    this.usedBytes = 0,
    this.isVip = false,
    this.vipType = 0,
  });

  final String nickname;
  final int totalBytes;
  final int usedBytes;
  final bool isVip;
  final int vipType;
}

class QuarkQrSession {
  const QuarkQrSession({
    required this.token,
    required this.qrUrl,
  });

  final String token;
  final String qrUrl;
}

enum QuarkQrStatus {
  pending,
  scanned,
  confirmed,
  expired,
  error,
}

class QuarkQrPollResult {
  const QuarkQrPollResult({
    required this.status,
    this.cookie = '',
    this.message = '',
  });

  final QuarkQrStatus status;
  final String cookie;
  final String message;
}

class QuarkDriveException implements Exception {
  const QuarkDriveException(this.message);
  final String message;

  @override
  String toString() => 'QuarkDriveException: $message';
}

/// Official Quark Cloud Drive QR login, Cookie verification, recursive share
/// video enumeration, `/Kineo_Temp` auto-managed save, and 4K lossless direct
/// stream engine.
class QuarkDriveEngine {
  QuarkDriveEngine({HttpClient? httpClient})
      : _http = httpClient ?? HttpClient();

  static const String tempFolderName = 'Kineo_Temp';
  static const int _maxTempFiles = 8;
  static const int _maxDirDepth = 6;
  static const int _maxVisitedDirs = 40;
  static const int _maxParallelDirWalks = 4;
  static const int _shareCacheTtlMs = 45 * 1000;
  static const int _accountCacheTtlMs = 60 * 1000;
  static const int _tempDirFidTtlMs = 5 * 60 * 1000;
  static const int _cleanupThrottleMs = 25 * 1000;
  static const int _savedFileCacheTtlMs = 20 * 60 * 1000;
  static const int _maxSavedFileCacheEntries = 64;
  static const String _referer = 'https://pan.quark.cn/';
  static const String _origin = 'https://pan.quark.cn';
  static const String _pcUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) quark-cloud-drive/2.5.20 Chrome/100.0.4896.160 '
      'Electron/18.3.5.4-b478491100 Safari/537.36 Channel/pckk_other_ch';

  static final RegExp _shareUrlRegex = RegExp(
    r'https?://pan\.quark\.cn/s/([A-Za-z0-9]+)',
    caseSensitive: false,
  );
  static final RegExp _pwdQueryRegex = RegExp(
    r'[?&](?:pwd|passcode)=([A-Za-z0-9]{4,8})',
    caseSensitive: false,
  );
  static final RegExp _videoExtRegex = RegExp(
    r'\.(mkv|mp4|ts|mov|avi|flv|m4v)$',
    caseSensitive: false,
  );
  static const Set<String> _videoExtSet = {
    '.mkv',
    '.mp4',
    '.ts',
    '.mov',
    '.avi',
    '.flv',
    '.m4v',
  };

  final HttpClient _http;
  final Random _random = Random();

  // Instance-scoped short-TTL caches + in-flight request coalescing maps so
  // concurrent episode opens, subtitle mounts, and UI probes never duplicate
  // identical token/tree/account roundtrips.
  final LinkedHashMap<String, ({String value, int expiresAtMs})> _stokenCache =
      LinkedHashMap<String, ({String value, int expiresAtMs})>();
  final Map<String, Future<String>> _inFlightStoken =
      <String, Future<String>>{};

  final LinkedHashMap<
      String,
      ({
        List<CloudShareFile> videos,
        List<CloudShareFile> subtitles,
        int expiresAtMs,
      })> _shareMediaCache = LinkedHashMap<
      String,
      ({
        List<CloudShareFile> videos,
        List<CloudShareFile> subtitles,
        int expiresAtMs,
      })>();
  final Map<
      String,
      Future<({List<CloudShareFile> videos, List<CloudShareFile> subtitles})>>
      _inFlightShareMedia = <String,
          Future<({List<CloudShareFile> videos, List<CloudShareFile> subtitles})>>{};

  final LinkedHashMap<String, ({CloudAccountInfo? info, int expiresAtMs})>
      _accountCache =
      LinkedHashMap<String, ({CloudAccountInfo? info, int expiresAtMs})>();
  final Map<String, Future<CloudAccountInfo?>> _inFlightAccount =
      <String, Future<CloudAccountInfo?>>{};

  final LinkedHashMap<
      String,
      ({
        String fid,
        int expiresAtMs,
        int lastCleanupMs,
      })> _tempDirCache = LinkedHashMap<
      String,
      ({
        String fid,
        int expiresAtMs,
        int lastCleanupMs,
      })>();
  final Map<String, Future<String>> _inFlightTempDir =
      <String, Future<String>>{};
  final LinkedHashMap<
      String,
      ({String savedFid, String dirFid, int expiresAtMs})> _savedFileCache =
      LinkedHashMap<
          String, ({String savedFid, String dirFid, int expiresAtMs})>();

  static ({String pwdId, String passcode})? parseShareUrl(String url) {
    final match = _shareUrlRegex.firstMatch(url);
    if (match == null) return null;
    final pwdId = match.group(1) ?? '';
    if (pwdId.isEmpty) return null;
    final pwdMatch = _pwdQueryRegex.firstMatch(url);
    final passcode = pwdMatch?.group(1) ?? '';
    return (pwdId: pwdId, passcode: passcode);
  }

  static bool isVideoFileName(String fileName) {
    final trimmed = fileName.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot <= 0 || dot == trimmed.length - 1) return false;
    return _videoExtSet.contains(trimmed.substring(dot).toLowerCase());
  }

  static bool matchesFileName(String candidate, String target) {
    final c = candidate.trim();
    final t = target.trim();
    if (c.isEmpty || t.isEmpty) return false;
    if (c == t) return true;
    final cDot = c.lastIndexOf('.');
    final cExt = (cDot > 0 &&
            _videoExtSet.contains(c.substring(cDot).toLowerCase()))
        ? c.substring(cDot).toLowerCase()
        : '';
    final cBase = cExt.isNotEmpty
        ? c.substring(0, cDot)
        : c.replaceFirst(_videoExtRegex, '');
    final tDot = t.lastIndexOf('.');
    final tExt = (tDot > 0 &&
            _videoExtSet.contains(t.substring(tDot).toLowerCase()))
        ? t.substring(tDot).toLowerCase()
        : '';
    final tBase = tExt.isNotEmpty
        ? t.substring(0, tDot)
        : t.replaceFirst(_videoExtRegex, '');
    if (cExt.isNotEmpty && tExt.isNotEmpty && cExt != tExt) {
      return false;
    }
    return cBase.isNotEmpty && cBase == tBase;
  }

  static bool _isApiOk(Map<dynamic, dynamic> json) {
    final status = _toInt(json['status']);
    final code = _toInt(json['code']);
    return status == 200 || (status == 0 && code == 0);
  }

  static Map<String, String> playbackHeadersFor(String cookie) => {
        'Cookie': cookie,
        'Referer': _referer,
        'Origin': _origin,
        'User-Agent': _pcUserAgent,
      };

  // ---------------------------------------------------------------------------
  // 1. Official QR Login & Cookie Verification
  // ---------------------------------------------------------------------------

  Future<QuarkQrSession> createQrLoginSession() async {
    final requestId = _genRequestId();
    final url =
        'https://uop.quark.cn/cas/ajax/getTokenForQrcodeLogin'
        '?client_id=532&v=1.2&request_id=$requestId';
    final json = await _http.getJson(
      url,
      headers: const {'Referer': 'https://pan.quark.cn/'},
    );
    if (json is! Map) {
      throw const QuarkDriveException('夸克登录二维码接口返回格式异常');
    }
    final status = _toInt(json['status']);
    final token = _readNestedString(json, ['data', 'members', 'token']);
    if (status != 2000000 || token.isEmpty) {
      final msg = (json['message'] ?? '获取夸克登录二维码失败').toString();
      throw QuarkDriveException(msg);
    }

    final qrUrl =
        'https://su.quark.cn/4_eMHBJ?token=${Uri.encodeQueryComponent(token)}'
        '&client_id=532&ssb=weblogin&uc_param_str='
        '&uc_biz_str=S%3Acustom%7COPT%3ASAREA%400%7COPT%3AIMMERSIVE%401'
        '%7COPT%3ABACK_BTN_STYLE%400';
    return QuarkQrSession(token: token, qrUrl: qrUrl);
  }

  Future<QuarkQrPollResult> pollQrLogin(String token) async {
    final requestId = _genRequestId();
    final url =
        'https://uop.quark.cn/cas/ajax/getServiceTicketByQrcodeToken'
        '?client_id=532&v=1.2&token=${Uri.encodeQueryComponent(token)}'
        '&request_id=$requestId';
    try {
      final json = await _http.getJson(
        url,
        headers: const {'Referer': 'https://pan.quark.cn/'},
      );
      if (json is! Map) {
        return const QuarkQrPollResult(
          status: QuarkQrStatus.error,
          message: '二维码状态响应格式异常',
        );
      }

      final status = _toInt(json['status']);
      if (status == 50004001) {
        return const QuarkQrPollResult(
          status: QuarkQrStatus.pending,
          message: '请使用夸克 App 扫描二维码',
        );
      }
      if (status == 50004003) {
        return const QuarkQrPollResult(
          status: QuarkQrStatus.scanned,
          message: '已扫码，请在手机端确认登录',
        );
      }
      if (status == 50004002) {
        return const QuarkQrPollResult(
          status: QuarkQrStatus.expired,
          message: '二维码已过期，请刷新重试',
        );
      }
      if (status == 2000000) {
        final st =
            _readNestedString(json, ['data', 'members', 'service_ticket']);
        if (st.isEmpty) {
          return const QuarkQrPollResult(
            status: QuarkQrStatus.error,
            message: '登录成功但未返回 service_ticket',
          );
        }
        final cookie = await _exchangeServiceTicketForCookie(st);
        if (cookie.isEmpty) {
          return const QuarkQrPollResult(
            status: QuarkQrStatus.error,
            message: '换取夸克登录 Cookie 失败',
          );
        }
        return QuarkQrPollResult(
          status: QuarkQrStatus.confirmed,
          cookie: cookie,
          message: '夸克网盘扫码登录成功',
        );
      }

      return QuarkQrPollResult(
        status: QuarkQrStatus.error,
        message: (json['message'] ?? '扫码状态未知 ($status)').toString(),
      );
    } catch (e) {
      return QuarkQrPollResult(
        status: QuarkQrStatus.error,
        message: '轮询夸克登录状态失败: $e',
      );
    }
  }

  Future<String> _exchangeServiceTicketForCookie(String serviceTicket) async {
    final accountRes = await _http.getResponse(
      'https://pan.quark.cn/account/info'
      '?st=${Uri.encodeQueryComponent(serviceTicket)}&lw=scan',
      headers: const {
        'Referer': _referer,
        'User-Agent': _pcUserAgent,
      },
    );
    var cookie = HttpClient.mergeSetCookieHeaders(
      accountRes.headers['set-cookie'],
    );

    // Fetch drive-pc config once to capture `__puus` session cookie if issued.
    if (cookie.isNotEmpty) {
      try {
        final configRes = await _http.getResponse(
          'https://drive-pc.quark.cn/1/clouddrive/config?pr=ucpro&fr=pc&uc_param_str=',
          headers: playbackHeadersFor(cookie),
        );
        cookie = HttpClient.mergeSetCookieHeaders(
          configRes.headers['set-cookie'],
          existingCookie: cookie,
        );
      } catch (_) {
        // Keep cookies gathered from pan.quark.cn/account/info.
      }
    }
    return cookie;
  }

  Future<CloudAccountInfo?> verifyCookie(String cookie) async {
    final trimmed = cookie.trim();
    if (trimmed.isEmpty) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cached = _accountCache.remove(trimmed);
    if (cached != null && cached.expiresAtMs > now) {
      _accountCache[trimmed] = cached;
      return cached.info;
    }
    final existing = _inFlightAccount[trimmed];
    if (existing != null) return existing;

    final future = _doVerifyCookie(trimmed).then((info) {
      _inFlightAccount.remove(trimmed);
      if (info != null) {
        if (_accountCache.length >= 16) {
          _accountCache.remove(_accountCache.keys.first);
        }
        _accountCache[trimmed] = (
          info: info,
          expiresAtMs:
              DateTime.now().millisecondsSinceEpoch + _accountCacheTtlMs,
        );
      }
      return info;
    }).catchError((Object _) {
      _inFlightAccount.remove(trimmed);
      return null;
    });
    _inFlightAccount[trimmed] = future;
    return future;
  }

  Future<CloudAccountInfo?> _doVerifyCookie(String trimmed) async {
    try {
      final headers = playbackHeadersFor(trimmed);
      // Query account info & VIP capacity concurrently instead of serially.
      final results = await Future.wait<dynamic>([
        _http.getJson(
          'https://pan.quark.cn/account/info?fr=pc&platform=pc',
          headers: headers,
        ),
        _http
            .getJson(
              'https://drive-pc.quark.cn/1/clouddrive/member'
              '?pr=ucpro&fr=pc&fetch_subscribe=true&__ch=0&fetch_identity=true',
              headers: headers,
            )
            .catchError((Object _) => null),
      ]);
      final infoJson = results[0];
      if (infoJson is! Map) return null;
      final success = infoJson['success'] == true ||
          _toInt(infoJson['status']) == 200 ||
          infoJson['data'] is Map;
      if (!success) return null;
      final nickname = _readNestedString(infoJson, ['data', 'nickname']);
      if (nickname.isEmpty) return null;

      var totalBytes = 0;
      var usedBytes = 0;
      var isVip = false;
      final memberJson = results[1];
      if (memberJson is Map && memberJson['data'] is Map) {
        final data = memberJson['data'] as Map;
        totalBytes = _toInt(data['total_capacity']);
        usedBytes = _toInt(data['use_capacity']);
        final memberType = (data['member_type'] ?? '').toString().toUpperCase();
        isVip = memberType.contains('VIP') || memberType.contains('SVIP');
      }

      return CloudAccountInfo(
        nickname: nickname,
        totalBytes: totalBytes,
        usedBytes: usedBytes,
        isVip: isVip,
      );
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 2. Share Link Token & Recursive Video Listing
  // ---------------------------------------------------------------------------

  void _invalidateShareCache(String pwdId) {
    _stokenCache.removeWhere((k, _) => k.startsWith('$pwdId|'));
    _shareMediaCache.removeWhere((k, _) => k.startsWith('$pwdId|'));
  }

  Future<String> getShareStoken(
    String pwdId, {
    String passcode = '',
    String cookie = '',
    bool forceRefresh = false,
  }) async {
    final cleanCookie = cookie.trim();
    final cleanPwd = passcode.trim();
    final cacheKey = '$pwdId|$cleanPwd|${cleanCookie.hashCode}';
    if (forceRefresh) {
      _stokenCache.remove(cacheKey);
    } else {
      final hit = _stokenCache.remove(cacheKey);
      if (hit != null &&
          hit.expiresAtMs > DateTime.now().millisecondsSinceEpoch) {
        _stokenCache[cacheKey] = hit;
        return hit.value;
      }
      final inflight = _inFlightStoken[cacheKey];
      if (inflight != null) return inflight;
    }

    final future = () async {
      final headers = <String, String>{
        'Referer': _referer,
        'User-Agent': _pcUserAgent,
        if (cleanCookie.isNotEmpty) 'Cookie': cleanCookie,
      };
      final json = await _http.postJson(
        'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/token?pr=ucpro&fr=pc',
        headers: headers,
        data: {
          'pwd_id': pwdId,
          'passcode': passcode,
        },
      );
      if (json is! Map) {
        throw const QuarkDriveException('获取夸克分享 stoken 响应格式异常');
      }
      final stoken = _readNestedString(json, ['data', 'stoken']);
      if (stoken.isEmpty) {
        final msg = (json['message'] ?? '分享链接已失效或提取码错误').toString();
        throw QuarkDriveException(msg);
      }
      if (_stokenCache.length >= 32) {
        _stokenCache.remove(_stokenCache.keys.first);
      }
      _stokenCache[cacheKey] = (
        value: stoken,
        expiresAtMs: DateTime.now().millisecondsSinceEpoch + _shareCacheTtlMs,
      );
      return stoken;
    }();

    _inFlightStoken[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inFlightStoken.remove(cacheKey);
    }
  }

  Future<List<CloudShareFile>> listShareVideos(
    String pwdId,
    String stoken, {
    String cookie = '',
  }) async {
    final media = await listShareMedia(pwdId, stoken, cookie: cookie);
    return media.videos;
  }

  /// Recursively enumerates both video files and external subtitle files in a
  /// Quark share folder, recording each file's parent folder ID (`pdir`).
  Future<({List<CloudShareFile> videos, List<CloudShareFile> subtitles})>
      listShareMedia(
    String pwdId,
    String stoken, {
    String cookie = '',
    bool forceRefresh = false,
  }) async {
    final cleanCookie = cookie.trim();
    final cacheKey = '$pwdId|$stoken|${cleanCookie.hashCode}';
    if (forceRefresh) {
      _shareMediaCache.remove(cacheKey);
    } else {
      final hit = _shareMediaCache.remove(cacheKey);
      if (hit != null &&
          hit.expiresAtMs > DateTime.now().millisecondsSinceEpoch) {
        _shareMediaCache[cacheKey] = hit;
        return (
          videos: List<CloudShareFile>.of(hit.videos),
          subtitles: List<CloudShareFile>.of(hit.subtitles),
        );
      }
      final inflight = _inFlightShareMedia[cacheKey];
      if (inflight != null) {
        final shared = await inflight;
        return (
          videos: List<CloudShareFile>.of(shared.videos),
          subtitles: List<CloudShareFile>.of(shared.subtitles),
        );
      }
    }

    final future = () async {
      final videos = <CloudShareFile>[];
      final subtitles = <CloudShareFile>[];
      final visitedFids = <String>{};
      await _listShareDirRecursive(
        pwdId: pwdId,
        stoken: stoken,
        pdirFid: '0',
        currentPath: '',
        cookie: cleanCookie,
        depth: 0,
        visitedFids: visitedFids,
        out: videos,
        outSubtitles: subtitles,
      );
      videos.sort(
        (a, b) => TitleCleaner.naturalEpisodeCompare(a.fileName, b.fileName),
      );
      if (_shareMediaCache.length >= 24) {
        _shareMediaCache.remove(_shareMediaCache.keys.first);
      }
      _shareMediaCache[cacheKey] = (
        videos: List<CloudShareFile>.unmodifiable(videos),
        subtitles: List<CloudShareFile>.unmodifiable(subtitles),
        expiresAtMs: DateTime.now().millisecondsSinceEpoch + _shareCacheTtlMs,
      );
      return (videos: videos, subtitles: subtitles);
    }();

    _inFlightShareMedia[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inFlightShareMedia.remove(cacheKey);
    }
  }

  Future<void> _listShareDirRecursive({
    required String pwdId,
    required String stoken,
    required String pdirFid,
    required String currentPath,
    required String cookie,
    required int depth,
    required Set<String> visitedFids,
    required List<CloudShareFile> out,
    List<CloudShareFile>? outSubtitles,
  }) async {
    if (depth > _maxDirDepth || visitedFids.length >= _maxVisitedDirs) return;
    if (!visitedFids.add(pdirFid)) return;
    final headers = <String, String>{
      'Referer': _referer,
      'User-Agent': _pcUserAgent,
      if (cookie.trim().isNotEmpty) 'Cookie': cookie.trim(),
    };

    var page = 1;
    const pageSize = 100;
    while (page <= 10) {
      final url =
          'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/detail'
          '?pr=ucpro&fr=pc&pwd_id=${Uri.encodeQueryComponent(pwdId)}'
          '&stoken=${Uri.encodeQueryComponent(stoken)}'
          '&pdir_fid=${Uri.encodeQueryComponent(pdirFid)}'
          '&force=0&_page=$page&_size=$pageSize&_fetch_banner=0'
          '&_fetch_share=0&_fetch_total=1&_sort=file_type:asc,updated_at:desc';
      final json = await _http.getJson(url, headers: headers);
      if (json is! Map) break;
      final data = json['data'];
      if (data is! Map) break;
      final list = data['list'];
      if (list is! List || list.isEmpty) break;

      final subDirs = <({String fid, String name})>[];
      for (final item in list) {
        if (item is! Map) continue;
        final fid = (item['fid'] ?? '').toString().trim();
        final fileName = (item['file_name'] ?? '').toString().trim();
        final token = (item['share_fid_token'] ?? '').toString().trim();
        final size = _toInt(item['size']);
        final isDir = item['dir'] is bool
            ? item['dir'] == true
            : (item['file_type'] != null && _toInt(item['file_type']) == 0);
        if (fid.isEmpty) continue;

        if (isDir) {
          subDirs.add((fid: fid, name: fileName));
        } else if (isVideoFileName(fileName)) {
          out.add(
            CloudShareFile(
              fid: fid,
              fileName: fileName,
              shareFidToken: token,
              size: size,
              pdir: pdirFid,
              folderPath: currentPath,
            ),
          );
        } else if (outSubtitles != null &&
            CloudSubtitleMatcher.isSubtitleFileName(fileName)) {
          outSubtitles.add(
            CloudShareFile(
              fid: fid,
              fileName: fileName,
              shareFidToken: token,
              size: size,
              pdir: pdirFid,
              folderPath: currentPath,
            ),
          );
        }
      }

      if (subDirs.isNotEmpty &&
          depth + 1 <= _maxDirDepth &&
          visitedFids.length < _maxVisitedDirs) {
        // Bounded 4-way concurrent folder traversal cuts multi-season /
        // multi-version tree latency by 3x-4x without bursting rate limits.
        var cursor = 0;
        Future<void> worker() async {
          while (cursor < subDirs.length) {
            if (visitedFids.length >= _maxVisitedDirs) break;
            final dir = subDirs[cursor++];
            final nextPath = dir.name.isEmpty
                ? currentPath
                : (currentPath.isEmpty ? dir.name : '$currentPath/${dir.name}');
            await _listShareDirRecursive(
              pwdId: pwdId,
              stoken: stoken,
              pdirFid: dir.fid,
              currentPath: nextPath,
              cookie: cookie,
              depth: depth + 1,
              visitedFids: visitedFids,
              out: out,
              outSubtitles: outSubtitles,
            );
          }
        }

        final workerCount = min(_maxParallelDirWalks, subDirs.length);
        await Future.wait([for (var w = 0; w < workerCount; w++) worker()]);
      }

      final total = _toInt(
        (json['metadata'] is Map) ? (json['metadata'] as Map)['_total'] : 0,
      );
      if (list.length < pageSize || (total > 0 && page * pageSize >= total)) {
        break;
      }
      page++;
    }
  }

  /// Saves top-level items from a Quark share URL into `/Kineo_Temp`, skipping
  /// items already present by name (used by PanSou "转存" button).
  Future<({int savedCount, int skippedCount, String targetPath})> transferShare({
    required String shareUrl,
    String passcode = '',
    required String cookie,
  }) async {
    final activeCookie = cookie.trim();
    if (activeCookie.isEmpty) {
      throw const QuarkDriveException('请先在「设置 → 网盘绑定」扫码登录夸克网盘后再转存');
    }
    final parsed = parseShareUrl(shareUrl);
    if (parsed == null) {
      throw const QuarkDriveException('夸克分享链接格式无效');
    }
    final pwd = passcode.trim().isNotEmpty ? passcode.trim() : parsed.passcode;
    final stoken = await getShareStoken(
      parsed.pwdId,
      passcode: pwd,
      cookie: activeCookie,
    );

    final headers = playbackHeadersFor(activeCookie);
    final detailJson = await _http.getJson(
      'https://drive-h.quark.cn/1/clouddrive/share/sharepage/detail'
      '?pr=ucpro&fr=pc&pwd_id=${Uri.encodeQueryComponent(parsed.pwdId)}'
      '&stoken=${Uri.encodeQueryComponent(stoken)}'
      '&pdir_fid=0&force=0&_page=1&_size=100&_fetch_banner=0&_fetch_share=0&_fetch_total=1',
      headers: headers,
    );
    if (detailJson is! Map || detailJson['data'] is! Map) {
      throw const QuarkDriveException('获取夸克分享目录失败');
    }
    final list = (detailJson['data'] as Map)['list'];
    if (list is! List || list.isEmpty) {
      throw const QuarkDriveException('该夸克分享链接内无文件可转存');
    }

    final tempDirFid = await _ensureTempDirAndCleanup(activeCookie);
    final existingNames = <String>{};
    try {
      final existingJson = await _http.getJson(
        'https://drive-pc.quark.cn/1/clouddrive/file/sort'
        '?pr=ucpro&fr=pc&pdir_fid=${Uri.encodeQueryComponent(tempDirFid)}'
        '&_page=1&_size=100&_sort=updated_at:desc',
        headers: headers,
      );
      if (existingJson is Map && existingJson['data'] is Map) {
        final exList = (existingJson['data'] as Map)['list'];
        if (exList is List) {
          for (final it in exList) {
            if (it is Map) {
              final n = (it['file_name'] ?? '').toString().trim();
              if (n.isNotEmpty) existingNames.add(n);
            }
          }
        }
      }
    } catch (_) {}

    final fidList = <String>[];
    final tokenList = <String>[];
    var skipped = 0;
    for (final it in list) {
      if (it is! Map) continue;
      final fid = (it['fid'] ?? '').toString().trim();
      final tok = (it['share_fid_token'] ?? '').toString().trim();
      final name = (it['file_name'] ?? '').toString().trim();
      if (fid.isEmpty || tok.isEmpty) continue;
      if (name.isNotEmpty && existingNames.contains(name)) {
        skipped++;
        continue;
      }
      fidList.add(fid);
      tokenList.add(tok);
    }

    const targetPath = '/$tempFolderName';
    if (fidList.isEmpty) {
      return (savedCount: 0, skippedCount: skipped, targetPath: targetPath);
    }

    final saveRes = await _http.postResponse(
      'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/save?pr=ucpro&fr=pc&uc_param_str=',
      headers: headers,
      data: {
        'fid_list': fidList,
        'fid_token_list': tokenList,
        'to_pdir_fid': tempDirFid,
        'pwd_id': parsed.pwdId,
        'stoken': stoken,
        'pdir_fid': '0',
        'scene': 'link',
      },
    );
    final saveJson = HttpClient.decodeLenientJson(saveRes.data ?? '');
    if (saveJson is! Map) {
      throw const QuarkDriveException('夸克转存响应格式异常');
    }
    final taskId = _readNestedString(saveJson, ['data', 'task_id']);
    if (taskId.isEmpty) {
      final msg = (saveJson['message'] ?? '夸克转存失败，请检查网盘容量或重新登录').toString();
      throw QuarkDriveException(msg);
    }

    for (var retry = 0; retry < 15; retry++) {
      if (retry > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      final taskJson = await _http.getJson(
        'https://drive-pc.quark.cn/1/clouddrive/task'
        '?pr=ucpro&fr=pc&task_id=${Uri.encodeQueryComponent(taskId)}'
        '&retry_index=$retry',
        headers: headers,
      );
      if (taskJson is! Map || taskJson['data'] is! Map) continue;
      final data = taskJson['data'] as Map;
      final status = _toInt(data['status']);
      if (status == 2) {
        return (
          savedCount: fidList.length,
          skippedCount: skipped,
          targetPath: targetPath,
        );
      }
      if (status == 3) {
        final msg = (data['message'] ?? '夸克转存任务执行失败').toString();
        throw QuarkDriveException(msg);
      }
    }

    return (
      savedCount: fidList.length,
      skippedCount: skipped,
      targetPath: targetPath,
    );
  }

  // ---------------------------------------------------------------------------
  // 3. `/Kineo_Temp` Management, Save Task & 4K Direct Stream Resolution
  // ---------------------------------------------------------------------------

  Future<PlayableStream> resolveDirectStream({
    required String pwdId,
    required String passcode,
    required String fid,
    required String shareFidToken,
    required String fileName,
    required String cookie,
    String stoken = '',
    Future<void> Function(String updatedCookie)? onCookieUpdated,
  }) async {
    var activeCookie = cookie.trim();
    if (activeCookie.isEmpty) {
      throw const QuarkDriveException('未绑定夸克网盘 Cookie');
    }

    Future<void> absorbSetCookies(List<String>? setCookies) async {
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
    }

    var effectiveStoken = stoken.trim();
    var effectiveFid = fid.trim();
    var effectiveFidToken = shareFidToken.trim();

    if (effectiveStoken.isEmpty || effectiveFidToken.isEmpty) {
      effectiveStoken = await getShareStoken(
        pwdId,
        passcode: passcode,
        cookie: activeCookie,
      );
      final refreshedFiles = await listShareVideos(
        pwdId,
        effectiveStoken,
        cookie: activeCookie,
      );
      final matched = _matchShareFile(refreshedFiles, effectiveFid, fileName);
      if (matched != null) {
        effectiveFid = matched.fid;
        effectiveFidToken = matched.shareFidToken;
      }
    }

    final tempDirFid = await _ensureTempDirAndCleanup(activeCookie);

    Future<String> saveCurrentFile() async {
      try {
        return await _saveShareFileToTemp(
          pwdId: pwdId,
          stoken: effectiveStoken,
          fid: effectiveFid,
          shareFidToken: effectiveFidToken,
          toPdirFid: tempDirFid,
          cookie: activeCookie,
          onSetCookies: absorbSetCookies,
        );
      } on DioException catch (e) {
        // HTTP 403 / code 41020 occurs when `share_fid_token` does not match
        // `stoken` (e.g. stale DetailPage token). Refresh stoken + share_fid_token
        // together and retry save once transparently.
        if (_isTokenMismatchError(e)) {
          _invalidateShareCache(pwdId);
          effectiveStoken = await getShareStoken(
            pwdId,
            passcode: passcode,
            cookie: activeCookie,
            forceRefresh: true,
          );
          final refreshedMedia = await listShareMedia(
            pwdId,
            effectiveStoken,
            cookie: activeCookie,
            forceRefresh: true,
          );
          final matched =
              _matchShareFile(refreshedMedia.videos, effectiveFid, fileName);
          if (matched != null) {
            effectiveFid = matched.fid;
            effectiveFidToken = matched.shareFidToken;
          }
          return _saveShareFileToTemp(
            pwdId: pwdId,
            stoken: effectiveStoken,
            fid: effectiveFid,
            shareFidToken: effectiveFidToken,
            toPdirFid: tempDirFid,
            cookie: activeCookie,
            onSetCookies: absorbSetCookies,
          );
        }
        rethrow;
      }
    }

    // Reuse ONLY a verified copy previously saved for this exact share file
    // `(account, pwdId, fid)` — never match by bare filename inside flat
    // `/Kineo_Temp`, which would replay another show's `01.mkv` / `11.mkv`.
    final savedCacheKey = _savedFileCacheKey(
      cookie: activeCookie,
      pwdId: pwdId,
      sourceFid: effectiveFid,
    );
    var savedFid = _lookupSavedFileFid(savedCacheKey, expectedDirFid: tempDirFid);
    var reusedFromCache = savedFid.isNotEmpty;
    if (savedFid.isEmpty) {
      savedFid = await saveCurrentFile();
      _rememberSavedFileFid(
        _savedFileCacheKey(
          cookie: activeCookie,
          pwdId: pwdId,
          sourceFid: effectiveFid,
        ),
        savedFid: savedFid,
        dirFid: tempDirFid,
      );
    }

    Future<({PlayableStream? direct, List<StreamVariant> variants})>
        fetchStreams(String targetSavedFid) async {
      final results = await Future.wait<Object?>([
        _fetchDownloadUrl(
          savedFid: targetSavedFid,
          title: fileName,
          cookie: activeCookie,
          onSetCookies: absorbSetCookies,
        ),
        _fetchPlayVariants(
          savedFid: targetSavedFid,
          cookie: activeCookie,
          onSetCookies: absorbSetCookies,
        ),
      ]);
      return (
        direct: results[0] as PlayableStream?,
        variants:
            (results[1] as List<StreamVariant>?) ?? const <StreamVariant>[],
      );
    }

    // Fetch lossless 4K original URL and CDN transcoded qualities concurrently
    // so users get accelerated 4K original playback plus instant quality switching.
    var fetched = await fetchStreams(savedFid);
    if (reusedFromCache &&
        fetched.direct == null &&
        fetched.variants.isEmpty) {
      _savedFileCache.remove(savedCacheKey);
      reusedFromCache = false;
      savedFid = await saveCurrentFile();
      _rememberSavedFileFid(
        _savedFileCacheKey(
          cookie: activeCookie,
          pwdId: pwdId,
          sourceFid: effectiveFid,
        ),
        savedFid: savedFid,
        dirFid: tempDirFid,
      );
      fetched = await fetchStreams(savedFid);
    }
    final direct = fetched.direct;
    final transcodedVariants = fetched.variants;

    if (direct != null) {
      final useProxy = !LocalStreamProxy.isPlaylistUrl(direct.url);
      final variants = <StreamVariant>[
        StreamVariant(
          label: direct.qualityLabel.isNotEmpty ? direct.qualityLabel : '4K 原画',
          url: direct.url,
          headers: direct.headers,
          useLocalProxy: useProxy,
        ),
        ...transcodedVariants,
      ];
      return direct.copyWith(
        useLocalProxy: useProxy,
        variants: variants,
      );
    }

    if (transcodedVariants.isNotEmpty) {
      final primary = transcodedVariants.first;
      return PlayableStream(
        url: primary.url,
        headers: primary.headers,
        title: fileName,
        qualityLabel: primary.label,
        variants: transcodedVariants,
        useLocalProxy: primary.useLocalProxy,
      );
    }

    throw const QuarkDriveException('夸克网盘未能获取有效直链，请检查登录状态或文件权限');
  }

  /// Lazily saves (or reuses) a subtitle file from a Quark share in
  /// `/Kineo_Temp` and downloads its raw bytes (max 32 MiB).
  Future<Uint8List?> downloadShareSubtitle({
    required String pwdId,
    required String passcode,
    required String fid,
    required String shareFidToken,
    required String fileName,
    required String cookie,
    String stoken = '',
    Future<void> Function(String updatedCookie)? onCookieUpdated,
  }) async {
    var activeCookie = cookie.trim();
    if (activeCookie.isEmpty || fid.trim().isEmpty) return null;

    Future<void> absorbSetCookies(List<String>? setCookies) async {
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
    }

    var effectiveStoken = stoken.trim();
    var effectiveFid = fid.trim();
    var effectiveFidToken = shareFidToken.trim();
    if (effectiveStoken.isEmpty || effectiveFidToken.isEmpty) {
      effectiveStoken = await getShareStoken(
        pwdId,
        passcode: passcode,
        cookie: activeCookie,
      );
      final media = await listShareMedia(
        pwdId,
        effectiveStoken,
        cookie: activeCookie,
      );
      final matched =
          _matchShareFile(media.subtitles, effectiveFid, fileName);
      if (matched != null) {
        effectiveFid = matched.fid;
        effectiveFidToken = matched.shareFidToken;
      }
    }

    final tempDirFid = await _ensureTempDirAndCleanup(activeCookie);

    Future<String?> saveCurrentSubtitle() async {
      try {
        return await _saveShareFileToTemp(
          pwdId: pwdId,
          stoken: effectiveStoken,
          fid: effectiveFid,
          shareFidToken: effectiveFidToken,
          toPdirFid: tempDirFid,
          cookie: activeCookie,
          onSetCookies: absorbSetCookies,
        );
      } on DioException catch (e) {
        if (!_isTokenMismatchError(e)) return null;
        _invalidateShareCache(pwdId);
        effectiveStoken = await getShareStoken(
          pwdId,
          passcode: passcode,
          cookie: activeCookie,
          forceRefresh: true,
        );
        final media = await listShareMedia(
          pwdId,
          effectiveStoken,
          cookie: activeCookie,
          forceRefresh: true,
        );
        final matched =
            _matchShareFile(media.subtitles, effectiveFid, fileName);
        if (matched == null) return null;
        effectiveFid = matched.fid;
        effectiveFidToken = matched.shareFidToken;
        return _saveShareFileToTemp(
          pwdId: pwdId,
          stoken: effectiveStoken,
          fid: matched.fid,
          shareFidToken: matched.shareFidToken,
          toPdirFid: tempDirFid,
          cookie: activeCookie,
          onSetCookies: absorbSetCookies,
        );
      }
    }

    final savedCacheKey = _savedFileCacheKey(
      cookie: activeCookie,
      pwdId: pwdId,
      sourceFid: effectiveFid,
    );
    var savedFid = _lookupSavedFileFid(savedCacheKey, expectedDirFid: tempDirFid);
    var reusedFromCache = savedFid.isNotEmpty;
    if (savedFid.isEmpty) {
      final newlySaved = await saveCurrentSubtitle();
      if (newlySaved == null || newlySaved.isEmpty) return null;
      savedFid = newlySaved;
      _rememberSavedFileFid(
        _savedFileCacheKey(
          cookie: activeCookie,
          pwdId: pwdId,
          sourceFid: effectiveFid,
        ),
        savedFid: savedFid,
        dirFid: tempDirFid,
      );
    }

    var download = await _fetchDownloadUrl(
      savedFid: savedFid,
      title: fileName,
      cookie: activeCookie,
      onSetCookies: absorbSetCookies,
    );
    if ((download == null || download.url.isEmpty) && reusedFromCache) {
      _savedFileCache.remove(savedCacheKey);
      reusedFromCache = false;
      final newlySaved = await saveCurrentSubtitle();
      if (newlySaved == null || newlySaved.isEmpty) return null;
      savedFid = newlySaved;
      _rememberSavedFileFid(
        _savedFileCacheKey(
          cookie: activeCookie,
          pwdId: pwdId,
          sourceFid: effectiveFid,
        ),
        savedFid: savedFid,
        dirFid: tempDirFid,
      );
      download = await _fetchDownloadUrl(
        savedFid: savedFid,
        title: fileName,
        cookie: activeCookie,
        onSetCookies: absorbSetCookies,
      );
    }
    if (download == null || download.url.isEmpty) return null;

    final bytes = await _http.getBytes(
      download.url,
      headers: download.headers,
      receiveTimeout: const Duration(seconds: 15),
      maxBytes: 32 * 1024 * 1024,
    );
    return bytes.isEmpty ? null : bytes;
  }

  static CloudShareFile? _matchShareFile(
    List<CloudShareFile> files,
    String targetFid,
    String targetFileName,
  ) {
    if (files.isEmpty) return null;
    for (final f in files) {
      if (targetFid.isNotEmpty && f.fid == targetFid) return f;
    }
    for (final f in files) {
      if (matchesFileName(f.fileName, targetFileName)) return f;
    }
    return files.first;
  }

  static bool _isTokenMismatchError(DioException e) {
    final status = e.response?.statusCode ?? 0;
    if (status == 403) return true;
    final raw = (e.response?.data ?? '').toString();
    return raw.contains('41020') || raw.contains('token');
  }

  /// Deletes all files currently stored inside `/Kineo_Temp` and returns how
  /// many entries were cleaned.
  Future<int> clearTempFolder(String cookie) async {
    final trimmed = cookie.trim();
    if (trimmed.isEmpty) {
      throw const QuarkDriveException('未绑定夸克网盘 Cookie');
    }
    _tempDirCache.remove(trimmed);
    final accountPrefix = '${_accountScopeKey(trimmed)}|';
    _savedFileCache.removeWhere((k, _) => k.startsWith(accountPrefix));
    final headers = playbackHeadersFor(trimmed);
    final sortJson = await _http.getJson(
      'https://drive-pc.quark.cn/1/clouddrive/file/sort'
      '?pr=ucpro&fr=pc&pdir_fid=0&_page=1&_size=100&_sort=file_type:asc,updated_at:desc',
      headers: headers,
    );
    var tempFid = '';
    if (sortJson is Map && sortJson['data'] is Map) {
      final list = (sortJson['data'] as Map)['list'];
      if (list is List) {
        for (final item in list) {
          if (item is Map &&
              item['dir'] == true &&
              (item['file_name'] ?? '').toString() == tempFolderName) {
            tempFid = (item['fid'] ?? '').toString();
            break;
          }
        }
      }
    }
    if (tempFid.isEmpty || tempFid == '0') return 0;

    final listJson = await _http.getJson(
      'https://drive-pc.quark.cn/1/clouddrive/file/sort'
      '?pr=ucpro&fr=pc&pdir_fid=${Uri.encodeQueryComponent(tempFid)}'
      '&_page=1&_size=100&_sort=updated_at:desc',
      headers: headers,
    );
    if (listJson is! Map || !_isApiOk(listJson) || listJson['data'] is! Map) {
      return 0;
    }
    final list = (listJson['data'] as Map)['list'];
    if (list is! List || list.isEmpty) return 0;

    final fids = <String>[];
    for (final item in list) {
      if (item is Map) {
        final fid = (item['fid'] ?? '').toString().trim();
        final pdir = (item['pdir_fid'] ?? '').toString().trim();
        if (fid.isNotEmpty &&
            fid != tempFid &&
            (pdir.isEmpty || pdir == tempFid)) {
          fids.add(fid);
        }
      }
    }
    if (fids.isEmpty) return 0;

    await _http.postJson(
      'https://drive-pc.quark.cn/1/clouddrive/file/delete?pr=ucpro&fr=pc',
      headers: headers,
      data: {
        'action_type': 2,
        'filelist': fids,
        'exclude_fids': const <String>[],
      },
    );
    return fids.length;
  }

  Future<String> _ensureTempDirAndCleanup(String cookie) async {
    final cleanCookie = cookie.trim();
    final now = DateTime.now().millisecondsSinceEpoch;
    final cached = _tempDirCache.remove(cleanCookie);
    if (cached != null && cached.expiresAtMs > now) {
      var lastCleanup = cached.lastCleanupMs;
      final needsCleanup = now - lastCleanup >= _cleanupThrottleMs;
      if (needsCleanup) {
        lastCleanup = now;
      }
      _tempDirCache[cleanCookie] = (
        fid: cached.fid,
        expiresAtMs: cached.expiresAtMs,
        lastCleanupMs: lastCleanup,
      );
      if (needsCleanup) {
        try {
          await _cleanupOldTempFiles(cached.fid, cleanCookie);
        } catch (_) {}
      }
      return cached.fid;
    }

    final inflight = _inFlightTempDir[cleanCookie];
    if (inflight != null) return inflight;

    final future = () async {
      final headers = playbackHeadersFor(cleanCookie);
      final sortJson = await _http.getJson(
        'https://drive-pc.quark.cn/1/clouddrive/file/sort'
        '?pr=ucpro&fr=pc&pdir_fid=0&_page=1&_size=100&_sort=file_type:asc,updated_at:desc',
        headers: headers,
      );

      var tempFid = '';
      if (sortJson is Map && sortJson['data'] is Map) {
        final list = (sortJson['data'] as Map)['list'];
        if (list is List) {
          for (final item in list) {
            if (item is Map &&
                item['dir'] == true &&
                (item['file_name'] ?? '').toString() == tempFolderName) {
              tempFid = (item['fid'] ?? '').toString();
              break;
            }
          }
        }
      }

      if (tempFid.isEmpty) {
        final createJson = await _http.postJson(
          'https://drive-pc.quark.cn/1/clouddrive/file?pr=ucpro&fr=pc',
          headers: headers,
          data: {
            'pdir_fid': '0',
            'file_name': tempFolderName,
            'dir_path': '',
            'dir_init_lock': false,
          },
        );
        if (createJson is Map) {
          tempFid = _readNestedString(createJson, ['data', 'fid']);
        }
        if (tempFid.isEmpty) {
          throw const QuarkDriveException('创建夸克临时转存目录 /Kineo_Temp 失败');
        }
        final createdAt = DateTime.now().millisecondsSinceEpoch;
        if (_tempDirCache.length >= 16) {
          _tempDirCache.remove(_tempDirCache.keys.first);
        }
        _tempDirCache[cleanCookie] = (
          fid: tempFid,
          expiresAtMs: createdAt + _tempDirFidTtlMs,
          lastCleanupMs: createdAt,
        );
        return tempFid;
      }

      try {
        await _cleanupOldTempFiles(tempFid, cleanCookie);
      } catch (_) {
        // Ignore cleanup errors.
      }
      final verifiedAt = DateTime.now().millisecondsSinceEpoch;
      if (_tempDirCache.length >= 16) {
        _tempDirCache.remove(_tempDirCache.keys.first);
      }
      _tempDirCache[cleanCookie] = (
        fid: tempFid,
        expiresAtMs: verifiedAt + _tempDirFidTtlMs,
        lastCleanupMs: verifiedAt,
      );
      return tempFid;
    }();

    _inFlightTempDir[cleanCookie] = future;
    try {
      return await future;
    } finally {
      _inFlightTempDir.remove(cleanCookie);
    }
  }

  Future<void> _cleanupOldTempFiles(String tempDirFid, String cookie) async {
    if (tempDirFid.isEmpty || tempDirFid == '0') return;
    final headers = playbackHeadersFor(cookie);
    final listJson = await _http.getJson(
      'https://drive-pc.quark.cn/1/clouddrive/file/sort'
      '?pr=ucpro&fr=pc&pdir_fid=${Uri.encodeQueryComponent(tempDirFid)}'
      '&_page=1&_size=100&_sort=updated_at:desc',
      headers: headers,
    );
    if (listJson is! Map || !_isApiOk(listJson) || listJson['data'] is! Map) {
      return;
    }
    final list = (listJson['data'] as Map)['list'];
    if (list is! List || list.length <= _maxTempFiles) return;

    final toDelete = <String>[];
    for (var i = _maxTempFiles; i < list.length; i++) {
      final item = list[i];
      if (item is Map) {
        final fid = (item['fid'] ?? '').toString().trim();
        final pdir = (item['pdir_fid'] ?? '').toString().trim();
        if (fid.isNotEmpty &&
            fid != tempDirFid &&
            (pdir.isEmpty || pdir == tempDirFid)) {
          toDelete.add(fid);
        }
      }
    }
    if (toDelete.isEmpty) return;

    await _http.postJson(
      'https://drive-pc.quark.cn/1/clouddrive/file/delete?pr=ucpro&fr=pc',
      headers: headers,
      data: {
        'action_type': 2,
        'filelist': toDelete,
        'exclude_fids': const <String>[],
      },
    );
    final deletedSet = toDelete.toSet();
    _savedFileCache.removeWhere((_, v) => deletedSet.contains(v.savedFid));
  }

  static String _accountScopeKey(String cookie) {
    for (final part in cookie.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      if (part.substring(0, idx).trim().toLowerCase() == '__pus') {
        final v = part.substring(idx + 1).trim();
        if (v.isNotEmpty) return v;
      }
    }
    return '${cookie.trim().hashCode}';
  }

  static String _savedFileCacheKey({
    required String cookie,
    required String pwdId,
    required String sourceFid,
  }) {
    final fid = sourceFid.trim();
    if (fid.isEmpty) return '';
    return '${_accountScopeKey(cookie)}|${pwdId.trim()}|$fid';
  }

  String _lookupSavedFileFid(String key, {required String expectedDirFid}) {
    if (key.isEmpty) return '';
    final hit = _savedFileCache.remove(key);
    if (hit == null) return '';
    if (hit.expiresAtMs <= DateTime.now().millisecondsSinceEpoch) return '';
    if (hit.dirFid != expectedDirFid) return '';
    _savedFileCache[key] = hit;
    return hit.savedFid;
  }

  void _rememberSavedFileFid(
    String key, {
    required String savedFid,
    required String dirFid,
  }) {
    if (key.isEmpty || savedFid.trim().isEmpty) return;
    _savedFileCache.remove(key);
    while (_savedFileCache.length >= _maxSavedFileCacheEntries) {
      _savedFileCache.remove(_savedFileCache.keys.first);
    }
    _savedFileCache[key] = (
      savedFid: savedFid.trim(),
      dirFid: dirFid,
      expiresAtMs: DateTime.now().millisecondsSinceEpoch + _savedFileCacheTtlMs,
    );
  }

  Future<String> _saveShareFileToTemp({
    required String pwdId,
    required String stoken,
    required String fid,
    required String shareFidToken,
    required String toPdirFid,
    required String cookie,
    Future<void> Function(List<String>? setCookies)? onSetCookies,
  }) async {
    final headers = playbackHeadersFor(cookie);
    final saveRes = await _http.postResponse(
      'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/save?pr=ucpro&fr=pc&uc_param_str=',
      headers: headers,
      data: {
        'fid_list': [fid],
        'fid_token_list': [shareFidToken],
        'to_pdir_fid': toPdirFid,
        'pwd_id': pwdId,
        'stoken': stoken,
        'pdir_fid': '0',
        'scene': 'link',
      },
    );
    if (onSetCookies != null) {
      await onSetCookies(saveRes.headers['set-cookie']);
    }
    final saveJson = HttpClient.decodeLenientJson(saveRes.data ?? '');
    if (saveJson is! Map) {
      throw const QuarkDriveException('夸克转存响应格式异常');
    }
    final taskId = _readNestedString(saveJson, ['data', 'task_id']);
    if (taskId.isEmpty) {
      final msg = (saveJson['message'] ?? '夸克转存失败，请检查网盘容量或重新登录').toString();
      throw QuarkDriveException(msg);
    }

    for (var retry = 0; retry < 15; retry++) {
      if (retry > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      final taskJson = await _http.getJson(
        'https://drive-pc.quark.cn/1/clouddrive/task'
        '?pr=ucpro&fr=pc&task_id=${Uri.encodeQueryComponent(taskId)}'
        '&retry_index=$retry',
        headers: headers,
      );
      if (taskJson is! Map || taskJson['data'] is! Map) continue;
      final data = taskJson['data'] as Map;
      final status = _toInt(data['status']);
      if (status == 2) {
        final saveAs = data['save_as'];
        if (saveAs is Map && saveAs['save_as_top_fids'] is List) {
          final fids = saveAs['save_as_top_fids'] as List;
          if (fids.isNotEmpty) {
            return fids.first.toString();
          }
        }
        break;
      }
      if (status == 3) {
        final msg = (data['message'] ?? '夸克转存任务失败').toString();
        throw QuarkDriveException(msg);
      }
    }

    throw const QuarkDriveException('等待夸克转存任务超时');
  }

  Future<PlayableStream?> _fetchDownloadUrl({
    required String savedFid,
    required String title,
    required String cookie,
    Future<void> Function(List<String>? setCookies)? onSetCookies,
  }) async {
    try {
      final res = await _http.postResponse(
        'https://drive-pc.quark.cn/1/clouddrive/file/download?pr=ucpro&fr=pc&uc_param_str=',
        headers: playbackHeadersFor(cookie),
        data: {
          'fids': [savedFid],
        },
      );
      if (onSetCookies != null) {
        await onSetCookies(res.headers['set-cookie']);
      }
      final mergedCookie = HttpClient.mergeSetCookieHeaders(
        res.headers['set-cookie'],
        existingCookie: cookie,
      );
      final json = HttpClient.decodeLenientJson(res.data ?? '');
      if (json is! Map) return null;
      final data = json['data'];
      if (data is List && data.isNotEmpty && data.first is Map) {
        final item = data.first as Map;
        final downloadUrl = (item['download_url'] ?? '').toString().trim();
        if (downloadUrl.isNotEmpty) {
          return PlayableStream(
            url: downloadUrl,
            headers: playbackHeadersFor(mergedCookie),
            title: title,
            qualityLabel: '4K 原画',
          );
        }
      }
    } catch (_) {
      // Fallback to transcoded stream.
    }
    return null;
  }

  Future<List<StreamVariant>> _fetchPlayVariants({
    required String savedFid,
    required String cookie,
    Future<void> Function(List<String>? setCookies)? onSetCookies,
  }) async {
    try {
      final res = await _http.postResponse(
        'https://drive-pc.quark.cn/1/clouddrive/file/v2/play?pr=ucpro&fr=pc&uc_param_str=',
        headers: playbackHeadersFor(cookie),
        data: {
          'fid': savedFid,
          'resolutions': 'normal,low,high,super,2k,4k',
          'supports': 'fmp4,m3u8',
        },
      );
      if (onSetCookies != null) {
        await onSetCookies(res.headers['set-cookie']);
      }
      final mergedCookie = HttpClient.mergeSetCookieHeaders(
        res.headers['set-cookie'],
        existingCookie: cookie,
      );
      final json = HttpClient.decodeLenientJson(res.data ?? '');
      if (json is! Map || json['data'] is! Map) return const [];
      final videoList = (json['data'] as Map)['video_list'];
      if (videoList is! List || videoList.isEmpty) return const [];

      const order = ['4k', '2k', 'super', 'high', 'normal', 'low'];
      const labels = {
        '4k': '4K 流畅',
        '2k': '2K',
        'super': '超清',
        'high': '高清',
        'normal': '标清',
        'low': '流畅',
      };

      final variants = <StreamVariant>[];
      final seenUrls = <String>{};
      final headers = playbackHeadersFor(mergedCookie);

      for (final target in order) {
        for (final entry in videoList) {
          if (entry is! Map) continue;
          final resTag = (entry['resolution'] ?? '').toString().toLowerCase();
          final videoInfo = entry['video_info'];
          final url = videoInfo is Map
              ? (videoInfo['url'] ?? '').toString().trim()
              : '';
          if (resTag == target && url.isNotEmpty && seenUrls.add(url)) {
            variants.add(
              StreamVariant(
                label: labels[target] ?? target.toUpperCase(),
                url: url,
                headers: headers,
                useLocalProxy: false,
              ),
            );
            break;
          }
        }
      }
      return variants;
    } catch (_) {
      return const [];
    }
  }

  String _genRequestId() {
    String hex(int len) => List.generate(
          len,
          (_) => _random.nextInt(16).toRadixString(16),
        ).join();
    return '${hex(8)}-${hex(4)}-${hex(4)}-${hex(4)}-${hex(12)}';
  }

  static String _readNestedString(Map<dynamic, dynamic> root, List<String> path) {
    dynamic cur = root;
    for (final key in path) {
      if (cur is Map && cur.containsKey(key)) {
        cur = cur[key];
      } else {
        return '';
      }
    }
    return (cur ?? '').toString().trim();
  }

  static int _toInt(dynamic value) {
    if (value is num) return value.toInt();
    return int.tryParse((value ?? '').toString()) ?? 0;
  }
}
