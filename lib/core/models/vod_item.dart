class PlayEpisode {
  const PlayEpisode({
    required this.name,
    required this.url,
    this.passcode = '',
    this.panProvider = '',
    this.panFid = '',
    this.panFileToken = '',
    this.panFileName = '',
    this.panStoken = '',
  });

  final String name;
  final String url;
  final String passcode;

  /// Cloud drive provider identifier: '', 'quark', or 'uc'.
  final String panProvider;

  /// Cloud drive file ID after share listing expansion.
  final String panFid;

  /// Cloud drive share file token (`share_fid_token`) required when saving.
  final String panFileToken;

  /// Original cloud drive file name including extension (for temp-dir reuse matching).
  final String panFileName;

  /// Share page `stoken` bound to [panFileToken] during share expansion.
  final String panStoken;

  bool get isPanLink => panProvider.isNotEmpty;

  /// Whether this episode points to an already-expanded individual cloud file
  /// rather than an unexpanded share folder link.
  bool get isExpandedPanFile => panProvider.isNotEmpty && panFid.isNotEmpty;

  PlayEpisode copyWith({
    String? name,
    String? url,
    String? passcode,
    String? panProvider,
    String? panFid,
    String? panFileToken,
    String? panFileName,
    String? panStoken,
  }) {
    return PlayEpisode(
      name: name ?? this.name,
      url: url ?? this.url,
      passcode: passcode ?? this.passcode,
      panProvider: panProvider ?? this.panProvider,
      panFid: panFid ?? this.panFid,
      panFileToken: panFileToken ?? this.panFileToken,
      panFileName: panFileName ?? this.panFileName,
      panStoken: panStoken ?? this.panStoken,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
        'passcode': passcode,
        'panProvider': panProvider,
        'panFid': panFid,
        'panFileToken': panFileToken,
        'panFileName': panFileName,
        'panStoken': panStoken,
      };

  factory PlayEpisode.fromJson(Map<String, dynamic> json) {
    return PlayEpisode(
      name: (json['name'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      passcode: (json['passcode'] ?? '').toString(),
      panProvider: (json['panProvider'] ?? '').toString(),
      panFid: (json['panFid'] ?? '').toString(),
      panFileToken: (json['panFileToken'] ?? '').toString(),
      panFileName: (json['panFileName'] ?? '').toString(),
      panStoken: (json['panStoken'] ?? '').toString(),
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

class VodCategory {
  const VodCategory({
    required this.typeId,
    required this.typeName,
    this.filters = const {},
  });

  final String typeId;
  final String typeName;
  final Map<String, List<Map<String, String>>> filters;

  VodCategory copyWith({
    String? typeId,
    String? typeName,
    Map<String, List<Map<String, String>>>? filters,
  }) {
    return VodCategory(
      typeId: typeId ?? this.typeId,
      typeName: typeName ?? this.typeName,
      filters: filters ?? this.filters,
    );
  }

  Map<String, dynamic> toJson() => {
        'typeId': typeId,
        'typeName': typeName,
        'filters': filters,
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
