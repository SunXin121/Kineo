enum SiteType {
  cmsJson,
  cmsXml,
  panHtml;

  String toJsonValue() => name;

  static SiteType fromJsonValue(String? value) {
    switch (value) {
      case 'cmsXml':
        return SiteType.cmsXml;
      case 'panHtml':
        return SiteType.panHtml;
      case 'cmsJson':
      default:
        return SiteType.cmsJson;
    }
  }
}

class SiteConfig {
  const SiteConfig({
    required this.key,
    required this.name,
    required this.type,
    required this.apiUrl,
    this.danmakuUrl = '',
    this.searchable = true,
    this.quickSearch = true,
    this.ext = '',
    this.order = 0,
    this.enabled = true,
  });

  final String key;
  final String name;
  final SiteType type;
  final String apiUrl;

  /// Optional site-level danmaku endpoint or URL template
  /// (e.g. `https://example.com/danmaku/{vodId}/{playId}.xml` or
  /// `https://dm.example.com/api?url={playUrl}`).
  final String danmakuUrl;

  final bool searchable;
  final bool quickSearch;
  final String ext;
  final int order;
  final bool enabled;

  bool get isPanSite => type == SiteType.panHtml;

  SiteConfig copyWith({
    String? key,
    String? name,
    SiteType? type,
    String? apiUrl,
    String? danmakuUrl,
    bool? searchable,
    bool? quickSearch,
    String? ext,
    int? order,
    bool? enabled,
  }) {
    return SiteConfig(
      key: key ?? this.key,
      name: name ?? this.name,
      type: type ?? this.type,
      apiUrl: apiUrl ?? this.apiUrl,
      danmakuUrl: danmakuUrl ?? this.danmakuUrl,
      searchable: searchable ?? this.searchable,
      quickSearch: quickSearch ?? this.quickSearch,
      ext: ext ?? this.ext,
      order: order ?? this.order,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        'type': type.toJsonValue(),
        'apiUrl': apiUrl,
        if (danmakuUrl.isNotEmpty) 'danmakuUrl': danmakuUrl,
        'searchable': searchable,
        'quickSearch': quickSearch,
        'ext': ext,
        'order': order,
        'enabled': enabled,
      };

  factory SiteConfig.fromJson(Map<String, dynamic> json) {
    return SiteConfig(
      key: (json['key'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      type: SiteType.fromJsonValue(json['type']?.toString()),
      apiUrl: (json['apiUrl'] ?? '').toString(),
      danmakuUrl: (json['danmakuUrl'] ??
              json['danmaku'] ??
              json['danmaku_url'] ??
              json['danmu'] ??
              json['danmuUrl'] ??
              '')
          .toString()
          .trim(),
      searchable: json['searchable'] is bool ? json['searchable'] as bool : true,
      quickSearch:
          json['quickSearch'] is bool ? json['quickSearch'] as bool : true,
      ext: (json['ext'] ?? '').toString(),
      order: json['order'] is num ? (json['order'] as num).toInt() : 0,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
    );
  }
}

class LiveSourceConfig {
  const LiveSourceConfig({
    required this.name,
    required this.url,
    this.epgUrl = '',
  });

  final String name;
  final String url;

  /// Optional per-source XMLTV / `.xml.gz` EPG guide URL.
  final String epgUrl;

  LiveSourceConfig copyWith({String? name, String? url, String? epgUrl}) {
    return LiveSourceConfig(
      name: name ?? this.name,
      url: url ?? this.url,
      epgUrl: epgUrl ?? this.epgUrl,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
        if (epgUrl.isNotEmpty) 'epgUrl': epgUrl,
      };

  factory LiveSourceConfig.fromJson(Map<String, dynamic> json) {
    return LiveSourceConfig(
      name: (json['name'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      epgUrl: (json['epgUrl'] ?? json['epg'] ?? '').toString().trim(),
    );
  }
}

class SubscriptionImportResult {
  const SubscriptionImportResult({
    this.sites = const [],
    this.duanjuSources = const [],
    this.lives = const [],
    this.skippedJarCount = 0,
    this.warnings = const [],
    this.addedSitesCount,
    this.skippedDuplicateSitesCount = 0,
    this.addedDuanjuSourcesCount,
    this.skippedDuplicateDuanjuSourcesCount = 0,
    this.addedLivesCount,
    this.skippedDuplicateLivesCount = 0,
  });

  final List<SiteConfig> sites;
  final List<SiteConfig> duanjuSources;
  final List<LiveSourceConfig> lives;
  final int skippedJarCount;
  final List<String> warnings;

  /// Number of newly appended sites when applied in additive mode (null before
  /// applying to a [SourceManager]).
  final int? addedSitesCount;

  /// Number of incoming sites skipped because an identical URL already existed.
  final int skippedDuplicateSitesCount;

  /// Number of newly appended short-drama sources when applied in additive mode.
  final int? addedDuanjuSourcesCount;

  /// Number of incoming short-drama sources skipped because the URL already existed.
  final int skippedDuplicateDuanjuSourcesCount;

  /// Number of newly appended live sources when applied in additive mode.
  final int? addedLivesCount;

  /// Number of incoming live sources skipped because the URL already existed.
  final int skippedDuplicateLivesCount;

  int get effectiveAddedSitesCount => addedSitesCount ?? sites.length;
  int get effectiveAddedDuanjuSourcesCount =>
      addedDuanjuSourcesCount ?? duanjuSources.length;
  int get effectiveAddedLivesCount => addedLivesCount ?? lives.length;

  SubscriptionImportResult copyWith({
    List<SiteConfig>? sites,
    List<SiteConfig>? duanjuSources,
    List<LiveSourceConfig>? lives,
    int? skippedJarCount,
    List<String>? warnings,
    int? addedSitesCount,
    int? skippedDuplicateSitesCount,
    int? addedDuanjuSourcesCount,
    int? skippedDuplicateDuanjuSourcesCount,
    int? addedLivesCount,
    int? skippedDuplicateLivesCount,
  }) {
    return SubscriptionImportResult(
      sites: sites ?? this.sites,
      duanjuSources: duanjuSources ?? this.duanjuSources,
      lives: lives ?? this.lives,
      skippedJarCount: skippedJarCount ?? this.skippedJarCount,
      warnings: warnings ?? this.warnings,
      addedSitesCount: addedSitesCount ?? this.addedSitesCount,
      skippedDuplicateSitesCount:
          skippedDuplicateSitesCount ?? this.skippedDuplicateSitesCount,
      addedDuanjuSourcesCount:
          addedDuanjuSourcesCount ?? this.addedDuanjuSourcesCount,
      skippedDuplicateDuanjuSourcesCount: skippedDuplicateDuanjuSourcesCount ??
          this.skippedDuplicateDuanjuSourcesCount,
      addedLivesCount: addedLivesCount ?? this.addedLivesCount,
      skippedDuplicateLivesCount:
          skippedDuplicateLivesCount ?? this.skippedDuplicateLivesCount,
    );
  }

  Map<String, dynamic> toJson() => {
        'sites': sites.map((s) => s.toJson()).toList(),
        if (duanjuSources.isNotEmpty)
          'duanjuSources': duanjuSources.map((s) => s.toJson()).toList(),
        'lives': lives.map((l) => l.toJson()).toList(),
        'skippedJarCount': skippedJarCount,
        'warnings': warnings,
      };

  factory SubscriptionImportResult.fromJson(Map<String, dynamic> json) {
    final sites = <SiteConfig>[];
    if (json['sites'] is List) {
      for (final item in json['sites'] as List) {
        if (item is Map) {
          sites.add(SiteConfig.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final duanjuSources = <SiteConfig>[];
    final rawDuanju = json['duanjuSources'] ??
        json['duanju_sources'] ??
        json['duanjus'] ??
        json['duanju'] ??
        json['shortDramas'] ??
        json['short_dramas'];
    if (rawDuanju is List) {
      for (final item in rawDuanju) {
        if (item is Map) {
          duanjuSources
              .add(SiteConfig.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final lives = <LiveSourceConfig>[];
    if (json['lives'] is List) {
      for (final item in json['lives'] as List) {
        if (item is Map) {
          lives.add(LiveSourceConfig.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final warnings = <String>[];
    if (json['warnings'] is List) {
      for (final item in json['warnings'] as List) {
        warnings.add(item.toString());
      }
    }
    return SubscriptionImportResult(
      sites: sites,
      duanjuSources: duanjuSources,
      lives: lives,
      skippedJarCount: json['skippedJarCount'] is num
          ? (json['skippedJarCount'] as num).toInt()
          : 0,
      warnings: warnings,
    );
  }
}
