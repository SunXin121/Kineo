/// Immutable, JSON-serializable player preferences and `libmpv` filter/property
/// builders for Kineo's upgraded cinema player.
library;

/// Playback loop policy when an episode or single video reaches completion.
enum PlayerLoopMode {
  list('list', '列表连播'),
  single('single', '单集循环'),
  pause('pause', '播完暂停');

  const PlayerLoopMode(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static PlayerLoopMode fromStorageKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'single' || 'one' || 'repeat_one' => PlayerLoopMode.single,
      'pause' || 'stop' || 'once' => PlayerLoopMode.pause,
      _ => PlayerLoopMode.list,
    };
  }
}

/// Built-in `libmpv` / `libavfilter` audio post-processing presets.
enum AudioEffectPreset {
  standard('standard', '标准', '原声直出，不做额外音效处理'),
  voice('voice', '人声增强', '突出对话频段，轻微压缩背景动态'),
  cinema('cinema', '影院', '强化低频下潜与声场空间感'),
  night('night', '夜间动态压缩', '压低爆炸峰值、拉高细微对白，夜间观影不扰民');

  const AudioEffectPreset(this.storageKey, this.label, this.description);

  final String storageKey;
  final String label;
  final String description;

  static AudioEffectPreset fromStorageKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'voice' || 'vocal' || 'dialogue' => AudioEffectPreset.voice,
      'cinema' || 'movie' || 'theater' => AudioEffectPreset.cinema,
      'night' || 'loudnorm' => AudioEffectPreset.night,
      _ => AudioEffectPreset.standard,
    };
  }
}

/// User-customizable subtitle appearance applied to `Video.subtitleViewConfiguration`.
class SubtitleStyleConfig {
  const SubtitleStyleConfig({
    this.fontSize = defaultFontSize,
    this.colorValue = defaultColorValue,
    this.backgroundOpacity = defaultBackgroundOpacity,
    this.outlineWidth = defaultOutlineWidth,
    this.bottomPadding = defaultBottomPadding,
    this.bold = false,
  });

  static const double defaultFontSize = 28.0;
  static const double minFontSize = 14.0;
  static const double maxFontSize = 56.0;
  static const int defaultColorValue = 0xFFFFFFFF;
  static const double defaultBackgroundOpacity = 0.45;
  static const double defaultOutlineWidth = 1.5;
  static const double defaultBottomPadding = 32.0;

  /// Curated cinema subtitle color swatches (ARGB ints).
  static const List<int> presetColors = [
    0xFFFFFFFF, // Pure white
    0xFFFFEB3B, // Cinema amber-yellow
    0xFF80DEEA, // Soft cyan
    0xFFA5D6A7, // Soft mint
    0xFFFFCC80, // Warm cream
  ];

  static const SubtitleStyleConfig defaults = SubtitleStyleConfig();

  final double fontSize;
  final int colorValue;
  final double backgroundOpacity;
  final double outlineWidth;
  final double bottomPadding;
  final bool bold;

  SubtitleStyleConfig copyWith({
    double? fontSize,
    int? colorValue,
    double? backgroundOpacity,
    double? outlineWidth,
    double? bottomPadding,
    bool? bold,
  }) {
    return SubtitleStyleConfig(
      fontSize: _clampDouble(
        fontSize ?? this.fontSize,
        minFontSize,
        maxFontSize,
      ),
      colorValue: colorValue ?? this.colorValue,
      backgroundOpacity: _clampDouble(
        backgroundOpacity ?? this.backgroundOpacity,
        0.0,
        1.0,
      ),
      outlineWidth: _clampDouble(
        outlineWidth ?? this.outlineWidth,
        0.0,
        6.0,
      ),
      bottomPadding: _clampDouble(
        bottomPadding ?? this.bottomPadding,
        0.0,
        200.0,
      ),
      bold: bold ?? this.bold,
    );
  }

  Map<String, dynamic> toJson() => {
        'fontSize': fontSize,
        'colorValue': colorValue,
        'backgroundOpacity': backgroundOpacity,
        'outlineWidth': outlineWidth,
        'bottomPadding': bottomPadding,
        'bold': bold,
      };

