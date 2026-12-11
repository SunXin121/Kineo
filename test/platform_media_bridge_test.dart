import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/player/platform_media_bridge.dart';

class _FakeDesktopWindowAdapter implements DesktopWindowAdapter {
  _FakeDesktopWindowAdapter({
    this.isAvailable = true,
    this.isAlwaysOnTop = false,
    this.isFullScreen = false,
    this.isMaximized = false,
    this.bounds = const Rect.fromLTWH(100, 80, 1280, 780),
    this.minimumSize = const Size(960, 620),
  });

  @override
  bool isAvailable;

  @override
  bool isAlwaysOnTop;

  @override
  bool isFullScreen;

  @override
  bool isMaximized;

  @override
  Rect bounds;

  @override
  Size minimumSize;

  final List<String> ops = [];

  @override
  void maximize() {
    isMaximized = true;
    ops.add('maximize');
  }

  @override
  void unmaximize() {
    isMaximized = false;
    ops.add('unmaximize');
  }

  @override
  void setSize(Size size, {bool animate = false}) {
    bounds = Rect.fromLTWH(bounds.left, bounds.top, size.width, size.height);
    ops.add('setSize(${size.width.toInt()}x${size.height.toInt()})');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const mediaChannel = MethodChannel(PlatformMediaBridge.channelName);
  const edrChannel = MethodChannel(PlatformMediaBridge.edrChannelName);

  void clearMockHandlers() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(edrChannel, null);
  }

  tearDown(clearMockHandlers);

  group('PlatformMediaBridge graceful fallbacks (MissingPluginException)', () {
    test('all APIs degrade safely without throwing when no plugin exists',
        () async {
      final unavailableWin = _FakeDesktopWindowAdapter(isAvailable: false);
      final bridge = PlatformMediaBridge.test(
        desktopWindowAdapter: unavailableWin,
        isDesktopOverride: false,
        isLinuxOverride: false,
        isAppleOverride: false,
      );
      addTearDown(bridge.dispose);

      expect(await bridge.getBrightness(), 0.5);
      await bridge.setBrightness(0.75);
      expect(await bridge.getBrightness(), 0.75);
      await bridge.resetBrightness();

      final battery = await bridge.getBatteryInfo();
      expect(battery.level, -1);
      expect(battery.isCharging, isFalse);

      expect(await bridge.getNetworkType(), 'unknown');
      expect(await bridge.isPipSupported(), isFalse);
      expect(await bridge.enterPip(), isFalse);

      await bridge.setBackgroundPlayback(true);
      expect(bridge.isBackgroundPlaybackEnabled, isTrue);

      await bridge.setWakelock(true);
      expect(bridge.isWakelockEnabled, isTrue);

      await bridge.updateNowPlaying(
        title: 'Test Movie',
        artist: 'Director',
        durationMs: 60000,
        positionMs: 12000,
        isPlaying: true,
        speed: 1.5,
      );
      await bridge.clearNowPlaying();

      expect(await bridge.showAirPlayPicker(), isFalse);
      expect(bridge.isAirPlaySupported, isFalse);

      final edrTracks = await bridge.getEdrTracks();
      expect(edrTracks.audio, isEmpty);
      expect(edrTracks.subtitle, isEmpty);
      expect(await bridge.setEdrAudioTrack('0'), isFalse);
      expect(await bridge.setEdrSubtitleTrack('0'), isFalse);

      expect(await bridge.setAlwaysOnTop(true), isFalse);
      expect(await bridge.setMiniPlayerMode(true), isFalse);
    });
  });

