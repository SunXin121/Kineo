import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/cloud/local_stream_proxy.dart';
import '../../core/cloud/pan_resolver.dart';
import '../../core/danmaku/danmaku_models.dart';
import '../../core/danmaku/danmaku_url_resolver.dart';
import '../../core/history/play_record_matcher.dart';
import '../../core/metadata/media_meta_service.dart';
import '../../core/models/live_models.dart';
import '../../core/models/media_meta.dart';
import '../../core/models/playback_models.dart' as kineo_models
    show EpisodeProgressEntry, SubtitleTrack;
import '../../core/models/playback_models.dart' hide SubtitleTrack;
import '../../core/models/vod_item.dart';
import '../../core/player/cast_service.dart';
import '../../core/player/dovi_p5_shader.dart';
import '../../core/player/platform_media_bridge.dart';
import '../../core/player/player_preferences.dart';
import '../../core/player/player_utils.dart';
import '../../core/player/subtitle_service.dart';
import '../../core/sources/duanju_engine.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/loopback_no_proxy.dart';
import '../../core/utils/poster_url_sanitizer.dart';
import '../../core/utils/title_cleaner.dart';
import '../shell/kineo_shell.dart';
import '../theme/kineo_theme.dart';
import '../widgets/danmaku_canvas.dart';
import '../widgets/danmaku_panel.dart';
import '../widgets/pansou_panel.dart';
import '../widgets/player/player_gesture_layer.dart';
import '../widgets/player/player_overlays.dart';
import '../widgets/player/player_progress_bar.dart';
import '../widgets/player/player_sheets.dart';
import '../widgets/player/short_drama_player_view.dart';
import '../widgets/player_comments_section.dart';
import '../widgets/player_media_showcase.dart';
import '../widgets/player_recommendations_section.dart';
import '../widgets/player_right_panel.dart';

/// Native `media_kit` (`libmpv`) 4K hardware-accelerated cinema player.
///
/// - VOD mode (`PlayerPage.vod`): MoonTV-Desktop style embedded player stage
///   with a collapsible 3-tab right panel (`选集` / `换源` / `弹幕`), decluttered
///   video OSD, scraped metadata showcase, Douban short reviews, multi-source
///   related recommendations, theater fullscreen (`W`), and OS fullscreen (`F`).
/// - Live mode (`PlayerPage.live`): full-screen live TV cinema player with
///   multi-line probing, channel switcher, and EPG schedule drawer.
class PlayerPage extends StatefulWidget {
  const PlayerPage.vod({
    super.key,
    required this.sourceManager,
    required VodItem this.vod,
    this.initialRouteIndex = 0,
    this.initialEpisodeIndex = 0,
    this.initialPositionMs = 0,
    this.initialMeta,
    this.vodLoader,
    this.resumeHistory,
    this.isShortDrama = false,
    this.shortDramaQueue = const [],
    this.initialShortDramaQueueIndex = 0,
    this.onOpenCloudSettings,
    this.onSearchTitle,
    this.debugDisableNativePlayer = false,
    this.debugInitialErrorMessage = '',
    this.debugInitialDurationMs = 0,
    this.debugInitialVideoWidth,
    this.debugInitialVideoHeight,
    this.platformBridge,
  })  : liveGroups = const [],
        initialLiveGroupIndex = 0,
        initialLiveChannelIndex = 0,
        initialLiveLineIndex = 0,
        liveEpgUrl = '',
        debugInitialVideoFps = null;

  const PlayerPage.live({
    super.key,
    required this.sourceManager,
    required this.liveGroups,
    this.initialLiveGroupIndex = 0,
    this.initialLiveChannelIndex = 0,
    this.initialLiveLineIndex = 0,
    this.liveEpgUrl = '',
    this.debugDisableNativePlayer = false,
    this.debugInitialErrorMessage = '',
    this.debugInitialVideoWidth,
    this.debugInitialVideoHeight,
    this.debugInitialVideoFps,
    this.platformBridge,
  })  : vod = null,
        initialRouteIndex = 0,
        initialEpisodeIndex = 0,
        initialPositionMs = 0,
        initialMeta = null,
        vodLoader = null,
        resumeHistory = null,
        isShortDrama = false,
        shortDramaQueue = const [],
        initialShortDramaQueueIndex = 0,
        onOpenCloudSettings = null,
        onSearchTitle = null,
        debugInitialDurationMs = 0;

  final SourceManager sourceManager;
  final VodItem? vod;
  final int initialRouteIndex;
  final int initialEpisodeIndex;
  final int initialPositionMs;
  final MediaMeta? initialMeta;
  final Future<VodItem> Function()? vodLoader;
  final WatchHistoryItem? resumeHistory;
  final bool isShortDrama;
  final List<VodItem> shortDramaQueue;
  final int initialShortDramaQueueIndex;
  final VoidCallback? onOpenCloudSettings;
  final ValueChanged<String>? onSearchTitle;
  final bool debugDisableNativePlayer;
  final String debugInitialErrorMessage;
  final int debugInitialDurationMs;
  final PlatformMediaBridge? platformBridge;

  final List<LiveGroup> liveGroups;
  final int initialLiveGroupIndex;
  final int initialLiveChannelIndex;
  final int initialLiveLineIndex;
  final String liveEpgUrl;
  final int? debugInitialVideoWidth;
  final int? debugInitialVideoHeight;
  final double? debugInitialVideoFps;

  bool get isLiveMode => vod == null;

  /// Strips verbose proxy/account annotations from quality labels so UI pills
  /// and switcher chips stay concise (e.g. `4K 原画`, `4K 流畅`, `1080P`, `高清`).
  static String formatQualityLabel(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    s = s.replaceFirst(RegExp(r'^自动\s*[·•]\s*'), '');
    s = s.replaceAll(
      RegExp(r'\s*[（(](?:SVIP|免限速|免限速代理|8路加速)[）)]', caseSensitive: false),
      '',
    );
    s = s.replaceAll(
      RegExp(r'\s*[·•]\s*(?:8路加速|免限速代理|免限速)$'),
      '',
    );
    final cleaned = s.trim();
    return cleaned.isNotEmpty ? cleaned : raw.trim();
  }

  /// Formats download speed into a compact human-readable rate string.
  static String formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond >= 1024 * 1024) {
      return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (bytesPerSecond >= 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(0)} KB/s';
    }
    return '';
  }

  /// Formats the compact top-right status/speed pill shown in the player OSD.
  static String formatTopTelemetryLabel({
    required bool isResolving,
    required bool isBuffering,
    required double bufferingPercent,
    required double speedBps,
    required bool isLiveMode,
    required Duration duration,
    required Duration position,
    required Duration bufferedPosition,
  }) {
    final speed = formatSpeed(speedBps);
    if (isResolving) return '解析中';
    if (isBuffering) {
      if (speed.isNotEmpty) return '缓冲中 · $speed';
      if (bufferingPercent > 0 && bufferingPercent < 99.5) {
        return '缓冲中 ${bufferingPercent.round()}%';
      }
      return '缓冲中...';
    }
    if (speed.isNotEmpty) {
      return speed;
    }
    if (!isLiveMode && duration.inMilliseconds > 0) {
      final aheadSec = (bufferedPosition - position).inSeconds;
      if (aheadSec >= 3) {
        return '已缓冲 +${aheadSec}s';
      }
    }
    return '';
  }

  /// Formats live stream resolution and frame rate into a concise OSD badge
  /// (e.g. `1920×1080 · 50fps`, or compact `1080P · 50fps`).
  static String formatLiveStreamMetricsLabel({
    required int? width,
    required int? height,
    required double? fps,
    bool compact = false,
  }) {
    final w = width ?? 0;
    final h = height ?? 0;
    final f = fps ?? 0.0;

    String resLabel = '';
    if (w > 0 && h > 0) {
      if (compact) {
        if (w >= 3840 || h >= 2160) {
          resLabel = '4K';
        } else if (w >= 2560 || h >= 1440) {
          resLabel = '2K';
        } else {
          resLabel = '${h}P';
        }
      } else {
        resLabel = '$w×$h';
      }
    }

    String fpsLabel = '';
    if (f.isFinite && f > 0.5 && f <= 240.0) {
      final rounded = f.round();
      if ((f - rounded).abs() <= 0.015) {
        fpsLabel = '${rounded}fps';
      } else {
        final formatted =
            f.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
        fpsLabel = '${formatted}fps';
      }
    }

    if (resLabel.isNotEmpty && fpsLabel.isNotEmpty) {
      return '$resLabel · $fpsLabel';
    }
    return resLabel.isNotEmpty ? resLabel : fpsLabel;
  }

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  static final RegExp _genericShareTitleRegExp = RegExp(
    r'^(?:夸克|UC|百度)(?:\s*网盘)?\s*分享(?:\s+[A-Za-z0-9_-]+)?$',
    caseSensitive: false,
  );
  static const List<double> _speedOptions = PlayerPreferences.speedOptions;
  static const List<({String id, String label})> _aspectOptions =
      PlayerPreferences.aspectRatioOptions;

  Player? _player;
  VideoController? _videoController;
  final GlobalKey _playerStageKey = GlobalKey();
  final GlobalKey _videoMediaKey = GlobalKey();
  final FocusNode _keyboardFocusNode = FocusNode(debugLabel: 'PlayerKeyboard');
  final FocusScopeNode _playerFocusScopeNode =
      FocusScopeNode(debugLabel: 'PlayerContentScope');
  final ScrollController _pageScrollController = ScrollController();

  final List<StreamSubscription<dynamic>> _subs = [];
  Future<void>? _mpvTuningFuture;
  Timer? _osdTimer;
  Timer? _progressSaveTimer;
  Timer? _hudHintTimer;
  Timer? _statsTimer;
  Timer? _sleepTimer;
  Timer? _outroCountdownTimer;
  Timer? _nextDramaCountdownTimer;
  Timer? _liveChannelDigitTimer;
  Timer? _techStatsTimer;
  Timer? _liveMetricsTimer;

  // VOD state (mutable to allow seamless in-place source/recommendation switching)
  VodItem? _activeVod;
  MediaMeta? _meta;
  bool _isScrapingMeta = false;
  int _metaLoadSeq = 0;
  bool _isFavorite = false;
  Map<String, kineo_models.EpisodeProgressEntry> _episodeProgress = const {};
  PlayerRightTab _rightTab = PlayerRightTab.episodes;
  bool _isRightPanelCollapsed = false;
  bool _autoNextEpisode = true;
  bool _isTheaterFullscreen = false;
  bool _isMobileFullscreen = false;
  bool _isShortDramaFromMetadata = false;
  bool _autoDetectedPortraitVideo = false;
  bool? _shortDramaModeOverride;
  bool _isShortDramaCleanMode = false;
  double? _detectedVideoAspectRatio;
  List<VodItem> _shortDramaQueue = const [];
  int _shortDramaQueueIndex = 0;
  bool _isLoadingShortDramaQueue = false;
  int _shortDramaSwitchSeq = 0;
  final Set<String> _inFlightShortDramaPrefetchKeys = {};
  int? _nextDramaCountdownSec;
  KineoShellScope? _shellScope;
  bool _lastReportedShellImmersive = false;

  // Auto skip intro / outro state (persisted per series / media key)
  SkipIntroOutroConfig _skipConfig = SkipIntroOutroConfig.empty;
  bool _introSkippedThisEpisode = false;
  bool _outroSkippedThisEpisode = false;
  bool _suppressOutroSkipThisEpisode = false;
  bool _skipIntroPillDismissed = false;
  int? _outroCountdownSec;
  bool _showPlaybackCompletedOverlay = false;

  // Persisted player preferences (subtitle style, audio/video DSP, loop mode, etc.)
  PlayerPreferences _prefs = PlayerPreferences.defaults;

  // Screen lock, zoom, AB-loop, sleep timer & playback tools state
  bool _isLocked = false;
  double _pinchZoomScale = 1.0;
  double? _speedBeforeLongPress;
  int? _abLoopStartMs;
  int? _abLoopEndMs;
  bool _sleepAtEndOfEpisode = false;
  final ValueNotifier<int> _sleepRemainingSecNotifier = ValueNotifier<int>(0);
  bool _showStatsOverlay = false;
  bool _isAlwaysOnTop = false;
  bool _isDesktopMiniWindow = false;
  bool _isBackgroundAudioMode = false;
  bool _isInPipMode = false;
  bool _isInPageMiniPlayerVisible = false;
  bool _miniPlayerDismissed = false;
  bool _lastEmbeddedIsWide = false;
  bool _lastStageCompact = false;
  bool _showCellularWarning = false;
  bool _cellularWarningAcceptedThisSession = false;
  double _screenBrightness = 0.5;
  bool _didAdjustBrightness = false;
  bool _wasPlayingBeforeAudioInterruption = false;
  int _lastNowPlayingSyncMs = 0;
  String _liveChannelDigitsBuffer = '';
  bool _isLiveCatchupPlaying = false;
  String _liveCatchupProgramTitle = '';
  String _secondarySubTrackId = 'no';
  List<NativeEdrTrack> _nativeEdrAudioTracks = const [];
  List<NativeEdrTrack> _nativeEdrSubtitleTracks = const [];
  late final SubtitleService _subtitleService;
  late final CastService _castService;
  PlayerTechStats _techStats = PlayerTechStats.empty;
  List<PlayerChapter> _chapters = const [];
  DlnaDevice? _activeCastDevice;
  bool _isCasting = false;
  StreamSubscription<bool>? _pipSub;
  StreamSubscription<PlatformMediaCommand>? _mediaCmdSub;

  PlatformMediaBridge get _bridge =>
      widget.platformBridge ?? PlatformMediaBridge.instance;

  // Episode stream pre-resolution in-memory cache + in-flight request coalescing
  final Map<String, PlayableStream> _preResolvedStreams = {};
  final Map<String, Future<PlayableStream>> _inFlightPreResolves = {};

  late int _routeIndex;
  late int _episodeIndex;
  int _pendingSeekMs = 0;
  List<StreamVariant> _variants = const [];
  int _selectedVariantIndex = 0;
  String? _activeProxyToken;
  bool _isProxyAccelerated = false;
  bool _hasReceivedValidPlayback = false;
  bool _retriedDirectWithoutProxy = false;
  int _autoFallbackStep = 0;
  int? _mpvVideoWidth;
  int? _mpvVideoHeight;
  double? _mpvVideoFps;
  bool _isPollingLiveMetrics = false;

  // Live state
  late int _liveGroupIndex;
  late int _liveChannelIndex;
  late int _liveLineIndex;
  EpgChannelSchedule? _liveEpgSchedule;
  Map<String, LiveLineProbeResult> _liveLineProbes = const {};
  bool _isProbingLiveLines = false;

  // External cloud subtitles state
  List<kineo_models.SubtitleTrack> _externalSubtitles = const [];
  bool _isLoadingExternalSubtitles = false;
  String _activeExternalSubUrl = '';
  bool _userChangedSubtitleTrack = false;

  // Playback telemetry
  bool _isPlaying = false;
  bool _isBuffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  final ValueNotifier<Duration> _bufferedPositionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  Duration get _bufferedPosition => _bufferedPositionNotifier.value;
  set _bufferedPosition(Duration d) => _bufferedPositionNotifier.value = d;
  final DanmakuCanvasController _danmakuCanvasController =
      DanmakuCanvasController();
  SleepTimerMode _sleepTimerMode = SleepTimerMode.off;
  double _bufferingPercent = 0.0;
  double _proxySpeedBps = 0.0;
  final ValueNotifier<Duration> _danmakuPositionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> _osdPositionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<double?> _seekPreviewSecNotifier =
      ValueNotifier<double?>(null);
  final ValueNotifier<int> _telemetryNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> _liveMetricsNotifier = ValueNotifier<int>(0);
  final ValueNotifier<double> _volumeNotifier = ValueNotifier<double>(100.0);
  final ValueNotifier<bool> _osdVisibleNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<String> _hudHintNotifier = ValueNotifier<String>('');
  String _lastTelemetrySnapshot = '';
  String _lastLiveMetricsSnapshot = '';
  String _lastPersistedProgressKey = '';
  int _lastPersistedPosMs = -1;
  int _lastOsdPositionPushMs = 0;
  int _lastHoverWakeMs = 0;
  Offset? _lastHoverPosition;
  Window? _observedDesktopWindow;
  ListenerId? _desktopWindowListenerId;
  double get _volume => _volumeNotifier.value;
  set _volume(double v) => _volumeNotifier.value = v;
  double _lastNonZeroVolume = 100.0;
  double _speed = 1.0;
  String _aspectMode = 'fit';
  bool _isDesktopFullscreen = false;
  bool _enteredDesktopFullscreen = false;
  bool _isDraggingSlider = false;

  // Smooth route transition & deferred native/vod initialization state
  ModalRoute<dynamic>? _modalRoute;
  KeyEvent? _lastHandledHardwareKeyEvent;
  Animation<double>? _routeAnimation;
  bool _routeTransitionSettled = false;
  bool _hadEntranceAnimation = false;
  Timer? _routeTransitionFallbackTimer;
  bool _nativePlayerInitialized = false;
  bool _isLoadingVodDetail = false;
  int _vodDetailLoadSeq = 0;

  // Resolve & UI state
  int _loadSeq = 0;
  bool _isResolving = true;
  String _resolvingHint = '正在解析播放地址...';
  String _qualityLabel = '';
  String _errorMessage = '';
  bool _needsCloudAuth = false;
  bool get _showOsd => _osdVisibleNotifier.value;
  set _showOsd(bool v) => _osdVisibleNotifier.value = v;

  // Danmaku state (ported from moontv-desktop)
  DanmakuSettings _danmakuSettings = DanmakuSettings.defaults;
  bool _danmakuVisible = true;
  bool _danmakuMatching = false;
  int _danmakuMatchSeq = 0;
  DanmakuLoadedInfo? _danmakuInfo;
  List<DanmakuRenderItem> _danmakuItems = const [];
  DanmakuHeatmapData? _danmakuHeatmap;
  bool _heatmapDurationSynced = false;
  String _danmakuStatusNote = '';
  String _danmakuToast = '';
  Timer? _danmakuToastTimer;
  Timer? _danmakuSaveDebounce;

  // Dolby Vision dual-engine (Apple native AVPlayerLayer EDR + cross-platform GPU shader)
  static const MethodChannel _nativeEdrChannel = MethodChannel(
    'com.kineo.app/native_edr_channel',
  );
  static const String _nativeEdrViewType = 'com.kineo.app/native_edr_view';

  DoviEnginePreference _doviPref = DoviEnginePreference.auto;
  ActiveDoviEngine _activeDoviEngine = ActiveDoviEngine.none;
  bool _isNativeEdrActive = false;
  bool _nativeEdrFailed = false;
  String? _doviContainer;
  int? _doviContainerProfile;
  String? _activeStreamUrl;
  Map<String, String> _activeStreamHeaders = const {};
  String? _mpvColorMatrix;
  String? _mpvColorLevels;
  String? _mpvPrimaries;
  String? _mpvGamma;
  String? _mpvPixelFormat;
  String? _mpvHwPixelFormat;
  bool _hasMpvVideoParams = false;
  bool? _libplaceboVfSupported;
  bool _libplaceboVfActive = false;
  bool _doviCopyHwdecActive = false;
  bool _latchedDoviRpuStream = false;
  String? _doviShaderCacheDir;
  String? _appliedDoviShaderKey;
  Directory? _doviShaderDir;
  Timer? _nativeEdrTimeoutTimer;
  Future<void> _doviSyncQueue = Future<void>.value();

  bool get _isApple => !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  bool get _isDesktop =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);
  bool get _isMobile => !kIsWeb && (Platform.isIOS || Platform.isAndroid);

  bool get _isImmersive =>
      widget.isLiveMode ||
      _isDesktopFullscreen ||
      _isTheaterFullscreen ||
      _isMobileFullscreen;

  /// Whether timeline seeking, progress bar, and speed controls apply
  /// (standard VOD playback as well as live EPG catch-up replay).
  bool get _supportsTimelineSeek => !widget.isLiveMode || _isLiveCatchupPlaying;

  bool get _isShortDramaCandidate =>
      !widget.isLiveMode &&
      (widget.isShortDrama ||
          _isShortDramaFromMetadata ||
          _autoDetectedPortraitVideo);

  bool get _isShortDramaMode =>
      !widget.isLiveMode && (_shortDramaModeOverride ?? _isShortDramaCandidate);

  bool get _hasPrevShortDrama =>
      _isShortDramaMode && _shortDramaQueueIndex > 0;

  bool get _hasNextShortDrama =>
      _isShortDramaMode &&
      _shortDramaQueueIndex + 1 < _shortDramaQueue.length;

  VodItem? get _prevShortDrama =>
      _hasPrevShortDrama ? _shortDramaQueue[_shortDramaQueueIndex - 1] : null;

  VodItem? get _nextShortDrama =>
      _hasNextShortDrama ? _shortDramaQueue[_shortDramaQueueIndex + 1] : null;

  void _initShortDramaQueue() {
    if (widget.isLiveMode || _activeVod == null) return;
    final active = _activeVod!;
    if (widget.shortDramaQueue.isEmpty) {
      _shortDramaQueue = [active];
      _shortDramaQueueIndex = 0;
      return;
    }
    final deduped = <VodItem>[];
    final seenKeys = <String>{};
    var resolvedIndex = -1;
    final preferredIdx = widget.initialShortDramaQueueIndex
        .clamp(0, widget.shortDramaQueue.length - 1);
    for (var i = 0; i < widget.shortDramaQueue.length; i++) {
      final item = widget.shortDramaQueue[i];
      if (!seenKeys.add(item.vodKey)) continue;
      if (item.vodKey == active.vodKey ||
          (resolvedIndex == -1 && i == preferredIdx)) {
        resolvedIndex = deduped.length;
        deduped.add(active);
      } else {
        deduped.add(item);
      }
    }
    if (resolvedIndex == -1) {
      deduped.insert(0, active);
      resolvedIndex = 0;
    }
    _shortDramaQueue = deduped;
    _shortDramaQueueIndex = resolvedIndex;
  }

  Future<void> _ensureShortDramaRecommendations({
    bool forceRefresh = false,
  }) async {
    if (widget.isLiveMode || !_isShortDramaMode || _isLoadingShortDramaQueue) {
      return;
    }
    if (!forceRefresh &&
        _shortDramaQueue.length - 1 - _shortDramaQueueIndex > 2) {
      return;
    }
    if (widget.sourceManager.duanjuSources.isEmpty) return;

    if (mounted) {
      setState(() => _isLoadingShortDramaQueue = true);
    } else {
      _isLoadingShortDramaQueue = true;
    }
    try {
      var list = await widget.sourceManager.loadDuanjuRecommends(
        limit: 24,
        forceRefresh: forceRefresh,
        allowNetworkProbe: false,
      );
      if (list.isEmpty && mounted) {
        list = await widget.sourceManager.loadDuanjuRecommends(
          limit: 24,
          forceRefresh: forceRefresh,
          allowNetworkProbe: true,
        );
      }
      if (!mounted) return;
      final existingKeys = _shortDramaQueue.map((e) => e.vodKey).toSet();
      final existingTitles = _shortDramaQueue
          .map((e) => TitleCleaner.normalizeKey(TitleCleaner.cleanTitle(e.title)))
          .where((k) => k.isNotEmpty)
          .toSet();
      final nextQueue = List<VodItem>.from(_shortDramaQueue);
      for (final item in list) {
        final normTitle =
            TitleCleaner.normalizeKey(TitleCleaner.cleanTitle(item.title));
        if (!existingKeys.add(item.vodKey)) continue;
        if (normTitle.isNotEmpty && !existingTitles.add(normTitle)) continue;
        nextQueue.add(item);
      }
      setState(() {
        _shortDramaQueue = nextQueue;
        _isLoadingShortDramaQueue = false;
      });
      _maybePreloadNextShortDramaDetail();
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingShortDramaQueue = false);
      }
    }
  }

  void _maybePreloadNextShortDramaDetail() {
    if (widget.isLiveMode ||
        widget.debugDisableNativePlayer ||
        !_isShortDramaMode ||
        !_hasNextShortDrama) {
      return;
    }
    final nextIdx = _shortDramaQueueIndex + 1;
    final nextVod = _shortDramaQueue[nextIdx];
    if (nextVod.playSources.isNotEmpty) return;
    if (!_inFlightShortDramaPrefetchKeys.add(nextVod.vodKey)) return;
    unawaited(
      widget.sourceManager
          .loadDetail(nextVod, expandPanShares: true)
          .then((loaded) {
        if (!mounted) return;
        if (nextIdx < _shortDramaQueue.length &&
            _shortDramaQueue[nextIdx].vodKey == nextVod.vodKey &&
            loaded.playSources.isNotEmpty) {
          _shortDramaQueue[nextIdx] = loaded;
        }
      }).catchError((_) {}).whenComplete(() {
        _inFlightShortDramaPrefetchKeys.remove(nextVod.vodKey);
      }),
    );
  }

  void _cancelNextDramaCountdown() {
    _nextDramaCountdownTimer?.cancel();
    _nextDramaCountdownTimer = null;
    if (_nextDramaCountdownSec != null && mounted) {
      setState(() => _nextDramaCountdownSec = null);
    } else {
      _nextDramaCountdownSec = null;
    }
  }

  void _startNextDramaCountdown() {
    if (!mounted || !_isShortDramaMode || !_hasNextShortDrama) return;
    _nextDramaCountdownTimer?.cancel();
    setState(() {
      _nextDramaCountdownSec = 5;
      _showPlaybackCompletedOverlay = false;
    });
    _nextDramaCountdownTimer = Timer.periodic(
      const Duration(seconds: 1),
      (timer) {
        if (!mounted || !_hasNextShortDrama) {
          timer.cancel();
          _nextDramaCountdownTimer = null;
          return;
        }
        final remaining = (_nextDramaCountdownSec ?? 1) - 1;
        if (remaining <= 0) {
          timer.cancel();
          _nextDramaCountdownTimer = null;
          setState(() => _nextDramaCountdownSec = null);
          unawaited(_switchToShortDramaAt(_shortDramaQueueIndex + 1));
        } else {
          setState(() => _nextDramaCountdownSec = remaining);
        }
      },
    );
  }

  void _replayCurrentEpisode() {
    _cancelNextDramaCountdown();
    setState(() => _showPlaybackCompletedOverlay = false);
    _resetEpisodeSkipGuards();
    _pushLivePosition(
      Duration.zero,
      forceOsd: true,
      checkAutoSkip: false,
    );
    unawaited(_seekToPosition(Duration.zero));
    if (_isNativeEdrActive) {
      unawaited(
        _nativeEdrChannel.invokeMethod<void>('play').catchError((_) {}),
      );
    } else {
      unawaited(_player?.play());
    }
  }

  Future<void> _switchToShortDramaAt(
    int targetIndex, {
    bool forceReload = false,
  }) async {
    if (!mounted ||
        widget.isLiveMode ||
        targetIndex < 0 ||
        targetIndex >= _shortDramaQueue.length ||
        (!forceReload && targetIndex == _shortDramaQueueIndex)) {
      return;
    }
    _cancelNextDramaCountdown();
    _persistWatchProgress(updateUi: false, force: true);

    final prevIdx = _shortDramaQueueIndex;
    final target = _shortDramaQueue[targetIndex];
    final seq = ++_shortDramaSwitchSeq;
    final cleanTitle = TitleCleaner.cleanTitle(target.title);
    final displayTitle = cleanTitle.isNotEmpty ? cleanTitle : target.title.trim();
    final storage = widget.sourceManager.storage;
    final history =
        storage.isInitialized ? storage.findWatchHistoryForVod(target) : null;

    var initRouteIdx = history?.routeIndex ?? 0;
    var initEpIdx = history?.episodeIndex ?? 0;
    var initPosMs = history?.positionMs ?? 0;
    if (target.playSources.isNotEmpty) {
      final synced = history != null
          ? PlayRecordMatcher.resolveSyncedResume(history, target)
          : null;
      if (synced != null) {
        initRouteIdx = synced.routeIndex;
        initEpIdx = synced.episodeIndex;
        initPosMs = synced.positionMs;
      } else {
        initRouteIdx = initRouteIdx.clamp(0, target.playSources.length - 1);
        final eps = target.playSources[initRouteIdx].episodes;
        initEpIdx = eps.isEmpty ? 0 : initEpIdx.clamp(0, eps.length - 1);
        initPosMs = 0;
      }
    }

    final needsDetail = target.playSources.isEmpty;
    setState(() {
      _shortDramaQueueIndex = targetIndex;
      _activeVod = target;
      _routeIndex = initRouteIdx;
      _episodeIndex = initEpIdx;
      _pendingSeekMs = initPosMs;
      _meta = null;
      _isShortDramaFromMetadata = true;
      _autoDetectedPortraitVideo = false;
      _detectedVideoAspectRatio = null;
      _showPlaybackCompletedOverlay = false;
      _errorMessage = '';
      _needsCloudAuth = false;
      _isLoadingVodDetail = needsDetail;
      _isResolving = needsDetail || !widget.debugDisableNativePlayer;
      _resolvingHint = needsDetail
          ? '正在加载「$displayTitle」剧集...'
          : '正在加载视频流...';
      _resetEpisodeSkipGuards();
      _resetPlaybackPosition();
      _duration = widget.debugDisableNativePlayer &&
              widget.debugInitialDurationMs > 0
          ? Duration(milliseconds: widget.debugInitialDurationMs)
          : Duration.zero;
      _syncVodLocalState();
    });

    final hintPrefix = targetIndex > prevIdx
        ? '连刷下一部'
        : (targetIndex < prevIdx ? '返回上一部' : '正在播放');
    _showHudHint('$hintPrefix：$displayTitle');

    if (_shortDramaQueue.length - 1 - _shortDramaQueueIndex <= 2) {
      unawaited(_ensureShortDramaRecommendations());
    }

    if (!needsDetail) {
      _maybePreloadNextShortDramaDetail();
      if (!widget.debugDisableNativePlayer) {
        unawaited(_loadCurrentMedia());
      }
      return;
    }

    try {
      final loaded = await widget.sourceManager.loadDetail(
        target,
        expandPanShares: true,
      );
      if (!mounted || seq != _shortDramaSwitchSeq) return;
      if (targetIndex < _shortDramaQueue.length &&
          _shortDramaQueue[targetIndex].vodKey == target.vodKey) {
        _shortDramaQueue[targetIndex] = loaded;
      }
      final synced = history != null && loaded.playSources.isNotEmpty
          ? PlayRecordMatcher.resolveSyncedResume(history, loaded)
          : null;
      var nextRouteIdx = synced?.routeIndex ?? 0;
      var nextEpIdx = synced?.episodeIndex ?? 0;
      var nextPosMs = synced?.positionMs ?? 0;
      if (loaded.playSources.isNotEmpty) {
        nextRouteIdx = nextRouteIdx.clamp(0, loaded.playSources.length - 1);
        final eps = loaded.playSources[nextRouteIdx].episodes;
        nextEpIdx = eps.isEmpty ? 0 : nextEpIdx.clamp(0, eps.length - 1);
      }

      setState(() {
        _activeVod = loaded;
        _routeIndex = nextRouteIdx;
        _episodeIndex = nextEpIdx;
        _pendingSeekMs = nextPosMs;
        _isLoadingVodDetail = false;
        _syncVodLocalState();
        if (loaded.playSources.isEmpty) {
          _isResolving = false;
          _errorMessage = '「$displayTitle」暂无可播放线路，可点击下方「换源」或「连刷下一部」';
          _showOsd = true;
        } else if (widget.debugDisableNativePlayer) {
          _isResolving = false;
        }
      });

      _maybePreloadNextShortDramaDetail();
      if (loaded.playSources.isNotEmpty && !widget.debugDisableNativePlayer) {
        unawaited(_loadCurrentMedia());
      }
    } catch (_) {
      if (!mounted || seq != _shortDramaSwitchSeq) return;
      setState(() {
        _isLoadingVodDetail = false;
        _isResolving = false;
        _errorMessage = '加载「$displayTitle」失败，可点击「重试」或「连刷下一部」';
        _showOsd = true;
      });
    }
  }

  void _updateVideoAspectOrientation({
    int? width,
    int? height,
    double? aspect,
    int? rotate,
    bool notify = true,
  }) {
    if (widget.isLiveMode) return;
    double? effectiveAspect;
    final rotatedQuarter = rotate != null && (rotate.abs() % 180 == 90);
    if (width != null && width > 0 && height != null && height > 0) {
      effectiveAspect = rotatedQuarter ? (height / width) : (width / height);
    } else if (aspect != null && aspect.isFinite && aspect > 0.1) {
      effectiveAspect = rotatedQuarter ? (1.0 / aspect) : aspect;
    }
    if (effectiveAspect == null) return;

    final wasShortDrama = _isShortDramaMode;
    final isPortrait = effectiveAspect < 0.85;
    final prevAspect = _detectedVideoAspectRatio;
    _detectedVideoAspectRatio = effectiveAspect;
    if (isPortrait) {
      _autoDetectedPortraitVideo = true;
    }
    final aspectChanged =
        prevAspect == null || (prevAspect - effectiveAspect).abs() > 0.04;
    if (notify && mounted && (wasShortDrama != _isShortDramaMode || aspectChanged)) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    final storage = widget.sourceManager.storage;
    _subtitleService = SubtitleService(storage: storage);
    _castService = CastService();
    if (storage.isInitialized) {
      _speed = storage.defaultSpeed;
      _aspectMode = storage.aspectRatioMode;
      _danmakuSettings = storage.getDanmakuSettings();
      _danmakuVisible = _danmakuSettings.enabled;
      _prefs = storage.getPlayerPreferences();
      _autoNextEpisode = _prefs.autoNextEpisode;
    }
    _activeVod = widget.vod;
    _meta = widget.initialMeta;
    _routeIndex = widget.initialRouteIndex;
    _episodeIndex = widget.initialEpisodeIndex;
    _pendingSeekMs = widget.initialPositionMs;
    _liveGroupIndex = widget.initialLiveGroupIndex;
    _liveChannelIndex = widget.initialLiveChannelIndex;
    _liveLineIndex = widget.initialLiveLineIndex;

    final needsVodDetailLoad = !widget.isLiveMode && widget.vodLoader != null;
    _isLoadingVodDetail = needsVodDetailLoad;

    if (!widget.isLiveMode) {
      _isShortDramaFromMetadata = widget.isShortDrama ||
          widget.shortDramaQueue.length > 1 ||
          (widget.resumeHistory?.isShortDrama ?? false) ||
          (_activeVod != null &&
              (widget.sourceManager.isDuanjuSiteKey(_activeVod!.siteKey) ||
                  DuanjuEngine.isDuanjuVod(_activeVod!)));
      _initShortDramaQueue();
    }

    if (!widget.isLiveMode && _activeVod != null) {
      _syncVodLocalState();
      if (!_isShortDramaMode) {
        unawaited(_scrapeMetadataForCurrentVod(fromInitState: true));
      } else {
        if (_shortDramaQueue.length <= 1) {
          unawaited(_ensureShortDramaRecommendations());
        } else {
          _maybePreloadNextShortDramaDetail();
        }
      }
    }

    if (needsVodDetailLoad) {
      final resumePan = widget.resumeHistory?.panProvider.trim() ?? '';
      final isPanHistory = resumePan.isNotEmpty ||
          (widget.resumeHistory?.shareUrl.trim().isNotEmpty ?? false);
      _isResolving = true;
      _resolvingHint =
          isPanHistory ? '正在加载网盘剧集目录...' : '正在获取影片剧集信息...';
      _qualityLabel = resumePan == 'baidu'
          ? '自动'
          : (isPanHistory ? '4K 原画' : '直链');
      unawaited(_loadDeferredVodDetail(fromInitState: true));
    } else if (widget.debugDisableNativePlayer) {
      _isResolving = false;
      if (widget.debugInitialDurationMs > 0) {
        _duration = Duration(milliseconds: widget.debugInitialDurationMs);
        if (widget.initialPositionMs > 0) {
          final initPos = Duration(
            milliseconds:
                widget.initialPositionMs.clamp(0, widget.debugInitialDurationMs),
          );
          _position = initPos;
          _osdPositionNotifier.value = initPos;
          _danmakuPositionNotifier.value = initPos;
          _pendingSeekMs = 0;
        }
        if (!widget.isLiveMode) {
          _maybeApplyAutoSkip(_position, fromDurationReady: true);
        }
      }
      if (widget.debugInitialErrorMessage.isNotEmpty) {
        _errorMessage = widget.debugInitialErrorMessage;
        _showOsd = true;
      }
      if ((widget.debugInitialVideoWidth ?? 0) > 0 &&
          (widget.debugInitialVideoHeight ?? 0) > 0) {
        _mpvVideoWidth = widget.debugInitialVideoWidth;
        _mpvVideoHeight = widget.debugInitialVideoHeight;
        if (!widget.isLiveMode) {
          _updateVideoAspectOrientation(
            width: _mpvVideoWidth,
            height: _mpvVideoHeight,
            notify: false,
          );
        }
      }
      if (widget.isLiveMode) {
        if ((widget.debugInitialVideoFps ?? 0) > 0) {
          _mpvVideoFps = widget.debugInitialVideoFps;
        }
      }
      if (widget.isLiveMode &&
          widget.liveEpgUrl.isNotEmpty &&
          _currentLiveChannel != null) {
        unawaited(_loadLiveChannelEpg(_currentLiveChannel!, _loadSeq));
      }
    } else {
      _isResolving = true;
      final ep = _currentEpisode;
      _resolvingHint = widget.isLiveMode
          ? '正在连接直播流...'
          : (ep?.panProvider == 'baidu'
              ? '正在解析百度网盘...'
              : ((ep?.isPanLink ?? false) ? '正在解析网盘视频...' : '正在加载视频流...'));
      if (!widget.isLiveMode) {
        unawaited(_preResolveInitialEpisodeIfReady());
      }
    }

    if (_isApple && !widget.debugDisableNativePlayer) {
      _nativeEdrChannel.setMethodCallHandler(_handleNativeEdrMethodCall);
    }
    if (widget.isLiveMode) {
      _enterImmersiveIfMobile();
    }
    _bindDesktopWindowListener();

    if (!widget.isLiveMode) {
      _pageScrollController.addListener(_onPageScroll);
    }

    if (!widget.debugDisableNativePlayer || widget.platformBridge != null) {
      _pipSub = _bridge.onPipModeChanged.listen((inPip) {
        if (!mounted || _isInPipMode == inPip) return;
        setState(() {
          _isInPipMode = inPip;
          if (inPip) _showOsd = false;
        });
      });
      _mediaCmdSub = _bridge.onMediaCommand.listen(_handlePlatformMediaCommand);
      if (!widget.debugDisableNativePlayer) {
        unawaited(
          _bridge.getBrightness().then((b) {
            if (mounted) _screenBrightness = b;
          }),
        );
      } else if (_prefs.cellularWarningEnabled &&
          !_cellularWarningAcceptedThisSession) {
        unawaited(
          _bridge.getNetworkType().then((netType) {
            if (mounted && netType == 'cellular') {
              setState(() => _showCellularWarning = true);
            }
          }),
        );
      }
    }

    HardwareKeyboard.instance.addHandler(_handleHardwareKeyFallback);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestPlayerKeyboardFocus();
    });
    _scheduleOsdAutoHide();
  }

  /// Lazily creates the native `libmpv` [Player] & OpenGL/Metal/Vulkan
  /// [VideoController] only after the incoming route transition finishes so
  /// synchronous `mpv_initialize` and EGL/render-context creation never stall
  /// the page animation on frame 0.
  void _ensureNativePlayerInitialized() {
    if (_nativePlayerInitialized || widget.debugDisableNativePlayer) return;
    _nativePlayerInitialized = true;
    ensureLoopbackNoProxy();
    final storage = widget.sourceManager.storage;
    final hwDecode = storage.isInitialized ? storage.hardwareDecode : true;
    final player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 64 * 1024 * 1024,
        protocolWhitelist: kMpvProtocolWhitelist,
      ),
    );
    _player = player;
    _videoController = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: hwDecode,
        hwdec: _preferredMpvHwdec(hwDecode),
      ),
    );
    _mpvTuningFuture = _configureNativeMpv(
      hardwareDecode: hwDecode,
    );
    _bindPlayerStreams();
    if (!widget.isLiveMode && _progressSaveTimer == null) {
      _progressSaveTimer = Timer.periodic(
        const Duration(seconds: 10),
        (_) => _persistWatchProgress(updateUi: false),
      );
    }
    if (widget.isLiveMode && _liveMetricsTimer == null) {
      _liveMetricsTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_pollLiveStreamMetrics()),
      );
    }
  }

  /// Starts stateless network stream resolution while the route animation is
  /// still running so the stream URL is often ready the moment the page lands.
  Future<void> _preResolveInitialEpisodeIfReady() async {
    if (widget.isLiveMode ||
        widget.debugDisableNativePlayer ||
        _isLoadingVodDetail) {
      return;
    }
    final ep = _currentEpisode;
    final vod = _activeVod;
    if (ep == null || vod == null) return;
    final localCachedPath = widget.sourceManager.downloadManager
        .findCompletedLocalPath(vod.vodKey, _episodeIndex);
    if (localCachedPath != null && localCachedPath.isNotEmpty) return;
    final isLocalFileUrl = ep.url.startsWith('/') ||
        ep.url.startsWith('file://') ||
        (ep.url.length > 2 && ep.url[1] == ':');
    if (!isLocalFileUrl &&
        _prefs.cellularWarningEnabled &&
        !_cellularWarningAcceptedThisSession) {
      return;
    }
    final key = _episodeStreamCacheKey(_routeIndex, _episodeIndex, ep);
    if (_preResolvedStreams.containsKey(key) ||
        _inFlightPreResolves.containsKey(key)) {
      return;
    }
    final future = widget.sourceManager.resolveEpisodeStream(ep);
    _inFlightPreResolves[key] = future;
    unawaited(
      future.then((stream) {
        if (!mounted) return;
        if (_preResolvedStreams.length >= 6) {
          _preResolvedStreams.remove(_preResolvedStreams.keys.first);
        }
        _preResolvedStreams[key] = stream;
      }).catchError((_) {
        // `_loadCurrentMedia` awaits `future` or retries cleanly so errors surface.
      }).whenComplete(() {
        if (identical(_inFlightPreResolves[key], future)) {
          _inFlightPreResolves.remove(key);
        }
      }),
    );
  }

  /// Resolves full VOD episodes (CMS detail or cloud-drive share expansion)
  /// asynchronously inside [PlayerPage] so tapping history / play enters the
  /// player immediately with zero pre-navigation freeze.
  Future<void> _loadDeferredVodDetail({bool fromInitState = false}) async {
    final loader = widget.vodLoader;
    if (loader == null) return;
    final seq = ++_vodDetailLoadSeq;
    if (!fromInitState && mounted) {
      setState(() {
        _isLoadingVodDetail = true;
        _isResolving = true;
        _errorMessage = '';
        _needsCloudAuth = false;
        _resolvingHint = '正在获取影片剧集信息...';
      });
    }
    try {
      final loaded = await loader();
      if (!mounted || seq != _vodDetailLoadSeq) return;

      final storage = widget.sourceManager.storage;
      final history = widget.resumeHistory ??
          (storage.isInitialized
              ? storage.findWatchHistoryForVod(loaded)
              : null);
      final synced = history != null && loaded.playSources.isNotEmpty
          ? PlayRecordMatcher.resolveSyncedResume(history, loaded)
          : null;

      var nextRouteIdx = synced?.routeIndex ?? _routeIndex;
      var nextEpIdx = synced?.episodeIndex ?? _episodeIndex;
      var nextPosMs = synced?.positionMs ?? _pendingSeekMs;
      if (loaded.playSources.isNotEmpty) {
        nextRouteIdx = nextRouteIdx.clamp(0, loaded.playSources.length - 1);
        final eps = loaded.playSources[nextRouteIdx].episodes;
        nextEpIdx = eps.isEmpty ? 0 : nextEpIdx.clamp(0, eps.length - 1);
      } else {
        nextRouteIdx = 0;
        nextEpIdx = 0;
      }

      setState(() {
        _activeVod = loaded;
        if (_shortDramaQueueIndex >= 0 &&
            _shortDramaQueueIndex < _shortDramaQueue.length &&
            _shortDramaQueue[_shortDramaQueueIndex].vodKey == loaded.vodKey) {
          _shortDramaQueue[_shortDramaQueueIndex] = loaded;
        }
        _routeIndex = nextRouteIdx;
        _episodeIndex = nextEpIdx;
        _pendingSeekMs = nextPosMs;
        _isLoadingVodDetail = false;
        if (widget.sourceManager.isDuanjuSiteKey(loaded.siteKey) ||
            DuanjuEngine.isDuanjuVod(loaded)) {
          _isShortDramaFromMetadata = true;
        }
        _syncVodLocalState();
        if (loaded.playSources.isEmpty) {
          _isResolving = false;
          _errorMessage = '未能获取到可播放剧集，请重试或在右侧「换源」搜索其他片源';
          _showOsd = true;
        } else if (widget.debugDisableNativePlayer) {
          _isResolving = false;
        }
      });

      if (_isShortDramaMode) {
        if (_shortDramaQueue.length <= 1) {
          unawaited(_ensureShortDramaRecommendations());
        } else {
          _maybePreloadNextShortDramaDetail();
        }
      }
      if (loaded.playSources.isNotEmpty && !widget.debugDisableNativePlayer) {
        if (_routeTransitionSettled) {
          unawaited(_loadCurrentMedia());
        } else {
          unawaited(_preResolveInitialEpisodeIfReady());
        }
      }
    } catch (_) {
      if (!mounted || seq != _vodDetailLoadSeq) return;
      setState(() {
        _isLoadingVodDetail = false;
        _isResolving = false;
        _errorMessage = '加载影片剧集失败，请重试或在右侧「换源」搜索其他片源';
        _showOsd = true;
      });
    }
  }

  void _handlePlatformMediaCommand(PlatformMediaCommand cmd) {
    if (!mounted) return;
    switch (cmd.type) {
      case PlatformMediaCommandType.play:
        if (!_isPlaying) {
          unawaited(_togglePlayOrPause());
        }
      case PlatformMediaCommandType.pause:
        if (_isPlaying) {
          unawaited(_togglePlayOrPause());
        }
      case PlatformMediaCommandType.togglePlayPause:
        unawaited(_togglePlayOrPause());
      case PlatformMediaCommandType.next:
        if (widget.isLiveMode) {
          _switchLiveChannelDelta(1);
        } else if (_hasNextEpisode) {
          _playEpisode(_episodeIndex + 1, seekMs: 0);
        }
      case PlatformMediaCommandType.previous:
        if (widget.isLiveMode) {
          _switchLiveChannelDelta(-1);
        } else if (_hasPrevEpisode) {
          _playEpisode(_episodeIndex - 1, seekMs: 0);
        }
      case PlatformMediaCommandType.seekTo:
        final ms = cmd.positionMs;
        if (ms != null && _supportsTimelineSeek) {
          final target = Duration(milliseconds: ms);
          _handleManualSeekTo(target);
          _pushLivePosition(target, forceOsd: true, checkAutoSkip: false);
          unawaited(_seekToPosition(target));
        }
      case PlatformMediaCommandType.audioBecomingNoisy:
        if (_isPlaying) {
          unawaited(_togglePlayOrPause());
        }
        _showHudHint('音频设备已断开，已自动暂停');
      case PlatformMediaCommandType.audioInterruptionBegan:
        _wasPlayingBeforeAudioInterruption = _isPlaying;
        if (_isPlaying) {
          unawaited(_togglePlayOrPause());
        }
      case PlatformMediaCommandType.audioInterruptionEnded:
        if (_wasPlayingBeforeAudioInterruption && !_isPlaying) {
          _wasPlayingBeforeAudioInterruption = false;
          unawaited(_togglePlayOrPause());
        }
    }
  }

  void _syncNowPlaying({bool force = false}) {
    if (widget.debugDisableNativePlayer && widget.platformBridge == null) {
      return;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!force && nowMs - _lastNowPlayingSyncMs < 1500) return;
    _lastNowPlayingSyncMs = nowMs;
    unawaited(
      _bridge.updateNowPlaying(
        title: _displayTitle,
        artist: widget.isLiveMode
            ? (_liveEpgSchedule?.currentProgram?.title ?? '电视直播')
            : (_activeVod?.siteName ?? ''),
        album: _activeVod?.title ?? '',
        durationMs: _duration.inMilliseconds,
        positionMs: _position.inMilliseconds,
        isPlaying: _isPlaying,
        speed: _speed,
      ),
    );
  }

  void _syncWakelock(bool playing) {
    if (widget.debugDisableNativePlayer && widget.platformBridge == null) {
      return;
    }
    unawaited(_bridge.setWakelock(playing));
  }

  void _onPageScroll() {
    if (!mounted || widget.isLiveMode || _isImmersive) return;
    if (!_pageScrollController.hasClients) return;
    final offset = _pageScrollController.offset;
    final width = MediaQuery.sizeOf(context).width;
    final threshold = width >= 840 ? 480.0 : 240.0;
    if (offset <= 80.0 && _miniPlayerDismissed) {
      _miniPlayerDismissed = false;
    }
    final shouldShow = offset > threshold && !_miniPlayerDismissed;
    if (shouldShow != _isInPageMiniPlayerVisible) {
      setState(() => _isInPageMiniPlayerVisible = shouldShow);
    }
  }

  void _syncVodLocalState() {
    final vod = _activeVod;
    final storage = widget.sourceManager.storage;
    if (vod == null || !storage.isInitialized) return;
    _isFavorite = storage.isFavorite(vod.siteKey, vod.id);
    final hist = storage.findWatchHistoryForVod(vod);
    _episodeProgress = Map<String, kineo_models.EpisodeProgressEntry>.from(
      hist?.episodeProgress ?? const {},
    );
    _skipConfig = storage.getSkipIntroOutro(_skipMediaKey);
  }

  String get _skipMediaKey => _danmakuMediaKey;

  void _resetEpisodeSkipGuards() {
    _introSkippedThisEpisode = false;
    _outroSkippedThisEpisode = false;
    _suppressOutroSkipThisEpisode = false;
    _skipIntroPillDismissed = false;
    _outroCountdownTimer?.cancel();
    _outroCountdownTimer = null;
    _outroCountdownSec = null;
    _showPlaybackCompletedOverlay = false;
    _abLoopStartMs = null;
    _abLoopEndMs = null;
  }

  void _startOutroCountdown() {
    if (_outroCountdownTimer != null || !_hasNextEpisode) return;
    setState(() => _outroCountdownSec = 5);
    _outroCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      final cur = _outroCountdownSec;
      if (cur == null) {
        t.cancel();
        _outroCountdownTimer = null;
        return;
      }
      if (cur <= 1) {
        t.cancel();
        _outroCountdownTimer = null;
        setState(() => _outroCountdownSec = null);
        if (_hasNextEpisode) {
          _playEpisode(_episodeIndex + 1, seekMs: 0);
        }
      } else {
        setState(() => _outroCountdownSec = cur - 1);
      }
    });
  }

  void _cancelOutroCountdown() {
    _outroCountdownTimer?.cancel();
    _outroCountdownTimer = null;
    _suppressOutroSkipThisEpisode = true;
    if (_outroCountdownSec != null && mounted) {
      setState(() => _outroCountdownSec = null);
    }
  }

  void _saveSkipConfig(SkipIntroOutroConfig next) {
    setState(() => _skipConfig = next);
    final storage = widget.sourceManager.storage;
    final key = _skipMediaKey;
    if (storage.isInitialized && key.isNotEmpty) {
      unawaited(storage.saveSkipIntroOutro(key, next));
    }
  }

  bool _setCurrentPositionAsIntro() {
    if (widget.isLiveMode) return false;
    final posMs = _position.inMilliseconds;
    if (posMs < 1000) {
      _showHudHint('请先播放至片头结束位置后再设置');
      return false;
    }
    if (_duration.inMilliseconds > 0 &&
        posMs >= _duration.inMilliseconds - 5000) {
      _showHudHint('片头时间不能接近影片结尾');
      return false;
    }
    if (_skipConfig.hasOutro &&
        _duration.inMilliseconds > 0 &&
        posMs >= _duration.inMilliseconds - _skipConfig.outroMs - 5000) {
      _showHudHint('片头时间需早于片尾跳过位置');
      return false;
    }
    _introSkippedThisEpisode = true;
    _saveSkipConfig(_skipConfig.copyWith(enabled: true, introMs: posMs));
    _showHudHint('已设片头 ${formatPlaybackTime(posMs)}，下次自动跳过');
    return true;
  }

  bool _setCurrentPositionAsOutro() {
    if (widget.isLiveMode) return false;
    final durMs = _duration.inMilliseconds;
    final posMs = _position.inMilliseconds;
    if (durMs <= 0) {
      _showHudHint('请等待视频加载完成后再设置片尾');
      return false;
    }
    final outroMs = durMs - posMs;
    if (outroMs < 1000) {
      _showHudHint('当前已接近结尾，请退回至片尾开始处设置');
      return false;
    }
    if (_skipConfig.hasIntro && posMs <= _skipConfig.introMs + 5000) {
      _showHudHint('片尾位置需晚于片头时间');
      return false;
    }
    _suppressOutroSkipThisEpisode = true;
    _saveSkipConfig(_skipConfig.copyWith(enabled: true, outroMs: outroMs));
    _showHudHint('已设片尾（结尾前 ${formatPlaybackTime(outroMs)}），下集自动跳过');
    return true;
  }

  void _clearIntroSkip() {
    _saveSkipConfig(_skipConfig.copyWith(introMs: 0));
    _showHudHint('已清除片头时间');
  }

  void _clearOutroSkip() {
    _suppressOutroSkipThisEpisode = false;
    _outroSkippedThisEpisode = false;
    _saveSkipConfig(_skipConfig.copyWith(outroMs: 0));
    _showHudHint('已清除片尾时间');
  }

  void _toggleSkipIntroOutroEnabled(bool enabled) {
    _saveSkipConfig(_skipConfig.copyWith(enabled: enabled));
    _showHudHint(enabled ? '已开启自动跳过片头片尾' : '已关闭自动跳过片头片尾');
  }

  void _handleManualSeekTo(Duration target) {
    if (widget.isLiveMode) return;
    if (_skipConfig.hasIntro && target.inMilliseconds < _skipConfig.introMs) {
      _introSkippedThisEpisode = true;
    }
    final triggerMs = _skipConfig.outroTriggerMs(_duration.inMilliseconds);
    if (triggerMs != null) {
      if (target.inMilliseconds >= triggerMs) {
        _suppressOutroSkipThisEpisode = true;
      } else if (target.inMilliseconds < triggerMs - 3000) {
        _suppressOutroSkipThisEpisode = false;
        _outroSkippedThisEpisode = false;
      }
    }
  }

  void _maybeApplyAutoSkip(Duration pos, {bool fromDurationReady = false}) {
    if (widget.isLiveMode ||
        _isResolving ||
        _isDraggingSlider ||
        _pendingSeekMs > 0 ||
        _duration.inMilliseconds <= 0 ||
        !_skipConfig.enabled) {
      return;
    }

    if (!_introSkippedThisEpisode && _skipConfig.hasIntro) {
      final introMs = _skipConfig.introMs;
      if (introMs > 0 && introMs < _duration.inMilliseconds - 5000) {
        if (pos.inMilliseconds < introMs - 1000) {
          _introSkippedThisEpisode = true;
          final target = Duration(milliseconds: introMs);
          _pushLivePosition(target, forceOsd: true, checkAutoSkip: false);
          unawaited(_seekToPosition(target));
          _showHudHint('已自动跳过片头 (${formatPlaybackTime(introMs)})');
          return;
        } else if (pos.inMilliseconds >= introMs) {
          _introSkippedThisEpisode = true;
        }
      }
    }

    if (!fromDurationReady &&
        !_outroSkippedThisEpisode &&
        !_suppressOutroSkipThisEpisode &&
        _skipConfig.hasOutro &&
        (_isPlaying || widget.debugDisableNativePlayer)) {
      final triggerMs = _skipConfig.outroTriggerMs(_duration.inMilliseconds);
      if (triggerMs != null && pos.inMilliseconds >= triggerMs) {
        _outroSkippedThisEpisode = true;
        if (_hasNextEpisode && _autoNextEpisode &&
            _prefs.loopMode == PlayerLoopMode.list) {
          _startOutroCountdown();
        } else {
          _showHudHint('已到达片尾');
        }
      }
    }
  }

  String _resolveEffectivePosterUrl({
    VodItem? vod,
    MediaMeta? meta,
    WatchHistoryItem? existing,
  }) {
    final targetVod = vod ?? _activeVod;
    final targetMeta = meta ?? _meta;
    final vodPoster = PosterUrlSanitizer.sanitize(targetVod?.posterUrl ?? '');
    if (vodPoster.isNotEmpty) return vodPoster;
    final metaPoster = PosterUrlSanitizer.sanitize(targetMeta?.posterUrl ?? '');
    if (metaPoster.isNotEmpty) return metaPoster;
    return PosterUrlSanitizer.sanitize(existing?.posterUrl ?? '');
  }

  Future<void> _scrapeMetadataForCurrentVod({bool fromInitState = false}) async {
    final vod = _activeVod;
    if (vod == null) return;
    final cleanTitle = TitleCleaner.cleanTitle(vod.title);
    if (cleanTitle.isEmpty ||
        cleanTitle.contains('://') ||
        _genericShareTitleRegExp.hasMatch(cleanTitle)) {
      return;
    }
    final seq = ++_metaLoadSeq;
    if (fromInitState) {
      _isScrapingMeta = true;
    } else if (mounted) {
      setState(() => _isScrapingMeta = true);
    }
    try {
      final fetched = await widget.sourceManager.mediaMetaService.fetchMeta(
        vod.title,
        rawYear: vod.year,
      );
      if (!mounted || seq != _metaLoadSeq) return;
      final scrapedPoster = PosterUrlSanitizer.sanitize(
        fetched?.posterUrl ?? '',
      );
      final currentVod = _activeVod;
      VodItem? enrichedVod = currentVod;
      if (fetched != null && currentVod != null) {
        final curPoster = PosterUrlSanitizer.sanitize(currentVod.posterUrl);
        final nextPoster = curPoster.isNotEmpty ? curPoster : scrapedPoster;
        final nextYear =
            currentVod.year.isNotEmpty ? currentVod.year : fetched.year;
        if (nextPoster != currentVod.posterUrl || nextYear != currentVod.year) {
          enrichedVod = currentVod.copyWith(
            posterUrl: nextPoster,
            year: nextYear,
          );
        }
      }
      setState(() {
        _isScrapingMeta = false;
        if (fetched != null) {
          _meta = fetched;
          if (enrichedVod != null) _activeVod = enrichedVod;
        }
      });
      if (fetched != null &&
          enrichedVod != null &&
          widget.sourceManager.storage.isInitialized) {
        final existing =
            widget.sourceManager.storage.findWatchHistoryForVod(enrichedVod);
        if (existing != null) {
          final updated = await widget.sourceManager.storage
              .patchWatchHistoryMetadata(
            vodKey: existing.vodKey,
            posterUrl: scrapedPoster,
            year: fetched.year,
            tmdbId: fetched.tmdbId?.toString(),
            mediaType: fetched.mediaType,
          );
          if (updated) {
            widget.sourceManager.notifyWatchHistoryChanged();
          }
        }
      }
    } catch (_) {
      if (mounted && seq == _metaLoadSeq) {
        setState(() => _isScrapingMeta = false);
      }
    }
  }

  Future<void> _toggleFavorite() async {
    final vod = _activeVod;
    final storage = widget.sourceManager.storage;
    if (vod == null || !storage.isInitialized) return;
    final cleanTitle = TitleCleaner.cleanTitle(vod.title);
    final poster = _resolveEffectivePosterUrl(vod: vod);
    final added = await storage.toggleFavorite(
      FavoriteItem(
        vodKey: vod.vodKey,
        siteKey: vod.siteKey,
        siteName: vod.siteName,
        vodId: vod.id,
        title: cleanTitle.isNotEmpty ? cleanTitle : vod.title,
        posterUrl: poster,
        remarks: vod.remarks,
        year: vod.year.isNotEmpty ? vod.year : (_meta?.year ?? ''),
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (!mounted) return;
    setState(() => _isFavorite = added);
    _showHudHint(added ? '已加入收藏' : '已取消收藏');
  }

  Future<void> _switchActiveVod(
    VodItem newVod, {
    bool isSameTitle = true,
  }) async {
    if (!mounted) return;
    _persistWatchProgress(updateUi: false, force: true);
    final ep = _currentEpisode;
    final parsedEp = ep != null
        ? PlayRecordMatcher.parseEpisodeFromName(
            ep.panFileName.isNotEmpty ? ep.panFileName : ep.name,
          )
        : (season: null, episode: null, isOva: false);

    final targetRouteIdx = 0;
    final targetEps = newVod.playSources.isNotEmpty
        ? newVod.playSources[targetRouteIdx].episodes
        : const <PlayEpisode>[];

    int nextEpIdx = 0;
    int nextPosMs = 0;
    if (isSameTitle) {
      nextEpIdx = targetEps.isEmpty
          ? 0
          : PlayRecordMatcher.findEpisodeIndexInList(
              targetEps,
              episodeNumber: parsedEp.episode,
              seasonNumber: parsedEp.season,
              fallbackIndex: _episodeIndex,
            );
      nextPosMs = _position.inMilliseconds >= 5000 ? _position.inMilliseconds : 0;
    } else if (widget.sourceManager.storage.isInitialized) {
      final hist = widget.sourceManager.storage.findWatchHistoryForVod(newVod);
      final synced = hist != null
          ? PlayRecordMatcher.resolveSyncedResume(hist, newVod)
          : null;
      if (synced != null) {
        nextEpIdx = synced.episodeIndex;
        nextPosMs = synced.positionMs;
      }
    }

    setState(() {
      _activeVod = newVod;
      _routeIndex = targetRouteIdx;
      _episodeIndex = nextEpIdx;
      _pendingSeekMs = nextPosMs;
      _resetEpisodeSkipGuards();
      _resetPlaybackPosition();
      _duration = Duration.zero;
      if (!isSameTitle) {
        _meta = null;
        _rightTab = PlayerRightTab.episodes;
        _isShortDramaFromMetadata = DuanjuEngine.isDuanjuVod(newVod);
        _autoDetectedPortraitVideo = false;
        _detectedVideoAspectRatio = null;
      } else if (DuanjuEngine.isDuanjuVod(newVod)) {
        _isShortDramaFromMetadata = true;
      }
      _syncVodLocalState();
    });

    if (!isSameTitle) {
      if (!_isShortDramaMode) {
        unawaited(_scrapeMetadataForCurrentVod());
      }
      if (_pageScrollController.hasClients) {
        unawaited(
          _pageScrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }

    _showHudHint(
      isSameTitle
          ? '已切换片源：${newVod.siteName}'
          : '正在播放：${TitleCleaner.cleanTitle(newVod.title)}',
    );
    if (!widget.debugDisableNativePlayer) {
      unawaited(_loadCurrentMedia());
    }
  }

  static String _preferredMpvHwdec(bool hardwareDecode) {
    if (!hardwareDecode) return 'no';
    if (!kIsWeb && Platform.isLinux) {
      // On Linux Wayland/X11 (especially NVIDIA NVDEC / nvidia-vaapi-driver),
      // try zero-copy NVDEC/VAAPI first and fall back to hardware copy modes
      // instead of dropping 4K 10-bit HEVC straight to CPU decode.
      return 'nvdec,vaapi,nvdec-copy,vaapi-copy,auto-safe';
    }
    return 'auto-safe';
  }

  /// Hardware copy-back decode preference used while FFmpeg's
  /// `lavfi=[libplacebo=apply_dolbyvision=true:...]` filter is active (or on
  /// Android `glsl-shaders`), ensuring GPU hardware video engines (`NVDEC` /
  /// `VAAPI` / `D3D11VA` / `VideoToolbox`) still decode 4K 10-bit HEVC in
  /// silicon while preserving `AV_FRAME_DATA_DOVI_METADATA` per-frame RPU side
  /// data on `p010` frames instead of failing `lavfi` on opaque GPU surfaces.
  static String _preferredMpvCopyHwdec(bool hardwareDecode) {
    if (!hardwareDecode) return 'no';
    if (!kIsWeb && Platform.isLinux) {
      return 'nvdec-copy,vaapi-copy,vulkan-copy,auto-copy';
    }
    if (!kIsWeb && Platform.isWindows) {
      return 'd3d11va-copy,nvdec-copy,dxva2-copy,auto-copy';
    }
    if (!kIsWeb && Platform.isMacOS) {
      return 'videotoolbox-copy,auto-copy';
    }
    if (!kIsWeb && Platform.isAndroid) {
      return 'mediacodec-copy';
    }
    return 'auto-copy';
  }

  Future<void> _restoreDefaultMpvHwdec(NativePlayer platform) async {
    if (!_doviCopyHwdecActive) return;
    _doviCopyHwdecActive = false;
    final storage = widget.sourceManager.storage;
    final hwAccelEnabled = !storage.isInitialized || storage.hardwareDecode;
    try {
      await platform.setProperty('hwdec', _preferredMpvHwdec(hwAccelEnabled));
    } catch (_) {}
  }

  void _notifyTelemetryIfChanged({bool force = false}) {
    if (!force &&
        _isImmersive &&
        !_showOsd &&
        !_isBuffering &&
        !_isResolving) {
      return;
    }
    final snap =
        '$_topTelemetryLabel|${(_isBuffering || _isResolving) ? _bufferingStatusLabel : ''}';
    if (force || snap != _lastTelemetrySnapshot) {
      _lastTelemetrySnapshot = snap;
      _telemetryNotifier.value++;
    }
  }

  void _startProxyStatsPollingIfNeeded() {
    _statsTimer?.cancel();
    final token = _activeProxyToken;
    if (widget.debugDisableNativePlayer || token == null || token.isEmpty) {
      _statsTimer = null;
      return;
    }
    _statsTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _pollProxyTelemetry(),
    );
  }

  void _resetPlaybackPosition() {
    _position = Duration.zero;
    _lastOsdPositionPushMs = 0;
    _lastPersistedProgressKey = '';
    _lastPersistedPosMs = -1;
    _danmakuPositionNotifier.value = Duration.zero;
    _osdPositionNotifier.value = Duration.zero;
    _seekPreviewSecNotifier.value = null;
    _notifyTelemetryIfChanged(force: true);
  }

  void _pushLivePosition(
    Duration pos, {
    bool forceOsd = false,
    bool checkAutoSkip = true,
  }) {
    final prevSec = _position.inSeconds;
    _position = pos;
    if (!widget.isLiveMode &&
        (forceOsd || (_danmakuItems.isNotEmpty && _danmakuVisible))) {
      _danmakuPositionNotifier.value = pos;
    }
    final needsLiveOsdPos = forceOsd ||
        _showOsd ||
        _isInPageMiniPlayerVisible ||
        (!widget.isLiveMode &&
            _skipConfig.hasIntro &&
            !_skipIntroPillDismissed &&
            pos.inMilliseconds <= _skipConfig.introMs + 2000);
    if (!_isDraggingSlider && needsLiveOsdPos) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (forceOsd ||
          pos == Duration.zero ||
          nowMs - _lastOsdPositionPushMs >= 180) {
        _lastOsdPositionPushMs = nowMs;
        _osdPositionNotifier.value = pos;
      }
    }
    if (pos.inSeconds != prevSec) {
      _notifyTelemetryIfChanged();
      if (!widget.isLiveMode && !widget.debugDisableNativePlayer) {
        _maybePreResolveNextEpisode(pos);
      }
    }
    if (!widget.isLiveMode &&
        !_isDraggingSlider &&
        _abLoopStartMs != null &&
        _abLoopEndMs != null &&
        _abLoopEndMs! > _abLoopStartMs! + 500 &&
        pos.inMilliseconds >= _abLoopEndMs!) {
      final loopStart = Duration(milliseconds: _abLoopStartMs!);
      _position = loopStart;
      _osdPositionNotifier.value = loopStart;
      unawaited(_seekToPosition(loopStart));
      return;
    }
    if (checkAutoSkip) {
      _maybeApplyAutoSkip(pos);
    }
  }

  String _episodeStreamCacheKey(int routeIdx, int epIdx, PlayEpisode ep) {
    final vodKey = _activeVod?.vodKey ?? '';
    return '$vodKey:$routeIdx:$epIdx:${ep.url}:${ep.panFid}';
  }

  void _maybePreResolveNextEpisode(Duration pos) {
    if (!_hasNextEpisode || _duration.inMilliseconds <= 0 || _isResolving) {
      return;
    }
    final remainingMs = _duration.inMilliseconds - pos.inMilliseconds;
    final prefetchWindowMs = _isShortDramaMode ? 180 * 1000 : 90 * 1000;
    if (remainingMs <= 0 || remainingMs > prefetchWindowMs) return;
    final src = _currentSource;
    if (src == null || _episodeIndex + 1 >= src.episodes.length) return;
    final nextEpIdx = _episodeIndex + 1;
    final nextEp = src.episodes[nextEpIdx];
    final key = _episodeStreamCacheKey(_routeIndex, nextEpIdx, nextEp);
    if (_preResolvedStreams.containsKey(key) ||
        _inFlightPreResolves.containsKey(key)) {
      return;
    }
    final future = widget.sourceManager.resolveEpisodeStream(nextEp);
    _inFlightPreResolves[key] = future;
    unawaited(
      future.then((stream) {
        if (!mounted) return;
        if (_preResolvedStreams.length >= 6) {
          _preResolvedStreams.remove(_preResolvedStreams.keys.first);
        }
        _preResolvedStreams[key] = stream;
      }).catchError((_) {
        // Ignore silent background prefetch errors.
      }).whenComplete(() {
        if (identical(_inFlightPreResolves[key], future)) {
          _inFlightPreResolves.remove(key);
        }
      }),
    );
  }

  Future<void> _configureNativeMpv({required bool hardwareDecode}) async {
    try {
      final platform = _player?.platform;
      if (platform is! NativePlayer) return;

      final hwdec = _preferredMpvHwdec(hardwareDecode);
      final properties = <String, String>{
        'cache': 'yes',
        'cache-secs': '60',
        'demuxer-max-bytes': '134217728',
        'demuxer-max-back-bytes': '33554432',
        'demuxer-readahead-secs': '60',
        'network-timeout': '20',
        'stream-lavf-o': kMpvStreamLavfOptions,
        'hwdec': hwdec,
        'hr-seek': 'no',
        'vd-lavc-threads': '0',
        'volume-max': _prefs.volumeBoostMax.round().toString(),
        ..._prefs.toMpvProperties(includeVideoFilter: false),
      };

      for (final entry in properties.entries) {
        try {
          await platform.setProperty(entry.key, entry.value);
        } catch (_) {
          // Ignore individual mpv properties unsupported on a given platform.
        }
      }
      await _applyManagedVideoFiltersToMpv(platform);
    } catch (_) {
      // Safe fallback if native player is unavailable (e.g. web/tests).
    }
  }

  Future<void> _applyManagedVideoFiltersToMpv(NativePlayer platform) async {
    for (final label in PlayerPreferences.managedMpvVideoFilterLabels) {
      try {
        await platform.command(['vf', 'remove', label]);
      } catch (_) {}
    }
    for (final filter in _prefs.buildMpvLabeledVideoFilters()) {
      try {
        await platform.command(['vf', 'add', filter.spec]);
      } catch (_) {}
    }
  }

  Future<void> _applyPlayerPreferencesToMpv({
    bool applyAudio = true,
    bool applySubtitleDelay = true,
    bool applyVideo = true,
  }) async {
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;
    final props = <String, String>{
      if (applySubtitleDelay)
        'sub-delay': _prefs.toMpvProperties(includeVideoFilter: false)['sub-delay']!,
      if (applyAudio) ..._prefs.toMpvAudioProperties(),
      if (applyVideo) ..._prefs.toMpvVideoColorProperties(),
    };
    for (final entry in props.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } catch (_) {}
    }
    if (applyVideo) {
      await _applyManagedVideoFiltersToMpv(platform);
    }
  }

  void _updatePlayerPreferences(
    PlayerPreferences next, {
    bool applyAudio = false,
    bool applySubtitleDelay = false,
    bool applyVideo = false,
  }) {
    setState(() {
      _prefs = next;
      _autoNextEpisode = next.autoNextEpisode;
    });
    if (widget.sourceManager.storage.isInitialized) {
      unawaited(widget.sourceManager.savePlayerPreferences(next));
    }
    if (applyAudio || applySubtitleDelay || applyVideo) {
      unawaited(
        _applyPlayerPreferencesToMpv(
          applyAudio: applyAudio,
          applySubtitleDelay: applySubtitleDelay,
          applyVideo: applyVideo,
        ),
      );
    }
  }

  SubtitleViewConfiguration _buildSubtitleViewConfiguration() {
    final style = _prefs.subtitleStyle;
    final shadowBlur = (style.outlineWidth * 3.5).clamp(0.0, 18.0);
    final bgColor = style.backgroundOpacity > 0.01
        ? Colors.black.withValues(alpha: style.backgroundOpacity)
        : Colors.transparent;
    return SubtitleViewConfiguration(
      style: TextStyle(
        color: Color(style.colorValue),
        fontSize: style.fontSize,
        fontWeight: style.bold ? FontWeight.w700 : FontWeight.w500,
        backgroundColor: bgColor,
        shadows: style.outlineWidth > 0.05
            ? [
                Shadow(
                  color: Colors.black,
                  blurRadius: shadowBlur,
                  offset: const Offset(0, 1),
                ),
                Shadow(
                  color: Colors.black.withValues(alpha: 0.85),
                  blurRadius: shadowBlur * 0.6,
                ),
              ]
            : const [],
      ),
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        bottom: style.bottomPadding,
      ),
    );
  }

  void _pollProxyTelemetry() {
    if (!mounted) return;
    final token = _activeProxyToken;
    if (token == null || token.isEmpty) {
      _statsTimer?.cancel();
      _statsTimer = null;
      if (_proxySpeedBps != 0) {
        _proxySpeedBps = 0;
        _notifyTelemetryIfChanged();
      }
      return;
    }
    if (!_isPlaying && !_isBuffering && !_isResolving) {
      if (_proxySpeedBps != 0) {
        _proxySpeedBps = 0;
        _notifyTelemetryIfChanged();
      }
      return;
    }
    final stats = widget.sourceManager.panResolver.getProxyStats(token);
    var metadataChanged = false;
    if (stats.doviProfile != null && stats.doviProfile != _doviContainerProfile) {
      _doviContainerProfile = stats.doviProfile;
      metadataChanged = true;
    }
    if (stats.container != null && stats.container != _doviContainer) {
      _doviContainer = stats.container;
      metadataChanged = true;
    }
    if (metadataChanged) {
      _scheduleDoviSync();
    }
    final nextSpeed = stats.bytesPerSecond;
    if ((nextSpeed - _proxySpeedBps).abs() >= 1024) {
      _proxySpeedBps = nextSpeed;
      _notifyTelemetryIfChanged();
    } else if (nextSpeed == 0 && _proxySpeedBps != 0) {
      _proxySpeedBps = 0;
      _notifyTelemetryIfChanged();
    }
  }

  Future<void> _releaseActiveProxy() async {
    _statsTimer?.cancel();
    _statsTimer = null;
    final token = _activeProxyToken;
    _activeProxyToken = null;
    _isProxyAccelerated = false;
    _proxySpeedBps = 0;
    _doviContainer = null;
    _doviContainerProfile = null;
    if (token != null && token.isNotEmpty) {
      await widget.sourceManager.panResolver.releaseProxyStream(token);
    }
  }

  void _bindPlayerStreams() {
    final player = _player;
    if (player == null) return;
    _subs.add(
      player.stream.playing.listen((playing) {
        if (!mounted || _isNativeEdrActive || _isPlaying == playing) return;
        setState(() => _isPlaying = playing);
        _syncWakelock(playing);
        _syncNowPlaying(force: true);
        if (playing && _showOsd && !_isDraggingSlider) {
          _scheduleOsdAutoHide();
        }
      }),
    );
    _subs.add(
      player.stream.buffering.listen((buffering) {
        if (!mounted || _isNativeEdrActive || _isBuffering == buffering) return;
        setState(() => _isBuffering = buffering);
        _notifyTelemetryIfChanged(force: true);
      }),
    );
    _subs.add(
      player.stream.buffer.listen((buf) {
        if (!mounted || _isNativeEdrActive) return;
        if ((buf.inSeconds - _bufferedPosition.inSeconds).abs() >= 1 ||
            buf == Duration.zero) {
          _bufferedPosition = buf;
          _notifyTelemetryIfChanged();
        }
      }),
    );
    _subs.add(
      player.stream.bufferingPercentage.listen((pct) {
        if (!mounted || _isNativeEdrActive) return;
        if ((pct - _bufferingPercent).abs() >= 2 || pct >= 99) {
          _bufferingPercent = pct;
          _notifyTelemetryIfChanged();
        }
      }),
    );
    _subs.add(
      player.stream.position.listen((pos) {
        if (!mounted || _isNativeEdrActive) return;
        if (pos.inMilliseconds > 500) {
          _hasReceivedValidPlayback = true;
        }
        _pushLivePosition(pos);
      }),
    );
    _subs.add(
      player.stream.duration.listen((dur) {
        if (!mounted || _isNativeEdrActive) return;
        if (_isLiveCatchupPlaying &&
            dur.inMilliseconds <= 0 &&
            _duration.inMilliseconds > 0) {
          return;
        }
        if (dur.inMilliseconds > 0) {
          _hasReceivedValidPlayback = true;
          unawaited(_refreshMpvChapters());
        }
        setState(() => _duration = dur);
        _syncNowPlaying(force: true);
        if (!widget.isLiveMode &&
            dur.inSeconds > 10 &&
            _danmakuInfo != null &&
            !_heatmapDurationSynced &&
            _danmakuSettings.heatmapEnabled) {
          _recomputeDanmakuHeatmapForDuration(dur.inMilliseconds / 1000.0);
        }
        if (_pendingSeekMs > 0 && dur.inMilliseconds > 0) {
          final seekMs = _pendingSeekMs;
          _pendingSeekMs = 0;
          final effectiveIntroMs = (_skipConfig.enabled &&
                  _skipConfig.hasIntro &&
                  _skipConfig.introMs < dur.inMilliseconds - 5000)
              ? _skipConfig.introMs
              : 0;
          if (seekMs > 2000 && seekMs < dur.inMilliseconds - 3000) {
            final targetMs = (effectiveIntroMs > 0 && seekMs < effectiveIntroMs)
                ? effectiveIntroMs
                : seekMs;
            _introSkippedThisEpisode = true;
            final target = Duration(milliseconds: targetMs);
            player.seek(target);
            _showHudHint(
              targetMs == effectiveIntroMs && effectiveIntroMs > seekMs
                  ? '已自动跳过片头 (${formatPlaybackTime(targetMs)})'
                  : '已续播至 ${formatPlaybackTime(target.inMilliseconds)}',
            );
          } else {
            _maybeApplyAutoSkip(_position, fromDurationReady: true);
          }
        } else if (dur.inMilliseconds > 0) {
          _maybeApplyAutoSkip(_position, fromDurationReady: true);
        }
      }),
    );
    _subs.add(
      player.stream.volume.listen((vol) {
        if (!mounted || _isNativeEdrActive) return;
        if ((_volume - vol).abs() >= 0.05) {
          _volume = vol;
        }
      }),
    );
    _subs.add(
      player.stream.completed.listen((completed) {
        if (!mounted || _isNativeEdrActive || !completed || widget.isLiveMode) {
          return;
        }
        _handlePlaybackCompleted();
      }),
    );
    _subs.add(
      player.stream.videoParams.listen((vp) {
        if (!mounted) return;
        _hasMpvVideoParams = (vp.w != null && vp.w! > 0) ||
            (vp.colormatrix != null && vp.colormatrix!.isNotEmpty) ||
            (vp.pixelformat != null && vp.pixelformat!.isNotEmpty);
        if (vp.w != null && vp.w! > 0) _mpvVideoWidth = vp.w;
        if (vp.h != null && vp.h! > 0) _mpvVideoHeight = vp.h;
        if (!widget.isLiveMode) {
          _updateVideoAspectOrientation(
            width: (vp.dw != null && vp.dw! > 0) ? vp.dw : vp.w,
            height: (vp.dh != null && vp.dh! > 0) ? vp.dh : vp.h,
            aspect: vp.aspect,
            rotate: vp.rotate,
          );
        }
        if (widget.isLiveMode) {
          _notifyLiveMetricsIfChanged();
          unawaited(_pollLiveStreamMetrics());
        }
        _mpvColorMatrix = vp.colormatrix;
        if (DoviP5Shader.isDoviColorMatrix(vp.colormatrix)) {
          _latchedDoviRpuStream = true;
        }
        _mpvColorLevels = vp.colorlevels;
        _mpvPrimaries = vp.primaries;
        _mpvGamma = vp.gamma;
        _mpvPixelFormat = vp.pixelformat;
        _mpvHwPixelFormat = vp.hwPixelformat;
        _scheduleDoviSync();
      }),
    );
    _subs.add(
      player.stream.log.listen((log) {
        if (!mounted || !_libplaceboVfActive) return;
        final prefix = log.prefix.toLowerCase();
        final text = log.text.toLowerCase();
        final isLavfiFailure =
            (prefix.contains('lavfi') ||
                prefix.contains('user_filter_wrapper') ||
                prefix.contains('libplacebo') ||
                prefix.contains('ffmpeg') ||
                prefix.contains('vf')) &&
            (text.contains("creating filter 'lavfi' failed") ||
                text.contains('parsing the filter graph failed') ||
                text.contains('failed to configure the filter graph') ||
                (text.contains('disabling filter') &&
                    text.contains('kineo_dovi')) ||
                text.contains('failed creating vulkan') ||
                (text.contains('no such filter') &&
                    text.contains('libplacebo')));
        if (isLavfiFailure) {
          _libplaceboVfSupported = false;
          _libplaceboVfActive = false;
          _appliedDoviShaderKey = null;
          final platform = _player?.platform;
          if (platform is NativePlayer) {
            unawaited(_restoreDefaultMpvHwdec(platform));
          }
          _scheduleDoviSync();
        }
      }),
    );
    _subs.add(
      player.stream.error.listen((err) {
        if (!mounted || err.trim().isEmpty) return;
        if (DoviP5Shader.isNonFatalShaderError(err)) {
          // Optional GLSL shader open failure (e.g. iOS sandbox/render race)
          // must never interrupt or cover an active 4K stream.
          _appliedDoviShaderKey = 'off';
          unawaited(_clearMpvDoviFilters());
          if (mounted && _activeDoviEngine == ActiveDoviEngine.mpvGpuShader) {
            setState(() => _activeDoviEngine = ActiveDoviEngine.none);
          }
          return;
        }
        if (_tryAutoFallbackOnError(err)) {
          return;
        }
        setState(() {
          _errorMessage = '播放异常：$err';
          _showOsd = true;
        });
      }),
    );
  }

  void _scheduleDoviSync() {
    _doviSyncQueue = _doviSyncQueue.then((_) => _syncDoviCorrection()).catchError((_) {});
  }

  DoviDetectionInput _buildDoviDetectionInput() {
    final ep = _currentEpisode;
    final variant = (_selectedVariantIndex >= 0 && _selectedVariantIndex < _variants.length)
        ? _variants[_selectedVariantIndex]
        : null;
    final effectiveColorMatrix = _latchedDoviRpuStream ? 'dolbyvision' : _mpvColorMatrix;
    return DoviDetectionInput(
      title: _activeVod?.title ?? '',
      routeName: _currentSource?.name ?? '',
      episodeName: ep?.name ?? '',
      fileName: ep?.panFileName ?? '',
      qualityLabel: variant?.label ?? _qualityLabel,
      streamUrl: _activeStreamUrl ?? variant?.url ?? '',
      container: _doviContainer,
      containerDoviProfile: _doviContainerProfile,
      colormatrix: effectiveColorMatrix,
      colorlevels: _mpvColorLevels,
      primaries: _mpvPrimaries,
      gamma: _mpvGamma,
      pixelformat: _mpvPixelFormat,
      hwPixelformat: _mpvHwPixelFormat,
      nativeEdrFailed: _nativeEdrFailed,
    );
  }

  Future<void> _handleNativeEdrMethodCall(MethodCall call) async {
    if (!mounted || call.method != 'onState') return;
    final args = call.arguments;
    if (args is! Map) return;
    if (!_isNativeEdrActive) return;

    final failed = args['failed'] == true;
    final completed = args['completed'] == true;
    final playing = args['isPlaying'] == true;
    final buffering = args['isBuffering'] == true;
    final posMs = (args['positionMs'] as num?)?.toInt() ?? 0;
    final durMs = (args['durationMs'] as num?)?.toInt() ?? 0;

    if (failed) {
      await _fallbackFromNativeEdrToMpv(
        reason: '原生 EDR 不兼容当前流，已无缝切换至 GPU 校色',
      );
      return;
    }

    if (durMs > 0 || posMs > 500) {
      _hasReceivedValidPlayback = true;
      _nativeEdrTimeoutTimer?.cancel();
    }

    final nextDur = durMs > 0 ? Duration(milliseconds: durMs) : _duration;
    final playingChanged = _isPlaying != playing;
    if (playingChanged ||
        _isBuffering != buffering ||
        _duration != nextDur) {
      setState(() {
        _isPlaying = playing;
        _isBuffering = buffering;
        _duration = nextDur;
      });
    }
    if (playingChanged) {
      _syncWakelock(playing);
      _syncNowPlaying(force: true);
      if (playing && _showOsd && !_isDraggingSlider) {
        _scheduleOsdAutoHide();
      }
    }
    if (durMs > 0 &&
        _nativeEdrAudioTracks.isEmpty &&
        _nativeEdrSubtitleTracks.isEmpty) {
      unawaited(_refreshNativeEdrTracks());
    }
    if (posMs >= 0) {
      _pushLivePosition(Duration(milliseconds: posMs));
    }

    if (!widget.isLiveMode &&
        durMs > 10000 &&
        _danmakuInfo != null &&
        !_heatmapDurationSynced &&
        _danmakuSettings.heatmapEnabled) {
      unawaited(_recomputeDanmakuHeatmapForDuration(durMs / 1000.0));
    }

    if (completed && !widget.isLiveMode) {
      _handlePlaybackCompleted();
    }
  }

  void _handlePlaybackCompleted() {
    if (!mounted || widget.isLiveMode) return;
    _outroCountdownTimer?.cancel();
    _outroCountdownTimer = null;
    if (_sleepAtEndOfEpisode) {
      _sleepAtEndOfEpisode = false;
      _showHudHint('本集已播完，定时关闭已生效');
      setState(() {
        _sleepTimerMode = SleepTimerMode.off;
        _outroCountdownSec = null;
        _showPlaybackCompletedOverlay = true;
      });
      return;
    }
    if (_prefs.loopMode == PlayerLoopMode.single) {
      _resetEpisodeSkipGuards();
      _pushLivePosition(Duration.zero, forceOsd: true, checkAutoSkip: false);
      unawaited(_seekToPosition(Duration.zero));
      if (_isNativeEdrActive) {
        unawaited(_nativeEdrChannel.invokeMethod<void>('play').catchError((_) {}));
      } else {
        unawaited(_player?.play());
      }
      _showHudHint('单集循环：重播本集');
      return;
    }
    if (_prefs.loopMode == PlayerLoopMode.list &&
        _autoNextEpisode &&
        _hasNextEpisode) {
      if (_isShortDramaMode) {
        final nextName =
            _currentSource?.episodes[_episodeIndex + 1].name.trim() ?? '';
        _showHudHint(
          nextName.isNotEmpty
              ? '自动连播 · $nextName'
              : '自动连播 · 第 ${_episodeIndex + 2} 集',
        );
      }
      _playEpisode(_episodeIndex + 1, seekMs: 0);
      return;
    }
    if (_isShortDramaMode &&
        _prefs.loopMode == PlayerLoopMode.list &&
        _autoNextEpisode &&
        _hasNextShortDrama) {
      _startNextDramaCountdown();
      return;
    }
    setState(() {
      _outroCountdownSec = null;
      _showPlaybackCompletedOverlay = true;
      _showOsd = true;
    });
  }

  Future<void> _disposeNativeEdrPlayer() async {
    _nativeEdrTimeoutTimer?.cancel();
    _nativeEdrTimeoutTimer = null;
    if (!_isApple) return;
    try {
      await _nativeEdrChannel.invokeMethod<void>('dispose');
    } catch (_) {}
    if (mounted && _isNativeEdrActive) {
      setState(() => _isNativeEdrActive = false);
    } else {
      _isNativeEdrActive = false;
    }
  }

  String _resolveNativeEdrStreamUrl() {
    final token = _activeProxyToken;
    if (token != null && token.isNotEmpty) {
      final mp4Url = widget.sourceManager.panResolver.buildMp4ProxyUrl(token);
      if (mp4Url != null && mp4Url.isNotEmpty) {
        return mp4Url;
      }
    }
    return _activeStreamUrl ?? '';
  }

  Future<void> _openInNativeAppleEdr({required int positionMs}) async {
    if (!_isApple) return;
    final streamUrl = _resolveNativeEdrStreamUrl();
    if (streamUrl.isEmpty) return;

    try {
      await _player?.pause();
    } catch (_) {}

    _hasReceivedValidPlayback = false;
    _nativeEdrTimeoutTimer?.cancel();
    _nativeEdrAudioTracks = const [];
    _nativeEdrSubtitleTracks = const [];
    setState(() {
      _isNativeEdrActive = true;
      _activeDoviEngine = ActiveDoviEngine.nativeAppleEdr;
      _isBuffering = true;
    });
    _syncWakelock(true);

    final token = _activeProxyToken;
    final headers = (token != null && token.isNotEmpty)
        ? const <String, String>{}
        : _activeStreamHeaders;

    try {
      await _nativeEdrChannel.invokeMethod<void>('setVideoGravity', {
        'mode': _aspectMode == 'cover' ? 'cover' : 'fit',
      });
      await _nativeEdrChannel.invokeMethod<void>('open', {
        'url': streamUrl,
        'headers': headers,
        'positionMs': positionMs,
        'speed': _speed,
        'volume': _volume,
        'autoplay': true,
      });
      _nativeEdrTimeoutTimer = Timer(const Duration(seconds: 10), () {
        if (mounted && _isNativeEdrActive && !_hasReceivedValidPlayback) {
          unawaited(
            _fallbackFromNativeEdrToMpv(
              reason: '原生 EDR 缓冲超时，已切换至 GPU 校色',
            ),
          );
        }
      });
    } catch (_) {
      await _fallbackFromNativeEdrToMpv(
        reason: '原生 EDR 启动失败，已切换至 GPU 校色',
      );
    }
  }

  Future<void> _fallbackFromNativeEdrToMpv({required String reason}) async {
    final resumeMs = _position.inMilliseconds;
    _nativeEdrFailed = true;
    await _disposeNativeEdrPlayer();
    if (!mounted) return;
    _pendingSeekMs = resumeMs > 1500 ? resumeMs : 0;
    final url = _activeStreamUrl;
    if (url != null && url.isNotEmpty) {
      await _mpvTuningFuture;
      if (!mounted) return;
      _hasMpvVideoParams = false;
      _latchedDoviRpuStream = false;
      _appliedDoviShaderKey = null;
      await _clearMpvDoviFilters();
      if (!mounted) return;
      await _player?.open(
        Media(
          url,
          httpHeaders:
              _activeStreamHeaders.isNotEmpty ? _activeStreamHeaders : null,
        ),
      );
      if (!mounted) return;
      await _player?.setRate(_speed);
      await _player?.setVolume(_volume);
    }
    if (!mounted) return;
    _showHudHint(reason);
    _scheduleDoviSync();
  }

  Future<void> _syncDoviCorrection() async {
    if (!mounted) return;
    if (widget.isLiveMode) return;

    final input = _buildDoviDetectionInput();
    final targetEngine = DoviP5Shader.selectEngine(
      input,
      isApple: _isApple,
      preference: _doviPref,
    );

    if (targetEngine == ActiveDoviEngine.nativeAppleEdr) {
      if (!_isNativeEdrActive && (_activeStreamUrl?.isNotEmpty ?? false)) {
        final resumeMs = _position.inMilliseconds > 1500
            ? _position.inMilliseconds
            : _pendingSeekMs;
        await _openInNativeAppleEdr(positionMs: resumeMs);
      } else if (mounted && _activeDoviEngine != ActiveDoviEngine.nativeAppleEdr) {
        setState(() => _activeDoviEngine = ActiveDoviEngine.nativeAppleEdr);
      }
      return;
    }

    if (_isNativeEdrActive) {
      final resumeMs = _position.inMilliseconds;
      await _disposeNativeEdrPlayer();
      if (!mounted) return;
      _pendingSeekMs = resumeMs > 1500 ? resumeMs : 0;
      final url = _activeStreamUrl;
      if (url != null && url.isNotEmpty) {
        await _mpvTuningFuture;
        if (!mounted) return;
        await _player?.open(
          Media(
            url,
            httpHeaders:
                _activeStreamHeaders.isNotEmpty ? _activeStreamHeaders : null,
          ),
        );
        if (!mounted) return;
        await _player?.setRate(_speed);
        await _player?.setVolume(_volume);
      }
    }

    final platform = _player?.platform;
    if (platform is! NativePlayer) return;

    final shouldEnableShader = targetEngine == ActiveDoviEngine.mpvGpuShader;
    final storage = widget.sourceManager.storage;

    if (!shouldEnableShader) {
      if (_appliedDoviShaderKey != 'off') {
        _appliedDoviShaderKey = 'off';
        await _clearMpvDoviFilters(forceRemoveVf: _libplaceboVfActive);
      }
      if (mounted) {
        setState(() => _activeDoviEngine = targetEngine);
      }
      return;
    }

    // In auto mode without binary container confirmation (`dvcC=5`), wait for
    // `libmpv`'s first `video-params` callback so HDR10/HLG/Profile 8 and
    // 8-bit SDR streams with "DV"/"杜比" filenames never speculatively load a
    // wrong `bt_709_limited.glsl` shader before the real color matrix arrives.
    if (_doviPref == DoviEnginePreference.auto &&
        !_hasMpvVideoParams &&
        _doviContainerProfile != 5) {
      return;
    }

    // Prefer FFmpeg's Vulkan `lavfi=[libplacebo=apply_dolbyvision=true:...]`
    // filter on Desktop whenever supported: `vo=libmpv` uses mpv's legacy `gpu`
    // backend which ignores per-frame Dolby Vision Profile 5 RPU polynomial
    // reshaping (`components[0..2]`), causing shifted chroma centers (e.g. gold
    // turning cyan and vermilion red washing out to brown). Pairing `libplacebo`
    // with hardware copy-back decode (`nvdec-copy` / `vaapi-copy` / `d3d11va-copy`
    // / `videotoolbox-copy`) keeps 4K HEVC decoding in GPU silicon while
    // preserving `AV_FRAME_DATA_DOVI_METADATA` for exact per-frame RPU reshape.
    final hwAccelEnabled = !storage.isInitialized || storage.hardwareDecode;
    final effectiveColorMatrix =
        _latchedDoviRpuStream ? 'dolbyvision' : _mpvColorMatrix;
    final canTryLibplacebo = _libplaceboVfSupported != false &&
        _hasMpvVideoParams &&
        !kIsWeb &&
        !Platform.isAndroid &&
        !Platform.isIOS;

    if (canTryLibplacebo) {
      final useCustomShader = DoviP5Shader.shouldUseCustomShaderInLibplacebo(
        colormatrix: effectiveColorMatrix,
        primaries: _mpvPrimaries,
        gamma: _mpvGamma,
      );
      final matrixKey = DoviP5Shader.normalizeColorMatrix(effectiveColorMatrix);
      final levelsKey = DoviP5Shader.normalizeColorLevels(_mpvColorLevels);
      final nextKey = useCustomShader
          ? 'placebo/shader/$matrixKey/$levelsKey'
          : 'placebo/rpu';

      if (nextKey != _appliedDoviShaderKey) {
        String? shaderPath;
        if (useCustomShader) {
          final file = await _prepareTempDoviShaderFile();
          if (file == null || !mounted) return;
          shaderPath = file.path;
        }
        final cacheDir = _ensureLibplaceboCacheDir();
        final vfSpec = DoviP5Shader.buildLibplaceboVfSpec(
          customShaderPath: shaderPath,
          shaderCacheDir: cacheDir,
        );
        await _clearMpvGlslShaders(platform);
        if (hwAccelEnabled) {
          try {
            await platform.setProperty(
              'hwdec',
              _preferredMpvCopyHwdec(true),
            );
            _doviCopyHwdecActive = true;
          } catch (_) {}
        }
        var applied = false;
        try {
          await platform.command(['vf', 'add', vfSpec]);
          final currentVf = await platform.getProperty('vf');
          applied = currentVf.contains('kineo_dovi');
        } catch (_) {
          applied = false;
        }
        if (!mounted) return;

        if (applied) {
          _libplaceboVfSupported = true;
          _libplaceboVfActive = true;
          _appliedDoviShaderKey = nextKey;
          setState(() => _activeDoviEngine = targetEngine);
          return;
        }

        // `libplacebo` or Vulkan unavailable in this libmpv build — restore
        // zero-copy `hwdec` and cleanly fall through to `glsl-shaders` below.
        _libplaceboVfSupported = false;
        _libplaceboVfActive = false;
        try {
          await platform.command([
            'vf',
            'remove',
            DoviP5Shader.libplaceboFilterLabel,
          ]);
        } catch (_) {}
        await _restoreDefaultMpvHwdec(platform);
      } else {
        if (mounted && _activeDoviEngine != targetEngine) {
          setState(() => _activeDoviEngine = targetEngine);
        }
        return;
      }
    }

    // Cross-platform OpenGL / GLES / ANGLE `//!HOOK MAIN` shader fallback.
    final matrixKey = DoviP5Shader.normalizeColorMatrix(effectiveColorMatrix);
    final levelsKey = DoviP5Shader.normalizeColorLevels(_mpvColorLevels);
    final nextKey = 'glsl/$matrixKey/$levelsKey';

    if (nextKey != _appliedDoviShaderKey) {
      _appliedDoviShaderKey = nextKey;
      if (_libplaceboVfActive) {
        _libplaceboVfActive = false;
        try {
          await platform.command([
            'vf',
            'remove',
            DoviP5Shader.libplaceboFilterLabel,
          ]);
        } catch (_) {}
      }
      if (!kIsWeb && !Platform.isAndroid) {
        await _restoreDefaultMpvHwdec(platform);
      }

      final file = await _prepareTempDoviShaderFile();
      if (file == null || !file.existsSync() || !mounted) {
        _appliedDoviShaderKey = null;
        return;
      }

      if (!kIsWeb && Platform.isAndroid && hwAccelEnabled) {
        try {
          await platform.setProperty('hwdec', 'mediacodec-copy');
          _doviCopyHwdecActive = true;
        } catch (_) {}
      }
      try {
        await platform.command(['change-list', 'glsl-shaders', 'set', file.path]);
      } catch (_) {
        try {
          await platform.setProperty('glsl-shaders', file.path);
        } catch (_) {}
      }
    }

    if (mounted) {
      setState(() => _activeDoviEngine = targetEngine);
    }
  }

  Future<Directory?> _resolvePersistentShaderDir() async {
    final existing = _doviShaderDir;
    if (existing != null && existing.existsSync()) return existing;
    if (kIsWeb) return null;
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(
        '${support.path}${Platform.pathSeparator}kineo_shaders',
      );
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      _doviShaderDir = dir;
      return dir;
    } catch (_) {
      try {
        final fallback = Directory(
          '${Directory.systemTemp.path}${Platform.pathSeparator}kineo_shaders',
        );
        if (!fallback.existsSync()) {
          await fallback.create(recursive: true);
        }
        _doviShaderDir = fallback;
        return fallback;
      } catch (_) {
        return null;
      }
    }
  }

  String? _ensureLibplaceboCacheDir() {
    final existing = _doviShaderCacheDir;
    if (existing != null) return existing;
    if (kIsWeb) return null;
    try {
      final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}kineo_libplacebo_cache',
      );
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      _doviShaderCacheDir = dir.path;
      return dir.path;
    } catch (_) {
      return null;
    }
  }

  Future<File?> _prepareTempDoviShaderFile() async {
    try {
      final dir = await _resolvePersistentShaderDir();
      final effectiveColorMatrix =
          _latchedDoviRpuStream ? 'dolbyvision' : _mpvColorMatrix;
      final file = await DoviP5Shader.writeTempShaderFile(
        colormatrix: effectiveColorMatrix,
        colorlevels: _mpvColorLevels,
        directory: dir,
      );
      if (!mounted || !file.existsSync()) return null;
      return file;
    } catch (_) {
      return null;
    }
  }

  Future<void> _clearMpvGlslShaders(NativePlayer platform) async {
    try {
      await platform.command(['change-list', 'glsl-shaders', 'clr', '']);
    } catch (_) {}
    try {
      await platform.setProperty('glsl-shaders', '');
    } catch (_) {}
  }

  Future<void> _clearMpvDoviFilters({bool forceRemoveVf = false}) async {
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;
    if (_libplaceboVfActive || forceRemoveVf) {
      _libplaceboVfActive = false;
      try {
        await platform.command([
          'vf',
          'remove',
          DoviP5Shader.libplaceboFilterLabel,
        ]);
      } catch (_) {}
    }
    await _clearMpvGlslShaders(platform);
    await _restoreDefaultMpvHwdec(platform);
  }

  void _cycleDoviMode() {
    final DoviEnginePreference next;
    if (_isApple) {
      next = switch (_doviPref) {
        DoviEnginePreference.auto => DoviEnginePreference.nativeEdr,
        DoviEnginePreference.nativeEdr => DoviEnginePreference.gpuShader,
        DoviEnginePreference.gpuShader => DoviEnginePreference.off,
        DoviEnginePreference.off => DoviEnginePreference.auto,
      };
    } else {
      next = switch (_doviPref) {
        DoviEnginePreference.auto => DoviEnginePreference.gpuShader,
        DoviEnginePreference.gpuShader => DoviEnginePreference.off,
        DoviEnginePreference.nativeEdr => DoviEnginePreference.off,
        DoviEnginePreference.off => DoviEnginePreference.auto,
      };
    }
    setState(() => _doviPref = next);
    _scheduleDoviSync();

    final input = _buildDoviDetectionInput();
    final hint = switch (next) {
      DoviEnginePreference.auto => '杜比引擎：自动探测',
      DoviEnginePreference.nativeEdr => (_isApple && !input.supportsAppleNativeEdr)
          ? 'MKV 容器暂不支持苹果原生 EDR，已切回 GPU 校色'
          : '杜比引擎：苹果原生 1600nit EDR',
      DoviEnginePreference.gpuShader => _libplaceboVfSupported == true
          ? '杜比校色：已开启 (libplacebo)'
          : '杜比引擎：GPU 着色器校色',
      DoviEnginePreference.off => '杜比引擎：已关闭',
    };
    _showHudHint(hint);
    _wakeOsd();
  }

  String get _doviPillLabel {
    if (_isApple) {
      return switch (_doviPref) {
        DoviEnginePreference.nativeEdr =>
          _activeDoviEngine == ActiveDoviEngine.nativeAppleEdr
              ? '杜比·原生EDR'
              : '杜比·GPU校色',
        DoviEnginePreference.gpuShader => '杜比·GPU校色',
        DoviEnginePreference.off => '杜比·关',
        DoviEnginePreference.auto => switch (_activeDoviEngine) {
            ActiveDoviEngine.nativeAppleEdr => '杜比·自动(EDR)',
            ActiveDoviEngine.mpvGpuShader => '杜比·自动(GPU)',
            ActiveDoviEngine.none => '杜比引擎',
          },
      };
    }
    return switch (_doviPref) {
      DoviEnginePreference.gpuShader => '杜比校色·开',
      DoviEnginePreference.nativeEdr => '杜比校色·开',
      DoviEnginePreference.off => '杜比校色·关',
      DoviEnginePreference.auto =>
        _activeDoviEngine == ActiveDoviEngine.mpvGpuShader
            ? '杜比校色·自动(开)'
            : '杜比校色',
    };
  }

  Future<void> _togglePlayOrPause() async {
    if (_isNativeEdrActive) {
      try {
        await _nativeEdrChannel.invokeMethod<void>(_isPlaying ? 'pause' : 'play');
      } catch (_) {}
      return;
    }
    if (_player == null) {
      final nextPlaying = !_isPlaying;
      setState(() => _isPlaying = nextPlaying);
      if (nextPlaying && _showOsd && !_isDraggingSlider) {
        _scheduleOsdAutoHide();
      }
      return;
    }
    await _player!.playOrPause();
  }

  Future<void> _seekToPosition(Duration target) async {
    if (_isNativeEdrActive) {
      try {
        await _nativeEdrChannel.invokeMethod<void>(
          'seekTo',
          {'positionMs': target.inMilliseconds},
        );
      } catch (_) {}
      return;
    }
    await _player?.seek(target);
  }

  Future<void> _setPlaybackRate(double rate) async {
    setState(() => _speed = rate);
    if (_isNativeEdrActive) {
      try {
        await _nativeEdrChannel.invokeMethod<void>('setSpeed', {'speed': rate});
      } catch (_) {}
      return;
    }
    await _player?.setRate(rate);
  }

  Future<void> _setPlaybackVolume(double v) async {
    final maxVol = _isNativeEdrActive
        ? 100.0
        : _prefs.volumeBoostMax.clamp(100.0, 300.0);
    final clamped = v.clamp(0.0, maxVol);
    _volume = clamped;
    if (_isNativeEdrActive) {
      try {
        await _nativeEdrChannel.invokeMethod<void>('setVolume', {'volume': clamped});
      } catch (_) {}
      return;
    }
    if (clamped > 100.0) {
      final platform = _player?.platform;
      if (platform is NativePlayer) {
        try {
          await platform.setProperty('volume-max', maxVol.round().toString());
        } catch (_) {}
      }
    }
    await _player?.setVolume(clamped);
  }

  /// Automatic resilience on startup / format errors:
  /// 1. If currently routed through [LocalStreamProxy], silently retry the same
  ///    variant directly (`upstreamUrl` + `upstreamHeaders`) once.
  /// 2. If direct playback also fails and a fallback quality variant exists
  ///    (e.g. `4K 流畅` / `2K` / `超清` HLS), switch automatically with a light HUD hint.
  bool _tryAutoFallbackOnError(String err) {
    if (widget.isLiveMode || _isResolving || _variants.isEmpty) return false;
    final lower = err.toLowerCase();
    final isFormatOrStartupFailure =
        lower.contains('failed to recognize file format') ||
            lower.contains('could not open') ||
            lower.contains('error loading') ||
            !_hasReceivedValidPlayback;
    if (!isFormatOrStartupFailure) return false;

    // Stage 1: silently bypass LocalStreamProxy and retry direct upstream once.
    if (_isProxyAccelerated &&
        !_retriedDirectWithoutProxy &&
        _autoFallbackStep == 0) {
      _retriedDirectWithoutProxy = true;
      _autoFallbackStep = 1;
      unawaited(
        _openVariantAt(
          _selectedVariantIndex,
          preservePosition: false,
          forceBypassProxy: true,
          isAutoFallback: true,
        ),
      );
      return true;
    }

    // Stage 2: switch to next available transcoded/alternate quality variant.
    if (_autoFallbackStep < 2) {
      final nextIdx = _selectedVariantIndex + 1;
      if (nextIdx < _variants.length) {
        _autoFallbackStep = 2;
        final nextVariant = _variants[nextIdx];
        final keepProxyForHls =
            nextVariant.useLocalProxy && LocalStreamProxy.isPlaylistUrl(nextVariant.url);
        _showHudHint('原画格式兼容异常，已自动切换流畅线路');
        unawaited(
          _openVariantAt(
            nextIdx,
            preservePosition: false,
            forceBypassProxy: !keepProxyForHls,
            isAutoFallback: true,
          ),
        );
        return true;
      }
    }

    return false;
  }

  void _enterImmersiveIfMobile() {
    if (!_isMobile) return;
    if (_isShortDramaMode) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      return;
    }
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _restoreMobileOrientation() {
    if (!_isMobile) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const []);
  }

  void _syncShellImmersive({bool forceFalse = false}) {
    final next = forceFalse ? false : _isImmersive;
    if (_lastReportedShellImmersive == next) return;
    _lastReportedShellImmersive = next;
    _shellScope?.setPlayerImmersive(next);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellScope = KineoShellScope.maybeOf(context);
    _modalRoute = ModalRoute.of(context);
    _syncShellImmersive();
    _bindRouteTransitionIfNeeded();
  }

  void _bindRouteTransitionIfNeeded() {
    if (_routeTransitionSettled) return;
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.isCompleted) {
      _markRouteTransitionSettled(fromDependencies: true);
      return;
    }
    _hadEntranceAnimation = true;
    if (_routeAnimation == animation) return;
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatusChanged);
    _routeAnimation = animation;
    animation.addStatusListener(_onRouteAnimationStatusChanged);
    _routeTransitionFallbackTimer?.cancel();
    _routeTransitionFallbackTimer = Timer(
      const Duration(milliseconds: 420),
      () => _markRouteTransitionSettled(),
    );
  }

  void _onRouteAnimationStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _markRouteTransitionSettled();
    }
  }

  void _markRouteTransitionSettled({bool fromDependencies = false}) {
    if (_routeTransitionSettled) return;
    _routeTransitionSettled = true;
    _routeTransitionFallbackTimer?.cancel();
    _routeTransitionFallbackTimer = null;
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatusChanged);
    _routeAnimation = null;

    if (!mounted) return;
    _ensureNativePlayerInitialized();
    if (!fromDependencies) {
      setState(() {});
    }
    if (!widget.debugDisableNativePlayer && !_isLoadingVodDetail) {
      unawaited(_loadCurrentMedia());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestPlayerKeyboardFocus();
    });
  }

  void _bindDesktopWindowListener() {
    if (!_isDesktop) return;
    try {
      final win = WindowManager.instance.getCurrent();
      if (win != null) {
        _isDesktopFullscreen = win.isFullScreen;
        if (!widget.debugDisableNativePlayer) {
          _observedDesktopWindow = win;
          _desktopWindowListenerId = win.addListener(_onDesktopWindowEvent);
        }
      } else if (!widget.debugDisableNativePlayer) {
        _desktopWindowListenerId =
            WindowManager.instance.addListener(_onDesktopWindowEvent);
      }
    } catch (_) {
      // Ignore if running in headless test environment.
    }
  }

  void _unbindDesktopWindowListener() {
    final listenerId = _desktopWindowListenerId;
    final win = _observedDesktopWindow;
    _desktopWindowListenerId = null;
    _observedDesktopWindow = null;
    if (listenerId == null) return;
    try {
      if (win != null) {
        win.removeListener(listenerId);
      } else {
        WindowManager.instance.removeListener(listenerId);
      }
    } catch (_) {
      // Ignore on exit.
    }
  }

  void _onDesktopWindowEvent(WindowEvent event) {
    if (!mounted) return;
    switch (event) {
      case WindowEnteredFullScreenEvent():
      case WindowExitedFullScreenEvent():
        final isFs = event is WindowEnteredFullScreenEvent;
        if (_isDesktopFullscreen == isFs) return;
        setState(() {
          _isDesktopFullscreen = isFs;
          if (!isFs && !_isDesktopMiniWindow) {
            _isTheaterFullscreen = false;
          }
        });
        _syncShellImmersive();
        if (isFs && _showOsd) {
          _scheduleOsdAutoHide();
        }
      default:
        break;
    }
  }

  void _toggleTheaterFullscreen() {
    if (widget.isLiveMode) return;
    setState(() => _isTheaterFullscreen = !_isTheaterFullscreen);
    _syncShellImmersive();
    _showHudHint(_isTheaterFullscreen ? '影院全屏' : '退出影院全屏');
    _wakeOsd();
  }

  void _toggleAnyFullscreen() {
    if (_isDesktop) {
      _toggleDesktopFullscreen();
      return;
    }
    if (_isMobile) {
      final next = !_isMobileFullscreen;
      setState(() => _isMobileFullscreen = next);
      _syncShellImmersive();
      if (next) {
        _enterImmersiveIfMobile();
      } else {
        _restoreMobileOrientation();
      }
      _wakeOsd();
      return;
    }
    _toggleTheaterFullscreen();
  }

  void _exitImmersiveMode() {
    if (_isDesktop && _isDesktopFullscreen) {
      _toggleDesktopFullscreen();
    }
    if (_isTheaterFullscreen) {
      setState(() => _isTheaterFullscreen = false);
    }
    if (_isMobileFullscreen) {
      setState(() => _isMobileFullscreen = false);
      _restoreMobileOrientation();
    }
    _syncShellImmersive();
  }

  void _toggleDesktopFullscreen() {
    if (!_isDesktop) return;
    try {
      final win = WindowManager.instance.getCurrent();
      if (win == null) {
        _toggleTheaterFullscreen();
        return;
      }
      final next = !win.isFullScreen;
      win.isFullScreen = next;
      if (next) _enteredDesktopFullscreen = true;
      setState(() {
        _isDesktopFullscreen = next;
        if (!next) _isTheaterFullscreen = false;
      });
      _syncShellImmersive();
      if (next && _showOsd) {
        _scheduleOsdAutoHide();
      }
    } catch (_) {
      _toggleTheaterFullscreen();
    }
  }

  @override
  void dispose() {
    _unbindDesktopWindowListener();
    _syncShellImmersive(forceFalse: true);
    _routeTransitionFallbackTimer?.cancel();
    _routeTransitionFallbackTimer = null;
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatusChanged);
    _routeAnimation = null;
    _osdTimer?.cancel();
    _progressSaveTimer?.cancel();
    _hudHintTimer?.cancel();
    _statsTimer?.cancel();
    _sleepTimer?.cancel();
    _outroCountdownTimer?.cancel();
    _nextDramaCountdownTimer?.cancel();
    _liveChannelDigitTimer?.cancel();
    _techStatsTimer?.cancel();
    _liveMetricsTimer?.cancel();
    _nativeEdrTimeoutTimer?.cancel();
    _danmakuToastTimer?.cancel();
    _pageScrollController.removeListener(_onPageScroll);
    if (_danmakuSaveDebounce?.isActive ?? false) {
      _danmakuSaveDebounce?.cancel();
      if (widget.sourceManager.storage.isInitialized) {
        unawaited(
          widget.sourceManager.storage.saveDanmakuSettings(_danmakuSettings),
        );
      }
    }
    _persistWatchProgress(updateUi: false, force: true);
    if (_isApple && !widget.debugDisableNativePlayer) {
      _nativeEdrChannel.setMethodCallHandler(null);
      unawaited(_nativeEdrChannel.invokeMethod<void>('dispose').catchError((_) {}));
    }
    _pipSub?.cancel();
    _mediaCmdSub?.cancel();
    unawaited(_castService.dispose());
    if (_didAdjustBrightness) {
      unawaited(_bridge.resetBrightness());
    }
    if (_isDesktopMiniWindow) {
      unawaited(_bridge.setMiniPlayerMode(false));
    }
    if (_isAlwaysOnTop) {
      unawaited(_bridge.setAlwaysOnTop(false));
    }
    if (!widget.debugDisableNativePlayer || widget.platformBridge != null) {
      unawaited(_bridge.setWakelock(false));
      unawaited(_bridge.clearNowPlaying());
      if (_isBackgroundAudioMode) {
        unawaited(_bridge.setBackgroundPlayback(false));
      }
    }
    unawaited(_releaseActiveProxy());
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    HardwareKeyboard.instance.removeHandler(_handleHardwareKeyFallback);
    _playerFocusScopeNode.dispose();
    _keyboardFocusNode.dispose();
    _pageScrollController.dispose();
    _danmakuPositionNotifier.dispose();
    _osdPositionNotifier.dispose();
    _seekPreviewSecNotifier.dispose();
    _telemetryNotifier.dispose();
    _liveMetricsNotifier.dispose();
    _volumeNotifier.dispose();
    _osdVisibleNotifier.dispose();
    _hudHintNotifier.dispose();
    _sleepRemainingSecNotifier.dispose();
    _bufferedPositionNotifier.dispose();
    _restoreMobileOrientation();
    if (_isDesktop && _enteredDesktopFullscreen) {
      try {
        final win = WindowManager.instance.getCurrent();
        if (win != null && win.isFullScreen) {
          win.isFullScreen = false;
        }
      } catch (_) {
        // Ignore on exit.
      }
    }
    _player?.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Media Loading & Progress Persistence
  // ---------------------------------------------------------------------------

  PlaySource? get _currentSource {
    final vod = _activeVod;
    if (vod == null || vod.playSources.isEmpty) return null;
    final safeIdx = _routeIndex.clamp(0, vod.playSources.length - 1);
    return vod.playSources[safeIdx];
  }

  PlayEpisode? get _currentEpisode {
    final src = _currentSource;
    if (src == null || src.episodes.isEmpty) return null;
    final safeIdx = _episodeIndex.clamp(0, src.episodes.length - 1);
    return src.episodes[safeIdx];
  }

  bool get _hasPrevEpisode => _episodeIndex > 0;

  bool get _hasNextEpisode {
    final src = _currentSource;
    if (src == null) return false;
    return _episodeIndex + 1 < src.episodes.length;
  }

  LiveChannel? get _currentLiveChannel {
    if (widget.liveGroups.isEmpty) return null;
    final gIdx = _liveGroupIndex.clamp(0, widget.liveGroups.length - 1);
    final group = widget.liveGroups[gIdx];
    if (group.channels.isEmpty) return null;
    final cIdx = _liveChannelIndex.clamp(0, group.channels.length - 1);
    return group.channels[cIdx];
  }

  String get _displayTitle {
    if (widget.isLiveMode) {
      return _currentLiveChannel?.name ?? '电视直播';
    }
    final vodTitle = TitleCleaner.cleanTitle(_activeVod?.title ?? '');
    final epName = _currentEpisode?.name ??
        (_isLoadingVodDetail ? (widget.resumeHistory?.episodeName ?? '') : '');
    return epName.isNotEmpty ? '$vodTitle · $epName' : vodTitle;
  }

  Future<void> _loadCurrentMedia() async {
    if (!mounted) return;
    if (widget.isLiveMode) {
      await _loadCurrentLiveChannel();
      return;
    }

    final seq = ++_loadSeq;
    final ep = _currentEpisode;
    if (ep == null) {
      setState(() {
        _isResolving = false;
        _errorMessage = '当前线路暂无可播放剧集';
      });
      return;
    }

    setState(() {
      _isResolving = true;
      _errorMessage = '';
      _needsCloudAuth = false;
      _variants = const [];
      _selectedVariantIndex = 0;
      _hasReceivedValidPlayback = false;
      _retriedDirectWithoutProxy = false;
      _autoFallbackStep = 0;
      _resetEpisodeSkipGuards();
      if (widget.sourceManager.storage.isInitialized) {
        _skipConfig =
            widget.sourceManager.storage.getSkipIntroOutro(_skipMediaKey);
      }
      _bufferedPosition = Duration.zero;
      _bufferingPercent = 0;
      _danmakuInfo = null;
      _danmakuItems = const [];
      _danmakuHeatmap = null;
      _heatmapDurationSynced = false;
      _danmakuStatusNote = '';
      _externalSubtitles = const [];
      _isLoadingExternalSubtitles = false;
      _activeExternalSubUrl = '';
      _userChangedSubtitleTrack = false;
      _resolvingHint = ep.panProvider == 'baidu'
          ? '正在解析百度网盘...'
          : (ep.isPanLink ? '正在解析网盘视频...' : '正在加载视频流...');
      _qualityLabel = ep.panProvider == 'baidu'
          ? '自动'
          : (ep.isPanLink ? '4K 原画' : '直链');
    });

    if (_danmakuSettings.enabled &&
        _danmakuSettings.autoMatch &&
        _danmakuSettings.defaultAutoLoad) {
      unawaited(_triggerDanmakuAutoMatch(interactive: false));
    }

    await _releaseActiveProxy();

    // 1. Offline cache short-circuit: play completed downloaded episode directly!
    final vod = _activeVod;
    final localCachedPath = vod != null
        ? widget.sourceManager.downloadManager
            .findCompletedLocalPath(vod.vodKey, _episodeIndex)
        : null;
    if (localCachedPath != null &&
        localCachedPath.isNotEmpty &&
        File(localCachedPath).existsSync()) {
      if (!mounted || seq != _loadSeq) return;
      final offlineVariant = StreamVariant(
        label: '离线缓存',
        url: localCachedPath,
      );
      setState(() {
        _variants = [offlineVariant];
        _selectedVariantIndex = 0;
        _qualityLabel = '离线缓存';
        _chapters = const [];
      });
      await _openVariantAt(0, seq: seq, preservePosition: false);
      return;
    }

    // 2. Cellular data warning check (skip for local files & already accepted)
    final isLocalFileUrl = ep.url.startsWith('/') ||
        ep.url.startsWith('file://') ||
        (ep.url.length > 2 && ep.url[1] == ':');
    if (!isLocalFileUrl &&
        _prefs.cellularWarningEnabled &&
        !_cellularWarningAcceptedThisSession) {
      final netType = await _bridge.getNetworkType();
      if (!mounted || seq != _loadSeq) return;
      if (netType == 'cellular') {
        setState(() {
          _isResolving = false;
          _showCellularWarning = true;
          _showOsd = true;
        });
        return;
      }
    }

    try {
      final cacheKey = _episodeStreamCacheKey(_routeIndex, _episodeIndex, ep);
      final cachedStream = _preResolvedStreams.remove(cacheKey);
      final inFlight = cachedStream == null
          ? _inFlightPreResolves.remove(cacheKey)
          : null;
      final stream = cachedStream ??
          await (inFlight ?? widget.sourceManager.resolveEpisodeStream(ep));
      if (!mounted || seq != _loadSeq) return;

      final variants = stream.variants.isNotEmpty
          ? stream.variants
          : [
              StreamVariant(
                label: stream.qualityLabel.isNotEmpty
                    ? stream.qualityLabel
                    : '直链',
                url: stream.url,
                headers: stream.headers,
                useLocalProxy: stream.useLocalProxy,
                mirrorUrls: stream.mirrorUrls,
              ),
            ];

      setState(() {
        _variants = variants;
        _selectedVariantIndex = 0;
      });

      await _openVariantAt(
        0,
        seq: seq,
        preservePosition: false,
      );
    } on PanAuthRequiredException catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _isResolving = false;
        _needsCloudAuth = true;
        _errorMessage = e.message;
        _showOsd = true;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      final providerLabel = switch (ep.panProvider) {
        'quark' => '夸克网盘',
        'uc' => 'UC 网盘',
        'baidu' => '百度网盘',
        _ => '视频源',
      };
      setState(() {
        _isResolving = false;
        _errorMessage = PanResolver.formatErrorMessage(
          e,
          providerName: providerLabel,
        );
        _showOsd = true;
      });
    }
  }

  Future<void> _openVariantAt(
    int index, {
    int? seq,
    bool preservePosition = true,
    bool forceBypassProxy = false,
    bool isAutoFallback = false,
  }) async {
    if (index < 0 || index >= _variants.length) return;
    final activeSeq = seq ?? ++_loadSeq;
    final variant = _variants[index];

    if (!isAutoFallback) {
      _retriedDirectWithoutProxy = false;
      _autoFallbackStep = 0;
    }
    _hasReceivedValidPlayback = false;
    _nativeEdrFailed = false;
    _doviContainer = null;
    _doviContainerProfile = null;
    _mpvColorMatrix = null;
    _mpvColorLevels = null;
    _mpvPrimaries = null;
    _mpvGamma = null;
    _mpvPixelFormat = null;
    _mpvHwPixelFormat = null;
    _hasMpvVideoParams = false;
    _latchedDoviRpuStream = false;
    _appliedDoviShaderKey = null;
    await _disposeNativeEdrPlayer();
    await _clearMpvDoviFilters();

    if (preservePosition && _position.inMilliseconds > 2000) {
      _pendingSeekMs = _position.inMilliseconds;
    }

    final shouldUseProxy = variant.useLocalProxy && !forceBypassProxy;

    final ep = _currentEpisode;
    final epFileName = (ep != null && ep.panFileName.isNotEmpty)
        ? ep.panFileName
        : ep?.name;
    final adFilterEnabled = !widget.isLiveMode &&
        !forceBypassProxy &&
        !(ep?.isPanLink ?? false) &&
        LocalStreamProxy.isPlaylistUrl(variant.url) &&
        !variant.url.toLowerCase().contains('.mpd');

    final displayLabel = PlayerPage.formatQualityLabel(variant.label);
    setState(() {
      _selectedVariantIndex = index;
      _isResolving = true;
      _errorMessage = '';
      _bufferedPosition = Duration.zero;
      _bufferingPercent = 0;
      _activeDoviEngine = ActiveDoviEngine.none;
      _resolvingHint = isAutoFallback
          ? '正在自动兼容重连 ($displayLabel)...'
          : (preservePosition && displayLabel.isNotEmpty
              ? '正在切换至 $displayLabel...'
              : (displayLabel.isNotEmpty && displayLabel != '直链'
                  ? '正在加载 $displayLabel...'
                  : '正在加载视频流...'));
      _qualityLabel = displayLabel;
    });

    await _releaseActiveProxy();

    final prepared =
        await widget.sourceManager.panResolver.prepareStreamForPlayback(
      url: variant.url,
      headers: variant.headers,
      qualityLabel: variant.label,
      useLocalProxy: shouldUseProxy,
      fileName: epFileName,
      mirrorUrls: variant.mirrorUrls,
      enableVodAdFilter: adFilterEnabled,
    );

    if (!mounted || activeSeq != _loadSeq) {
      await widget.sourceManager.panResolver
          .releaseProxyStream(prepared.proxyToken);
      return;
    }

    _activeProxyToken = prepared.proxyToken;
    _isProxyAccelerated = prepared.isProxied;
    _activeStreamUrl = prepared.url;
    _activeStreamHeaders = prepared.headers;
    _startProxyStatsPollingIfNeeded();

    if (_isApple && prepared.isProxied && prepared.proxyToken != null) {
      final probeStats = await widget.sourceManager.panResolver
          .probeProxyStats(prepared.proxyToken)
          .timeout(
            const Duration(seconds: 4),
            onTimeout: () => ProxyStreamStats.empty,
          );
      if (!mounted || activeSeq != _loadSeq) return;
      _doviContainer = probeStats.container;
      _doviContainerProfile = probeStats.doviProfile;
    }

    setState(() {
      _isResolving = false;
      _qualityLabel = prepared.qualityLabel.isNotEmpty
          ? PlayerPage.formatQualityLabel(prepared.qualityLabel)
          : '直链';
    });

    final initialEngine = DoviP5Shader.selectEngine(
      _buildDoviDetectionInput(),
      isApple: _isApple,
      preference: _doviPref,
    );
    if (initialEngine == ActiveDoviEngine.nativeAppleEdr) {
      await _openInNativeAppleEdr(positionMs: _pendingSeekMs);
      if (!mounted || activeSeq != _loadSeq) return;
      if (preservePosition) {
        _showHudHint('已切换至 $displayLabel');
      }
      _persistWatchProgress();
      _scheduleOsdAutoHide();
      return;
    }

    await _mpvTuningFuture;
    if (!mounted || activeSeq != _loadSeq) return;

    await _doviSyncQueue;
    if (!mounted || activeSeq != _loadSeq) return;
    _hasMpvVideoParams = false;
    _latchedDoviRpuStream = false;
    _appliedDoviShaderKey = null;
    await _clearMpvDoviFilters();
    if (!mounted || activeSeq != _loadSeq) return;

    await _player?.open(
      Media(
        prepared.url,
        httpHeaders: prepared.headers.isNotEmpty ? prepared.headers : null,
      ),
    );
    if (!mounted || activeSeq != _loadSeq) return;
    _chapters = const [];
    _secondarySubTrackId = 'no';
    _scheduleDoviSync();
    await _player?.setRate(_speed);
    unawaited(_applyPlayerPreferencesToMpv());
    if (!mounted || activeSeq != _loadSeq) return;
    if (ep != null && ep.isPanLink) {
      unawaited(_loadCloudExternalSubtitles(ep, activeSeq));
    }
    if (preservePosition) {
      _showHudHint('已切换至 $displayLabel');
    }
    _persistWatchProgress();
    _scheduleOsdAutoHide();
  }

  Future<void> _loadCloudExternalSubtitles(
    PlayEpisode episode,
    int seq,
  ) async {
    if (_isLoadingExternalSubtitles) return;
    setState(() => _isLoadingExternalSubtitles = true);
    try {
      final tracks = await widget.sourceManager.resolveEpisodeSubtitles(
        episode,
        maxTracks: 3,
      );
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _externalSubtitles = tracks;
        _isLoadingExternalSubtitles = false;
      });
      if (tracks.isNotEmpty && !_userChangedSubtitleTrack) {
        final primary = tracks.first;
        await _mountExternalSubtitle(primary, announce: true);
      }
    } catch (_) {
      if (mounted && seq == _loadSeq) {
        setState(() => _isLoadingExternalSubtitles = false);
      }
    }
  }

  Future<void> _mountExternalSubtitle(
    kineo_models.SubtitleTrack sub, {
    bool announce = false,
  }) async {
    try {
      await _player?.setSubtitleTrack(
        SubtitleTrack.uri(
          sub.url,
          title: sub.title,
          language: sub.language.isNotEmpty ? sub.language : null,
        ),
      );
      if (!mounted) return;
      setState(() => _activeExternalSubUrl = sub.url);
      if (announce) {
        _showHudHint('已挂载 ${sub.title}');
      }
    } catch (_) {
      if (announce && mounted) {
        _showHudHint('外挂字幕挂载失败');
      }
    }
  }

  void _switchVodRoute(int nextRouteIndex) {
    final vod = _activeVod;
    if (vod == null ||
        nextRouteIndex < 0 ||
        nextRouteIndex >= vod.playSources.length ||
        nextRouteIndex == _routeIndex) {
      return;
    }
    _persistWatchProgress(updateUi: false, force: true);
    final currentEp = _currentEpisode;
    final parsedCur = currentEp != null
        ? PlayRecordMatcher.parseEpisodeFromName(
            currentEp.panFileName.isNotEmpty
                ? currentEp.panFileName
                : currentEp.name,
          )
        : (season: null, episode: null, isOva: false);
    final nextSource = vod.playSources[nextRouteIndex];
    final nextEpIdx = nextSource.episodes.isEmpty
        ? 0
        : PlayRecordMatcher.findEpisodeIndexInList(
            nextSource.episodes,
            episodeNumber: parsedCur.episode,
            seasonNumber: parsedCur.season,
            fallbackIndex: _episodeIndex,
          );
    final keepPos = _position.inMilliseconds > 2000 ? _position.inMilliseconds : 0;
    setState(() {
      _routeIndex = nextRouteIndex;
      _episodeIndex = nextEpIdx;
      _pendingSeekMs = keepPos;
      _resetPlaybackPosition();
      _duration = Duration.zero;
    });
    _showHudHint('切换线路：${nextSource.name}');
    if (!widget.debugDisableNativePlayer) {
      _loadCurrentMedia();
    }
  }

  Future<void> _loadCurrentLiveChannel() async {
    final seq = ++_loadSeq;
    final ch = _currentLiveChannel;
    if (ch == null || ch.urls.isEmpty) {
      setState(() {
        _isResolving = false;
        _errorMessage = '该频道暂无可用直播线路';
      });
      return;
    }

    final lineIdx = _liveLineIndex.clamp(0, ch.urls.length - 1);
    final url = ch.urls[lineIdx];
    final hadCustomSpeed = (_speed - 1.0).abs() > 0.01;
    _resetLiveStreamMetrics();
    _resetPlaybackPosition();
    setState(() {
      _isResolving = true;
      _errorMessage = '';
      _isLiveCatchupPlaying = false;
      _liveCatchupProgramTitle = '';
      _duration = Duration.zero;
      _bufferedPosition = Duration.zero;
      if (hadCustomSpeed) _speed = 1.0;
      _resolvingHint = '正在连接 ${ch.name}（线路 ${lineIdx + 1}）...';
      _qualityLabel = '直播 · 线路${lineIdx + 1}';
      _liveEpgSchedule = null;
    });

    unawaited(_loadLiveChannelEpg(ch, seq));

    await _releaseActiveProxy();
    if (_prefs.cellularWarningEnabled && !_cellularWarningAcceptedThisSession) {
      final netType = await _bridge.getNetworkType();
      if (!mounted || seq != _loadSeq) return;
      if (netType == 'cellular') {
        setState(() {
          _isResolving = false;
          _showCellularWarning = true;
          _showOsd = true;
        });
        return;
      }
    }
    try {
      await _mpvTuningFuture;
      if (!mounted || seq != _loadSeq) return;
      await _player?.open(
        Media(
          url,
          httpHeaders: ch.headers.isNotEmpty ? ch.headers : null,
        ),
      );
      if (hadCustomSpeed) {
        await _player?.setRate(1.0);
      }
      if (!mounted || seq != _loadSeq) return;
      setState(() => _isResolving = false);
      unawaited(_pollLiveStreamMetrics());
      _scheduleOsdAutoHide();
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _isResolving = false;
        _errorMessage = '直播流连接失败：$e';
        _showOsd = true;
      });
    }
  }

  Future<void> _playLiveCatchupProgram(
    LiveChannel channel,
    EpgProgram prog,
  ) async {
    final start = DateTime.fromMillisecondsSinceEpoch(prog.startTs * 1000);
    final end = DateTime.fromMillisecondsSinceEpoch(prog.endTs * 1000);
    final catchupUrl = buildCatchupUrl(
      channel,
      start,
      end,
      lineIndex: _liveLineIndex,
    );
    if (catchupUrl == null || catchupUrl.trim().isEmpty) {
      _showHudHint('该频道当前线路不支持回看');
      return;
    }
    final seq = ++_loadSeq;
    final expectedDuration = prog.endTs > prog.startTs
        ? Duration(seconds: prog.endTs - prog.startTs)
        : Duration.zero;
    _resetLiveStreamMetrics();
    _resetPlaybackPosition();
    setState(() {
      _isResolving = !widget.debugDisableNativePlayer;
      _errorMessage = '';
      _isLiveCatchupPlaying = true;
      _liveCatchupProgramTitle = prog.title;
      _duration = expectedDuration;
      _bufferedPosition = Duration.zero;
      _resolvingHint = '正在加载回看：${prog.title}...';
      _qualityLabel = '回看 · ${prog.startTimeShort}';
      _showOsd = true;
    });
    _showHudHint('回看：${prog.title}');
    if (widget.debugDisableNativePlayer) return;
    await _releaseActiveProxy();
    try {
      await _mpvTuningFuture;
      if (!mounted || seq != _loadSeq) return;
      await _player?.open(
        Media(
          catchupUrl,
          httpHeaders: channel.headers.isNotEmpty ? channel.headers : null,
        ),
      );
      if ((_speed - 1.0).abs() > 0.01) {
        await _player?.setRate(_speed);
      }
      if (!mounted || seq != _loadSeq) return;
      setState(() => _isResolving = false);
      unawaited(_pollLiveStreamMetrics());
      _scheduleOsdAutoHide();
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _isResolving = false;
        _errorMessage = '回看流连接失败：$e';
        _showOsd = true;
      });
    }
  }

  void _switchLiveChannelDelta(int delta) {
    if (!widget.isLiveMode || widget.liveGroups.isEmpty || delta == 0) return;
    final gIdx = _liveGroupIndex.clamp(0, widget.liveGroups.length - 1);
    final group = widget.liveGroups[gIdx];
    if (group.channels.isEmpty) return;
    final count = group.channels.length;
    final nextIdx = ((_liveChannelIndex + delta) % count + count) % count;
    if (nextIdx == _liveChannelIndex && count <= 1) return;
    setState(() {
      _liveChannelIndex = nextIdx;
      _liveLineIndex = 0;
    });
    _showHudHint('频道 ${nextIdx + 1} · ${group.channels[nextIdx].name}');
    if (!widget.debugDisableNativePlayer) {
      unawaited(_loadCurrentLiveChannel());
    }
  }

  void _appendLiveChannelDigit(int digit) {
    if (!widget.isLiveMode || widget.liveGroups.isEmpty) return;
    _liveChannelDigitTimer?.cancel();
    var nextBuf = '$_liveChannelDigitsBuffer$digit';
    if (nextBuf.length > 4) {
      nextBuf = nextBuf.substring(nextBuf.length - 4);
    }
    _liveChannelDigitsBuffer = nextBuf;
    _showHudHint('频道号 $nextBuf');
    _liveChannelDigitTimer = Timer(
      const Duration(milliseconds: 1200),
      _commitLiveChannelDigits,
    );
  }

  void _commitLiveChannelDigits() {
    _liveChannelDigitTimer?.cancel();
    _liveChannelDigitTimer = null;
    final raw = _liveChannelDigitsBuffer;
    _liveChannelDigitsBuffer = '';
    final numVal = int.tryParse(raw);
    if (numVal == null || numVal <= 0 || !mounted || widget.liveGroups.isEmpty) {
      return;
    }
    final gIdx = _liveGroupIndex.clamp(0, widget.liveGroups.length - 1);
    final curGroup = widget.liveGroups[gIdx];
    if (numVal <= curGroup.channels.length) {
      final targetIdx = numVal - 1;
      setState(() {
        _liveChannelIndex = targetIdx;
        _liveLineIndex = 0;
      });
      _showHudHint('切换至 $numVal · ${curGroup.channels[targetIdx].name}');
      if (!widget.debugDisableNativePlayer) {
        unawaited(_loadCurrentLiveChannel());
      }
      return;
    }
    // Fallback: index across all live groups (1-based)
    var remaining = numVal - 1;
    for (var gi = 0; gi < widget.liveGroups.length; gi++) {
      final chs = widget.liveGroups[gi].channels;
      if (remaining < chs.length) {
        setState(() {
          _liveGroupIndex = gi;
          _liveChannelIndex = remaining;
          _liveLineIndex = 0;
        });
        _showHudHint('切换至 $numVal · ${chs[remaining].name}');
        if (!widget.debugDisableNativePlayer) {
          unawaited(_loadCurrentLiveChannel());
        }
        return;
      }
      remaining -= chs.length;
    }
    _showHudHint('未找到频道号 $numVal');
  }

  Future<void> _loadLiveChannelEpg(LiveChannel channel, int seq) async {
    final epgUrl = widget.sourceManager.resolveEffectiveEpgUrl(
      playlistTvgUrl: widget.liveEpgUrl,
    );
    if (epgUrl.isEmpty) return;
    try {
      final schedule = await widget.sourceManager.epgService.queryChannel(
        epgUrl: epgUrl,
        channelName: channel.name,
        tvgId: channel.epgId,
      );
      if (!mounted || seq != _loadSeq) return;
      setState(() => _liveEpgSchedule = schedule);
    } catch (_) {
      // Best-effort EPG fetch; never disrupt live playback.
    }
  }

  Future<void> _probeCurrentLiveChannelLines(
    LiveChannel channel,
    StateSetter? sheetSetState,
  ) async {
    if (_isProbingLiveLines || channel.urls.isEmpty) return;
    setState(() => _isProbingLiveLines = true);
    sheetSetState?.call(() {});
    try {
      final results = await widget.sourceManager.liveEngine.probeLines(
        channel.urls,
        headers: channel.headers,
        concurrency: 6,
      );
      if (!mounted) return;
      final nextMap = Map<String, LiveLineProbeResult>.from(_liveLineProbes);
      for (final r in results) {
        nextMap[r.url] = r;
      }
      setState(() {
        _liveLineProbes = nextMap;
        _isProbingLiveLines = false;
      });
      sheetSetState?.call(() {});
    } catch (_) {
      if (mounted) {
        setState(() => _isProbingLiveLines = false);
        sheetSetState?.call(() {});
      }
    }
  }

  void _playEpisode(int index, {int seekMs = 0}) {
    final src = _currentSource;
    if (src == null || index < 0 || index >= src.episodes.length) return;
    _cancelNextDramaCountdown();
    _persistWatchProgress(updateUi: false, force: true);
    setState(() {
      _episodeIndex = index;
      _pendingSeekMs = seekMs;
      _resetEpisodeSkipGuards();
      _resetPlaybackPosition();
      _duration = widget.debugDisableNativePlayer &&
              widget.debugInitialDurationMs > 0
          ? Duration(milliseconds: widget.debugInitialDurationMs)
          : Duration.zero;
    });
    if (!widget.debugDisableNativePlayer) {
      _loadCurrentMedia();
    } else if (_duration.inMilliseconds > 0) {
      _maybeApplyAutoSkip(_position, fromDurationReady: true);
    }
  }

  void _persistWatchProgress({bool updateUi = false, bool force = false}) {
    final vod = _activeVod;
    final ep = _currentEpisode;
    final src = _currentSource;
    if (vod == null || ep == null) return;
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return;
    // Never overwrite valid resume progress with 0 while resolving, errored,
    // before duration is loaded, or before the initial resume seek has executed.
    if (_isLoadingVodDetail ||
        _isResolving ||
        _errorMessage.isNotEmpty ||
        _duration.inMilliseconds <= 0 ||
        _pendingSeekMs > 0) {
      return;
    }
    final posMs = _position.inMilliseconds;
    final durMs = _duration.inMilliseconds;
    final progressKey = '${vod.vodKey}:$_routeIndex:$_episodeIndex';
    if (!force &&
        progressKey == _lastPersistedProgressKey &&
        _lastPersistedPosMs >= 0 &&
        (posMs - _lastPersistedPosMs).abs() < 2000) {
      return;
    }
    _lastPersistedProgressKey = progressKey;
    _lastPersistedPosMs = posMs;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final existing = storage.findWatchHistoryForVod(vod);
    final epMap = Map<String, EpisodeProgressEntry>.from(
      existing?.episodeProgress ?? const {},
    );
    final parsedEp = PlayRecordMatcher.parseEpisodeFromName(
      ep.panFileName.isNotEmpty ? ep.panFileName : ep.name,
    );
    epMap['$_episodeIndex'] = EpisodeProgressEntry(
      positionMs: posMs,
      durationMs: durMs,
      updatedAt: nowMs,
      season: parsedEp.season,
      episode: parsedEp.episode,
    );
    _episodeProgress = epMap;
    if (updateUi && mounted) {
      setState(() {});
    }

    final totalEps = src != null && src.episodes.isNotEmpty
        ? src.episodes.length
        : 1;
    final shareUrl = ep.isPanLink ? ep.url : '';
    final effectivePoster = _resolveEffectivePosterUrl(
      vod: vod,
      existing: existing,
    );
    final effectiveYear = vod.year.isNotEmpty
        ? vod.year
        : ((_meta?.year.isNotEmpty == true)
            ? _meta!.year
            : (existing?.year ?? ''));
    final effectiveTmdbId = (existing?.tmdbId.isNotEmpty == true)
        ? existing!.tmdbId
        : (_meta?.tmdbId != null ? '${_meta!.tmdbId}' : '');
    final effectiveMediaType = totalEps > 1
        ? 'tv'
        : ((_meta?.mediaType.isNotEmpty == true)
            ? _meta!.mediaType
            : (existing?.mediaType ?? ''));

    unawaited(
      storage
          .upsertWatchHistory(
            WatchHistoryItem(
              vodKey: vod.vodKey,
              siteKey: vod.siteKey,
              siteName: vod.siteName,
              vodId: vod.id,
              title: TitleCleaner.cleanTitle(vod.title),
              posterUrl: effectivePoster,
              episodeName: ep.name,
              episodeIndex: _episodeIndex,
              routeIndex: _routeIndex,
              positionMs: posMs,
              durationMs: durMs,
              updatedAt: nowMs,
              year: effectiveYear,
              tmdbId: effectiveTmdbId,
              mediaType: effectiveMediaType,
              totalEpisodes: totalEps,
              shareUrl: shareUrl,
              passcode: ep.passcode,
              panProvider: ep.panProvider,
              routeName: src?.name ?? '',
              episodeProgress: epMap,
              isShortDrama: _isShortDramaMode,
            ),
          )
          .then((_) => widget.sourceManager.notifyWatchHistoryChanged())
          .catchError((_) {}),
    );
  }

  // ---------------------------------------------------------------------------
  // Danmaku Lifecycle, Auto-Match, Preload & Popover/Panel Modals
  // ---------------------------------------------------------------------------

  String get _danmakuMediaKey {
    final vod = _activeVod;
    if (vod == null) return '';
    return PlayRecordMatcher.canonicalMediaKey(
      title: vod.title,
      year: vod.year,
      episodeName: _currentEpisode?.name ?? '',
      fallbackKey: vod.vodKey,
    );
  }

  void _showDanmakuToast(String text) {
    _danmakuToastTimer?.cancel();
    if (!mounted) return;
    setState(() => _danmakuToast = text);
    _danmakuToastTimer = Timer(const Duration(milliseconds: 3200), () {
      if (mounted) setState(() => _danmakuToast = '');
    });
  }

  String _resolveEpisodeDanmakuUrl(
    VodItem vod,
    PlayEpisode ep, {
    required int episodeIndex,
    int? episodeNumber,
    int? seasonNumber,
  }) {
    final site = widget.sourceManager.siteByKey(vod.siteKey);
    return DanmakuSourceUrlResolver.resolve(
      vod: vod,
      episode: ep,
      site: site,
      episodeIndex: episodeIndex,
      episodeNumber: episodeNumber,
      seasonNumber: seasonNumber,
      cleanTitle: TitleCleaner.cleanTitle(vod.title),
    );
  }

  String _sourceDanmakuLabelFor(VodItem vod) {
    final siteName = vod.siteName.trim();
    return siteName.isNotEmpty ? '$siteName · 弹幕' : '站源弹幕';
  }

  Future<void> _triggerDanmakuAutoMatch({required bool interactive}) async {
    if (widget.isLiveMode || !mounted) return;
    final vod = _activeVod;
    final ep = _currentEpisode;
    final src = _currentSource;
    if (vod == null || ep == null) return;

    final seq = ++_danmakuMatchSeq;
    setState(() {
      _danmakuMatching = true;
      _danmakuStatusNote = '正在自动匹配弹幕...';
    });

    final fileName = ep.panFileName.isNotEmpty ? ep.panFileName : ep.name;
    final parsedEp = PlayRecordMatcher.parseEpisodeFromName(fileName);
    final seasonNum =
        parsedEp.season ?? PlayRecordMatcher.extractSeasonHint(vod.title);
    final totalFiles = src != null && src.episodes.isNotEmpty
        ? src.episodes.length
        : 1;
    final durSec =
        _duration.inSeconds > 10 ? _duration.inMilliseconds / 1000.0 : null;
    final sourceDanmakuUrl = _resolveEpisodeDanmakuUrl(
      vod,
      ep,
      episodeIndex: _episodeIndex,
      episodeNumber: parsedEp.episode,
      seasonNumber: seasonNum,
    );

    final outcome = await widget.sourceManager.danmakuService.autoMatchAndLoad(
      title: TitleCleaner.cleanTitle(vod.title),
      fileName: fileName,
      year: vod.year,
      episodeIndex: _episodeIndex,
      episodeNumber: parsedEp.episode,
      seasonNumber: seasonNum,
      totalFiles: totalFiles,
      mediaKey: _danmakuMediaKey,
      durationHintSec: durSec,
      sourceDanmakuUrl: sourceDanmakuUrl,
      sourceDanmakuLabel: _sourceDanmakuLabelFor(vod),
      preferShortDramaSource: _isShortDramaMode || _isShortDramaCandidate,
      isStale: () => !mounted || seq != _danmakuMatchSeq,
      settingsOverride: _danmakuSettings,
    );

    if (!mounted || seq != _danmakuMatchSeq) return;
    setState(() => _danmakuMatching = false);

    if (outcome.kind == DanmakuAutoMatchKind.loaded && outcome.loaded != null) {
      _applyLoadedDanmaku(outcome.loaded!);
    } else {
      setState(() {
        _danmakuStatusNote = outcome.message.isNotEmpty
            ? outcome.message
            : '未自动匹配到弹幕，可在右侧「弹幕」栏手动搜索';
      });
      if (interactive) {
        if (_isImmersive) {
          _showDanmakuMatchPanel();
        } else {
          setState(() {
            _isRightPanelCollapsed = false;
            _rightTab = PlayerRightTab.danmaku;
          });
        }
      }
    }
  }

  void _applyLoadedDanmaku(DanmakuLoadResult result) {
    if (!mounted) return;
    _danmakuPositionNotifier.value = _position;
    setState(() {
      _danmakuInfo = result.info;
      _danmakuItems = result.items;
      _danmakuHeatmap = result.heatmap;
      _heatmapDurationSynced = _duration.inSeconds > 10;
      _danmakuVisible = true;
      _danmakuStatusNote = '';
    });
    _showDanmakuToast(
      '已加载 ${result.info.renderedCount} 条弹幕（原始 ${result.info.totalCount} 条）',
    );
    if (_duration.inSeconds > 10 && _danmakuSettings.heatmapEnabled) {
      unawaited(
        _recomputeDanmakuHeatmapForDuration(_duration.inMilliseconds / 1000.0),
      );
    }
    if (_danmakuSettings.preloadNext && _hasNextEpisode) {
      if (result.info.animeId != null && result.info.animeId! > 0) {
        unawaited(
          _preloadNextEpisodeDanmaku(
            result.info.animeId!,
            result.info.episodeId,
          ),
        );
      } else {
        final vod = _activeVod;
        final src = _currentSource;
        final nextIdx = _episodeIndex + 1;
        if (vod != null && src != null && nextIdx < src.episodes.length) {
          final nextEp = src.episodes[nextIdx];
          final nextFileName =
              nextEp.panFileName.isNotEmpty ? nextEp.panFileName : nextEp.name;
          final nextParsed = PlayRecordMatcher.parseEpisodeFromName(nextFileName);
          final nextUrl = _resolveEpisodeDanmakuUrl(
            vod,
            nextEp,
            episodeIndex: nextIdx,
            episodeNumber: nextParsed.episode,
            seasonNumber:
                nextParsed.season ?? PlayRecordMatcher.extractSeasonHint(vod.title),
          );
          if (nextUrl.isNotEmpty) {
            unawaited(
              widget.sourceManager.danmakuService.preloadRemoteUrl(
                nextUrl,
                settingsOverride: _danmakuSettings,
              ),
            );
          }
        }
      }
    }
  }

  Future<void> _recomputeDanmakuHeatmapForDuration(double durationSec) async {
    final info = _danmakuInfo;
    if (info == null || durationSec <= 10) return;
    _heatmapDurationSynced = true;
    final updated = await widget.sourceManager.danmakuService.recomputeHeatmap(
      info.episodeId,
      durationHintSec: durationSec,
      bucketCount: 120,
      settingsOverride: _danmakuSettings,
    );
    if (mounted && updated != null && _danmakuInfo?.episodeId == info.episodeId) {
      setState(() => _danmakuHeatmap = updated);
    }
  }

  Future<void> _preloadNextEpisodeDanmaku(int animeId, int currentEpId) async {
    try {
      final resp =
          await widget.sourceManager.danmakuService.getEpisodes(animeId);
      final curIdx = resp.episodes.indexWhere((e) => e.episodeId == currentEpId);
      if (curIdx >= 0 && curIdx + 1 < resp.episodes.length) {
        await widget.sourceManager.danmakuService.preloadEpisode(
          resp.episodes[curIdx + 1].episodeId,
          settingsOverride: _danmakuSettings,
        );
      }
    } catch (_) {
      // Silent best-effort preload.
    }
  }

  Future<void> _reloadCurrentDanmakuFromCache() async {
    final info = _danmakuInfo;
    if (info == null || !mounted) return;
    try {
      final res = await widget.sourceManager.danmakuService.loadEpisode(
        episodeId: info.episodeId,
        animeId: info.animeId,
        animeTitle: info.animeTitle,
        episodeTitle: info.episodeTitle,
        forceRefresh: false,
        durationHintSec:
            _duration.inSeconds > 10 ? _duration.inMilliseconds / 1000.0 : null,
        settingsOverride: _danmakuSettings,
      );
      if (!mounted) return;
      setState(() {
        _danmakuInfo = res.info;
        _danmakuItems = res.items;
        _danmakuHeatmap = res.heatmap;
      });
    } catch (_) {}
  }

  void _updateDanmakuSettings(DanmakuSettings next) {
    final prev = _danmakuSettings;
    final reloadNeeded =
        next.traditionalToSimplified != prev.traditionalToSimplified ||
            next.maxCount != prev.maxCount;
    final enabledChanged = next.enabled != prev.enabled;
    setState(() {
      _danmakuSettings = next;
      if (enabledChanged) {
        _danmakuVisible = next.enabled;
      }
    });
    _danmakuSaveDebounce?.cancel();
    _danmakuSaveDebounce = Timer(const Duration(milliseconds: 280), () {
      if (widget.sourceManager.storage.isInitialized) {
        unawaited(widget.sourceManager.storage.saveDanmakuSettings(next));
      }
    });
    if (reloadNeeded && _danmakuInfo != null) {
      unawaited(_reloadCurrentDanmakuFromCache());
    }
  }

  void _handleDanmakuQuickToggle() {
    if (widget.isLiveMode) return;
    if (_danmakuInfo == null) {
      if (!_isImmersive) {
        setState(() {
          _isRightPanelCollapsed = false;
          _rightTab = PlayerRightTab.danmaku;
        });
      }
      if (!_danmakuMatching) {
        unawaited(_triggerDanmakuAutoMatch(interactive: true));
      }
      _wakeOsd();
      return;
    }
    final nextVisible = !_danmakuVisible;
    if (nextVisible) {
      _danmakuPositionNotifier.value = _position;
    }
    setState(() => _danmakuVisible = nextVisible);
    _showHudHint(_danmakuVisible ? '弹幕：开启' : '弹幕：关闭');
    _wakeOsd();
  }

  void _showDanmakuStyleSheet() {
    if (widget.isLiveMode) return;
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => DanmakuStyleSheet(
        initialSettings: _danmakuSettings,
        danmakuService: widget.sourceManager.danmakuService,
        renderedCount: _danmakuItems.length,
        visible: _danmakuVisible,
        hasLoaded: _danmakuInfo != null,
        onSettingsChanged: _updateDanmakuSettings,
        onToggleVisible: _handleDanmakuQuickToggle,
        onOpenMatchPanel: _showDanmakuMatchPanel,
      ),
    );
  }

  void _showDanmakuMatchPanel({int initialSubTab = 0}) {
    if (widget.isLiveMode) return;
    final vod = _activeVod;
    final ep = _currentEpisode;
    final src = _currentSource;
    if (vod == null) return;
    final fileName = ep == null
        ? ''
        : (ep.panFileName.isNotEmpty ? ep.panFileName : ep.name);
    final parsedEp = PlayRecordMatcher.parseEpisodeFromName(fileName);
    final seasonNum =
        parsedEp.season ?? PlayRecordMatcher.extractSeasonHint(vod.title);
    final sourceDanmakuUrl = ep == null
        ? ''
        : _resolveEpisodeDanmakuUrl(
            vod,
            ep,
            episodeIndex: _episodeIndex,
            episodeNumber: parsedEp.episode,
            seasonNumber: seasonNum,
          );
    final p = context.kineo;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => DanmakuPanelSheet(
        danmakuService: widget.sourceManager.danmakuService,
        mediaTitle: TitleCleaner.cleanTitle(vod.title),
        fileName: fileName,
        year: vod.year,
        episodeIndex: _episodeIndex,
        episodeNumber: parsedEp.episode,
        seasonNumber: seasonNum,
        totalFiles: src != null && src.episodes.isNotEmpty
            ? src.episodes.length
            : 1,
        mediaKey: _danmakuMediaKey,
        durationSec:
            _duration.inSeconds > 10 ? _duration.inMilliseconds / 1000.0 : null,
        sourceDanmakuUrl: sourceDanmakuUrl,
        sourceDanmakuLabel: _sourceDanmakuLabelFor(vod),
        preferShortDramaSource: _isShortDramaMode || _isShortDramaCandidate,
        loadedInfo: _danmakuInfo,
        isMatching: _danmakuMatching,
        visible: _danmakuVisible,
        statusNote: _danmakuStatusNote,
        initialSubTab: initialSubTab,
        onDanmakuLoaded: _applyLoadedDanmaku,
        onToggleVisible: _handleDanmakuQuickToggle,
        onFiltersUpdated: _reloadCurrentDanmakuFromCache,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // OSD, Gestures & Keyboard Shortcuts
  // ---------------------------------------------------------------------------

  bool _shouldHideMouseCursor({required bool showOsd}) {
    if (!_isImmersive || _isDesktopMiniWindow || _isInPipMode) {
      return false;
    }
    if (showOsd ||
        !_isPlaying ||
        _isDraggingSlider ||
        _errorMessage.isNotEmpty ||
        _showCellularWarning ||
        _showPlaybackCompletedOverlay) {
      return false;
    }
    return true;
  }

  void _onVideoStageHover(PointerHoverEvent event) {
    final pos = event.position;
    final lastPos = _lastHoverPosition;
    if (lastPos != null && (pos - lastPos).distanceSquared < 1.0) {
      return;
    }
    _lastHoverPosition = pos;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_showOsd && nowMs - _lastHoverWakeMs < 250) {
      return;
    }
    _lastHoverWakeMs = nowMs;
    _wakeOsd();
  }

  void _wakeOsd() {
    if (!_showOsd) {
      _osdPositionNotifier.value = _position;
      _showOsd = true;
      _notifyTelemetryIfChanged(force: true);
    }
    _scheduleOsdAutoHide();
  }

  void _toggleOsd() {
    final next = !_showOsd;
    if (next) {
      _osdPositionNotifier.value = _position;
    }
    _showOsd = next;
    if (next) {
      _notifyTelemetryIfChanged(force: true);
      _scheduleOsdAutoHide();
    } else {
      _osdTimer?.cancel();
    }
  }

  void _scheduleOsdAutoHide() {
    _osdTimer?.cancel();
    _osdTimer = Timer(const Duration(milliseconds: 3500), () {
      if (!mounted) return;
      if (_isPlaying && !_isDraggingSlider && _errorMessage.isEmpty) {
        _showOsd = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _requestPlayerKeyboardFocus();
        });
      }
    });
  }

  void _showHudHint(String text) {
    _hudHintTimer?.cancel();
    _hudHintNotifier.value = text;
    _hudHintTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) _hudHintNotifier.value = '';
    });
  }

  void _seekRelative(int deltaSeconds) {
    if (!_supportsTimelineSeek || _duration.inMilliseconds <= 0) return;
    final nextMs = (_position.inMilliseconds + deltaSeconds * 1000)
        .clamp(0, _duration.inMilliseconds);
    final target = Duration(milliseconds: nextMs);
    _handleManualSeekTo(target);
    _pushLivePosition(target, forceOsd: true, checkAutoSkip: false);
    unawaited(_seekToPosition(target));
    _showHudHint(deltaSeconds > 0 ? '+${deltaSeconds}s' : '${deltaSeconds}s');
    _wakeOsd();
  }

  void _adjustVolume(double delta) {
    final maxVol = _isNativeEdrActive
        ? 100.0
        : _prefs.volumeBoostMax.clamp(100.0, 300.0);
    final next = (_volume + delta).clamp(0.0, maxVol);
    if (next > 0) _lastNonZeroVolume = next;
    unawaited(_setPlaybackVolume(next));
    _showHudHint('音量 ${next.round()}%');
    _wakeOsd();
  }

  void _adjustPlaybackSpeed(double delta) {
    if (!_supportsTimelineSeek) return;
    final next = ((_speed + delta) * 100).round() / 100.0;
    final clamped = next.clamp(0.25, 3.0);
    unawaited(_setPlaybackRate(clamped));
    _showHudHint('倍速 ${clamped}x');
    _wakeOsd();
  }

  void _resetPlaybackSpeed() {
    if (!_supportsTimelineSeek) return;
    unawaited(_setPlaybackRate(1.0));
    _showHudHint('倍速 1.0x');
    _wakeOsd();
  }

  Future<void> _stepFrame({required bool forward}) async {
    if (!_supportsTimelineSeek) return;
    if (_isNativeEdrActive) {
      _seekRelative(forward ? 1 : -1);
      return;
    }
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      try {
        await platform.command([forward ? 'frame-step' : 'frame-back-step']);
      } catch (_) {}
    }
    _showHudHint(forward ? '下一帧' : '上一帧');
    _wakeOsd();
  }

  void _seekToPercent(int percent) {
    if (!_supportsTimelineSeek || _duration.inMilliseconds <= 0) return;
    final clampedPct = percent.clamp(0, 95);
    final targetMs = (_duration.inMilliseconds * clampedPct / 100.0).round();
    final target = Duration(milliseconds: targetMs);
    _handleManualSeekTo(target);
    _pushLivePosition(target, forceOsd: true, checkAutoSkip: false);
    unawaited(_seekToPosition(target));
    _showHudHint('跳转至 $clampedPct% (${formatPlaybackTime(targetMs)})');
    _wakeOsd();
  }

  void _toggleScreenLock() {
    setState(() {
      _isLocked = !_isLocked;
      if (_isLocked) {
        _showOsd = false;
      }
    });
    _showHudHint(_isLocked ? '屏幕已锁定' : '屏幕已解锁');
    if (!_isLocked) _wakeOsd();
  }

  void _toggleStatsOverlay() {
    final next = !_showStatsOverlay;
    setState(() => _showStatsOverlay = next);
    _techStatsTimer?.cancel();
    _techStatsTimer = null;
    if (next) {
      unawaited(_pollMpvTechStats());
      _techStatsTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_pollMpvTechStats()),
      );
    }
    _showHudHint(next ? '已开启统计信息' : '已关闭统计信息');
  }

  Future<void> _pollMpvTechStats() async {
    if (!mounted || !_showStatsOverlay) return;
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;
    final stats = await collectMpvStats(
      platform,
      proxySpeedBps: _proxySpeedBps,
    );
    if (mounted) {
      if (stats.hasResolution) {
        _mpvVideoWidth = stats.width;
        _mpvVideoHeight = stats.height;
      }
      if (stats.fps > 0) {
        _mpvVideoFps = stats.fps;
      }
      if (widget.isLiveMode) {
        _notifyLiveMetricsIfChanged();
      }
    }
    if (mounted && _showStatsOverlay) {
      setState(() => _techStats = stats);
    }
  }

  void _resetLiveStreamMetrics() {
    _mpvVideoWidth = null;
    _mpvVideoHeight = null;
    _mpvVideoFps = null;
    _notifyLiveMetricsIfChanged();
  }

  void _notifyLiveMetricsIfChanged() {
    final snap =
        '${_mpvVideoWidth ?? 0}x${_mpvVideoHeight ?? 0}@${_mpvVideoFps?.toStringAsFixed(2) ?? ''}';
    if (snap != _lastLiveMetricsSnapshot) {
      _lastLiveMetricsSnapshot = snap;
      _liveMetricsNotifier.value++;
    }
  }

  Future<void> _pollLiveStreamMetrics() async {
    if (!mounted ||
        !widget.isLiveMode ||
        widget.debugDisableNativePlayer ||
        _isResolving ||
        _errorMessage.isNotEmpty ||
        _isPollingLiveMetrics) {
      return;
    }
    if (!_isPlaying &&
        (_mpvVideoWidth ?? 0) > 0 &&
        (_mpvVideoHeight ?? 0) > 0 &&
        (_mpvVideoFps ?? 0) > 0) {
      return;
    }
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;
    _isPollingLiveMetrics = true;
    final seq = _loadSeq;
    try {
      final needDims =
          (_mpvVideoWidth ?? 0) <= 0 || (_mpvVideoHeight ?? 0) <= 0;
      final metrics = await collectLiveStreamMetrics(
        platform,
        includeDimensions: needDims,
      );
      if (!mounted || seq != _loadSeq) return;
      if (metrics.width > 0 && metrics.height > 0) {
        _mpvVideoWidth = metrics.width;
        _mpvVideoHeight = metrics.height;
      }
      if (metrics.fps > 0) {
        _mpvVideoFps = metrics.fps;
      }
      _notifyLiveMetricsIfChanged();
    } finally {
      _isPollingLiveMetrics = false;
    }
  }

  Future<void> _refreshMpvChapters() async {
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;
    final list = await readMpvChapters(platform);
    if (mounted && list.length != _chapters.length) {
      setState(() => _chapters = list);
    }
  }

  Future<void> _refreshNativeEdrTracks() async {
    if (!_isNativeEdrActive) return;
    final tracks = await _bridge.getEdrTracks();
    if (!mounted) return;
    setState(() {
      _nativeEdrAudioTracks = tracks.audio;
      _nativeEdrSubtitleTracks = tracks.subtitle;
    });
  }

  Future<void> _captureScreenshot() async {
    if (_isNativeEdrActive) {
      _showHudHint('原生 EDR 模式下请使用系统截图');
      return;
    }
    final platform = _player?.platform;
    if (platform is! NativePlayer) {
      _showHudHint('播放器未就绪，无法截图');
      return;
    }
    final path = await captureMpvScreenshot(platform, includeSubtitles: true);
    if (!mounted) return;
    if (path != null && path.isNotEmpty) {
      final name = path.split(Platform.pathSeparator).last;
      _showHudHint('截图已保存：$name');
    } else {
      _showHudHint('截图失败');
    }
  }

  Future<void> _captureGifBurst() async {
    if (_isNativeEdrActive) {
      _showHudHint('原生 EDR 模式暂不支持连拍截取');
      return;
    }
    final platform = _player?.platform;
    if (platform is! NativePlayer) {
      _showHudHint('播放器未就绪，无法连拍');
      return;
    }
    _showHudHint('正在截取连拍动图...');
    final path = await captureMpvGifBurst(platform);
    if (!mounted) return;
    if (path != null && path.isNotEmpty) {
      final name = path.split(Platform.pathSeparator).last;
      _showHudHint('动图已保存：$name');
    } else {
      _showHudHint('连拍截取失败');
    }
  }

  Future<void> _toggleAlwaysOnTop() async {
    if (!_isDesktop && widget.platformBridge == null) return;
    final next = !_isAlwaysOnTop;
    final ok = await _bridge.setAlwaysOnTop(next);
    if (!mounted) return;
    setState(() => _isAlwaysOnTop = ok ? next : _bridge.isAlwaysOnTop);
    _showHudHint(_isAlwaysOnTop ? '已开启窗口置顶' : '已取消窗口置顶');
  }

  Future<void> _toggleDesktopMiniWindow() async {
    if (!_isDesktop && widget.platformBridge == null) return;
    final next = !_isDesktopMiniWindow;
    final ok = await _bridge.setMiniPlayerMode(next);
    if (!mounted) return;
    setState(() {
      _isDesktopMiniWindow = ok ? next : _bridge.isMiniPlayerMode;
      if (_isDesktopMiniWindow && !widget.isLiveMode) {
        _isTheaterFullscreen = true;
      } else if (!_isDesktopMiniWindow && !widget.isLiveMode) {
        _isTheaterFullscreen = false;
      }
    });
    _syncShellImmersive();
    _showHudHint(_isDesktopMiniWindow ? '已切换至迷你小窗' : '已还原主窗口');
  }

  Future<void> _enterSystemPip() async {
    final w = (_mpvVideoWidth != null && _mpvVideoWidth! > 0)
        ? _mpvVideoWidth!
        : 16;
    final h = (_mpvVideoHeight != null && _mpvVideoHeight! > 0)
        ? _mpvVideoHeight!
        : 9;
    final ok = await _bridge.enterPip(aspectWidth: w, aspectHeight: h);
    if (!mounted) return;
    if (ok) {
      setState(() => _showOsd = false);
    } else {
      _showHudHint('当前平台不支持系统画中画');
    }
  }

  Future<void> _toggleBackgroundAudioMode() async {
    final next = !_isBackgroundAudioMode;
    await _bridge.setBackgroundPlayback(next);
    if (!mounted) return;
    setState(() => _isBackgroundAudioMode = next);
    _showHudHint(next ? '已开启后台音频播放' : '已关闭后台音频播放');
  }

  void _setScreenBrightness(double value) {
    final clamped = value.clamp(0.0, 1.0);
    _didAdjustBrightness = true;
    _screenBrightness = clamped;
    unawaited(_bridge.setBrightness(clamped));
  }

  Future<void> _selectSecondarySubtitle(String trackId) async {
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('secondary-sid', trackId);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _secondarySubTrackId = trackId);
    _showHudHint(trackId == 'no' ? '已关闭双语副字幕' : '已开启双语副字幕');
  }

  Future<void> _importLocalSubtitle() async {
    try {
      final track = await _subtitleService.pickLocalSubtitle();
      if (!mounted || track == null) return;
      _userChangedSubtitleTrack = true;
      setState(() {
        _externalSubtitles = [
          track,
          ..._externalSubtitles.where((e) => e.url != track.url),
        ];
      });
      await _mountExternalSubtitle(track, announce: true);
    } catch (e) {
      if (mounted) _showHudHint('导入本地字幕失败：$e');
      rethrow;
    }
  }

  Future<void> _loadSubtitleFromCustomUrl(String url) async {
    try {
      final track = await _subtitleService.loadSubtitleFromUrl(url);
      if (!mounted) return;
      _userChangedSubtitleTrack = true;
      setState(() {
        _externalSubtitles = [
          track,
          ..._externalSubtitles.where((e) => e.url != track.url),
        ];
      });
      await _mountExternalSubtitle(track, announce: true);
    } catch (e) {
      if (mounted) _showHudHint('加载网络字幕失败：$e');
      rethrow;
    }
  }

  Future<void> _downloadAndMountOnlineSubtitle(OnlineSubtitleItem item) async {
    try {
      final track = await _subtitleService.downloadOnlineSubtitle(item);
      if (!mounted) return;
      _userChangedSubtitleTrack = true;
      setState(() {
        _externalSubtitles = [
          track,
          ..._externalSubtitles.where((e) => e.url != track.url),
        ];
      });
      await _mountExternalSubtitle(track, announce: true);
    } catch (e) {
      if (mounted) _showHudHint('下载在线字幕失败：$e');
      rethrow;
    }
  }

  Future<void> _quickBlockDanmakuKeyword(String keyword) async {
    final pat = keyword.trim();
    if (pat.isEmpty) return;
    final storage = widget.sourceManager.storage;
    if (storage.isInitialized) {
      try {
        await storage.addDanmakuFilter(pattern: pat, note: '弹幕点选快捷屏蔽');
      } catch (_) {}
    }
    if (!mounted) return;
    await _reloadCurrentDanmakuFromCache();
    _showHudHint('已屏蔽弹幕关键词：$pat');
  }

  void _setSleepTimer({int? minutes, bool endOfEpisode = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (endOfEpisode) {
      setState(() => _sleepAtEndOfEpisode = true);
      _sleepRemainingSecNotifier.value = 0;
      _showHudHint('定时关闭：播完本集后暂停');
      return;
    }
    if (minutes == null || minutes <= 0) {
      setState(() => _sleepAtEndOfEpisode = false);
      _sleepRemainingSecNotifier.value = 0;
      _showHudHint('已取消定时关闭');
      return;
    }
    setState(() => _sleepAtEndOfEpisode = false);
    _sleepRemainingSecNotifier.value = minutes * 60;
    _showHudHint('定时关闭：$minutes 分钟后暂停');
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      final left = _sleepRemainingSecNotifier.value - 1;
      if (left <= 0) {
        t.cancel();
        _sleepTimer = null;
        _sleepRemainingSecNotifier.value = 0;
        setState(() {
          _sleepTimerMode = SleepTimerMode.off;
          _sleepAtEndOfEpisode = false;
        });
        if (_isPlaying) {
          unawaited(_togglePlayOrPause());
        }
        _showHudHint('定时关闭已触发，已暂停播放');
      } else {
        _sleepRemainingSecNotifier.value = left;
      }
    });
  }

  void _setAbLoopA() {
    if (widget.isLiveMode) return;
    final posMs = _position.inMilliseconds;
    setState(() {
      _abLoopStartMs = posMs;
      if (_abLoopEndMs != null && _abLoopEndMs! <= posMs + 500) {
        _abLoopEndMs = null;
      }
    });
    _showHudHint('AB 复读：已设 A 点 (${formatPlaybackTime(posMs)})');
  }

  void _setAbLoopB() {
    if (widget.isLiveMode) return;
    final posMs = _position.inMilliseconds;
    final startMs = _abLoopStartMs ?? 0;
    if (posMs <= startMs + 500) {
      _showHudHint('B 点需晚于 A 点');
      return;
    }
    setState(() {
      _abLoopStartMs = startMs;
      _abLoopEndMs = posMs;
    });
    _showHudHint(
      'AB 复读：${formatPlaybackTime(startMs)} - ${formatPlaybackTime(posMs)}',
    );
  }

  void _clearAbLoop() {
    setState(() {
      _abLoopStartMs = null;
      _abLoopEndMs = null;
    });
    _showHudHint('已清除 AB 复读');
  }

  void _toggleMute() {
    if (_volume > 0.5) {
      _lastNonZeroVolume = _volume;
      unawaited(_setPlaybackVolume(0));
      _showHudHint('已静音');
    } else {
      final restore = _lastNonZeroVolume > 5 ? _lastNonZeroVolume : 80.0;
      unawaited(_setPlaybackVolume(restore));
      _showHudHint('音量 ${restore.round()}%');
    }
    _wakeOsd();
  }

  static int? _digitFromLogicalKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
      return 0;
    }
    if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
      return 1;
    }
    if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) {
      return 2;
    }
    if (key == LogicalKeyboardKey.digit3 || key == LogicalKeyboardKey.numpad3) {
      return 3;
    }
    if (key == LogicalKeyboardKey.digit4 || key == LogicalKeyboardKey.numpad4) {
      return 4;
    }
    if (key == LogicalKeyboardKey.digit5 || key == LogicalKeyboardKey.numpad5) {
      return 5;
    }
    if (key == LogicalKeyboardKey.digit6 || key == LogicalKeyboardKey.numpad6) {
      return 6;
    }
    if (key == LogicalKeyboardKey.digit7 || key == LogicalKeyboardKey.numpad7) {
      return 7;
    }
    if (key == LogicalKeyboardKey.digit8 || key == LogicalKeyboardKey.numpad8) {
      return 8;
    }
    if (key == LogicalKeyboardKey.digit9 || key == LogicalKeyboardKey.numpad9) {
      return 9;
    }
    return null;
  }

  bool _isActiveTopPlayerRoute() {
    if (!mounted) return false;
    if (_modalRoute != null && !_modalRoute!.isCurrent) return false;
    if (_shellScope?.isShellRouteCurrent != null &&
        !_shellScope!.isShellRouteCurrent!()) {
      return false;
    }
    return true;
  }

  bool _isFocusInsidePlayer(FocusNode? node) {
    var current = node;
    while (current != null) {
      if (current == _keyboardFocusNode || current == _playerFocusScopeNode) {
        return true;
      }
      current = current.parent;
    }
    return false;
  }

  static bool _isFocusInShellRail(FocusNode? node) {
    var current = node;
    while (current != null) {
      if (current.debugLabel == 'KineoRailScope') return true;
      current = current.parent;
    }
    return false;
  }

  static bool _isEditableTextNode(FocusNode? node) {
    final ctx = node?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    if (ctx is StatefulElement && ctx.state is EditableTextState) return true;
    return ctx.findAncestorStateOfType<EditableTextState>() != null;
  }

  bool _isEditableTextInsidePlayer(FocusNode? node) {
    if (!_isEditableTextNode(node)) return false;
    return _isFocusInsidePlayer(node);
  }

  void _requestPlayerKeyboardFocus({bool forceFromEditable = false}) {
    if (!mounted || !_isActiveTopPlayerRoute()) return;
    final primary = FocusManager.instance.primaryFocus;
    if (!forceFromEditable && _isEditableTextInsidePlayer(primary)) return;
    if (_keyboardFocusNode.canRequestFocus &&
        !_keyboardFocusNode.hasPrimaryFocus) {
      _keyboardFocusNode.requestFocus();
    }
  }

  static bool _isPlainSpaceKey(KeyEvent event) {
    final hasModifier = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isAltPressed;
    if (hasModifier) return false;
    return event.logicalKey == LogicalKeyboardKey.space ||
        event.physicalKey == PhysicalKeyboardKey.space;
  }

  bool _handleHardwareKeyFallback(KeyEvent event) {
    if (!_isActiveTopPlayerRoute()) return false;
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (_isEditableTextInsidePlayer(primaryFocus)) return false;
    if (_isFocusInShellRail(primaryFocus)) return false;
    if (_isFocusInsidePlayer(primaryFocus)) return false;

    final result = _handleKeyEvent(_keyboardFocusNode, event);
    if (result == KeyEventResult.handled) {
      _lastHandledHardwareKeyEvent = event;
      scheduleMicrotask(() {
        if (identical(_lastHandledHardwareKeyEvent, event)) {
          _lastHandledHardwareKeyEvent = null;
        }
      });
      _requestPlayerKeyboardFocus();
      return true;
    }
    return false;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (identical(event, _lastHandledHardwareKeyEvent)) {
      return KeyEventResult.handled;
    }
    final isDown = event is KeyDownEvent;
    final isRepeat = event is KeyRepeatEvent;
    if (!isDown && !isRepeat) return KeyEventResult.ignored;

    // Never hijack typing inside sidebar search / filter / font TextFields!
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (_isEditableTextInsidePlayer(primaryFocus)) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final isPlainSpace = _isPlainSpaceKey(event);

    if (key == LogicalKeyboardKey.keyL && isDown) {
      _toggleScreenLock();
      return KeyEventResult.handled;
    }
    if (_isLocked) {
      if (key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.browserBack) {
        if (isDown) {
          _toggleScreenLock();
        }
        return KeyEventResult.handled;
      }
      if (isDown) {
        _showHudHint('屏幕已锁定，按 L 解锁');
      }
      return KeyEventResult.handled;
    }

    // Consume space key-repeat without toggling or scrolling the page.
    if (isPlainSpace && isRepeat) {
      return KeyEventResult.handled;
    }

    // When OSD is visible and focus is on an OSD control (e.g. TV remote D-pad),
    // allow directional and select/enter keys to operate the focused widget.
    final focusedOnPlayerSurface = primaryFocus == null ||
        primaryFocus == _keyboardFocusNode ||
        primaryFocus == _playerFocusScopeNode ||
        !_isFocusInsidePlayer(primaryFocus);
    final focusedOnOsdChild = _showOsd && !focusedOnPlayerSurface;
    if (focusedOnOsdChild &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter)) {
      _scheduleOsdAutoHide();
      return KeyEventResult.ignored;
    }

    // Continuous hold-friendly seek & volume keys (accept KeyRepeatEvent)
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekRelative(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekRelative(10);
      return KeyEventResult.handled;
    }
    if (_isShortDramaMode) {
      final isShift = HardwareKeyboard.instance.isShiftPressed;
      if (isDown &&
          (key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.pageUp)) {
        if (isShift) {
          if (_hasPrevShortDrama) {
            unawaited(_switchToShortDramaAt(_shortDramaQueueIndex - 1));
          } else {
            _showHudHint('已经是第一部短剧');
          }
        } else if (_hasPrevEpisode) {
          _playEpisode(_episodeIndex - 1, seekMs: 0);
        } else if (_hasPrevShortDrama) {
          unawaited(_switchToShortDramaAt(_shortDramaQueueIndex - 1));
        } else {
          _showHudHint('已经是第 1 集');
        }
        return KeyEventResult.handled;
      }
      if (isDown &&
          (key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.pageDown)) {
        if (isShift) {
          if (_hasNextShortDrama) {
            unawaited(_switchToShortDramaAt(_shortDramaQueueIndex + 1));
          } else {
            _showHudHint('暂无更多推荐短剧');
          }
        } else if (_hasNextEpisode) {
          _playEpisode(_episodeIndex + 1, seekMs: 0);
        } else if (_hasNextShortDrama) {
          unawaited(_switchToShortDramaAt(_shortDramaQueueIndex + 1));
        } else {
          _showHudHint('已经是最后一集');
        }
        return KeyEventResult.handled;
      }
      if (isDown && key == LogicalKeyboardKey.keyH) {
        setState(() => _isShortDramaCleanMode = !_isShortDramaCleanMode);
        _showHudHint(_isShortDramaCleanMode ? '已进入清屏模式' : '已退出清屏模式');
        return KeyEventResult.handled;
      }
    }
    final canControlVolumeWithArrows =
        _isImmersive || (_isDesktop && focusedOnPlayerSurface);
    if (key == LogicalKeyboardKey.arrowUp && canControlVolumeWithArrows) {
      _adjustVolume(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown && canControlVolumeWithArrows) {
      _adjustVolume(-10);
      return KeyEventResult.handled;
    }

    if (!isDown) return KeyEventResult.ignored;

    if (widget.isLiveMode &&
        _liveChannelDigitsBuffer.isNotEmpty &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      _commitLiveChannelDigits();
      return KeyEventResult.handled;
    }

    final digit = _digitFromLogicalKey(key);
    if (digit != null) {
      if (widget.isLiveMode) {
        _appendLiveChannelDigit(digit);
      } else {
        _seekToPercent(digit * 10);
      }
      return KeyEventResult.handled;
    }

    if (isPlainSpace ||
        key == LogicalKeyboardKey.keyK ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.mediaPlayPause) {
      final wasPlaying = _isPlaying;
      unawaited(_togglePlayOrPause());
      _showHudHint(wasPlaying ? '暂停' : '播放');
      _wakeOsd();
      return KeyEventResult.handled;
    }

    final isShiftPressed = HardwareKeyboard.instance.isShiftPressed;
    if ((key == LogicalKeyboardKey.period && isShiftPressed) ||
        key == LogicalKeyboardKey.greater ||
        key == LogicalKeyboardKey.keyC) {
      _adjustPlaybackSpeed(0.25);
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.comma && isShiftPressed) ||
        key == LogicalKeyboardKey.less ||
        key == LogicalKeyboardKey.keyX) {
      _adjustPlaybackSpeed(-0.25);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyZ) {
      _resetPlaybackSpeed();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.period && !isShiftPressed) {
      unawaited(_stepFrame(forward: true));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.comma && !isShiftPressed) {
      unawaited(_stepFrame(forward: false));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyA) {
      _cycleAspectRatio();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      unawaited(_captureScreenshot());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyT &&
        (_isDesktop || widget.platformBridge != null)) {
      unawaited(_toggleAlwaysOnTop());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyI) {
      _toggleStatsOverlay();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      _toggleAnyFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyW && !widget.isLiveMode) {
      _toggleTheaterFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyD && !widget.isLiveMode) {
      _handleDanmakuQuickToggle();
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.keyP ||
            key == LogicalKeyboardKey.bracketLeft) &&
        !widget.isLiveMode) {
      if (_isShortDramaMode && isShiftPressed) {
        if (_hasPrevShortDrama) {
          unawaited(_switchToShortDramaAt(_shortDramaQueueIndex - 1));
        }
        return KeyEventResult.handled;
      }
      if (_hasPrevEpisode) {
        _playEpisode(_episodeIndex - 1);
        return KeyEventResult.handled;
      }
    }
    if ((key == LogicalKeyboardKey.keyN ||
            key == LogicalKeyboardKey.bracketRight) &&
        !widget.isLiveMode) {
      if (_isShortDramaMode && isShiftPressed) {
        if (_hasNextShortDrama) {
          unawaited(_switchToShortDramaAt(_shortDramaQueueIndex + 1));
        }
        return KeyEventResult.handled;
      }
      if (_hasNextEpisode) {
        _playEpisode(_episodeIndex + 1);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.browserBack) {
      if (_isShortDramaMode && _isShortDramaCleanMode) {
        setState(() => _isShortDramaCleanMode = false);
      } else if (!widget.isLiveMode && _isImmersive) {
        _exitImmersiveMode();
      } else if (_isDesktop && _isDesktopFullscreen) {
        _toggleDesktopFullscreen();
      } else {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------------
  // Track, Speed, Aspect & Drawer Modals
  // ---------------------------------------------------------------------------

  void _applySleepTimerMode(SleepTimerMode mode) {
    setState(() => _sleepTimerMode = mode);
    switch (mode) {
      case SleepTimerMode.off:
        _setSleepTimer();
      case SleepTimerMode.endOfEpisode:
        _setSleepTimer(endOfEpisode: true);
      case SleepTimerMode.minutes15:
        _setSleepTimer(minutes: 15);
      case SleepTimerMode.minutes30:
        _setSleepTimer(minutes: 30);
      case SleepTimerMode.minutes45:
        _setSleepTimer(minutes: 45);
      case SleepTimerMode.minutes60:
        _setSleepTimer(minutes: 60);
    }
  }

  void _setAspectMode(String mode) {
    setState(() => _aspectMode = mode);
    if (_isNativeEdrActive) {
      unawaited(
        _nativeEdrChannel.invokeMethod<void>('setVideoGravity', {
          'mode': (mode == 'cover' || mode == 'crop21_9') ? 'cover' : 'fit',
        }).catchError((_) {}),
      );
    }
    final label = _aspectOptions
        .firstWhere((e) => e.id == mode, orElse: () => _aspectOptions.first)
        .label;
    _showHudHint('画面：$label');
    _wakeOsd();
  }

  String? _chapterLabelFor(Duration target) {
    if (_chapters.isEmpty) return null;
    PlayerChapter? match;
    for (final ch in _chapters) {
      if (ch.start <= target) {
        match = ch;
      } else {
        break;
      }
    }
    return match?.title;
  }

  void _handleTapDanmaku(DanmakuRenderItem item, Offset globalPos) {
    if (_isLocked) return;
    unawaited(
      DanmakuQuickActionPopover.show(
        context,
        item: item,
        globalPosition: globalPos,
        onCopy: (text) {
          unawaited(Clipboard.setData(ClipboardData(text: text)));
          _showHudHint('已复制弹幕内容');
        },
        onBlockExact: (text) => unawaited(_quickBlockDanmakuKeyword(text)),
        onBlockKeyword: (kw) => unawaited(_quickBlockDanmakuKeyword(kw)),
      ),
    );
  }

  void _showTracksDialog({int initialTab = 0}) {
    final p = context.kineo;
    final initialQuery = TitleCleaner.cleanTitle(_activeVod?.title ?? '');
    var edrRefreshStarted = false;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (sheetCtx, sheetSetState) {
          void refreshSheet() {
            if (sheetCtx.mounted) sheetSetState(() {});
          }

          final List<PlayerTrackOption> audioOptions;
          String? activeAudioId;
          final List<PlayerTrackOption> primarySubOptions;
          final List<PlayerTrackOption> secondarySubOptions;
          String? activePrimarySubId;
          String? activeSecondarySubId;

          if (_isNativeEdrActive) {
            if (!edrRefreshStarted) {
              edrRefreshStarted = true;
              unawaited(
                _refreshNativeEdrTracks().then((_) => refreshSheet()),
              );
            }
            audioOptions = _nativeEdrAudioTracks
                .map(
                  (t) => PlayerTrackOption(
                    id: t.id,
                    label: t.title.isNotEmpty ? t.title : '音轨 ${t.id}',
                    subtitle: t.language,
                  ),
                )
                .toList();
            activeAudioId = _nativeEdrAudioTracks
                .where((t) => t.selected)
                .map((t) => t.id)
                .firstOrNull;
            primarySubOptions = _nativeEdrSubtitleTracks
                .map(
                  (t) => PlayerTrackOption(
                    id: t.id,
                    label: t.title.isNotEmpty ? t.title : '字幕 ${t.id}',
                    subtitle: t.language,
                  ),
                )
                .toList();
            secondarySubOptions = const [];
            activePrimarySubId = _nativeEdrSubtitleTracks
                .where((t) => t.selected)
                .map((t) => t.id)
                .firstOrNull;
            activeSecondarySubId = null;
          } else {
            final player = _player;
            final audioTracks =
                (player?.state.tracks.audio ?? const <AudioTrack>[])
                    .where((t) => t.id != 'auto' && t.id != 'no')
                    .toList();
            final subTracks =
                (player?.state.tracks.subtitle ?? const <SubtitleTrack>[])
                    .where((t) => t.id != 'auto' && t.id != 'no')
                    .toList();
            final activeAudio = player?.state.track.audio ?? AudioTrack.auto();
            final activeSub = player?.state.track.subtitle ?? SubtitleTrack.no();

            audioOptions = audioTracks
                .map(
                  (t) => PlayerTrackOption(
                    id: t.id,
                    label: _formatAudioTrackLabel(t),
                  ),
                )
                .toList();
            activeAudioId =
                (activeAudio.id != 'auto' && activeAudio.id != 'no')
                    ? activeAudio.id
                    : null;

            final internalSubOpts = subTracks
                .map(
                  (t) => PlayerTrackOption(
                    id: t.id,
                    label: _formatSubtitleTrackLabel(t),
                  ),
                )
                .toList();
            final externalSubOpts = _externalSubtitles
                .map(
                  (s) => PlayerTrackOption(
                    id: 'ext::${s.url}',
                    label: s.title,
                    subtitle: s.language,
                    isExternal: true,
                  ),
                )
                .toList();
            primarySubOptions = [...internalSubOpts, ...externalSubOpts];
            secondarySubOptions = internalSubOpts;
            activePrimarySubId = _activeExternalSubUrl.isNotEmpty
                ? 'ext::$_activeExternalSubUrl'
                : ((activeSub.id != 'no' && activeSub.id != 'auto')
                    ? activeSub.id
                    : null);
            activeSecondarySubId =
                _secondarySubTrackId != 'no' ? _secondarySubTrackId : null;
          }

          return SubtitleAudioSheet(
            initialTab: initialTab,
            audioTracks: audioOptions,
            activeAudioTrackId: activeAudioId,
            primarySubtitleTracks: primarySubOptions,
            secondarySubtitleTracks: secondarySubOptions,
            activePrimarySubtitleId: activePrimarySubId,
            activeSecondarySubtitleId: activeSecondarySubId,
            audioDelaySec: _prefs.audioDelaySec,
            subtitleDelaySec: _prefs.subtitleDelaySec,
            currentVolume: _volume,
            volumeBoostMax: _prefs.volumeBoostMax,
            audioPreset: _prefs.audioPreset,
            audioPassthrough: _prefs.audioPassthrough,
            subtitleStyle: _prefs.subtitleStyle,
            initialSearchQuery: initialQuery,
            onSelectAudioTrack: (id) {
              if (_isNativeEdrActive) {
                unawaited(
                  _bridge
                      .setEdrAudioTrack(id)
                      .then((_) => _refreshNativeEdrTracks())
                      .then((_) => refreshSheet()),
                );
                _showHudHint('已切换音轨');
                return;
              }
              final tracks =
                  _player?.state.tracks.audio ?? const <AudioTrack>[];
              final match = tracks.where((t) => t.id == id).firstOrNull;
              if (match != null) {
                unawaited(_player?.setAudioTrack(match));
                _showHudHint('已切换音轨：${_formatAudioTrackLabel(match)}');
              }
            },
            onAudioDelayChanged: (sec) {
              _updatePlayerPreferences(
                _prefs.copyWith(audioDelaySec: sec),
                applyAudio: true,
              );
            },
            onVolumeChanged: (vol) {
              if (vol > 0) _lastNonZeroVolume = vol;
              unawaited(_setPlaybackVolume(vol));
            },
            onVolumeBoostMaxChanged: (maxBoost) {
              _updatePlayerPreferences(
                _prefs.copyWith(volumeBoostMax: maxBoost),
                applyAudio: true,
              );
              if (_volume > maxBoost) {
                unawaited(_setPlaybackVolume(maxBoost));
              }
            },
            onAudioPresetChanged: (preset) {
              _updatePlayerPreferences(
                _prefs.copyWith(audioPreset: preset),
                applyAudio: true,
              );
              _showHudHint('音效：${preset.label}');
            },
            onAudioPassthroughChanged: (enabled) {
              _updatePlayerPreferences(
                _prefs.copyWith(audioPassthrough: enabled),
                applyAudio: true,
              );
              _showHudHint(enabled ? '已开启音频源码直通' : '已关闭音频源码直通');
            },
            onSelectPrimarySubtitle: (id) {
              _userChangedSubtitleTrack = true;
              if (_isNativeEdrActive) {
                unawaited(
                  _bridge
                      .setEdrSubtitleTrack(id)
                      .then((_) => _refreshNativeEdrTracks())
                      .then((_) => refreshSheet()),
                );
                _showHudHint(id == null ? '已关闭字幕' : '已切换字幕');
                return;
              }
              if (id == null) {
                setState(() => _activeExternalSubUrl = '');
                unawaited(_player?.setSubtitleTrack(SubtitleTrack.no()));
                refreshSheet();
                _showHudHint('已关闭字幕');
                return;
              }
              if (id.startsWith('ext::')) {
                final url = id.substring(5);
                final ext =
                    _externalSubtitles.where((e) => e.url == url).firstOrNull;
                if (ext != null) {
                  unawaited(
                    _mountExternalSubtitle(ext, announce: true)
                        .then((_) => refreshSheet()),
                  );
                }
                return;
              }
              final tracks =
                  _player?.state.tracks.subtitle ?? const <SubtitleTrack>[];
              final match = tracks.where((t) => t.id == id).firstOrNull;
              if (match != null) {
                setState(() => _activeExternalSubUrl = '');
                unawaited(_player?.setSubtitleTrack(match));
                refreshSheet();
                _showHudHint('已切换字幕：${_formatSubtitleTrackLabel(match)}');
              }
            },
            onSelectSecondarySubtitle: (id) {
              unawaited(
                _selectSecondarySubtitle(id ?? 'no')
                    .then((_) => refreshSheet()),
              );
            },
            onSubtitleDelayChanged: (sec) {
              _updatePlayerPreferences(
                _prefs.copyWith(subtitleDelaySec: sec),
                applySubtitleDelay: true,
              );
            },
            onSubtitleStyleChanged: (style) {
              _updatePlayerPreferences(_prefs.copyWith(subtitleStyle: style));
            },
            onImportLocalSubtitle: () async {
              await _importLocalSubtitle();
              refreshSheet();
            },
            onLoadSubtitleUrl: (url) async {
              await _loadSubtitleFromCustomUrl(url);
              refreshSheet();
            },
            onSearchOnlineSubtitles: (query) =>
                _subtitleService.searchOnlineSubtitles(query),
            onDownloadOnlineSubtitle: (item) async {
              await _downloadAndMountOnlineSubtitle(item);
              refreshSheet();
            },
          );
        },
      ),
    );
  }

  void _showVideoAdjustSheet() {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => VideoAdjustSheet(
        aspectRatioMode: _aspectMode,
        rotationDegrees: _prefs.videoRotation,
        mirrorHorizontal: _prefs.mirrorHorizontal,
        videoColor: _prefs.videoColor,
        onAspectRatioChanged: _setAspectMode,
        onRotationChanged: (deg) {
          _updatePlayerPreferences(
            _prefs.copyWith(videoRotation: deg),
            applyVideo: true,
          );
          _showHudHint('画面旋转 $deg°');
        },
        onMirrorHorizontalChanged: (mirror) {
          _updatePlayerPreferences(
            _prefs.copyWith(mirrorHorizontal: mirror),
            applyVideo: true,
          );
          _showHudHint(mirror ? '已开启水平镜像' : '已关闭水平镜像');
        },
        onVideoColorChanged: (color) {
          _updatePlayerPreferences(
            _prefs.copyWith(videoColor: color),
            applyVideo: true,
          );
        },
        onReset: () {
          setState(() => _pinchZoomScale = 1.0);
          _showHudHint('已重置画面调节');
        },
      ),
    );
  }

  void _showSleepTimerLoopSheet() {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (sheetCtx, sheetSetState) {
          void refreshSheet() {
            if (sheetCtx.mounted) sheetSetState(() {});
          }

          return ValueListenableBuilder<int>(
            valueListenable: _sleepRemainingSecNotifier,
            builder: (_, remSec, _) => SleepTimerLoopSheet(
              currentSpeed: _speed,
              longPressSpeed: _prefs.longPressSpeed,
              sleepTimerMode: _sleepTimerMode,
              sleepTimerRemaining:
                  remSec > 0 ? Duration(seconds: remSec) : null,
              loopMode: _prefs.loopMode,
              abLoopStart: _abLoopStartMs != null
                  ? Duration(milliseconds: _abLoopStartMs!)
                  : null,
              abLoopEnd: _abLoopEndMs != null
                  ? Duration(milliseconds: _abLoopEndMs!)
                  : null,
              onSpeedChanged: (rate) {
                unawaited(_setPlaybackRate(rate));
                _showHudHint('倍速 ${rate}x');
                refreshSheet();
              },
              onLongPressSpeedChanged: (rate) {
                _updatePlayerPreferences(_prefs.copyWith(longPressSpeed: rate));
                _showHudHint('长按倍速已设为 ${rate.toStringAsFixed(0)}x');
                refreshSheet();
              },
              onSleepTimerChanged: (mode) {
                _applySleepTimerMode(mode);
                refreshSheet();
              },
              onLoopModeChanged: (mode) {
                _updatePlayerPreferences(
                  _prefs.copyWith(
                    loopMode: mode,
                    autoNextEpisode: mode == PlayerLoopMode.list,
                  ),
                );
                _showHudHint('播完模式：${mode.label}');
                refreshSheet();
              },
              onSetAbLoopA: () {
                _setAbLoopA();
                refreshSheet();
              },
              onSetAbLoopB: () {
                _setAbLoopB();
                refreshSheet();
              },
              onClearAbLoop: () {
                _clearAbLoop();
                refreshSheet();
              },
            ),
          );
        },
      ),
    );
  }

  void _showCastSheet() {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => CastDeviceSheet(
        castService: _castService,
        activeDevice: _activeCastDevice,
        isCastingPlaying: _isCasting,
        castPosition: _position,
        castDuration: _duration,
        autoDiscover: !widget.debugDisableNativePlayer,
        showAirPlayButton: _bridge.isAirPlaySupported,
        onOpenAirPlay: () => unawaited(_bridge.showAirPlayPicker()),
        onSelectDevice: (device) async {
          final url = _activeStreamUrl?.trim().isNotEmpty == true
              ? _activeStreamUrl!.trim()
              : (_currentEpisode?.url.trim() ?? '');
          if (url.isEmpty) {
            throw StateError('当前播放流尚未就绪');
          }
          await _castService.setUriAndPlay(
            device,
            url,
            title: _displayTitle,
            headers: _activeStreamHeaders,
          );
          if (_isPlaying) {
            await _togglePlayOrPause();
          }
          if (mounted) {
            setState(() {
              _activeCastDevice = device;
              _isCasting = true;
            });
            _showHudHint('已投屏至 ${device.friendlyName}');
          }
        },
        onRemotePlay: () async {
          final dev = _activeCastDevice;
          if (dev != null) await _castService.play(dev);
          if (mounted) setState(() => _isCasting = true);
        },
        onRemotePause: () async {
          final dev = _activeCastDevice;
          if (dev != null) await _castService.pause(dev);
          if (mounted) setState(() => _isCasting = false);
        },
        onRemoteSeek: (pos) async {
          final dev = _activeCastDevice;
          if (dev != null) await _castService.seek(dev, pos);
        },
        onRemoteStop: () async {
          final dev = _activeCastDevice;
          if (dev != null) await _castService.stop(dev);
          if (mounted) {
            setState(() {
              _activeCastDevice = null;
              _isCasting = false;
            });
            _showHudHint('已退出投屏');
          }
        },
        onRemoteVolumeDelta: (delta) async {
          final dev = _activeCastDevice;
          if (dev != null) {
            final next = (_volume + delta).round().clamp(0, 100);
            await _castService.setVolume(dev, next);
          }
        },
      ),
    );
  }

  void _showChaptersSheet() {
    if (_chapters.isEmpty) {
      _showHudHint('当前视频未包含章节信息');
      return;
    }
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => ChaptersSheet(
        chapters: _chapters,
        currentPosition: _position,
        onSelectChapter: (chapter) {
          _handleManualSeekTo(chapter.start);
          _pushLivePosition(
            chapter.start,
            forceOsd: true,
            checkAutoSkip: false,
          );
          unawaited(_seekToPosition(chapter.start));
          _showHudHint('章节：${chapter.title}');
        },
      ),
    );
  }

  void _showOfflineDownloadSheet() {
    final vod = _activeVod;
    final src = _currentSource;
    if (widget.isLiveMode || vod == null || src == null) return;
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (ctx) => OfflineDownloadSheet(
        vodKey: vod.vodKey,
        title: TitleCleaner.cleanTitle(vod.title),
        episodes: src.episodes,
        currentEpisodeIndex: _episodeIndex,
        downloadManager: widget.sourceManager.downloadManager,
        onDownloadEpisodeIndices: (indices) async {
          for (final idx in indices) {
            if (idx < 0 || idx >= src.episodes.length) continue;
            final ep = src.episodes[idx];
            String resolvedUrl = ep.url;
            Map<String, String> headers = const {};
            if (ep.isPanLink ||
                (!resolvedUrl.startsWith('http://') &&
                    !resolvedUrl.startsWith('https://'))) {
              try {
                final stream =
                    await widget.sourceManager.resolveEpisodeStream(ep);
                resolvedUrl = stream.url;
                headers = stream.headers;
              } catch (_) {}
            }
            if (resolvedUrl.trim().isEmpty) continue;
            await widget.sourceManager.downloadManager.enqueue(
              vodKey: vod.vodKey,
              title: TitleCleaner.cleanTitle(vod.title),
              episodeName: ep.name,
              episodeIndex: idx,
              posterUrl: _resolveEffectivePosterUrl(vod: vod),
              sourceUrl: resolvedUrl,
              headers: headers,
            );
          }
          if (mounted) {
            _showHudHint('已添加 ${indices.length} 集至离线缓存队列');
          }
        },
        onPlayOfflineTask: (task) {
          Navigator.of(ctx).pop();
          _playEpisode(task.episodeIndex, seekMs: 0);
        },
      ),
    );
  }

  void _showSpeedSheet() {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      builder: (ctx) {
        final sp = ctx.kineo;
        return StatefulBuilder(
          builder: (_, sheetSetState) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '播放倍速 (${_speed.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}x)',
                        style: TextStyle(
                          color: sp.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        key: const ValueKey('speed_sheet_open_sleep_loop_btn'),
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          _showSleepTimerLoopSheet();
                        },
                        icon: const Icon(Icons.timer_outlined, size: 16),
                        label: const Text('定时/循环', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final rate in _speedOptions)
                        ChoiceChip(
                          label: Text('${rate}x'),
                          selected: (_speed - rate).abs() < 0.01,
                          selectedColor: sp.red,
                          backgroundColor: sp.surfaceElevated,
                          labelStyle: TextStyle(
                            color: (_speed - rate).abs() < 0.01
                                ? Colors.white
                                : sp.textPrimary,
                          ),
                          onSelected: (_) {
                            if (!mounted) return;
                            unawaited(_setPlaybackRate(rate));
                            _showHudHint('倍速 ${rate}x');
                            Navigator.of(ctx).pop();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Text(
                        '自定义倍速',
                        style: TextStyle(
                          color: sp.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          key: const ValueKey('speed_sheet_custom_slider'),
                          value: _speed.clamp(0.25, 3.0),
                          min: 0.25,
                          max: 3.0,
                          divisions: 55,
                          onChanged: (v) {
                            final snapped = (v * 20).round() / 20.0;
                            unawaited(_setPlaybackRate(snapped));
                            sheetSetState(() {});
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  bool get _canSwitchQualityOrRoute {
    if (widget.isLiveMode) return false;
    final routeCount = _activeVod?.playSources.length ?? 0;
    return _variants.length > 1 || routeCount > 1;
  }

  void _showQualityAndRouteSheet() {
    if (!_canSwitchQualityOrRoute) return;
    final routes = _activeVod?.playSources ?? const <PlaySource>[];
    final p = context.kineo;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      builder: (ctx) => PlayerQualityRouteSheet(
        variants: _variants,
        selectedVariantIndex: _selectedVariantIndex,
        routes: routes,
        selectedRouteIndex: _routeIndex,
        onSelectVariant: (i) {
          Navigator.of(ctx).pop();
          if (!mounted || i == _selectedVariantIndex) return;
          unawaited(_openVariantAt(i, preservePosition: true));
        },
        onSelectRoute: (i) {
          Navigator.of(ctx).pop();
          if (!mounted) return;
          _switchVodRoute(i);
        },
      ),
    );
  }

  static String _formatSpeed(double bytesPerSecond) =>
      PlayerPage.formatSpeed(bytesPerSecond);

  String get _bufferingStatusLabel {
    final parts = <String>[];
    if (_bufferingPercent > 0 && _bufferingPercent < 99.5) {
      parts.add('正在缓冲 ${_bufferingPercent.round()}%');
    } else {
      parts.add('正在缓冲...');
    }
    final speed = _formatSpeed(_proxySpeedBps);
    if (speed.isNotEmpty) {
      parts.add(speed);
    }
    return parts.join(' · ');
  }

  String get _topTelemetryLabel => PlayerPage.formatTopTelemetryLabel(
        isResolving: _isResolving,
        isBuffering: _isBuffering,
        bufferingPercent: _bufferingPercent,
        speedBps: _proxySpeedBps,
        isLiveMode: !_supportsTimelineSeek,
        duration: _duration,
        position: _position,
        bufferedPosition: _bufferedPosition,
      );

  void _cycleAspectRatio() {
    final idx = _aspectOptions.indexWhere((e) => e.id == _aspectMode);
    final next = _aspectOptions[(idx + 1) % _aspectOptions.length];
    _setAspectMode(next.id);
  }

  void _showEpisodeOrChannelDrawer() {
    if (widget.isLiveMode) {
      _showLiveChannelDrawer();
      return;
    }
    final src = _currentSource;
    if (src == null) return;

    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (ctx) {
        final sp = ctx.kineo;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.55,
          maxChildSize: 0.85,
          builder: (_, scrollCtrl) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '选集 · ${src.name}（共 ${src.episodes.length} 集）',
                  style: TextStyle(
                    color: sp.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 14),
                Expanded(
                  child: GridView.builder(
                    controller: scrollCtrl,
                    addAutomaticKeepAlives: false,
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 150,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      childAspectRatio: 2.9,
                    ),
                    itemCount: src.episodes.length,
                    itemBuilder: (_, idx) {
                      final ep = src.episodes[idx];
                      final selected = idx == _episodeIndex;
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          Navigator.of(ctx).pop();
                          if (!mounted) return;
                          _playEpisode(idx, seekMs: 0);
                        },
                        child: Container(
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: selected ? sp.red : sp.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: selected ? sp.red : sp.hairline,
                            ),
                          ),
                          child: Text(
                            ep.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected ? Colors.white : sp.textPrimary,
                              fontSize: 12.5,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showLiveChannelDrawer() {
    if (widget.liveGroups.isEmpty) return;
    final safeGroupIdx = _liveGroupIndex.clamp(0, widget.liveGroups.length - 1);
    final group = widget.liveGroups[safeGroupIdx];
    final currentChannel = _currentLiveChannel;
    final p = context.kineo;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (ctx) {
        final sp = ctx.kineo;
        var drawerTab = 0; // 0 = 切台与换线, 1 = 节目单 (EPG)
        String? selectedEpgDate;
        return StatefulBuilder(
          builder: (sheetCtx, sheetSetState) {
            final schedule = _liveEpgSchedule;
            final nowDt = DateTime.now();
            final nowSec = nowDt.millisecondsSinceEpoch ~/ 1000;
            String ymdOf(DateTime dt) =>
                '${dt.year.toString().padLeft(4, '0')}-'
                '${dt.month.toString().padLeft(2, '0')}-'
                '${dt.day.toString().padLeft(2, '0')}';
            final todayYmd = ymdOf(nowDt);
            final yesterdayYmd = ymdOf(nowDt.subtract(const Duration(days: 1)));
            final tomorrowYmd = ymdOf(nowDt.add(const Duration(days: 1)));

            final allPrograms = schedule?.programs ?? const <EpgProgram>[];
            final epgDates = <String>[];
            for (final prog in allPrograms) {
              final d = prog.dateYmd;
              if (d.isNotEmpty && !epgDates.contains(d)) {
                epgDates.add(d);
              }
            }
            String? activeEpgDate;
            if (epgDates.length > 1) {
              if (selectedEpgDate != null &&
                  epgDates.contains(selectedEpgDate)) {
                activeEpgDate = selectedEpgDate;
              } else {
                final curDate = schedule?.currentProgram?.dateYmd ?? '';
                if (curDate.isNotEmpty && epgDates.contains(curDate)) {
                  activeEpgDate = curDate;
                } else if (epgDates.contains(todayYmd)) {
                  activeEpgDate = todayYmd;
                } else {
                  activeEpgDate = epgDates.last;
                }
              }
            }
            final visiblePrograms = activeEpgDate == null
                ? allPrograms
                : allPrograms
                    .where((p) => p.dateYmd == activeEpgDate)
                    .toList();
            String formatDateChip(String ymd) {
              if (ymd == todayYmd) return '今天';
              if (ymd == yesterdayYmd) return '昨天';
              if (ymd == tomorrowYmd) return '明天';
              return ymd.length >= 10 ? ymd.substring(5) : ymd;
            }
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.65,
              maxChildSize: 0.88,
              builder: (_, scrollCtrl) => Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            drawerTab == 0
                                ? '切台与换线 · ${group.name}'
                                : '节目单 · ${currentChannel?.name ?? ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: sp.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        ChoiceChip(
                          label: const Text('频道'),
                          selected: drawerTab == 0,
                          selectedColor: sp.red,
                          backgroundColor: sp.surfaceElevated,
                          labelStyle: TextStyle(
                            color: drawerTab == 0 ? Colors.white : sp.textPrimary,
                            fontSize: 12,
                          ),
                          onSelected: (_) => sheetSetState(() => drawerTab = 0),
                        ),
                        const SizedBox(width: 6),
                        ChoiceChip(
                          label: Text(
                            schedule != null && schedule.programs.isNotEmpty
                                ? '节目单 (${schedule.programs.length})'
                                : '节目单',
                          ),
                          selected: drawerTab == 1,
                          selectedColor: sp.red,
                          backgroundColor: sp.surfaceElevated,
                          labelStyle: TextStyle(
                            color: drawerTab == 1 ? Colors.white : sp.textPrimary,
                            fontSize: 12,
                          ),
                          onSelected: (_) => sheetSetState(() => drawerTab = 1),
                        ),
                      ],
                    ),
                    if (drawerTab == 0) ...[
                      if (currentChannel != null &&
                          currentChannel.urls.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Text(
                              '当前频道线路 (${currentChannel.urls.length})',
                              style: TextStyle(
                                color: sp.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: _isProbingLiveLines
                                  ? null
                                  : () => _probeCurrentLiveChannelLines(
                                        currentChannel,
                                        sheetSetState,
                                      ),
                              icon: _isProbingLiveLines
                                  ? SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: sp.red,
                                      ),
                                    )
                                  : const Icon(Icons.speed_rounded, size: 15),
                              label: Text(
                                _isProbingLiveLines ? '测速中...' : '批量测速',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (var i = 0; i < currentChannel.urls.length; i++)
                              Builder(
                                builder: (_) {
                                  final probe =
                                      _liveLineProbes[currentChannel.urls[i]];
                                  final suffix = probe == null
                                      ? ''
                                      : (probe.ok
                                          ? ' · ${probe.latencyMs}ms'
                                          : ' · ${probe.error.isNotEmpty ? probe.error : "失败"}');
                                  return ChoiceChip(
                                    label: Text('线路 ${i + 1}$suffix'),
                                    selected: i == _liveLineIndex,
                                    selectedColor: sp.red,
                                    backgroundColor: sp.surfaceElevated,
                                    labelStyle: TextStyle(
                                      color: i == _liveLineIndex
                                          ? Colors.white
                                          : (probe != null && !probe.ok
                                              ? sp.textMuted
                                              : sp.textPrimary),
                                      fontSize: 12,
                                    ),
                                    onSelected: (_) {
                                      Navigator.of(ctx).pop();
                                      if (!mounted) return;
                                      setState(() => _liveLineIndex = i);
                                      _loadCurrentLiveChannel();
                                    },
                                  );
                                },
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 14),
                      Expanded(
                        child: ListView.separated(
                          controller: scrollCtrl,
                          addAutomaticKeepAlives: false,
                          itemCount: group.channels.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, idx) {
                            final ch = group.channels[idx];
                            final selected = idx == _liveChannelIndex;
                            return ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              tileColor: selected
                                  ? sp.red.withValues(
                                      alpha: sp.isDark ? 0.2 : 0.12,
                                    )
                                  : sp.surfaceElevated,
                              title: Text(
                                ch.name,
                                style: TextStyle(
                                  color: selected
                                      ? (sp.isDark ? Colors.white : sp.red)
                                      : sp.textPrimary,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              trailing: Text(
                                '${ch.urls.length} 线',
                                style: TextStyle(
                                  color: sp.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                              onTap: () {
                                Navigator.of(ctx).pop();
                                if (!mounted) return;
                                setState(() {
                                  _liveChannelIndex = idx;
                                  _liveLineIndex = 0;
                                });
                                _loadCurrentLiveChannel();
                              },
                            );
                          },
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: 12),
                      if (epgDates.length > 1) ...[
                        SizedBox(
                          height: 34,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: epgDates.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 6),
                            itemBuilder: (_, dIdx) {
                              final d = epgDates[dIdx];
                              final selected = d == activeEpgDate;
                              return ChoiceChip(
                                key: ValueKey('epg_date_chip_$d'),
                                visualDensity: VisualDensity.compact,
                                label: Text(formatDateChip(d)),
                                selected: selected,
                                selectedColor: sp.red,
                                backgroundColor: sp.surfaceElevated,
                                labelStyle: TextStyle(
                                  color: selected
                                      ? Colors.white
                                      : sp.textPrimary,
                                  fontSize: 11.5,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                                onSelected: (_) => sheetSetState(
                                  () => selectedEpgDate = d,
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Expanded(
                        child: (schedule == null || visiblePrograms.isEmpty)
                            ? Center(
                                child: Text(
                                  '当前频道暂无 EPG 节目单数据\n可在直播页或「设置」配置 XMLTV / .xml.gz EPG 地址',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: sp.textSecondary,
                                    fontSize: 13,
                                    height: 1.5,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                controller: scrollCtrl,
                                addAutomaticKeepAlives: false,
                                itemCount: visiblePrograms.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 6),
                                itemBuilder: (_, idx) {
                                  final prog = visiblePrograms[idx];
                                  final isNow = identical(
                                          prog, schedule.currentProgram) ||
                                      prog.isPlayingAt(nowSec);
                                  final canReplay = !isNow &&
                                      currentChannel != null &&
                                      currentChannel.supportsCatchupForLine(
                                        _liveLineIndex,
                                      ) &&
                                      prog.startTs > 0 &&
                                      prog.endTs > prog.startTs &&
                                      prog.endTs <= nowSec &&
                                      currentChannel.isWithinCatchupWindow(
                                        DateTime.fromMillisecondsSinceEpoch(
                                          prog.startTs * 1000,
                                        ),
                                        lineIndex: _liveLineIndex,
                                      );
                                  final itemBox = Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isNow
                                          ? sp.red.withValues(
                                              alpha: sp.isDark ? 0.20 : 0.10,
                                            )
                                          : sp.surfaceElevated,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: isNow ? sp.red : sp.hairline,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              prog.timeRangeLabel,
                                              style: TextStyle(
                                                color: isNow
                                                    ? sp.red
                                                    : sp.textSecondary,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            if (isNow)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 1.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: sp.red,
                                                  borderRadius:
                                                      BorderRadius.circular(4),
                                                ),
                                                child: const Text(
                                                  '正在播出',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              )
                                            else if (canReplay)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 1.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: sp.gold
                                                      .withValues(alpha: 0.2),
                                                  borderRadius:
                                                      BorderRadius.circular(4),
                                                  border: Border.all(
                                                    color: sp.gold
                                                        .withValues(alpha: 0.5),
                                                  ),
                                                ),
                                                child: Text(
                                                  '可回看',
                                                  style: TextStyle(
                                                    color: sp.gold,
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          prog.title,
                                          style: TextStyle(
                                            color: sp.textPrimary,
                                            fontSize: 13.5,
                                            fontWeight: isNow
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                          ),
                                        ),
                                        if (prog.desc.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            prog.desc,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: sp.textMuted,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  );
                                  if (!canReplay) return itemBox;
                                  return InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      unawaited(
                                        _playLiveCatchupProgram(
                                          currentChannel,
                                          prog,
                                        ),
                                      );
                                    },
                                    child: itemBox,
                                  );
                                },
                              ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Embedded Player Helpers (Copy URL, Shortcuts, More Settings, Rec Picker)
  // ---------------------------------------------------------------------------

  Future<void> _copyCurrentStreamUrl() async {
    final url = _activeStreamUrl?.trim().isNotEmpty == true
        ? _activeStreamUrl!.trim()
        : (_currentEpisode?.url.trim() ?? '');
    if (url.isEmpty) {
      _showHudHint('播放流地址尚未就绪');
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    _showHudHint('已复制播放流链接');
  }

  void _showShortcutsDialog() {
    final p = context.kineo;
    const items = [
      ('Space / K', '播放 / 暂停'),
      ('← / → (长按连续)', '快退 / 快进 10 秒'),
      ('↑ / ↓ / 滚轮', '音量 +10% / -10%'),
      ('C / X / Z (或 > / <)', '倍速 +0.25x / -0.25x / 重置 1.0x'),
      ('. / ,', '逐帧前进 / 逐帧后退'),
      ('0 - 9', '点播跳转 0%~90% / 直播数字切台'),
      ('M', '静音切换'),
      ('A', '切换画面比例'),
      ('S', '截取当前画面'),
      ('I', '显示 / 隐藏统计信息 (Stats for Nerds)'),
      ('L', '锁定 / 解锁屏幕手势'),
      ('T', '桌面窗口置顶切换'),
      ('D', '开启 / 关闭弹幕'),
      ('W', '进入 / 退出影院全屏'),
      ('F', '进入 / 退出系统全屏'),
      ('P / [', '播放上一集'),
      ('N / ]', '播放下一集'),
      ('Esc', '退出全屏或返回'),
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.keyboard_rounded, size: 19, color: p.red),
            const SizedBox(width: 8),
            const Text('播放器快捷键'),
          ],
        ),
        content: SizedBox(
          width: 390,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) Divider(height: 12, color: p.hairline),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          items[i].$2,
                          style: TextStyle(color: p.textSecondary, fontSize: 13),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: p.surfaceElevated,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: p.hairlineStrong),
                        ),
                        child: Text(
                          items[i].$1,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 11.5,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  void _showMoreSettingsSheet() {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (ctx) {
        final sp = ctx.kineo;
        return StatefulBuilder(
          builder: (_, sheetSetState) {
            final totalEpisodes = _currentSource?.episodes.length ?? 0;
            final outroTrigger =
                _skipConfig.outroTriggerMs(_duration.inMilliseconds);

            // Deduplicate controls that are already exposed outside the More
            // sheet in the active layout/mode, and hide unsupported platform
            // actions so the sheet stays focused and uncluttered.
            final isStandardPlayer = !_isShortDramaMode;
            final hasTopBarQuickActions =
                isStandardPlayer && (!_lastStageCompact || _isImmersive);
            final hasEmbeddedWideUtilityBar = isStandardPlayer &&
                !widget.isLiveMode &&
                !_isImmersive &&
                _lastEmbeddedIsWide;
            final hasOutsideScreenshotAndCast =
                hasTopBarQuickActions || hasEmbeddedWideUtilityBar;
            final hasOutsideDownload = hasEmbeddedWideUtilityBar;
            final hasOutsidePip =
                hasTopBarQuickActions && (_isMobile || _isApple);
            final hasOutsideDesktopWindowControls = _isDesktop &&
                (hasEmbeddedWideUtilityBar ||
                    (isStandardPlayer && _isImmersive));
            final hasOutsideScreenLock =
                isStandardPlayer && (_isImmersive || _isLocked);
            final hasOutsideAspectRatio =
                isStandardPlayer && widget.isLiveMode;

            final playbackControlRows = <Widget>[
              _MoreSwitchRow(
                switchKey: const ValueKey('more_sheet_short_drama_switch'),
                icon: Icons.stay_current_portrait_rounded,
                iconColor: _isShortDramaMode ? sp.red : sp.textSecondary,
                title: '竖屏短剧播放样式',
                value: _isShortDramaMode,
                palette: sp,
                onChanged: (val) {
                  _setShortDramaMode(val);
                  sheetSetState(() {});
                },
              ),
              if (totalEpisodes > 1)
                _MoreSwitchRow(
                  switchKey: const ValueKey('more_sheet_auto_next_switch'),
                  icon: Icons.playlist_play_rounded,
                  title: '自动连播',
                  value: _autoNextEpisode,
                  palette: sp,
                  onChanged: (val) {
                    _updatePlayerPreferences(
                      _prefs.copyWith(autoNextEpisode: val),
                    );
                    sheetSetState(() {});
                    _showHudHint(val ? '已开启自动连播' : '已关闭自动连播');
                  },
                ),
              _MoreActionRow(
                key: const ValueKey('more_sheet_sleep_loop_btn'),
                icon: Icons.timer_outlined,
                title: '定时关闭 · 循环 · AB 复读',
                trailingLabel: _sleepTimerMode != SleepTimerMode.off
                    ? _sleepTimerMode.label
                    : _prefs.loopMode.label,
                palette: sp,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _showSleepTimerLoopSheet();
                },
              ),
            ];

            final avRows = <Widget>[
              _MoreActionRow(
                key: const ValueKey('more_sheet_tracks_btn'),
                icon: Icons.audiotrack_rounded,
                title: '音轨与字幕',
                palette: sp,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _showTracksDialog();
                },
              ),
              _MoreActionRow(
                key: const ValueKey('more_sheet_video_adjust_btn'),
                icon: Icons.tune_rounded,
                title: '画面与色彩调节',
                trailingLabel: _prefs.videoRotation != 0
                    ? '${_prefs.videoRotation}°'
                    : (_prefs.videoColor.isDefault ? null : '已调节'),
                palette: sp,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _showVideoAdjustSheet();
                },
              ),
              if (!widget.isLiveMode)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_dovi_btn'),
                  icon: Icons.hdr_on_rounded,
                  iconColor: _activeDoviEngine != ActiveDoviEngine.none
                      ? sp.red
                      : sp.textSecondary,
                  title: '杜比视界色彩引擎',
                  trailingLabel: _doviPillLabel,
                  palette: sp,
                  onTap: () {
                    _cycleDoviMode();
                    sheetSetState(() {});
                  },
                ),
            ];

            final toolRows = <Widget>[
              if (_chapters.isNotEmpty)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_chapters_btn'),
                  icon: Icons.bookmarks_outlined,
                  title: '章节跳转',
                  trailingLabel: '${_chapters.length} 章',
                  palette: sp,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _showChaptersSheet();
                  },
                ),
              if (!hasOutsideScreenshotAndCast)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_screenshot_btn'),
                  icon: Icons.camera_alt_outlined,
                  title: '截取当前画面',
                  palette: sp,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_captureScreenshot());
                  },
                ),
              _MoreActionRow(
                key: const ValueKey('more_sheet_gif_btn'),
                icon: Icons.gif_box_outlined,
                title: '连拍截取 / GIF 动图',
                palette: sp,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_captureGifBurst());
                },
              ),
              if (!hasOutsideScreenshotAndCast)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_cast_btn'),
                  icon: Icons.cast_rounded,
                  iconColor: _isCasting ? sp.red : sp.textSecondary,
                  title: '投屏播放 (DLNA / AirPlay)',
                  trailingLabel: _activeCastDevice?.friendlyName,
                  palette: sp,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _showCastSheet();
                  },
                ),
              if (!widget.isLiveMode && !hasOutsideDownload)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_download_btn'),
                  icon: Icons.download_rounded,
                  title: '离线缓存下载',
                  palette: sp,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _showOfflineDownloadSheet();
                  },
                ),
              if ((_isMobile || _isApple) && !hasOutsidePip)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_pip_btn'),
                  icon: Icons.picture_in_picture_alt_rounded,
                  title: '画中画模式 (PiP)',
                  palette: sp,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_enterSystemPip());
                  },
                ),
              if (_isMobile)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_bg_audio_btn'),
                  icon: Icons.headphones_rounded,
                  iconColor:
                      _isBackgroundAudioMode ? sp.red : sp.textSecondary,
                  title: '后台音频播放',
                  trailingLabel: _isBackgroundAudioMode ? '已开启' : '关闭',
                  palette: sp,
                  onTap: () {
                    unawaited(_toggleBackgroundAudioMode());
                    sheetSetState(() {});
                  },
                ),
              if (_isDesktop && !hasOutsideDesktopWindowControls) ...[
                _MoreActionRow(
                  key: const ValueKey('more_sheet_always_on_top_btn'),
                  icon: Icons.push_pin_outlined,
                  iconColor: _isAlwaysOnTop ? sp.red : sp.textSecondary,
                  title: '窗口置顶 (T)',
                  trailingLabel: _isAlwaysOnTop ? '已置顶' : '关闭',
                  palette: sp,
                  onTap: () {
                    unawaited(_toggleAlwaysOnTop());
                    sheetSetState(() {});
                  },
                ),
                _MoreActionRow(
                  key: const ValueKey('more_sheet_mini_window_btn'),
                  icon: Icons.picture_in_picture_rounded,
                  iconColor: _isDesktopMiniWindow ? sp.red : sp.textSecondary,
                  title: '迷你悬浮小窗',
                  trailingLabel: _isDesktopMiniWindow ? '小窗中' : '关闭',
                  palette: sp,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_toggleDesktopMiniWindow());
                  },
                ),
              ],
              if (isStandardPlayer && _isMobile && !hasOutsideScreenLock)
                _MoreActionRow(
                  key: const ValueKey('more_sheet_lock_btn'),
                  icon: _isLocked
                      ? Icons.lock_rounded
                      : Icons.lock_open_rounded,
                  title: '锁定屏幕手势',
                  palette: sp,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _toggleScreenLock();
                  },
                ),
              _MoreActionRow(
                key: const ValueKey('more_sheet_stats_btn'),
                icon: Icons.analytics_outlined,
                iconColor: _showStatsOverlay ? sp.red : sp.textSecondary,
                title: '统计信息 (Stats for Nerds)',
                trailingLabel: _showStatsOverlay ? '开启' : '关闭',
                palette: sp,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _toggleStatsOverlay();
                },
              ),
            ];

            final hasLeadingSections =
                !widget.isLiveMode || !hasOutsideAspectRatio;

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.84,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header
                      Row(
                        children: [
                          Text(
                            '更多设置',
                            style: TextStyle(
                              color: sp.textPrimary,
                              fontSize: 16.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: sp.textSecondary,
                            ),
                            tooltip: '关闭',
                          ),
                        ],
                      ),

                      // Section 1: Playback Settings (VOD only)
                      if (!widget.isLiveMode) ...[
                        const SizedBox(height: 10),
                        _MoreSectionLabel(title: '播放设置', palette: sp),
                        const SizedBox(height: 8),
                        _MoreCardGroup(
                          palette: sp,
                          children: playbackControlRows,
                        ),
                        const SizedBox(height: 8),
                        Container(
                          decoration: BoxDecoration(
                            color: sp.surfaceElevated,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: sp.hairline),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.fast_forward_rounded,
                                      size: 18,
                                      color: _skipConfig.isActive
                                          ? sp.red
                                          : sp.textSecondary,
                                    ),
                                    const SizedBox(width: 10),
                                    Text(
                                      '跳过片头片尾',
                                      style: TextStyle(
                                        color: sp.textPrimary,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (_skipConfig.isActive) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: sp.red.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(5),
                                        ),
                                        child: Text(
                                          '已生效',
                                          style: TextStyle(
                                            color: sp.red,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                    const Spacer(),
                                    Transform.scale(
                                      scale: 0.82,
                                      alignment: Alignment.centerRight,
                                      child: Switch(
                                        key: const ValueKey(
                                          'more_sheet_skip_enabled_switch',
                                        ),
                                        value: _skipConfig.enabled,
                                        activeTrackColor: sp.red,
                                        onChanged: (val) {
                                          _toggleSkipIntroOutroEnabled(val);
                                          sheetSetState(() {});
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Divider(
                                height: 1,
                                indent: 12,
                                endIndent: 12,
                                color: sp.hairline,
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  12,
                                  4,
                                ),
                                child: ValueListenableBuilder<Duration>(
                                  valueListenable: _osdPositionNotifier,
                                  builder: (_, livePos, _) {
                                    final posMs = livePos.inMilliseconds > 0
                                        ? livePos.inMilliseconds
                                        : _position.inMilliseconds;
                                    final durMs = _duration.inMilliseconds;
                                    return Row(
                                      children: [
                                        Icon(
                                          Icons.schedule_rounded,
                                          size: 14,
                                          color: sp.textMuted,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          durMs > 0
                                              ? '当前进度 ${formatPlaybackTime(posMs)} / ${formatPlaybackTime(durMs)}'
                                              : '当前进度 ${formatPlaybackTime(posMs)}',
                                          style: TextStyle(
                                            color: sp.textSecondary,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w500,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                              // Intro row
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  6,
                                  10,
                                  8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            '片头时间',
                                            style: TextStyle(
                                              color: sp.textPrimary,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Text(
                                            _skipConfig.hasIntro
                                                ? '前 ${formatPlaybackTime(_skipConfig.introMs)} 自动跳过'
                                                : '未设置',
                                            style: TextStyle(
                                              color: _skipConfig.hasIntro
                                                  ? sp.textSecondary
                                                  : sp.textMuted,
                                              fontSize: 11.5,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    OutlinedButton(
                                      key: const ValueKey(
                                        'more_sheet_set_intro_btn',
                                      ),
                                      onPressed: () {
                                        _setCurrentPositionAsIntro();
                                        sheetSetState(() {});
                                      },
                                      style: OutlinedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        minimumSize: const Size(0, 30),
                                        side: BorderSide(
                                          color: sp.hairlineStrong,
                                        ),
                                      ),
                                      child: const Text(
                                        '设为当前',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    if (_skipConfig.hasIntro) ...[
                                      const SizedBox(width: 4),
                                      IconButton(
                                        key: const ValueKey(
                                          'more_sheet_clear_intro_btn',
                                        ),
                                        visualDensity: VisualDensity.compact,
                                        constraints: const BoxConstraints(
                                          minWidth: 30,
                                          minHeight: 30,
                                        ),
                                        padding: EdgeInsets.zero,
                                        tooltip: '清除片头时间',
                                        onPressed: () {
                                          _clearIntroSkip();
                                          sheetSetState(() {});
                                        },
                                        icon: Icon(
                                          Icons.delete_outline_rounded,
                                          size: 17,
                                          color: sp.textMuted,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              Divider(
                                height: 1,
                                indent: 12,
                                endIndent: 12,
                                color: sp.hairline,
                              ),
                              // Outro row
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  8,
                                  10,
                                  10,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            '片尾时间',
                                            style: TextStyle(
                                              color: sp.textPrimary,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Text(
                                            _skipConfig.hasOutro
                                                ? (outroTrigger != null
                                                    ? '结尾前 ${formatPlaybackTime(_skipConfig.outroMs)}（${formatPlaybackTime(outroTrigger)}跳过）'
                                                    : '结尾前 ${formatPlaybackTime(_skipConfig.outroMs)} 自动跳过')
                                                : '未设置',
                                            style: TextStyle(
                                              color: _skipConfig.hasOutro
                                                  ? sp.textSecondary
                                                  : sp.textMuted,
                                              fontSize: 11.5,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    OutlinedButton(
                                      key: const ValueKey(
                                        'more_sheet_set_outro_btn',
                                      ),
                                      onPressed: () {
                                        _setCurrentPositionAsOutro();
                                        sheetSetState(() {});
                                      },
                                      style: OutlinedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        minimumSize: const Size(0, 30),
                                        side: BorderSide(
                                          color: sp.hairlineStrong,
                                        ),
                                      ),
                                      child: const Text(
                                        '设为当前',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    if (_skipConfig.hasOutro) ...[
                                      const SizedBox(width: 4),
                                      IconButton(
                                        key: const ValueKey(
                                          'more_sheet_clear_outro_btn',
                                        ),
                                        visualDensity: VisualDensity.compact,
                                        constraints: const BoxConstraints(
                                          minWidth: 30,
                                          minHeight: 30,
                                        ),
                                        padding: EdgeInsets.zero,
                                        tooltip: '清除片尾时间',
                                        onPressed: () {
                                          _clearOutroSkip();
                                          sheetSetState(() {});
                                        },
                                        icon: Icon(
                                          Icons.delete_outline_rounded,
                                          size: 17,
                                          color: sp.textMuted,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      // Section 2: Aspect Ratio (hidden in Live mode where OSD
                      // bottom bar already exposes the aspect switcher)
                      if (!hasOutsideAspectRatio) ...[
                        SizedBox(height: widget.isLiveMode ? 10 : 16),
                        _MoreSectionLabel(title: '画面比例', palette: sp),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final opt in _aspectOptions)
                              ChoiceChip(
                                label: Text(opt.label),
                                selected: _aspectMode == opt.id,
                                selectedColor: sp.red,
                                backgroundColor: sp.surfaceElevated,
                                labelStyle: TextStyle(
                                  color: _aspectMode == opt.id
                                      ? Colors.white
                                      : sp.textPrimary,
                                  fontSize: 12.5,
                                ),
                                onSelected: (_) {
                                  _setAspectMode(opt.id);
                                  sheetSetState(() {});
                                },
                              ),
                          ],
                        ),
                      ],

                      // Section 3: Audio, Subtitles & Video Engine
                      SizedBox(height: hasLeadingSections ? 16 : 10),
                      _MoreSectionLabel(title: '音画与解码', palette: sp),
                      const SizedBox(height: 8),
                      _MoreCardGroup(palette: sp, children: avRows),

                      // Section 4: Tools not already visible outside the sheet
                      if (toolRows.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        _MoreSectionLabel(title: '实用工具', palette: sp),
                        const SizedBox(height: 8),
                        _MoreCardGroup(palette: sp, children: toolRows),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showRecommendationSourceSheet(SmartRecommendationItem rec) {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (ctx) => _RecommendationSourceSheet(
        sourceManager: widget.sourceManager,
        recommendation: rec,
        onPlayVod: (newVod) {
          Navigator.of(ctx).pop();
          unawaited(_switchActiveVod(newVod, isSameTitle: false));
        },
        onOpenFullSearch: widget.onSearchTitle == null
            ? null
            : () {
                Navigator.of(ctx).pop();
                Navigator.of(context).maybePop();
                widget.onSearchTitle?.call(rec.title);
              },
        onOpenCloudSettings: () {
          Navigator.of(ctx).pop();
          Navigator.of(context).maybePop();
          widget.onOpenCloudSettings?.call();
        },
      ),
    );
  }

  String _buildTechStatsTooltip() {
    final lines = <String>[];
    if (_mpvVideoWidth != null &&
        _mpvVideoHeight != null &&
        _mpvVideoWidth! > 0 &&
        _mpvVideoHeight! > 0) {
      lines.add('分辨率: $_mpvVideoWidth×$_mpvVideoHeight');
    }
    if (_mpvVideoFps != null && _mpvVideoFps! > 0) {
      lines.add('帧率: ${_mpvVideoFps!.toStringAsFixed(2)} fps');
    }
    if (_isProxyAccelerated) {
      final spd = _formatSpeed(_proxySpeedBps);
      lines.add(spd.isNotEmpty ? '并发代理加速: $spd' : '并发代理加速: 已启用');
    }
    if (_activeDoviEngine != ActiveDoviEngine.none) {
      lines.add('杜比引擎: $_doviPillLabel');
    }
    lines.add('渲染: 内嵌硬件加速播放');
    return lines.join('\n');
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  BoxFit get _videoBoxFit => switch (_aspectMode) {
        'cover' || 'crop21_9' => BoxFit.cover,
        'fill' => BoxFit.fill,
        _ => BoxFit.contain,
      };

  double? get _videoAspectRatio => switch (_aspectMode) {
        '16:9' => 16 / 9,
        '4:3' => 4 / 3,
        'crop21_9' => 21 / 9,
        _ => null,
      };

  double get _videoScaleFactor {
    final modeScale = switch (_aspectMode) {
      'scale75' => 0.75,
      'scale50' => 0.50,
      'crop21_9' => 1.32,
      _ => 1.0,
    };
    return (modeScale * _pinchZoomScale).clamp(0.4, 3.0);
  }

  Widget _wrapVideoSurfaceTransform(Widget surface) {
    final scale = _videoScaleFactor;
    final needsNativeFallbackTransform =
        _isNativeEdrActive && (_prefs.videoRotation != 0 || _prefs.mirrorHorizontal);
    if ((scale - 1.0).abs() < 0.005 && !needsNativeFallbackTransform) {
      return surface;
    }
    Widget child = surface;
    if (needsNativeFallbackTransform) {
      if (_prefs.mirrorHorizontal) {
        child = Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(-1.0, 1.0, 1.0),
          child: child,
        );
      }
      if (_prefs.videoRotation != 0) {
        child = Transform.rotate(
          angle: _prefs.videoRotation * math.pi / 180.0,
          child: child,
        );
      }
    }
    if ((scale - 1.0).abs() >= 0.005) {
      child = Transform.scale(
        scale: scale,
        child: child,
      );
    }
    return ClipRect(child: child);
  }

  String get _aspectLabel => _aspectOptions
      .firstWhere(
        (e) => e.id == _aspectMode,
        orElse: () => _aspectOptions.first,
      )
      .label;

  void _setShortDramaMode(bool enabled) {
    if (widget.isLiveMode) return;
    final wasShortDrama = _isShortDramaMode;
    setState(() {
      _shortDramaModeOverride = enabled;
      if (!enabled) {
        _isShortDramaCleanMode = false;
        _cancelNextDramaCountdown();
        if (_rightTab == PlayerRightTab.recommends) {
          _rightTab = PlayerRightTab.episodes;
        }
      } else {
        _isInPageMiniPlayerVisible = false;
      }
    });
    if (_isMobileFullscreen) {
      _enterImmersiveIfMobile();
    }
    if (enabled && _shortDramaQueue.length <= 1) {
      unawaited(_ensureShortDramaRecommendations());
    }
    if (!enabled && _meta == null && !_isScrapingMeta) {
      unawaited(_scrapeMetadataForCurrentVod());
    }
    if (wasShortDrama != _isShortDramaMode) {
      _showHudHint(enabled ? '已切换至竖屏短剧模式' : '已切换至标准横屏模式');
    }
  }

  void _toggleShortDramaAspectFill() {
    final nextMode = _aspectMode == 'cover' ? 'fit' : 'cover';
    setState(() => _aspectMode = nextMode);
    if (widget.sourceManager.storage.isInitialized) {
      unawaited(widget.sourceManager.storage.setAspectRatioMode(nextMode));
    }
    _showHudHint(nextMode == 'cover' ? '画面：铺满裁剪' : '画面：自适应');
  }

  void _showShortDramaPanelSheet(PlayerRightTab initialTab) {
    final vod = _activeVod;
    if (vod == null) return;
    final p = context.kineo;
    var sheetTab = initialTab;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        final sp = ctx.kineo;
        return StatefulBuilder(
          builder: (_, sheetSetState) {
            final curVod = _activeVod ?? vod;
            final currentSrc = _currentSource;
            final currentEp = _currentEpisode;
            final totalEps = currentSrc?.episodes.length ?? 0;
            final cleanTitle = TitleCleaner.cleanTitle(curVod.title);
            final displayTitle =
                cleanTitle.isNotEmpty ? cleanTitle : curVod.title.trim();
            final sourceLabel =
                _resolveHeaderSourceLabel(curVod, currentSrc, currentEp);
            final posterUrl = PosterUrlSanitizer.sanitize(
              curVod.posterUrl.isNotEmpty
                  ? curVod.posterUrl
                  : (_meta?.posterUrl ?? ''),
            );
            final epTag = totalEps <= 1
                ? (currentEp?.name.trim().isNotEmpty == true
                    ? currentEp!.name.trim()
                    : '全 1 集')
                : '第 ${_episodeIndex + 1} / $totalEps 集';

            return SafeArea(
              top: false,
              child: SizedBox(
                key: const ValueKey('short_drama_panel_sheet'),
                height: MediaQuery.sizeOf(ctx).height * 0.72,
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: sp.hairlineStrong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    ShortDramaHeaderCard(
                      title: displayTitle,
                      posterUrl: posterUrl,
                      episodeTag: epTag,
                      sourceLabel: sourceLabel,
                      remarks: curVod.remarks,
                      synopsis: curVod.content,
                      isFavorite: _isFavorite,
                      onToggleFavorite: () {
                        unawaited(_toggleFavorite().then((_) {
                          if (ctx.mounted) sheetSetState(() {});
                        }));
                      },
                    ),
                    Divider(height: 1, thickness: 1, color: sp.hairline),
                    Expanded(
                      child: PlayerRightPanel(
                        sourceManager: widget.sourceManager,
                        vod: curVod,
                        routeIndex: _routeIndex,
                        episodeIndex: _episodeIndex,
                        activeTab: sheetTab,
                        isShortDrama: true,
                        flatSurface: true,
                        shortDramaQueue: _shortDramaQueue,
                        shortDramaQueueIndex: _shortDramaQueueIndex,
                        isLoadingShortDramaQueue: _isLoadingShortDramaQueue,
                        onSelectShortDrama: (idx) {
                          Navigator.of(ctx).pop();
                          if (!mounted) return;
                          unawaited(_switchToShortDramaAt(idx));
                        },
                        onRefreshShortDramaQueue: () {
                          unawaited(
                            _ensureShortDramaRecommendations(forceRefresh: true)
                                .then((_) {
                              if (ctx.mounted) sheetSetState(() {});
                            }),
                          );
                        },
                        onTabChange: (t) {
                          sheetSetState(() => sheetTab = t);
                          if (mounted) setState(() => _rightTab = t);
                        },
                        onSelectRoute: (idx) {
                          _switchVodRoute(idx);
                          sheetSetState(() {});
                        },
                        onSelectEpisode: (idx) {
                          Navigator.of(ctx).pop();
                          if (!mounted) return;
                          _playEpisode(idx, seekMs: 0);
                        },
                        onSwitchVod: (newVod) async {
                          Navigator.of(ctx).pop();
                          if (!mounted) return;
                          await _switchActiveVod(newVod, isSameTitle: true);
                        },
                        episodeProgress: _episodeProgress,
                        externalSubtitles: _externalSubtitles,
                        isLoadingExternalSubtitles:
                            _isLoadingExternalSubtitles,
                        activeExternalSubUrl: _activeExternalSubUrl,
                        onSelectExternalSubtitle: (sub) {
                          _userChangedSubtitleTrack = true;
                          unawaited(_mountExternalSubtitle(sub, announce: true));
                          sheetSetState(() {});
                        },
                        danmakuInfo: _danmakuInfo,
                        danmakuRenderedCount: _danmakuItems.length,
                        danmakuMatching: _danmakuMatching,
                        danmakuVisible: _danmakuVisible,
                        danmakuStatusNote: _danmakuStatusNote,
                        danmakuSettings: _danmakuSettings,
                        danmakuMediaKey: _danmakuMediaKey,
                        durationSec: _duration.inSeconds > 10
                            ? _duration.inMilliseconds / 1000.0
                            : null,
                        onDanmakuSettingsChanged: (next) {
                          _updateDanmakuSettings(next);
                          sheetSetState(() {});
                        },
                        onDanmakuLoaded: (res) {
                          _applyLoadedDanmaku(res);
                          sheetSetState(() {});
                        },
                        onToggleDanmakuVisible: () {
                          _handleDanmakuQuickToggle();
                          sheetSetState(() {});
                        },
                        onDanmakuFiltersUpdated: () async {
                          await _reloadCurrentDanmakuFromCache();
                          if (ctx.mounted) sheetSetState(() {});
                        },
                        isLoadingEpisodes: _isLoadingVodDetail,
                        onOpenCloudSettings: widget.onOpenCloudSettings == null
                            ? null
                            : () {
                                Navigator.of(ctx).pop();
                                Navigator.of(context).maybePop();
                                widget.onOpenCloudSettings?.call();
                              },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showShortDramaSynopsisSheet() {
    final vod = _activeVod;
    if (vod == null) return;
    final p = context.kineo;
    final cleanTitle = TitleCleaner.cleanTitle(vod.title);
    final title = cleanTitle.isNotEmpty ? cleanTitle : vod.title.trim();
    final cleanSynopsis = vod.content
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        final sp = ctx.kineo;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: sp.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: sp.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (vod.typeName.trim().isNotEmpty)
                      Chip(
                        label: Text(vod.typeName.trim()),
                        visualDensity: VisualDensity.compact,
                      ),
                    if (vod.remarks.trim().isNotEmpty)
                      Chip(
                        label: Text(vod.remarks.trim()),
                        visualDensity: VisualDensity.compact,
                      ),
                    if (vod.year.trim().isNotEmpty)
                      Chip(
                        label: Text(vod.year.trim()),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                if (vod.actor.trim().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '主演：${vod.actor.trim()}',
                    style: TextStyle(
                      color: sp.textSecondary,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  cleanSynopsis.isNotEmpty ? cleanSynopsis : '暂无更多剧情简介',
                  style: TextStyle(
                    color: sp.textPrimary,
                    fontSize: 13.5,
                    height: 1.55,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Preserved native `Video` / Apple EDR media surface wrapped in a stable
  /// [GlobalKey] so switching between Short Drama Mode, Standard Landscape
  /// Mode, and Fullscreen never recreates the native rendering surface.
  Widget _buildVideoMediaLayer() {
    final controller = _videoController;
    final renderMainVideo = controller != null &&
        (_isShortDramaMode || !(_isInPageMiniPlayerVisible && !_isImmersive));
    return KeyedSubtree(
      key: _videoMediaKey,
      child: RepaintBoundary(
        child: Center(
          child: _wrapVideoSurfaceTransform(
            _isNativeEdrActive
                ? _buildNativeAppleEdrSurface()
                : (renderMainVideo
                    ? Video(
                        controller: controller,
                        controls: NoVideoControls,
                        fit: _videoBoxFit,
                        aspectRatio: _videoAspectRatio,
                        fill: Colors.black,
                        subtitleViewConfiguration:
                            _buildSubtitleViewConfiguration(),
                      )
                    : const SizedBox.expand(
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: Colors.black),
                        ),
                      )),
          ),
        ),
      ),
    );
  }

  Widget _buildShortDramaPage(BuildContext context, KineoPalette p) {
    final vod = _activeVod;
    if (vod == null) return _buildVideoStage();

    final cleanTitle = TitleCleaner.cleanTitle(vod.title);
    final displayTitle = cleanTitle.isNotEmpty ? cleanTitle : vod.title.trim();
    final currentSrc = _currentSource;
    final currentEp = _currentEpisode;
    final eps = currentSrc?.episodes ?? const <PlayEpisode>[];
    final totalEpisodes = eps.length;
    final sourceLabel = _resolveHeaderSourceLabel(vod, currentSrc, currentEp);
    final posterUrl = PosterUrlSanitizer.sanitize(
      vod.posterUrl.isNotEmpty ? vod.posterUrl : (_meta?.posterUrl ?? ''),
    );

    final rightPanel = PlayerRightPanel(
      sourceManager: widget.sourceManager,
      vod: vod,
      routeIndex: _routeIndex,
      episodeIndex: _episodeIndex,
      activeTab: _rightTab,
      isShortDrama: true,
      flatSurface: true,
      shortDramaQueue: _shortDramaQueue,
      shortDramaQueueIndex: _shortDramaQueueIndex,
      isLoadingShortDramaQueue: _isLoadingShortDramaQueue,
      onSelectShortDrama: (idx) => unawaited(_switchToShortDramaAt(idx)),
      onRefreshShortDramaQueue: () =>
          unawaited(_ensureShortDramaRecommendations(forceRefresh: true)),
      onTabChange: (t) => setState(() => _rightTab = t),
      onSelectRoute: _switchVodRoute,
      onSelectEpisode: (idx) => _playEpisode(idx, seekMs: 0),
      onSwitchVod: (newVod) => _switchActiveVod(newVod, isSameTitle: true),
      episodeProgress: _episodeProgress,
      externalSubtitles: _externalSubtitles,
      isLoadingExternalSubtitles: _isLoadingExternalSubtitles,
      activeExternalSubUrl: _activeExternalSubUrl,
      onSelectExternalSubtitle: (sub) {
        _userChangedSubtitleTrack = true;
        unawaited(_mountExternalSubtitle(sub, announce: true));
      },
      danmakuInfo: _danmakuInfo,
      danmakuRenderedCount: _danmakuItems.length,
      danmakuMatching: _danmakuMatching,
      danmakuVisible: _danmakuVisible,
      danmakuStatusNote: _danmakuStatusNote,
      danmakuSettings: _danmakuSettings,
      danmakuMediaKey: _danmakuMediaKey,
      durationSec:
          _duration.inSeconds > 10 ? _duration.inMilliseconds / 1000.0 : null,
      onDanmakuSettingsChanged: _updateDanmakuSettings,
      onDanmakuLoaded: _applyLoadedDanmaku,
      onToggleDanmakuVisible: _handleDanmakuQuickToggle,
      onDanmakuFiltersUpdated: _reloadCurrentDanmakuFromCache,
      isLoadingEpisodes: _isLoadingVodDetail,
      onOpenCloudSettings: widget.onOpenCloudSettings == null
          ? null
          : () {
              Navigator.of(context).maybePop();
              widget.onOpenCloudSettings?.call();
            },
    );

    final Widget? danmakuOverlay = _danmakuItems.isEmpty
        ? null
        : ValueListenableBuilder<double?>(
            valueListenable: _seekPreviewSecNotifier,
            builder: (_, previewSec, _) => DanmakuCanvas(
              items: _danmakuItems,
              settings: _danmakuSettings,
              positionSec: _position.inMilliseconds / 1000.0,
              positionListenable: _danmakuPositionNotifier,
              isPlaying: _isPlaying,
              speed: _speed,
              visible: _danmakuVisible,
              seekPreviewSec: previewSec,
              protectSubtitleBottom: _prefs.danmakuProtectSubtitle,
              controller: _danmakuCanvasController,
              onTapDanmaku: null,
              episodeKey:
                  '${_activeVod?.vodKey}:$_routeIndex:$_episodeIndex:${_danmakuInfo?.episodeId}',
            ),
          );

    final Widget? skipIntroOverlay = (!_isLocked &&
            !_isInPipMode &&
            _errorMessage.isEmpty &&
            !_showCellularWarning &&
            !_showPlaybackCompletedOverlay &&
            _skipConfig.hasIntro &&
            !_skipIntroPillDismissed &&
            _duration.inMilliseconds > 0 &&
            _skipConfig.introMs < _duration.inMilliseconds - 5000)
        ? Positioned(
            left: 12,
            bottom: 118,
            child: ValueListenableBuilder<Duration>(
              valueListenable: _osdPositionNotifier,
              builder: (_, livePos, _) {
                if (livePos.inMilliseconds >= _skipConfig.introMs - 500) {
                  return const SizedBox.shrink();
                }
                final introTarget =
                    Duration(milliseconds: _skipConfig.introMs);
                return SkipIntroFloatingButton(
                  targetPosition: introTarget,
                  onSkip: () {
                    _introSkippedThisEpisode = true;
                    _pushLivePosition(
                      introTarget,
                      forceOsd: true,
                      checkAutoSkip: false,
                    );
                    unawaited(_seekToPosition(introTarget));
                    _showHudHint(
                      '已跳过片头 (${formatPlaybackTime(_skipConfig.introMs)})',
                    );
                  },
                  onDismiss: () {
                    setState(() => _skipIntroPillDismissed = true);
                  },
                );
              },
            ),
          )
        : null;

    final Widget? outroOverlay = (_outroCountdownSec != null &&
            !_isLocked &&
            !_isInPipMode &&
            _errorMessage.isEmpty &&
            _hasNextEpisode)
        ? Positioned(
            right: 12,
            bottom: 118,
            child: OutroCountdownCard(
              secondsRemaining: _outroCountdownSec!,
              nextEpisodeLabel: eps[_episodeIndex + 1].name,
              onPlayNextNow: () {
                _cancelOutroCountdown();
                _playEpisode(_episodeIndex + 1, seekMs: 0);
              },
              onCancel: _cancelOutroCountdown,
            ),
          )
        : null;

    final Widget? statsOverlay = (_showStatsOverlay && !_isInPipMode)
        ? Positioned(
            top: 56,
            left: 10,
            right: 10,
            child: StatsForNerdsOverlay(
              stats: _techStats,
              onClose: _toggleStatsOverlay,
            ),
          )
        : null;

    final Widget? completedOverlay = (_showPlaybackCompletedOverlay &&
            _errorMessage.isEmpty &&
            !_showCellularWarning)
        ? PlaybackCompletedOverlay(
            title: displayTitle,
            episodeLabel: currentEp?.name ?? '',
            nextEpisodeLabel:
                _hasNextEpisode ? eps[_episodeIndex + 1].name : '',
            onReplay: () {
              setState(() => _showPlaybackCompletedOverlay = false);
              _resetEpisodeSkipGuards();
              _pushLivePosition(
                Duration.zero,
                forceOsd: true,
                checkAutoSkip: false,
              );
              unawaited(_seekToPosition(Duration.zero));
              if (_isNativeEdrActive) {
                unawaited(
                  _nativeEdrChannel
                      .invokeMethod<void>('play')
                      .catchError((_) {}),
                );
              } else {
                unawaited(_player?.play());
              }
            },
            onPlayNext: _hasNextEpisode
                ? () {
                    setState(() => _showPlaybackCompletedOverlay = false);
                    _playEpisode(_episodeIndex + 1, seekMs: 0);
                  }
                : null,
            onClose: () {
              setState(() => _showPlaybackCompletedOverlay = false);
            },
          )
        : null;

    final Widget? cellularOverlay =
        (_showCellularWarning && _errorMessage.isEmpty)
            ? CellularWarningOverlay(
                detailText: '当前正使用 4G/5G 移动流量播放高清视频',
                onContinue: () {
                  setState(() {
                    _cellularWarningAcceptedThisSession = true;
                    _showCellularWarning = false;
                  });
                  if (!widget.debugDisableNativePlayer) {
                    unawaited(_loadCurrentMedia());
                  }
                },
                onDontRemindAgain: () {
                  _updatePlayerPreferences(
                    _prefs.copyWith(cellularWarningEnabled: false),
                  );
                  setState(() {
                    _cellularWarningAcceptedThisSession = true;
                    _showCellularWarning = false;
                  });
                  if (!widget.debugDisableNativePlayer) {
                    unawaited(_loadCurrentMedia());
                  }
                },
                onCancel: () {
                  setState(() => _showCellularWarning = false);
                },
              )
            : null;

    return ValueListenableBuilder<bool>(
      valueListenable: _osdVisibleNotifier,
      builder: (_, showOsd, _) {
        final hideCursor = _shouldHideMouseCursor(
          showOsd: showOsd && !_isShortDramaCleanMode,
        );
        return ShortDramaPlayerView(
          vod: vod,
          displayTitle: displayTitle,
          episodeIndex: _episodeIndex,
          totalEpisodes: totalEpisodes,
          currentEpisodeLabel: currentEp?.name ?? '',
          prevEpisodeLabel: _hasPrevEpisode ? eps[_episodeIndex - 1].name : '',
          nextEpisodeLabel: _hasNextEpisode ? eps[_episodeIndex + 1].name : '',
          sourceLabel: sourceLabel,
          qualityLabel: _qualityLabel,
          canSwitchQuality: _canSwitchQualityOrRoute,
          posterUrl: posterUrl,
          synopsis: vod.content,
          remarks: vod.remarks,
          videoMediaLayer: _buildVideoMediaLayer(),
          danmakuOverlay: danmakuOverlay,
          rightPanel: rightPanel,
          isPlaying: _isPlaying,
          isBuffering: _isBuffering,
          isResolving: _isResolving,
          resolvingHint: _resolvingHint,
          bufferingStatusLabel: _bufferingStatusLabel,
          errorMessage: _errorMessage,
          isFavorite: _isFavorite,
          speed: _speed,
          longPressSpeed: _prefs.longPressSpeed,
          aspectMode: _aspectMode,
          danmakuVisible: _danmakuVisible,
          danmakuLoaded: _danmakuInfo != null,
          danmakuMatching: _danmakuMatching,
          danmakuToast: _danmakuToast,
          isCleanMode: _isShortDramaCleanMode,
          isLocked: _isLocked,
          isImmersive: _isImmersive,
          isTheaterFullscreen: _isTheaterFullscreen,
          isDesktopFullscreen: _isDesktopFullscreen,
          isRightPanelCollapsed: _isRightPanelCollapsed,
          isDesktop: _isDesktop,
          routeTransitionSettled: _routeTransitionSettled,
          hadEntranceAnimation: _hadEntranceAnimation,
          videoAspectRatioHint: _detectedVideoAspectRatio,
          duration: _duration,
          positionListenable: _osdPositionNotifier,
          bufferedListenable: _bufferedPositionNotifier,
          volumeListenable: _volumeNotifier,
          telemetryListenable: _telemetryNotifier,
          topTelemetryLabelBuilder: () => _topTelemetryLabel,
          hudHintListenable: _hudHintNotifier,
          hideMouseCursor: hideCursor,
          skipConfig: _skipConfig,
          chapters: _chapters,
          abLoopStart: _abLoopStartMs != null
              ? Duration(milliseconds: _abLoopStartMs!)
              : null,
          abLoopEnd: _abLoopEndMs != null
              ? Duration(milliseconds: _abLoopEndMs!)
              : null,
          heatmapData: _danmakuSettings.heatmapEnabled ? _danmakuHeatmap : null,
          showHeatmap: _danmakuSettings.heatmapEnabled,
          skipIntroOverlay: skipIntroOverlay,
          outroCountdownOverlay: outroOverlay,
          statsOverlay: statsOverlay,
          playbackCompletedOverlay: completedOverlay,
          cellularWarningOverlay: cellularOverlay,
          errorOverlayBuilder: (ctx, compact) =>
              _buildErrorOverlay(ctx, compact: compact),
          onBack: () {
            if (_isShortDramaCleanMode) {
              setState(() => _isShortDramaCleanMode = false);
            } else if (_isImmersive) {
              _exitImmersiveMode();
            } else {
              Navigator.of(context).maybePop();
            }
          },
          onTogglePlayPause: () {
            _requestPlayerKeyboardFocus(forceFromEditable: true);
            unawaited(_togglePlayOrPause());
          },
          onPrevEpisode: _hasPrevEpisode
              ? () => _playEpisode(_episodeIndex - 1, seekMs: 0)
              : null,
          onNextEpisode: _hasNextEpisode
              ? () => _playEpisode(_episodeIndex + 1, seekMs: 0)
              : null,
          onToggleFavorite: () => unawaited(_toggleFavorite()),
          onOpenEpisodesSheet: () =>
              _showShortDramaPanelSheet(PlayerRightTab.episodes),
          onOpenSourcesSheet: () =>
              _showShortDramaPanelSheet(PlayerRightTab.sources),
          onToggleDanmaku: _handleDanmakuQuickToggle,
          onOpenDanmakuSettings: _showDanmakuStyleSheet,
          onOpenSpeedSheet: _showSpeedSheet,
          onOpenQualitySheet: _showQualityAndRouteSheet,
          onOpenMoreSheet: _showMoreSettingsSheet,
          onToggleCleanMode: () {
            setState(() => _isShortDramaCleanMode = !_isShortDramaCleanMode);
          },
          onToggleAspectFill: _toggleShortDramaAspectFill,
          onSwitchToLandscapeLayout: () => _setShortDramaMode(false),
          onToggleTheaterFullscreen: _toggleTheaterFullscreen,
          onToggleFullscreen: _toggleAnyFullscreen,
          onToggleRightPanel: () => setState(
            () => _isRightPanelCollapsed = !_isRightPanelCollapsed,
          ),
          onToggleMute: _toggleMute,
          onSeekStart: (target) {
            _isDraggingSlider = true;
            _osdTimer?.cancel();
            _osdPositionNotifier.value = target;
            _seekPreviewSecNotifier.value = target.inMilliseconds / 1000.0;
          },
          onSeekUpdate: (target) {
            _osdPositionNotifier.value = target;
            _seekPreviewSecNotifier.value = target.inMilliseconds / 1000.0;
          },
          onSeekEnd: (target) {
            _isDraggingSlider = false;
            _seekPreviewSecNotifier.value = null;
            _handleManualSeekTo(target);
            _pushLivePosition(
              target,
              forceOsd: true,
              checkAutoSkip: false,
            );
            unawaited(_seekToPosition(target));
            _scheduleOsdAutoHide();
          },
          onLongPressSpeedStart: (boostSpeed) {
            _speedBeforeLongPress ??= _speed;
            unawaited(_setPlaybackRate(boostSpeed));
          },
          onLongPressSpeedEnd: () {
            final restore = _speedBeforeLongPress;
            _speedBeforeLongPress = null;
            if (restore != null) {
              unawaited(_setPlaybackRate(restore));
            }
          },
          onInterceptTap: (localPos, globalPos) {
            if (_isLocked || !_danmakuVisible || _danmakuItems.isEmpty) {
              return false;
            }
            final hit = _danmakuCanvasController.hitTest(localPos);
            if (hit == null) return false;
            _handleTapDanmaku(hit, globalPos);
            return true;
          },
          onHoverVideoStage: _onVideoStageHover,
          onExitVideoStage: (_) => _lastHoverPosition = null,
          onShowSynopsisSheet: _showShortDramaSynopsisSheet,
          queueIndex: _shortDramaQueueIndex,
          queueLength: _shortDramaQueue.length,
          prevShortDramaTitle: _prevShortDrama != null
              ? (TitleCleaner.cleanTitle(_prevShortDrama!.title).isNotEmpty
                  ? TitleCleaner.cleanTitle(_prevShortDrama!.title)
                  : _prevShortDrama!.title.trim())
              : '',
          nextShortDramaTitle: _nextShortDrama != null
              ? (TitleCleaner.cleanTitle(_nextShortDrama!.title).isNotEmpty
                  ? TitleCleaner.cleanTitle(_nextShortDrama!.title)
                  : _nextShortDrama!.title.trim())
              : '',
          nextShortDramaPosterUrl: _nextShortDrama != null
              ? PosterUrlSanitizer.sanitize(_nextShortDrama!.posterUrl)
              : '',
          nextShortDramaRemarks: _nextShortDrama?.remarks ?? '',
          nextDramaCountdownSec: _nextDramaCountdownSec,
          onPrevShortDrama: _hasPrevShortDrama
              ? () => unawaited(_switchToShortDramaAt(_shortDramaQueueIndex - 1))
              : null,
          onNextShortDrama: _hasNextShortDrama
              ? () => unawaited(_switchToShortDramaAt(_shortDramaQueueIndex + 1))
              : null,
          onOpenRecommendsSheet: () =>
              _showShortDramaPanelSheet(PlayerRightTab.recommends),
          onReplayEpisode: _replayCurrentEpisode,
          onCancelNextDramaCountdown: _cancelNextDramaCountdown,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final useShortDrama = _isShortDramaMode;
    final Widget bodyContent;
    if (useShortDrama) {
      bodyContent = _buildShortDramaPage(context, p);
    } else {
      final videoStage = KeyedSubtree(
        key: _playerStageKey,
        child: _buildVideoStage(),
      );
      bodyContent = _isImmersive
          ? videoStage
          : _buildVodEmbeddedPage(context, p, videoStage);
    }

    final shouldBlockPop = !widget.isLiveMode &&
        (_isImmersive || (useShortDrama && _isShortDramaCleanMode));

    return PopScope(
      canPop: !shouldBlockPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (useShortDrama && _isShortDramaCleanMode) {
          setState(() => _isShortDramaCleanMode = false);
        } else if (!widget.isLiveMode && _isImmersive) {
          _exitImmersiveMode();
        }
      },
      child: Scaffold(
        backgroundColor: (_isImmersive || useShortDrama) ? Colors.black : p.canvas,
        body: Focus(
          focusNode: _keyboardFocusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: FocusScope(
            node: _playerFocusScopeNode,
            child: bodyContent,
          ),
        ),
      ),
    );
  }

  /// MoonTV-Desktop style embedded VOD player page:
  /// Row 1: Title line (`影片标题 > 第 X 集`) + badges + right-panel collapse toggle
  /// Row 2: Embedded 4K Player (3/4) + Compact Utility Strip | Right 3-Tab Panel (1/4)
  /// Row 3: Scraped Metadata Showcase (Poster Left + Info Right)
  /// Row 4: Douban Short Comments
  /// Row 5: Multi-Source Related Recommendations
  Widget _buildVodEmbeddedPage(
    BuildContext context,
    KineoPalette p,
    Widget videoStage,
  ) {
    final vod = _activeVod;
    if (vod == null) return videoStage;

    final size = MediaQuery.sizeOf(context);
    final screenH = size.height;
    final isWideShell = KineoBreakpoints.isWide(context);
    final horizontalPad = isWideShell ? 32.0 : 16.0;
    final stageHeight = (screenH * 0.72).clamp(460.0, 780.0);

    final cleanTitle = TitleCleaner.cleanTitle(vod.title);
    final displayTitle = cleanTitle.isNotEmpty ? cleanTitle : vod.title.trim();
    final currentSrc = _currentSource;
    final currentEp = _currentEpisode;
    final totalEpisodes = currentSrc?.episodes.length ?? 0;
    final sourceLabel = _resolveHeaderSourceLabel(vod, currentSrc, currentEp);
    final mediaType = _meta?.mediaType.isNotEmpty == true
        ? _meta!.mediaType
        : (totalEpisodes > 1 ? 'tv' : 'movie');
    final effectiveYear =
        (_meta?.year.isNotEmpty == true) ? _meta!.year : vod.year;

    final ambientUrl = (_meta?.backdropUrl.trim().isNotEmpty == true)
        ? _meta!.backdropUrl.trim()
        : PosterUrlSanitizer.sanitize(
            vod.posterUrl.isNotEmpty ? vod.posterUrl : (_meta?.posterUrl ?? ''),
          );

    final rightPanel = PlayerRightPanel(
      sourceManager: widget.sourceManager,
      vod: vod,
      routeIndex: _routeIndex,
      episodeIndex: _episodeIndex,
      activeTab: _rightTab,
      onTabChange: (t) => setState(() => _rightTab = t),
      onSelectRoute: _switchVodRoute,
      onSelectEpisode: (idx) => _playEpisode(idx, seekMs: 0),
      onSwitchVod: (newVod) => _switchActiveVod(newVod, isSameTitle: true),
      episodeProgress: _episodeProgress,
      externalSubtitles: _externalSubtitles,
      isLoadingExternalSubtitles: _isLoadingExternalSubtitles,
      activeExternalSubUrl: _activeExternalSubUrl,
      onSelectExternalSubtitle: (sub) {
        _userChangedSubtitleTrack = true;
        unawaited(_mountExternalSubtitle(sub, announce: true));
      },
      danmakuInfo: _danmakuInfo,
      danmakuRenderedCount: _danmakuItems.length,
      danmakuMatching: _danmakuMatching,
      danmakuVisible: _danmakuVisible,
      danmakuStatusNote: _danmakuStatusNote,
      danmakuSettings: _danmakuSettings,
      danmakuMediaKey: _danmakuMediaKey,
      durationSec:
          _duration.inSeconds > 10 ? _duration.inMilliseconds / 1000.0 : null,
      onDanmakuSettingsChanged: _updateDanmakuSettings,
      onDanmakuLoaded: _applyLoadedDanmaku,
      onToggleDanmakuVisible: _handleDanmakuQuickToggle,
      onDanmakuFiltersUpdated: _reloadCurrentDanmakuFromCache,
      isLoadingEpisodes: _isLoadingVodDetail,
      onOpenCloudSettings: widget.onOpenCloudSettings == null
          ? null
          : () {
              Navigator.of(context).maybePop();
              widget.onOpenCloudSettings?.call();
            },
    );

    final doubanEnabled = !widget.sourceManager.storage.isInitialized ||
        widget.sourceManager.storage.doubanScrapeEnabled;

    return LayoutBuilder(
      builder: (_, viewport) {
        final isWide = viewport.maxWidth >= 840;
        _lastEmbeddedIsWide = isWide;

        return Stack(
          children: [
            // Subtle ambient blurred header backdrop fading cleanly into canvas.
            // Deferred until the route transition settles so the 34px 2-pass
            // GPU Gaussian blur never runs during the entrance animation, then
            // cached once inside RepaintBoundary.
            if (ambientUrl.isNotEmpty && _routeTransitionSettled)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: isWide ? 420 : 280,
                child: IgnorePointer(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(
                      begin: _hadEntranceAnimation ? 0.0 : 1.0,
                      end: 1.0,
                    ),
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    builder: (_, opacity, child) =>
                        Opacity(opacity: opacity, child: child),
                    child: RepaintBoundary(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ImageFiltered(
                            imageFilter: ImageFilter.blur(
                              sigmaX: 34,
                              sigmaY: 34,
                            ),
                            child: CachedNetworkImage(
                              imageUrl: ambientUrl,
                              httpHeaders: MediaMetaService.imageHeadersFor(
                                ambientUrl,
                              ),
                              memCacheWidth: 128,
                              maxWidthDiskCache: 640,
                              fit: BoxFit.cover,
                              color: Colors.white.withValues(
                                alpha: p.isDark ? 0.22 : 0.14,
                              ),
                              colorBlendMode: BlendMode.modulate,
                              errorWidget: (_, _, _) => const SizedBox.shrink(),
                            ),
                          ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  p.canvas.withValues(
                                    alpha: p.isDark ? 0.28 : 0.35,
                                  ),
                                  p.canvas.withValues(alpha: 0.78),
                                  p.canvas,
                                ],
                                stops: const [0.0, 0.68, 1.0],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            SafeArea(
              child: SingleChildScrollView(
                controller: _pageScrollController,
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  12,
                  horizontalPad,
                  48,
                ),
                child: Column(
                  key: const ValueKey('player_embedded_content'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Row 1: Minimal Title Header (`剧名` + `来源`)
                    _buildEmbeddedHeaderRow(
                      p,
                      displayTitle: displayTitle,
                      sourceLabel: sourceLabel,
                      isWide: isWide,
                    ),
                    const SizedBox(height: 10),

                    // Row 2: Main Embedded Player + Right 3-Tab Panel (选集 | 换源 | 弹幕)
                    if (isWide)
                      SizedBox(
                        height: stageHeight,
                        child: LayoutBuilder(
                          builder: (_, rowBox) {
                            final rightW =
                                (rowBox.maxWidth * 0.26).clamp(300.0, 410.0);
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: Column(
                                    children: [
                                      Expanded(
                                        child: Container(
                                          decoration: BoxDecoration(
                                            color: Colors.black,
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: p.hairlineStrong,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: p.shadowColor.withValues(
                                                  alpha: p.isDark ? 0.45 : 0.16,
                                                ),
                                                blurRadius: 24,
                                                offset: const Offset(0, 10),
                                              ),
                                            ],
                                          ),
                                          child: ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(13),
                                            child: videoStage,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      _buildEmbeddedUtilityBar(
                                        p,
                                        isWide: true,
                                      ),
                                    ],
                                  ),
                                ),
                                if (!_isRightPanelCollapsed) ...[
                                  const SizedBox(width: 14),
                                  SizedBox(
                                    width: rightW,
                                    child: RepaintBoundary(child: rightPanel),
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                      )
                    else ...[
                      AspectRatio(
                        aspectRatio: 16 / 9,
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.black,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: p.hairlineStrong),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(11),
                            child: videoStage,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      _buildEmbeddedUtilityBar(
                        p,
                        isWide: false,
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 410,
                        child: RepaintBoundary(child: rightPanel),
                      ),
                    ],

                    // Below-the-fold sections mount once the entrance route
                    // transition settles so frame 0 only lays out the video
                    // stage + right panel.
                    if (_routeTransitionSettled) ...[
                      // Row 3: Scraped Metadata Showcase (Poster Left + Info Right)
                      const SizedBox(height: 20),
                      RepaintBoundary(
                        child: PlayerMediaShowcase(
                          vod: vod,
                          meta: _meta,
                          isScrapingMeta: _isScrapingMeta,
                          currentEpisode: currentEp,
                          totalEpisodes: totalEpisodes,
                          sourceLabel: sourceLabel,
                          qualityLabel: _qualityLabel,
                          techStatsTooltip: _buildTechStatsTooltip(),
                          isFavorite: _isFavorite,
                          onToggleFavorite: _toggleFavorite,
                          onJumpToSources: () {
                            setState(() {
                              _isRightPanelCollapsed = false;
                              _rightTab = PlayerRightTab.sources;
                            });
                            if (_pageScrollController.hasClients) {
                              unawaited(
                                _pageScrollController.animateTo(
                                  0,
                                  duration: const Duration(milliseconds: 280),
                                  curve: Curves.easeOutCubic,
                                ),
                              );
                            }
                          },
                        ),
                      ),

                      // Row 4: Douban Short Comments
                      const SizedBox(height: 20),
                      RepaintBoundary(
                        child: PlayerDoubanComments(
                          metaService: widget.sourceManager.mediaMetaService,
                          title: displayTitle,
                          doubanId: _meta?.doubanId ?? '',
                          year: effectiveYear,
                          mediaType: mediaType,
                          waitForMeta: _isScrapingMeta,
                          autoLoad: doubanEnabled,
                        ),
                      ),

                      // Row 5: Multi-Source Related Recommendations
                      const SizedBox(height: 24),
                      RepaintBoundary(
                        child: PlayerSmartRecommendations(
                          metaService: widget.sourceManager.mediaMetaService,
                          title: displayTitle,
                          doubanId: _meta?.doubanId ?? '',
                          tmdbId: _meta?.tmdbId,
                          mediaType: mediaType,
                          year: effectiveYear,
                          waitForMeta: _isScrapingMeta,
                          onSelectRecommendation: _showRecommendationSourceSheet,
                        ),
                      ),
                    ] else
                      const SizedBox(height: 420),
                  ],
                ),
              ),
            ),

            // Pinned draggable In-Page Floating Mini-Player when scrolled down
            if (_isInPageMiniPlayerVisible && !_isImmersive)
              Positioned.fill(
                child: ValueListenableBuilder<Duration>(
                  valueListenable: _osdPositionNotifier,
                  builder: (_, livePos, _) {
                    final durMs = _duration.inMilliseconds;
                    final prog = durMs > 0
                        ? (livePos.inMilliseconds / durMs).clamp(0.0, 1.0)
                        : 0.0;
                    final miniVideo =
                        (_videoController != null && !_isNativeEdrActive)
                            ? Video(
                                controller: _videoController!,
                                controls: NoVideoControls,
                                fit: BoxFit.cover,
                                fill: Colors.black,
                              )
                            : Container(
                                color: Colors.black,
                                alignment: Alignment.center,
                                child: const Icon(
                                  Icons.movie_filter_rounded,
                                  color: Colors.white38,
                                  size: 28,
                                ),
                              );
                    return InPageMiniPlayerOverlay(
                      videoChild: miniVideo,
                      isPlaying: _isPlaying,
                      title: _displayTitle,
                      progress: prog,
                      width: isWide ? 304.0 : 216.0,
                      onTogglePlayPause: () => unawaited(_togglePlayOrPause()),
                      onExpand: () {
                        setState(() => _isInPageMiniPlayerVisible = false);
                        if (_pageScrollController.hasClients) {
                          unawaited(
                            _pageScrollController.animateTo(
                              0,
                              duration: const Duration(milliseconds: 280),
                              curve: Curves.easeOutCubic,
                            ),
                          );
                        }
                      },
                      onClose: () {
                        setState(() {
                          _miniPlayerDismissed = true;
                          _isInPageMiniPlayerVisible = false;
                        });
                      },
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  String _resolveHeaderSourceLabel(
    VodItem vod,
    PlaySource? currentSrc,
    PlayEpisode? currentEp,
  ) {
    final siteName = vod.siteName.trim();
    final provider = currentEp?.panProvider.trim().isNotEmpty == true
        ? currentEp!.panProvider.trim().toLowerCase()
        : (currentSrc?.episodes.isNotEmpty == true
            ? currentSrc!.episodes.first.panProvider.trim().toLowerCase()
            : (widget.resumeHistory?.panProvider.trim().toLowerCase() ?? ''));
    final driveName = switch (provider) {
      'quark' => '夸克网盘',
      'uc' => 'UC网盘',
      'baidu' => '百度网盘',
      _ => '',
    };
    if (siteName.isEmpty) {
      return driveName.isNotEmpty
          ? driveName
          : (currentSrc?.name.trim().isNotEmpty == true
              ? currentSrc!.name.trim()
              : (widget.resumeHistory?.routeName.trim() ?? ''));
    }
    if (driveName.isNotEmpty) {
      final lowerSite = siteName.toLowerCase();
      final hasDrive = (provider == 'quark' && lowerSite.contains('夸克')) ||
          (provider == 'uc' && lowerSite.contains('uc')) ||
          (provider == 'baidu' && lowerSite.contains('百度'));
      if (!hasDrive) {
        return '$siteName $driveName';
      }
    }
    return siteName;
  }

  Widget _buildEmbeddedHeaderRow(
    KineoPalette p, {
    required String displayTitle,
    required String sourceLabel,
    required bool isWide,
  }) {
    return Row(
      key: const ValueKey('player_embedded_header_row'),
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        InkWell(
          key: const ValueKey('player_page_back_btn'),
          borderRadius: BorderRadius.circular(20),
          onTap: () => Navigator.of(context).maybePop(),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: p.hairlineStrong),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 14,
                  color: p.textPrimary,
                ),
                const SizedBox(width: 5),
                Text(
                  '返回',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  displayTitle,
                  key: const ValueKey('player_header_title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: isWide ? 18 : 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (sourceLabel.isNotEmpty) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: isWide ? 240 : 150),
                  child: Container(
                    key: const ValueKey('player_header_source_badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: p.red.withValues(alpha: p.isDark ? 0.18 : 0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.red.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      sourceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.isDark ? Colors.white : p.red,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (_isShortDramaCandidate) ...[
          const SizedBox(width: 8),
          InkWell(
            key: const ValueKey('player_switch_short_drama_btn'),
            borderRadius: BorderRadius.circular(18),
            onTap: () => _setShortDramaMode(true),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: p.red.withValues(alpha: p.isDark ? 0.20 : 0.10),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: p.red.withValues(alpha: 0.45)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.stay_current_portrait_rounded,
                    size: 14,
                    color: p.red,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    isWide ? '竖屏短剧' : '竖屏',
                    style: TextStyle(
                      color: p.isDark ? Colors.white : p.red,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Compact MoonTV-Desktop style action & telemetry strip right below the
  /// embedded player container.
  Widget _buildEmbeddedUtilityBar(
    KineoPalette p, {
    required bool isWide,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: p.surface.withValues(alpha: p.isDark ? 0.90 : 0.96),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: p.hairline),
      ),
      child: Row(
        children: [
          Icon(
            _isProxyAccelerated
                ? Icons.bolt_rounded
                : Icons.play_circle_outline_rounded,
            size: 15,
            color: _isProxyAccelerated ? p.success : p.textSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ValueListenableBuilder<int>(
                    valueListenable: _telemetryNotifier,
                    builder: (_, _, _) {
                      final topLabel = _topTelemetryLabel;
                      final telemetry = topLabel.isNotEmpty
                          ? topLabel
                          : (_qualityLabel.isNotEmpty
                              ? '内嵌播放 · $_qualityLabel'
                              : '内嵌原生播放');
                      return Text(
                        telemetry,
                        style: TextStyle(
                          color: _isProxyAccelerated
                              ? p.success
                              : p.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      );
                    },
                  ),
                  if (_activeDoviEngine != ActiveDoviEngine.none) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: p.gold.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: p.gold.withValues(alpha: 0.4)),
                      ),
                      child: Text(
                        _doviPillLabel,
                        style: TextStyle(
                          color: p.gold,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (isWide) ...[
            _UtilityBarButton(
              key: const ValueKey('utility_screenshot_btn'),
              icon: Icons.camera_alt_outlined,
              label: '截图',
              onTap: () => unawaited(_captureScreenshot()),
            ),
            const SizedBox(width: 6),
            _UtilityBarButton(
              key: const ValueKey('utility_cast_btn'),
              icon: Icons.cast_rounded,
              label: _isCasting ? '投屏中' : '投屏',
              onTap: _showCastSheet,
            ),
            const SizedBox(width: 6),
            _UtilityBarButton(
              key: const ValueKey('utility_download_btn'),
              icon: Icons.download_rounded,
              label: '缓存',
              onTap: _showOfflineDownloadSheet,
            ),
            if (_isDesktop) ...[
              const SizedBox(width: 6),
              _UtilityBarButton(
                key: const ValueKey('utility_always_on_top_btn'),
                icon: _isAlwaysOnTop
                    ? Icons.push_pin_rounded
                    : Icons.push_pin_outlined,
                label: _isAlwaysOnTop ? '已置顶' : '置顶',
                onTap: () => unawaited(_toggleAlwaysOnTop()),
              ),
              const SizedBox(width: 6),
              _UtilityBarButton(
                key: const ValueKey('utility_mini_window_btn'),
                icon: Icons.picture_in_picture_rounded,
                label: '小窗',
                onTap: () => unawaited(_toggleDesktopMiniWindow()),
              ),
            ],
            const SizedBox(width: 6),
          ],
          _UtilityBarButton(
            icon: Icons.copy_rounded,
            label: isWide ? '复制链接' : '复制',
            onTap: () => unawaited(_copyCurrentStreamUrl()),
          ),
          if (_isDesktop) ...[
            const SizedBox(width: 6),
            _UtilityBarButton(
              icon: Icons.keyboard_rounded,
              label: '快捷键',
              onTap: _showShortcutsDialog,
            ),
          ],
          if (isWide) ...[
            const SizedBox(width: 6),
            _UtilityBarButton(
              key: const ValueKey('player_toggle_right_panel_btn'),
              icon: _isRightPanelCollapsed
                  ? Icons.chevron_left_rounded
                  : Icons.chevron_right_rounded,
              label: _isRightPanelCollapsed ? '显示' : '隐藏',
              onTap: () => setState(
                () => _isRightPanelCollapsed = !_isRightPanelCollapsed,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Self-contained 4K video stage (used both inside the embedded container and
  /// expanded full-bleed in theater/system/live fullscreen mode via GlobalKey).
  Widget _buildVideoStage() {
    return LayoutBuilder(
      builder: (ctx, box) {
        final stageW = box.maxWidth > 0 ? box.maxWidth : 640.0;
        final isCompactStage = stageW < 540;
        _lastStageCompact = isCompactStage;

        return ValueListenableBuilder<bool>(
          valueListenable: _osdVisibleNotifier,
          builder: (_, showOsd, child) {
            final hideCursor = _shouldHideMouseCursor(showOsd: showOsd);
            return MouseRegion(
              key: const ValueKey('player_video_stage_mouse_region'),
              cursor: hideCursor
                  ? SystemMouseCursors.none
                  : MouseCursor.defer,
              onHover: _onVideoStageHover,
              onExit: (_) => _lastHoverPosition = null,
              child: child,
            );
          },
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Native libmpv 4K Video surface or Apple AVPlayerLayer 1600-nit EDR view
                _buildVideoMediaLayer(),

                // High-performance 60fps Danmaku overlay (above video, below OSD/gestures)
                if (!widget.isLiveMode && _danmakuItems.isNotEmpty)
                  Positioned.fill(
                    child: ValueListenableBuilder<double?>(
                      valueListenable: _seekPreviewSecNotifier,
                      builder: (_, previewSec, _) => DanmakuCanvas(
                        items: _danmakuItems,
                        settings: _danmakuSettings,
                        positionSec: _position.inMilliseconds / 1000.0,
                        positionListenable: _danmakuPositionNotifier,
                        isPlaying: _isPlaying,
                        speed: _speed,
                        visible: _danmakuVisible,
                        seekPreviewSec: previewSec,
                        protectSubtitleBottom: _prefs.danmakuProtectSubtitle,
                        controller: _danmakuCanvasController,
                        onTapDanmaku: null,
                        episodeKey:
                            '${_activeVod?.vodKey}:$_routeIndex:$_episodeIndex:${_danmakuInfo?.episodeId}',
                      ),
                    ),
                  ),

                // Top-left brief Danmaku status toast pill
                if (!widget.isLiveMode &&
                    (_danmakuMatching || _danmakuToast.isNotEmpty))
                  Positioned(
                    top: _isImmersive ? 64 : 46,
                    left: 16,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xCC0A0B0E),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: KineoColors.hairline),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_danmakuMatching) ...[
                              const SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: KineoColors.red,
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Text(
                              _danmakuMatching ? '加载弹幕中...' : _danmakuToast,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // Full Tencent-Video-grade Gesture, Lock, Pinch-Zoom & Wheel Layer
                Positioned.fill(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _osdVisibleNotifier,
                    builder: (_, osdVis, _) => ValueListenableBuilder<double>(
                      valueListenable: _volumeNotifier,
                      builder: (_, vol, _) => PlayerGestureLayer(
                        isLocked: _isLocked,
                        isLiveMode: widget.isLiveMode,
                        allowTimelineGestures: _supportsTimelineSeek,
                        isDesktop: _isDesktop,
                        osdVisible: osdVis,
                        currentPosition: _position,
                        totalDuration: _duration,
                        currentBrightness: _screenBrightness,
                        currentVolume: vol,
                        maxVolume: _isNativeEdrActive
                            ? 100.0
                            : _prefs.volumeBoostMax,
                        longPressSpeed: _prefs.longPressSpeed,
                        currentZoom: _pinchZoomScale,
                        showLockButton: _isImmersive || _isLocked,
                        enableMouseWheelVolume: _isDesktop,
                        onInterceptTap: (localPos, globalPos) {
                          if (_isLocked ||
                              widget.isLiveMode ||
                              !_danmakuVisible ||
                              _danmakuItems.isEmpty) {
                            return false;
                          }
                          final hit = _danmakuCanvasController.hitTest(localPos);
                          if (hit == null) return false;
                          _handleTapDanmaku(hit, globalPos);
                          return true;
                        },
                        onTapToggleOsd: () {
                          _requestPlayerKeyboardFocus(forceFromEditable: true);
                          _toggleOsd();
                        },
                        onTogglePlayPause: () {
                          _requestPlayerKeyboardFocus(forceFromEditable: true);
                          final wasPlaying = _isPlaying;
                          unawaited(_togglePlayOrPause());
                          _showHudHint(wasPlaying ? '暂停' : '播放');
                        },
                        onToggleFullscreen: _toggleAnyFullscreen,
                        onSeekRelative: _seekRelative,
                        onHorizontalSeekStart: () {
                          _isDraggingSlider = true;
                          _osdTimer?.cancel();
                        },
                        onHorizontalSeekUpdate: (target) {
                          _seekPreviewSecNotifier.value =
                              target.inMilliseconds / 1000.0;
                        },
                        onHorizontalSeekEnd: (target) {
                          _isDraggingSlider = false;
                          _seekPreviewSecNotifier.value = null;
                          _handleManualSeekTo(target);
                          _pushLivePosition(
                            target,
                            forceOsd: true,
                            checkAutoSkip: false,
                          );
                          unawaited(_seekToPosition(target));
                          _scheduleOsdAutoHide();
                        },
                        onLongPressSpeedStart: (boostSpeed) {
                          _speedBeforeLongPress ??= _speed;
                          unawaited(_setPlaybackRate(boostSpeed));
                        },
                        onLongPressSpeedEnd: () {
                          final restore = _speedBeforeLongPress;
                          _speedBeforeLongPress = null;
                          if (restore != null) {
                            unawaited(_setPlaybackRate(restore));
                          }
                        },
                        onBrightnessChanged: _setScreenBrightness,
                        onVolumeChanged: (nextVol) {
                          if (nextVol > 0) _lastNonZeroVolume = nextVol;
                          unawaited(_setPlaybackVolume(nextVol));
                        },
                        onSwipeChannelDelta: _switchLiveChannelDelta,
                        onZoomChanged: (scale) {
                          setState(() => _pinchZoomScale = scale);
                        },
                        onToggleLock: _toggleScreenLock,
                        chapterLabelBuilder: _chapterLabelFor,
                      ),
                    ),
                  ),
                ),

                // Buffering / Resolving indicator
                if (_isResolving || (_isBuffering && _errorMessage.isEmpty))
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 14,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xCC0A0B0E),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: KineoColors.hairline),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: KineoColors.red,
                              ),
                            ),
                            const SizedBox(width: 12),
                            ValueListenableBuilder<int>(
                              valueListenable: _telemetryNotifier,
                              builder: (_, _, _) => Text(
                                _isResolving
                                    ? _resolvingHint
                                    : _bufferingStatusLabel,
                                style: const TextStyle(
                                  color: KineoColors.textPrimary,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // Center transient HUD hint (+10s, Volume, Speed, Pause)
                ValueListenableBuilder<String>(
                  valueListenable: _hudHintNotifier,
                  builder: (_, hint, _) {
                    if (hint.isEmpty) return const SizedBox.shrink();
                    return IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xD90A0B0E),
                            borderRadius: BorderRadius.circular(12),
                            border:
                                Border.all(color: KineoColors.hairlineStrong),
                          ),
                          child: Text(
                            hint,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),

                // Cinema OSD Overlay (kept underneath interactive floating cards
                // & error overlay so floating actions are never occluded)
                RepaintBoundary(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _osdVisibleNotifier,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _buildTopBar(isCompactStage),
                        _buildBottomBar(stageW),
                      ],
                    ),
                    builder: (_, showOsd, osdContent) {
                      final osdActive = showOsd &&
                          !_isLocked &&
                          !_isInPipMode &&
                          _errorMessage.isEmpty &&
                          !_showCellularWarning &&
                          !_showPlaybackCompletedOverlay;
                      return IgnorePointer(
                        ignoring: !osdActive,
                        child: ExcludeSemantics(
                          excluding: !osdActive,
                          child: ExcludeFocus(
                            excluding: !osdActive,
                            child: AnimatedOpacity(
                              opacity: osdActive ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 220),
                              child: osdContent,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),

                // Skip-Intro floating pill (shown inside intro window above OSD)
                if (!widget.isLiveMode &&
                    !_isLocked &&
                    !_isInPipMode &&
                    _errorMessage.isEmpty &&
                    !_showCellularWarning &&
                    !_showPlaybackCompletedOverlay &&
                    _skipConfig.hasIntro &&
                    !_skipIntroPillDismissed &&
                    _duration.inMilliseconds > 0 &&
                    _skipConfig.introMs < _duration.inMilliseconds - 5000)
                  Positioned(
                    left: 16,
                    bottom: _isImmersive ? 104 : 96,
                    child: ValueListenableBuilder<Duration>(
                      valueListenable: _osdPositionNotifier,
                      builder: (_, livePos, _) {
                        if (livePos.inMilliseconds >=
                            _skipConfig.introMs - 500) {
                          return const SizedBox.shrink();
                        }
                        final introTarget =
                            Duration(milliseconds: _skipConfig.introMs);
                        return SkipIntroFloatingButton(
                          targetPosition: introTarget,
                          onSkip: () {
                            _introSkippedThisEpisode = true;
                            _pushLivePosition(
                              introTarget,
                              forceOsd: true,
                              checkAutoSkip: false,
                            );
                            unawaited(_seekToPosition(introTarget));
                            _showHudHint(
                              '已跳过片头 (${formatPlaybackTime(_skipConfig.introMs)})',
                            );
                          },
                          onDismiss: () {
                            setState(() => _skipIntroPillDismissed = true);
                          },
                        );
                      },
                    ),
                  ),

                // Outro 5-second countdown card (Play Now / Cancel)
                if (_outroCountdownSec != null &&
                    !_isLocked &&
                    !_isInPipMode &&
                    _errorMessage.isEmpty &&
                    _hasNextEpisode)
                  Positioned(
                    right: 16,
                    bottom: _isImmersive ? 104 : 96,
                    child: OutroCountdownCard(
                      secondsRemaining: _outroCountdownSec!,
                      nextEpisodeLabel:
                          _currentSource?.episodes[_episodeIndex + 1].name ??
                              '',
                      onPlayNextNow: () {
                        _cancelOutroCountdown();
                        _playEpisode(_episodeIndex + 1, seekMs: 0);
                      },
                      onCancel: _cancelOutroCountdown,
                    ),
                  ),

                // Stats for Nerds HUD (polls libmpv 1/s ONLY while visible)
                if (_showStatsOverlay && !_isInPipMode)
                  Positioned(
                    top: _isImmersive ? 64 : 50,
                    left: 14,
                    right: 14,
                    child: StatsForNerdsOverlay(
                      stats: _techStats,
                      onClose: _toggleStatsOverlay,
                    ),
                  ),

                // Playback Completed Overlay (Replay / Next / Dismiss)
                if (_showPlaybackCompletedOverlay &&
                    _errorMessage.isEmpty &&
                    !_showCellularWarning)
                  Positioned.fill(
                    child: PlaybackCompletedOverlay(
                      title: TitleCleaner.cleanTitle(_activeVod?.title ?? ''),
                      episodeLabel: _currentEpisode?.name ?? '',
                      nextEpisodeLabel: _hasNextEpisode
                          ? (_currentSource?.episodes[_episodeIndex + 1].name ??
                              '')
                          : '',
                      onReplay: () {
                        setState(() => _showPlaybackCompletedOverlay = false);
                        _resetEpisodeSkipGuards();
                        _pushLivePosition(
                          Duration.zero,
                          forceOsd: true,
                          checkAutoSkip: false,
                        );
                        unawaited(_seekToPosition(Duration.zero));
                        if (_isNativeEdrActive) {
                          unawaited(
                            _nativeEdrChannel
                                .invokeMethod<void>('play')
                                .catchError((_) {}),
                          );
                        } else {
                          unawaited(_player?.play());
                        }
                      },
                      onPlayNext: _hasNextEpisode
                          ? () {
                              setState(
                                () => _showPlaybackCompletedOverlay = false,
                              );
                              _playEpisode(_episodeIndex + 1, seekMs: 0);
                            }
                          : null,
                      onClose: () {
                        setState(() => _showPlaybackCompletedOverlay = false);
                      },
                    ),
                  ),

                // Cellular Data Warning Overlay
                if (_showCellularWarning && _errorMessage.isEmpty)
                  Positioned.fill(
                    child: CellularWarningOverlay(
                      detailText: '当前正使用 4G/5G 移动流量播放高清视频',
                      onContinue: () {
                        setState(() {
                          _cellularWarningAcceptedThisSession = true;
                          _showCellularWarning = false;
                        });
                        if (!widget.debugDisableNativePlayer) {
                          unawaited(_loadCurrentMedia());
                        }
                      },
                      onDontRemindAgain: () {
                        _updatePlayerPreferences(
                          _prefs.copyWith(cellularWarningEnabled: false),
                        );
                        setState(() {
                          _cellularWarningAcceptedThisSession = true;
                          _showCellularWarning = false;
                        });
                        if (!widget.debugDisableNativePlayer) {
                          unawaited(_loadCurrentMedia());
                        }
                      },
                      onCancel: () {
                        setState(() => _showCellularWarning = false);
                      },
                    ),
                  ),

                // Error / Cloud Auth Required overlay (always topmost & interactive)
                if (_errorMessage.isNotEmpty)
                  Positioned.fill(
                    child: _buildErrorOverlay(
                      context,
                      compact: box.maxHeight > 0 && box.maxHeight < 280,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildErrorOverlay(BuildContext context, {required bool compact}) {
    final p = context.kineo;
    final btnPadding = compact
        ? const EdgeInsets.symmetric(horizontal: 11, vertical: 6)
        : const EdgeInsets.symmetric(horizontal: 14, vertical: 10);
    final btnMinSize = compact ? const Size(0, 32) : const Size(0, 38);

    final actionButtons = Wrap(
      spacing: compact ? 8 : 10,
      runSpacing: compact ? 6 : 8,
      alignment: WrapAlignment.center,
      children: [
        if (_needsCloudAuth && widget.onOpenCloudSettings != null)
          FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: btnPadding,
              minimumSize: btnMinSize,
              visualDensity: compact ? VisualDensity.compact : null,
            ),
            onPressed: () {
              Navigator.of(context).pop();
              widget.onOpenCloudSettings?.call();
            },
            icon: Icon(
              Icons.qr_code_scanner_rounded,
              size: compact ? 15 : 18,
            ),
            label: Text(
              compact ? '去绑定' : '前往设置绑定',
              style: TextStyle(fontSize: compact ? 12 : 13),
            ),
          ),
        OutlinedButton.icon(
          key: const ValueKey('player_error_retry_btn'),
          style: OutlinedButton.styleFrom(
            padding: btnPadding,
            minimumSize: btnMinSize,
            visualDensity: compact ? VisualDensity.compact : null,
          ),
          onPressed: () {
            if (!widget.isLiveMode && _currentEpisode == null) {
              if (_isShortDramaMode && _shortDramaSwitchSeq > 0) {
                unawaited(
                  _switchToShortDramaAt(
                    _shortDramaQueueIndex,
                    forceReload: true,
                  ),
                );
                return;
              }
              if (widget.vodLoader != null) {
                unawaited(_loadDeferredVodDetail());
                return;
              }
            }
            unawaited(_loadCurrentMedia());
          },
          icon: Icon(Icons.refresh_rounded, size: compact ? 15 : 18),
          label: Text('重试', style: TextStyle(fontSize: compact ? 12 : 13)),
        ),
        if (!widget.isLiveMode && !_isImmersive)
          OutlinedButton.icon(
            key: const ValueKey('player_error_switch_source_btn'),
            style: OutlinedButton.styleFrom(
              padding: btnPadding,
              minimumSize: btnMinSize,
              visualDensity: compact ? VisualDensity.compact : null,
            ),
            onPressed: () {
              if (_isShortDramaMode && MediaQuery.sizeOf(context).width < 840) {
                _showShortDramaPanelSheet(PlayerRightTab.sources);
                return;
              }
              setState(() {
                _isRightPanelCollapsed = false;
                _rightTab = PlayerRightTab.sources;
              });
            },
            icon: Icon(Icons.swap_horiz_rounded, size: compact ? 15 : 18),
            label: Text('换源', style: TextStyle(fontSize: compact ? 12 : 13)),
          ),
        if (_isShortDramaMode && _hasNextShortDrama)
          FilledButton.icon(
            key: const ValueKey('player_error_next_drama_btn'),
            style: FilledButton.styleFrom(
              padding: btnPadding,
              minimumSize: btnMinSize,
              visualDensity: compact ? VisualDensity.compact : null,
            ),
            onPressed: () =>
                unawaited(_switchToShortDramaAt(_shortDramaQueueIndex + 1)),
            icon: Icon(Icons.skip_next_rounded, size: compact ? 16 : 18),
            label: Text(
              '连刷下一部',
              style: TextStyle(fontSize: compact ? 12 : 13),
            ),
          ),
        if (_isImmersive)
          TextButton(
            style: TextButton.styleFrom(
              padding: btnPadding,
              minimumSize: btnMinSize,
              visualDensity: compact ? VisualDensity.compact : null,
            ),
            onPressed: () {
              if (!widget.isLiveMode) {
                _exitImmersiveMode();
              } else {
                Navigator.of(context).pop();
              }
            },
            child: Text('返回', style: TextStyle(fontSize: compact ? 12 : 13)),
          ),
      ],
    );

    final card = Container(
      key: const ValueKey('player_error_card'),
      constraints: BoxConstraints(maxWidth: compact ? 360 : 440),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 14 : 20,
        vertical: compact ? 12 : 20,
      ),
      decoration: BoxDecoration(
        color: p.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(compact ? 14 : 18),
        border: Border.all(color: p.hairlineStrong),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (compact)
            Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  _needsCloudAuth
                      ? Icons.cloud_off_rounded
                      : Icons.error_outline_rounded,
                  color: _needsCloudAuth ? p.gold : p.red,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _errorMessage,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            )
          else ...[
            Icon(
              _needsCloudAuth
                  ? Icons.cloud_off_rounded
                  : Icons.error_outline_rounded,
              color: _needsCloudAuth ? p.gold : p.red,
              size: 36,
            ),
            const SizedBox(height: 10),
            Text(
              _errorMessage,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 13.5,
                height: 1.5,
              ),
            ),
          ],
          SizedBox(height: compact ? 10 : 16),
          actionButtons,
        ],
      ),
    );

    return ColoredBox(
      color: const Color(0xCC0A0B0E),
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(compact ? 10 : 20),
          child: card,
        ),
      ),
    );
  }

  Widget _buildTopBar(bool isCompactStage) {
    final content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _isImmersive ? 16 : 12,
        vertical: _isImmersive ? 12 : 8,
      ),
      child: Row(
        children: [
          if (_isImmersive) ...[
            IconButton(
              onPressed: () {
                if (!widget.isLiveMode) {
                  _exitImmersiveMode();
                } else {
                  Navigator.of(context).maybePop();
                }
              },
              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
              color: Colors.white,
              tooltip: widget.isLiveMode ? '返回' : '退出全屏 (Esc)',
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: _isImmersive ? 15.5 : 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (widget.isLiveMode && _isLiveCatchupPlaying)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          '正在回看：$_liveCatchupProgramTitle',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: KineoColors.gold,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        key: const ValueKey('live_back_to_realtime_btn'),
                        onTap: () => unawaited(_loadCurrentLiveChannel()),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: KineoColors.red,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            '返回直播',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                else if (widget.isLiveMode &&
                    _liveEpgSchedule?.currentProgram != null)
                  Text(
                    '正在播出：${_liveEpgSchedule!.currentProgram!.title}'
                    ' (${_liveEpgSchedule!.currentProgram!.timeRangeLabel})'
                    '${_liveEpgSchedule!.nextProgram != null ? '  ·  下一节目：${_liveEpgSchedule!.nextProgram!.title}' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xCCFFFFFF),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
              ],
            ),
          ),
          if (_isMobile && _isImmersive) ...[
            MobileStatusBarPill(
              batteryInfoLoader: _bridge.getBatteryInfo,
              autoRefresh: !widget.debugDisableNativePlayer,
            ),
            const SizedBox(width: 8),
          ],
          ValueListenableBuilder<int>(
            valueListenable: _telemetryNotifier,
            builder: (_, _, _) {
              final topLabel = _topTelemetryLabel;
              if (topLabel.isEmpty ||
                  !(_isImmersive || _isBuffering || _isResolving)) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: _isBuffering
                        ? KineoColors.gold.withValues(alpha: 0.22)
                        : Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _isBuffering
                          ? KineoColors.gold.withValues(alpha: 0.5)
                          : KineoColors.hairline,
                    ),
                  ),
                  child: Text(
                    topLabel,
                    style: TextStyle(
                      color: _isBuffering
                          ? KineoColors.gold
                          : KineoColors.textPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              );
            },
          ),
          if (widget.isLiveMode)
            ValueListenableBuilder<int>(
              valueListenable: _liveMetricsNotifier,
              builder: (_, _, _) {
                final metricsLabel = PlayerPage.formatLiveStreamMetricsLabel(
                  width: _mpvVideoWidth,
                  height: _mpvVideoHeight,
                  fps: _mpvVideoFps,
                  compact: isCompactStage,
                );
                if (metricsLabel.isEmpty) {
                  return const SizedBox.shrink();
                }
                final isUhd = (_mpvVideoWidth ?? 0) >= 3840 ||
                    (_mpvVideoHeight ?? 0) >= 2160;
                final isFhd = !isUhd &&
                    ((_mpvVideoWidth ?? 0) >= 1920 ||
                        (_mpvVideoHeight ?? 0) >= 1080);
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Tooltip(
                    message: '点击查看详细统计信息 (I)',
                    child: InkWell(
                      key: const ValueKey('live_stream_metrics_badge'),
                      onTap: _toggleStatsOverlay,
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: isUhd
                              ? KineoColors.red.withValues(alpha: 0.85)
                              : (isFhd
                                  ? KineoColors.gold.withValues(alpha: 0.22)
                                  : Colors.white.withValues(alpha: 0.14)),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isUhd
                                ? KineoColors.red.withValues(alpha: 0.9)
                                : (isFhd
                                    ? KineoColors.gold.withValues(alpha: 0.55)
                                    : KineoColors.hairline),
                          ),
                        ),
                        child: Text(
                          metricsLabel,
                          style: TextStyle(
                            color: isUhd
                                ? Colors.white
                                : (isFhd ? KineoColors.gold : Colors.white),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          if (_qualityLabel.isNotEmpty)
            InkWell(
              onTap: _canSwitchQualityOrRoute
                  ? _showQualityAndRouteSheet
                  : null,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                decoration: BoxDecoration(
                  color: _qualityLabel.contains('4K')
                      ? KineoColors.red.withValues(alpha: 0.9)
                      : Colors.white.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _qualityLabel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_canSwitchQualityOrRoute) ...[
                      const SizedBox(width: 2),
                      const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 13,
                        color: Colors.white,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          if (!isCompactStage || _isImmersive) ...[
            const SizedBox(width: 4),
            IconButton(
              key: const ValueKey('osd_screenshot_btn'),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: const EdgeInsets.all(4),
              onPressed: () => unawaited(_captureScreenshot()),
              icon: const Icon(
                Icons.camera_alt_outlined,
                size: 18,
                color: Colors.white,
              ),
              tooltip: '截图 (S)',
            ),
            IconButton(
              key: const ValueKey('osd_cast_btn'),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: const EdgeInsets.all(4),
              onPressed: _showCastSheet,
              icon: Icon(
                Icons.cast_rounded,
                size: 18,
                color: _isCasting ? KineoColors.red : Colors.white,
              ),
              tooltip: '投屏',
            ),
            if (_isMobile || _isApple)
              IconButton(
                key: const ValueKey('osd_pip_btn'),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: const EdgeInsets.all(4),
                onPressed: () => unawaited(_enterSystemPip()),
                icon: const Icon(
                  Icons.picture_in_picture_alt_rounded,
                  size: 18,
                  color: Colors.white,
                ),
                tooltip: '画中画',
              ),
            if (_isDesktop && _isImmersive) ...[
              IconButton(
                key: const ValueKey('osd_always_on_top_btn'),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: const EdgeInsets.all(4),
                onPressed: () => unawaited(_toggleAlwaysOnTop()),
                icon: Icon(
                  _isAlwaysOnTop
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  size: 18,
                  color: _isAlwaysOnTop ? KineoColors.red : Colors.white,
                ),
                tooltip: _isAlwaysOnTop ? '取消置顶 (T)' : '窗口置顶 (T)',
              ),
              IconButton(
                key: const ValueKey('osd_mini_window_btn'),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: const EdgeInsets.all(4),
                onPressed: () => unawaited(_toggleDesktopMiniWindow()),
                icon: Icon(
                  Icons.picture_in_picture_rounded,
                  size: 18,
                  color: _isDesktopMiniWindow ? KineoColors.red : Colors.white,
                ),
                tooltip: _isDesktopMiniWindow ? '退出小窗' : '迷你小窗',
              ),
            ],
          ],
        ],
      ),
    );

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xD90A0B0E), Color(0x000A0B0E)],
        ),
      ),
      child: _isImmersive ? SafeArea(bottom: false, child: content) : content,
    );
  }

  Widget _buildBottomBar(double stageW) {
    final isCompactStage = stageW < 540;
    final iconConstraints = isCompactStage
        ? const BoxConstraints(minWidth: 34, minHeight: 34)
        : null;
    final iconPad = isCompactStage ? const EdgeInsets.all(4) : null;
    final compactIconStyle = isCompactStage
        ? IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;

    final inner = Padding(
      padding: EdgeInsets.fromLTRB(
        _isImmersive ? 16 : (isCompactStage ? 8 : 12),
        isCompactStage ? 8 : 16,
        _isImmersive ? 16 : (isCompactStage ? 8 : 12),
        _isImmersive ? 12 : (isCompactStage ? 6 : 8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_supportsTimelineSeek)
            PlayerProgressBar(
              duration: _duration,
              positionListenable: _osdPositionNotifier,
              bufferedListenable: _bufferedPositionNotifier,
              skipConfig:
                  widget.isLiveMode ? SkipIntroOutroConfig.empty : _skipConfig,
              chapters: widget.isLiveMode ? const [] : _chapters,
              abLoopStart: (!widget.isLiveMode && _abLoopStartMs != null)
                  ? Duration(milliseconds: _abLoopStartMs!)
                  : null,
              abLoopEnd: (!widget.isLiveMode && _abLoopEndMs != null)
                  ? Duration(milliseconds: _abLoopEndMs!)
                  : null,
              heatmapData: (!widget.isLiveMode && _danmakuSettings.heatmapEnabled)
                  ? _danmakuHeatmap
                  : null,
              showHeatmap:
                  !widget.isLiveMode && _danmakuSettings.heatmapEnabled,
              compact: isCompactStage,
              onSeekStart: (target) {
                _isDraggingSlider = true;
                _osdTimer?.cancel();
                _osdPositionNotifier.value = target;
                _seekPreviewSecNotifier.value =
                    target.inMilliseconds / 1000.0;
              },
              onSeekUpdate: (target) {
                _osdPositionNotifier.value = target;
                _seekPreviewSecNotifier.value =
                    target.inMilliseconds / 1000.0;
              },
              onSeekEnd: (target) {
                _isDraggingSlider = false;
                _seekPreviewSecNotifier.value = null;
                _handleManualSeekTo(target);
                _pushLivePosition(
                  target,
                  forceOsd: true,
                  checkAutoSkip: false,
                );
                unawaited(_seekToPosition(target));
                _scheduleOsdAutoHide();
              },
            ),
          if (!isCompactStage) const SizedBox(height: 2),
          Row(
            children: [
              // Left transport controls: Prev | -10s | Play/Pause | +10s | Next
              if (!isCompactStage && !widget.isLiveMode && _hasPrevEpisode)
                IconButton(
                  key: const ValueKey('osd_prev_episode_btn'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _playEpisode(_episodeIndex - 1),
                  icon: const Icon(
                    Icons.skip_previous_rounded,
                    size: 22,
                    color: Colors.white,
                  ),
                  tooltip: '上一集 (P)',
                ),
              if (_supportsTimelineSeek)
                IconButton(
                  key: const ValueKey('osd_rewind_10_btn'),
                  style: compactIconStyle,
                  padding: iconPad,
                  constraints: iconConstraints,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _seekRelative(-10),
                  icon: Icon(
                    Icons.replay_10_rounded,
                    size: isCompactStage ? 20 : 22,
                    color: Colors.white,
                  ),
                  tooltip: '后退 10 秒 (←)',
                ),
              IconButton(
                key: const ValueKey('osd_play_pause_btn'),
                style: compactIconStyle,
                padding: iconPad,
                constraints: iconConstraints,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  _requestPlayerKeyboardFocus(forceFromEditable: true);
                  unawaited(_togglePlayOrPause());
                  _wakeOsd();
                },
                icon: Icon(
                  _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: isCompactStage ? 23 : 26,
                  color: Colors.white,
                ),
                tooltip: _isPlaying ? '暂停 (Space)' : '播放 (Space)',
              ),
              if (_supportsTimelineSeek)
                IconButton(
                  key: const ValueKey('osd_forward_10_btn'),
                  style: compactIconStyle,
                  padding: iconPad,
                  constraints: iconConstraints,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _seekRelative(10),
                  icon: Icon(
                    Icons.forward_10_rounded,
                    size: isCompactStage ? 20 : 22,
                    color: Colors.white,
                  ),
                  tooltip: '前进 10 秒 (→)',
                ),
              if (!widget.isLiveMode && _hasNextEpisode)
                IconButton(
                  key: const ValueKey('osd_next_episode_btn'),
                  style: compactIconStyle,
                  padding: iconPad,
                  constraints: iconConstraints,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _playEpisode(_episodeIndex + 1),
                  icon: Icon(
                    Icons.skip_next_rounded,
                    size: isCompactStage ? 20 : 22,
                    color: Colors.white,
                  ),
                  tooltip: '下一集 (N)',
                ),
              if (_isDesktop && !isCompactStage)
                ValueListenableBuilder<double>(
                  valueListenable: _volumeNotifier,
                  builder: (_, vol, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: _toggleMute,
                        icon: Icon(
                          vol <= 0.5
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          size: 20,
                          color: KineoColors.textPrimary,
                        ),
                        tooltip: '静音 (M)',
                      ),
                      SizedBox(
                        width: 78,
                        child: Slider(
                          value: vol.clamp(
                            0.0,
                            _isNativeEdrActive
                                ? 100.0
                                : _prefs.volumeBoostMax.clamp(100.0, 300.0),
                          ),
                          max: _isNativeEdrActive
                              ? 100.0
                              : _prefs.volumeBoostMax.clamp(100.0, 300.0),
                          onChanged: (v) {
                            if (v > 0) _lastNonZeroVolume = v;
                            unawaited(_setPlaybackVolume(v));
                            _wakeOsd();
                          },
                        ),
                      ),
                    ],
                  ),
                ),

              // Right decluttered controls: Danmaku switch & settings icons,
              // speed, and 更多 (audio/subtitles & skip intro/outro live in 更多;
              // quality switcher lives in top-right badge).
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!widget.isLiveMode) ...[
                          _DanmakuOsdIconButton.toggle(
                            key: const ValueKey('osd_danmaku_toggle_btn'),
                            compact: isCompactStage,
                            enabled: _danmakuInfo != null && _danmakuVisible,
                            loading: _danmakuMatching,
                            tooltip: _danmakuMatching
                                ? '正在加载弹幕...'
                                : (_danmakuInfo == null
                                    ? '加载弹幕 (D)'
                                    : (_danmakuVisible
                                        ? '关闭弹幕 (D)'
                                        : '开启弹幕 (D)')),
                            onTap: _handleDanmakuQuickToggle,
                          ),
                          SizedBox(width: isCompactStage ? 2 : 4),
                          _DanmakuOsdIconButton.settings(
                            key: const ValueKey('osd_danmaku_settings_btn'),
                            compact: isCompactStage,
                            tooltip: '弹幕设置',
                            onTap: _showDanmakuStyleSheet,
                          ),
                          SizedBox(width: isCompactStage ? 5 : 8),
                          _OsdPillButton(
                            key: const ValueKey('osd_speed_btn'),
                            compact: isCompactStage,
                            label: _speed == 1.0 ? '倍速' : '${_speed}x',
                            highlighted: (_speed - 1.0).abs() > 0.01,
                            onTap: _showSpeedSheet,
                          ),
                          SizedBox(width: isCompactStage ? 5 : 6),
                          _OsdPillButton(
                            key: const ValueKey('osd_more_btn'),
                            compact: isCompactStage,
                            label: '更多',
                            onTap: _showMoreSettingsSheet,
                          ),
                          if (_isImmersive) ...[
                            SizedBox(width: isCompactStage ? 5 : 6),
                            _OsdPillButton(
                              compact: isCompactStage,
                              label: '选集',
                              onTap: _showEpisodeOrChannelDrawer,
                            ),
                          ],
                        ] else ...[
                          if (_isLiveCatchupPlaying) ...[
                            _OsdPillButton(
                              key: const ValueKey('osd_speed_btn'),
                              compact: isCompactStage,
                              label: _speed == 1.0 ? '倍速' : '${_speed}x',
                              highlighted: (_speed - 1.0).abs() > 0.01,
                              onTap: _showSpeedSheet,
                            ),
                            SizedBox(width: isCompactStage ? 5 : 6),
                          ],
                          _OsdPillButton(
                            compact: isCompactStage,
                            label: _aspectLabel,
                            onTap: _cycleAspectRatio,
                          ),
                          SizedBox(width: isCompactStage ? 5 : 6),
                          _OsdPillButton(
                            key: const ValueKey('osd_more_btn'),
                            compact: isCompactStage,
                            label: '更多',
                            onTap: _showMoreSettingsSheet,
                          ),
                          SizedBox(width: isCompactStage ? 5 : 6),
                          _OsdPillButton(
                            compact: isCompactStage,
                            label: isCompactStage ? '频道' : '切台/换线',
                            onTap: _showEpisodeOrChannelDrawer,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),

              // Far-right pinned fullscreen buttons (always reachable, never scrolled off)
              if (!widget.isLiveMode && !_isMobile && !isCompactStage) ...[
                const SizedBox(width: 4),
                IconButton(
                  key: const ValueKey('osd_theater_fullscreen_btn'),
                  visualDensity: VisualDensity.compact,
                  onPressed: _toggleTheaterFullscreen,
                  icon: Icon(
                    _isTheaterFullscreen
                        ? Icons.close_fullscreen_rounded
                        : Icons.fit_screen_rounded,
                    color: _isTheaterFullscreen
                        ? KineoColors.red
                        : Colors.white,
                    size: 20,
                  ),
                  tooltip:
                      _isTheaterFullscreen ? '退出影院全屏 (W)' : '影院全屏 (W)',
                ),
              ],
              if (_isDesktop || !widget.isLiveMode) ...[
                const SizedBox(width: 4),
                IconButton(
                  key: const ValueKey('osd_fullscreen_btn'),
                  style: compactIconStyle,
                  padding: iconPad,
                  constraints: iconConstraints,
                  visualDensity: VisualDensity.compact,
                  onPressed: _toggleAnyFullscreen,
                  icon: Icon(
                    (_isDesktopFullscreen || _isMobileFullscreen)
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    color: Colors.white,
                    size: isCompactStage ? 20 : 22,
                  ),
                  tooltip:
                      (_isDesktopFullscreen || _isMobileFullscreen)
                          ? '退出全屏 (F)'
                          : '全屏 (F)',
                ),
              ],
            ],
          ),
        ],
      ),
    );

    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        activeTrackColor: KineoColors.red,
        inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
        thumbColor: KineoColors.red,
        overlayColor: KineoColors.red.withValues(alpha: 0.24),
      ),
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Color(0xE60A0B0E), Color(0x990A0B0E), Color(0x000A0B0E)],
          ),
        ),
        child: _isImmersive ? SafeArea(top: false, child: inner) : inner,
      ),
    );
  }

  Widget _buildNativeAppleEdrSurface() {
    final Widget platformView;
    if (!kIsWeb && Platform.isIOS) {
      platformView = const IgnorePointer(
        child: UiKitView(viewType: _nativeEdrViewType),
      );
    } else if (!kIsWeb && Platform.isMacOS) {
      platformView = const IgnorePointer(
        child: AppKitView(viewType: _nativeEdrViewType),
      );
    } else {
      platformView = const SizedBox.shrink();
    }

    final ratio = _videoAspectRatio;
    if (ratio != null) {
      return AspectRatio(
        aspectRatio: ratio,
        child: platformView,
      );
    }
    return SizedBox.expand(child: platformView);
  }

  String _formatAudioTrackLabel(AudioTrack track) {
    final parts = <String>[
      if ((track.title ?? '').trim().isNotEmpty) track.title!.trim(),
      if ((track.language ?? '').trim().isNotEmpty) track.language!.trim(),
    ];
    return parts.isNotEmpty ? parts.join(' · ') : '音轨 ${track.id}';
  }

  String _formatSubtitleTrackLabel(SubtitleTrack track) {
    final parts = <String>[
      if ((track.title ?? '').trim().isNotEmpty) track.title!.trim(),
      if ((track.language ?? '').trim().isNotEmpty) track.language!.trim(),
    ];
    return parts.isNotEmpty ? parts.join(' · ') : '字幕 ${track.id}';
  }
}

class _MoreSectionLabel extends StatelessWidget {
  const _MoreSectionLabel({
    required this.title,
    required this.palette,
  });

  final String title;
  final KineoPalette palette;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: TextStyle(
        color: palette.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _MoreCardGroup extends StatelessWidget {
  const _MoreCardGroup({
    required this.palette,
    required this.children,
  });

  final KineoPalette palette;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: palette.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.hairline),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 12,
                endIndent: 12,
                color: palette.hairline,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _MoreSwitchRow extends StatelessWidget {
  const _MoreSwitchRow({
    required this.switchKey,
    required this.icon,
    required this.title,
    required this.value,
    required this.palette,
    required this.onChanged,
    this.iconColor,
  });

  final Key switchKey;
  final IconData icon;
  final Color? iconColor;
  final String title;
  final bool value;
  final KineoPalette palette;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Icon(
            icon,
            size: 18,
            color: iconColor ?? palette.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Transform.scale(
            scale: 0.82,
            alignment: Alignment.centerRight,
            child: Switch(
              key: switchKey,
              value: value,
              activeTrackColor: palette.red,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _MoreActionRow extends StatelessWidget {
  const _MoreActionRow({
    super.key,
    required this.icon,
    required this.title,
    required this.palette,
    required this.onTap,
    this.iconColor,
    this.trailingLabel,
  });

  final IconData icon;
  final String title;
  final Color? iconColor;
  final String? trailingLabel;
  final KineoPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: iconColor ?? palette.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (trailingLabel != null && trailingLabel!.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: palette.hairlineStrong),
                ),
                child: Text(
                  trailingLabel!,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: palette.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}

class _OsdPillButton extends StatelessWidget {
  const _OsdPillButton({
    super.key,
    required this.label,
    required this.onTap,
    this.highlighted = false,
    this.compact = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool highlighted;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 7.5 : 9,
          vertical: compact ? 4 : 5,
        ),
        decoration: BoxDecoration(
          color: highlighted
              ? KineoColors.red.withValues(alpha: 0.80)
              : Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: highlighted ? KineoColors.red : KineoColors.hairline,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: Colors.white,
            fontSize: compact ? 11 : 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

enum _DanmakuOsdIconKind { toggle, settings }

/// Bilibili-style crisp vector `弹` + switch / `弹` + gear OSD icon button.
class _DanmakuOsdIconButton extends StatelessWidget {
  const _DanmakuOsdIconButton.toggle({
    super.key,
    required this.enabled,
    required this.onTap,
    required this.tooltip,
    this.loading = false,
    this.compact = false,
  }) : kind = _DanmakuOsdIconKind.toggle;

  const _DanmakuOsdIconButton.settings({
    super.key,
    required this.onTap,
    required this.tooltip,
    this.compact = false,
  })  : kind = _DanmakuOsdIconKind.settings,
        enabled = true,
        loading = false;

  final _DanmakuOsdIconKind kind;
  final bool enabled;
  final bool loading;
  final bool compact;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final boxSize = compact ? 30.0 : 34.0;
    final iconSize = compact ? 21.0 : 24.0;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: boxSize,
          height: boxSize,
          child: Center(
            child: CustomPaint(
              size: Size.square(iconSize),
              painter: _DanmakuIconPainter(
                kind: kind,
                enabled: enabled,
                loading: loading,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DanmakuIconPainter extends CustomPainter {
  const _DanmakuIconPainter({
    required this.kind,
    required this.enabled,
    required this.loading,
  });

  final _DanmakuOsdIconKind kind;
  final bool enabled;
  final bool loading;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    canvas.save();
    canvas.scale(s, s);

    final glyphColor = kind == _DanmakuOsdIconKind.toggle
        ? (enabled
            ? Colors.white
            : Colors.white.withValues(alpha: loading ? 0.65 : 0.86))
        : Colors.white.withValues(alpha: 0.92);

    final stroke = Paint()
      ..color = glyphColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.75
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    // Left radical 「弓」
    final gongTop = Path()
      ..moveTo(3.4, 5.4)
      ..lineTo(8.7, 5.4)
      ..lineTo(8.7, 9.6)
      ..lineTo(4.0, 9.6);
    canvas.drawPath(gongTop, stroke);

    final gongBottom = Path()
      ..moveTo(4.2, 9.6)
      ..lineTo(3.4, 13.7)
      ..lineTo(8.7, 13.7)
      ..quadraticBezierTo(8.7, 18.8, 6.1, 19.6)
      ..lineTo(4.7, 19.0);
    canvas.drawPath(gongBottom, stroke);

    // Right radical 「单」 with bottom-right quadrant cleared for badge
    canvas.drawLine(const Offset(12.8, 3.3), const Offset(14.0, 5.2), stroke);
    canvas.drawLine(const Offset(18.6, 3.1), const Offset(17.4, 5.2), stroke);

    canvas.drawRRect(
      RRect.fromLTRBR(11.6, 6.2, 19.6, 12.3, const Radius.circular(1.3)),
      stroke,
    );
    canvas.drawLine(const Offset(11.6, 9.25), const Offset(19.6, 9.25), stroke);
    canvas.drawLine(const Offset(15.6, 6.2), const Offset(15.6, 13.0), stroke);
    // Shortened horizontal bar to the left of the bottom-right badge
    canvas.drawLine(const Offset(10.6, 15.0), const Offset(12.5, 15.0), stroke);

    if (kind == _DanmakuOsdIconKind.toggle) {
      // Bottom-right toggle pill switch
      final trackRect = RRect.fromLTRBR(
        13.3,
        14.7,
        22.9,
        20.5,
        const Radius.circular(2.9),
      );
      final trackPaint = Paint()
        ..color = enabled
            ? KineoColors.red
            : Colors.white.withValues(alpha: 0.36)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.drawRRect(trackRect, trackPaint);

      final knobPaint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final knobX = enabled ? 20.0 : 16.2;
      canvas.drawCircle(Offset(knobX, 17.6), 2.0, knobPaint);
    } else {
      // Bottom-right settings cog / ring with transparent center hole
      const center = Offset(18.1, 17.6);
      final gearPath = Path();
      const teeth = 8;
      const steps = teeth * 4;
      for (var i = 0; i <= steps; i++) {
        final angle = (i / steps) * math.pi * 2;
        final wave = math.cos(angle * teeth);
        final r = 3.15 + 0.48 * wave;
        final x = center.dx + math.cos(angle) * r;
        final y = center.dy + math.sin(angle) * r;
        if (i == 0) {
          gearPath.moveTo(x, y);
        } else {
          gearPath.lineTo(x, y);
        }
      }
      gearPath.close();

      final holePath = Path()
        ..addOval(Rect.fromCircle(center: center, radius: 1.32));
      final combined = Path.combine(
        PathOperation.difference,
        gearPath,
        holePath,
      );
      final gearPaint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.drawPath(combined, gearPaint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DanmakuIconPainter oldDelegate) {
    return oldDelegate.kind != kind ||
        oldDelegate.enabled != enabled ||
        oldDelegate.loading != loading;
  }
}

class _UtilityBarButton extends StatelessWidget {
  const _UtilityBarButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: p.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: p.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13.5,
              color: p.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Quick in-place source selector modal opened when clicking a card in
/// [PlayerSmartRecommendations] so users can seamlessly play a recommended
/// movie or show without losing their place unless they choose a source.
class _RecommendationSourceSheet extends StatefulWidget {
  const _RecommendationSourceSheet({
    required this.sourceManager,
    required this.recommendation,
    required this.onPlayVod,
    this.onOpenFullSearch,
    this.onOpenCloudSettings,
  });

  final SourceManager sourceManager;
  final SmartRecommendationItem recommendation;
  final ValueChanged<VodItem> onPlayVod;
  final VoidCallback? onOpenFullSearch;
  final VoidCallback? onOpenCloudSettings;

  @override
  State<_RecommendationSourceSheet> createState() =>
      _RecommendationSourceSheetState();
}

class _RecommendationSourceSheetState
    extends State<_RecommendationSourceSheet> {
  int _tab = 0; // 0 = 站源聚合, 1 = PanSou 网盘
  StreamSubscription<SearchChunk>? _sub;
  bool _searching = false;
  List<({VodItem item, bool isPan})> _results = const [];
  String? _loadingKey;

  @override
  void initState() {
    super.initState();
    _startSearch();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _startSearch() {
    final kw = widget.recommendation.title.trim();
    if (kw.isEmpty || widget.sourceManager.sites.isEmpty) return;
    _sub?.cancel();
    final targetNorm = TitleCleaner.normalizeKey(kw);
    final seen = <String>{};
    final collected = <({VodItem item, bool isPan})>[];
    setState(() {
      _searching = true;
      _results = const [];
    });

    _sub = widget.sourceManager.aggregateSearch(kw).listen(
      (chunk) {
        if (!mounted) return;
        if (chunk.completed) {
          setState(() => _searching = false);
          return;
        }
        var changed = false;
        for (final it in chunk.items) {
          if (!seen.add(it.vodKey)) continue;
          collected.add((item: it, isPan: chunk.isPanSite));
          changed = true;
        }
        if (changed) {
          collected.sort((a, b) {
            final ae = TitleCleaner.normalizeKey(
                        TitleCleaner.cleanTitle(a.item.title)) ==
                    targetNorm
                ? 1
                : 0;
            final be = TitleCleaner.normalizeKey(
                        TitleCleaner.cleanTitle(b.item.title)) ==
                    targetNorm
                ? 1
                : 0;
            return be - ae;
          });
          setState(() => _results = List.of(collected));
        }
      },
      onError: (_) {
        if (mounted) setState(() => _searching = false);
      },
      onDone: () {
        if (mounted) setState(() => _searching = false);
      },
    );
  }

  Future<void> _selectCandidate(VodItem item) async {
    if (_loadingKey != null) return;
    setState(() => _loadingKey = item.vodKey);
    try {
      final detailed = item.playSources.isNotEmpty
          ? item
          : await widget.sourceManager.loadDetail(item, expandPanShares: true);
      if (!mounted) return;
      if (detailed.playSources.isEmpty) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('「${item.siteName}」暂无可播放线路')),
        );
        return;
      }
      widget.onPlayVod(detailed);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('加载片源失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final rec = widget.recommendation;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      maxChildSize: 0.88,
      builder: (_, scrollCtrl) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '播放推荐：${rec.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (rec.year.isNotEmpty) rec.year,
                          if (rec.rating > 0.05) '★ ${rec.rating.toStringAsFixed(1)}',
                          rec.source == 'tmdb' ? 'TMDB 推荐' : '豆瓣推荐',
                        ].join(' · '),
                        style: TextStyle(color: p.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                if (widget.onOpenFullSearch != null)
                  TextButton.icon(
                    onPressed: widget.onOpenFullSearch,
                    icon: const Icon(Icons.search_rounded, size: 16),
                    label: const Text('搜索页查看'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                ChoiceChip(
                  label: Text(
                    _results.isNotEmpty ? '站源 (${_results.length})' : '站源聚合',
                  ),
                  selected: _tab == 0,
                  selectedColor: p.red,
                  backgroundColor: p.surfaceElevated,
                  labelStyle: TextStyle(
                    color: _tab == 0 ? Colors.white : p.textPrimary,
                    fontSize: 12.5,
                  ),
                  onSelected: (_) => setState(() => _tab = 0),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('PanSou 网盘'),
                  selected: _tab == 1,
                  selectedColor: p.red,
                  backgroundColor: p.surfaceElevated,
                  labelStyle: TextStyle(
                    color: _tab == 1 ? Colors.white : p.textPrimary,
                    fontSize: 12.5,
                  ),
                  onSelected: (_) => setState(() => _tab = 1),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _tab == 1
                  ? SingleChildScrollView(
                      controller: scrollCtrl,
                      child: PansouPanel(
                        sourceManager: widget.sourceManager,
                        keyword: rec.title,
                        autoSearch: true,
                        compact: true,
                        posterUrl: rec.posterUrl,
                        year: rec.year,
                        onPlayVod: widget.onPlayVod,
                        onOpenSettings: widget.onOpenCloudSettings,
                        onOpenCloudSettings: widget.onOpenCloudSettings,
                      ),
                    )
                  : _buildSiteResultsList(p, scrollCtrl),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSiteResultsList(KineoPalette p, ScrollController scrollCtrl) {
    if (widget.sourceManager.sites.isEmpty) {
      return Center(
        child: Text(
          '尚未导入播放站源，可切换至「PanSou 网盘」或前往设置导入订阅。',
          textAlign: TextAlign.center,
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
      );
    }
    if (_searching && _results.isEmpty) {
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.2, color: p.red),
            ),
            const SizedBox(width: 10),
            Text(
              '正在全站聚搜「${widget.recommendation.title}」...',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
          ],
        ),
      );
    }
    if (_results.isEmpty) {
      return Center(
        child: Text(
          '暂未在已启用站源中搜索到该片源，可切换「PanSou 网盘」试试',
          textAlign: TextAlign.center,
          style: TextStyle(color: p.textMuted, fontSize: 13),
        ),
      );
    }

    return ListView.separated(
      controller: scrollCtrl,
      addAutomaticKeepAlives: false,
      itemCount: _results.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final entry = _results[idx];
        final item = entry.item;
        final busy = _loadingKey == item.vodKey;
        final remark = TitleCleaner.cleanRemarks(item.remarks);

        return ListTile(
          dense: true,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: p.hairline),
          ),
          tileColor: p.surfaceElevated,
          title: Row(
            children: [
              Flexible(
                child: Text(
                  TitleCleaner.cleanTitle(item.title),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: entry.isPan
                      ? p.gold.withValues(alpha: 0.16)
                      : p.success.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  entry.isPan ? '网盘' : '直连',
                  style: TextStyle(
                    color: entry.isPan ? p.gold : p.success,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          subtitle: Text(
            remark.isNotEmpty ? '${item.siteName} · $remark' : item.siteName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textSecondary, fontSize: 12),
          ),
          trailing: busy
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: p.red,
                  ),
                )
              : Icon(Icons.play_arrow_rounded, color: p.red),
          onTap: busy ? null : () => _selectCandidate(item),
        );
      },
    );
  }
}

/// Concise bottom sheet for switching video quality variants and playback routes.
class PlayerQualityRouteSheet extends StatelessWidget {
  const PlayerQualityRouteSheet({
    super.key,
    required this.variants,
    required this.selectedVariantIndex,
    required this.routes,
    required this.selectedRouteIndex,
    required this.onSelectVariant,
    required this.onSelectRoute,
  });

  final List<StreamVariant> variants;
  final int selectedVariantIndex;
  final List<PlaySource> routes;
  final int selectedRouteIndex;
  final ValueChanged<int> onSelectVariant;
  final ValueChanged<int> onSelectRoute;

  @override
  Widget build(BuildContext context) {
    final sp = context.kineo;
    final hasQualities = variants.length > 1;
    final hasRoutes = routes.length > 1;
    final sheetTitle = (hasQualities && hasRoutes)
        ? '清晰度与线路切换'
        : (hasQualities ? '清晰度切换' : '线路切换');

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                sheetTitle,
                style: TextStyle(
                  color: sp.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (hasQualities) ...[
                if (hasRoutes) ...[
                  const SizedBox(height: 14),
                  Text(
                    '清晰度',
                    style: TextStyle(
                      color: sp.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                ] else
                  const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < variants.length; i++)
                      ChoiceChip(
                        label: Text(
                          PlayerPage.formatQualityLabel(variants[i].label),
                        ),
                        selected: i == selectedVariantIndex,
                        selectedColor: sp.red,
                        backgroundColor: sp.surfaceElevated,
                        labelStyle: TextStyle(
                          color: i == selectedVariantIndex
                              ? Colors.white
                              : sp.textPrimary,
                          fontSize: 12.5,
                          fontWeight: i == selectedVariantIndex
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                        onSelected: (_) => onSelectVariant(i),
                      ),
                  ],
                ),
              ],
              if (hasRoutes) ...[
                if (hasQualities) ...[
                  const SizedBox(height: 18),
                  Text(
                    '播放线路',
                    style: TextStyle(
                      color: sp.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                ] else
                  const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < routes.length; i++)
                      ChoiceChip(
                        label: Text(routes[i].name),
                        selected: i == selectedRouteIndex,
                        selectedColor: sp.red,
                        backgroundColor: sp.surfaceElevated,
                        labelStyle: TextStyle(
                          color: i == selectedRouteIndex
                              ? Colors.white
                              : sp.textPrimary,
                          fontSize: 12.5,
                        ),
                        onSelected: (_) => onSelectRoute(i),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