  factory SubtitleStyleConfig.fromJson(Map<String, dynamic> json) {
    return SubtitleStyleConfig(
      fontSize: json['fontSize'] is num
          ? _clampDouble(
              (json['fontSize'] as num).toDouble(),
              minFontSize,
              maxFontSize,
            )
          : defaultFontSize,
      colorValue: json['colorValue'] is num
          ? (json['colorValue'] as num).toInt()
          : defaultColorValue,
      backgroundOpacity: json['backgroundOpacity'] is num
          ? _clampDouble(
              (json['backgroundOpacity'] as num).toDouble(),
              0.0,
              1.0,
            )
          : defaultBackgroundOpacity,
      outlineWidth: json['outlineWidth'] is num
          ? _clampDouble(
              (json['outlineWidth'] as num).toDouble(),
              0.0,
              6.0,
            )
          : defaultOutlineWidth,
      bottomPadding: json['bottomPadding'] is num
          ? _clampDouble(
              (json['bottomPadding'] as num).toDouble(),
              0.0,
              200.0,
            )
          : defaultBottomPadding,
      bold: json['bold'] is bool ? json['bold'] as bool : false,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SubtitleStyleConfig &&
            other.fontSize == fontSize &&
            other.colorValue == colorValue &&
            other.backgroundOpacity == backgroundOpacity &&
            other.outlineWidth == outlineWidth &&
            other.bottomPadding == bottomPadding &&
            other.bold == bold);
  }

  @override
  int get hashCode => Object.hash(
        fontSize,
        colorValue,
        backgroundOpacity,
        outlineWidth,
        bottomPadding,
        bold,
      );
}

/// Video color equalizer & visual enhancement settings (`-100..100` for mpv
/// color properties, plus boolean eye-care warm tint and sharpen filters).
class VideoColorConfig {
  const VideoColorConfig({
    this.brightness = 0,
    this.contrast = 0,
    this.saturation = 0,
    this.gamma = 0,
    this.hue = 0,
    this.eyeCare = false,
    this.sharpen = false,
  });

  static const VideoColorConfig defaults = VideoColorConfig();

  final int brightness;
  final int contrast;
  final int saturation;
  final int gamma;
  final int hue;
  final bool eyeCare;
  final bool sharpen;

  bool get isDefault =>
      brightness == 0 &&
      contrast == 0 &&
      saturation == 0 &&
      gamma == 0 &&
      hue == 0 &&
      !eyeCare &&
      !sharpen;

  VideoColorConfig copyWith({
    int? brightness,
    int? contrast,
    int? saturation,
    int? gamma,
    int? hue,
    bool? eyeCare,
    bool? sharpen,
  }) {
    return VideoColorConfig(
      brightness: (brightness ?? this.brightness).clamp(-100, 100),
      contrast: (contrast ?? this.contrast).clamp(-100, 100),
      saturation: (saturation ?? this.saturation).clamp(-100, 100),
      gamma: (gamma ?? this.gamma).clamp(-100, 100),
      hue: (hue ?? this.hue).clamp(-100, 100),
      eyeCare: eyeCare ?? this.eyeCare,
      sharpen: sharpen ?? this.sharpen,
    );
  }

  /// Generates `libmpv` color property key/value strings (`-100..100`).
  Map<String, String> toMpvProperties() => {
        'brightness': brightness.clamp(-100, 100).toString(),
        'contrast': contrast.clamp(-100, 100).toString(),
        'saturation': saturation.clamp(-100, 100).toString(),
        'gamma': gamma.clamp(-100, 100).toString(),
        'hue': hue.clamp(-100, 100).toString(),
      };

  Map<String, dynamic> toJson() => {
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
        'gamma': gamma,
        'hue': hue,
        'eyeCare': eyeCare,
        'sharpen': sharpen,
      };

  factory VideoColorConfig.fromJson(Map<String, dynamic> json) {
    int readInt(String key) =>
        json[key] is num ? (json[key] as num).toInt().clamp(-100, 100) : 0;

    return VideoColorConfig(
      brightness: readInt('brightness'),
      contrast: readInt('contrast'),
      saturation: readInt('saturation'),
      gamma: readInt('gamma'),
      hue: readInt('hue'),
      eyeCare: json['eyeCare'] is bool ? json['eyeCare'] as bool : false,
      sharpen: json['sharpen'] is bool ? json['sharpen'] as bool : false,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is VideoColorConfig &&
            other.brightness == brightness &&
            other.contrast == contrast &&
            other.saturation == saturation &&
            other.gamma == gamma &&
            other.hue == hue &&
            other.eyeCare == eyeCare &&
            other.sharpen == sharpen);
  }

