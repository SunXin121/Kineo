/// Default M3U catch-up query template for China Mobile / carrier `/PLTV/` HLS
/// timeshift streams (e.g. `http://ott.mobaibox.com/PLTV/.../index.m3u8`).
const String kDefaultPltvCatchupSource =
    r'?playseek=${(b)yyyyMMddHHmmss}-${(e)yyyyMMddHHmmss}';

/// Default retention window (days) inferred for auto-detected `/PLTV/` streams.
const int kDefaultPltvCatchupDays = 7;

final RegExp _pltvCatchupUrlRegex = RegExp(
  r'^https?://[^?\s]+/PLTV/[^?\s]+\.m3u8(?:\?|$)',
  caseSensitive: false,
);

/// Returns true when [rawUrl] is an HTTP(S) carrier `/PLTV/...m3u8` live stream
/// that natively supports `?playseek=YYYYMMDDHHmmss-YYYYMMDDHHmmss` catch-up.
bool isPltvCatchupUrl(String rawUrl) =>
    _pltvCatchupUrlRegex.hasMatch(rawUrl.trim());

class LiveChannel {
  const LiveChannel({
    required this.name,
    required this.urls,
    this.logoUrl = '',
    this.groupName = '',
    this.epgId = '',
    this.headers = const {},
    this.catchup = '',
    this.catchupSource = '',
    this.catchupDays = 0,
  });

  final String name;
  final List<String> urls;
  final String logoUrl;
  final String groupName;
  final String epgId;
  final Map<String, String> headers;

  /// M3U `catchup` mode (`append`, `default`, `flussonic`, `shift`, etc.).
  final String catchup;

  /// M3U `catchup-source` URL or query template for timeshift/replay streams.
  final String catchupSource;

  /// M3U `catchup-days` replay retention window in days (`0` if unspecified).
  final int catchupDays;

  /// Stable identifier used for persisting favorite live channels.
  String get favoriteId => name.trim();

  /// Whether this channel supports IPTV catch-up / timeshift playback.
  bool get supportsCatchup {
    if (urls.isEmpty) return false;
    final mode = catchup.trim().toLowerCase();
    if (mode == 'none' || mode == 'off' || mode == 'false') return false;
    if (mode == 'default') return catchupSource.trim().isNotEmpty;
    if (mode.isNotEmpty) return true;
    return catchupSource.trim().isNotEmpty;
  }

  /// Whether the specific [lineIndex] supports catch-up (either via explicit
  /// channel catch-up metadata or via auto-detected carrier `/PLTV/` HLS URL).
  bool supportsCatchupForLine(int lineIndex) {
    if (urls.isEmpty) return false;
    final mode = catchup.trim().toLowerCase();
    if (mode == 'none' || mode == 'off' || mode == 'false') return false;
    if (supportsCatchup) return true;
    final safeIdx = lineIndex.clamp(0, urls.length - 1);
    return isPltvCatchupUrl(urls[safeIdx]);
  }

  /// Effective catch-up retention window in days for [lineIndex] (`0` = unlimited).
  int effectiveCatchupDaysForLine(int lineIndex) {
    if (catchupDays > 0) return catchupDays;
    if (!supportsCatchup && supportsCatchupForLine(lineIndex)) {
      return kDefaultPltvCatchupDays;
    }
    return 0;
  }

  /// Whether a program starting at [start] falls within this channel's
  /// catch-up retention window (requires catch-up support and past [start]).
  bool isWithinCatchupWindow(
    DateTime start, {
    DateTime? now,
    int? lineIndex,
  }) {
    final supported =
        lineIndex != null ? supportsCatchupForLine(lineIndex) : supportsCatchup;
    if (!supported) return false;
    final refNow = (now ?? DateTime.now()).toUtc();
    final startUtc = start.toUtc();
    if (startUtc.isAfter(refNow)) return false;
    final days = lineIndex != null
        ? effectiveCatchupDaysForLine(lineIndex)
        : catchupDays;
    if (days > 0) {
      return refNow.difference(startUtc) <= Duration(days: days);
    }
    return true;
  }

