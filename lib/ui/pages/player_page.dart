import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/cloud/local_stream_proxy.dart';
import '../../core/cloud/pan_resolver.dart';
import '../../core/danmaku/danmaku_models.dart';
import '../../core/history/play_record_matcher.dart';
import '../../core/metadata/media_meta_service.dart';
import '../../core/models/live_models.dart';
import '../../core/models/media_meta.dart';
import '../../core/models/playback_models.dart' as kineo_models
    show EpisodeProgressEntry, SubtitleTrack;
import '../../core/models/playback_models.dart' hide SubtitleTrack;
import '../../core/models/vod_item.dart';
import '../../core/player/dovi_p5_shader.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/poster_url_sanitizer.dart';
import '../../core/utils/title_cleaner.dart';
import '../shell/kineo_shell.dart';
import '../theme/kineo_theme.dart';
import '../widgets/danmaku_canvas.dart';
import '../widgets/danmaku_heatmap.dart';
import '../widgets/danmaku_panel.dart';
import '../widgets/pansou_panel.dart';
import '../widgets/player_comments_section.dart';
import '../widgets/player_media_showcase.dart';
import '../widgets/player_recommendations_section.dart';
import '../widgets/player_right_panel.dart';
import 'detail_page.dart';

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
    this.onOpenCloudSettings,
    this.onSearchTitle,
    this.debugDisableNativePlayer = false,
  })  : liveGroups = const [],
        initialLiveGroupIndex = 0,
        initialLiveChannelIndex = 0,
        initialLiveLineIndex = 0,
        liveEpgUrl = '';

  const PlayerPage.live({
    super.key,
    required this.sourceManager,
    required this.liveGroups,
    this.initialLiveGroupIndex = 0,
    this.initialLiveChannelIndex = 0,
    this.initialLiveLineIndex = 0,
    this.liveEpgUrl = '',
    this.debugDisableNativePlayer = false,
  })  : vod = null,
        initialRouteIndex = 0,
        initialEpisodeIndex = 0,
        initialPositionMs = 0,
        initialMeta = null,
        onOpenCloudSettings = null,
        onSearchTitle = null;

  final SourceManager sourceManager;
  final VodItem? vod;
  final int initialRouteIndex;
  final int initialEpisodeIndex;
  final int initialPositionMs;
  final MediaMeta? initialMeta;
  final VoidCallback? onOpenCloudSettings;
  final ValueChanged<String>? onSearchTitle;
  final bool debugDisableNativePlayer;

  final List<LiveGroup> liveGroups;
  final int initialLiveGroupIndex;
  final int initialLiveChannelIndex;
  final int initialLiveLineIndex;
  final String liveEpgUrl;

  bool get isLiveMode => vod == null;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  static const List<double> _speedOptions = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
  static const List<({String id, String label})> _aspectOptions = [
    (id: 'fit', label: '适应'),
    (id: 'cover', label: '铺满'),
    (id: '16:9', label: '16:9'),
    (id: '4:3', label: '4:3'),
  ];

  Player? _player;
  VideoController? _videoController;
  final GlobalKey _playerStageKey = GlobalKey();
  final FocusNode _keyboardFocusNode = FocusNode();
  final ScrollController _pageScrollController = ScrollController();

  final List<StreamSubscription<dynamic>> _subs = [];
  Future<void>? _mpvTuningFuture;
  Timer? _osdTimer;
  Timer? _progressSaveTimer;
  Timer? _hudHintTimer;
  Timer? _statsTimer;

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
  KineoShellScope? _shellScope;
  bool _lastReportedShellImmersive = false;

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
  Duration _bufferedPosition = Duration.zero;
  double _bufferingPercent = 0.0;
  double _proxySpeedBps = 0.0;
  final ValueNotifier<Duration> _danmakuPositionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> _osdPositionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<int> _telemetryNotifier = ValueNotifier<int>(0);
  int _lastOsdPositionPushMs = 0;
  int _lastHoverWakeMs = 0;
  double _volume = 100.0;
  double _lastNonZeroVolume = 100.0;
  double _speed = 1.0;
  String _aspectMode = 'fit';
  bool _isDesktopFullscreen = false;
  bool _enteredDesktopFullscreen = false;
  bool _isDraggingSlider = false;
  double _dragSliderMs = 0;

  // Resolve & UI state
  int _loadSeq = 0;
  bool _isResolving = true;
  String _resolvingHint = '正在解析播放地址...';
  String _qualityLabel = '';
  String _errorMessage = '';
  bool _needsCloudAuth = false;
  bool _showOsd = true;
  String _centerHudHint = '';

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
  String? _doviShaderCacheDir;
  String? _appliedDoviShaderKey;
  File? _tempDoviShaderFile;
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

  @override
  void initState() {
    super.initState();
    final storage = widget.sourceManager.storage;
    if (storage.isInitialized) {
      _speed = storage.defaultSpeed;
      _aspectMode = storage.aspectRatioMode;
      _danmakuSettings = storage.getDanmakuSettings();
      _danmakuVisible = _danmakuSettings.enabled;
    }
    _activeVod = widget.vod;
    _meta = widget.initialMeta;
    _routeIndex = widget.initialRouteIndex;
    _episodeIndex = widget.initialEpisodeIndex;
    _pendingSeekMs = widget.initialPositionMs;
    _liveGroupIndex = widget.initialLiveGroupIndex;
    _liveChannelIndex = widget.initialLiveChannelIndex;
    _liveLineIndex = widget.initialLiveLineIndex;

    if (!widget.isLiveMode && _activeVod != null) {
      _syncVodLocalState();
      unawaited(_scrapeMetadataForCurrentVod());
    }

    if (!widget.debugDisableNativePlayer) {
      final hwDecode = storage.isInitialized ? storage.hardwareDecode : true;
      final player = Player(
        configuration: const PlayerConfiguration(
          bufferSize: 64 * 1024 * 1024,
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
    } else {
      _isResolving = false;
    }

    if (_isApple && !widget.debugDisableNativePlayer) {
      _nativeEdrChannel.setMethodCallHandler(_handleNativeEdrMethodCall);
    }
    if (widget.isLiveMode) {
      _enterImmersiveIfMobile();
    }
    _syncDesktopFullscreenState();

    if (!widget.debugDisableNativePlayer) {
      _statsTimer = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => _pollProxyTelemetry(),
      );

      if (!widget.isLiveMode) {
        _progressSaveTimer = Timer.periodic(
          const Duration(seconds: 10),
          (_) => _persistWatchProgress(),
        );
      }

      _loadCurrentMedia();
    }
    _scheduleOsdAutoHide();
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

  Future<void> _scrapeMetadataForCurrentVod() async {
    final vod = _activeVod;
    if (vod == null) return;
    final cleanTitle = TitleCleaner.cleanTitle(vod.title);
    if (cleanTitle.isEmpty ||
        cleanTitle.contains('://') ||
        RegExp(
          r'^(?:夸克|UC|百度)(?:\s*网盘)?\s*分享(?:\s+[A-Za-z0-9_-]+)?$',
          caseSensitive: false,
        ).hasMatch(cleanTitle)) {
      return;
    }
    final seq = ++_metaLoadSeq;
    setState(() => _isScrapingMeta = true);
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
    _persistWatchProgress();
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
      _resetPlaybackPosition();
      _duration = Duration.zero;
      if (!isSameTitle) {
        _meta = null;
        _rightTab = PlayerRightTab.episodes;
      }
      _syncVodLocalState();
    });

    if (!isSameTitle) {
      unawaited(_scrapeMetadataForCurrentVod());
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

  void _resetPlaybackPosition() {
    _position = Duration.zero;
    _lastOsdPositionPushMs = 0;
    _danmakuPositionNotifier.value = Duration.zero;
    _osdPositionNotifier.value = Duration.zero;
    _telemetryNotifier.value++;
  }

  void _pushLivePosition(Duration pos, {bool forceOsd = false}) {
    final prevSec = _position.inSeconds;
    _position = pos;
    _danmakuPositionNotifier.value = pos;
    if (!_isDraggingSlider && (forceOsd || _showOsd)) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (forceOsd ||
          pos == Duration.zero ||
          nowMs - _lastOsdPositionPushMs >= 180) {
        _lastOsdPositionPushMs = nowMs;
        _osdPositionNotifier.value = pos;
      }
    }
    if (pos.inSeconds != prevSec) {
      _telemetryNotifier.value++;
    }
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
        'stream-lavf-o':
            'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
        'hwdec': hwdec,
        'hr-seek': 'no',
        'vd-lavc-threads': '0',
      };

      for (final entry in properties.entries) {
        try {
          await platform.setProperty(entry.key, entry.value);
        } catch (_) {
          // Ignore individual mpv properties unsupported on a given platform.
        }
      }
    } catch (_) {
      // Safe fallback if native player is unavailable (e.g. web/tests).
    }
  }

  void _pollProxyTelemetry() {
    if (!mounted) return;
    final token = _activeProxyToken;
    if (token == null || token.isEmpty) {
      if (_proxySpeedBps != 0) {
        _proxySpeedBps = 0;
        _telemetryNotifier.value++;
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
      _telemetryNotifier.value++;
    } else if (nextSpeed == 0 && _proxySpeedBps != 0) {
      _proxySpeedBps = 0;
      _telemetryNotifier.value++;
    }
  }

  Future<void> _releaseActiveProxy() async {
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
        if (!mounted || _isNativeEdrActive) return;
        setState(() => _isPlaying = playing);
      }),
    );
    _subs.add(
      player.stream.buffering.listen((buffering) {
        if (!mounted || _isNativeEdrActive) return;
        setState(() => _isBuffering = buffering);
      }),
    );
    _subs.add(
      player.stream.buffer.listen((buf) {
        if (!mounted || _isNativeEdrActive) return;
        if ((buf.inSeconds - _bufferedPosition.inSeconds).abs() >= 1 ||
            buf == Duration.zero) {
          _bufferedPosition = buf;
          _telemetryNotifier.value++;
        }
      }),
    );
    _subs.add(
      player.stream.bufferingPercentage.listen((pct) {
        if (!mounted || _isNativeEdrActive) return;
        if ((pct - _bufferingPercent).abs() >= 2 || pct >= 99) {
          _bufferingPercent = pct;
          _telemetryNotifier.value++;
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
        if (dur.inMilliseconds > 0) {
          _hasReceivedValidPlayback = true;
        }
        setState(() => _duration = dur);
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
          if (seekMs > 2000 && seekMs < dur.inMilliseconds - 3000) {
            final target = Duration(milliseconds: seekMs);
            player.seek(target);
            _showHudHint('已续播至 ${formatPlaybackTime(target.inMilliseconds)}');
          }
        }
      }),
    );
    _subs.add(
      player.stream.volume.listen((vol) {
        if (!mounted || _isNativeEdrActive) return;
        setState(() => _volume = vol);
      }),
    );
    _subs.add(
      player.stream.completed.listen((completed) {
        if (!mounted || _isNativeEdrActive || !completed || widget.isLiveMode) {
          return;
        }
        if (_autoNextEpisode && _hasNextEpisode) {
          _playEpisode(_episodeIndex + 1, seekMs: 0);
        }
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
        _mpvColorMatrix = vp.colormatrix;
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
                prefix.contains('ffmpeg')) &&
            (text.contains("creating filter 'lavfi' failed") ||
                text.contains('parsing the filter graph failed') ||
                text.contains('failed creating vulkan') ||
                (text.contains('no such filter') &&
                    text.contains('libplacebo')));
        if (isLavfiFailure) {
          _libplaceboVfSupported = false;
          _libplaceboVfActive = false;
          _appliedDoviShaderKey = null;
          _scheduleDoviSync();
        }
      }),
    );
    _subs.add(
      player.stream.error.listen((err) {
        if (!mounted || err.trim().isEmpty) return;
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
    return DoviDetectionInput(
      title: _activeVod?.title ?? '',
      episodeName: ep?.name ?? '',
      fileName: ep?.panFileName ?? '',
      qualityLabel: variant?.label ?? _qualityLabel,
      streamUrl: _activeStreamUrl ?? variant?.url ?? '',
      container: _doviContainer,
      containerDoviProfile: _doviContainerProfile,
      colormatrix: _mpvColorMatrix,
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

    if (posMs >= 0) {
      _pushLivePosition(Duration(milliseconds: posMs));
    }
    final nextDur = durMs > 0 ? Duration(milliseconds: durMs) : _duration;
    if (_isPlaying != playing ||
        _isBuffering != buffering ||
        _duration != nextDur) {
      setState(() {
        _isPlaying = playing;
        _isBuffering = buffering;
        _duration = nextDur;
      });
    }

    if (!widget.isLiveMode &&
        durMs > 10000 &&
        _danmakuInfo != null &&
        !_heatmapDurationSynced &&
        _danmakuSettings.heatmapEnabled) {
      unawaited(_recomputeDanmakuHeatmapForDuration(durMs / 1000.0));
    }

    if (completed && !widget.isLiveMode && _autoNextEpisode && _hasNextEpisode) {
      _playEpisode(_episodeIndex + 1, seekMs: 0);
    }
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
    setState(() {
      _isNativeEdrActive = true;
      _activeDoviEngine = ActiveDoviEngine.nativeAppleEdr;
      _isBuffering = true;
    });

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
        if (!kIsWeb && Platform.isAndroid) {
          try {
            await platform.setProperty(
              'hwdec',
              storage.hardwareDecode ? 'auto-safe' : 'no',
            );
          } catch (_) {}
        }
      }
      if (mounted) {
        setState(() => _activeDoviEngine = targetEngine);
      }
      return;
    }

    // Only route through FFmpeg's `lavfi=[libplacebo=...:format=yuv420p]` video
    // filter when hardware acceleration is disabled (`MPV_RENDER_API_TYPE_SW`,
    // where OpenGL `glsl-shaders` are ignored). When GPU OpenGL rendering is
    // active, `lavfi` would force 4K GPU->CPU `hwdownload` + CPU `yuv420p`
    // round-trips every frame, whereas `glsl-shaders` (`//!HOOK MAIN`) executes
    // 100% in GPU VRAM with zero PCIe copies.
    final hwAccelEnabled = !storage.isInitialized || storage.hardwareDecode;
    final canTryLibplacebo = !hwAccelEnabled &&
        _libplaceboVfSupported != false &&
        _hasMpvVideoParams &&
        !kIsWeb &&
        !Platform.isAndroid &&
        !Platform.isIOS;

    if (canTryLibplacebo) {
      final useCustomShader = DoviP5Shader.shouldUseCustomShaderInLibplacebo(
        colormatrix: _mpvColorMatrix,
        primaries: _mpvPrimaries,
        gamma: _mpvGamma,
      );
      final matrixKey = DoviP5Shader.normalizeColorMatrix(_mpvColorMatrix);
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

        // `libplacebo` or Vulkan unavailable in this libmpv build — cleanly
        // fall through to cross-platform `glsl-shaders` below.
        _libplaceboVfSupported = false;
        _libplaceboVfActive = false;
        try {
          await platform.command([
            'vf',
            'remove',
            DoviP5Shader.libplaceboFilterLabel,
          ]);
        } catch (_) {}
      } else {
        if (mounted && _activeDoviEngine != targetEngine) {
          setState(() => _activeDoviEngine = targetEngine);
        }
        return;
      }
    }

    // Cross-platform OpenGL / GLES / ANGLE `//!HOOK MAIN` shader fallback.
    final matrixKey = DoviP5Shader.normalizeColorMatrix(_mpvColorMatrix);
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

      final file = await _prepareTempDoviShaderFile();
      if (file == null || !mounted) return;

      if (!kIsWeb && Platform.isAndroid && storage.hardwareDecode) {
        try {
          await platform.setProperty('hwdec', 'mediacodec-copy');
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
    final file = await DoviP5Shader.writeTempShaderFile(
      colormatrix: _mpvColorMatrix,
      colorlevels: _mpvColorLevels,
    );
    if (!mounted) {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
      return null;
    }
    final prevFile = _tempDoviShaderFile;
    _tempDoviShaderFile = file;
    if (prevFile != null && prevFile.path != file.path) {
      try {
        if (prevFile.existsSync()) prevFile.deleteSync();
      } catch (_) {}
    }
    return file;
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
      setState(() => _isPlaying = !_isPlaying);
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
    final clamped = v.clamp(0.0, 100.0);
    setState(() => _volume = clamped);
    if (_isNativeEdrActive) {
      try {
        await _nativeEdrChannel.invokeMethod<void>('setVolume', {'volume': clamped});
      } catch (_) {}
      return;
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
    _syncShellImmersive();
  }

  void _syncDesktopFullscreenState() {
    if (!_isDesktop) return;
    try {
      final win = WindowManager.instance.getCurrent();
      if (win != null) {
        _isDesktopFullscreen = win.isFullScreen;
      }
    } catch (_) {
      // Ignore if running in headless test environment.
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
    } catch (_) {
      _toggleTheaterFullscreen();
    }
  }

  @override
  void dispose() {
    _syncShellImmersive(forceFalse: true);
    _osdTimer?.cancel();
    _progressSaveTimer?.cancel();
    _hudHintTimer?.cancel();
    _statsTimer?.cancel();
    _nativeEdrTimeoutTimer?.cancel();
    _danmakuToastTimer?.cancel();
    if (_danmakuSaveDebounce?.isActive ?? false) {
      _danmakuSaveDebounce?.cancel();
      if (widget.sourceManager.storage.isInitialized) {
        unawaited(
          widget.sourceManager.storage.saveDanmakuSettings(_danmakuSettings),
        );
      }
    }
    _persistWatchProgress();
    if (_isApple && !widget.debugDisableNativePlayer) {
      _nativeEdrChannel.setMethodCallHandler(null);
      unawaited(_nativeEdrChannel.invokeMethod<void>('dispose').catchError((_) {}));
    }
    unawaited(_releaseActiveProxy());
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    _keyboardFocusNode.dispose();
    _pageScrollController.dispose();
    _danmakuPositionNotifier.dispose();
    _osdPositionNotifier.dispose();
    _telemetryNotifier.dispose();
    _restoreMobileOrientation();
    final shaderFile = _tempDoviShaderFile;
    _tempDoviShaderFile = null;
    if (shaderFile != null) {
      try {
        if (shaderFile.existsSync()) shaderFile.deleteSync();
      } catch (_) {}
    }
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
    final epName = _currentEpisode?.name ?? '';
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
          ? '正在解析百度网盘 (会员原画 / 1080P 免限速)...'
          : (ep.isPanLink ? '正在解析 4K 原画直链...' : '正在加载视频流...');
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

    try {
      final stream = await widget.sourceManager.resolveEpisodeStream(ep);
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
        !variant.url.toLowerCase().contains('.mpd') &&
        (widget.sourceManager.storage.isInitialized
            ? widget.sourceManager.storage.getAdFilterConfig().enabled
            : true);

    setState(() {
      _selectedVariantIndex = index;
      _isResolving = true;
      _errorMessage = '';
      _bufferedPosition = Duration.zero;
      _bufferingPercent = 0;
      _activeDoviEngine = ActiveDoviEngine.none;
      _resolvingHint = shouldUseProxy
          ? (variant.mirrorUrls.length > 1
              ? '正在启动 16 路多节点极速缓冲 (${variant.label})...'
              : '正在启动 8 路并发缓冲 (${variant.label})...')
          : (adFilterEnabled
              ? '正在启用 VOD M3U8 去广告引擎 (${variant.label})...'
              : (isAutoFallback
                  ? '正在自动兼容重连 (${variant.label})...'
                  : '正在切换至 ${variant.label}...'));
      _qualityLabel = variant.label;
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
      _qualityLabel =
          prepared.qualityLabel.isNotEmpty ? prepared.qualityLabel : '直链';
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
        _showHudHint('已切换至 ${variant.label}');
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
    _scheduleDoviSync();
    await _player?.setRate(_speed);
    if (!mounted || activeSeq != _loadSeq) return;
    if (ep != null && ep.isPanLink) {
      unawaited(_loadCloudExternalSubtitles(ep, activeSeq));
    }
    if (preservePosition) {
      _showHudHint('已切换至 ${variant.label}');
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
    _persistWatchProgress();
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
    setState(() {
      _isResolving = true;
      _errorMessage = '';
      _resolvingHint = '正在连接 ${ch.name}（线路 ${lineIdx + 1}）...';
      _qualityLabel = '直播 · 线路${lineIdx + 1}';
      _liveEpgSchedule = null;
    });

    unawaited(_loadLiveChannelEpg(ch, seq));

    await _releaseActiveProxy();
    try {
      await _mpvTuningFuture;
      if (!mounted || seq != _loadSeq) return;
      await _player?.open(
        Media(
          url,
          httpHeaders: ch.headers.isNotEmpty ? ch.headers : null,
        ),
      );
      if (!mounted || seq != _loadSeq) return;
      setState(() => _isResolving = false);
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
    _persistWatchProgress();
    setState(() {
      _episodeIndex = index;
      _pendingSeekMs = seekMs;
      _resetPlaybackPosition();
      _duration = Duration.zero;
    });
    if (!widget.debugDisableNativePlayer) {
      _loadCurrentMedia();
    }
  }

  void _persistWatchProgress() {
    final vod = _activeVod;
    final ep = _currentEpisode;
    final src = _currentSource;
    if (vod == null || ep == null) return;
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return;
    // Never overwrite valid resume progress with 0 while resolving, errored,
    // before duration is loaded, or before the initial resume seek has executed.
    if (_isResolving ||
        _errorMessage.isNotEmpty ||
        _duration.inMilliseconds <= 0 ||
        _pendingSeekMs > 0) {
      return;
    }
    final posMs = _position.inMilliseconds;
    final durMs = _duration.inMilliseconds;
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
    if (mounted) {
      setState(() => _episodeProgress = epMap);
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
    final totalFiles = src != null && src.episodes.isNotEmpty
        ? src.episodes.length
        : 1;
    final durSec =
        _duration.inSeconds > 10 ? _duration.inMilliseconds / 1000.0 : null;

    final outcome = await widget.sourceManager.danmakuService.autoMatchAndLoad(
      title: TitleCleaner.cleanTitle(vod.title),
      fileName: fileName,
      year: vod.year,
      episodeIndex: _episodeIndex,
      episodeNumber: parsedEp.episode,
      seasonNumber: parsedEp.season ?? PlayRecordMatcher.extractSeasonHint(vod.title),
      totalFiles: totalFiles,
      mediaKey: _danmakuMediaKey,
      durationHintSec: durSec,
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
    if (_danmakuSettings.preloadNext &&
        result.info.animeId != null &&
        result.info.animeId! > 0 &&
        _hasNextEpisode) {
      unawaited(
        _preloadNextEpisodeDanmaku(
          result.info.animeId!,
          result.info.episodeId,
        ),
      );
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
    final t2sChanged =
        next.traditionalToSimplified != _danmakuSettings.traditionalToSimplified;
    setState(() => _danmakuSettings = next);
    _danmakuSaveDebounce?.cancel();
    _danmakuSaveDebounce = Timer(const Duration(milliseconds: 280), () {
      if (widget.sourceManager.storage.isInitialized) {
        unawaited(widget.sourceManager.storage.saveDanmakuSettings(next));
      }
    });
    if (t2sChanged && _danmakuInfo != null) {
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
    setState(() => _danmakuVisible = !_danmakuVisible);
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
        seasonNumber:
            parsedEp.season ?? PlayRecordMatcher.extractSeasonHint(vod.title),
        totalFiles: src != null && src.episodes.isNotEmpty
            ? src.episodes.length
            : 1,
        mediaKey: _danmakuMediaKey,
        durationSec:
            _duration.inSeconds > 10 ? _duration.inMilliseconds / 1000.0 : null,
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

  void _showPansouSwitchSheet() {
    if (widget.isLiveMode) return;
    final vod = _activeVod;
    if (vod == null) return;
    final cleanTitle = TitleCleaner.cleanTitle(vod.title);
    final p = context.kineo;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        maxChildSize: 0.9,
        builder: (_, scrollCtrl) => SingleChildScrollView(
          controller: scrollCtrl,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: PansouPanel(
            sourceManager: widget.sourceManager,
            keyword: cleanTitle,
            autoSearch: cleanTitle.isNotEmpty &&
                !cleanTitle.startsWith('夸克分享'),
            compact: true,
            posterUrl: vod.posterUrl,
            year: vod.year,
            onPlayVod: (newVod) {
              Navigator.of(ctx).pop();
              unawaited(_switchActiveVod(newVod, isSameTitle: true));
            },
            onOpenSettings: () {
              Navigator.of(ctx).pop();
              if (widget.onOpenCloudSettings != null) {
                Navigator.of(context).pop();
                widget.onOpenCloudSettings?.call();
              }
            },
            onOpenCloudSettings: () {
              Navigator.of(ctx).pop();
              if (widget.onOpenCloudSettings != null) {
                Navigator.of(context).pop();
                widget.onOpenCloudSettings?.call();
              }
            },
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // OSD, Gestures & Keyboard Shortcuts
  // ---------------------------------------------------------------------------

  void _onVideoStageHover() {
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
      setState(() => _showOsd = true);
    }
    _scheduleOsdAutoHide();
  }

  void _toggleOsd() {
    final next = !_showOsd;
    if (next) {
      _osdPositionNotifier.value = _position;
    }
    setState(() => _showOsd = next);
    if (next) {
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
        setState(() => _showOsd = false);
      }
    });
  }

  void _showHudHint(String text) {
    _hudHintTimer?.cancel();
    setState(() => _centerHudHint = text);
    _hudHintTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) setState(() => _centerHudHint = '');
    });
  }

  void _seekRelative(int deltaSeconds) {
    if (widget.isLiveMode || _duration.inMilliseconds <= 0) return;
    final nextMs = (_position.inMilliseconds + deltaSeconds * 1000)
        .clamp(0, _duration.inMilliseconds);
    unawaited(_seekToPosition(Duration(milliseconds: nextMs)));
    _showHudHint(deltaSeconds > 0 ? '+${deltaSeconds}s' : '${deltaSeconds}s');
    _wakeOsd();
  }

  void _adjustVolume(double delta) {
    final next = (_volume + delta).clamp(0.0, 100.0);
    if (next > 0) _lastNonZeroVolume = next;
    unawaited(_setPlaybackVolume(next));
    _showHudHint('音量 ${next.round()}%');
    _wakeOsd();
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

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // Never hijack typing inside sidebar search / filter / font TextFields!
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus?.context?.widget is EditableText) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;

    // When OSD is visible and focus is on an OSD control (e.g. TV remote D-pad),
    // allow directional and select/enter keys to operate the focused widget.
    final focusedOnOsdChild = _showOsd &&
        primaryFocus != null &&
        primaryFocus != _keyboardFocusNode;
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

    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.keyK ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.mediaPlayPause) {
      unawaited(_togglePlayOrPause());
      _showHudHint(_isPlaying ? '暂停' : '播放');
      _wakeOsd();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekRelative(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekRelative(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && _isImmersive) {
      _adjustVolume(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown && _isImmersive) {
      _adjustVolume(-10);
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
        !widget.isLiveMode &&
        _hasPrevEpisode) {
      _playEpisode(_episodeIndex - 1);
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.keyN ||
            key == LogicalKeyboardKey.bracketRight) &&
        !widget.isLiveMode &&
        _hasNextEpisode) {
      _playEpisode(_episodeIndex + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.browserBack) {
      if (!widget.isLiveMode && _isImmersive) {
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

  void _showTracksDialog() {
    final player = _player;
    final audioTracks = (player?.state.tracks.audio ?? const <AudioTrack>[])
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final subTracks = (player?.state.tracks.subtitle ?? const <SubtitleTrack>[])
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final activeAudio = player?.state.track.audio ?? AudioTrack.auto();
    final activeSub = player?.state.track.subtitle ?? SubtitleTrack.no();

    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      builder: (ctx) {
        final sp = ctx.kineo;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '音轨与字幕',
                    style: TextStyle(
                      color: sp.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '音轨',
                    style: TextStyle(
                      color: sp.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (audioTracks.isEmpty)
                    Text(
                      '当前片源仅包含默认音轨',
                      style: TextStyle(color: sp.textMuted, fontSize: 13),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final track in audioTracks)
                          ChoiceChip(
                            label: Text(_formatAudioTrackLabel(track)),
                            selected: activeAudio.id == track.id,
                            selectedColor: sp.red,
                            backgroundColor: sp.surfaceElevated,
                            labelStyle: TextStyle(
                              color: activeAudio.id == track.id
                                  ? Colors.white
                                  : sp.textPrimary,
                              fontSize: 12.5,
                            ),
                            onSelected: (_) {
                              _player?.setAudioTrack(track);
                              Navigator.of(ctx).pop();
                            },
                          ),
                      ],
                    ),
                  const SizedBox(height: 18),
                  Text(
                    '内封字幕',
                    style: TextStyle(
                      color: sp.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('关闭字幕'),
                        selected: activeSub.id == 'no' &&
                            _activeExternalSubUrl.isEmpty,
                        selectedColor: sp.red,
                        backgroundColor: sp.surfaceElevated,
                        labelStyle: TextStyle(
                          color: (activeSub.id == 'no' &&
                                  _activeExternalSubUrl.isEmpty)
                              ? Colors.white
                              : sp.textPrimary,
                          fontSize: 12.5,
                        ),
                        onSelected: (_) {
                          _userChangedSubtitleTrack = true;
                          setState(() => _activeExternalSubUrl = '');
                          _player?.setSubtitleTrack(SubtitleTrack.no());
                          Navigator.of(ctx).pop();
                        },
                      ),
                      for (final track in subTracks)
                        ChoiceChip(
                          label: Text(_formatSubtitleTrackLabel(track)),
                          selected: activeSub.id == track.id &&
                              _activeExternalSubUrl.isEmpty,
                          selectedColor: sp.red,
                          backgroundColor: sp.surfaceElevated,
                          labelStyle: TextStyle(
                            color: (activeSub.id == track.id &&
                                    _activeExternalSubUrl.isEmpty)
                                ? Colors.white
                                : sp.textPrimary,
                            fontSize: 12.5,
                          ),
                          onSelected: (_) {
                            _userChangedSubtitleTrack = true;
                            setState(() => _activeExternalSubUrl = '');
                            _player?.setSubtitleTrack(track);
                            Navigator.of(ctx).pop();
                          },
                        ),
                    ],
                  ),
                  if (_isLoadingExternalSubtitles ||
                      _externalSubtitles.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Text(
                          '网盘目录外挂字幕',
                          style: TextStyle(
                            color: sp.textSecondary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_isLoadingExternalSubtitles)
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: sp.red,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_externalSubtitles.isEmpty)
                      Text(
                        '正在发现并缓存网盘同目录字幕...',
                        style: TextStyle(color: sp.textMuted, fontSize: 12.5),
                      )
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final extSub in _externalSubtitles)
                            ChoiceChip(
                              label: Text(extSub.title),
                              selected: _activeExternalSubUrl == extSub.url,
                              selectedColor: sp.red,
                              backgroundColor: sp.surfaceElevated,
                              labelStyle: TextStyle(
                                color: _activeExternalSubUrl == extSub.url
                                    ? Colors.white
                                    : sp.textPrimary,
                                fontSize: 12.5,
                              ),
                              onSelected: (_) {
                                _userChangedSubtitleTrack = true;
                                Navigator.of(ctx).pop();
                                unawaited(
                                  _mountExternalSubtitle(
                                    extSub,
                                    announce: true,
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showSpeedSheet() {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      builder: (ctx) {
        final sp = ctx.kineo;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '播放倍速',
                  style: TextStyle(
                    color: sp.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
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
              ],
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
      builder: (ctx) {
        final sp = ctx.kineo;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '清晰度与线路切换',
                    style: TextStyle(
                      color: sp.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (_variants.length > 1) ...[
                    const SizedBox(height: 14),
                    Text(
                      '清晰度（支持 8 路原画 / CDN 流畅秒切）',
                      style: TextStyle(
                        color: sp.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (var i = 0; i < _variants.length; i++)
                          ChoiceChip(
                            label: Text(
                              _variants[i].useLocalProxy
                                  ? '${_variants[i].label} · ${LocalStreamProxy.isPlaylistUrl(_variants[i].url) ? '免限速代理' : '8路加速'}'
                                  : _variants[i].label,
                            ),
                            selected: i == _selectedVariantIndex,
                            selectedColor: sp.red,
                            backgroundColor: sp.surfaceElevated,
                            labelStyle: TextStyle(
                              color: i == _selectedVariantIndex
                                  ? Colors.white
                                  : sp.textPrimary,
                              fontSize: 12.5,
                              fontWeight: i == _selectedVariantIndex
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                            onSelected: (_) {
                              Navigator.of(ctx).pop();
                              if (!mounted || i == _selectedVariantIndex) return;
                              unawaited(
                                _openVariantAt(i, preservePosition: true),
                              );
                            },
                          ),
                      ],
                    ),
                  ],
                  if (routes.length > 1) ...[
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
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (var i = 0; i < routes.length; i++)
                          ChoiceChip(
                            label: Text(routes[i].name),
                            selected: i == _routeIndex,
                            selectedColor: sp.red,
                            backgroundColor: sp.surfaceElevated,
                            labelStyle: TextStyle(
                              color: i == _routeIndex
                                  ? Colors.white
                                  : sp.textPrimary,
                              fontSize: 12.5,
                            ),
                            onSelected: (_) {
                              Navigator.of(ctx).pop();
                              if (!mounted) return;
                              _switchVodRoute(i);
                            },
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static String _formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond >= 1024 * 1024) {
      return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (bytesPerSecond >= 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(0)} KB/s';
    }
    return '';
  }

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

  String get _topTelemetryLabel {
    final speed = _formatSpeed(_proxySpeedBps);
    if (_isResolving) return '解析中';
    if (_isBuffering) {
      if (speed.isNotEmpty) return '缓冲中 · $speed';
      if (_bufferingPercent > 0 && _bufferingPercent < 99.5) {
        return '缓冲中 ${_bufferingPercent.round()}%';
      }
      return '缓冲中...';
    }
    if (_isProxyAccelerated && speed.isNotEmpty) {
      return '8路加速 · $speed';
    }
    if (!widget.isLiveMode && _duration.inMilliseconds > 0) {
      final aheadSec = (_bufferedPosition - _position).inSeconds;
      if (aheadSec >= 3) {
        return '已缓冲 +${aheadSec}s';
      }
    }
    return '';
  }

  void _cycleAspectRatio() {
    final idx = _aspectOptions.indexWhere((e) => e.id == _aspectMode);
    final next = _aspectOptions[(idx + 1) % _aspectOptions.length];
    setState(() => _aspectMode = next.id);
    if (_isNativeEdrActive) {
      unawaited(
        _nativeEdrChannel.invokeMethod<void>('setVideoGravity', {
          'mode': next.id == 'cover' ? 'cover' : 'fit',
        }).catchError((_) {}),
      );
    }
    _showHudHint('画面：${next.label}');
    _wakeOsd();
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
        return StatefulBuilder(
          builder: (sheetCtx, sheetSetState) {
            final schedule = _liveEpgSchedule;
            final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
                      Expanded(
                        child: (schedule == null || schedule.programs.isEmpty)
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
                                itemCount: schedule.programs.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 6),
                                itemBuilder: (_, idx) {
                                  final prog = schedule.programs[idx];
                                  final isNow = idx == schedule.nowIndex ||
                                      prog.isPlayingAt(nowSec);
                                  return Container(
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
      ('← / →', '快退 / 快进 10 秒'),
      ('↑ / ↓ (全屏)', '音量 +10% / -10%'),
      ('M', '静音切换'),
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
          width: 360,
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
      builder: (ctx) {
        final sp = ctx.kineo;
        return StatefulBuilder(
          builder: (_, sheetSetState) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '画面与高级设置',
                    style: TextStyle(
                      color: sp.textPrimary,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '画面比例',
                    style: TextStyle(
                      color: sp.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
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
                            setState(() => _aspectMode = opt.id);
                            sheetSetState(() {});
                            if (_isNativeEdrActive) {
                              unawaited(
                                _nativeEdrChannel.invokeMethod<void>(
                                  'setVideoGravity',
                                  {
                                    'mode':
                                        opt.id == 'cover' ? 'cover' : 'fit',
                                  },
                                ).catchError((_) {}),
                              );
                            }
                            _showHudHint('画面：${opt.label}');
                          },
                        ),
                    ],
                  ),
                  if (!widget.isLiveMode) ...[
                    const SizedBox(height: 16),
                    Text(
                      '杜比视界色彩引擎',
                      style: TextStyle(
                        color: sp.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () {
                            _cycleDoviMode();
                            sheetSetState(() {});
                          },
                          icon: Icon(
                            Icons.hdr_on_rounded,
                            size: 17,
                            color: _activeDoviEngine != ActiveDoviEngine.none
                                ? sp.red
                                : sp.textSecondary,
                          ),
                          label: Text(_doviPillLabel),
                        ),
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            _showDanmakuStyleSheet();
                          },
                          icon: const Icon(Icons.subtitles_outlined, size: 17),
                          label: const Text('弹幕样式设置'),
                        ),
                        if (_isImmersive) ...[
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              _showDanmakuMatchPanel();
                            },
                            icon: const Icon(Icons.search_rounded, size: 17),
                            label: const Text('弹幕源'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              _showPansouSwitchSheet();
                            },
                            icon: const Icon(Icons.cloud_outlined, size: 17),
                            label: const Text('盘搜换源'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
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

  BoxFit get _videoBoxFit =>
      _aspectMode == 'cover' ? BoxFit.cover : BoxFit.contain;

  double? get _videoAspectRatio => switch (_aspectMode) {
        '16:9' => 16 / 9,
        '4:3' => 4 / 3,
        _ => null,
      };

  String get _aspectLabel => _aspectOptions
      .firstWhere(
        (e) => e.id == _aspectMode,
        orElse: () => _aspectOptions.first,
      )
      .label;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final videoStage = KeyedSubtree(
      key: _playerStageKey,
      child: _buildVideoStage(),
    );

    return PopScope(
      canPop: widget.isLiveMode || !_isImmersive,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (!widget.isLiveMode && _isImmersive) {
          _exitImmersiveMode();
        }
      },
      child: Scaffold(
        backgroundColor: _isImmersive ? Colors.black : p.canvas,
        body: Focus(
          focusNode: _keyboardFocusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: _isImmersive
              ? videoStage
              : _buildVodEmbeddedPage(context, p, videoStage),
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
    final epLabel = currentEp == null
        ? ''
        : DetailPage.formatEpisodeChipLabel(
            currentEp,
            source: currentSrc,
            index: _episodeIndex,
            maxLen: 28,
          );
    final sourceLabel = vod.siteName.isNotEmpty
        ? vod.siteName
        : (currentSrc?.name ?? '');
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

        return Stack(
          children: [
            // Subtle ambient blurred header backdrop fading cleanly into canvas
            // Wrapped in RepaintBoundary so the radius-34 Gaussian blur is cached
            // once as a static GPU texture and never re-blurred during playback.
            if (ambientUrl.isNotEmpty)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: isWide ? 420 : 280,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ImageFiltered(
                          imageFilter: ImageFilter.blur(sigmaX: 34, sigmaY: 34),
                          child: CachedNetworkImage(
                            imageUrl: ambientUrl,
                            httpHeaders: MediaMetaService.imageHeadersFor(
                              ambientUrl,
                            ),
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
                    // Row 1: MoonTV Title Header (`影片标题 > 第 X 集`) + Collapse Control
                    _buildEmbeddedHeaderRow(
                      p,
                      displayTitle: displayTitle,
                      epLabel: epLabel,
                      sourceLabel: sourceLabel,
                      activeRouteName: (vod.playSources.length > 1)
                          ? (currentSrc?.name ?? '')
                          : '',
                      statusBadge: _resolveStatusBadge(vod, totalEpisodes),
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
                                        totalEpisodes: totalEpisodes,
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
                      _buildEmbeddedUtilityBar(p, totalEpisodes: totalEpisodes),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 410,
                        child: RepaintBoundary(child: rightPanel),
                      ),
                    ],

                    // Row 3: Scraped Metadata Showcase (Poster Left + Info Right)
                    const SizedBox(height: 20),
                    PlayerMediaShowcase(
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

                    // Row 4: Douban Short Comments
                    const SizedBox(height: 20),
                    PlayerDoubanComments(
                      metaService: widget.sourceManager.mediaMetaService,
                      title: displayTitle,
                      doubanId: _meta?.doubanId ?? '',
                      year: effectiveYear,
                      mediaType: mediaType,
                      waitForMeta: _isScrapingMeta,
                      autoLoad: doubanEnabled,
                    ),

                    // Row 5: Multi-Source Related Recommendations
                    const SizedBox(height: 24),
                    PlayerSmartRecommendations(
                      metaService: widget.sourceManager.mediaMetaService,
                      title: displayTitle,
                      doubanId: _meta?.doubanId ?? '',
                      tmdbId: _meta?.tmdbId,
                      mediaType: mediaType,
                      year: effectiveYear,
                      waitForMeta: _isScrapingMeta,
                      onSelectRecommendation: _showRecommendationSourceSheet,
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  String _resolveStatusBadge(VodItem vod, int totalEpisodes) {
    final status = _meta?.status.trim() ?? '';
    if (status == 'Ended' && totalEpisodes > 1) return '已完结';
    if ((status == 'Returning Series' || status == 'In Production') &&
        totalEpisodes > 1) {
      return '连载中';
    }
    return TitleCleaner.cleanRemarks(vod.remarks);
  }

  Widget _buildEmbeddedHeaderRow(
    KineoPalette p, {
    required String displayTitle,
    required String epLabel,
    required String sourceLabel,
    required String activeRouteName,
    required String statusBadge,
    required bool isWide,
  }) {
    return Row(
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
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: displayTitle,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: isWide ? 18 : 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (epLabel.isNotEmpty)
                      TextSpan(
                        text: '  >  $epLabel',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: isWide ? 15 : 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (statusBadge.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: statusBadge == '已完结'
                        ? p.success.withValues(alpha: 0.16)
                        : p.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: statusBadge == '已完结'
                          ? p.success.withValues(alpha: 0.35)
                          : p.hairline,
                    ),
                  ),
                  child: Text(
                    statusBadge,
                    style: TextStyle(
                      color: statusBadge == '已完结'
                          ? p.success
                          : p.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (sourceLabel.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: p.red.withValues(alpha: p.isDark ? 0.18 : 0.10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.red.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    sourceLabel,
                    style: TextStyle(
                      color: p.isDark ? Colors.white : p.red,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (activeRouteName.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.hairline),
                  ),
                  child: Text(
                    activeRouteName,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (isWide) ...[
          const SizedBox(width: 10),
          InkWell(
            key: const ValueKey('player_toggle_right_panel_btn'),
            borderRadius: BorderRadius.circular(20),
            onTap: () => setState(
              () => _isRightPanelCollapsed = !_isRightPanelCollapsed,
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: p.hairlineStrong),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _isRightPanelCollapsed
                        ? Icons.chevron_left_rounded
                        : Icons.chevron_right_rounded,
                    size: 16,
                    color: p.textSecondary,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    _isRightPanelCollapsed ? '显示' : '隐藏',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: _isRightPanelCollapsed ? p.warning : p.success,
                      shape: BoxShape.circle,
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
    required int totalEpisodes,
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
          _UtilityBarButton(
            icon: Icons.copy_rounded,
            label: '复制链接',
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
          if (totalEpisodes > 1) ...[
            const SizedBox(width: 6),
            _UtilityBarButton(
              key: const ValueKey('player_auto_next_btn'),
              icon: _autoNextEpisode
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              label: '自动连播',
              highlighted: _autoNextEpisode,
              onTap: () {
                setState(() => _autoNextEpisode = !_autoNextEpisode);
                _showHudHint(_autoNextEpisode ? '已开启自动连播' : '已关闭自动连播');
              },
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
        final controller = _videoController;

        return MouseRegion(
          onHover: (_) => _onVideoStageHover(),
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Native libmpv 4K Video surface or Apple AVPlayerLayer 1600-nit EDR view
                RepaintBoundary(
                  child: Center(
                    child: _isNativeEdrActive
                        ? _buildNativeAppleEdrSurface()
                        : (controller != null
                            ? Video(
                                controller: controller,
                                controls: NoVideoControls,
                                fit: _videoBoxFit,
                                aspectRatio: _videoAspectRatio,
                                fill: Colors.black,
                                subtitleViewConfiguration:
                                    const SubtitleViewConfiguration(
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 24,
                                    fontWeight: FontWeight.w600,
                                    shadows: [
                                      Shadow(color: Colors.black, blurRadius: 8),
                                    ],
                                  ),
                                  padding: EdgeInsets.only(bottom: 36),
                                ),
                              )
                            : const SizedBox.expand(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(color: Colors.black),
                                ),
                              )),
                  ),
                ),

                // High-performance 60fps Danmaku overlay (above video, below OSD/gestures)
                if (!widget.isLiveMode && _danmakuItems.isNotEmpty)
                  Positioned.fill(
                    child: DanmakuCanvas(
                      items: _danmakuItems,
                      settings: _danmakuSettings,
                      positionSec: _position.inMilliseconds / 1000.0,
                      positionListenable: _danmakuPositionNotifier,
                      isPlaying: _isPlaying,
                      speed: _speed,
                      visible: _danmakuVisible,
                      seekPreviewSec:
                          _isDraggingSlider ? _dragSliderMs / 1000.0 : null,
                      episodeKey:
                          '${_activeVod?.vodKey}:$_routeIndex:$_episodeIndex:${_danmakuInfo?.episodeId}',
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

                // Gesture layer (tap to toggle OSD; double-tap left/center/right)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: _toggleOsd,
                    onDoubleTapDown: (details) {
                      final dx = details.localPosition.dx;
                      if (dx < stageW * 0.30) {
                        _seekRelative(-10);
                      } else if (dx > stageW * 0.70) {
                        _seekRelative(10);
                      } else if (_isDesktop && !widget.isLiveMode) {
                        _toggleAnyFullscreen();
                      } else {
                        unawaited(_togglePlayOrPause());
                        _showHudHint(_isPlaying ? '暂停' : '播放');
                      }
                    },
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
                if (_centerHudHint.isNotEmpty)
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xD90A0B0E),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: KineoColors.hairlineStrong),
                        ),
                        child: Text(
                          _centerHudHint,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),

                // Error / Cloud Auth Required card
                if (_errorMessage.isNotEmpty)
                  Builder(
                    builder: (cardCtx) {
                      final p = cardCtx.kineo;
                      return Center(
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 440),
                          margin: const EdgeInsets.all(20),
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color: p.surface.withValues(alpha: 0.96),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: p.hairlineStrong),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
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
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 10,
                                runSpacing: 8,
                                alignment: WrapAlignment.center,
                                children: [
                                  if (_needsCloudAuth &&
                                      widget.onOpenCloudSettings != null)
                                    FilledButton.icon(
                                      onPressed: () {
                                        Navigator.of(context).pop();
                                        widget.onOpenCloudSettings?.call();
                                      },
                                      icon: const Icon(
                                        Icons.qr_code_scanner_rounded,
                                      ),
                                      label: const Text('前往设置扫码绑定'),
                                    ),
                                  OutlinedButton.icon(
                                    onPressed: _loadCurrentMedia,
                                    icon: const Icon(Icons.refresh_rounded),
                                    label: const Text('重试'),
                                  ),
                                  if (!widget.isLiveMode && !_isImmersive)
                                    OutlinedButton.icon(
                                      onPressed: () {
                                        setState(() {
                                          _isRightPanelCollapsed = false;
                                          _rightTab = PlayerRightTab.sources;
                                        });
                                      },
                                      icon: const Icon(
                                        Icons.swap_horiz_rounded,
                                      ),
                                      label: const Text('切换片源'),
                                    ),
                                  if (_isImmersive)
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(context).pop(),
                                      child: const Text('返回'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),

                // Cinema OSD Overlay
                RepaintBoundary(
                  child: IgnorePointer(
                    ignoring: !_showOsd,
                    child: ExcludeFocus(
                      excluding: !_showOsd,
                      child: AnimatedOpacity(
                        opacity: _showOsd ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 220),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _buildTopBar(),
                            _buildBottomBar(),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopBar() {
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
                if (widget.isLiveMode &&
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

  Widget _buildBottomBar() {
    final totalMs = _duration.inMilliseconds.toDouble();

    final inner = Padding(
      padding: EdgeInsets.fromLTRB(
        _isImmersive ? 16 : 12,
        16,
        _isImmersive ? 16 : 12,
        _isImmersive ? 12 : 8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.isLiveMode)
            ValueListenableBuilder<Duration>(
              valueListenable: _osdPositionNotifier,
              builder: (_, livePos, _) {
                final currentMs = _isDraggingSlider
                    ? _dragSliderMs
                    : livePos.inMilliseconds
                        .toDouble()
                        .clamp(0.0, totalMs > 0 ? totalMs : 1.0);
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_danmakuSettings.heatmapEnabled &&
                        _danmakuHeatmap != null &&
                        _danmakuHeatmap!.maxCount > 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 46),
                        child: DanmakuHeatmap(
                          data: _danmakuHeatmap!,
                          positionSec: currentMs / 1000.0,
                          durationSec: totalMs / 1000.0,
                          onSeek: (sec) {
                            final target =
                                Duration(milliseconds: (sec * 1000).round());
                            _pushLivePosition(target, forceOsd: true);
                            unawaited(_seekToPosition(target));
                            _wakeOsd();
                          },
                        ),
                      ),
                    Row(
                      children: [
                        Text(
                          formatPlaybackTime(currentMs.round()),
                          style: const TextStyle(
                            color: KineoColors.textPrimary,
                            fontSize: 11.5,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: totalMs > 0
                                ? currentMs.clamp(0.0, totalMs)
                                : 0.0,
                            max: totalMs > 0 ? totalMs : 1.0,
                            onChangeStart: (v) {
                              setState(() {
                                _isDraggingSlider = true;
                                _dragSliderMs = v;
                              });
                              _osdTimer?.cancel();
                            },
                            onChanged: (v) {
                              setState(() => _dragSliderMs = v);
                            },
                            onChangeEnd: (v) {
                              final target = Duration(milliseconds: v.round());
                              setState(() => _isDraggingSlider = false);
                              _pushLivePosition(target, forceOsd: true);
                              unawaited(_seekToPosition(target));
                              _scheduleOsdAutoHide();
                            },
                          ),
                        ),
                        Text(
                          formatPlaybackTime(_duration.inMilliseconds),
                          style: const TextStyle(
                            color: KineoColors.textSecondary,
                            fontSize: 11.5,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          const SizedBox(height: 2),
          Row(
            children: [
              // Left transport controls
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  unawaited(_togglePlayOrPause());
                  _wakeOsd();
                },
                icon: Icon(
                  _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 26,
                  color: Colors.white,
                ),
                tooltip: _isPlaying ? '暂停 (Space)' : '播放 (Space)',
              ),
              if (!widget.isLiveMode && _hasPrevEpisode)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _playEpisode(_episodeIndex - 1),
                  icon: const Icon(
                    Icons.skip_previous_rounded,
                    size: 22,
                    color: Colors.white,
                  ),
                  tooltip: '上一集 (P)',
                ),
              if (!widget.isLiveMode && _hasNextEpisode)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _playEpisode(_episodeIndex + 1),
                  icon: const Icon(
                    Icons.skip_next_rounded,
                    size: 22,
                    color: Colors.white,
                  ),
                  tooltip: '下一集 (N)',
                ),
              if (_isDesktop) ...[
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: _toggleMute,
                  icon: Icon(
                    _volume <= 0.5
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
                    value: _volume.clamp(0.0, 100.0),
                    max: 100,
                    onChanged: (v) {
                      if (v > 0) _lastNonZeroVolume = v;
                      unawaited(_setPlaybackVolume(v));
                      _wakeOsd();
                    },
                  ),
                ),
              ],

              // Right decluttered controls (episodes/sources/danmaku details live in right panel!)
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!widget.isLiveMode) ...[
                          _OsdPillButton(
                            key: const ValueKey('osd_danmaku_toggle_btn'),
                            label: _danmakuMatching
                                ? '匹配中...'
                                : (_danmakuInfo != null
                                    ? (_danmakuVisible ? '弹幕' : '弹幕·关')
                                    : '载弹幕'),
                            highlighted:
                                _danmakuInfo != null && _danmakuVisible,
                            onTap: _handleDanmakuQuickToggle,
                          ),
                          const SizedBox(width: 6),
                          if (_variants.length > 1) ...[
                            _OsdPillButton(
                              label: _qualityLabel.isNotEmpty
                                  ? _qualityLabel
                                  : '清晰度',
                              onTap: _showQualityAndRouteSheet,
                            ),
                            const SizedBox(width: 6),
                          ],
                          _OsdPillButton(
                            key: const ValueKey('osd_tracks_btn'),
                            label: '音轨/字幕',
                            onTap: _showTracksDialog,
                          ),
                          const SizedBox(width: 6),
                          _OsdPillButton(
                            key: const ValueKey('osd_speed_btn'),
                            label: _speed == 1.0 ? '倍速' : '${_speed}x',
                            highlighted: (_speed - 1.0).abs() > 0.01,
                            onTap: _showSpeedSheet,
                          ),
                          const SizedBox(width: 6),
                          _OsdPillButton(
                            key: const ValueKey('osd_more_btn'),
                            label: '更多',
                            onTap: _showMoreSettingsSheet,
                          ),
                          if (_isImmersive) ...[
                            const SizedBox(width: 6),
                            _OsdPillButton(
                              label: '选集',
                              onTap: _showEpisodeOrChannelDrawer,
                            ),
                          ],
                        ] else ...[
                          _OsdPillButton(
                            label: '音轨/字幕',
                            onTap: _showTracksDialog,
                          ),
                          const SizedBox(width: 6),
                          _OsdPillButton(
                            label: _aspectLabel,
                            onTap: _cycleAspectRatio,
                          ),
                          const SizedBox(width: 6),
                          _OsdPillButton(
                            label: '切台/换线',
                            onTap: _showEpisodeOrChannelDrawer,
                          ),
                        ],
                        if (!widget.isLiveMode && !_isMobile) ...[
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
                          IconButton(
                            key: const ValueKey('osd_fullscreen_btn'),
                            visualDensity: VisualDensity.compact,
                            onPressed: _toggleAnyFullscreen,
                            icon: Icon(
                              (_isDesktopFullscreen || _isMobileFullscreen)
                                  ? Icons.fullscreen_exit_rounded
                                  : Icons.fullscreen_rounded,
                              color: Colors.white,
                              size: 22,
                            ),
                            tooltip:
                                (_isDesktopFullscreen || _isMobileFullscreen)
                                    ? '退出全屏 (F)'
                                    : '全屏 (F)',
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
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

class _OsdPillButton extends StatelessWidget {
  const _OsdPillButton({
    super.key,
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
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
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _UtilityBarButton extends StatelessWidget {
  const _UtilityBarButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: highlighted ? p.red : p.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: highlighted ? p.red : p.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13.5,
              color: highlighted ? Colors.white : p.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: highlighted ? Colors.white : p.textPrimary,
                fontSize: 11.5,
                fontWeight: highlighted ? FontWeight.w700 : FontWeight.w600,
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