  @override
  int get hashCode => Object.hash(
        brightness,
        contrast,
        saturation,
        gamma,
        hue,
        eyeCare,
        sharpen,
      );
}

/// Complete persisted player preferences model shared across `PlayerPage`,
/// `SettingsPage`, `LivePage`, `PlayerSheets`, and `ConfigBackupService`.
class PlayerPreferences {
  const PlayerPreferences({
    this.autoNextEpisode = true,
    this.loopMode = PlayerLoopMode.list,
    this.longPressSpeed = 2.0,
    this.subtitleStyle = SubtitleStyleConfig.defaults,
    this.subtitleDelaySec = 0.0,
    this.audioDelaySec = 0.0,
    this.volumeBoostMax = defaultVolumeBoostMax,
    this.audioPreset = AudioEffectPreset.standard,
    this.audioPassthrough = false,
    this.videoColor = VideoColorConfig.defaults,
    this.videoRotation = 0,
    this.mirrorHorizontal = false,
    this.cellularWarningEnabled = true,
    this.danmakuProtectSubtitle = true,
    this.favoriteLiveChannelIds = const [],
  });

  static const double defaultVolumeBoostMax = 200.0;
  static const double minVolumeBoostMax = 100.0;
  static const double maxVolumeBoostMax = 300.0;

  static const List<double> speedOptions = [
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
  ];

  static const List<double> longPressSpeedOptions = [2.0, 3.0];

  static const Set<String> validAspectRatioModes = {
    'fit',
    'cover',
    'fill',
    'crop21_9',
    '16:9',
    '4:3',
    'scale75',
    'scale50',
  };

  static const List<({String id, String label})> aspectRatioOptions = [
    (id: 'fit', label: '适应'),
    (id: 'cover', label: '铺满'),
    (id: 'fill', label: '拉伸'),
    (id: 'crop21_9', label: '去黑边'),
    (id: '16:9', label: '16:9'),
    (id: '4:3', label: '4:3'),
    (id: 'scale75', label: '75%'),
    (id: 'scale50', label: '50%'),
  ];

  static const String mpvHflipLabel = '@kineo_hflip';
  static const String mpvEyeCareLabel = '@kineo_eyecare';
  static const String mpvSharpenLabel = '@kineo_sharpen';

  static const List<String> managedMpvVideoFilterLabels = [
    mpvHflipLabel,
    mpvEyeCareLabel,
    mpvSharpenLabel,
  ];

  static const String mpvSpdifCodecs = 'ac3,eac3,dts,dts-hd,truehd';

  static const PlayerPreferences defaults = PlayerPreferences();

  final bool autoNextEpisode;
  final PlayerLoopMode loopMode;
  final double longPressSpeed;
  final SubtitleStyleConfig subtitleStyle;
  final double subtitleDelaySec;
  final double audioDelaySec;
  final double volumeBoostMax;
  final AudioEffectPreset audioPreset;
  final bool audioPassthrough;
  final VideoColorConfig videoColor;
  final int videoRotation;
  final bool mirrorHorizontal;
  final bool cellularWarningEnabled;
  final bool danmakuProtectSubtitle;
  final List<String> favoriteLiveChannelIds;

  /// Normalizes any angle into `{0, 90, 180, 270}`.
  static int normalizeRotation(int degrees) {
    final mod = ((degrees % 360) + 360) % 360;
    final snapped = ((mod + 45) ~/ 90) * 90;
    return snapped % 360;
  }

  /// Returns the next clockwise 90° rotation step (`0 -> 90 -> 180 -> 270 -> 0`).
  int get nextClockwiseRotation => (normalizeRotation(videoRotation) + 90) % 360;