  /// Builds a catch-up replay stream URL for `[start, end]`, or `null` if
  /// catch-up is unsupported or the time range is invalid.
  String? buildReplayUrl(
    DateTime start,
    DateTime end, {
    int lineIndex = 0,
    DateTime? now,
  }) =>
      buildCatchupUrl(this, start, end, lineIndex: lineIndex, now: now);

  LiveChannel copyWith({
    String? name,
    List<String>? urls,
    String? logoUrl,
    String? groupName,
    String? epgId,
    Map<String, String>? headers,
    String? catchup,
    String? catchupSource,
    int? catchupDays,
  }) {
    return LiveChannel(
      name: name ?? this.name,
      urls: urls ?? this.urls,
      logoUrl: logoUrl ?? this.logoUrl,
      groupName: groupName ?? this.groupName,
      epgId: epgId ?? this.epgId,
      headers: headers ?? this.headers,
      catchup: catchup ?? this.catchup,
      catchupSource: catchupSource ?? this.catchupSource,
      catchupDays: catchupDays ?? this.catchupDays,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'urls': urls,
        'logoUrl': logoUrl,
        'groupName': groupName,
        'epgId': epgId,
        'headers': headers,
        if (catchup.isNotEmpty) 'catchup': catchup,
        if (catchupSource.isNotEmpty) 'catchupSource': catchupSource,
        if (catchupDays > 0) 'catchupDays': catchupDays,
      };

  factory LiveChannel.fromJson(Map<String, dynamic> json) {
    final urls = <String>[];
    if (json['urls'] is List) {
      for (final u in json['urls'] as List) {
        final s = u.toString().trim();
        if (s.isNotEmpty) urls.add(s);
      }
    }
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        headers[k.toString()] = (v ?? '').toString();
      });
    }
    final rawDays = json['catchupDays'];
    final catchupDays = rawDays is num
        ? rawDays.toInt().clamp(0, 3650)
        : (int.tryParse((rawDays ?? '').toString()) ?? 0).clamp(0, 3650);
    return LiveChannel(
      name: (json['name'] ?? '').toString(),
      urls: urls,
      logoUrl: (json['logoUrl'] ?? '').toString(),
      groupName: (json['groupName'] ?? '').toString(),
      epgId: (json['epgId'] ?? '').toString(),
      headers: headers,
      catchup: (json['catchup'] ?? '').toString(),
      catchupSource: (json['catchupSource'] ?? '').toString(),
      catchupDays: catchupDays,
    );
  }
}

