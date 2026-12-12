import 'dart:async';
import 'dart:io' show Directory, File, Platform, Process, ProcessStartMode;

import 'package:flutter/foundation.dart' show immutable, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

/// Supported system media control & audio interruption commands delivered from
/// native Android (`MediaSession` / `AudioManager`), iOS (`MPRemoteCommandCenter`
/// / `AVAudioSession`), and macOS (`MPRemoteCommandCenter`).
enum PlatformMediaCommandType {
  play,
  pause,
  togglePlayPause,
  next,
  previous,
  seekTo,
  audioBecomingNoisy,
  audioInterruptionBegan,
  audioInterruptionEnded,
}

/// Command emitted on [PlatformMediaBridge.onMediaCommand].
@immutable
class PlatformMediaCommand {
  const PlatformMediaCommand(this.type, {this.positionMs});

  const PlatformMediaCommand.play() : this(PlatformMediaCommandType.play);
  const PlatformMediaCommand.pause() : this(PlatformMediaCommandType.pause);
  const PlatformMediaCommand.togglePlayPause()
      : this(PlatformMediaCommandType.togglePlayPause);
  const PlatformMediaCommand.next() : this(PlatformMediaCommandType.next);
  const PlatformMediaCommand.previous()
      : this(PlatformMediaCommandType.previous);
  const PlatformMediaCommand.seekTo(int ms)
      : this(PlatformMediaCommandType.seekTo, positionMs: ms);
  const PlatformMediaCommand.audioBecomingNoisy()
      : this(PlatformMediaCommandType.audioBecomingNoisy);
  const PlatformMediaCommand.audioInterruptionBegan()
      : this(PlatformMediaCommandType.audioInterruptionBegan);
  const PlatformMediaCommand.audioInterruptionEnded()
      : this(PlatformMediaCommandType.audioInterruptionEnded);

  final PlatformMediaCommandType type;

  /// Target playback position in milliseconds when [type] is
  /// [PlatformMediaCommandType.seekTo].
  final int? positionMs;

  static PlatformMediaCommand? fromPayload(Object? payload) {
    String? commandName;
    int? posMs;

    if (payload is String) {
      commandName = payload;
    } else if (payload is Map) {
      final rawCmd = payload['command'] ?? payload['type'];
      if (rawCmd is String) {
        commandName = rawCmd;
      }
      final rawPos = payload['positionMs'];
      if (rawPos is int) {
        posMs = rawPos;
      } else if (rawPos is num) {
        posMs = rawPos.round();
      }
    }

    if (commandName == null || commandName.isEmpty) return null;

    return switch (commandName) {
      'play' => const PlatformMediaCommand.play(),
      'pause' => const PlatformMediaCommand.pause(),
      'togglePlayPause' => const PlatformMediaCommand.togglePlayPause(),
      'next' => const PlatformMediaCommand.next(),
      'previous' => const PlatformMediaCommand.previous(),
      'seekTo' => PlatformMediaCommand.seekTo((posMs ?? 0).clamp(0, 1 << 50)),
      'audioBecomingNoisy' => const PlatformMediaCommand.audioBecomingNoisy(),
      'audioInterruptionBegan' =>
        const PlatformMediaCommand.audioInterruptionBegan(),
      'audioInterruptionEnded' =>
        const PlatformMediaCommand.audioInterruptionEnded(),
      _ => null,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlatformMediaCommand &&
        other.type == type &&
        other.positionMs == positionMs;
  }

  @override
  int get hashCode => Object.hash(type, positionMs);

  @override
  String toString() => positionMs == null
      ? 'PlatformMediaCommand($type)'
      : 'PlatformMediaCommand($type, positionMs: $positionMs)';
}

/// Battery telemetry snapshot returned by [PlatformMediaBridge.getBatteryInfo].
///
/// `level` is `0..100`, or `-1` when no battery is present or unavailable.
typedef BatteryInfo = ({int level, bool isCharging});

/// Audio or subtitle track exposed by Apple native AVPlayer EDR playback.
@immutable
class NativeEdrTrack {
  const NativeEdrTrack({
    required this.id,
    required this.title,
    this.language = '',
    this.selected = false,
  });

