import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:xml/xml.dart';

import '../sources/lan_push_server.dart';
import '../utils/http_client.dart' as kineo_http;

/// Discovered DLNA / UPnP MediaRenderer device on the local network.
class DlnaDevice {
  const DlnaDevice({
    required this.udn,
    required this.friendlyName,
    required this.locationUrl,
    required this.avTransportControlUrl,
    this.renderingControlUrl = '',
    this.manufacturer = '',
    this.modelName = '',
    this.host = '',
  });

  final String udn;
  final String friendlyName;
  final String locationUrl;
  final String avTransportControlUrl;
  final String renderingControlUrl;
  final String manufacturer;
  final String modelName;
  final String host;

  String get subtitle {
    final model = [manufacturer.trim(), modelName.trim()]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    if (model.isNotEmpty && host.isNotEmpty) return '$model ($host)';
    if (model.isNotEmpty) return model;
    return host;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is DlnaDevice &&
            other.udn == udn &&
            other.avTransportControlUrl == avTransportControlUrl);
  }

  @override
  int get hashCode => Object.hash(udn, avTransportControlUrl);
}

/// Current playback position snapshot returned by SOAP `GetPositionInfo`.
class CastPositionInfo {
  const CastPositionInfo({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.trackUri = '',
    this.relTime = '00:00:00',
    this.trackDuration = '00:00:00',
  });

  static const CastPositionInfo empty = CastPositionInfo();

  final Duration position;
  final Duration duration;
  final String trackUri;
  final String relTime;
  final String trackDuration;
}

class _RelayedCastEntry {
  const _RelayedCastEntry({
    required this.sourceUrl,
    required this.headers,
    required this.isLocalFile,
    required this.fileName,
  });

  final String sourceUrl;
  final Map<String, String> headers;
  final bool isLocalFile;
  final String fileName;
}

/// Pure-Dart DLNA/UPnP MediaRenderer discovery, SOAP playback control, and
/// ephemeral LAN HTTP relay server for casting loopback-proxied, header-protected,
/// or local offline videos to TVs and set-top boxes on the same Wi-Fi.
class CastService {
  CastService({
    this.httpClientFactory,
    this.lanIpResolver,
  });

  static const String ssdpMulticastAddress = '239.255.255.250';
  static const int ssdpPort = 1900;
  static const String mediaRendererSearchTarget =
      'urn:schemas-upnp-org:device:MediaRenderer:1';
  static const String avTransportServiceType =
      'urn:schemas-upnp-org:service:AVTransport:1';
  static const String renderingControlServiceType =
      'urn:schemas-upnp-org:service:RenderingControl:1';

  static final RegExp _m3u8UriAttrRegex = RegExp(r'URI="([^"]+)"');
  static final RegExp _byteRangeRegex =
      RegExp(r'bytes\s*=\s*(\d*)\s*-\s*(\d*)', caseSensitive: false);

  final HttpClient Function()? httpClientFactory;
  final Future<String> Function()? lanIpResolver;

  final Random _random = Random.secure();
  final LinkedHashMap<String, _RelayedCastEntry> _relayEntries =
      LinkedHashMap();
  static const int _maxRelayEntries = 12;

  HttpServer? _relayServer;
  String? _relayLanIp;
  bool _disposed = false;

  bool get isRelayRunning => _relayServer != null && !_disposed;
  int? get relayPort => _relayServer?.port;

  // ---------------------------------------------------------------------------
  // 1. SSDP Discovery + UPnP Device Description Parsing
  // ---------------------------------------------------------------------------