/// Builds a catch-up / timeshift replay stream URL for [channel] spanning
/// `[start, end]`, supporting standard M3U `append`, `default`, `flussonic`
/// (`flussonic-hls`, `flussonic-ts`, `fs`), and `shift` templates.
///
/// Supports common IPTV template placeholders:
/// - `${(b)yyyyMMddHHmmss}` / `${(e)yyyyMMddHHmmss}` (and optional `|UTC`)
/// - `{utc}`, `{utcend}`, `{lutc}`, `{start}`, `{end}`, `{timestamp}`,
///   `{duration}`, `{offset}` (plus `${...}` equivalents)
/// - `{utc:yyyyMMddHHmmss}` / `{utcend:yyyyMMddHHmmss}` / `{start:...}` / `{end:...}`
/// - `{Y}`, `{m}`, `{d}`, `{H}`, `{M}`, `{S}`, `{endY}`, `{endm}`, `{endd}`,
///   `{endH}`, `{endM}`, `{endS}`
///
/// Returns `null` if [channel] does not support catch-up, has no valid URLs,
/// or [end] is earlier than [start].
String? buildCatchupUrl(
  LiveChannel channel,
  DateTime start,
  DateTime end, {
  int lineIndex = 0,
  DateTime? now,
}) {
  if (!channel.supportsCatchupForLine(lineIndex) || channel.urls.isEmpty) {
    return null;
  }
  if (end.isBefore(start)) return null;

  final safeIndex = lineIndex.clamp(0, channel.urls.length - 1);
  final baseUrl = channel.urls[safeIndex].trim();
  if (baseUrl.isEmpty) return null;

  final refNow = now ?? DateTime.now();
  final startUtc = start.toUtc();
  final endUtc = end.toUtc();
  final nowUtc = refNow.toUtc();
  final startSec = startUtc.millisecondsSinceEpoch ~/ 1000;
  final endSec = endUtc.millisecondsSinceEpoch ~/ 1000;
  final nowSec = nowUtc.millisecondsSinceEpoch ~/ 1000;
  final durationSec = (endSec - startSec) > 0 ? (endSec - startSec) : 1;
  final offsetSec = (nowSec - startSec) > 0 ? (nowSec - startSec) : 0;

  var mode = channel.catchup.trim().toLowerCase();
  final source = channel.catchupSource.trim();
  if (mode.isEmpty && source.isNotEmpty) {
    mode = _isAbsoluteUrl(source) ? 'default' : 'append';
  } else if (mode.isEmpty && source.isEmpty && isPltvCatchupUrl(baseUrl)) {
    mode = 'append';
  }

  String render(String template) => _renderCatchupTemplate(
        template,
        start: start,
        end: end,
        now: refNow,
        startUtc: startUtc,
        endUtc: endUtc,
        nowUtc: nowUtc,
        startSec: startSec,
        endSec: endSec,
        nowSec: nowSec,
        durationSec: durationSec,
        offsetSec: offsetSec,
      );

  switch (mode) {
    case 'default':
      if (source.isEmpty) return null;
      final rendered = render(source);
      if (_isAbsoluteUrl(rendered)) return rendered;
      if (rendered.startsWith('?') || rendered.startsWith('&')) {
        return _appendCatchupSuffix(baseUrl, rendered);
      }
      return rendered;

    case 'append':
      final tpl = source.isNotEmpty
          ? source
          : r'?playseek=${(b)yyyyMMddHHmmss}-${(e)yyyyMMddHHmmss}';
      final rendered = render(tpl);
      if (_isAbsoluteUrl(rendered)) return rendered;
      return _appendCatchupSuffix(baseUrl, rendered);

    case 'flussonic':
    case 'flussonic-hls':
    case 'flussonic-ts':
    case 'fs':
      if (source.isNotEmpty) {
        final rendered = render(source);
        if (_isAbsoluteUrl(rendered)) return rendered;
        return _appendCatchupSuffix(baseUrl, rendered);
      }
      return _buildFlussonicArchiveUrl(
        baseUrl,
        startSec: startSec,
        durationSec: durationSec,
        forceTs: mode == 'flussonic-ts',
      );

    case 'shift':
      if (source.isNotEmpty) {
        final rendered = render(source);
        if (_isAbsoluteUrl(rendered)) return rendered;
        return _appendCatchupSuffix(baseUrl, rendered);
      }
      return _appendCatchupSuffix(baseUrl, '?utc=$startSec&lutc=$nowSec');

    default:
      if (source.isNotEmpty) {
        final rendered = render(source);
        return _isAbsoluteUrl(rendered)
            ? rendered
            : _appendCatchupSuffix(baseUrl, rendered);
      }
      return _appendCatchupSuffix(baseUrl, '?utc=$startSec&lutc=$nowSec');
  }
}

final RegExp _kodiCatchupExprRe = RegExp(r'\$\{\(([a-zA-Z])\)([^}]*)\}');
final RegExp _formattedBraceExprRe =
    RegExp(r'\{(utc|utcend|start|end|lutc):([^}]+)\}', caseSensitive: false);
final RegExp _simpleCatchupTokenRe =
    RegExp(r'\$\{([a-zA-Z0-9_-]+)\}|\{([a-zA-Z0-9_-]+)\}');

bool _isAbsoluteUrl(String value) {
  final lower = value.trimLeft().toLowerCase();
  return lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('rtsp://') ||
      lower.startsWith('rtmp://');
}

