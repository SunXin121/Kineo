import '../cloud/pan_resolver.dart';

/// Complete PanSou configuration ported from `moontv-desktop` (`PansouSettings`).
class PansouSettings {
  const PansouSettings({
    this.enabled = true,
    this.apiUrl = '',
    this.username = '',
    this.password = '',
    this.keywordBlacklist = const [],
    this.prioritizeConfigured = true,
    this.autoCheck = true,
    this.enabledCloudTypes = const ['quark', 'uc', 'baidu'],
  });

  static const PansouSettings defaults = PansouSettings();

  final bool enabled;
  final String apiUrl;
  final String username;
  final String password;
  final List<String> keywordBlacklist;
  final bool prioritizeConfigured;

  /// Automatically run built-in PanCheck liveness & completeness verification
  /// after PanSou search (defaults to `true`, matching `moontv-desktop`).
  final bool autoCheck;

  /// PanSou cloud types included in search requests (defaults to Kineo's 3
  /// natively playable drives: `quark`, `uc`, `baidu`; users can toggle more).
  final List<String> enabledCloudTypes;

  bool get isConfigured => enabled && apiUrl.trim().isNotEmpty;

  PansouSettings copyWith({
    bool? enabled,
    String? apiUrl,
    String? username,
    String? password,
    List<String>? keywordBlacklist,
    bool? prioritizeConfigured,
    bool? autoCheck,
    List<String>? enabledCloudTypes,
  }) {
    return PansouSettings(
      enabled: enabled ?? this.enabled,
      apiUrl: apiUrl ?? this.apiUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      keywordBlacklist: keywordBlacklist ?? this.keywordBlacklist,
      prioritizeConfigured: prioritizeConfigured ?? this.prioritizeConfigured,
      autoCheck: autoCheck ?? this.autoCheck,
      enabledCloudTypes: enabledCloudTypes ?? this.enabledCloudTypes,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'apiUrl': apiUrl,
        'username': username,
        'password': password,
        'keywordBlacklist': keywordBlacklist,
        'prioritizeConfigured': prioritizeConfigured,
        'autoCheck': autoCheck,
        'enabledCloudTypes': enabledCloudTypes,
      };

  factory PansouSettings.fromJson(Map<String, dynamic> json) {
    final rawBlacklist = json['keywordBlacklist'];
    final blacklist = rawBlacklist is List
        ? rawBlacklist
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : defaults.keywordBlacklist;

    final rawClouds = json['enabledCloudTypes'];
    final clouds = rawClouds is List
        ? rawClouds
            .map((e) => e.toString().trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toList()
        : defaults.enabledCloudTypes;

    return PansouSettings(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : defaults.enabled,
      apiUrl: (json['apiUrl'] ?? defaults.apiUrl).toString(),
      username: (json['username'] ?? defaults.username).toString(),
      password: (json['password'] ?? defaults.password).toString(),
      keywordBlacklist: blacklist,
      prioritizeConfigured: json['prioritizeConfigured'] is bool
          ? json['prioritizeConfigured'] as bool
          : defaults.prioritizeConfigured,
      autoCheck: json['autoCheck'] is bool
          ? json['autoCheck'] as bool
          : defaults.autoCheck,
      enabledCloudTypes: clouds,
    );
  }
}

class PansouCloudInfo {
  const PansouCloudInfo({
    required this.code,
    required this.checkKind,
    required this.label,
    required this.accentHex,
    this.nativelyPlayable = false,
    this.checkable = true,
  });

  /// PanSou API `cloud_types` key (`quark`, `uc`, `baidu`, `tianyi`, `123`, `mobile`, `115`, `aliyun`, `xunlei`).
  final String code;

  /// Built-in PanCheck checker identifier.
  final String checkKind;

  /// Chinese UI display name.
  final String label;

  /// Badge accent ARGB color.
  final int accentHex;

  /// Whether Kineo supports direct in-app 4K playback via `PanResolver`.
  final bool nativelyPlayable;

  /// Whether PanCheck supports liveness checking for this cloud type.
  final bool checkable;
}

/// Canonical cloud-drive catalog matching `moontv-desktop` (`format.ts` / `netdisk.rs`).
abstract final class PansouCloudCatalog {
  static const List<PansouCloudInfo> selectableClouds = [
    PansouCloudInfo(
      code: 'quark',
      checkKind: 'quark',
      label: '夸克网盘',
      accentHex: 0xFFA855F7,
      nativelyPlayable: true,
    ),
    PansouCloudInfo(
      code: 'uc',
      checkKind: 'uc',
      label: 'UC网盘',
      accentHex: 0xFFF97316,
      nativelyPlayable: true,
    ),
    PansouCloudInfo(
      code: 'baidu',
      checkKind: 'baidu',
      label: '百度网盘',
      accentHex: 0xFF3B82F6,
      nativelyPlayable: true,
    ),
    PansouCloudInfo(
      code: 'tianyi',
      checkKind: 'tianyi',
      label: '天翼云盘',
      accentHex: 0xFFEF4444,
    ),
    PansouCloudInfo(
      code: '123',
      checkKind: 'pan123',
      label: '123云盘',
      accentHex: 0xFF06B6D4,
    ),
    PansouCloudInfo(
      code: 'mobile',
      checkKind: 'cmcc',
      label: '移动云盘',
      accentHex: 0xFF10B981,
    ),
    PansouCloudInfo(
      code: '115',
      checkKind: 'pan115',
      label: '115网盘',
      accentHex: 0xFF0EA5E9,
    ),
    PansouCloudInfo(
      code: 'aliyun',
      checkKind: 'aliyun',
      label: '阿里云盘',
      accentHex: 0xFF6366F1,
    ),
    PansouCloudInfo(
      code: 'xunlei',
      checkKind: 'xunlei',
      label: '迅雷云盘',
      accentHex: 0xFFF59E0B,
    ),
  ];

  static const Map<String, String> extraLabels = {
    'pikpak': 'PikPak',
    'magnet': '磁力',
    'ed2k': '电驴',
    'http': '直链',
  };

  /// Normalizes any PanSou / alias key to canonical PanSou `cloud_type` code.
  static String normalizeCloudCode(String raw) {
    final s = raw.trim().toLowerCase();
    return switch (s) {
      'quark' || 'netdisk:quark' => 'quark',
      'uc' || 'netdisk:uc' => 'uc',
      'baidu' || 'bd' || 'netdisk:baidu' => 'baidu',
      'tianyi' || '189' || 'netdisk:tianyi' => 'tianyi',
      '123' || 'pan123' || '123pan' || 'netdisk:pan123' => '123',
      'mobile' || 'cmcc' || '139' || 'caiyun' || 'netdisk:cmcc' || 'netdisk:mobile' => 'mobile',
      '115' || 'pan115' || 'netdisk:pan115' => '115',
      'aliyun' || 'alipan' => 'aliyun',
      'xunlei' => 'xunlei',
      _ => s,
    };
  }

  static PansouCloudInfo? infoFor(String rawCode) {
    final code = normalizeCloudCode(rawCode);
    for (final c in selectableClouds) {
      if (c.code == code) return c;
    }
    return null;
  }

  static String labelFor(String rawCode) {
    final code = normalizeCloudCode(rawCode);
    final info = infoFor(code);
    if (info != null) return info.label;
    return extraLabels[code] ?? rawCode.toUpperCase();
  }

  static int accentHexFor(String rawCode) {
    return infoFor(rawCode)?.accentHex ?? 0xFF6B7280;
  }

  static bool isNativelyPlayable(String rawCode) {
    return infoFor(rawCode)?.nativelyPlayable ?? false;
  }

  static String checkKindFor(String rawCode, {String? url}) {
    final code = normalizeCloudCode(rawCode);
    final info = infoFor(code);
    if (info != null) return info.checkKind;
    if (url != null && url.isNotEmpty) {
      return detectCheckKindFromUrl(url);
    }
    return 'http';
  }

  static String detectCheckKindFromUrl(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('pan.quark.cn/s/') || lower.contains('pan.qoark.cn/s/')) {
      return 'quark';
    }
    if (lower.contains('drive.uc.cn/s/') || lower.contains('fast.uc.cn/s/')) {
      return 'uc';
    }
    if (lower.contains('pan.baidu.com/') || lower.contains('yun.baidu.com/')) {
      return 'baidu';
    }
    if (lower.contains('alipan.com/s/') || lower.contains('aliyundrive.com/s/')) {
      return 'aliyun';
    }
    if (lower.contains('cloud.189.cn/')) {
      return 'tianyi';
    }
    if (lower.contains('yun.139.com/') || lower.contains('caiyun.139.com/')) {
      return 'cmcc';
    }
    if (lower.contains('115.com/s/') ||
        lower.contains('anxia.com/s/') ||
        lower.contains('115cdn.com/s/')) {
      return 'pan115';
    }
    if (RegExp(r'123(?:684|865|912|592|pan)\.(?:com|cn)/s/').hasMatch(lower)) {
      return 'pan123';
    }
    if (lower.contains('pan.xunlei.com/s/')) {
      return 'xunlei';
    }
    return 'http';
  }

  static PanProvider? toPlayableProvider(String rawCode, {String url = ''}) {
    final code = normalizeCloudCode(rawCode);
    if (code == 'quark') return PanProvider.quark;
    if (code == 'uc') return PanProvider.uc;
    if (code == 'baidu') return PanProvider.baidu;
    if (url.isNotEmpty) return PanResolver.detectProvider(url);
    return null;
  }

  static bool isCheckableCloud(String rawCode) {
    final code = normalizeCloudCode(rawCode);
    if (code == 'magnet' || code == 'ed2k') return false;
    return true;
  }
}

class PansouLink {
  const PansouLink({
    required this.url,
    this.password = '',
    this.note = '',
    this.datetime = '',
    this.source = '',
    this.images = const [],
  });