  /// Sends SSDP `M-SEARCH` multicast probes (`MediaRenderer:1` and
  /// `AVTransport:1`) over UDP and fetches UPnP XML descriptions to return all
  /// usable DLNA renderers discovered within [timeout].
  Future<List<DlnaDevice>> discoverDevices({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final locations = <String>{};
    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? sub;

    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      try {
        socket.broadcastEnabled = true;
        socket.multicastHops = 4;
      } catch (_) {}

      final completer = Completer<void>();
      sub = socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          while (true) {
            final datagram = socket?.receive();
            if (datagram == null) break;
            final text = utf8.decode(datagram.data, allowMalformed: true);
            final loc = parseSsdpLocation(text);
            if (loc != null && loc.isNotEmpty) {
              locations.add(loc);
            }
          }
        },
        onError: (_) {
          if (!completer.isCompleted) completer.complete();
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
      );

      final dest = InternetAddress(ssdpMulticastAddress);
      final targets = [
        mediaRendererSearchTarget,
        avTransportServiceType,
      ];
      for (final st in targets) {
        final packet = utf8.encode(buildSsdpMSearchPacket(searchTarget: st));
        socket.send(packet, dest, ssdpPort);
      }

      // Send a quick second burst at 450ms to overcome UDP packet loss on Wi-Fi.
      final resendDelay = timeout > const Duration(milliseconds: 900)
          ? const Duration(milliseconds: 450)
          : Duration.zero;
      Timer? resendTimer;
      if (resendDelay > Duration.zero) {
        resendTimer = Timer(resendDelay, () {
          if (socket == null) return;
          try {
            final packet = utf8.encode(
              buildSsdpMSearchPacket(searchTarget: mediaRendererSearchTarget),
            );
            socket.send(packet, dest, ssdpPort);
          } catch (_) {}
        });
      }

      await Future.any<void>([
        completer.future,
        Future<void>.delayed(timeout),
      ]);
      resendTimer?.cancel();
    } catch (_) {
      // Restricted network / sandbox environments may disallow UDP multicast.
    } finally {
      await sub?.cancel();
      socket?.close();
    }

    if (locations.isEmpty) return const [];

    final devices = <DlnaDevice>[];
    final seenUdns = <String>{};
    await Future.wait(
      locations.map((loc) async {
        try {
          final xmlText = await _httpGetText(
            Uri.parse(loc),
            timeout: const Duration(seconds: 3),
          );
          final device = parseDeviceDescriptionXml(xmlText, loc);
          if (device != null && seenUdns.add(device.udn)) {
            devices.add(device);
          }
        } catch (_) {
          // Ignore unreachable or non-MediaRenderer UPnP devices.
        }
      }),
    );