String _appendCatchupSuffix(String baseUrl, String suffix) {
  final fragIdx = baseUrl.indexOf('#');
  final baseNoFrag = fragIdx >= 0 ? baseUrl.substring(0, fragIdx) : baseUrl;
  final frag = fragIdx >= 0 ? baseUrl.substring(fragIdx) : '';

  if (suffix.startsWith('?')) {
    if (baseNoFrag.endsWith('?') || baseNoFrag.endsWith('&')) {
      return '$baseNoFrag${suffix.substring(1)}$frag';
    }
    if (baseNoFrag.contains('?')) {
      return '$baseNoFrag&${suffix.substring(1)}$frag';
    }
    return '$baseNoFrag$suffix$frag';
  }
  if (suffix.startsWith('&')) {
    if (baseNoFrag.endsWith('?') || baseNoFrag.endsWith('&')) {
      return '$baseNoFrag${suffix.substring(1)}$frag';
    }
    if (baseNoFrag.contains('?')) {
      return '$baseNoFrag$suffix$frag';
    }
    return '$baseNoFrag?${suffix.substring(1)}$frag';
  }
  return '$baseNoFrag$suffix$frag';
}

String _buildFlussonicArchiveUrl(
  String baseUrl, {
  required int startSec,
  required int durationSec,
  bool forceTs = false,
}) {
  final qIdx = baseUrl.indexOf('?');
  final fIdx = baseUrl.indexOf('#');
  var splitIdx = baseUrl.length;
  if (qIdx >= 0 && qIdx < splitIdx) splitIdx = qIdx;
  if (fIdx >= 0 && fIdx < splitIdx) splitIdx = fIdx;

  final pathPart = baseUrl.substring(0, splitIdx);
  final tailPart = baseUrl.substring(splitIdx);
  final lowerPath = pathPart.toLowerCase();
  final lastSlash = pathPart.lastIndexOf('/');
  final ext = forceTs ? 'ts' : 'm3u8';

  if (lowerPath.endsWith('.m3u8') && lastSlash >= 0) {
    final prefix = pathPart.substring(0, lastSlash + 1);
    return '${prefix}archive-$startSec-$durationSec.$ext$tailPart';
  }
  if (lowerPath.endsWith('.ts') && lastSlash >= 0) {
    final prefix = pathPart.substring(0, lastSlash + 1);
    return '${prefix}archive-$startSec-$durationSec.ts$tailPart';
  }
  if (lowerPath.endsWith('/mpegts') && lastSlash >= 0) {
    final prefix = pathPart.substring(0, lastSlash + 1);
    return '${prefix}archive-$startSec-$durationSec.ts$tailPart';
  }

  final sep = pathPart.endsWith('/') ? '' : '/';
  return '$pathPart${sep}archive-$startSec-$durationSec.$ext$tailPart';
}