  final String url;
  final String password;
  final String note;
  final String datetime;
  final String source;
  final List<String> images;

  Map<String, dynamic> toJson() => {
        'url': url,
        'password': password,
        'note': note,
        'datetime': datetime,
        'source': source,
        if (images.isNotEmpty) 'images': images,
      };

  factory PansouLink.fromJson(Map<String, dynamic> json) {
    final rawImgs = json['images'];
    final imgs = rawImgs is List
        ? rawImgs
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    return PansouLink(
      url: (json['url'] ?? '').toString().trim(),
      password: (json['password'] ?? json['pwd'] ?? '').toString().trim(),
      note: (json['note'] ?? json['title'] ?? '').toString().trim(),
      datetime: (json['datetime'] ?? json['time'] ?? '').toString().trim(),
      source: (json['source'] ?? '').toString().trim(),
      images: imgs,
    );
  }
}

class PansouSearchResult {
  const PansouSearchResult({
    required this.total,
    required this.mergedByType,
  });

  static const PansouSearchResult empty = PansouSearchResult(
    total: 0,
    mergedByType: {},
  );

  final int total;
  final Map<String, List<PansouLink>> mergedByType;
}

enum PancheckContentStatus {
  complete,
  incomplete,
  empty,
  unchecked,
}

class PancheckLinkInput {
  const PancheckLinkInput({
    required this.url,
    this.password = '',
    this.cloudType = '',
    this.note = '',
    this.expectedEpisodes,
  });