  final String id;
  final String title;
  final String language;
  final bool selected;

  factory NativeEdrTrack.fromMap(Map<Object?, Object?> map) {
    return NativeEdrTrack(
      id: (map['id'] ?? '').toString(),
      title: (map['title'] ?? '').toString(),
      language: (map['language'] ?? '').toString(),
      selected: map['selected'] == true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NativeEdrTrack &&
        other.id == id &&
        other.title == title &&
        other.language == language &&
        other.selected == selected;
  }

  @override
  int get hashCode => Object.hash(id, title, language, selected);
}

/// Abstract desktop window operations so [PlatformMediaBridge] desktop helpers
/// stay 100% testable without requiring an active native desktop window handle.
abstract interface class DesktopWindowAdapter {
  bool get isAvailable;
  bool get isAlwaysOnTop;
  set isAlwaysOnTop(bool value);

  bool get isFullScreen;
  set isFullScreen(bool value);

  bool get isMaximized;
  void maximize();
  void unmaximize();

  Rect get bounds;
  set bounds(Rect value);

  Size get minimumSize;
  set minimumSize(Size value);

  void setSize(Size size, {bool animate = false});
}

class _NativeDesktopWindowAdapter implements DesktopWindowAdapter {
  Window? _currentWindow() {
    if (kIsWeb || !(Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
      return null;
    }
    try {
      return WindowManager.instance.getCurrent();
    } catch (_) {
      return null;
    }
  }

  @override
  bool get isAvailable => _currentWindow() != null;

  @override
  bool get isAlwaysOnTop => _currentWindow()?.isAlwaysOnTop ?? false;

  @override
  set isAlwaysOnTop(bool value) {
    final win = _currentWindow();
    if (win != null) {
      win.isAlwaysOnTop = value;
    }
  }

  @override
  bool get isFullScreen => _currentWindow()?.isFullScreen ?? false;

  @override
  set isFullScreen(bool value) {
    final win = _currentWindow();
    if (win != null) {
      win.isFullScreen = value;
    }
  }

  @override
  bool get isMaximized => _currentWindow()?.isMaximized ?? false;

  @override
  void maximize() => _currentWindow()?.maximize();

  @override
  void unmaximize() => _currentWindow()?.unmaximize();

  @override
  Rect get bounds => _currentWindow()?.bounds.toRect() ?? Rect.zero;

  @override
  set bounds(Rect value) {
    final win = _currentWindow();
    if (win != null) {
      win.bounds = value.toNative();
    }
  }

  @override
  Size get minimumSize => _currentWindow()?.minimumSize.toSize() ?? Size.zero;

  @override
  set minimumSize(Size value) {
    final win = _currentWindow();
    if (win != null) {
      win.minimumSize = value.toNative();
    }
  }

  @override
  void setSize(Size size, {bool animate = false}) {
    final win = _currentWindow();
    if (win != null) {
      win.setSize(size.toNative(), animate);
    }
  }
}

class _SavedDesktopWindowState {
  const _SavedDesktopWindowState({
    required this.bounds,
    required this.minimumSize,
    required this.wasAlwaysOnTop,
    required this.wasMaximized,
    required this.wasFullScreen,
  });