  PlayerPreferences copyWith({
    bool? autoNextEpisode,
    PlayerLoopMode? loopMode,
    double? longPressSpeed,
    SubtitleStyleConfig? subtitleStyle,
    double? subtitleDelaySec,
    double? audioDelaySec,
    double? volumeBoostMax,
    AudioEffectPreset? audioPreset,
    bool? audioPassthrough,
    VideoColorConfig? videoColor,
    int? videoRotation,
    bool? mirrorHorizontal,
    bool? cellularWarningEnabled,
    bool? danmakuProtectSubtitle,
    List<String>? favoriteLiveChannelIds,
  }) {
    return PlayerPreferences(
      autoNextEpisode: autoNextEpisode ?? this.autoNextEpisode,
      loopMode: loopMode ?? this.loopMode,
      longPressSpeed: _clampDouble(
        longPressSpeed ?? this.longPressSpeed,
        1.25,
        4.0,
      ),
      subtitleStyle: subtitleStyle ?? this.subtitleStyle,
      subtitleDelaySec: _clampDouble(
        subtitleDelaySec ?? this.subtitleDelaySec,
        -30.0,
        30.0,
      ),
      audioDelaySec: _clampDouble(
        audioDelaySec ?? this.audioDelaySec,
        -10.0,
        10.0,
      ),
      volumeBoostMax: _clampDouble(
        volumeBoostMax ?? this.volumeBoostMax,
        minVolumeBoostMax,
        maxVolumeBoostMax,
      ),
      audioPreset: audioPreset ?? this.audioPreset,
      audioPassthrough: audioPassthrough ?? this.audioPassthrough,
      videoColor: videoColor ?? this.videoColor,
      videoRotation: normalizeRotation(videoRotation ?? this.videoRotation),
      mirrorHorizontal: mirrorHorizontal ?? this.mirrorHorizontal,
      cellularWarningEnabled:
          cellularWarningEnabled ?? this.cellularWarningEnabled,
      danmakuProtectSubtitle:
          danmakuProtectSubtitle ?? this.danmakuProtectSubtitle,
      favoriteLiveChannelIds: favoriteLiveChannelIds != null
          ? List<String>.unmodifiable(_cleanStringList(favoriteLiveChannelIds))
          : this.favoriteLiveChannelIds,
    );
  }

  // ---------------------------------------------------------------------------
  // libmpv Property & Filter Builders
  // ---------------------------------------------------------------------------

  /// Returns the `libavfilter` audio filter chain string for [preset].
  /// Returns an empty string for [AudioEffectPreset.standard].
  static String buildAudioFilterForPreset(AudioEffectPreset preset) {
    return switch (preset) {
      AudioEffectPreset.standard => '',
      AudioEffectPreset.voice =>
        'lavfi=[equalizer=f=300:width_type=o:width=2:g=-3,'
            'equalizer=f=2500:width_type=o:width=2:g=5,'
            'equalizer=f=4500:width_type=o:width=2:g=3,'
            'acompressor=threshold=-20dB:ratio=2.5:attack=10:release=100]',
      AudioEffectPreset.cinema =>
        'lavfi=[bass=g=5:f=90:w=0.6,'
            'treble=g=2.5:f=8000:w=0.5,'
            'extrastereo=m=1.4]',
      AudioEffectPreset.night =>
        'lavfi=[dynaudnorm=f=150:g=15:p=0.9:m=10,'
            'acompressor=threshold=-24dB:ratio=4:attack=5:release=120:makeup=4dB]',
    };
  }

  /// Returns the effective `af` filter string for `libmpv`.
  ///
  /// When [audioPassthrough] is enabled, bitstreamed audio bypasses software
  /// DSP, so an empty string is returned.
  String buildMpvAudioFilter() {
    if (audioPassthrough) return '';
    return buildAudioFilterForPreset(audioPreset);
  }

  /// Returns the `audio-spdif` property value for `libmpv`.
  String buildMpvAudioSpdif() => audioPassthrough ? mpvSpdifCodecs : '';

  /// Builds the unlabeled comma-separated `vf` chain string for horizontal
  /// mirror, eye-care warm tint, and unsharp sharpening.
  static String buildVideoFilter({
    required VideoColorConfig videoColor,
    required bool mirrorHorizontal,
  }) {
    final parts = <String>[];
    if (mirrorHorizontal) {
      parts.add('hflip');
    }
    if (videoColor.eyeCare) {
      parts.add(
        'lavfi=[colorbalance=rs=0.08:gs=0.02:bs=-0.18:rm=0.06:gm=0.01:bm=-0.14]',
      );
    }
    if (videoColor.sharpen) {
      parts.add('lavfi=[unsharp=5:5:0.8:5:5:0.0]');
    }
    return parts.join(',');
  }