String _renderCatchupTemplate(
  String template, {
  required DateTime start,
  required DateTime end,
  required DateTime now,
  required DateTime startUtc,
  required DateTime endUtc,
  required DateTime nowUtc,
  required int startSec,
  required int endSec,
  required int nowSec,
  required int durationSec,
  required int offsetSec,
}) {
  var result = template.replaceAllMapped(_kodiCatchupExprRe, (m) {
    final kind = m.group(1)!.toLowerCase();
    var spec = m.group(2)!.trim();
    var useUtc = false;
    final pipeIdx = spec.lastIndexOf('|');
    if (pipeIdx >= 0) {
      final mod = spec.substring(pipeIdx + 1).trim().toLowerCase();
      if (mod == 'utc' || mod == 'gmt') {
        useUtc = true;
        spec = spec.substring(0, pipeIdx);
      }
    }

    switch (kind) {
      case 'b':
        if (spec.isEmpty || spec.toLowerCase() == 'timestamp') {
          return '$startSec';
        }
        return _formatCatchupDate(useUtc ? startUtc : start, spec);
      case 'e':
        if (spec.isEmpty || spec.toLowerCase() == 'timestamp') {
          return '$endSec';
        }
        return _formatCatchupDate(useUtc ? endUtc : end, spec);
      case 'n':
      case 'l':
        if (spec.isEmpty || spec.toLowerCase() == 'timestamp') {
          return '$nowSec';
        }
        return _formatCatchupDate(useUtc ? nowUtc : now, spec);
      case 'd':
        return '$durationSec';
      default:
        return m.group(0)!;
    }
  });

  result = result.replaceAllMapped(_formattedBraceExprRe, (m) {
    final kind = m.group(1)!.toLowerCase();
    final fmt = m.group(2)!;
    return switch (kind) {
      'utc' => _formatCatchupDate(startUtc, fmt),
      'utcend' => _formatCatchupDate(endUtc, fmt),
      'start' => _formatCatchupDate(start, fmt),
      'end' => _formatCatchupDate(end, fmt),
      'lutc' => _formatCatchupDate(nowUtc, fmt),
      _ => m.group(0)!,
    };
  });

  result = result.replaceAllMapped(_simpleCatchupTokenRe, (m) {
    final token = m.group(1) ?? m.group(2) ?? '';
    return switch (token) {
      'utc' || 'start' => '$startSec',
      'utcend' || 'end' => '$endSec',
      'lutc' || 'timestamp' || 'now' => '$nowSec',
      'duration' => '$durationSec',
      'offset' => '$offsetSec',
      'Y' => _pad4(start.year),
      'm' => _pad2(start.month),
      'd' => _pad2(start.day),
      'H' => _pad2(start.hour),
      'M' => _pad2(start.minute),
      'S' => _pad2(start.second),
      'endY' => _pad4(end.year),
      'endm' => _pad2(end.month),
      'endd' => _pad2(end.day),
      'endH' => _pad2(end.hour),
      'endM' => _pad2(end.minute),
      'endS' => _pad2(end.second),
      _ => m.group(0)!,
    };
  });

  return result;
}

String _formatCatchupDate(DateTime dt, String pattern) {
  final sb = StringBuffer();
  var i = 0;
  while (i < pattern.length) {
    final ch = pattern[i];
    if (ch == "'") {
      // Quoted literal e.g. yyyyMMdd'T'HHmmss
      final close = pattern.indexOf("'", i + 1);
      if (close > i) {
        sb.write(pattern.substring(i + 1, close));
        i = close + 1;
        continue;
      }
    }
    if (pattern.startsWith('yyyy', i)) {
      sb.write(_pad4(dt.year));
      i += 4;
    } else if (pattern.startsWith('yy', i)) {
      sb.write(_pad2(dt.year % 100));
      i += 2;
    } else if (pattern.startsWith('MM', i)) {
      sb.write(_pad2(dt.month));
      i += 2;
    } else if (pattern.startsWith('dd', i)) {
      sb.write(_pad2(dt.day));
      i += 2;
    } else if (pattern.startsWith('HH', i)) {
      sb.write(_pad2(dt.hour));
      i += 2;
    } else if (pattern.startsWith('mm', i)) {
      sb.write(_pad2(dt.minute));
      i += 2;
    } else if (pattern.startsWith('ss', i)) {
      sb.write(_pad2(dt.second));
      i += 2;
    } else {
      sb.write(ch);
      i++;
    }
  }
  return sb.toString();
}

String _pad2(int n) => n.toString().padLeft(2, '0');
String _pad4(int n) => n.toString().padLeft(4, '0');

class LiveGroup {
  const LiveGroup({
    required this.name,
    this.channels = const [],
  });

  final String name;
  final List<LiveChannel> channels;