  final Rect bounds;
  final Size minimumSize;
  final bool wasAlwaysOnTop;
  final bool wasMaximized;
  final bool wasFullScreen;
}

/// Cross-platform native player capability bridge.
///
/// Wraps `MethodChannel('com.kineo.app/platform_media')` (Android / iOS / macOS),
/// Linux sysfs battery reading, Apple EDR track queries, and desktop window
/// management via `window_manager` — with 100% graceful fallback on
/// `MissingPluginException`, unsupported platforms, and headless widget tests.
class PlatformMediaBridge {
  PlatformMediaBridge._({
    MethodChannel? channel,
    MethodChannel? edrChannel,
    DesktopWindowAdapter? desktopWindowAdapter,
    String? linuxPowerSupplyPath,
    this._isDesktopOverride,
    this._isLinuxOverride,
    this._isAppleOverride,
    this._externalUrlLauncher,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _edrChannel = edrChannel ?? const MethodChannel(edrChannelName),
        _desktopWindow = desktopWindowAdapter ?? _NativeDesktopWindowAdapter(),
        _linuxPowerSupplyPath =
            linuxPowerSupplyPath ?? '/sys/class/power_supply';

  /// Creates an isolated bridge instance for unit/widget tests.
  @visibleForTesting
  factory PlatformMediaBridge.test({
    MethodChannel? channel,
    MethodChannel? edrChannel,
    DesktopWindowAdapter? desktopWindowAdapter,
    String? linuxPowerSupplyPath,
    bool? isDesktopOverride,
    bool? isLinuxOverride,
    bool? isAppleOverride,
    Future<bool> Function(String url)? externalUrlLauncher,
  }) {
    return PlatformMediaBridge._(
      channel: channel,
      edrChannel: edrChannel,
      desktopWindowAdapter: desktopWindowAdapter,
      linuxPowerSupplyPath: linuxPowerSupplyPath,
      isDesktopOverride: isDesktopOverride,
      isLinuxOverride: isLinuxOverride,
      isAppleOverride: isAppleOverride,
      externalUrlLauncher: externalUrlLauncher,
    );
  }

  static const String channelName = 'com.kineo.app/platform_media';
  static const String edrChannelName = 'com.kineo.app/native_edr_channel';

  static const Size miniPlayerWindowSize = Size(480, 270);
  static const Size miniPlayerMinimumSize = Size(320, 180);
  static const Size defaultMinimumWindowSize = Size(960, 620);
  static const Size defaultRestoredWindowSize = Size(1280, 780);

  static const Set<String> _validNetworkTypes = {
    'wifi',
    'cellular',
    'ethernet',
    'none',
    'unknown',
  };

  /// Shared singleton instance used across the application.
  static final PlatformMediaBridge instance = PlatformMediaBridge._();

  final MethodChannel _channel;
  final MethodChannel _edrChannel;
  final DesktopWindowAdapter _desktopWindow;
  final String _linuxPowerSupplyPath;
  final bool? _isDesktopOverride;
  final bool? _isLinuxOverride;
  final bool? _isAppleOverride;
  final Future<bool> Function(String url)? _externalUrlLauncher;

  final StreamController<bool> _pipModeController =
      StreamController<bool>.broadcast();
  final StreamController<PlatformMediaCommand> _mediaCommandController =
      StreamController<PlatformMediaCommand>.broadcast();

  bool _handlerAttached = false;
  double _lastBrightness = 0.5;
  bool _isInPipMode = false;
  bool _isAlwaysOnTop = false;
  bool _isMiniPlayerMode = false;
  bool _isWakelockEnabled = false;
  bool _isBackgroundPlaybackEnabled = false;
  _SavedDesktopWindowState? _savedWindowState;

  bool get _isDesktop =>
      _isDesktopOverride ??
      (!kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux));

  bool get _isLinux => _isLinuxOverride ?? (!kIsWeb && Platform.isLinux);

  bool get _isApple =>
      _isAppleOverride ?? (!kIsWeb && (Platform.isIOS || Platform.isMacOS));

  /// Whether the platform supports AirPlay route picker.
  bool get isAirPlaySupported => _isApple;

  /// Latest known PiP state reported by the host platform.
  bool get isInPipMode => _isInPipMode;

  /// Whether desktop always-on-top mode is currently enabled via this bridge.
  bool get isAlwaysOnTop => _isAlwaysOnTop;

  /// Whether desktop compact mini-window mode is currently active.
  bool get isMiniPlayerMode => _isMiniPlayerMode;

  /// Latest wakelock flag sent to the host platform.
  bool get isWakelockEnabled => _isWakelockEnabled;

  /// Latest background playback flag sent to the host platform.
  bool get isBackgroundPlaybackEnabled => _isBackgroundPlaybackEnabled;

  void _ensureHandlerAttached() {
    if (_handlerAttached) return;
    try {
      _channel.setMethodCallHandler(handleNativeCall);
      _handlerAttached = true;
    } catch (_) {
      // Binding may not be initialized yet in pure Dart unit tests.
    }
  }

  /// Handles native -> Dart callbacks on `com.kineo.app/platform_media`.
  @visibleForTesting
  Future<dynamic> handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onPipModeChanged':
        bool? inPip;
        final args = call.arguments;
        if (args is bool) {
          inPip = args;
        } else if (args is Map && args['inPip'] is bool) {
          inPip = args['inPip'] as bool;
        }
        if (inPip != null) {
          _isInPipMode = inPip;
          if (!_pipModeController.isClosed) {
            _pipModeController.add(inPip);
          }
        }
        return null;
      case 'onMediaCommand':
        final cmd = PlatformMediaCommand.fromPayload(call.arguments);
        if (cmd != null && !_mediaCommandController.isClosed) {
          _mediaCommandController.add(cmd);
        }
        return null;
      default:
        return null;
    }
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    _ensureHandlerAttached();
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Brightness
  // ---------------------------------------------------------------------------

