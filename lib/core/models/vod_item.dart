class CloudSubtitleRef {
  const CloudSubtitleRef({
    required this.provider,
    required this.fid,
    required this.fileName,
    this.fileToken = '',
    this.pdir = '',
    this.size = 0,
    this.language = '',
    this.label = '',
  });

  /// Cloud drive provider identifier: `'quark'`, `'uc'`, or `'baidu'`.
  final String provider;

  /// Cloud file ID (`fid` for Quark/UC, `fs_id` for Baidu).
  final String fid;

  /// Original subtitle file name including extension (e.g. `S01E01.chs.ass`).
  final String fileName;

  /// Share file token (`share_fid_token` for Quark/UC, or full share path for Baidu).
  final String fileToken;

  /// Parent folder ID (Quark/UC) or parent directory path (Baidu).
  final String pdir;

  final int size;
  final String language;
  final String label;

  CloudSubtitleRef copyWith({
    String? provider,
    String? fid,
    String? fileName,
    String? fileToken,
    String? pdir,
    int? size,
    String? language,
    String? label,
  }) {
    return CloudSubtitleRef(
      provider: provider ?? this.provider,
      fid: fid ?? this.fid,
      fileName: fileName ?? this.fileName,
      fileToken: fileToken ?? this.fileToken,
      pdir: pdir ?? this.pdir,
      size: size ?? this.size,
      language: language ?? this.language,
      label: label ?? this.label,
    );
  }

  Map<String, dynamic> toJson() => {
        'provider': provider,
        'fid': fid,
        'fileName': fileName,
        if (fileToken.isNotEmpty) 'fileToken': fileToken,
        if (pdir.isNotEmpty) 'pdir': pdir,
        if (size > 0) 'size': size,
        if (language.isNotEmpty) 'language': language,
        if (label.isNotEmpty) 'label': label,
      };

  factory CloudSubtitleRef.fromJson(Map<String, dynamic> json) {
    return CloudSubtitleRef(
      provider: (json['provider'] ?? '').toString(),
      fid: (json['fid'] ?? '').toString(),
      fileName: (json['fileName'] ?? '').toString(),
      fileToken: (json['fileToken'] ?? '').toString(),
      pdir: (json['pdir'] ?? '').toString(),
      size: json['size'] is num ? (json['size'] as num).toInt() : 0,
      language: (json['language'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
    );
  }
}

class PlayEpisode {
  const PlayEpisode({
    required this.name,
    required this.url,
    this.danmakuUrl = '',
    this.passcode = '',
    this.panProvider = '',
    this.panFid = '',
    this.panFileToken = '',
    this.panFileName = '',
    this.panStoken = '',
    this.panFolderPath = '',
    this.panFileSize = 0,
    this.panSubtitles = const [],
  });

  final String name;
  final String url;

  /// Optional per-episode remote danmaku URL supplied by the VOD source
  /// (e.g. from Apple CMS `vod_danmaku_url` or XML `<danmaku>`).
  final String danmakuUrl;

  final String passcode;

  /// Cloud drive provider identifier: '', 'quark', 'uc', or 'baidu'.
  final String panProvider;

  /// Cloud drive file ID after share listing expansion.
  final String panFid;

  /// Cloud drive share file token (`share_fid_token`) required when saving.
  final String panFileToken;

  /// Original cloud drive file name including extension (for temp-dir reuse matching).
  final String panFileName;

  /// Share page `stoken` bound to [panFileToken] during share expansion.
  final String panStoken;

  /// Parent folder path inside the cloud share (e.g. `三体/4K高码` or `1080P`).
  final String panFolderPath;

  /// Original cloud file size in bytes (used to prefer higher-bitrate copies).
  final int panFileSize;

  /// Matched external subtitle files discovered in the same cloud share.
  final List<CloudSubtitleRef> panSubtitles;

  bool get isPanLink => panProvider.isNotEmpty;

  /// Whether this episode points to an already-expanded individual cloud file
  /// rather than an unexpanded share folder link.
  bool get isExpandedPanFile => panProvider.isNotEmpty && panFid.isNotEmpty;

  PlayEpisode copyWith({
    String? name,
    String? url,
    String? danmakuUrl,
    String? passcode,
    String? panProvider,
    String? panFid,
    String? panFileToken,
    String? panFileName,
    String? panStoken,
    String? panFolderPath,
    int? panFileSize,
    List<CloudSubtitleRef>? panSubtitles,
  }) {
    return PlayEpisode(
      name: name ?? this.name,
      url: url ?? this.url,
      danmakuUrl: danmakuUrl ?? this.danmakuUrl,
      passcode: passcode ?? this.passcode,
      panProvider: panProvider ?? this.panProvider,
      panFid: panFid ?? this.panFid,
      panFileToken: panFileToken ?? this.panFileToken,
      panFileName: panFileName ?? this.panFileName,
      panStoken: panStoken ?? this.panStoken,
      panFolderPath: panFolderPath ?? this.panFolderPath,
      panFileSize: panFileSize ?? this.panFileSize,
      panSubtitles: panSubtitles ?? this.panSubtitles,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
        if (danmakuUrl.isNotEmpty) 'danmakuUrl': danmakuUrl,
        'passcode': passcode,
        'panProvider': panProvider,
        'panFid': panFid,
        'panFileToken': panFileToken,
        'panFileName': panFileName,
        'panStoken': panStoken,
        if (panFolderPath.isNotEmpty) 'panFolderPath': panFolderPath,
        if (panFileSize > 0) 'panFileSize': panFileSize,
        if (panSubtitles.isNotEmpty)
          'panSubtitles': panSubtitles.map((s) => s.toJson()).toList(),
      };

  factory PlayEpisode.fromJson(Map<String, dynamic> json) {
    final subs = <CloudSubtitleRef>[];
    if (json['panSubtitles'] is List) {
      for (final item in json['panSubtitles'] as List) {
        if (item is Map) {
          subs.add(CloudSubtitleRef.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return PlayEpisode(
      name: (json['name'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      danmakuUrl: (json['danmakuUrl'] ?? json['danmaku'] ?? '').toString(),
      passcode: (json['passcode'] ?? '').toString(),
      panProvider: (json['panProvider'] ?? '').toString(),
      panFid: (json['panFid'] ?? '').toString(),
      panFileToken: (json['panFileToken'] ?? '').toString(),
      panFileName: (json['panFileName'] ?? '').toString(),
      panStoken: (json['panStoken'] ?? '').toString(),
      panFolderPath: (json['panFolderPath'] ?? '').toString(),
      panFileSize: json['panFileSize'] is num
          ? (json['panFileSize'] as num).toInt()
          : 0,
      panSubtitles: subs,
    );
  }
}

class PlaySource {
  const PlaySource({
    required this.name,
    this.episodes = const [],
  });

  final String name;
  final List<PlayEpisode> episodes;

  PlaySource copyWith({
    String? name,
    List<PlayEpisode>? episodes,
  }) {
    return PlaySource(
      name: name ?? this.name,
      episodes: episodes ?? this.episodes,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'episodes': episodes.map((e) => e.toJson()).toList(),
      };

  factory PlaySource.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = json['episodes'];
    final list = <PlayEpisode>[];
    if (rawEpisodes is List) {
      for (final item in rawEpisodes) {
        if (item is Map<String, dynamic>) {
          list.add(PlayEpisode.fromJson(item));
        } else if (item is Map) {
          list.add(PlayEpisode.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return PlaySource(
      name: (json['name'] ?? '').toString(),
      episodes: list,
    );
  }
}

class VodItem {
  const VodItem({
    required this.id,
    required this.siteKey,
    required this.siteName,
    required this.title,
    this.posterUrl = '',
    this.remarks = '',
    this.year = '',
    this.area = '',
    this.typeName = '',
    this.score = '',
    this.actor = '',
    this.director = '',
    this.content = '',
    this.playSources = const [],
  });

  final String id;
  final String siteKey;
  final String siteName;
  final String title;
  final String posterUrl;
  final String remarks;
  final String year;
  final String area;
  final String typeName;
  final String score;
  final String actor;
  final String director;
  final String content;
  final List<PlaySource> playSources;

  String get vodKey => '$siteKey::$id';

  VodItem copyWith({
    String? id,
    String? siteKey,
    String? siteName,
    String? title,
    String? posterUrl,
    String? remarks,
    String? year,
    String? area,
    String? typeName,
    String? score,
    String? actor,
    String? director,
    String? content,
    List<PlaySource>? playSources,
  }) {
    return VodItem(
      id: id ?? this.id,
      siteKey: siteKey ?? this.siteKey,
      siteName: siteName ?? this.siteName,
      title: title ?? this.title,
      posterUrl: posterUrl ?? this.posterUrl,
      remarks: remarks ?? this.remarks,
      year: year ?? this.year,
      area: area ?? this.area,
      typeName: typeName ?? this.typeName,
      score: score ?? this.score,
      actor: actor ?? this.actor,
      director: director ?? this.director,
      content: content ?? this.content,
      playSources: playSources ?? this.playSources,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'siteKey': siteKey,
        'siteName': siteName,
        'title': title,
        'posterUrl': posterUrl,
        'remarks': remarks,
        'year': year,
        'area': area,
        'typeName': typeName,
        'score': score,
        'actor': actor,
        'director': director,
        'content': content,
        'playSources': playSources.map((s) => s.toJson()).toList(),
      };

  factory VodItem.fromJson(Map<String, dynamic> json) {
    final rawSources = json['playSources'];
    final sources = <PlaySource>[];
    if (rawSources is List) {
      for (final item in rawSources) {
        if (item is Map<String, dynamic>) {
          sources.add(PlaySource.fromJson(item));
        } else if (item is Map) {
          sources.add(PlaySource.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return VodItem(
      id: (json['id'] ?? '').toString(),
      siteKey: (json['siteKey'] ?? '').toString(),
      siteName: (json['siteName'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      remarks: (json['remarks'] ?? '').toString(),
      year: (json['year'] ?? '').toString(),
      area: (json['area'] ?? '').toString(),
      typeName: (json['typeName'] ?? '').toString(),
      score: (json['score'] ?? '').toString(),
      actor: (json['actor'] ?? '').toString(),
      director: (json['director'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      playSources: sources,
    );
  }
}

class BrowseFilterOption {
  const BrowseFilterOption({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;
}

class BrowseFilterGroup {
  const BrowseFilterGroup({
    required this.key,
    required this.label,
    required this.options,
  });

  final String key;
  final String label;
  final List<BrowseFilterOption> options;
}

class BrowseFilterSelection {
  const BrowseFilterSelection({
    this.channel = '',
    this.sortBy = '',
    this.genreClass = '',
    this.area = '',
    this.year = '',
  });

  final String channel;
  final String sortBy;
  final String genreClass;
  final String area;
  final String year;

  bool get isEmpty =>
      channel.isEmpty &&
      sortBy.isEmpty &&
      genreClass.isEmpty &&
      area.isEmpty &&
      year.isEmpty;

  int get activeCount =>
      (channel.isNotEmpty ? 1 : 0) +
      (sortBy.isNotEmpty ? 1 : 0) +
      (genreClass.isNotEmpty ? 1 : 0) +
      (area.isNotEmpty ? 1 : 0) +
      (year.isNotEmpty ? 1 : 0);

  String valueForKey(String key) => switch (key) {
        'channel' => channel,
        'by' => sortBy,
        'class' => genreClass,
        'area' => area,
        'year' => year,
        _ => '',
      };

  BrowseFilterSelection withKeyValue(String key, String value) => switch (key) {
        'channel' => copyWith(channel: value),
        'by' => copyWith(sortBy: value),
        'class' => copyWith(genreClass: value),
        'area' => copyWith(area: value),
        'year' => copyWith(year: value),
        _ => this,
      };

  BrowseFilterSelection copyWith({
    String? channel,
    String? sortBy,
    String? genreClass,
    String? area,
    String? year,
  }) {
    return BrowseFilterSelection(
      channel: channel ?? this.channel,
      sortBy: sortBy ?? this.sortBy,
      genreClass: genreClass ?? this.genreClass,
      area: area ?? this.area,
      year: year ?? this.year,
    );
  }

  static String _normalizeToken(String raw) {
    final s = raw.trim().toLowerCase();
    return switch (s) {
      '中国大陆' || '内地' || '国产' => '大陆',
      '中国香港' || '港剧' || '港产' => '香港',
      '中国台湾' || '台剧' => '台湾',
      '剧集' || '连续剧' || '电视剧' => '剧集',
      _ => s,
    };
  }

  static bool _containsIgnoreCase(String haystack, String lowerNeedle) {
    if (haystack.isEmpty) return false;
    if (haystack.contains(lowerNeedle)) return true;
    return haystack.toLowerCase().contains(lowerNeedle);
  }

  bool matchesVod(VodItem item) {
    if (year.isNotEmpty) {
      final target = year.trim();
      if (target.isNotEmpty &&
          !item.year.contains(target) &&
          !item.remarks.contains(target) &&
          !item.title.contains(target)) {
        return false;
      }
    }
    if (area.isNotEmpty) {
      final target = _normalizeToken(area);
      if (target.isNotEmpty) {
        final rawArea = _normalizeToken(item.area);
        if (!rawArea.contains(target) &&
            !_containsIgnoreCase(item.area, target) &&
            !_containsIgnoreCase(item.remarks, target) &&
            !_containsIgnoreCase(item.typeName, target) &&
            !_containsIgnoreCase(item.content, target)) {
          return false;
        }
      }
    }
    if (genreClass.isNotEmpty) {
      final target = genreClass.trim().toLowerCase();
      if (target.isNotEmpty &&
          !_containsIgnoreCase(item.typeName, target) &&
          !_containsIgnoreCase(item.remarks, target) &&
          !_containsIgnoreCase(item.content, target) &&
          !_containsIgnoreCase(item.title, target)) {
        return false;
      }
    }
    return true;
  }

  static int compareForSort(VodItem a, VodItem b, String sortBy) {
    if (sortBy == 'score') {
      final sa = double.tryParse(a.score.trim()) ?? 0.0;
      final sb = double.tryParse(b.score.trim()) ?? 0.0;
      final cmp = sb.compareTo(sa);
      if (cmp != 0) return cmp;
    } else if (sortBy == 'time') {
      final ya = int.tryParse(a.year.trim()) ?? 0;
      final yb = int.tryParse(b.year.trim()) ?? 0;
      final cmp = yb.compareTo(ya);
      if (cmp != 0) return cmp;
    }
    return 0;
  }

  static const BrowseFilterGroup doubanChannelGroup = BrowseFilterGroup(
    key: 'channel',
    label: '频道',
    options: [
      BrowseFilterOption(label: '全部', value: ''),
      BrowseFilterOption(label: '电影', value: 'movie'),
      BrowseFilterOption(label: '电视剧', value: 'tv'),
      BrowseFilterOption(label: '综艺', value: 'variety'),
      BrowseFilterOption(label: '动漫', value: 'anime'),
    ],
  );

  static const List<BrowseFilterGroup> defaultGroups = [
    BrowseFilterGroup(
      key: 'by',
      label: '排序',
      options: [
        BrowseFilterOption(label: '默认', value: ''),
        BrowseFilterOption(label: '最新', value: 'time'),
        BrowseFilterOption(label: '最热', value: 'hits'),
        BrowseFilterOption(label: '评分', value: 'score'),
      ],
    ),
    BrowseFilterGroup(
      key: 'class',
      label: '类型',
      options: [
        BrowseFilterOption(label: '全部类型', value: ''),
        BrowseFilterOption(label: '剧情', value: '剧情'),
        BrowseFilterOption(label: '喜剧', value: '喜剧'),
        BrowseFilterOption(label: '动作', value: '动作'),
        BrowseFilterOption(label: '爱情', value: '爱情'),
        BrowseFilterOption(label: '科幻', value: '科幻'),
        BrowseFilterOption(label: '恐怖', value: '恐怖'),
        BrowseFilterOption(label: '悬疑', value: '悬疑'),
        BrowseFilterOption(label: '战争', value: '战争'),
        BrowseFilterOption(label: '动画', value: '动画'),
        BrowseFilterOption(label: '犯罪', value: '犯罪'),
        BrowseFilterOption(label: '奇幻', value: '奇幻'),
        BrowseFilterOption(label: '冒险', value: '冒险'),
      ],
    ),
    BrowseFilterGroup(
      key: 'area',
      label: '地区',
      options: [
        BrowseFilterOption(label: '全部地区', value: ''),
        BrowseFilterOption(label: '中国大陆', value: '中国大陆'),
        BrowseFilterOption(label: '中国香港', value: '中国香港'),
        BrowseFilterOption(label: '中国台湾', value: '中国台湾'),
        BrowseFilterOption(label: '美国', value: '美国'),
        BrowseFilterOption(label: '日本', value: '日本'),
        BrowseFilterOption(label: '韩国', value: '韩国'),
        BrowseFilterOption(label: '英国', value: '英国'),
        BrowseFilterOption(label: '法国', value: '法国'),
      ],
    ),
    BrowseFilterGroup(
      key: 'year',
      label: '年份',
      options: [
        BrowseFilterOption(label: '全部年份', value: ''),
        BrowseFilterOption(label: '2026', value: '2026'),
        BrowseFilterOption(label: '2025', value: '2025'),
        BrowseFilterOption(label: '2024', value: '2024'),
        BrowseFilterOption(label: '2023', value: '2023'),
        BrowseFilterOption(label: '2022', value: '2022'),
        BrowseFilterOption(label: '2021', value: '2021'),
        BrowseFilterOption(label: '2020', value: '2020'),
        BrowseFilterOption(label: '2019', value: '2019'),
      ],
    ),
  ];
}

class VodCategory {
  const VodCategory({
    required this.typeId,
    required this.typeName,
    this.filters = const {},
    this.showUrl = '',
  });

  final String typeId;
  final String typeName;
  final Map<String, List<Map<String, String>>> filters;
  final String showUrl;

  bool get isFilterCategory =>
      typeName.contains('筛选') || showUrl.isNotEmpty;

  VodCategory copyWith({
    String? typeId,
    String? typeName,
    Map<String, List<Map<String, String>>>? filters,
    String? showUrl,
  }) {
    return VodCategory(
      typeId: typeId ?? this.typeId,
      typeName: typeName ?? this.typeName,
      filters: filters ?? this.filters,
      showUrl: showUrl ?? this.showUrl,
    );
  }

  Map<String, dynamic> toJson() => {
        'typeId': typeId,
        'typeName': typeName,
        'filters': filters,
        if (showUrl.isNotEmpty) 'showUrl': showUrl,
      };

  factory VodCategory.fromJson(Map<String, dynamic> json) {
    final rawFilters = json['filters'];
    final parsedFilters = <String, List<Map<String, String>>>{};
    if (rawFilters is Map) {
      for (final entry in rawFilters.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        if (value is List) {
          final opts = <Map<String, String>>[];
          for (final item in value) {
            if (item is Map) {
              opts.add(
                item.map((k, v) => MapEntry(k.toString(), (v ?? '').toString())),
              );
            }
          }
          parsedFilters[key] = opts;
        }
      }
    }
    return VodCategory(
      typeId: (json['typeId'] ?? '').toString(),
      typeName: (json['typeName'] ?? '').toString(),
      filters: parsedFilters,
      showUrl: (json['showUrl'] ?? '').toString(),
    );
  }
}

class HomePageData {
  const HomePageData({
    this.categories = const [],
    this.items = const [],
  });

  final List<VodCategory> categories;
  final List<VodItem> items;

  bool get isEmpty => categories.isEmpty && items.isEmpty;

  HomePageData copyWith({
    List<VodCategory>? categories,
    List<VodItem>? items,
  }) {
    return HomePageData(
      categories: categories ?? this.categories,
      items: items ?? this.items,
    );
  }

  Map<String, dynamic> toJson() => {
        'categories': categories.map((c) => c.toJson()).toList(),
        'items': items.map((i) => i.toJson()).toList(),
      };

  factory HomePageData.fromJson(Map<String, dynamic> json) {
    final rawCategories = json['categories'];
    final categories = <VodCategory>[];
    if (rawCategories is List) {
      for (final item in rawCategories) {
        if (item is Map<String, dynamic>) {
          categories.add(VodCategory.fromJson(item));
        } else if (item is Map) {
          categories.add(VodCategory.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }

    final rawItems = json['items'];
    final items = <VodItem>[];
    if (rawItems is List) {
      for (final item in rawItems) {
        if (item is Map<String, dynamic>) {
          items.add(VodItem.fromJson(item));
        } else if (item is Map) {
          items.add(VodItem.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }

    return HomePageData(categories: categories, items: items);
  }
}
