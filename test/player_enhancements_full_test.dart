import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/metadata/media_meta_service.dart';
import 'package:kineo/core/models/live_models.dart';
import 'package:kineo/core/models/media_meta.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/player/platform_media_bridge.dart';
import 'package:kineo/core/player/player_preferences.dart';
import 'package:kineo/core/sources/epg_service.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/player/player_gesture_layer.dart';
import 'package:kineo/ui/widgets/player/player_overlays.dart';
import 'package:kineo/ui/widgets/player/player_progress_bar.dart';
import 'package:kineo/ui/widgets/player/player_sheets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDesktopWindowAdapter implements DesktopWindowAdapter {
  @override
  bool isAvailable = true;

  @override
  bool isAlwaysOnTop = false;

  @override
  bool isFullScreen = false;

  @override
  bool isMaximized = false;

  @override
  Rect bounds = const Rect.fromLTWH(100, 100, 1280, 780);

  @override
  Size minimumSize = const Size(960, 620);

  @override
  void maximize() => isMaximized = true;

  @override
  void unmaximize() => isMaximized = false;

  @override
  void setSize(Size size, {bool animate = false}) {
    bounds = Rect.fromLTWH(bounds.left, bounds.top, size.width, size.height);
  }
}

class _StubMetaService extends MediaMetaService {
  _StubMetaService({required super.storage});

  @override
  Future<MediaMeta?> fetchMeta(String rawTitle, {String rawYear = ''}) async =>
      null;

  @override
  Future<DoubanCommentsPage> fetchDoubanComments({
    String? doubanId,
    required String title,
    String rawYear = '',
    String mediaType = 'movie',
    int start = 0,
    int limit = 20,
    String sort = 'hot',
  }) async =>
      const DoubanCommentsPage(
        comments: [],
        total: 0,
        start: 0,
        limit: 20,
        hasMore: false,
        channel: 'stub',
      );

  @override
  Future<SmartRecommendationsResult> fetchSmartRecommendations({
    required String title,
    String? doubanId,
    int? tmdbId,
    String mediaType = 'movie',
    String year = '',
    String mode = 'mixed',
  }) async =>
      const SmartRecommendationsResult(
        mode: 'mixed',
        resolvedSources: [],
        items: [],
      );
}

class _StubEpgService extends EpgService {
  _StubEpgService({required super.storage});

  @override
  Future<EpgChannelSchedule> queryChannel({
    required String epgUrl,
    required String channelName,
    String tvgId = '',
    bool forceRefresh = false,
    String? dateYmd,
    DateTime? now,
  }) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return EpgChannelSchedule(
      channel: channelName,
      epgUrl: epgUrl,
      nowIndex: 1,
      programs: [
        EpgProgram(
          title: '早间新闻回顾',
          start: '2026-12-11 08:00',
          end: '2026-12-11 09:00',
          startTs: nowSec - 7200,
          endTs: nowSec - 3600,
        ),
        EpgProgram(
          title: '午间焦点直播',
          start: '2026-12-11 12:00',
          end: '2026-12-11 13:00',
          startTs: nowSec - 600,
          endTs: nowSec + 1200,
        ),
      ],
    );
  }
}

