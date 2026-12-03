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