  /// Returns current screen/window brightness in `[0.0, 1.0]`.
  Future<double> getBrightness() async {
    final result = await _invoke<num>('getBrightness');
    if (result != null && result.isFinite) {
      final clamped = result.toDouble().clamp(0.0, 1.0);
      _lastBrightness = clamped;
      return clamped;
    }
    return _lastBrightness;
  }

  /// Sets screen/window brightness in `[0.0, 1.0]`.
  Future<void> setBrightness(double value) async {
    final clamped = value.isFinite ? value.clamp(0.0, 1.0) : 0.5;
    _lastBrightness = clamped;
    await _invoke<void>('setBrightness', <String, Object>{'value': clamped});
  }

  /// Restores system automatic/original brightness.
  Future<void> resetBrightness() async {
    await _invoke<void>('resetBrightness');
  }

  // ---------------------------------------------------------------------------
  // Battery
  // ---------------------------------------------------------------------------

  /// Returns current battery percentage (`0..100`, or `-1` when unavailable)
  /// and charging status.
  ///
  /// On Linux, reads `/sys/class/power_supply/BAT*/capacity` and `status`
  /// directly in Dart without needing a native plugin.
  Future<BatteryInfo> getBatteryInfo() async {
    if (_isLinux) {
      final linuxInfo = await _readLinuxBatteryInfo();
      if (linuxInfo != null) {
        return linuxInfo;
      }
      return (level: -1, isCharging: false);
    }

    final raw = await _invoke<Object?>('getBatteryInfo');
    if (raw is Map) {
      final rawLevel = raw['level'];
      final rawCharging = raw['isCharging'];
      int level = -1;
      if (rawLevel is int) {
        level = rawLevel < 0 ? -1 : rawLevel.clamp(0, 100);
      } else if (rawLevel is num && rawLevel.isFinite) {
        final rounded = rawLevel.round();
        level = rounded < 0 ? -1 : rounded.clamp(0, 100);
      }
      final isCharging = rawCharging == true;
      return (level: level, isCharging: isCharging);
    }
    return (level: -1, isCharging: false);
  }

