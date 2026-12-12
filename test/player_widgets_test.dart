import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/danmaku/danmaku_models.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/player/cast_service.dart';
import 'package:kineo/core/player/download_manager.dart';
import 'package:kineo/core/player/player_preferences.dart';
import 'package:kineo/core/player/player_utils.dart';
import 'package:kineo/core/player/subtitle_service.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/danmaku_canvas.dart';
import 'package:kineo/ui/widgets/player/player_gesture_layer.dart';
import 'package:kineo/ui/widgets/player/player_overlays.dart';
import 'package:kineo/ui/widgets/player/player_progress_bar.dart';
import 'package:kineo/ui/widgets/player/player_sheets.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrapApp(
  Widget child, {
  Size surfaceSize = const Size(1000, 600),
  bool lightTheme = false,
}) {
  return MaterialApp(
    theme: lightTheme ? KineoTheme.light() : KineoTheme.dark(),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: surfaceSize.width,
          height: surfaceSize.height,
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  group('DanmakuCanvas subtitle protection & tap-to-block', () {
    test('protectSubtitleBottom reserves bottom ~16% for scroll and bottom-fixed items',
        () {
      const height = 1000.0;
      const width = 1600.0;
      final items = <DanmakuRenderItem>[
        for (var i = 0; i < 30; i++)
          DanmakuRenderItem(
            t: 1.0,
            m: 1,
            c: 0xFFFFFF,
            s: '滚动弹幕测试第$i条',
          ),
        const DanmakuRenderItem(t: 1.0, m: 4, c: 0xFFFF00, s: '底部固定弹幕'),
      ];
      final settings = DanmakuSettings.defaults.copyWith(
        displayArea: 1.0,
        displayPosition: 'bottom',
      );

      final unprotected = DanmakuLayoutEngine.layout(
        items: items,
        width: width,
        height: height,
        settings: settings,
        protectSubtitleBottom: false,
      );
      final protectedLayout = DanmakuLayoutEngine.layout(
        items: items,
        width: width,
        height: height,
        settings: settings,
        protectSubtitleBottom: true,
      );

      expect(protectedLayout.placed, isNotEmpty);
      final protectedCeilingY = height * 0.84 + 0.5;
      for (final p in protectedLayout.placed) {
        final bottomEdge = p.y + protectedLayout.lineHeight * 0.5;
        expect(
          bottomEdge,
          lessThanOrEqualTo(protectedCeilingY),
          reason:
              'Item "${p.item.s}" (mode=${p.item.m}) encroached subtitle zone: bottomEdge=$bottomEdge > $protectedCeilingY',
        );
      }

      // Unprotected bottom-fixed comment sits below 84% height (closer to bottom).
      final unprotectedBottom = unprotected.placed.firstWhere((p) => p.isFixed);
      final protectedBottom =
          protectedLayout.placed.firstWhere((p) => p.isFixed);
      expect(protectedBottom.y, lessThan(unprotectedBottom.y));
    });

    testWidgets(
      'onTapDanmaku hits active comment and passes empty-area taps through to OSD',
      (tester) async {
        var osdTapCount = 0;
        DanmakuRenderItem? tappedItem;
        Offset? tappedPos;
        final controller = DanmakuCanvasController();

        const items = [
          DanmakuRenderItem(t: 5.0, m: 5, c: 0xFF3366, s: '顶部剧透弹幕测试'),
        ];

        await tester.pumpWidget(
          _wrapApp(
            Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  key: const ValueKey('underlying_osd_tap'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => osdTapCount++,
                  child: const ColoredBox(color: Colors.black),
                ),
                DanmakuCanvas(
                  items: items,
                  settings: DanmakuSettings.defaults,
                  positionSec: 6.0,
                  isPlaying: false,
                  speed: 1.0,
                  visible: true,
                  controller: controller,
                  onTapDanmaku: (item, pos) {
                    tappedItem = item;
                    tappedPos = pos;
                  },
                ),
              ],
            ),
            surfaceSize: const Size(800, 450),
          ),
        );
        await tester.pump();

        final canvasRect = tester.getRect(find.byType(DanmakuCanvas));

        // Top-center where mode=5 fixed danmaku sits:
        final commentLocal = Offset(canvasRect.width * 0.5, 22);
        expect(controller.hitTest(commentLocal)?.s, '顶部剧透弹幕测试');

        await tester.tapAt(canvasRect.topLeft + commentLocal);
        await tester.pump();
        expect(tappedItem?.s, '顶部剧透弹幕测试');
        expect(tappedPos, isNotNull);
        expect(osdTapCount, 0);

        // Empty bottom-left area should NOT be stolen by DanmakuCanvas:
        final emptyLocal = Offset(40, canvasRect.height - 40);
        expect(controller.hitTest(emptyLocal), isNull);
        await tester.tapAt(canvasRect.topLeft + emptyLocal);
        await tester.pump();
        expect(osdTapCount, 1);
      },
    );

    testWidgets('DanmakuQuickActionPopover supports copy, exact block, and keyword block',
        (tester) async {
      String? copied;
      String? blockedExact;
      String? blockedKeyword;

      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: SizedBox(
              width: 280,
              child: DanmakuQuickActionPopover(
                item: const DanmakuRenderItem(
                  t: 10.0,
                  m: 1,
                  c: 0x00FFAA,
                  s: '剧透警告：主角最后赢了',
                ),
                onCopy: (v) => copied = v,
                onBlockExact: (v) => blockedExact = v,
                onBlockKeyword: (v) => blockedKeyword = v,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('danmaku_popover_copy')));
      await tester.pump();
      expect(copied, '剧透警告：主角最后赢了');

      await tester
          .tap(find.byKey(const ValueKey('danmaku_popover_block_exact')));
      await tester.pump();
      expect(blockedExact, '剧透警告：主角最后赢了');

      await tester
          .tap(find.byKey(const ValueKey('danmaku_popover_block_keyword')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('danmaku_popover_keyword_input')),
        '剧透警告',
      );
      await tester
          .tap(find.byKey(const ValueKey('danmaku_popover_confirm_keyword')));
      await tester.pump();
      expect(blockedKeyword, '剧透警告');
    });
  });

  group('PlayerGestureLayer gestures, wheel, pinch & screen lock', () {
    testWidgets('tap toggles OSD when unlocked; locked blocks gestures & flashes lock button',
        (tester) async {
      var osdToggles = 0;
      var seekDeltas = <int>[];
      var lockToggles = 0;

      await tester.pumpWidget(
        _wrapApp(
          PlayerGestureLayer(
            isLocked: false,
            isLiveMode: false,
            isDesktop: false,
            osdVisible: true,
            showLockButton: true,
            currentPosition: const Duration(minutes: 5),
            totalDuration: const Duration(minutes: 30),
            currentBrightness: 0.5,
            currentVolume: 100.0,
            onTapToggleOsd: () => osdToggles++,
            onSeekRelative: seekDeltas.add,
            onToggleLock: () => lockToggles++,
          ),
          surfaceSize: const Size(800, 450),
        ),
      );

      final rect = tester.getRect(find.byType(PlayerGestureLayer));
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 350));
      expect(osdToggles, 1);

      // Tap lock button
      await tester.tap(find.byKey(const ValueKey('player_screen_lock_btn')));
      await tester.pump();
      expect(lockToggles, 1);

      // Rebuild locked
      await tester.pumpWidget(
        _wrapApp(
          PlayerGestureLayer(
            isLocked: true,
            isLiveMode: false,
            isDesktop: false,
            osdVisible: false,
            showLockButton: true,
            currentPosition: const Duration(minutes: 5),
            totalDuration: const Duration(minutes: 30),
            currentBrightness: 0.5,
            currentVolume: 100.0,
            onTapToggleOsd: () => osdToggles++,
            onSeekRelative: seekDeltas.add,
            onToggleLock: () => lockToggles++,
          ),
          surfaceSize: const Size(800, 450),
        ),
      );

      // Tapping locked stage must NOT toggle OSD and must keep lock button flashed.
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 350));
      expect(osdToggles, 1);
      expect(
        find.byKey(const ValueKey('player_screen_lock_btn')),
        findsOneWidget,
      );

      // Advance past 3s flash timer so no pending timers remain.
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('double-tap left/right seeks -10/+10 and center toggles play or fullscreen',
        (tester) async {
      final seekDeltas = <int>[];
      var playToggles = 0;
      var fsToggles = 0;

      await tester.pumpWidget(
        _wrapApp(
          PlayerGestureLayer(
            isLocked: false,
            isLiveMode: false,
            isDesktop: false,
            osdVisible: false,
            currentPosition: const Duration(minutes: 5),
            totalDuration: const Duration(minutes: 30),
            currentBrightness: 0.5,
            currentVolume: 80.0,
            onSeekRelative: seekDeltas.add,
            onTogglePlayPause: () => playToggles++,
            onToggleFullscreen: () => fsToggles++,
          ),
          surfaceSize: const Size(800, 450),
        ),
      );

      final rect = tester.getRect(find.byType(PlayerGestureLayer));

      // Double tap left 30% -> -10s
      final leftPt = Offset(rect.left + 80, rect.center.dy);
      await tester.tapAt(leftPt);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(leftPt);
      await tester.pump(const Duration(milliseconds: 100));
      expect(seekDeltas, [-10]);
      expect(
        find.byKey(const ValueKey('gesture_double_tap_badge')),
        findsOneWidget,
      );

      // Double tap right 30% -> +10s
      final rightPt = Offset(rect.right - 80, rect.center.dy);
      await tester.tapAt(rightPt);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(rightPt);
      await tester.pump(const Duration(milliseconds: 100));
      expect(seekDeltas, [-10, 10]);

      // Double tap center on mobile -> play/pause
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 100));
      expect(playToggles, 1);
      expect(fsToggles, 0);

      // Rebuild in desktop mode -> center double tap toggles fullscreen
      await tester.pumpWidget(
        _wrapApp(
          PlayerGestureLayer(
            isLocked: false,
            isLiveMode: false,
            isDesktop: true,
            osdVisible: false,
            currentPosition: const Duration(minutes: 5),
            totalDuration: const Duration(minutes: 30),
            currentBrightness: 0.5,
            currentVolume: 80.0,
            onSeekRelative: seekDeltas.add,
            onTogglePlayPause: () => playToggles++,
            onToggleFullscreen: () => fsToggles++,
          ),
          surfaceSize: const Size(800, 450),
        ),
      );

      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fsToggles, 1);

      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('long-press holds speed boost with animated pill and ends cleanly',
        (tester) async {
      double? boostedSpeed;
      var boostEnded = 0;

      await tester.pumpWidget(
        _wrapApp(
          PlayerGestureLayer(
            isLocked: false,
            isLiveMode: false,
            isDesktop: false,
            osdVisible: false,
            longPressSpeed: 3.0,
            currentPosition: const Duration(minutes: 2),
            totalDuration: const Duration(minutes: 20),
            currentBrightness: 0.5,
            currentVolume: 100.0,
            onLongPressSpeedStart: (s) => boostedSpeed = s,
            onLongPressSpeedEnd: () => boostEnded++,
          ),
          surfaceSize: const Size(800, 450),
        ),
      );

      final rect = tester.getRect(find.byType(PlayerGestureLayer));
      final gesture = await tester.startGesture(rect.center);
      await tester.pump(const Duration(milliseconds: 650));

      expect(boostedSpeed, 3.0);
      expect(
        find.byKey(const ValueKey('gesture_speed_boost_pill')),
        findsOneWidget,
      );
      expect(find.textContaining('3.0x 倍速快进中'), findsOneWidget);

      await gesture.up();
      await tester.pump();
      expect(boostEnded, 1);
      expect(
        find.byKey(const ValueKey('gesture_speed_boost_pill')),
        findsNothing,
      );
    });

    testWidgets(
      'horizontal seek drag, left brightness drag, right volume drag & wheel work',
      (tester) async {
        Duration? finalSeek;
        final brightnessLog = <double>[];
        final volumeLog = <double>[];

        await tester.pumpWidget(
          _wrapApp(
            PlayerGestureLayer(
              isLocked: false,
              isLiveMode: false,
              isDesktop: true,
              osdVisible: false,
              currentPosition: const Duration(minutes: 5),
              totalDuration: const Duration(minutes: 30),
              currentBrightness: 0.5,
              currentVolume: 100.0,
              maxVolume: 200.0,
              onHorizontalSeekEnd: (d) => finalSeek = d,
              onBrightnessChanged: brightnessLog.add,
              onVolumeChanged: volumeLog.add,
              chapterLabelBuilder: (_) => '第二章 决战',
            ),
            surfaceSize: const Size(800, 450),
          ),
        );

        final rect = tester.getRect(find.byType(PlayerGestureLayer));

        // 1. Horizontal seek drag right (2 steps so ScaleGestureRecognizer wins
        //    arena on step 1 and fires onScaleUpdate on step 2, like real touch).
        final seekGesture = await tester.startGesture(rect.center);
        await seekGesture.moveBy(const Offset(24, 0));
        await tester.pump();
        await seekGesture.moveBy(const Offset(160, 0));
        await tester.pump();
        expect(find.byKey(const ValueKey('gesture_seek_hud')), findsOneWidget);
        expect(find.text('第二章 决战'), findsOneWidget);
        await seekGesture.up();
        await tester.pump();
        expect(finalSeek, isNotNull);
        expect(finalSeek!.inSeconds, greaterThan(300));

        // 2. Left-half vertical drag up -> brightness increases
        final leftPt = Offset(rect.left + 120, rect.center.dy);
        final bGesture = await tester.startGesture(leftPt);
        await bGesture.moveBy(const Offset(0, -24));
        await tester.pump();
        await bGesture.moveBy(const Offset(0, -100));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('gesture_brightness_hud')),
          findsOneWidget,
        );
        expect(brightnessLog, isNotEmpty);
        expect(brightnessLog.last, greaterThan(0.5));
        await bGesture.up();
        await tester.pump(const Duration(seconds: 1));

        // 3. Right-half vertical drag up -> volume increases beyond 100%
        final rightPt = Offset(rect.right - 120, rect.center.dy);
        final vGesture = await tester.startGesture(rightPt);
        await vGesture.moveBy(const Offset(0, -24));
        await tester.pump();
        await vGesture.moveBy(const Offset(0, -120));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('gesture_volume_hud')),
          findsOneWidget,
        );
        expect(volumeLog, isNotEmpty);
        expect(volumeLog.last, greaterThan(100.0));
        await vGesture.up();
        await tester.pump(const Duration(seconds: 1));

        // 4. Desktop mouse wheel scroll up -> increases volume
        final beforeWheel = volumeLog.length;
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: rect.center,
            scrollDelta: const Offset(0, -40),
          ),
        );
        await tester.pump();
        expect(volumeLog.length, greaterThan(beforeWheel));
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets('live mode vertical swipe triggers channel delta & zoom reset badge works',
        (tester) async {
      final deltas = <int>[];
      double? resetZoom;

      await tester.pumpWidget(
        _wrapApp(
          PlayerGestureLayer(
            isLocked: false,
            isLiveMode: true,
            isDesktop: false,
            osdVisible: false,
            currentPosition: Duration.zero,
            totalDuration: Duration.zero,
            currentBrightness: 0.5,
            currentVolume: 80.0,
            currentZoom: 1.5,
            onSwipeChannelDelta: deltas.add,
            onZoomChanged: (z) => resetZoom = z,
          ),
          surfaceSize: const Size(800, 450),
        ),
      );

      final rect = tester.getRect(find.byType(PlayerGestureLayer));
      await tester.dragFrom(rect.center, const Offset(0, -120));
      await tester.pump();
      expect(deltas, [1]);

      await tester.dragFrom(rect.center, const Offset(0, 120));
      await tester.pump();
      expect(deltas, [1, -1]);

      // Tap floating zoom badge -> resets to 1.0
      await tester.tap(find.byKey(const ValueKey('gesture_zoom_reset_badge')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(resetZoom, 1.0);
    });
  });

  group('PlayerProgressBar buffered track, markers, heatmap & preview bubble', () {
    testWidgets('renders markers, supports ValueListenable, tap-to-seek, drag & hover preview',
        (tester) async {
      final posNotifier = ValueNotifier<Duration>(const Duration(minutes: 2));
      final bufNotifier = ValueNotifier<Duration>(const Duration(minutes: 6));
      addTearDown(posNotifier.dispose);
      addTearDown(bufNotifier.dispose);

      Duration? seekEnded;
      final seekUpdates = <Duration>[];

      await tester.pumpWidget(
        _wrapApp(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 60),
            child: PlayerProgressBar(
              duration: const Duration(minutes: 10),
              positionListenable: posNotifier,
              bufferedListenable: bufNotifier,
              skipConfig: const SkipIntroOutroConfig(
                enabled: true,
                introMs: 90000,
                outroMs: 60000,
              ),
              chapters: const [
                PlayerChapter(index: 0, title: '序幕', start: Duration.zero),
                PlayerChapter(
                  index: 1,
                  title: '高潮对决',
                  start: Duration(minutes: 5),
                ),
              ],
              abLoopStart: const Duration(minutes: 3),
              abLoopEnd: const Duration(minutes: 4),
              heatmapData: const DanmakuHeatmapData(
                buckets: [0.2, 0.5, 0.9, 0.4],
                rawCounts: [4, 12, 25, 8],
                maxCount: 25,
                durationSec: 600,
              ),
              onSeekUpdate: seekUpdates.add,
              onSeekEnd: (d) => seekEnded = d,
            ),
          ),
          surfaceSize: const Size(800, 300),
        ),
      );

      expect(find.text('02:00'), findsOneWidget);
      expect(find.text('10:00'), findsOneWidget);

      // Reactive listenable update
      posNotifier.value = const Duration(minutes: 3, seconds: 15);
      await tester.pump();
      expect(find.text('03:15'), findsOneWidget);

      // Tap track around 50% -> ~05:00
      final trackRect =
          tester.getRect(find.byKey(const ValueKey('player_progress_track')));
      await tester.tapAt(trackRect.center);
      await tester.pump();
      expect(seekEnded, isNotNull);
      expect(seekEnded!.inSeconds, closeTo(300, 15));

      // Drag along track shows preview bubble with chapter title
      final drag = await tester.startGesture(
        Offset(trackRect.left + trackRect.width * 0.65, trackRect.center.dy),
      );
      await drag.moveBy(const Offset(24, 0));
      await tester.pump();
      await drag.moveBy(const Offset(40, 0));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('progress_preview_bubble')),
        findsOneWidget,
      );
      expect(find.text('高潮对决'), findsOneWidget);
      await drag.up();
      await tester.pump();
      expect(seekUpdates, isNotEmpty);
    });
  });

  group('PlayerOverlays suite', () {
    testWidgets('SkipIntroFloatingButton triggers skip and dismiss',
        (tester) async {
      var skipped = false;
      var dismissed = false;

      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: SkipIntroFloatingButton(
              targetPosition: const Duration(minutes: 1, seconds: 30),
              onSkip: () => skipped = true,
              onDismiss: () => dismissed = true,
            ),
          ),
        ),
      );

      expect(find.textContaining('跳过片头'), findsOneWidget);
      expect(find.textContaining('01:30'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('skip_intro_btn')));
      await tester.tap(find.byKey(const ValueKey('skip_intro_dismiss_btn')));
      expect(skipped, isTrue);
      expect(dismissed, isTrue);
    });

    testWidgets('OutroCountdownCard shows countdown & triggers playNow / cancel',
        (tester) async {
      var playNow = false;
      var cancelled = false;

      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: OutroCountdownCard(
              secondsRemaining: 5,
              nextEpisodeLabel: '第2集',
              onPlayNextNow: () => playNow = true,
              onCancel: () => cancelled = true,
            ),
          ),
        ),
      );

      expect(find.textContaining('5 秒后播放下一集 · 第2集'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('outro_play_now_btn')));
      await tester.tap(find.byKey(const ValueKey('outro_cancel_btn')));
      expect(playNow, isTrue);
      expect(cancelled, isTrue);
    });

    testWidgets('PlaybackCompletedOverlay supports replay, next, and close',
        (tester) async {
      var replayed = false;
      var nexted = false;
      var closed = false;

      await tester.pumpWidget(
        _wrapApp(
          PlaybackCompletedOverlay(
            title: '三体',
            episodeLabel: '第1集',
            nextEpisodeLabel: '第2集',
            onReplay: () => replayed = true,
            onPlayNext: () => nexted = true,
            onClose: () => closed = true,
          ),
        ),
      );

      expect(find.text('三体'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('completed_replay_btn')));
      await tester.tap(find.byKey(const ValueKey('completed_next_btn')));
      await tester.tap(find.byKey(const ValueKey('completed_close_btn')));
      expect(replayed, isTrue);
      expect(nexted, isTrue);
      expect(closed, isTrue);
    });

    testWidgets('StatsForNerdsOverlay displays telemetry, HDR badge & toggles side',
        (tester) async {
      var closed = false;
      await tester.pumpWidget(
        _wrapApp(
          StatsForNerdsOverlay(
            stats: const PlayerTechStats(
              width: 3840,
              height: 2160,
              videoCodec: 'hevc',
              audioCodec: 'eac3',
              videoBitrateBps: 18500000,
              audioBitrateBps: 640000,
              fps: 23.98,
              droppedFrames: 1,
              hwdec: 'videotoolbox',
              colormatrix: 'bt.2020-ncl',
              primaries: 'bt.2020',
              sigPeak: 10.0,
              demuxerCacheDurationSec: 18.5,
              proxySpeedBps: 12 * 1024 * 1024,
            ),
            onClose: () => closed = true,
          ),
        ),
      );

      expect(find.text('3840x2160'), findsOneWidget);
      expect(find.text('hevc / eac3'), findsOneWidget);
      expect(find.text('HDR'), findsOneWidget);
      expect(find.text('videotoolbox'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('stats_toggle_side_btn')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('stats_close_btn')));
      expect(closed, isTrue);
    });

    testWidgets('MobileStatusBarPill renders live clock and battery info',
        (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: MobileStatusBarPill(
              clockBuilder: () => DateTime(2026, 12, 11, 21, 5),
              batteryInfoLoader: () async => (level: 86, isCharging: true),
              autoRefresh: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('21:05'), findsOneWidget);
      expect(find.text('86%'), findsOneWidget);
      expect(find.byIcon(Icons.battery_charging_full_rounded), findsOneWidget);
    });

    testWidgets('CellularWarningOverlay fires continue and dontRemindAgain',
        (tester) async {
      var continued = false;
      var muted = false;

      await tester.pumpWidget(
        _wrapApp(
          CellularWarningOverlay(
            onContinue: () => continued = true,
            onDontRemindAgain: () => muted = true,
          ),
        ),
      );

      expect(find.text('当前使用移动网络，是否继续播放？'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cellular_continue_btn')));
      await tester.tap(find.byKey(const ValueKey('cellular_dont_remind_btn')));
      expect(continued, isTrue);
      expect(muted, isTrue);
    });

    testWidgets('InPageMiniPlayerOverlay renders, drags, toggles play/expand/close',
        (tester) async {
      var playToggles = 0;
      var expanded = 0;
      var closed = 0;

      await tester.pumpWidget(
        _wrapApp(
          InPageMiniPlayerOverlay(
            videoChild: const ColoredBox(color: Colors.blueGrey),
            isPlaying: true,
            title: '流浪地球2',
            progress: 0.45,
            onTogglePlayPause: () => playToggles++,
            onExpand: () => expanded++,
            onClose: () => closed++,
          ),
          surfaceSize: const Size(900, 600),
        ),
      );

      final beforeRect =
          tester.getRect(find.byKey(const ValueKey('in_page_mini_player')));
      await tester.drag(
        find.byKey(const ValueKey('in_page_mini_player')),
        const Offset(-120, -80),
      );
      await tester.pump();
      final afterRect =
          tester.getRect(find.byKey(const ValueKey('in_page_mini_player')));
      expect(afterRect.left, lessThan(beforeRect.left));
      expect(afterRect.top, lessThan(beforeRect.top));

      await tester
          .tap(find.byKey(const ValueKey('mini_player_play_pause_btn')));
      await tester.tap(find.byKey(const ValueKey('mini_player_expand_btn')));
      await tester.tap(find.byKey(const ValueKey('mini_player_close_btn')));
      expect(playToggles, 1);
      expect(expanded, 1);
      expect(closed, 1);
    });
  });

  group('PlayerSheets modal sheets', () {
    testWidgets(
      'SubtitleAudioSheet supports dual subtitles, delay, style, URL, online search & audio tab',
      (tester) async {
        String? selectedPrimarySub;
        String? selectedSecondarySub;
        double? subDelay;
        SubtitleStyleConfig? updatedStyle;
        var importedLocal = false;
        String? loadedUrl;
        String? searchedQuery;
        OnlineSubtitleItem? downloadedOnline;

        String? selectedAudio;
        double? audioDelay;
        double? boostedVol;
        AudioEffectPreset? audioPreset;
        bool? passthrough;

        await tester.pumpWidget(
          _wrapApp(
            SubtitleAudioSheet(
              audioTracks: const [
                PlayerTrackOption(id: 'a1', label: '国语 Atmos'),
                PlayerTrackOption(id: 'a2', label: '英语 DTS-HD'),
              ],
              activeAudioTrackId: 'a1',
              primarySubtitleTracks: const [
                PlayerTrackOption(id: 's1', label: '简体中文'),
                PlayerTrackOption(id: 's2', label: 'English'),
              ],
              activePrimarySubtitleId: 's1',
              initialSearchQuery: '流浪地球',
              onSelectPrimarySubtitle: (id) => selectedPrimarySub = id,
              onSelectSecondarySubtitle: (id) => selectedSecondarySub = id,
              onSubtitleDelayChanged: (v) => subDelay = v,
              onSubtitleStyleChanged: (s) => updatedStyle = s,
              onImportLocalSubtitle: () async => importedLocal = true,
              onLoadSubtitleUrl: (u) async => loadedUrl = u,
              onSearchOnlineSubtitles: (q) async {
                searchedQuery = q;
                return const [
                  OnlineSubtitleItem(
                    id: 'os-1',
                    title: '流浪地球2 中英双语特效',
                    fileName: 'wandering_earth_2.ass',
                    language: 'zh',
                    format: 'ass',
                    source: 'SubHD',
                    downloadUrl: 'https://sub.example/we2.ass',
                  ),
                ];
              },
              onDownloadOnlineSubtitle: (it) async => downloadedOnline = it,
              onSelectAudioTrack: (id) => selectedAudio = id,
              onAudioDelayChanged: (v) => audioDelay = v,
              onVolumeChanged: (v) => boostedVol = v,
              onAudioPresetChanged: (p) => audioPreset = p,
              onAudioPassthroughChanged: (v) => passthrough = v,
            ),
            surfaceSize: const Size(640, 820),
          ),
        );

        // Select primary & secondary dual subtitle
        await tester.tap(find.byKey(const ValueKey('sub_primary_s2')));
        await tester.pump();
        expect(selectedPrimarySub, 's2');

        await tester.tap(find.byKey(const ValueKey('sub_secondary_s1')));
        await tester.pump();
        expect(selectedSecondarySub, 's1');

        // Step subtitle delay +0.5s
        await tester.tap(find.byKey(const ValueKey('sub_delay_plus')));
        await tester.pump();
        expect(subDelay, closeTo(0.5, 0.01));

        // Pick amber subtitle swatch & bold toggle
        final amber = SubtitleStyleConfig.presetColors[1];
        await tester.ensureVisible(find.byKey(ValueKey('sub_color_$amber')));
        await tester.tap(find.byKey(ValueKey('sub_color_$amber')));
        await tester.pump();
        expect(updatedStyle?.colorValue, amber);

        await tester
            .ensureVisible(find.byKey(const ValueKey('sub_style_bold_chip')));
        await tester.tap(find.byKey(const ValueKey('sub_style_bold_chip')));
        await tester.pump();
        expect(updatedStyle?.bold, isTrue);

        // Import local & URL subtitle
        await tester
            .ensureVisible(find.byKey(const ValueKey('sub_import_local_btn')));
        await tester.tap(find.byKey(const ValueKey('sub_import_local_btn')));
        await tester.pumpAndSettle();
        expect(importedLocal, isTrue);

        await tester
            .ensureVisible(find.byKey(const ValueKey('sub_toggle_url_btn')));
        await tester.tap(find.byKey(const ValueKey('sub_toggle_url_btn')));
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('sub_url_input')));
        await tester.enterText(
          find.byKey(const ValueKey('sub_url_input')),
          'https://cdn.example/test.srt',
        );
        await tester.tap(find.byKey(const ValueKey('sub_load_url_submit')));
        await tester.pumpAndSettle();
        expect(loadedUrl, 'https://cdn.example/test.srt');

        // Online subtitle search & download
        await tester
            .ensureVisible(find.byKey(const ValueKey('sub_online_search_btn')));
        await tester.tap(find.byKey(const ValueKey('sub_online_search_btn')));
        await tester.pumpAndSettle();
        expect(searchedQuery, '流浪地球');
        expect(find.text('流浪地球2 中英双语特效'), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const ValueKey('sub_online_download_os-1')),
        );
        await tester.tap(find.byKey(const ValueKey('sub_online_download_os-1')));
        await tester.pumpAndSettle();
        expect(downloadedOnline?.id, 'os-1');

        // Switch to Audio tab
        await tester.tap(find.byKey(const ValueKey('sheet_tab_1')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('audio_track_a2')));
        await tester.pump();
        expect(selectedAudio, 'a2');

        await tester.tap(find.byKey(const ValueKey('audio_delay_minus')));
        await tester.pump();
        expect(audioDelay, closeTo(-0.1, 0.01));

        await tester.ensureVisible(find.text('200%'));
        await tester.tap(find.text('200%'));
        await tester.pump();
        expect(boostedVol, 200.0);

        await tester
            .ensureVisible(find.byKey(const ValueKey('audio_preset_night')));
        await tester.tap(find.byKey(const ValueKey('audio_preset_night')));
        await tester.pump();
        expect(audioPreset, AudioEffectPreset.night);

        await tester.ensureVisible(
          find.byKey(const ValueKey('audio_passthrough_switch')),
        );
        await tester
            .tap(find.byKey(const ValueKey('audio_passthrough_switch')));
        await tester.pump();
        expect(passthrough, isTrue);
      },
    );

    testWidgets(
      'VideoAdjustSheet controls aspect ratio, 90° rotation, mirror, filters & reset',
      (tester) async {
        var aspect = 'fit';
        var rotation = 0;
        var mirror = false;
        var color = VideoColorConfig.defaults;
        var resetCalled = false;

        await tester.pumpWidget(
          _wrapApp(
            VideoAdjustSheet(
              aspectRatioMode: aspect,
              rotationDegrees: rotation,
              mirrorHorizontal: mirror,
              videoColor: color,
              onAspectRatioChanged: (v) => aspect = v,
              onRotationChanged: (v) => rotation = v,
              onMirrorHorizontalChanged: (v) => mirror = v,
              onVideoColorChanged: (v) => color = v,
              onReset: () => resetCalled = true,
            ),
            surfaceSize: const Size(640, 820),
            lightTheme: true,
          ),
        );

        await tester.tap(find.byKey(const ValueKey('aspect_mode_crop21_9')));
        await tester.pump();
        expect(aspect, 'crop21_9');

        await tester.tap(find.byKey(const ValueKey('video_rotate_90_btn')));
        await tester.pump();
        expect(rotation, 90);

        await tester.tap(find.byKey(const ValueKey('video_mirror_toggle')));
        await tester.pump();
        expect(mirror, isTrue);

        await tester
            .ensureVisible(find.byKey(const ValueKey('video_eyecare_switch')));
        await tester.tap(find.byKey(const ValueKey('video_eyecare_switch')));
        await tester.pump();
        expect(color.eyeCare, isTrue);

        await tester
            .ensureVisible(find.byKey(const ValueKey('video_sharpen_switch')));
        await tester.tap(find.byKey(const ValueKey('video_sharpen_switch')));
        await tester.pump();
        expect(color.sharpen, isTrue);

        await tester.tap(find.byKey(const ValueKey('video_adjust_reset_btn')));
        await tester.pump();
        expect(resetCalled, isTrue);
        expect(aspect, 'fit');
        expect(rotation, 0);
        expect(mirror, isFalse);
        expect(color, VideoColorConfig.defaults);
      },
    );

    testWidgets(
      'SleepTimerLoopSheet selects extended speeds, long-press speed, timer, loop & AB-loop',
      (tester) async {
        double? speed;
        double? lpSpeed;
        SleepTimerMode? timerMode;
        PlayerLoopMode? loopMode;
        var setA = false;
        var setB = false;
        var cleared = false;

        await tester.pumpWidget(
          _wrapApp(
            SleepTimerLoopSheet(
              currentSpeed: 1.0,
              longPressSpeed: 2.0,
              sleepTimerMode: SleepTimerMode.minutes15,
              sleepTimerRemaining: const Duration(minutes: 14, seconds: 20),
              loopMode: PlayerLoopMode.list,
              abLoopStart: const Duration(minutes: 1),
              abLoopEnd: const Duration(minutes: 2),
              onSpeedChanged: (v) => speed = v,
              onLongPressSpeedChanged: (v) => lpSpeed = v,
              onSleepTimerChanged: (v) => timerMode = v,
              onLoopModeChanged: (v) => loopMode = v,
              onSetAbLoopA: () => setA = true,
              onSetAbLoopB: () => setB = true,
              onClearAbLoop: () => cleared = true,
            ),
            surfaceSize: const Size(640, 820),
          ),
        );

        expect(find.text('剩余 14:20'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('speed_option_2.5')));
        await tester.pump();
        expect(speed, 2.5);

        await tester.tap(find.byKey(const ValueKey('long_press_speed_3.0')));
        await tester.pump();
        expect(lpSpeed, 3.0);

        await tester.tap(find.byKey(const ValueKey('sleep_timer_minutes45')));
        await tester.pump();
        expect(timerMode, SleepTimerMode.minutes45);

        await tester.tap(find.byKey(const ValueKey('loop_mode_single')));
        await tester.pump();
        expect(loopMode, PlayerLoopMode.single);

        await tester.ensureVisible(find.byKey(const ValueKey('ab_loop_set_a')));
        await tester.tap(find.byKey(const ValueKey('ab_loop_set_a')));
        await tester.tap(find.byKey(const ValueKey('ab_loop_set_b')));
        await tester.tap(find.byKey(const ValueKey('ab_loop_clear')));
        expect(setA, isTrue);
        expect(setB, isTrue);
        expect(cleared, isTrue);
      },
    );

    testWidgets(
      'CastDeviceSheet discovers DLNA devices, connects remote controls & triggers AirPlay',
      (tester) async {
        const tv = DlnaDevice(
          udn: 'uuid:living-room-tv',
          friendlyName: '客厅 Sony 电视',
          locationUrl: 'http://192.168.1.50:8008/desc.xml',
          avTransportControlUrl: 'http://192.168.1.50:8008/upnp/av',
          manufacturer: 'Sony',
          modelName: 'BRAVIA XR',
          host: '192.168.1.50',
        );

        DlnaDevice? connected;
        var paused = false;
        Duration? sought;
        var stopped = false;
        var airPlayTapped = false;

        await tester.pumpWidget(
          _wrapApp(
            CastDeviceSheet(
              showAirPlayButton: true,
              castDuration: const Duration(minutes: 40),
              castPosition: const Duration(minutes: 5),
              onDiscoverDevices: () async => const [tv],
              onSelectDevice: (d) async => connected = d,
              onRemotePause: () async => paused = true,
              onRemoteSeek: (pos) async => sought = pos,
              onRemoteStop: () async => stopped = true,
              onOpenAirPlay: () => airPlayTapped = true,
            ),
            surfaceSize: const Size(640, 760),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('客厅 Sony 电视'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('cast_airplay_btn')));
        expect(airPlayTapped, isTrue);

        await tester
            .tap(find.byKey(const ValueKey('cast_device_uuid:living-room-tv')));
        await tester.pumpAndSettle();
        expect(connected, tv);
        expect(
          find.byKey(const ValueKey('cast_remote_control_bar')),
          findsOneWidget,
        );

        await tester
            .tap(find.byKey(const ValueKey('cast_remote_play_pause_btn')));
        await tester.pumpAndSettle();
        expect(paused, isTrue);

        await tester
            .tap(find.byKey(const ValueKey('cast_remote_forward_btn')));
        await tester.pumpAndSettle();
        expect(sought, const Duration(minutes: 5, seconds: 15));

        await tester.tap(find.byKey(const ValueKey('cast_remote_stop_btn')));
        await tester.pumpAndSettle();
        expect(stopped, isTrue);
      },
    );

    testWidgets('ChaptersSheet lists chapters with timestamps and invokes selection',
        (tester) async {
      PlayerChapter? chosen;
      const chapters = [
        PlayerChapter(index: 0, title: '片头序曲', start: Duration.zero),
        PlayerChapter(
          index: 1,
          title: '太空电梯危机',
          start: Duration(minutes: 12, seconds: 30),
        ),
      ];

      await tester.pumpWidget(
        _wrapApp(
          ChaptersSheet(
            chapters: chapters,
            currentPosition: const Duration(minutes: 14),
            closeOnSelect: false,
            onSelectChapter: (c) => chosen = c,
          ),
          surfaceSize: const Size(640, 600),
        ),
      );

      expect(find.text('片头序曲'), findsOneWidget);
      expect(find.text('太空电梯危机'), findsOneWidget);
      expect(find.text('12:30'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('chapter_item_1')));
      await tester.pump();
      expect(chosen?.title, '太空电梯危机');
    });

    testWidgets(
      'OfflineDownloadSheet supports single/batch episode queueing and live progress controls',
      (tester) async {
        final tasksNotifier = ValueNotifier<List<DownloadTask>>([
          const DownloadTask(
            id: 'dl-1',
            vodKey: 'site::100',
            title: '繁花',
            episodeName: '第1集',
            episodeIndex: 0,
            sourceUrl: 'https://cdn.example/ep1.mp4',
            status: DownloadStatus.downloading,
            progress: 0.42,
            downloadedBytes: 42 * 1024 * 1024,
            totalBytes: 100 * 1024 * 1024,
            speedBps: 5 * 1024 * 1024,
            createdAt: 1000,
          ),
        ]);
        addTearDown(tasksNotifier.dispose);

        List<int>? queuedIndices;
        String? pausedId;
        String? deletedId;

        await tester.pumpWidget(
          _wrapApp(
            OfflineDownloadSheet(
              vodKey: 'site::100',
              title: '繁花',
              episodes: const [
                PlayEpisode(name: '第1集', url: 'https://cdn.example/ep1.mp4'),
                PlayEpisode(name: '第2集', url: 'https://cdn.example/ep2.mp4'),
                PlayEpisode(name: '第3集', url: 'https://cdn.example/ep3.mp4'),
              ],
              currentEpisodeIndex: 1,
              tasksListenable: tasksNotifier,
              onDownloadEpisodeIndices: (indices) async {
                queuedIndices = indices;
              },
              onPauseTask: (id) async => pausedId = id,
              onDeleteTask: (id) async => deletedId = id,
            ),
            surfaceSize: const Size(640, 760),
          ),
        );

        // Batch select episodes 1 & 2 (index 0 is already downloading)
        await tester.tap(find.byKey(const ValueKey('offline_ep_chip_1')));
        await tester.tap(find.byKey(const ValueKey('offline_ep_chip_2')));
        await tester.pump();
        await tester
            .tap(find.byKey(const ValueKey('offline_batch_download_btn')));
        await tester.pumpAndSettle();
        expect(queuedIndices, [1, 2]);

        // Automatically switches to task progress tab showing dl-1 at 42%
        expect(find.textContaining('42%'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('offline_pause_dl-1')));
        await tester.tap(find.byKey(const ValueKey('offline_delete_dl-1')));
        expect(pausedId, 'dl-1');
        expect(deletedId, 'dl-1');
      },
    );
  });

  group('Player quality sheet & speed telemetry formatting', () {
    test('formatQualityLabel strips redundant proxy/account descriptions', () {
      expect(PlayerPage.formatQualityLabel('4K 原画'), '4K 原画');
      expect(PlayerPage.formatQualityLabel('4K 流畅'), '4K 流畅');
      expect(PlayerPage.formatQualityLabel('超清'), '超清');
      expect(PlayerPage.formatQualityLabel('高清'), '高清');
      expect(PlayerPage.formatQualityLabel('流畅'), '流畅');
      expect(PlayerPage.formatQualityLabel('4K 原画 · 8路加速'), '4K 原画');
      expect(PlayerPage.formatQualityLabel('1080P · 免限速代理'), '1080P');
      expect(PlayerPage.formatQualityLabel('自动 · 原画 (SVIP)'), '原画');
      expect(PlayerPage.formatQualityLabel('自动 · 1080P(免限速)'), '1080P');
      expect(PlayerPage.formatQualityLabel('1080P(免限速)'), '1080P');
    });

    test('formatTopTelemetryLabel displays pure speed without 8路加速 prefix', () {
      expect(
        PlayerPage.formatTopTelemetryLabel(
          isResolving: false,
          isBuffering: false,
          bufferingPercent: 0,
          speedBps: 3.8 * 1024 * 1024,
          isLiveMode: false,
          duration: const Duration(minutes: 60),
          position: const Duration(minutes: 1),
          bufferedPosition: const Duration(minutes: 2),
        ),
        '3.8 MB/s',
      );
      expect(
        PlayerPage.formatTopTelemetryLabel(
          isResolving: false,
          isBuffering: false,
          bufferingPercent: 0,
          speedBps: 512 * 1024,
          isLiveMode: false,
          duration: const Duration(minutes: 60),
          position: const Duration(minutes: 1),
          bufferedPosition: const Duration(minutes: 2),
        ),
        '512 KB/s',
      );
      expect(
        PlayerPage.formatTopTelemetryLabel(
          isResolving: false,
          isBuffering: true,
          bufferingPercent: 40,
          speedBps: 2.5 * 1024 * 1024,
          isLiveMode: false,
          duration: const Duration(minutes: 60),
          position: const Duration(minutes: 1),
          bufferedPosition: const Duration(minutes: 1),
        ),
        '缓冲中 · 2.5 MB/s',
      );
      expect(
        PlayerPage.formatTopTelemetryLabel(
          isResolving: true,
          isBuffering: false,
          bufferingPercent: 0,
          speedBps: 3.8 * 1024 * 1024,
          isLiveMode: false,
          duration: Duration.zero,
          position: Duration.zero,
          bufferedPosition: Duration.zero,
        ),
        '解析中',
      );
    });

    test('formatLiveStreamMetricsLabel formats resolution and fps cleanly', () {
      expect(
        PlayerPage.formatLiveStreamMetricsLabel(
          width: 1920,
          height: 1080,
          fps: 50.0,
        ),
        '1920×1080 · 50fps',
      );
      expect(
        PlayerPage.formatLiveStreamMetricsLabel(
          width: 3840,
          height: 2160,
          fps: 59.94,
        ),
        '3840×2160 · 59.94fps',
      );
      expect(
        PlayerPage.formatLiveStreamMetricsLabel(
          width: 1920,
          height: 1080,
          fps: 24.99,
          compact: true,
        ),
        '1080P · 25fps',
      );
      expect(
        PlayerPage.formatLiveStreamMetricsLabel(
          width: 3840,
          height: 2160,
          fps: 60.0,
          compact: true,
        ),
        '4K · 60fps',
      );
      expect(
        PlayerPage.formatLiveStreamMetricsLabel(
          width: 1280,
          height: 720,
          fps: null,
        ),
        '1280×720',
      );
      expect(
        PlayerPage.formatLiveStreamMetricsLabel(
          width: null,
          height: null,
          fps: 29.97,
        ),
        '29.97fps',
      );
      expect(
        PlayerPage.formatLiveStreamMetricsLabel(
          width: 0,
          height: 0,
          fps: 0,
        ),
        '',
      );
    });

    test('PlayerTechStats falls back to container-fps when estimated-vf-fps is missing', () {
      final stats = PlayerTechStats.fromPropertyMap({
        'video-params/w': '1920',
        'video-params/h': '1080',
        'estimated-vf-fps': 'unavailable',
        'container-fps': '50.000',
      });
      expect(stats.resolutionLabel, '1920x1080');
      expect(stats.fps, closeTo(50.0, 0.01));
      expect(stats.fpsLabel, '50.00 fps');
    });

    testWidgets(
      'PlayerQualityRouteSheet hides redundant subtitle & proxy suffixes when switching qualities',
      (tester) async {
        int? selectedVariant;
        await tester.pumpWidget(
          _wrapApp(
            PlayerQualityRouteSheet(
              variants: const [
                StreamVariant(
                  label: '4K 原画',
                  url: 'https://cdn.example/raw.mkv',
                  useLocalProxy: true,
                ),
                StreamVariant(
                  label: '4K 流畅',
                  url: 'https://cdn.example/4k.m3u8',
                ),
                StreamVariant(
                  label: '超清',
                  url: 'https://cdn.example/super.m3u8',
                ),
                StreamVariant(
                  label: '高清',
                  url: 'https://cdn.example/high.m3u8',
                ),
                StreamVariant(
                  label: '流畅',
                  url: 'https://cdn.example/low.m3u8',
                ),
              ],
              selectedVariantIndex: 0,
              routes: const [
                PlaySource(
                  name: '夸克原画',
                  episodes: [PlayEpisode(name: '正片', url: 'https://pan.quark.cn/s/demo')],
                ),
              ],
              selectedRouteIndex: 0,
              onSelectVariant: (i) => selectedVariant = i,
              onSelectRoute: (_) {},
            ),
          ),
        );

        expect(find.text('清晰度切换'), findsOneWidget);
        expect(find.textContaining('8路加速'), findsNothing);
        expect(find.textContaining('8 路原画'), findsNothing);
        expect(find.textContaining('免限速'), findsNothing);
        expect(find.text('清晰度'), findsNothing);
        expect(find.text('4K 原画'), findsOneWidget);
        expect(find.text('4K 流畅'), findsOneWidget);
        expect(find.text('超清'), findsOneWidget);
        expect(find.text('高清'), findsOneWidget);
        expect(find.text('流畅'), findsOneWidget);

        await tester.tap(find.text('4K 流畅'));
        await tester.pump();
        expect(selectedVariant, 1);
      },
    );

    testWidgets(
      'PlayerQualityRouteSheet renders clean labels when both qualities and routes exist',
      (tester) async {
        int? selectedRoute;
        await tester.pumpWidget(
          _wrapApp(
            PlayerQualityRouteSheet(
              variants: const [
                StreamVariant(
                  label: '自动 · 原画 (SVIP)',
                  url: 'https://d.pcs.baidu.com/file/orig',
                  useLocalProxy: true,
                ),
                StreamVariant(
                  label: '1080P(免限速)',
                  url: 'https://pan.baidu.com/api/streaming?type=M3U8_AUTO_1080',
                  useLocalProxy: true,
                ),
                StreamVariant(
                  label: '720P',
                  url: 'https://pan.baidu.com/api/streaming?type=M3U8_AUTO_720',
                  useLocalProxy: true,
                ),
              ],
              selectedVariantIndex: 0,
              routes: const [
                PlaySource(name: '百度网盘', episodes: []),
                PlaySource(name: '夸克网盘', episodes: []),
              ],
              selectedRouteIndex: 0,
              onSelectVariant: (_) {},
              onSelectRoute: (i) => selectedRoute = i,
            ),
          ),
        );

        expect(find.text('清晰度与线路切换'), findsOneWidget);
        expect(find.text('清晰度'), findsOneWidget);
        expect(find.text('播放线路'), findsOneWidget);
        expect(find.text('原画'), findsOneWidget);
        expect(find.text('1080P'), findsOneWidget);
        expect(find.text('720P'), findsOneWidget);
        expect(find.textContaining('SVIP'), findsNothing);
        expect(find.textContaining('免限速'), findsNothing);
        expect(find.textContaining('8路加速'), findsNothing);

        await tester.tap(find.text('夸克网盘'));
        await tester.pump();
        expect(selectedRoute, 1);
      },
    );
  });
}