  LiveGroup copyWith({
    String? name,
    List<LiveChannel>? channels,
  }) {
    return LiveGroup(
      name: name ?? this.name,
      channels: channels ?? this.channels,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'channels': channels.map((c) => c.toJson()).toList(),
      };

  factory LiveGroup.fromJson(Map<String, dynamic> json) {
    final channels = <LiveChannel>[];
    if (json['channels'] is List) {
      for (final item in json['channels'] as List) {
        if (item is Map) {
          channels.add(LiveChannel.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return LiveGroup(
      name: (json['name'] ?? '').toString(),
      channels: channels,
    );
  }
}

/// Parsed playlist result carrying both grouped channels and optional
/// `#EXTM3U x-tvg-url` / `url-tvg` EPG endpoint extracted from the header.
class LivePlaylistData {
  const LivePlaylistData({
    this.groups = const [],
    this.tvgUrl = '',
  });

  final List<LiveGroup> groups;
  final String tvgUrl;
}

/// Single broadcast program item parsed from an XMLTV EPG guide.
class EpgProgram {
  const EpgProgram({
    required this.title,
    this.desc = '',
    required this.start,
    required this.end,
    required this.startTs,
    required this.endTs,
  });

  final String title;
  final String desc;

  /// Human-readable start timestamp (`YYYY-MM-DD HH:mm`).
  final String start;

  /// Human-readable end timestamp (`YYYY-MM-DD HH:mm`).
  final String end;

  /// Epoch seconds (UTC) of program start.
  final int startTs;

  /// Epoch seconds (UTC) of program stop.
  final int endTs;

  /// Date prefix (`YYYY-MM-DD`) extracted from [start], or empty if unavailable.
  String get dateYmd {
    final trimmed = start.trim();
    if (trimmed.length >= 10 && trimmed[4] == '-' && trimmed[7] == '-') {
      return trimmed.substring(0, 10);
    }
    return '';
  }

  String get startTimeShort {
    final parts = start.split(' ');
    return parts.length >= 2 ? parts.last : start;
  }

  String get endTimeShort {
    final parts = end.split(' ');
    return parts.length >= 2 ? parts.last : end;
  }

  String get timeRangeLabel => '$startTimeShort - $endTimeShort';

  bool isPlayingAt(int nowEpochSec) =>
      startTs > 0 && endTs > startTs && nowEpochSec >= startTs && nowEpochSec < endTs;

  double progressAt(int nowEpochSec) {
    if (endTs <= startTs) return 0.0;
    return ((nowEpochSec - startTs) / (endTs - startTs)).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toJson() => {
        'title': title,
        if (desc.isNotEmpty) 'desc': desc,
        'start': start,
        'end': end,
        'startTs': startTs,
        'endTs': endTs,
      };

  factory EpgProgram.fromJson(Map<String, dynamic> json) {
    return EpgProgram(
      title: (json['title'] ?? '').toString(),
      desc: (json['desc'] ?? '').toString(),
      start: (json['start'] ?? '').toString(),
      end: (json['end'] ?? '').toString(),
      startTs: json['startTs'] is num ? (json['startTs'] as num).toInt() : 0,
      endTs: json['endTs'] is num ? (json['endTs'] as num).toInt() : 0,
    );
  }
}

/// Matched EPG schedule for a single live TV channel.
class EpgChannelSchedule {
  const EpgChannelSchedule({
    required this.channel,
    this.epgUrl = '',
    this.programs = const [],
    this.nowIndex,
  });

  final String channel;
  final String epgUrl;
  final List<EpgProgram> programs;
  final int? nowIndex;

  EpgProgram? get currentProgram {
    final idx = nowIndex;
    if (idx == null || idx < 0 || idx >= programs.length) return null;
    return programs[idx];
  }

  EpgProgram? get nextProgram {
    final idx = nowIndex;
    if (idx == null || idx + 1 >= programs.length) return null;
    return programs[idx + 1];
  }

  bool get isEmpty => programs.isEmpty;
}

/// Speed & connectivity probe outcome for a single live stream URL.
class LiveLineProbeResult {
  const LiveLineProbeResult({
    required this.url,
    required this.ok,
    this.statusCode,
    this.latencyMs = 0,
    this.firstByteMs = 0,
    this.speedBps = 0,
    this.contentType = '',
    this.error = '',
  });

  final String url;
  final bool ok;
  final int? statusCode;
  final int latencyMs;
  final int firstByteMs;
  final int speedBps;
  final String contentType;
  final String error;

  String get formattedLatency => ok ? '${latencyMs}ms' : (error.isNotEmpty ? error : '失败');

  String get formattedSpeed {
    if (!ok || speedBps <= 0) return '';
    final kb = speedBps / 1024.0;
    if (kb >= 1024) {
      return '${(kb / 1024.0).toStringAsFixed(1)} MB/s';
    }
    return '${kb.toStringAsFixed(0)} KB/s';
  }
}
