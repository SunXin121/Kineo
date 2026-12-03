import 'dart:io';

import 'package:cupo_x/core/models/playback_models.dart';
import 'package:cupo_x/core/sources/source_manager.dart';
import 'package:cupo_x/core/storage/storage_service.dart';
import 'package:cupo_x/main.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('CupoXApp renders adaptive shell, onboarding, and settings tab',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('cupox_widget_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    final manager = SourceManager(storage: storage);
    await manager.init();

    // Wide desktop viewport (1280x800)
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(CupoXApp(sourceManager: manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('欢迎来到 CupO-X 私人影院'), findsOneWidget);
    expect(find.text('导入订阅'), findsOneWidget);
    expect(find.text('绑定夸克 4K'), findsOneWidget);

    // Jump directly to Settings via onboarding CTA
    await tester.tap(find.text('导入订阅'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('影院设置'), findsOneWidget);
    expect(find.text('站源与订阅'), findsOneWidget);
    expect(find.text('夸克 / UC 4K 原画绑定'), findsOneWidget);
  });

  testWidgets('CupoXApp renders mobile bottom bar on narrow screen',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('cupox_mobile_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    final manager = SourceManager(storage: storage);
    await manager.init();

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(CupoXApp(sourceManager: manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('首页'), findsOneWidget);
    expect(find.text('片库'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('片单'), findsOneWidget);
    expect(find.text('直播'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);

    // Populate watch history + favorites and verify LibraryPage & SettingsPage
    // render with zero RenderFlex overflow on 390x844 mobile viewport.
    await storage.upsertWatchHistory(
      WatchHistoryItem(
        vodKey: 's1::101',
        siteKey: 's1',
        siteName: '测试站',
        vodId: '101',
        title: '星际穿越 4K',
        episodeName: '第1集',
        positionMs: 120000,
        durationMs: 3600000,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await storage.addFavorite(
      FavoriteItem(
        vodKey: 's1::102',
        siteKey: 's1',
        siteName: '测试站',
        vodId: '102',
        title: '盗梦空间',
        remarks: '4K HDR',
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );

    await tester.tap(find.text('片单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('星际穿越'), findsAtLeastNWidgets(1));

    await tester.tap(find.text('我的收藏 (1)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('盗梦空间'), findsAtLeastNWidgets(1));

    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('默认倍速'), findsOneWidget);
    expect(find.text('默认画面比例'), findsOneWidget);
  });

  testWidgets('CupoShell desktop rail expands smoothly with zero overflow',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('cupox_rail_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    final manager = SourceManager(storage: storage);
    await manager.init();

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(CupoXApp(sourceManager: manager));
    await tester.pump();

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);

    // Hover into left rail and step through mid-animation frames (72px -> 204px)
    await gesture.moveTo(const Offset(32, 160));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