  final String url;
  final String password;
  final String cloudType;
  final String note;
  final int? expectedEpisodes;
}

class PancheckLinkResult {
  const PancheckLinkResult({
    required this.url,
    required this.cloudType,
    required this.valid,
    this.reason = '',
    this.rateLimited = false,
    this.fromCache = false,
    required this.checkedAt,
    this.contentStatus = PancheckContentStatus.unchecked,
    this.episodeCount,
    this.videoFileCount,
    this.versionCount,
    this.episodeRange,
    this.missingEpisodes = const [],
    this.missingSummary,
    this.truncated = false,
  });

  final String url;
  final String cloudType;
  final bool valid;
  final String reason;
  final bool rateLimited;
  final bool fromCache;
  final int checkedAt;
  final PancheckContentStatus contentStatus;
  final int? episodeCount;
  final int? videoFileCount;
  final int? versionCount;
  final String? episodeRange;
  final List<int> missingEpisodes;
  final String? missingSummary;
  final bool truncated;

  /// Strict health predicate matching `moontv-desktop/src/lib/format.ts`:
  /// passes only valid, non-rate-limited, non-empty, non-incomplete links.
  bool get isHealthy =>
      valid &&
      !rateLimited &&
      contentStatus != PancheckContentStatus.incomplete &&
      contentStatus != PancheckContentStatus.empty;
}

class PancheckBatchProgress {
  const PancheckBatchProgress({
    required this.total,
    required this.completed,
    required this.validCount,
    required this.invalidCount,
    required this.incompleteCount,
    required this.resultsByUrl,
    required this.done,
    this.cancelled = false,
  });

  final int total;
  final int completed;
  final int validCount;
  final int invalidCount;
  final int incompleteCount;
  final Map<String, PancheckLinkResult> resultsByUrl;
  final bool done;
  final bool cancelled;
}
