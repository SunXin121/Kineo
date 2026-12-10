import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../storage/config_backup_service.dart';
import 'source_manager.dart';

/// Supported configuration payload types pushed from a phone browser over LAN.
enum LanPushType {
  subscriptionUrl,
  subscriptionJson,
  fullConfig,
  quarkCookie,
  ucCookie,
  baiduCookie,
  tmdbToken;

  String get wireName => switch (this) {
        LanPushType.subscriptionUrl => 'subscription_url',
        LanPushType.subscriptionJson => 'subscription_json',
        LanPushType.fullConfig => 'full_config',
        LanPushType.quarkCookie => 'quark_cookie',
        LanPushType.ucCookie => 'uc_cookie',
        LanPushType.baiduCookie => 'baidu_cookie',
        LanPushType.tmdbToken => 'tmdb_token',
      };

  static LanPushType? parse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    return switch (normalized) {
      'subscription_url' || 'url' || 'sub_url' => LanPushType.subscriptionUrl,
      'subscription_json' || 'json' || 'sub_json' =>
        LanPushType.subscriptionJson,
      'full_config' || 'backup' || 'config' || 'kineo_config' =>
        LanPushType.fullConfig,
      'quark_cookie' || 'quark' => LanPushType.quarkCookie,
      'uc_cookie' || 'uc' => LanPushType.ucCookie,
      'baidu_cookie' || 'baidu' => LanPushType.baiduCookie,
      'tmdb_token' || 'tmdb' => LanPushType.tmdbToken,
      _ => null,
    };
  }
}

class LanPushPayload {
  const LanPushPayload({
    required this.type,
    required this.value,
    this.fileName = '',
    this.importMode = ConfigImportMode.merge,
    this.importCredentials = true,
    this.importUserData = true,
  });

  final LanPushType type;
  final String value;
  final String fileName;
  final ConfigImportMode importMode;
  final bool importCredentials;
  final bool importUserData;
}

class LanPushResult {
  const LanPushResult({
    required this.ok,
    required this.message,
    this.siteCount = 0,
    this.liveCount = 0,
    this.statusCode,
  });

  final bool ok;
  final String message;
  final int siteCount;
  final int liveCount;
  final int? statusCode;
}

typedef LanPushHandler = Future<LanPushResult> Function(LanPushPayload payload);
typedef LanConfigExportHandler = Future<String> Function({
  required bool includeCredentials,
  required bool includeUserData,
});

/// Ephemeral pure-Dart `dart:io` LAN push server for zero-typing TV / desktop
/// configuration via phone QR scan.
///
/// Listens on `0.0.0.0:9988` (falling back to an ephemeral port if occupied)
/// ONLY while the QR modal is open, and strictly closes its socket on [stop].
class LanPushServer {
  LanPushServer({
    required this.onPush,
    this.onExportConfig,
    this.preferredPort = defaultPort,
    this.maxBodyBytes = defaultMaxBodyBytes,
  });

  static const int defaultPort = 9988;
  static const int defaultMaxBodyBytes = 8 * 1024 * 1024; // 8 MB cap

  final LanPushHandler onPush;
  final LanConfigExportHandler? onExportConfig;
  final int preferredPort;
  final int maxBodyBytes;

  HttpServer? _server;
  String? _lanIp;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  String? get lanIp => _lanIp;
  String? get pushUrl {
    final ip = _lanIp;
    final p = _server?.port;
    if (ip == null || p == null) return null;
    return 'http://$ip:$p/';
  }