  /// Returns the combined `vf` filter string for the current video settings.
  String buildMpvVideoFilter() => buildVideoFilter(
        videoColor: videoColor,
        mirrorHorizontal: mirrorHorizontal,
      );

  /// Returns labeled `libmpv` video filter specs suitable for `vf add` / `vf remove`
  /// without clobbering unrelated filters such as `@kineo_dovi` (`libplacebo`).
  List<({String label, String spec})> buildMpvLabeledVideoFilters() {
    final list = <({String label, String spec})>[];
    if (mirrorHorizontal) {
      list.add((label: mpvHflipLabel, spec: '$mpvHflipLabel:hflip'));
    }
    if (videoColor.eyeCare) {
      list.add((
        label: mpvEyeCareLabel,
        spec:
            '$mpvEyeCareLabel:lavfi=[colorbalance=rs=0.08:gs=0.02:bs=-0.18:rm=0.06:gm=0.01:bm=-0.14]',
      ));
    }
    if (videoColor.sharpen) {
      list.add((
        label: mpvSharpenLabel,
        spec: '$mpvSharpenLabel:lavfi=[unsharp=5:5:0.8:5:5:0.0]',
      ));
    }
    return list;
  }

  /// Returns `libmpv` video color + rotation property strings.
  Map<String, String> toMpvVideoColorProperties() => {
        ...videoColor.toMpvProperties(),
        'video-rotate': normalizeRotation(videoRotation).toString(),
      };

  /// Returns `libmpv` audio-related property strings (`audio-delay`,
  /// `volume-max`, `audio-spdif`, and `af`).
  Map<String, String> toMpvAudioProperties() => {
        'audio-delay': _formatSeconds(audioDelaySec),
        'volume-max': volumeBoostMax
            .clamp(minVolumeBoostMax, maxVolumeBoostMax)
            .round()
            .toString(),
        'audio-spdif': buildMpvAudioSpdif(),
        'af': buildMpvAudioFilter(),
      };

  /// Returns the complete `libmpv` property map for this preference snapshot.
  ///
  /// Set [includeVideoFilter] to `false` when applying `vf` incrementally via
  /// [buildMpvLabeledVideoFilters] (e.g. while `@kineo_dovi` is active).
  Map<String, String> toMpvProperties({bool includeVideoFilter = true}) {
    final map = <String, String>{
      'sub-delay': _formatSeconds(subtitleDelaySec),
      ...toMpvAudioProperties(),
      ...toMpvVideoColorProperties(),
    };
    if (includeVideoFilter) {
      map['vf'] = buildMpvVideoFilter();
    }
    return map;
  }

  // ---------------------------------------------------------------------------
  // Serialization
  // ---------------------------------------------------------------------------

  Map<String, dynamic> toJson() => {
        'autoNextEpisode': autoNextEpisode,
        'loopMode': loopMode.storageKey,
        'longPressSpeed': longPressSpeed,
        'subtitleStyle': subtitleStyle.toJson(),
        'subtitleDelaySec': subtitleDelaySec,
        'audioDelaySec': audioDelaySec,
        'volumeBoostMax': volumeBoostMax,
        'audioPreset': audioPreset.storageKey,
        'audioPassthrough': audioPassthrough,
        'videoColor': videoColor.toJson(),
        'videoRotation': normalizeRotation(videoRotation),
        'mirrorHorizontal': mirrorHorizontal,
        'cellularWarningEnabled': cellularWarningEnabled,
        'danmakuProtectSubtitle': danmakuProtectSubtitle,
        'favoriteLiveChannelIds': favoriteLiveChannelIds,
      };