  group('PlatformMediaBridge MethodChannel forwarding', () {
    test('invokes native methods with sanitized arguments and parses results',
        () async {
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'getBrightness' => 0.68,
          'getBatteryInfo' => <String, Object>{
              'level': 83,
              'isCharging': true,
            },
          'getNetworkType' => 'cellular',
          'isPipSupported' => true,
          'enterPip' => true,
          'showAirPlayPicker' => true,
          _ => null,
        };
      });

      final bridge = PlatformMediaBridge.test(
        isLinuxOverride: false,
        isAppleOverride: true,
      );
      addTearDown(bridge.dispose);

      expect(await bridge.getBrightness(), closeTo(0.68, 1e-6));

      await bridge.setBrightness(1.4);
      await bridge.setBrightness(-0.2);
      await bridge.resetBrightness();

      final battery = await bridge.getBatteryInfo();
      expect(battery, (level: 83, isCharging: true));

      expect(await bridge.getNetworkType(), 'cellular');
      expect(await bridge.isPipSupported(), isTrue);
      expect(
        await bridge.enterPip(aspectWidth: 21, aspectHeight: 9),
        isTrue,
      );
      expect(
        await bridge.enterPip(aspectWidth: 0, aspectHeight: -5),
        isTrue,
      );

      await bridge.setBackgroundPlayback(true);
      await bridge.setWakelock(true);
      await bridge.updateNowPlaying(
        title: 'Dune',
        artist: 'Hans Zimmer',
        album: 'Sci-Fi',
        durationMs: -10,
        positionMs: 45000,
        isPlaying: true,
        speed: 9.0,
      );
      await bridge.clearNowPlaying();
      expect(await bridge.showAirPlayPicker(), isTrue);
      expect(bridge.isAirPlaySupported, isTrue);

      final setBrightCalls =
          calls.where((c) => c.method == 'setBrightness').toList();
      expect(setBrightCalls[0].arguments, {'value': 1.0});
      expect(setBrightCalls[1].arguments, {'value': 0.0});

      final pipCalls = calls.where((c) => c.method == 'enterPip').toList();
      expect(pipCalls[0].arguments, {'aspectWidth': 21, 'aspectHeight': 9});
      expect(pipCalls[1].arguments, {'aspectWidth': 16, 'aspectHeight': 9});

      final nowPlayingCall =
          calls.firstWhere((c) => c.method == 'updateNowPlaying');
      expect(nowPlayingCall.arguments, {
        'title': 'Dune',
        'artist': 'Hans Zimmer',
        'album': 'Sci-Fi',
        'durationMs': 0,
        'positionMs': 45000,
        'isPlaying': true,
        'speed': 4.0,
      });
    });

    test('sanitizes unexpected network type strings to unknown', () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        if (call.method == 'getNetworkType') return 'satellite-5g';
        return null;
      });

      final bridge = PlatformMediaBridge.test(isLinuxOverride: false);
      addTearDown(bridge.dispose);

      expect(await bridge.getNetworkType(), 'unknown');
    });

    test('handles Apple EDR track query and selection over native_edr_channel',
        () async {
      final edrCalls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(edrChannel, (call) async {
        edrCalls.add(call);
        return switch (call.method) {
          'getTracks' => <String, Object>{
              'audio': [
                {
                  'id': '0',
                  'title': 'English Atmos',
                  'language': 'en',
                  'selected': true,
                },
                {
                  'id': '1',
                  'title': 'Mandarin',
                  'language': 'zh-Hans',
                  'selected': false,
                },
              ],
              'subtitle': [
                {
                  'id': '0',
                  'title': '简体中文',
                  'language': 'zh-Hans',
                  'selected': true,
                },
              ],
            },
          'setAudioTrack' => true,
          'setSubtitleTrack' => true,
          _ => null,
        };
      });

      final bridge = PlatformMediaBridge.test(isAppleOverride: true);
      addTearDown(bridge.dispose);

      final tracks = await bridge.getEdrTracks();
      expect(tracks.audio.length, 2);
      expect(tracks.audio[0].title, 'English Atmos');
      expect(tracks.audio[0].selected, isTrue);
      expect(tracks.audio[1].language, 'zh-Hans');
      expect(tracks.subtitle.length, 1);
      expect(tracks.subtitle[0].title, '简体中文');

      expect(await bridge.setEdrAudioTrack('1'), isTrue);
      expect(await bridge.setEdrSubtitleTrack('no'), isTrue);
      expect(edrCalls[1].arguments, {'id': '1'});
      expect(edrCalls[2].arguments, {'id': 'no'});
    });
  });

  group('PlatformMediaBridge native -> Dart event streams', () {
    test('delivers onPipModeChanged and all PlatformMediaCommand events',
        () async {
      final bridge = PlatformMediaBridge.test();
      addTearDown(bridge.dispose);

      final pipEvents = <bool>[];
      final cmdEvents = <PlatformMediaCommand>[];
      final pipSub = bridge.onPipModeChanged.listen(pipEvents.add);
      final cmdSub = bridge.onMediaCommand.listen(cmdEvents.add);
      addTearDown(() async {
        await pipSub.cancel();
        await cmdSub.cancel();
      });

      const codec = StandardMethodCodec();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      Future<void> sendNative(String method, Object? args) async {
        final data = codec.encodeMethodCall(MethodCall(method, args));
        await messenger.handlePlatformMessage(
          PlatformMediaBridge.channelName,
          data,
          (_) {},
        );
      }

      await sendNative('onPipModeChanged', true);
      await sendNative('onPipModeChanged', {'inPip': false});
      expect(bridge.isInPipMode, isFalse);

      await sendNative('onMediaCommand', 'play');
      await sendNative('onMediaCommand', {'command': 'pause'});
      await sendNative('onMediaCommand', {'command': 'togglePlayPause'});
      await sendNative('onMediaCommand', {'command': 'next'});
      await sendNative('onMediaCommand', {'command': 'previous'});
      await sendNative(
        'onMediaCommand',
        {'command': 'seekTo', 'positionMs': 91500},
      );
      await sendNative('onMediaCommand', {'command': 'audioBecomingNoisy'});
      await sendNative('onMediaCommand', {'command': 'audioInterruptionBegan'});
      await sendNative('onMediaCommand', {'command': 'audioInterruptionEnded'});
      await sendNative('onMediaCommand', {'command': 'unknownIgnored'});

      await Future<void>.delayed(Duration.zero);

      expect(pipEvents, [true, false]);
      expect(cmdEvents, const [
        PlatformMediaCommand.play(),
        PlatformMediaCommand.pause(),
        PlatformMediaCommand.togglePlayPause(),
        PlatformMediaCommand.next(),
        PlatformMediaCommand.previous(),
        PlatformMediaCommand.seekTo(91500),
        PlatformMediaCommand.audioBecomingNoisy(),
        PlatformMediaCommand.audioInterruptionBegan(),
        PlatformMediaCommand.audioInterruptionEnded(),
      ]);
    });
  });

  group('PlatformMediaBridge Linux sysfs battery reading', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('kineo_power_supply_');
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('reads BAT0 capacity and charging status directly from sysfs',
        () async {
      final bat0 = await Directory('${tempRoot.path}/BAT0').create();
      await File('${bat0.path}/capacity').writeAsString('84\n');
      await File('${bat0.path}/status').writeAsString('Charging\n');

      final bridge = PlatformMediaBridge.test(
        linuxPowerSupplyPath: tempRoot.path,
        isLinuxOverride: true,
      );
      addTearDown(bridge.dispose);

      expect(await bridge.getBatteryInfo(), (level: 84, isCharging: true));

      await File('${bat0.path}/capacity').writeAsString('41\n');
      await File('${bat0.path}/status').writeAsString('Discharging\n');
      expect(await bridge.getBatteryInfo(), (level: 41, isCharging: false));

      await File('${bat0.path}/capacity').writeAsString('100\n');
      await File('${bat0.path}/status').writeAsString('Full\n');
      expect(await bridge.getBatteryInfo(), (level: 100, isCharging: true));
    });

    test('falls back to AC online when battery status is Unknown', () async {
      final bat1 = await Directory('${tempRoot.path}/BAT1').create();
      await File('${bat1.path}/capacity').writeAsString('95\n');
      await File('${bat1.path}/status').writeAsString('Unknown\n');
      final ac = await Directory('${tempRoot.path}/AC0').create();
      await File('${ac.path}/online').writeAsString('1\n');

      final bridge = PlatformMediaBridge.test(
        linuxPowerSupplyPath: tempRoot.path,
        isLinuxOverride: true,
      );
      addTearDown(bridge.dispose);

      expect(await bridge.getBatteryInfo(), (level: 95, isCharging: true));
    });

    test('returns unavailable (-1, false) on desktop Linux without battery',
        () async {
      final bridge = PlatformMediaBridge.test(
        linuxPowerSupplyPath: tempRoot.path,
        isLinuxOverride: true,
      );
      addTearDown(bridge.dispose);

      expect(await bridge.getBatteryInfo(), (level: -1, isCharging: false));
    });
  });

  group('PlatformMediaBridge desktop window helpers', () {
    test('setAlwaysOnTop updates window state on desktop', () async {
      final fakeWin = _FakeDesktopWindowAdapter();
      final bridge = PlatformMediaBridge.test(
        desktopWindowAdapter: fakeWin,
        isDesktopOverride: true,
      );
      addTearDown(bridge.dispose);

      expect(await bridge.setAlwaysOnTop(true), isTrue);
      expect(fakeWin.isAlwaysOnTop, isTrue);
      expect(bridge.isAlwaysOnTop, isTrue);

      expect(await bridge.setAlwaysOnTop(false), isTrue);
      expect(fakeWin.isAlwaysOnTop, isFalse);
      expect(bridge.isAlwaysOnTop, isFalse);
    });

    test('setMiniPlayerMode resizes to 480x270 pinned and restores full state',
        () async {
      const originalBounds = Rect.fromLTWH(120, 90, 1440, 860);
      const originalMinSize = Size(960, 620);
      final fakeWin = _FakeDesktopWindowAdapter(
        bounds: originalBounds,
        minimumSize: originalMinSize,
        isAlwaysOnTop: false,
        isMaximized: true,
      );
      final bridge = PlatformMediaBridge.test(
        desktopWindowAdapter: fakeWin,
        isDesktopOverride: true,
      );
      addTearDown(bridge.dispose);

      // Enter mini-player mode
      expect(await bridge.setMiniPlayerMode(true), isTrue);
      expect(bridge.isMiniPlayerMode, isTrue);
      expect(fakeWin.isMaximized, isFalse);
      expect(fakeWin.isAlwaysOnTop, isTrue);
      expect(fakeWin.minimumSize, PlatformMediaBridge.miniPlayerMinimumSize);
      expect(fakeWin.bounds.size, PlatformMediaBridge.miniPlayerWindowSize);

      // Re-entering while already active preserves original saved snapshot
      expect(await bridge.setMiniPlayerMode(true), isTrue);
      expect(fakeWin.bounds.size, PlatformMediaBridge.miniPlayerWindowSize);

      // Exit mini-player mode -> restores original bounds, minSize, maximized, pin
      expect(await bridge.setMiniPlayerMode(false), isTrue);
      expect(bridge.isMiniPlayerMode, isFalse);
      expect(fakeWin.minimumSize, originalMinSize);
      expect(fakeWin.bounds, originalBounds);
      expect(fakeWin.isAlwaysOnTop, isFalse);
      expect(fakeWin.isMaximized, isTrue);
    });

    test('setMiniPlayerMode exits fullscreen on enter and restores on exit',
        () async {
      final fakeWin = _FakeDesktopWindowAdapter(isFullScreen: true);
      final bridge = PlatformMediaBridge.test(
        desktopWindowAdapter: fakeWin,
        isDesktopOverride: true,
      );
      addTearDown(bridge.dispose);

      expect(await bridge.setMiniPlayerMode(true), isTrue);
      expect(fakeWin.isFullScreen, isFalse);
      expect(fakeWin.bounds.size, PlatformMediaBridge.miniPlayerWindowSize);

      expect(await bridge.setMiniPlayerMode(false), isTrue);
      expect(fakeWin.isFullScreen, isTrue);
    });
  });
}