    devices.sort(
      (a, b) => a.friendlyName.toLowerCase().compareTo(
            b.friendlyName.toLowerCase(),
          ),
    );
    return List<DlnaDevice>.unmodifiable(devices);
  }

  /// Builds a standard UPnP 1.1 SSDP `M-SEARCH` datagram payload.
  static String buildSsdpMSearchPacket({
    String searchTarget = mediaRendererSearchTarget,
    int mxSeconds = 3,
  }) {
    return 'M-SEARCH * HTTP/1.1\r\n'
        'HOST: $ssdpMulticastAddress:$ssdpPort\r\n'
        'MAN: "ssdp:discover"\r\n'
        'MX: $mxSeconds\r\n'
        'ST: $searchTarget\r\n'
        'USER-AGENT: Kineo/1.0 UPnP/1.1\r\n'
        '\r\n';
  }

  /// Extracts the `LOCATION:` header URL from an SSDP UDP response message.
  static String? parseSsdpLocation(String response) {
    final lines = const LineSplitter().convert(response);
    for (final line in lines) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final name = line.substring(0, idx).trim().toLowerCase();
      if (name == 'location') {
        final value = line.substring(idx + 1).trim();
        final uri = Uri.tryParse(value);
        if (uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty) {
          return value;
        }
      }
    }
    return null;
  }

  /// Parses a UPnP device description XML document and extracts a [DlnaDevice]
  /// if it exposes an `AVTransport` service with a valid `controlURL`.
  static DlnaDevice? parseDeviceDescriptionXml(
    String xmlText,
    String locationUrl,
  ) {
    final trimmed = xmlText.trim();
    if (trimmed.isEmpty) return null;
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(trimmed);
    } on XmlException {
      return null;
    }

    final locationUri = Uri.tryParse(locationUrl);
    if (locationUri == null) return null;

    final urlBaseText = _firstElementText(doc, 'URLBase');
    final baseUri =
        (urlBaseText.isNotEmpty ? Uri.tryParse(urlBaseText) : null) ??
            locationUri;

    String avTransportControl = '';
    String renderingControl = '';

    for (final service in doc.findAllElements('service', namespaceUri: '*')) {
      final serviceType = _childText(service, 'serviceType').toLowerCase();
      final controlUrl = _childText(service, 'controlURL');
      if (controlUrl.isEmpty) continue;
      final resolvedControl = baseUri.resolve(controlUrl).toString();
      if (serviceType.contains('avtransport')) {
        avTransportControl = resolvedControl;
      } else if (serviceType.contains('renderingcontrol')) {
        renderingControl = resolvedControl;
      }
    }

    if (avTransportControl.isEmpty) return null;

    final friendlyName = _firstElementText(doc, 'friendlyName');
    final manufacturer = _firstElementText(doc, 'manufacturer');
    final modelName = _firstElementText(doc, 'modelName');
    final udn = _firstElementText(doc, 'UDN');

    return DlnaDevice(
      udn: udn.isNotEmpty ? udn : avTransportControl,
      friendlyName: friendlyName.isNotEmpty ? friendlyName : locationUri.host,
      manufacturer: manufacturer,
      modelName: modelName,
      locationUrl: locationUrl,
      avTransportControlUrl: avTransportControl,
      renderingControlUrl: renderingControl,
      host: locationUri.host,
    );
  }

  // ---------------------------------------------------------------------------
  // 2. SOAP AVTransport & RenderingControl Commands
  // ---------------------------------------------------------------------------

  /// Sets the stream URI on [device] (optionally relaying loopback/headered/local
  /// URLs over the LAN HTTP relay first) and immediately starts playback.
  Future<void> setUriAndPlay(
    DlnaDevice device,
    String mediaUrl, {
    String title = 'Kineo Video',
    Map<String, String>? headers,
    bool autoRelayLan = true,
  }) async {
    final castUrl = autoRelayLan
        ? await resolveLanCastUrl(mediaUrl, headers: headers)
        : mediaUrl;

    // Best-effort Stop before replacing URI (some renderers require Stop first).
    try {
      await stop(device);
    } catch (_) {}

    final metadata = buildDidlLiteMetadata(
      title: title,
      url: castUrl,
      mimeType: _inferMimeType(castUrl),
    );

    await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: avTransportServiceType,
      action: 'SetAVTransportURI',
      args: {
        'InstanceID': '0',
        'CurrentURI': castUrl,
        'CurrentURIMetaData': metadata,
      },
    );

    await play(device);
  }

  Future<void> play(DlnaDevice device) {
    return _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: avTransportServiceType,
      action: 'Play',
      args: const {'InstanceID': '0', 'Speed': '1'},
    );
  }

  Future<void> pause(DlnaDevice device) {
    return _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: avTransportServiceType,
      action: 'Pause',
      args: const {'InstanceID': '0'},
    );
  }

  Future<void> stop(DlnaDevice device) {
    return _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: avTransportServiceType,
      action: 'Stop',
      args: const {'InstanceID': '0'},
    );
  }

  Future<void> seek(DlnaDevice device, Duration position) {
    final clamped = position.isNegative ? Duration.zero : position;
    return _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: avTransportServiceType,
      action: 'Seek',
      args: {
        'InstanceID': '0',
        'Unit': 'REL_TIME',
        'Target': formatDlnaDuration(clamped),
      },
    );
  }

  Future<CastPositionInfo> getPositionInfo(DlnaDevice device) async {
    final body = await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: avTransportServiceType,
      action: 'GetPositionInfo',
      args: const {'InstanceID': '0'},
    );
    return parsePositionInfoXml(body);
  }

  Future<void> setVolume(DlnaDevice device, int volume) async {
    if (device.renderingControlUrl.trim().isEmpty) {
      throw const FormatException('该投屏设备不支持音量调节 (缺少 RenderingControl)');
    }
    final clamped = volume.clamp(0, 100);
    await _sendSoapAction(
      controlUrl: device.renderingControlUrl,
      serviceType: renderingControlServiceType,
      action: 'SetVolume',
      args: {
        'InstanceID': '0',
        'Channel': 'Master',
        'DesiredVolume': clamped.toString(),
      },
    );
  }

  /// Builds a UPnP SOAP 1.1 XML envelope.
  static String buildSoapEnvelope({
    required String serviceType,
    required String action,
    required Map<String, String> args,
  }) {
    final buf = StringBuffer()
      ..write('<?xml version="1.0" encoding="utf-8"?>')
      ..write(
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">',
      )
      ..write('<s:Body>')
      ..write('<u:$action xmlns:u="$serviceType">');
    args.forEach((k, v) {
      buf
        ..write('<$k>')
        ..write(_xmlEscape(v))
        ..write('</$k>');
    });
    buf
      ..write('</u:$action>')
      ..write('</s:Body>')
      ..write('</s:Envelope>');
    return buf.toString();
  }

  /// Builds a DIDL-Lite metadata fragment embedded in `SetAVTransportURI`.
  static String buildDidlLiteMetadata({
    required String title,
    required String url,
    String mimeType = 'video/mp4',
  }) {
    final safeTitle = _xmlEscape(title.trim().isNotEmpty ? title.trim() : 'Kineo Video');
    final safeUrl = _xmlEscape(url);
    return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1">'
        '<dc:title>$safeTitle</dc:title>'
        '<upnp:class>object.item.videoItem</upnp:class>'
        '<res protocolInfo="http-get:*:$mimeType:*">$safeUrl</res>'
        '</item>'
        '</DIDL-Lite>';
  }

  /// Parses a SOAP `GetPositionInfoResponse` XML body into [CastPositionInfo].
  static CastPositionInfo parsePositionInfoXml(String soapXml) {
    final trimmed = soapXml.trim();
    if (trimmed.isEmpty) return CastPositionInfo.empty;
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(trimmed);
    } on XmlException {
      return CastPositionInfo.empty;
    }

    final relTime = _firstElementText(doc, 'RelTime');
    final trackDuration = _firstElementText(doc, 'TrackDuration');
    final trackUri = _firstElementText(doc, 'TrackURI');
    return CastPositionInfo(
      position: parseDlnaDuration(relTime),
      duration: parseDlnaDuration(trackDuration),
      trackUri: trackUri,
      relTime: relTime.isNotEmpty ? relTime : '00:00:00',
      trackDuration: trackDuration.isNotEmpty ? trackDuration : '00:00:00',
    );
  }

  /// Formats [duration] as `HH:MM:SS` for DLNA `Seek` targets.
  static String formatDlnaDuration(Duration duration) {
    final secs = duration.inSeconds < 0 ? 0 : duration.inSeconds;
    final h = secs ~/ 3600;
    final m = (secs % 3600) ~/ 60;
    final s = secs % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(h)}:${two(m)}:${two(s)}';
  }

  /// Parses DLNA `H:MM:SS` or `HH:MM:SS.fff` timestamps into a [Duration].
  static Duration parseDlnaDuration(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty ||
        cleaned.toUpperCase() == 'NOT_IMPLEMENTED' ||
        cleaned.toUpperCase() == 'UNKNOWN') {
      return Duration.zero;
    }
    final parts = cleaned.split(':');
    if (parts.length != 3) return Duration.zero;
    final h = int.tryParse(parts[0].trim()) ?? 0;
    final m = int.tryParse(parts[1].trim()) ?? 0;
    final secParts = parts[2].trim().split('.');
    final s = int.tryParse(secParts[0]) ?? 0;
    final ms = secParts.length > 1
        ? int.tryParse(secParts[1].padRight(3, '0').substring(0, 3)) ?? 0
        : 0;
    if (h < 0 || m < 0 || s < 0) return Duration.zero;
    return Duration(hours: h, minutes: m, seconds: s, milliseconds: ms);
  }

  // ---------------------------------------------------------------------------
  // 3. LAN HTTP Relay Server (Bridging 127.0.0.1 / Custom Headers / Local Files)
  // ---------------------------------------------------------------------------

  /// Resolves [url] into a LAN-accessible HTTP URL that TVs/boxes on the same
  /// Wi-Fi can stream directly.
  ///
  /// - If [url] is already a non-loopback `http(s)://` URL and [headers] is
  ///   null/empty, returns [url] unchanged.
  /// - If [url] points to `127.0.0.1` / `localhost` (e.g. `LocalStreamProxy`),
  ///   requires custom HTTP [headers] (`Referer`, `Cookie`, `User-Agent`), or
  ///   is a local file path, spins up a LAN relay server (`0.0.0.0:0` with the
  ///   detected LAN IPv4 address) and returns `http://<lanIp>:<port>/cast/<token>/<file>`.
  Future<String> resolveLanCastUrl(
    String url, {
    Map<String, String>? headers,
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('投屏播放地址不能为空');
    }

    final uri = Uri.tryParse(trimmed);
    final isHttp = uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
    final isLoopback = isHttp &&
        (uri.host == '127.0.0.1' ||
            uri.host == 'localhost' ||
            uri.host == '::1' ||
            uri.host == '0.0.0.0');
    final hasCustomHeaders = headers != null && headers.isNotEmpty;
    final isLocalFile = !isHttp;

    if (!isLoopback && !hasCustomHeaders && !isLocalFile) {
      return trimmed;
    }

    await _ensureRelayServerStarted();
    final port = _relayServer!.port;
    final lanIp = _relayLanIp ?? '127.0.0.1';

    final normalizedSource = isLocalFile && uri?.scheme == 'file'
        ? uri!.toFilePath()
        : trimmed;
    final fileName = _inferRelayFileName(normalizedSource);
    final token = _generateToken();

    _relayEntries[token] = _RelayedCastEntry(
      sourceUrl: normalizedSource,
      headers: headers != null
          ? Map<String, String>.unmodifiable(headers)
          : const {},
      isLocalFile: isLocalFile,
      fileName: fileName,
    );
    while (_relayEntries.length > _maxRelayEntries) {
      _relayEntries.remove(_relayEntries.keys.first);
    }

    return 'http://$lanIp:$port/cast/$token/$fileName';
  }

  /// Stops the LAN relay HTTP server and clears all registered relay tokens.
  Future<void> stopRelay() async {
    _relayEntries.clear();
    final server = _relayServer;
    _relayServer = null;
    _relayLanIp = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await stopRelay();
  }

  Future<void> _ensureRelayServerStarted() async {
    if (_relayServer != null) return;
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _relayServer = server;
    _relayLanIp = await (lanIpResolver?.call() ?? LanPushServer.detectLocalLanIpv4());
    server.listen(
      (request) {
        unawaited(_handleRelayRequest(request));
      },
      onError: (_) {},
    );
  }

  Future<void> _handleRelayRequest(HttpRequest request) async {
    final response = request.response;
    response.headers.set('Accept-Ranges', 'bytes');
    response.headers.set('transferMode.dlna.org', 'Streaming');
    response.headers.set('Access-Control-Allow-Origin', '*');

    try {
      final segs = request.uri.pathSegments;
      if (segs.length < 3 || segs[0] != 'cast') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final token = segs[1];
      final entry = _relayEntries[token];
      if (entry == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      if (entry.isLocalFile) {
        await _serveLocalRelay(request, token, entry, segs);
      } else {
        await _serveHttpRelay(request, token, entry, segs);
      }
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveLocalRelay(
    HttpRequest request,
    String token,
    _RelayedCastEntry entry,
    List<String> segs,
  ) async {
    final response = request.response;
    final baseFile = File(entry.sourceUrl);
    File targetFile = baseFile;

    if (segs.length >= 4 && segs[2] == 'rel') {
      final relPath = Uri.decodeComponent(segs.sublist(3).join('/'));
      if (relPath.contains('..')) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }
      targetFile = File(
        '${baseFile.parent.path}${Platform.pathSeparator}$relPath',
      );
    }

    if (!targetFile.existsSync()) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }

    final lowerPath = targetFile.path.toLowerCase();
    if (lowerPath.endsWith('.m3u8')) {
      final raw = await targetFile.readAsString();
      final prefix = 'http://${_relayLanIp ?? '127.0.0.1'}:${_relayServer!.port}'
          '/cast/$token/rel/';
      final rewritten = _rewriteLocalM3u8ForLan(raw, prefix);
      final bytes = utf8.encode(rewritten);
      response.statusCode = HttpStatus.ok;
      response.headers.contentType =
          ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
      response.contentLength = bytes.length;
      if (request.method.toUpperCase() != 'HEAD') {
        response.add(bytes);
      }
      await response.close();
      return;
    }

    final totalLen = targetFile.lengthSync();
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      _inferMimeType(targetFile.path),
    );

    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    var start = 0;
    var end = totalLen - 1;
    var isPartial = false;

    if (rangeHeader != null && totalLen > 0) {
      final parsed = _parseRangeHeader(rangeHeader, totalLen);
      if (parsed == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalLen');
        await response.close();
        return;
      }
      start = parsed.start;
      end = parsed.end;
      isPartial = true;
    }

    final length = totalLen == 0 ? 0 : (end - start + 1);
    response.statusCode = isPartial ? HttpStatus.partialContent : HttpStatus.ok;
    if (isPartial) {
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$totalLen',
      );
    }
    response.contentLength = length;

    if (request.method.toUpperCase() == 'HEAD' || length == 0) {
      await response.close();
      return;
    }

    await response.addStream(targetFile.openRead(start, end + 1));
    await response.close();
  }

  Future<void> _serveHttpRelay(
    HttpRequest request,
    String token,
    _RelayedCastEntry entry,
    List<String> segs,
  ) async {
    final response = request.response;
    final String upstreamUrl;
    if (segs.length >= 3 && segs[2] == 'sub') {
      final rawTarget = request.uri.queryParameters['u'] ?? '';
      if (rawTarget.isEmpty) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }
      upstreamUrl = rawTarget;
    } else {
      upstreamUrl = entry.sourceUrl;
    }

    final upstreamUri = Uri.parse(upstreamUrl);
    final client = _createHttpClient();
    try {
      final method = request.method.toUpperCase() == 'HEAD' ? 'HEAD' : 'GET';
      final upReq = await client.openUrl(method, upstreamUri);
      var hasUa = false;
      entry.headers.forEach((k, v) {
        if (k.toLowerCase() == 'user-agent') hasUa = true;
        upReq.headers.set(k, v);
      });
      if (!hasUa) {
        upReq.headers.set('User-Agent', kineo_http.HttpClient.desktopUserAgent);
      }
      final reqRange = request.headers.value(HttpHeaders.rangeHeader);
      if (reqRange != null && reqRange.isNotEmpty) {
        upReq.headers.set(HttpHeaders.rangeHeader, reqRange);
      }

      final upRes = await upReq.close();
      final contentType =
          upRes.headers.value(HttpHeaders.contentTypeHeader) ?? '';
      final looksM3u8 = upstreamUri.path.toLowerCase().endsWith('.m3u8') ||
          contentType.toLowerCase().contains('mpegurl');

      if (looksM3u8 && method == 'GET' && upRes.statusCode == HttpStatus.ok) {
        final text = await utf8.decodeStream(upRes);
        final prefix = 'http://${_relayLanIp ?? '127.0.0.1'}:${_relayServer!.port}'
            '/cast/$token/sub?u=';
        final rewritten = _rewriteRemoteM3u8ForLan(text, upstreamUri, prefix);
        final bytes = utf8.encode(rewritten);
        response.statusCode = HttpStatus.ok;
        response.headers.contentType =
            ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
        response.contentLength = bytes.length;
        response.add(bytes);
        await response.close();
        return;
      }

      response.statusCode = upRes.statusCode;
      if (contentType.isNotEmpty) {
        response.headers.set(HttpHeaders.contentTypeHeader, contentType);
      } else {
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          _inferMimeType(upstreamUrl),
        );
      }
      final contentRange = upRes.headers.value(HttpHeaders.contentRangeHeader);
      if (contentRange != null && contentRange.isNotEmpty) {
        response.headers.set(HttpHeaders.contentRangeHeader, contentRange);
      }
      if (upRes.contentLength >= 0) {
        response.contentLength = upRes.contentLength;
      }

      if (method == 'HEAD') {
        await upRes.drain<void>().catchError((_) {});
        await response.close();
        return;
      }

      await response.addStream(upRes);
      await response.close();
    } finally {
      client.close(force: true);
    }
  }

  // ---------------------------------------------------------------------------
  // Internal HTTP / XML Helpers
  // ---------------------------------------------------------------------------

  HttpClient _createHttpClient() {
    if (httpClientFactory != null) {
      return httpClientFactory!();
    }
    return HttpClient()..connectionTimeout = const Duration(seconds: 6);
  }

  Future<String> _httpGetText(
    Uri uri, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final client = _createHttpClient();
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      final res = await req.close().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.drain<void>().catchError((_) {});
        throw HttpException('HTTP ${res.statusCode}', uri: uri);
      }
      return await utf8.decodeStream(res).timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _sendSoapAction({
    required String controlUrl,
    required String serviceType,
    required String action,
    required Map<String, String> args,
  }) async {
    final uri = Uri.parse(controlUrl);
    final envelope = buildSoapEnvelope(
      serviceType: serviceType,
      action: action,
      args: args,
    );
    final payloadBytes = utf8.encode(envelope);
    final client = _createHttpClient();
    try {
      final req =
          await client.postUrl(uri).timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"');
      req.headers.set('SOAPAction', '"$serviceType#$action"');
      req.contentLength = payloadBytes.length;
      req.add(payloadBytes);

      final res = await req.close().timeout(const Duration(seconds: 6));
      final body = await utf8.decodeStream(res).timeout(const Duration(seconds: 6));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(
          'DLNA $action 失败 (HTTP ${res.statusCode})',
          uri: uri,
        );
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }

  String _generateToken() {
    final bytes = List<int>.generate(12, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _rewriteLocalM3u8ForLan(String content, String relPrefix) {
    final lines = const LineSplitter().convert(content);
    final out = <String>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-KEY') || line.startsWith('#EXT-X-MAP')) {
        final rewritten = line.replaceAllMapped(_m3u8UriAttrRegex, (m) {
          final target = m.group(1) ?? '';
          if (target.isEmpty || target.startsWith('http')) return m.group(0)!;
          return 'URI="$relPrefix${Uri.encodeComponent(target)}"';
        });
        out.add(rewritten);
        continue;
      }
      if (line.startsWith('#')) {
        out.add(line);
        continue;
      }
      if (line.startsWith('http://') || line.startsWith('https://')) {
        out.add(line);
      } else {
        out.add('$relPrefix${Uri.encodeComponent(line)}');
      }
    }
    return '${out.join('\n')}\n';
  }

  static String _rewriteRemoteM3u8ForLan(
    String content,
    Uri baseUri,
    String subPrefix,
  ) {
    final lines = const LineSplitter().convert(content);
    final out = <String>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-KEY') || line.startsWith('#EXT-X-MAP')) {
        final rewritten = line.replaceAllMapped(_m3u8UriAttrRegex, (m) {
          final target = m.group(1) ?? '';
          if (target.isEmpty) return m.group(0)!;
          final resolved = baseUri.resolve(target).toString();
          return 'URI="$subPrefix${Uri.encodeQueryComponent(resolved)}"';
        });
        out.add(rewritten);
        continue;
      }
      if (line.startsWith('#')) {
        out.add(line);
        continue;
      }
      final resolved = baseUri.resolve(line).toString();
      out.add('$subPrefix${Uri.encodeQueryComponent(resolved)}');
    }
    return '${out.join('\n')}\n';
  }

  static ({int start, int end})? _parseRangeHeader(String header, int totalLen) {
    final m = _byteRangeRegex.firstMatch(header);
    if (m == null) return null;
    final startStr = m.group(1) ?? '';
    final endStr = m.group(2) ?? '';
    if (startStr.isEmpty && endStr.isEmpty) return null;
    if (startStr.isEmpty) {
      final suffix = int.tryParse(endStr);
      if (suffix == null || suffix <= 0) return null;
      final start = (totalLen - suffix).clamp(0, totalLen - 1);
      return (start: start, end: totalLen - 1);
    }
    final start = int.tryParse(startStr);
    if (start == null || start < 0 || start >= totalLen) return null;
    final end = endStr.isEmpty
        ? totalLen - 1
        : (int.tryParse(endStr) ?? (totalLen - 1)).clamp(start, totalLen - 1);
    return (start: start, end: end);
  }

  static String _inferRelayFileName(String source) {
    final uri = Uri.tryParse(source);
    final path = (uri != null && uri.path.isNotEmpty) ? uri.path : source;
    final lower = path.toLowerCase();
    if (lower.endsWith('.m3u8')) return 'playlist.m3u8';
    if (lower.endsWith('.mkv')) return 'video.mkv';
    if (lower.endsWith('.ts')) return 'video.ts';
    if (lower.endsWith('.mov')) return 'video.mov';
    if (lower.endsWith('.webm')) return 'video.webm';
    if (lower.endsWith('.flv')) return 'video.flv';
    return 'video.mp4';
  }

  static String _inferMimeType(String pathOrUrl) {
    final lower = pathOrUrl.toLowerCase();
    if (lower.contains('.m3u8')) return 'application/vnd.apple.mpegurl';
    if (lower.endsWith('.mkv')) return 'video/x-matroska';
    if (lower.endsWith('.ts')) return 'video/mp2t';
    if (lower.endsWith('.webm')) return 'video/webm';
    if (lower.endsWith('.mov')) return 'video/quicktime';
    if (lower.endsWith('.flv')) return 'video/x-flv';
    return 'video/mp4';
  }

  static String _firstElementText(XmlDocument doc, String localName) {
    final matches = doc.findAllElements(localName, namespaceUri: '*');
    if (matches.isEmpty) return '';
    return matches.first.innerText.trim();
  }

  static String _childText(XmlElement parent, String localName) {
    for (final child in parent.childElements) {
      if (child.name.local == localName) {
        return child.innerText.trim();
      }
    }
    return '';
  }

  static String _xmlEscape(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