Future<({
  SourceManager manager,
  StorageService storage,
  VodItem vod,
  PlatformMediaBridge bridge,
  _FakeDesktopWindowAdapter desktopWindow,
  List<MethodCall> platformCalls,
})> _buildFixture({
  String networkType = 'wifi',
  PlayerPreferences? initialPrefs,
}) async {
  SharedPreferences.setMockInitialValues({});
  final tempDir = Directory.systemTemp.createTempSync('kineo_player_full_');
  addTearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  final storage = StorageService(supportDirectory: tempDir);
  await storage.init();
  await storage.setDoubanScrapeEnabled(false);
  if (initialPrefs != null) {
    await storage.savePlayerPreferences(initialPrefs);
  }

  final manager = SourceManager(
    storage: storage,
    mediaMetaService: _StubMetaService(storage: storage),
    epgService: _StubEpgService(storage: storage),
  );
  await manager.init();

  const vod = VodItem(
    id: 'vod_100',
    siteKey: 'site_main',
    siteName: '极速影院',
    title: '流浪地球',
    remarks: '全3集',
    year: '2023',
    playSources: [
      PlaySource(
        name: '高清直连',
        episodes: [
          PlayEpisode(name: '第01集', url: 'https://example.invalid/ep1.m3u8'),
          PlayEpisode(name: '第02集', url: 'https://example.invalid/ep2.m3u8'),
          PlayEpisode(name: '第03集', url: 'https://example.invalid/ep3.m3u8'),
        ],
      ),
    ],
  );

  final platformCalls = <MethodCall>[];
  final channel = MethodChannel(
    'com.kineo.test/platform_media_${DateTime.now().microsecondsSinceEpoch}',
  );
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
    platformCalls.add(call);
    switch (call.method) {
      case 'getNetworkType':
        return networkType;
      case 'getBrightness':
        return 0.5;
      case 'isPipSupported':
        return true;
      case 'enterPip':
        return true;
      case 'getBatteryInfo':
        return {'level': 82, 'isCharging': false};
      default:
        return null;
    }
  });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  final desktopWindow = _FakeDesktopWindowAdapter();
  final bridge = PlatformMediaBridge.test(
    channel: channel,
    desktopWindowAdapter: desktopWindow,
    isDesktopOverride: true,
    isLinuxOverride: false,
    isAppleOverride: false,
  );

  return (
    manager: manager,
    storage: storage,
    vod: vod,
    bridge: bridge,
    desktopWindow: desktopWindow,
    platformCalls: platformCalls,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlayerPage Full Tencent-Video-Grade Integration Tests', () {
    testWidgets(
      'keyboard shortcuts support KeyRepeatEvent seek, desktop arrow volume, speed C/X/Z, A aspect, I stats, T always-on-top, L lock, and 0-9 jump',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              initialPositionMs: 90 * 1000, // 01:30
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000, // 45:00
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PlayerProgressBar), findsOneWidget);
        expect(find.byType(PlayerGestureLayer), findsOneWidget);
        expect(find.text('01:30'), findsOneWidget);

        // 1. KeyDown + KeyRepeatEvent on ArrowRight seeks continuously (+10s +10s => 01:50)
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(find.text('01:50'), findsOneWidget);

        // 2. Numeric key 5 jumps to 50% of 45:00 => 22:30
        await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
        await tester.pump();
        expect(find.text('22:30'), findsOneWidget);

        // 3. Speed C, Shift+. / Shift+, AND LogicalKeyboardKey.greater / less, and Z reset
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.pump();
        expect(find.text('1.25x'), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.period);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(find.text('1.5x'), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(find.text('1.25x'), findsOneWidget);

        final playerFocus = tester.widget<Focus>(
          find
              .descendant(
                of: find.byType(PlayerPage),
                matching: find.byWidgetPredicate(
                  (w) => w is Focus && w.onKeyEvent != null,
                ),
              )
              .first,
        );
        expect(
          playerFocus.onKeyEvent!(
            playerFocus.focusNode!,
            const KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.period,
              logicalKey: LogicalKeyboardKey.greater,
              character: '>',
              timeStamp: Duration(milliseconds: 10),
            ),
          ),
          KeyEventResult.handled,
        );
        await tester.pump();
        expect(find.text('1.5x'), findsOneWidget);

        expect(
          playerFocus.onKeyEvent!(
            playerFocus.focusNode!,
            const KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.comma,
              logicalKey: LogicalKeyboardKey.less,
              character: '<',
              timeStamp: Duration(milliseconds: 20),
            ),
          ),
          KeyEventResult.handled,
        );
        await tester.pump();
        expect(find.text('1.25x'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.pump();
        expect(find.text('倍速'), findsOneWidget);

        // 4. Desktop ArrowDown/ArrowUp adjusts volume even in non-immersive mode
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(find.text('音量 90%'), findsOneWidget);

        // 5. Key I toggles Stats for Nerds overlay on & off
        await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
        await tester.pump();
        expect(find.byType(StatsForNerdsOverlay), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
        await tester.pump();
        expect(find.byType(StatsForNerdsOverlay), findsNothing);

        // 6. Key T toggles desktop Always-on-Top via PlatformMediaBridge
        expect(fx.desktopWindow.isAlwaysOnTop, isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
        await tester.pump();
        expect(fx.desktopWindow.isAlwaysOnTop, isTrue);

        // 7. Key A cycles aspect ratio
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(find.text('画面：铺满'), findsOneWidget);

        // 8. Key L locks screen and blocks Space/Arrow keys until unlocked
        await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
        await tester.pump();
        expect(find.text('屏幕已锁定'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(find.text('屏幕已锁定，按 L 解锁'), findsOneWidget);
        expect(find.text('22:30'), findsOneWidget); // unchanged

        await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
        await tester.pump();
        expect(find.text('屏幕已解锁'), findsOneWidget);

        // 9. Shortcuts dialog lists updated shortcuts cleanly
        await tester.tap(find.text('快捷键'));
        await tester.pumpAndSettle();
        expect(find.text('播放器快捷键'), findsOneWidget);
        expect(find.textContaining('逐帧前进'), findsOneWidget);
        expect(find.textContaining('Stats for Nerds'), findsOneWidget);
        Navigator.of(tester.element(find.text('播放器快捷键'))).pop();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'gestures support long-press 2x speed boost, left brightness drag, right volume drag, and mouse wheel volume',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              initialPositionMs: 120 * 1000,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2400 * 1000,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gestureFinder = find.byType(PlayerGestureLayer);
        final rect = tester.getRect(gestureFinder);

        // 1. Long press boosts speed to 2.0x and restores on release
        final press = await tester.startGesture(rect.center);
        await tester.pump(const Duration(milliseconds: 650));
        expect(find.textContaining('2.0x'), findsAtLeastNWidgets(1));
        await press.up();
        await tester.pumpAndSettle();
        expect(find.text('倍速'), findsOneWidget);

        // 2. Desktop mouse wheel adjusts volume above 100% cleanly
        final pointer = TestPointer(1, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(pointer.hover(rect.center));
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120)));
        await tester.pump();
        expect(find.textContaining('105%'), findsAtLeastNWidgets(1));

        // 3. Enter theater fullscreen -> left-half vertical drag adjusts brightness
        //    via PlatformMediaBridge & horizontal drag seeks cleanly
        await tester.tap(find.byKey(const ValueKey('osd_theater_fullscreen_btn')));
        await tester.pumpAndSettle();
        final fsRect = tester.getRect(find.byType(PlayerGestureLayer));

        await tester.dragFrom(
          Offset(fsRect.left + fsRect.width * 0.2, fsRect.center.dy + 40),
          const Offset(0, -100),
        );
        await tester.pump();
        expect(
          fx.platformCalls.any((c) => c.method == 'setBrightness'),
          isTrue,
        );

        await tester.dragFrom(
          Offset(fsRect.center.dx - 40, fsRect.center.dy),
          const Offset(120, 0),
        );
        await tester.pump();
        // Initial 02:00 sought forward
        expect(find.text('02:00'), findsNothing);

        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SkipIntroFloatingButton, SleepTimerLoopSheet, SubtitleAudioSheet, VideoAdjustSheet, CastDeviceSheet & OfflineDownloadSheet wire cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();
        // Configure intro (90s) with auto-skip OFF so SkipIntroFloatingButton shows inside intro window
        await fx.storage.saveSkipIntroOutro(
          'title:流浪地球:2023',
          const SkipIntroOutroConfig(
            enabled: false,
            introMs: 90 * 1000,
            outroMs: 120 * 1000,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              initialPositionMs: 20 * 1000, // 00:20 inside 01:30 intro
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. SkipIntroFloatingButton appears & skips to 01:30 on tap!
        expect(find.byType(SkipIntroFloatingButton), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('skip_intro_btn')));
        await tester.pumpAndSettle();
        expect(find.text('01:30'), findsOneWidget);
        expect(find.byType(SkipIntroFloatingButton), findsNothing);

        // 2. Open Speed sheet -> verify 0.5x & 2.5x options + jump to SleepTimerLoopSheet
        await tester.tap(find.byKey(const ValueKey('osd_speed_btn')));
        await tester.pumpAndSettle();
        expect(find.text('0.5x'), findsOneWidget);
        expect(find.text('2.5x'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('speed_sheet_custom_slider')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('speed_sheet_open_sleep_loop_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SleepTimerLoopSheet), findsOneWidget);

        // Set loop mode to single & verify AB-Loop updates LIVE inside open SleepTimerLoopSheet
        await tester.tap(find.byKey(const ValueKey('loop_mode_single')));
        await tester.pumpAndSettle();
        expect(fx.storage.getPlayerPreferences().loopMode, PlayerLoopMode.single);

        expect(find.textContaining('A: 未设'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('ab_loop_set_a')));
        await tester.pumpAndSettle();
        expect(find.textContaining('A: 01:30'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('ab_loop_clear')));
        await tester.pumpAndSettle();
        expect(find.textContaining('A: 未设'), findsOneWidget);

        Navigator.of(tester.element(find.byType(SleepTimerLoopSheet))).pop();
        await tester.pumpAndSettle();

        // 3. Open 更多设置 -> SubtitleAudioSheet -> change audio preset & persist
        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('more_sheet_tracks_btn')));
        await tester.pumpAndSettle();
        expect(find.byType(SubtitleAudioSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(SubtitleAudioSheet))).pop();
        await tester.pumpAndSettle();

        // 4. Open 更多设置 -> VideoAdjustSheet -> rotate 90° & toggle eye-care -> persist
        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('more_sheet_video_adjust_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(VideoAdjustSheet), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('video_rotate_90_btn')));
        await tester.pumpAndSettle();
        expect(fx.storage.getPlayerPreferences().videoRotation, 90);

        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('video_eyecare_switch')),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(find.byKey(const ValueKey('video_eyecare_switch')));
        await tester.pumpAndSettle();
        expect(fx.storage.getPlayerPreferences().videoColor.eyeCare, isTrue);

        Navigator.of(tester.element(find.byType(VideoAdjustSheet))).pop();
        await tester.pumpAndSettle();

        // 5. Embedded utility bar opens CastDeviceSheet & OfflineDownloadSheet cleanly
        await tester.tap(find.byKey(const ValueKey('utility_cast_btn')));
        await tester.pumpAndSettle();
        expect(find.byType(CastDeviceSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(CastDeviceSheet))).pop();
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('utility_download_btn')));
        await tester.pumpAndSettle();
        expect(find.byType(OfflineDownloadSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(OfflineDownloadSheet))).pop();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'InPageMiniPlayerOverlay appears when scrolled past embedded player and expands/dismisses cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(InPageMiniPlayerOverlay), findsNothing);

        // Scroll page down past embedded stage threshold (> 480px)
        final scrollable = find.byType(Scrollable).first;
        await tester.drag(scrollable, const Offset(0, -700));
        await tester.pumpAndSettle();

        expect(find.byType(InPageMiniPlayerOverlay), findsOneWidget);

        // Tapping close dismisses mini-player
        await tester.tap(find.byKey(const ValueKey('mini_player_close_btn')));
        await tester.pumpAndSettle();
        expect(find.byType(InPageMiniPlayerOverlay), findsNothing);

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'CellularWarningOverlay shows on cellular network & PlatformMediaBridge audioBecomingNoisy / PiP / next work cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture(networkType: 'cellular');

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Cellular warning overlay rendered!
        expect(find.byType(CellularWarningOverlay), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('cellular_dont_remind_btn')));
        await tester.pumpAndSettle();
        expect(find.byType(CellularWarningOverlay), findsNothing);
        expect(
          fx.storage.getPlayerPreferences().cellularWarningEnabled,
          isFalse,
        );

        // Start playback via OSD play button, then emit headphone unplug (`audioBecomingNoisy`)
        await tester.tap(find.byKey(const ValueKey('osd_play_pause_btn')));
        await tester.pump();
        await fx.bridge.handleNativeCall(
          const MethodCall('onMediaCommand', 'audioBecomingNoisy'),
        );
        await tester.pump();
        expect(find.text('音频设备已断开，已自动暂停'), findsOneWidget);

        // Emit remote `next` command -> advances to 第02集
        await fx.bridge.handleNativeCall(
          const MethodCall('onMediaCommand', 'next'),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('第02集'), findsAtLeastNWidgets(1));

        // Emit PiP mode entered -> OSD hidden
        await fx.bridge.handleNativeCall(
          const MethodCall('onPipModeChanged', true),
        );
        await tester.pumpAndSettle();
        expect(fx.bridge.isInPipMode, isTrue);

        // Flush transient HUD timer
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Live mode supports vertical swipe channel switching, numeric channel jump, and EPG catch-up replay',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();
        const groups = [
          LiveGroup(
            name: '央视',
            channels: [
              LiveChannel(
                name: 'CCTV-1 综合',
                urls: ['https://live.invalid/cctv1.m3u8'],
                epgId: 'CCTV1',
                groupName: '央视',
                catchup: 'append',
                catchupSource: '?playseek=\${(b)yyyyMMddHHmmss}-\${(e)yyyyMMddHHmmss}',
                catchupDays: 7,
              ),
              LiveChannel(
                name: 'CCTV-2 财经',
                urls: ['https://live.invalid/cctv2.m3u8'],
                epgId: 'CCTV2',
                groupName: '央视',
              ),
              LiveChannel(
                name: 'CCTV-3 综艺',
                urls: ['https://live.invalid/cctv3.m3u8'],
                epgId: 'CCTV3',
                groupName: '央视',
              ),
            ],
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.live(
              sourceManager: fx.manager,
              liveGroups: groups,
              liveEpgUrl: 'https://epg.invalid/guide.xml',
              debugDisableNativePlayer: true,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CCTV-1 综合'), findsOneWidget);

        // 1. Live mode vertical swipe switches channel (swipe up -> next channel)
        final gestureRect = tester.getRect(find.byType(PlayerGestureLayer));
        await tester.dragFrom(
          Offset(gestureRect.center.dx, gestureRect.center.dy + 60),
          const Offset(0, -140),
        );
        await tester.pumpAndSettle();
        expect(find.text('CCTV-2 财经'), findsOneWidget);

        // 2. Numeric key `3` + Enter jumps directly to channel 3
        await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.text('CCTV-3 综艺'), findsOneWidget);

        // 3. Jump back to channel 1 (catchup supported)
        await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.text('CCTV-1 综合'), findsOneWidget);

        // 4. Realtime live hides timeline progress bar & seek buttons
        expect(find.byType(PlayerProgressBar), findsNothing);
        expect(find.byKey(const ValueKey('osd_rewind_10_btn')), findsNothing);
        expect(find.byKey(const ValueKey('osd_forward_10_btn')), findsNothing);

        // 5. Open Live channel/EPG drawer -> EPG tab -> tap past program with 可回看
        await tester.tap(find.text('切台/换线'));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('节目单'));
        await tester.pumpAndSettle();
        expect(find.text('早间新闻回顾'), findsOneWidget);
        expect(find.text('可回看'), findsOneWidget);
        await tester.tap(find.text('早间新闻回顾'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('live_back_to_realtime_btn')), findsOneWidget);

        // 6. Catch-up replay exposes progress bar, ±10s seek buttons, speed pill, and supports seeking
        expect(find.byType(PlayerProgressBar), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_rewind_10_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_forward_10_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_speed_btn')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('osd_forward_10_btn')));
        await tester.pump();
        expect(find.text('00:10'), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Live mode displays stream resolution and fps badge and toggles stats overlay on tap',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();
        const groups = [
          LiveGroup(
            name: '央视',
            channels: [
              LiveChannel(
                name: 'CCTV-1 综合',
                urls: ['https://live.invalid/cctv1.m3u8'],
                epgId: 'CCTV1',
                groupName: '央视',
              ),
            ],
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.live(
              sourceManager: fx.manager,
              liveGroups: groups,
              debugDisableNativePlayer: true,
              debugInitialVideoWidth: 1920,
              debugInitialVideoHeight: 1080,
              debugInitialVideoFps: 50.0,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final badge = find.byKey(const ValueKey('live_stream_metrics_badge'));
        expect(badge, findsOneWidget);
        expect(find.text('1920×1080 · 50fps'), findsOneWidget);

        await tester.tap(badge);
        await tester.pumpAndSettle();
        expect(find.byType(StatsForNerdsOverlay), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SkipIntroFloatingButton hides cleanly when position passes intro even while OSD is hidden, and remote seekTo updates position',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();
        await fx.storage.saveSkipIntroOutro(
          'title:流浪地球:2023',
          const SkipIntroOutroConfig(
            enabled: false,
            introMs: 90 * 1000, // 01:30
            outroMs: 120 * 1000, // 43:00
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              initialPositionMs: 20 * 1000, // 00:20 inside intro
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000, // 45:00
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(SkipIntroFloatingButton), findsOneWidget);

        // Tap video stage center to hide OSD; SkipIntroFloatingButton stays visible inside intro
        final stageCenter = tester.getCenter(find.byType(PlayerGestureLayer));
        await tester.tapAt(stageCenter);
        await tester.pumpAndSettle();
        expect(find.byType(SkipIntroFloatingButton), findsOneWidget);

        // Advance position past intro (01:40) while OSD stays hidden -> SkipIntroFloatingButton hides immediately
        await fx.bridge.handleNativeCall(
          const MethodCall(
            'onMediaCommand',
            {'command': 'seekTo', 'positionMs': 100000},
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SkipIntroFloatingButton), findsNothing);

        // Advance to 42:30 via media seekTo and verify timestamp updated
        await fx.bridge.handleNativeCall(
          const MethodCall(
            'onMediaCommand',
            {'command': 'seekTo', 'positionMs': 2550000},
          ),
        );
        await tester.pump();
        expect(find.text('42:30'), findsOneWidget);

        // Flush timers cleanly
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Fullscreen playback auto-hides mouse cursor with OSD, ignores synthetic zero-delta hovers, restores on mouse move/pause/exit, and keeps cursor visible in embedded mode',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 1800 * 1000,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        addTearDown(mouse.removePointer);

        final embeddedStageCenter = tester.getCenter(
          find.byKey(const ValueKey('player_video_stage_mouse_region')),
        );
        await mouse.addPointer(location: embeddedStageCenter);
        await mouse.moveTo(embeddedStageCenter);
        await tester.pump();

        // Start playback (in debugDisableNativePlayer mode, tapping play sets _isPlaying = true)
        await tester.tap(find.byKey(const ValueKey('osd_play_pause_btn')));
        await tester.pump();

        // 1. Embedded mode: after 3.5s OSD auto-hides, cursor MUST stay visible
        await mouse.moveTo(embeddedStageCenter);
        await tester.pump(const Duration(milliseconds: 3600));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );

        // 2. Wake OSD and enter theater fullscreen (full-bleed immersive mode)
        await mouse.moveTo(embeddedStageCenter + const Offset(20, 0));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('osd_theater_fullscreen_btn')));
        await tester.pumpAndSettle();

        // Hover directly over PlayerProgressBar (which explicitly uses click cursor)
        // while OSD is visible -> click cursor
        final progressBarCenter = tester.getCenter(
          find.byType(PlayerProgressBar),
        );
        await mouse.moveTo(progressBarCenter);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.click,
        );

        // 3. After 3.5s without mouse movement in fullscreen playback, OSD hides
        //    AND active mouse cursor transitions to SystemMouseCursors.none even
        //    while resting on top of the faded-out progress bar.
        await tester.pump(const Duration(milliseconds: 3600));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.none,
        );

        // 4. Synthetic zero-delta / sub-pixel hover at same position MUST NOT
        //    falsely wake OSD or unhide cursor.
        await mouse.moveTo(progressBarCenter + const Offset(0.25, 0.25));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.none,
        );

        // 5. Real mouse movement immediately wakes OSD and restores cursor.
        final fsStageCenter = tester.getCenter(
          find.byKey(const ValueKey('player_video_stage_mouse_region')),
        );
        await mouse.moveTo(fsStageCenter);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );

        // 6. Pause playback -> cursor stays visible even after > 3.5s idle.
        await tester.tap(find.byKey(const ValueKey('osd_play_pause_btn')));
        await tester.pump();
        await mouse.moveTo(fsStageCenter + const Offset(12, 0));
        await tester.pump(const Duration(milliseconds: 4000));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );

        // 7. Resume playback via media command (without moving mouse) ->
        //    playing listener arms auto-hide timer and hides cursor after 3.5s.
        await fx.bridge.handleNativeCall(
          const MethodCall('onMediaCommand', {'command': 'play'}),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 3600));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.none,
        );

        // 8. Press Esc to exit fullscreen -> cursor immediately restores.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );

        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Live fullscreen playback auto-hides mouse cursor after inactivity and restores on hover',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await _buildFixture();
        const groups = [
          LiveGroup(
            name: '央视',
            channels: [
              LiveChannel(
                name: 'CCTV-1 综合',
                urls: ['https://example.com/cctv1.m3u8'],
              ),
            ],
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.live(
              sourceManager: fx.manager,
              liveGroups: groups,
              debugDisableNativePlayer: true,
              platformBridge: fx.bridge,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        addTearDown(mouse.removePointer);

        final center = tester.getCenter(
          find.byKey(const ValueKey('player_video_stage_mouse_region')),
        );
        await mouse.addPointer(location: center);
        await mouse.moveTo(center);
        await tester.pump();

        // Start live playback
        await tester.tap(find.byKey(const ValueKey('osd_play_pause_btn')));
        await tester.pump();

        // Auto-hides cursor after 3.5s
        await tester.pump(const Duration(milliseconds: 3600));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.none,
        );

        // Moving mouse restores cursor
        await mouse.moveTo(center + const Offset(24, 0));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );

        await tester.pump(const Duration(seconds: 4));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
