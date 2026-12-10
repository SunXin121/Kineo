class LiveChannel {
  const LiveChannel({
    required this.name,
    required this.urls,
    this.logoUrl = '',
    this.groupName = '',
    this.epgId = '',
    this.headers = const {},
  });

  final String name;
  final List<String> urls;
  final String logoUrl;
  final String groupName;
  final String epgId;
  final Map<String, String> headers;

  LiveChannel copyWith({
    String? name,
    List<String>? urls,
    String? logoUrl,
    String? groupName,
    String? epgId,
    Map<String, String>? headers,
  }) {
    return LiveChannel(
      name: name ?? this.name,
      urls: urls ?? this.urls,
      logoUrl: logoUrl ?? this.logoUrl,
      groupName: groupName ?? this.groupName,
      epgId: epgId ?? this.epgId,
      headers: headers ?? this.headers,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'urls': urls,
        'logoUrl': logoUrl,
        'groupName': groupName,
        'epgId': epgId,
        'headers': headers,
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
    return LiveChannel(
      name: (json['name'] ?? '').toString(),
      urls: urls,
      logoUrl: (json['logoUrl'] ?? '').toString(),
      groupName: (json['groupName'] ?? '').toString(),
      epgId: (json['epgId'] ?? '').toString(),
      headers: headers,
    );
  }
}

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