  Future<BatteryInfo?> _readLinuxBatteryInfo() async {
    try {
      final root = Directory(_linuxPowerSupplyPath);
      if (!await root.exists()) return null;

      final entries = await root.list(followLinks: true).toList();
      entries.sort((a, b) => a.path.compareTo(b.path));

      Directory? batteryDir;
      for (final entity in entries) {
        if (entity is! Directory) continue;
        final name = entity.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .lastOrNull;
        if (name != null && name.toUpperCase().startsWith('BAT')) {
          batteryDir = entity;
          break;
        }
      }

      if (batteryDir == null) {
        for (final entity in entries) {
          if (entity is! Directory) continue;
          final typeFile = File('${entity.path}/type');
          if (await typeFile.exists()) {
            final typeText = (await typeFile.readAsString()).trim().toLowerCase();
            if (typeText == 'battery') {
              batteryDir = entity;
              break;
            }
          }
        }
      }

      if (batteryDir == null) return null;

      final capacityFile = File('${batteryDir.path}/capacity');
      if (!await capacityFile.exists()) return null;
      final capText = (await capacityFile.readAsString()).trim();
      final parsedCap = int.tryParse(capText);
      if (parsedCap == null) return null;
      final level = parsedCap.clamp(0, 100);

      bool isCharging = false;
      final statusFile = File('${batteryDir.path}/status');
      if (await statusFile.exists()) {
        final statusText =
            (await statusFile.readAsString()).trim().toLowerCase();
        if (statusText == 'charging' || statusText == 'full') {
          isCharging = true;
        } else if (statusText == 'unknown') {
          isCharging = await _isLinuxAcOnline(entries);
        }
      }

      return (level: level, isCharging: isCharging);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _isLinuxAcOnline(List<dynamic> entries) async {
    for (final entity in entries) {
      if (entity is! Directory) continue;
      final name = entity.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .lastOrNull
          ?.toUpperCase();
      if (name == null) continue;
      if (name.startsWith('AC') || name.startsWith('ADP')) {
        try {
          final onlineFile = File('${entity.path}/online');
          if (await onlineFile.exists()) {
            final online = (await onlineFile.readAsString()).trim();
            if (online == '1') return true;
          }
        } catch (_) {}
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Network
  // ---------------------------------------------------------------------------

  /// Returns active network transport type:
  /// `'wifi' | 'cellular' | 'ethernet' | 'none' | 'unknown'`.
  Future<String> getNetworkType() async {
    final result = await _invoke<String>('getNetworkType');
    if (result != null && _validNetworkTypes.contains(result)) {
      return result;
    }
    return 'unknown';
  }

  // ---------------------------------------------------------------------------
  // Picture-in-Picture
  // ---------------------------------------------------------------------------

  /// Returns `true` when the platform supports system Picture-in-Picture.
  Future<bool> isPipSupported() async {
    final result = await _invoke<bool>('isPipSupported');
    return result == true;
  }

  /// Requests entering native system Picture-in-Picture mode.
  Future<bool> enterPip({int aspectWidth = 16, int aspectHeight = 9}) async {
    final safeW = aspectWidth > 0 ? aspectWidth : 16;
    final safeH = aspectHeight > 0 ? aspectHeight : 9;
    final result = await _invoke<bool>(
      'enterPip',
      <String, Object>{
        'aspectWidth': safeW,
        'aspectHeight': safeH,
      },
    );
    return result == true;
  }

  /// Emits `true` when entering system PiP and `false` when exiting.
  Stream<bool> get onPipModeChanged {
    _ensureHandlerAttached();
    return _pipModeController.stream;
  }

  // ---------------------------------------------------------------------------
  // Background Playback & Wakelock
  // ---------------------------------------------------------------------------

  /// Enables/disables background audio playback configuration on mobile.
  Future<void> setBackgroundPlayback(bool enabled) async {
    _isBackgroundPlaybackEnabled = enabled;
    await _invoke<void>(
      'setBackgroundPlayback',
      <String, Object>{'enabled': enabled},
    );
  }

  /// Keeps screen awake while video is actively playing.
  Future<void> setWakelock(bool enabled) async {
    _isWakelockEnabled = enabled;
    await _invoke<void>(
      'setWakelock',
      <String, Object>{'enabled': enabled},
    );
  }

  // ---------------------------------------------------------------------------
  // System Media Session / Now Playing
  // ---------------------------------------------------------------------------

  /// Updates OS lockscreen / Control Center / Bluetooth Now Playing metadata
  /// and playback state.
  Future<void> updateNowPlaying({
    required String title,
    String artist = '',
    String album = '',
    int durationMs = 0,
    int positionMs = 0,
    bool isPlaying = false,
    double speed = 1.0,
  }) async {
    await _invoke<void>(
      'updateNowPlaying',
      <String, Object>{
        'title': title,
        'artist': artist,
        'album': album,
        'durationMs': durationMs < 0 ? 0 : durationMs,
        'positionMs': positionMs < 0 ? 0 : positionMs,
        'isPlaying': isPlaying,
        'speed': speed.isFinite ? speed.clamp(0.25, 4.0) : 1.0,
      },
    );
  }

  /// Clears OS Now Playing metadata and deactivates the media session.
  Future<void> clearNowPlaying() async {
    await _invoke<void>('clearNowPlaying');
  }

  /// Emits system media button commands, headphone-unplug events
  /// (`audioBecomingNoisy`), and audio focus interruptions.
  Stream<PlatformMediaCommand> get onMediaCommand {
    _ensureHandlerAttached();
    return _mediaCommandController.stream;
  }

  // ---------------------------------------------------------------------------
  // AirPlay (iOS / macOS)
  // ---------------------------------------------------------------------------

  /// Opens the native Apple AirPlay route picker (`AVRoutePickerView`).
  Future<bool> showAirPlayPicker() async {
    final result = await _invoke<bool>('showAirPlayPicker');
    return result == true;
  }

  // ---------------------------------------------------------------------------
  // Apple Native EDR Tracks (`com.kineo.app/native_edr_channel`)
  // ---------------------------------------------------------------------------

  /// Queries available audio and subtitle tracks on the active Apple native
  /// AVPlayer EDR item.
  Future<({List<NativeEdrTrack> audio, List<NativeEdrTrack> subtitle})>
      getEdrTracks() async {
    try {
      final raw = await _edrChannel.invokeMethod<Object?>('getTracks');
      if (raw is! Map) {
        return (
          audio: const <NativeEdrTrack>[],
          subtitle: const <NativeEdrTrack>[],
        );
      }
      List<NativeEdrTrack> parseList(Object? value) {
        if (value is! List) return const <NativeEdrTrack>[];
        final list = <NativeEdrTrack>[];
        for (final item in value) {
          if (item is Map) {
            list.add(NativeEdrTrack.fromMap(item));
          }
        }
        return list;
      }

      return (
        audio: parseList(raw['audio']),
        subtitle: parseList(raw['subtitle']),
      );
    } catch (_) {
      return (
        audio: const <NativeEdrTrack>[],
        subtitle: const <NativeEdrTrack>[],
      );
    }
  }

  /// Selects an audio track by [trackId] on the active Apple native EDR item
  /// (pass `null` or `'auto'` for automatic selection).
  Future<bool> setEdrAudioTrack(String? trackId) async {
    try {
      final res = await _edrChannel.invokeMethod<bool>(
        'setAudioTrack',
        <String, Object?>{'id': trackId},
      );
      return res == true;
    } catch (_) {
      return false;
    }
  }

  /// Selects a subtitle track by [trackId] on the active Apple native EDR item
  /// (pass `null` or `'no'` to disable subtitles).
  Future<bool> setEdrSubtitleTrack(String? trackId) async {
    try {
      final res = await _edrChannel.invokeMethod<bool>(
        'setSubtitleTrack',
        <String, Object?>{'id': trackId},
      );
      return res == true;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Desktop Window Helpers (macOS / Windows / Linux)
  // ---------------------------------------------------------------------------

  /// Pins or unpins the desktop application window above other windows.
  Future<bool> setAlwaysOnTop(bool enabled) async {
    if (!_isDesktop) return false;
    try {
      if (!_desktopWindow.isAvailable) return false;
      _desktopWindow.isAlwaysOnTop = enabled;
      _isAlwaysOnTop = enabled;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Toggles compact pinned desktop mini-player window mode (`480x270`),
  /// restoring the previous window bounds, minimum size, and pin state on exit.
  Future<bool> setMiniPlayerMode(bool enabled) async {
    if (!_isDesktop) return false;
    try {
      if (!_desktopWindow.isAvailable) return false;

      if (enabled) {
        if (_isMiniPlayerMode) {
          _desktopWindow.isAlwaysOnTop = true;
          _isAlwaysOnTop = true;
          return true;
        }

        final wasFullScreen = _desktopWindow.isFullScreen;
        final wasMaximized = _desktopWindow.isMaximized;
        final wasAlwaysOnTop = _desktopWindow.isAlwaysOnTop;
        final currentBounds = _desktopWindow.bounds;
        final currentMinSize = _desktopWindow.minimumSize;

        _savedWindowState = _SavedDesktopWindowState(
          bounds: currentBounds,
          minimumSize: currentMinSize,
          wasAlwaysOnTop: wasAlwaysOnTop,
          wasMaximized: wasMaximized,
          wasFullScreen: wasFullScreen,
        );

        if (wasFullScreen) {
          _desktopWindow.isFullScreen = false;
        }
        if (wasMaximized) {
          _desktopWindow.unmaximize();
        }

        _desktopWindow.minimumSize = miniPlayerMinimumSize;
        _desktopWindow.setSize(miniPlayerWindowSize, animate: false);
        _desktopWindow.isAlwaysOnTop = true;

        _isMiniPlayerMode = true;
        _isAlwaysOnTop = true;
        return true;
      } else {
        final saved = _savedWindowState;
        _savedWindowState = null;

        if (!_isMiniPlayerMode && saved == null) {
          return true;
        }

        final restoredMin = (saved != null &&
                saved.minimumSize.width >= 320 &&
                saved.minimumSize.height >= 200)
            ? saved.minimumSize
            : defaultMinimumWindowSize;

        _desktopWindow.minimumSize = restoredMin;

        if (saved != null &&
            saved.bounds.width >= 320 &&
            saved.bounds.height >= 200) {
          _desktopWindow.bounds = saved.bounds;
        } else {
          _desktopWindow.setSize(defaultRestoredWindowSize, animate: false);
        }

        final restoredTop = saved?.wasAlwaysOnTop ?? false;
        _desktopWindow.isAlwaysOnTop = restoredTop;

        if (saved?.wasMaximized == true) {
          _desktopWindow.maximize();
        }
        if (saved?.wasFullScreen == true) {
          _desktopWindow.isFullScreen = true;
        }

        _isMiniPlayerMode = false;
        _isAlwaysOnTop = restoredTop;
        return true;
      }
    } catch (_) {
      return false;
    }
  }

  /// Opens an external `http` / `https` URL in the host OS default browser.
  ///
  /// Uses the native `com.kineo.app/platform_media` channel on Android, iOS,
  /// and macOS, with detached desktop OS launchers on Linux / Windows / macOS
  /// fallback. Returns `false` gracefully if launching is unavailable.
  Future<bool> openExternalUrl(String url) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return false;
    }
    if (_externalUrlLauncher != null) {
      try {
        return await _externalUrlLauncher(trimmed);
      } catch (_) {
        return false;
      }
    }
    if (kIsWeb) return false;

    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      final opened = await _invoke<bool>('openUrl', <String, Object>{
        'url': trimmed,
      });
      if (opened != null) return opened;
      if (!Platform.isMacOS) return false;
    }

    try {
      if (Platform.isMacOS) {
        await Process.start(
          'open',
          [trimmed],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (Platform.isLinux) {
        await Process.start(
          'xdg-open',
          [trimmed],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (Platform.isWindows) {
        await Process.start(
          'rundll32',
          ['url.dll,FileProtocolHandler', trimmed],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// Releases stream controllers for isolated test instances.
  @visibleForTesting
  Future<void> dispose() async {
    if (_handlerAttached) {
      try {
        _channel.setMethodCallHandler(null);
      } catch (_) {}
      _handlerAttached = false;
    }
    await _pipModeController.close();
    await _mediaCommandController.close();
  }
}