  /// Starts the LAN push HTTP server and returns the scannable `http://<ip>:<port>/` URL.
  Future<String> start({int? portOverride}) async {
    if (_server != null) {
      return pushUrl!;
    }

    final targetPort = portOverride ?? preferredPort;
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, targetPort);
    } on SocketException {
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }

    _server = server;
    _lanIp = await detectLocalLanIpv4();

    server.listen(
      (request) {
        unawaited(_handleRequest(request));
      },
      onError: (_) {
        // Ignore transient LAN client socket errors.
      },
    );

    return pushUrl!;
  }

  /// Strictly closes the listening socket and releases the port immediately.
  Future<void> stop() async {
    final server = _server;
    _server = null;
    _lanIp = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {
        // Ignore shutdown races.
      }
    }
  }

  /// Applies a [LanPushPayload] directly against [SourceManager] and returns a
  /// clear Chinese result suitable for both the TV/desktop UI and phone browser.
  static Future<LanPushResult> applyPayloadToSourceManager(
    SourceManager manager,
    LanPushPayload payload,
  ) async {
    final value = payload.value.trim();
    if (value.isEmpty) {
      return const LanPushResult(
        ok: false,
        message: '推送内容不能为空',
        statusCode: HttpStatus.badRequest,
      );
    }

    switch (payload.type) {
      case LanPushType.subscriptionUrl:
        final uri = Uri.tryParse(value);
        if (uri == null ||
            (uri.scheme != 'http' && uri.scheme != 'https') ||
            uri.host.isEmpty) {
          return const LanPushResult(
            ok: false,
            message: '订阅链接必须是有效的 http:// 或 https:// 地址',
            statusCode: HttpStatus.badRequest,
          );
        }
        try {
          final res = await manager.importSubscription(value);
          if (res.sites.isEmpty && res.lives.isEmpty) {
            return const LanPushResult(
              ok: false,
              message: '订阅解析完成，但未发现可用的跨平台站源或直播源',
              statusCode: HttpStatus.badRequest,
            );
          }
          if (res.sites.isNotEmpty) {
            unawaited(manager.loadHome(forceRefresh: true));
          }
          return LanPushResult(
            ok: true,
            message: '已导入 ${res.sites.length} 个站源、${res.lives.length} 个直播源',
            siteCount: res.sites.length,
            liveCount: res.lives.length,
          );
        } catch (e) {
          return LanPushResult(
            ok: false,
            message: '在线订阅拉取或解析失败：$e',
            statusCode: HttpStatus.badRequest,
          );
        }

      case LanPushType.subscriptionJson:
        try {
          if (ConfigBackupService.isKineoConfigBackupText(value)) {
            final bundle = manager.configBackupService.parseBackupText(
              value,
              subscriptionLoader: manager.subscriptionLoader,
            );
            final importRes = await manager.configBackupService.applyBackup(
              manager,
              bundle,
              options: ConfigImportOptions(
                mode: payload.importMode,
                importCredentials: payload.importCredentials,
                importUserData: payload.importUserData,
                refreshHome: (bundle.sites?.isNotEmpty ?? false),
              ),
            );
            return LanPushResult(
              ok: true,
              message: importRes.summaryMessage,
              siteCount: importRes.sitesImported,
              liveCount: importRes.liveSourcesImported,
            );
          }
          final res = manager.subscriptionLoader.parseSubscriptionText(value);
          if (res.sites.isEmpty && res.lives.isEmpty) {
            return const LanPushResult(
              ok: false,
              message: 'JSON 内容中未找到有效的站源或直播源',
              statusCode: HttpStatus.badRequest,
            );
          }
          await manager.applySubscriptionResult(res);
          if (res.sites.isNotEmpty) {
            unawaited(manager.loadHome(forceRefresh: true));
          }
          return LanPushResult(
            ok: true,
            message: '已导入 ${res.sites.length} 个站源、${res.lives.length} 个直播源',
            siteCount: res.sites.length,
            liveCount: res.lives.length,
          );
        } catch (e) {
          return LanPushResult(
            ok: false,
            message: 'JSON 解析失败，请检查格式是否正确：$e',
            statusCode: HttpStatus.badRequest,
          );
        }

      case LanPushType.fullConfig:
        try {
          final bundle = manager.configBackupService.parseBackupText(
            value,
            subscriptionLoader: manager.subscriptionLoader,
          );
          final importRes = await manager.configBackupService.applyBackup(
            manager,
            bundle,
            options: ConfigImportOptions(
              mode: payload.importMode,
              importCredentials: payload.importCredentials,
              importUserData: payload.importUserData,
              refreshHome: (bundle.sites?.isNotEmpty ?? false),
            ),
          );
          return LanPushResult(
            ok: true,
            message: importRes.summaryMessage,
            siteCount: importRes.sitesImported,
            liveCount: importRes.liveSourcesImported,
          );
        } catch (e) {
          return LanPushResult(
            ok: false,
            message:
                '整机配置导入失败：${e.toString().replaceFirst('FormatException: ', '')}',
            statusCode: HttpStatus.badRequest,
          );
        }

      case LanPushType.quarkCookie:
        await manager.storage.setQuarkCookie(value);
        return const LanPushResult(
          ok: true,
          message: '夸克网盘 Cookie 已同步保存',
        );

      case LanPushType.ucCookie:
        await manager.storage.setUcCookie(value);
        return const LanPushResult(
          ok: true,
          message: 'UC 网盘 Cookie 已同步保存',
        );

      case LanPushType.baiduCookie:
        await manager.storage.setBaiduCookie(value);
        return const LanPushResult(
          ok: true,
          message: '百度网盘 Cookie 已同步保存',
        );

      case LanPushType.tmdbToken:
        await manager.storage.setTmdbToken(value);
        return const LanPushResult(
          ok: true,
          message: 'TMDB Token 已同步保存',
        );
    }
  }

  /// Probes local network interfaces and selects the best private LAN IPv4
  /// address (`192.168.*` > `10.*` > `172.16-31.*`), skipping loopback,
  /// link-local (`169.254.*`), and deprioritizing virtual/TUN adapters.
  static Future<String> detectLocalLanIpv4() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );
      return selectBestLanIpv4(
        interfaces
            .expand(
              (iface) => iface.addresses.map(
                (addr) => (interfaceName: iface.name, address: addr.address),
              ),
            )
            .toList(),
      );
    } catch (_) {
      return '127.0.0.1';
    }
  }

  /// Pure selector exposed for deterministic testing of IPv4 ranking rules.
  static String selectBestLanIpv4(
    List<({String interfaceName, String address})> candidates,
  ) {
    String? bestIp;
    var bestScore = -1;

    for (final item in candidates) {
      final ip = item.address.trim();
      if (ip.isEmpty || ip.startsWith('127.') || ip.startsWith('169.254.')) {
        continue;
      }
      final score = _scoreLanCandidate(item.interfaceName, ip);
      if (score > bestScore) {
        bestScore = score;
        bestIp = ip;
      }
    }

    return bestIp ?? '127.0.0.1';
  }

  static int _scoreLanCandidate(String ifaceName, String ip) {
    final lowerName = ifaceName.toLowerCase();
    final isVirtual = lowerName.startsWith('utun') ||
        lowerName.startsWith('tun') ||
        lowerName.startsWith('tap') ||
        lowerName.startsWith('docker') ||
        lowerName.startsWith('vmnet') ||
        lowerName.startsWith('bridge') ||
        lowerName.startsWith('awdl') ||
        lowerName.startsWith('llw') ||
        lowerName.startsWith('pdp_ip');

    int base;
    if (ip.startsWith('192.168.')) {
      base = 300;
    } else if (ip.startsWith('10.')) {
      base = 240;
    } else if (_isPrivate172(ip)) {
      base = 200;
    } else if (ip.startsWith('198.18.') || ip.startsWith('198.19.')) {
      // Proxy TUN fake-IP range
      base = 20;
    } else {
      base = 100;
    }

    if (isVirtual) {
      base -= 120;
    } else if (lowerName == 'en0' ||
        lowerName == 'wlan0' ||
        lowerName == 'eth0') {
      base += 20;
    }
    return base;
  }

  static bool _isPrivate172(String ip) {
    if (!ip.startsWith('172.')) return false;
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final second = int.tryParse(parts[1]) ?? -1;
    return second >= 16 && second <= 31;
  }

  // ---------------------------------------------------------------------------
  // HTTP Handling
  // ---------------------------------------------------------------------------

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    response.headers.set('Cache-Control', 'no-store');

    try {
      final path = request.uri.path;
      final method = request.method.toUpperCase();

      if (method == 'GET' && (path == '/' || path == '/index.html')) {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.html;
        response.write(_pushWebHtml);
        await response.close();
        return;
      }

      if (method == 'GET' && path == '/api/export') {
        await _handleExportApi(request);
        return;
      }

      if (method == 'POST' && path == '/api/push') {
        await _handlePushApi(request);
        return;
      }

      await _writeJson(
        response,
        HttpStatus.notFound,
        const {'ok': false, 'message': '接口不存在'},
      );
    } catch (_) {
      try {
        await _writeJson(
          response,
          HttpStatus.internalServerError,
          const {'ok': false, 'message': '本地推送服务处理异常'},
        );
      } catch (_) {
        // Ignore broken client socket.
      }
    }
  }

  Future<void> _handleExportApi(HttpRequest request) async {
    final response = request.response;
    final exporter = onExportConfig;
    if (exporter == null) {
      await _writeJson(
        response,
        HttpStatus.notImplemented,
        const {'ok': false, 'message': '当前设备未启用配置导出接口'},
      );
      return;
    }

    bool readQueryBool(String key, bool fallback) {
      final raw = request.uri.queryParameters[key]?.trim().toLowerCase();
      if (raw == null || raw.isEmpty) return fallback;
      if (raw == '0' || raw == 'false' || raw == 'no') return false;
      if (raw == '1' || raw == 'true' || raw == 'yes') return true;
      return fallback;
    }

    final includeCredentials = readQueryBool('credentials', true);
    final includeUserData = readQueryBool('userdata', true);
    final jsonText = await exporter(
      includeCredentials: includeCredentials,
      includeUserData: includeUserData,
    );
    final fileName = ConfigBackupService.buildBackupFileName();

    response.statusCode = HttpStatus.ok;
    response.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    response.headers.set(
      'Content-Disposition',
      'attachment; filename="$fileName"',
    );
    response.write(jsonText);
    await response.close();
  }

  Future<void> _handlePushApi(HttpRequest request) async {
    final response = request.response;

    if (request.contentLength > maxBodyBytes) {
      await _writeJson(
        response,
        HttpStatus.requestEntityTooLarge,
        const {'ok': false, 'message': '推送内容超过 8 MB 上限'},
      );
      return;
    }

    final bytes = <int>[];
    await for (final chunk in request) {
      if (bytes.length + chunk.length > maxBodyBytes) {
        await _writeJson(
          response,
          HttpStatus.requestEntityTooLarge,
          const {'ok': false, 'message': '推送内容超过 8 MB 上限'},
        );
        return;
      }
      bytes.addAll(chunk);
    }

    final String rawBody;
    try {
      rawBody = utf8.decode(bytes);
    } catch (_) {
      await _writeJson(
        response,
        HttpStatus.badRequest,
        const {'ok': false, 'message': '请求体不是有效的 UTF-8 文本'},
      );
      return;
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(rawBody);
    } catch (_) {
      await _writeJson(
        response,
        HttpStatus.badRequest,
        const {'ok': false, 'message': '请求体不是合法的 JSON 格式'},
      );
      return;
    }

    if (decoded is! Map) {
      await _writeJson(
        response,
        HttpStatus.badRequest,
        const {'ok': false, 'message': '请求体必须为 JSON 对象'},
      );
      return;
    }

    final payload = _extractPayload(decoded);
    if (payload == null) {
      await _writeJson(
        response,
        HttpStatus.badRequest,
        const {'ok': false, 'message': '缺少有效的推送类型 (type) 或内容 (value)'},
      );
      return;
    }

    final result = await onPush(payload);
    final status =
        result.statusCode ?? (result.ok ? HttpStatus.ok : HttpStatus.badRequest);
    await _writeJson(response, status, {
      'ok': result.ok,
      'message': result.message,
      'siteCount': result.siteCount,
      'liveCount': result.liveCount,
    });
  }

  static LanPushPayload? _extractPayload(Map<dynamic, dynamic> body) {
    final mode = ConfigImportMode.parse(body['mode']?.toString());
    final importCreds = body['importCredentials'] is bool
        ? body['importCredentials'] as bool
        : true;
    final importUserData = body['importUserData'] is bool
        ? body['importUserData'] as bool
        : true;

    final explicitType = LanPushType.parse(body['type']?.toString());
    if (explicitType != null) {
      final rawVal = body['value'];
      final val = rawVal is String
          ? rawVal
          : (rawVal != null ? jsonEncode(rawVal) : '');
      if (val.trim().isEmpty) return null;
      return LanPushPayload(
        type: explicitType,
        value: val,
        fileName: (body['fileName'] ?? '').toString().trim(),
        importMode: mode,
        importCredentials: importCreds,
        importUserData: importUserData,
      );
    }

    if (body['config'] != null || body['backup'] != null) {
      final rawVal = body['backup'] ?? body['config'];
      final val = rawVal is String ? rawVal : jsonEncode(rawVal);
      if (val.trim().isNotEmpty) {
        return LanPushPayload(
          type: LanPushType.fullConfig,
          value: val,
          importMode: mode,
          importCredentials: importCreds,
          importUserData: importUserData,
        );
      }
    }

    // Convenience fallback keys for manual curl/script pushes.
    if (body['url'] is String && (body['url'] as String).trim().isNotEmpty) {
      return LanPushPayload(
        type: LanPushType.subscriptionUrl,
        value: (body['url'] as String).trim(),
      );
    }
    if (body['json'] != null) {
      final val = body['json'] is String
          ? (body['json'] as String)
          : jsonEncode(body['json']);
      if (val.trim().isNotEmpty) {
        return LanPushPayload(type: LanPushType.subscriptionJson, value: val);
      }
    }
    if (body['quarkCookie'] is String &&
        (body['quarkCookie'] as String).trim().isNotEmpty) {
      return LanPushPayload(
        type: LanPushType.quarkCookie,
        value: (body['quarkCookie'] as String).trim(),
      );
    }
    if (body['ucCookie'] is String &&
        (body['ucCookie'] as String).trim().isNotEmpty) {
      return LanPushPayload(
        type: LanPushType.ucCookie,
        value: (body['ucCookie'] as String).trim(),
      );
    }
    if (body['baiduCookie'] is String &&
        (body['baiduCookie'] as String).trim().isNotEmpty) {
      return LanPushPayload(
        type: LanPushType.baiduCookie,
        value: (body['baiduCookie'] as String).trim(),
      );
    }
    if (body['baidu_cookie'] is String &&
        (body['baidu_cookie'] as String).trim().isNotEmpty) {
      return LanPushPayload(
        type: LanPushType.baiduCookie,
        value: (body['baidu_cookie'] as String).trim(),
      );
    }
    if (body['tmdbToken'] is String &&
        (body['tmdbToken'] as String).trim().isNotEmpty) {
      return LanPushPayload(
        type: LanPushType.tmdbToken,
        value: (body['tmdbToken'] as String).trim(),
      );
    }
    return null;
  }

  static Future<void> _writeJson(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> data,
  ) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(data));
    await response.close();
  }

  // ---------------------------------------------------------------------------
  // Embedded Dark Mobile-First Responsive Web UI (`GET /`)
  // ---------------------------------------------------------------------------

  static const String _pushWebHtml = r'''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1" />
<title>Kineo 局域网扫码推送配置</title>
<style>
  :root {
    --bg: #0A0B0E;
    --card: #14171F;
    --elev: #1C202B;
    --line: rgba(255,255,255,0.09);
    --text: #F5F6FA;
    --muted: #9BA3B4;
    --red: #E50914;
    --red-hover: #F6121D;
    --ok: #22C55E;
    --err: #EF4444;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    min-height: 100vh;
    background: radial-gradient(circle at top, #1A1D29 0%, var(--bg) 52%);
    color: var(--text);
    font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Microsoft YaHei", sans-serif;
    padding: 20px 16px 40px;
  }
  .wrap { max-width: 560px; margin: 0 auto; }
  .header {
    display: flex;
    align-items: center;
    justify-content: space-between;
    margin-bottom: 18px;
  }
  .brand { font-size: 20px; font-weight: 800; letter-spacing: 0.4px; }
  .brand span { color: var(--red); }
  .badge {
    font-size: 11px;
    color: var(--muted);
    background: var(--elev);
    border: 1px solid var(--line);
    padding: 4px 10px;
    border-radius: 999px;
  }
  .tabs {
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    gap: 8px;
    margin-bottom: 14px;
  }
  .check-row {
    display: flex;
    flex-wrap: wrap;
    gap: 12px;
    margin: 10px 0 6px;
  }
  .check-item {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    font-size: 12.5px;
    color: var(--text);
    cursor: pointer;
    margin: 0;
  }
  .mode-row {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 8px;
    margin-top: 10px;
  }
  .mode-btn {
    padding: 9px 10px;
    border-radius: 10px;
    border: 1px solid var(--line);
    background: var(--elev);
    color: var(--muted);
    font-size: 12.5px;
    font-weight: 600;
    cursor: pointer;
  }
  .mode-btn.active {
    border-color: var(--red);
    color: #fff;
    background: rgba(229, 9, 20, 0.22);
  }
  button.secondary {
    width: 100%;
    margin-top: 10px;
    padding: 11px 16px;
    border: 1px solid var(--line);
    border-radius: 11px;
    background: var(--elev);
    color: var(--text);
    font-size: 13.5px;
    font-weight: 700;
    cursor: pointer;
  }
  .tab {
    border: 1px solid var(--line);
    background: var(--card);
    color: var(--muted);
    padding: 10px 8px;
    border-radius: 12px;
    font-size: 13px;
    font-weight: 600;
    cursor: pointer;
    transition: all .15s ease;
  }
  .tab.active {
    background: var(--red);
    border-color: var(--red);
    color: #fff;
  }
  .card {
    background: var(--card);
    border: 1px solid var(--line);
    border-radius: 16px;
    padding: 18px;
    box-shadow: 0 12px 32px rgba(0,0,0,0.35);
  }
  .panel { display: none; }
  .panel.active { display: block; }
  h2 { margin: 0 0 6px; font-size: 16px; }
  p.desc { margin: 0 0 14px; font-size: 12.5px; color: var(--muted); line-height: 1.5; }
  label { display: block; font-size: 12.5px; color: var(--muted); margin: 12px 0 6px; }
  input[type="text"], textarea {
    width: 100%;
    background: var(--elev);
    color: var(--text);
    border: 1px solid var(--line);
    border-radius: 11px;
    padding: 11px 12px;
    font-size: 13.5px;
    outline: none;
    font-family: inherit;
  }
  textarea { resize: vertical; min-height: 120px; line-height: 1.45; }
  textarea.code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
  input:focus, textarea:focus { border-color: var(--red); }
  .file-row {
    display: flex;
    align-items: center;
    gap: 10px;
    margin-bottom: 10px;
  }
  .file-btn {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    padding: 9px 14px;
    border-radius: 10px;
    background: var(--elev);
    border: 1px solid var(--line);
    color: var(--text);
    font-size: 13px;
    font-weight: 600;
    cursor: pointer;
  }
  .file-name { font-size: 12px; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  button.primary {
    width: 100%;
    margin-top: 14px;
    padding: 12px 16px;
    border: 0;
    border-radius: 11px;
    background: var(--red);
    color: #fff;
    font-size: 14px;
    font-weight: 700;
    cursor: pointer;
  }
  button.primary:active { background: var(--red-hover); }
  button.primary:disabled { opacity: 0.55; cursor: wait; }
  .mini-group {
    padding: 12px;
    background: rgba(255,255,255,0.02);
    border: 1px solid var(--line);
    border-radius: 12px;
    margin-bottom: 12px;
  }
  .mini-group:last-child { margin-bottom: 0; }
  .status {
    margin-top: 14px;
    padding: 12px 14px;
    border-radius: 12px;
    font-size: 13px;
    line-height: 1.5;
    display: none;
    border: 1px solid transparent;
  }
  .status.ok {
    display: block;
    background: rgba(34, 197, 94, 0.14);
    border-color: rgba(34, 197, 94, 0.4);
    color: #86EFAC;
  }
  .status.err {
    display: block;
    background: rgba(239, 68, 68, 0.14);
    border-color: rgba(239, 68, 68, 0.4);
    color: #FCA5A5;
  }
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div class="brand">Kineo <span>局域网推送</span></div>
    <div class="badge">同 Wi-Fi 直连 · 零云端中转</div>
  </div>

  <div class="tabs">
    <button id="tab-url" class="tab active" onclick="switchTab('url', this)">订阅链接</button>
    <button id="tab-json" class="tab" onclick="switchTab('json', this)">传 JSON</button>
    <button id="tab-auth" class="tab" onclick="switchTab('auth', this)">网盘/TMDB</button>
    <button id="tab-backup" class="tab" onclick="switchTab('backup', this)">整机备份</button>
  </div>

  <div class="card">
    <div id="panel-url" class="panel active">
      <h2>推送在线订阅 URL</h2>
      <p class="desc">支持 TVBox JSON 订阅链接、单站 CMS 或网盘目录站地址，推送后设备自动导入并刷新首页。</p>
      <label for="subUrl">订阅地址 (http / https)</label>
      <input id="subUrl" type="text" placeholder="https://.../kineo_sources.json" autocomplete="off" />
      <button class="primary" onclick="pushData('subscription_url', document.getElementById('subUrl').value, this)">一键推送订阅</button>
    </div>

    <div id="panel-json" class="panel">
      <h2>粘贴 JSON 或上传本地 .json 文件</h2>
      <p class="desc">可直接选择手机里的 <code>kineo_sources.json</code> 文件，或直接粘贴整段 JSON / Base64 订阅内容。</p>
      <div class="file-row">
        <label class="file-btn" style="margin:0;">
          选择本地 .json 文件
          <input id="jsonFile" type="file" accept=".json,.txt,application/json,text/plain" style="display:none;" onchange="loadJsonFile(this)" />
        </label>
        <span id="fileName" class="file-name">未选择文件</span>
      </div>
      <textarea id="jsonText" class="code" placeholder='{"sites": [...], "lives": [...]}'></textarea>
      <button class="primary" onclick="pushData('subscription_json', document.getElementById('jsonText').value, this, currentFileName)">一键导入 JSON 配置</button>
    </div>

    <div id="panel-auth" class="panel">
      <h2>零打字同步网盘 Cookie 与 TMDB</h2>
      <p class="desc">适合电视端快速配置，所有凭据仅在当前局域网内直传到目标设备本地存储。</p>
      <div class="mini-group">
        <label style="margin-top:0;" for="quarkCookie">夸克网盘 Cookie</label>
        <textarea id="quarkCookie" style="min-height:72px;" placeholder="粘贴完整夸克网页端 Cookie..."></textarea>
        <button class="primary" style="margin-top:10px;" onclick="pushData('quark_cookie', document.getElementById('quarkCookie').value, this)">推送夸克 Cookie</button>
      </div>
      <div class="mini-group">
        <label style="margin-top:0;" for="ucCookie">UC 网盘 Cookie</label>
        <textarea id="ucCookie" style="min-height:72px;" placeholder="粘贴完整 UC 网盘 Cookie..."></textarea>
        <button class="primary" style="margin-top:10px;" onclick="pushData('uc_cookie', document.getElementById('ucCookie').value, this)">推送 UC Cookie</button>
      </div>
      <div class="mini-group">
        <label style="margin-top:0;" for="baiduCookie">百度网盘 Cookie (BDUSS=...; STOKEN=...)</label>
        <textarea id="baiduCookie" style="min-height:72px;" placeholder="粘贴包含 BDUSS / STOKEN 的百度网盘 Cookie..."></textarea>
        <button class="primary" style="margin-top:10px;" onclick="pushData('baidu_cookie', document.getElementById('baiduCookie').value, this)">推送百度 Cookie</button>
      </div>
      <div class="mini-group">
        <label style="margin-top:0;" for="tmdbToken">TMDB API Key / Bearer Token</label>
        <input id="tmdbToken" type="text" placeholder="可选 TMDB 刮削密钥..." autocomplete="off" />
        <button class="primary" style="margin-top:10px;" onclick="pushData('tmdb_token', document.getElementById('tmdbToken').value, this)">推送 TMDB Token</button>
      </div>
    </div>

    <div id="panel-backup" class="panel">
      <h2>整机配置一键备份与恢复</h2>
      <p class="desc">可将当前设备的全部站源、直播源、PanSou、弹幕、去广告、主题、网盘 Cookie 及观影历史打包为 .json 下载保存，或一键恢复到此设备。</p>
      <div class="mini-group">
        <label style="margin-top:0;">导出当前设备配置</label>
        <div class="check-row">
          <label class="check-item"><input id="expCreds" type="checkbox" checked /> 包含网盘 Cookie / 密钥</label>
          <label class="check-item"><input id="expUser" type="checkbox" checked /> 包含观影历史与收藏</label>
        </div>
        <button class="secondary" onclick="downloadBackup()">一键下载整机配置文件 (.json)</button>
      </div>
      <div class="mini-group">
        <label style="margin-top:0;">恢复整机配置到此设备</label>
        <div class="file-row">
          <label class="file-btn" style="margin:0;">
            选择配置备份 .json
            <input id="backupFile" type="file" accept=".json,.txt,application/json,text/plain" style="display:none;" onchange="loadBackupFile(this)" />
          </label>
          <span id="backupFileName" class="file-name">未选择文件</span>
        </div>
        <textarea id="backupText" class="code" placeholder='{"format":"kineo_config_backup", ...}'></textarea>
        <div class="mode-row">
          <button id="modeMerge" class="mode-btn active" type="button" onclick="setBackupMode('merge')">合并导入（推荐）</button>
          <button id="modeReplace" class="mode-btn" type="button" onclick="setBackupMode('replace')">覆盖导入（替换）</button>
        </div>
        <div class="check-row">
          <label class="check-item"><input id="impCreds" type="checkbox" checked /> 导入网盘 Cookie / 密钥</label>
          <label class="check-item"><input id="impUser" type="checkbox" checked /> 导入观影历史与收藏</label>
        </div>
        <button class="primary" onclick="pushBackup(this)">一键恢复配置到此设备</button>
      </div>
    </div>

    <div id="statusBox" class="status"></div>
  </div>
</div>

<script>
let currentFileName = '';
let currentBackupFileName = '';
let backupMode = 'merge';
function switchTab(id, btn) {
  document.querySelectorAll('.tab').forEach(b => b.classList.remove('active'));
  document.querySelectorAll('.panel').forEach(p => p.classList.remove('active'));
  btn.classList.add('active');
  document.getElementById('panel-' + id).classList.add('active');
}
function setBackupMode(mode) {
  backupMode = mode;
  document.getElementById('modeMerge').classList.toggle('active', mode === 'merge');
  document.getElementById('modeReplace').classList.toggle('active', mode === 'replace');
}
function downloadBackup() {
  const c = document.getElementById('expCreds').checked ? '1' : '0';
  const u = document.getElementById('expUser').checked ? '1' : '0';
  window.location.href = '/api/export?credentials=' + c + '&userdata=' + u;
  showStatus(true, '已开始下载设备配置备份文件 (.json)');
}
function loadBackupFile(input) {
  const file = input.files && input.files[0];
  if (!file) return;
  if (file.size > 8 * 1024 * 1024) {
    showStatus(false, '配置文件超过 8 MB 上限');
    return;
  }
  currentBackupFileName = file.name || '';
  document.getElementById('backupFileName').textContent = currentBackupFileName;
  const reader = new FileReader();
  reader.onload = function(e) {
    document.getElementById('backupText').value = String(e.target.result || '');
    showStatus(true, '已读取备份文件「' + currentBackupFileName + '」，请点击下方按钮一键恢复');
  };
  reader.onerror = function() {
    showStatus(false, '读取本地备份文件失败');
  };
  reader.readAsText(file, 'utf-8');
}
async function pushBackup(btn) {
  const val = (document.getElementById('backupText').value || '').trim();
  if (!val) {
    showStatus(false, '请先选择配置备份文件或粘贴配置 JSON');
    return;
  }
  const origText = btn.textContent;
  btn.disabled = true;
  btn.textContent = '恢复中...';
  try {
    const res = await fetch('/api/push', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json; charset=utf-8' },
      body: JSON.stringify({
        type: 'full_config',
        value: val,
        fileName: currentBackupFileName,
        mode: backupMode,
        importCredentials: document.getElementById('impCreds').checked,
        importUserData: document.getElementById('impUser').checked
      })
    });
    const data = await res.json().catch(() => ({ ok: false, message: '设备返回了非 JSON 响应' }));
    showStatus(Boolean(res.ok && data.ok), data.message || (res.ok ? '配置恢复成功' : '配置恢复失败'));
  } catch (err) {
    showStatus(false, '无法连接到设备：' + err);
  } finally {
    btn.disabled = false;
    btn.textContent = origText;
  }
}
function showStatus(ok, msg) {
  const box = document.getElementById('statusBox');
  box.className = 'status ' + (ok ? 'ok' : 'err');
  box.textContent = msg;
}
function loadJsonFile(input) {
  const file = input.files && input.files[0];
  if (!file) return;
  if (file.size > 8 * 1024 * 1024) {
    showStatus(false, '文件超过 8 MB 上限，请精简后再上传');
    return;
  }
  currentFileName = file.name || '';
  document.getElementById('fileName').textContent = currentFileName;
  const reader = new FileReader();
  reader.onload = function(e) {
    document.getElementById('jsonText').value = String(e.target.result || '');
    showStatus(true, '已读取文件「' + currentFileName + '」，请点击下方按钮导入');
  };
  reader.onerror = function() {
    showStatus(false, '读取本地文件失败');
  };
  reader.readAsText(file, 'utf-8');
}
async function pushData(type, value, btn, fileName) {
  const trimmed = (value || '').trim();
  if (!trimmed) {
    showStatus(false, '请先填写或选择需要推送的内容');
    return;
  }
  const origText = btn.textContent;
  btn.disabled = true;
  btn.textContent = '推送中...';
  try {
    const res = await fetch('/api/push', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json; charset=utf-8' },
      body: JSON.stringify({ type: type, value: trimmed, fileName: fileName || '' })
    });
    const data = await res.json().catch(() => ({ ok: false, message: '设备返回了非 JSON 响应' }));
    showStatus(Boolean(res.ok && data.ok), data.message || (res.ok ? '推送成功' : '推送失败'));
  } catch (err) {
    showStatus(false, '无法连接到设备，请确认弹窗未关闭且手机与设备在同一 Wi-Fi：' + err);
  } finally {
    btn.disabled = false;
    btn.textContent = origText;
  }
}
(function() {
  const hash = (window.location.hash || '').replace('#', '').trim().toLowerCase();
  const btn = hash ? document.getElementById('tab-' + hash) : null;
  if (btn) switchTab(hash, btn);
})();
</script>
</body>
</html>
''';
}