  factory PlayerPreferences.fromJson(Map<String, dynamic> json) {
    final subStyle = json['subtitleStyle'] is Map
        ? SubtitleStyleConfig.fromJson(
            Map<String, dynamic>.from(json['subtitleStyle'] as Map),
          )
        : SubtitleStyleConfig.defaults;
    final vidColor = json['videoColor'] is Map
        ? VideoColorConfig.fromJson(
            Map<String, dynamic>.from(json['videoColor'] as Map),
          )
        : VideoColorConfig.defaults;
    final favs = json['favoriteLiveChannelIds'] is List
        ? List<String>.unmodifiable(
            _cleanStringList(
              (json['favoriteLiveChannelIds'] as List).map((e) => e.toString()),
            ),
          )
        : const <String>[];

    return PlayerPreferences(
      autoNextEpisode: json['autoNextEpisode'] is bool
          ? json['autoNextEpisode'] as bool
          : true,
      loopMode: PlayerLoopMode.fromStorageKey(json['loopMode']?.toString()),
      longPressSpeed: json['longPressSpeed'] is num
          ? _clampDouble((json['longPressSpeed'] as num).toDouble(), 1.25, 4.0)
          : 2.0,
      subtitleStyle: subStyle,
      subtitleDelaySec: json['subtitleDelaySec'] is num
          ? _clampDouble(
              (json['subtitleDelaySec'] as num).toDouble(),
              -30.0,
              30.0,
            )
          : 0.0,
      audioDelaySec: json['audioDelaySec'] is num
          ? _clampDouble(
              (json['audioDelaySec'] as num).toDouble(),
              -10.0,
              10.0,
            )
          : 0.0,
      volumeBoostMax: json['volumeBoostMax'] is num
          ? _clampDouble(
              (json['volumeBoostMax'] as num).toDouble(),
              minVolumeBoostMax,
              maxVolumeBoostMax,
            )
          : defaultVolumeBoostMax,
      audioPreset: AudioEffectPreset.fromStorageKey(
        json['audioPreset']?.toString(),
      ),
      audioPassthrough: json['audioPassthrough'] is bool
          ? json['audioPassthrough'] as bool
          : false,
      videoColor: vidColor,
      videoRotation: json['videoRotation'] is num
          ? normalizeRotation((json['videoRotation'] as num).toInt())
          : 0,
      mirrorHorizontal: json['mirrorHorizontal'] is bool
          ? json['mirrorHorizontal'] as bool
          : false,
      cellularWarningEnabled: json['cellularWarningEnabled'] is bool
          ? json['cellularWarningEnabled'] as bool
          : true,
      danmakuProtectSubtitle: json['danmakuProtectSubtitle'] is bool
          ? json['danmakuProtectSubtitle'] as bool
          : true,
      favoriteLiveChannelIds: favs,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PlayerPreferences) return false;
    return other.autoNextEpisode == autoNextEpisode &&
        other.loopMode == loopMode &&
        other.longPressSpeed == longPressSpeed &&
        other.subtitleStyle == subtitleStyle &&
        other.subtitleDelaySec == subtitleDelaySec &&
        other.audioDelaySec == audioDelaySec &&
        other.volumeBoostMax == volumeBoostMax &&
        other.audioPreset == audioPreset &&
        other.audioPassthrough == audioPassthrough &&
        other.videoColor == videoColor &&
        other.videoRotation == videoRotation &&
        other.mirrorHorizontal == mirrorHorizontal &&
        other.cellularWarningEnabled == cellularWarningEnabled &&
        other.danmakuProtectSubtitle == danmakuProtectSubtitle &&
        _stringListEquals(other.favoriteLiveChannelIds, favoriteLiveChannelIds);
  }

  @override
  int get hashCode => Object.hash(
        autoNextEpisode,
        loopMode,
        longPressSpeed,
        subtitleStyle,
        subtitleDelaySec,
        audioDelaySec,
        volumeBoostMax,
        audioPreset,
        audioPassthrough,
        videoColor,
        videoRotation,
        mirrorHorizontal,
        cellularWarningEnabled,
        danmakuProtectSubtitle,
        Object.hashAll(favoriteLiveChannelIds),
      );

  static String _formatSeconds(double value) {
    final normalized = value.abs() < 0.005 ? 0.0 : value;
    return normalized.toStringAsFixed(2);
  }

  static List<String> _cleanStringList(Iterable<String> items) {
    final seen = <String>{};
    final out = <String>[];
    for (final raw in items) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || !seen.add(trimmed)) continue;
      out.add(trimmed);
    }
    return out;
  }

  static bool _stringListEquals(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

double _clampDouble(double value, double min, double max) {
  if (value.isNaN) return min;
  if (value < min) return min;
  if (value > max) return max;
  return value;
}
