import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/models/live_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/player/download_manager.dart';
import 'package:kineo/core/sources/live_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/library_page.dart';
import 'package:kineo/ui/pages/live_page.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLiveEngine extends LiveEngine {
  @override
  Future<LivePlaylistData> fetchWithMeta(String url) async {
    return const LivePlaylistData(
      groups: [
        LiveGroup(
          name: '央视',
          channels: [
            LiveChannel(
              name: 'CCTV-1',
              urls: ['https://live.stub/cctv1.m3u8'],
              groupName: '央视',
              catchup: 'append',
              catchupSource: r'?playseek=${(b)yyyyMMddHHmmss}-${(e)yyyyMMddHHmmss}',
              catchupDays: 7,
            ),
            LiveChannel(
              name: 'CCTV-5',
              urls: ['https://live.stub/cctv5.m3u8'],
              groupName: '央视',
            ),
          ],
        ),
        LiveGroup(
          name: '卫视',
          channels: [
            LiveChannel(
              name: '湖南卫视',
              urls: ['https://live.stub/hunan.m3u8'],
              groupName: '卫视',
            ),
          ],
        ),
      ],
    );
  }
}

class _FakeDownloadManager extends DownloadManager {
  _FakeDownloadManager({
    required super.storage,
    required List<DownloadTask> initialTasks,
    this.fakeCacheBytes = 0,
  }) : _notifier = ValueNotifier<List<DownloadTask>>(
          List<DownloadTask>.unmodifiable(initialTasks),
        );

  final ValueNotifier<List<DownloadTask>> _notifier;
  int fakeCacheBytes;
  final List<String> pausedIds = [];
  final List<String> resumedIds = [];
  final List<String> deletedIds = [];
  bool clearedAll = false;

  @override
  ValueListenable<List<DownloadTask>> get tasksListenable => _notifier;

  @override
  List<DownloadTask> get tasks => _notifier.value;

  @override
  Future<void> init() async {}

  @override
  Future<int> getTotalCacheBytes() async => fakeCacheBytes;

  @override
  Future<void> pause(String id) async {
    pausedIds.add(id);
    _notifier.value = List<DownloadTask>.unmodifiable(
      _notifier.value.map(
        (t) => t.id == id
            ? t.copyWith(status: DownloadStatus.paused, speedBps: 0)
            : t,
      ),
    );
  }

  @override
  Future<void> resume(String id) async {
    resumedIds.add(id);
    _notifier.value = List<DownloadTask>.unmodifiable(
      _notifier.value.map(
        (t) => t.id == id
            ? t.copyWith(status: DownloadStatus.downloading, speedBps: 2048000)
            : t,
      ),
    );
  }

  @override
  Future<void> delete(String id) async {
    deletedIds.add(id);
    _notifier.value = List<DownloadTask>.unmodifiable(
      _notifier.value.where((t) => t.id != id),
    );
  }

  @override
  Future<void> clearAll() async {
    clearedAll = true;
    fakeCacheBytes = 0;
    _notifier.value = const [];
  }

  @override
  Future<void> dispose() async {
    _notifier.dispose();
  }
}

Future<({StorageService storage, SourceManager manager, Directory tempDir})>
    _createEnv({
  LiveEngine? liveEngine,
  DownloadManager? Function(StorageService storage)? downloadManagerBuilder,
}) async {
  SharedPreferences.setMockInitialValues({});
  final tempDir = Directory.systemTemp.createTempSync('kineo_entry_test_');
  final storage = StorageService(supportDirectory: tempDir);
  await storage.init();
  await storage.setDoubanScrapeEnabled(false);

  final dm = downloadManagerBuilder?.call(storage);
  final manager = SourceManager(
    storage: storage,
    liveEngine: liveEngine ?? _StubLiveEngine(),
    downloadManager: dm,
  );
  await manager.init();
  return (storage: storage, manager: manager, tempDir: tempDir);
}

void main() {
  group('M3U Catch-up / Timeshift Parsing & URL Generation', () {
    final engine = LiveEngine();

    test('parses catchup, catchup-source, catchup-days and header defaults', () {
      const m3u = '''
#EXTM3U x-tvg-url="https://epg.example.com/e.xml.gz" catchup="append" catchup-days="7" catchup-source="?playseek=\${(b)yyyyMMddHHmmss}-\${(e)yyyyMMddHHmmss}"
#EXTINF:-1 tvg-id="CCTV1" group-title="央视",CCTV-1
http://live.example.com/cctv1.m3u8
#EXTINF:-1 tvg-id="CCTV1" group-title="央视",CCTV-1
http://backup.example.com/cctv1.m3u8
#EXTINF:-1 tvg-id="CCTV5" group-title="央视" catchup="default" catchup-days="3" catchup-source="http://replay.example.com/cctv5?start={utc}&end={utcend}&dur={duration}",CCTV-5
http://live.example.com/cctv5.m3u8
#EXTINF:-1 tvg-id="HBO" group-title="影视" catchup="flussonic" tvg-rec="5",HBO HD
http://flussonic.example.com/hbo/index.m3u8?token=xyz
#EXTINF:-1 tvg-id="NEWS" group-title="资讯" catchup="shift" timeshift="2",News 24
http://shift.example.com/news/live.m3u8
#EXTINF:-1 tvg-id="PLAIN" group-title="普通" catchup="none",Plain Channel
http://plain.example.com/live.m3u8
''';

      final playlist = engine.parseWithMeta(m3u);
      expect(playlist.tvgUrl, 'https://epg.example.com/e.xml.gz');
      expect(playlist.groups.length, 4);

      final cctv1 = playlist.groups[0].channels[0];
      expect(cctv1.name, 'CCTV-1');
      expect(cctv1.urls.length, 2);
      expect(cctv1.catchup, 'append');
      expect(
        cctv1.catchupSource,
        r'?playseek=${(b)yyyyMMddHHmmss}-${(e)yyyyMMddHHmmss}',
      );
      expect(cctv1.catchupDays, 7);
      expect(cctv1.supportsCatchup, isTrue);

      final cctv5 = playlist.groups[0].channels[1];
      expect(cctv5.catchup, 'default');
      expect(cctv5.catchupDays, 3);
      expect(
        cctv5.catchupSource,
        'http://replay.example.com/cctv5?start={utc}&end={utcend}&dur={duration}',
      );
      expect(cctv5.supportsCatchup, isTrue);

      final hbo = playlist.groups[1].channels[0];
      expect(hbo.catchup, 'flussonic');
      expect(hbo.catchupDays, 5);
      expect(hbo.supportsCatchup, isTrue);

      final news = playlist.groups[2].channels[0];
      expect(news.catchup, 'shift');
      expect(news.catchupDays, 2);
      expect(news.supportsCatchup, isTrue);

      final plain = playlist.groups[3].channels[0];
      expect(plain.catchup, 'none');
      expect(plain.supportsCatchup, isFalse);

      // JSON round-trip preserves catchup metadata
      final roundTrip = LiveChannel.fromJson(cctv5.toJson());
      expect(roundTrip.catchup, cctv5.catchup);
      expect(roundTrip.catchupSource, cctv5.catchupSource);
      expect(roundTrip.catchupDays, cctv5.catchupDays);
    });

    test('buildCatchupUrl supports append template with existing query params', () {
      final start = DateTime.utc(2026, 5, 10, 19, 0, 0);
      final end = DateTime.utc(2026, 5, 10, 19, 30, 0);

      const chClean = LiveChannel(
        name: 'CCTV-1',
        urls: ['http://iptv.local/cctv1.m3u8'],
        catchup: 'append',
        catchupSource: r"?playseek=${(b)yyyyMMdd'T'HHmmss}-${(e)yyyyMMdd'T'HHmmss}",
        catchupDays: 7,
      );
      expect(
        buildCatchupUrl(chClean, start, end),
        'http://iptv.local/cctv1.m3u8?playseek=20260510T190000-20260510T193000',
      );

      const chWithQuery = LiveChannel(
        name: 'CCTV-1',
        urls: [
          'http://iptv.local/cctv1.m3u8?token=abc',
          'http://iptv2.local/cctv1.m3u8',
        ],
        catchup: 'append',
        catchupSource: r'?playseek=${(b)yyyyMMddHHmmss|UTC}-${(e)yyyyMMddHHmmss|UTC}',
      );
      expect(
        buildCatchupUrl(chWithQuery, start, end),
        'http://iptv.local/cctv1.m3u8?token=abc&playseek=20260510190000-20260510193000',
      );
      expect(
        LiveEngine.buildCatchupUrl(chWithQuery, start, end, lineIndex: 1),
        'http://iptv2.local/cctv1.m3u8?playseek=20260510190000-20260510193000',
      );

      const chDefaultAppend = LiveChannel(
        name: 'CCTV-2',
        urls: ['http://iptv.local/cctv2.m3u8'],
        catchup: 'append',
      );
      expect(
        buildCatchupUrl(chDefaultAppend, start, end),
        'http://iptv.local/cctv2.m3u8?playseek=20260510190000-20260510193000',
      );
    });

    test('buildCatchupUrl supports default template with epoch & formatted tokens', () {
      final start = DateTime.utc(2026, 5, 10, 19, 0, 0);
      final end = DateTime.utc(2026, 5, 10, 20, 0, 0);
      final now = DateTime.utc(2026, 5, 10, 21, 0, 0);
      final startSec = start.millisecondsSinceEpoch ~/ 1000;
      final endSec = end.millisecondsSinceEpoch ~/ 1000;
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;

      const ch = LiveChannel(
        name: 'CCTV-5',
        urls: ['http://live.local/cctv5.m3u8'],
        catchup: 'default',
        catchupSource:
            'http://replay.local/ch5?s={utc}&e={utcend}&d={duration}&n={lutc}&off={offset}&ymd={Y}{m}{d}{H}{M}{S}&fmt={utc:yyyy-MM-dd_HH}',
      );

      expect(
        buildCatchupUrl(ch, start, end, now: now),
        'http://replay.local/ch5?s=$startSec&e=$endSec&d=3600&n=$nowSec&off=7200&ymd=20260510190000&fmt=2026-05-10_19',
      );

      const chMissingSource = LiveChannel(
        name: 'Broken',
        urls: ['http://live.local/x.m3u8'],
        catchup: 'default',
      );
      expect(chMissingSource.supportsCatchup, isFalse);
      expect(buildCatchupUrl(chMissingSource, start, end), isNull);
    });

    test('buildCatchupUrl supports flussonic and shift modes plus edge cases', () {
      final start = DateTime.utc(2026, 5, 10, 12, 0, 0);
      final end = DateTime.utc(2026, 5, 10, 12, 45, 0);
      final now = DateTime.utc(2026, 5, 10, 14, 0, 0);
      final startSec = start.millisecondsSinceEpoch ~/ 1000;
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;

      const flussonicHls = LiveChannel(
        name: 'HBO',
        urls: ['http://fs.local/hbo/index.m3u8?token=t1'],
        catchup: 'flussonic',
      );
      expect(
        buildCatchupUrl(flussonicHls, start, end),
        'http://fs.local/hbo/archive-$startSec-2700.m3u8?token=t1',
      );

      const flussonicTs = LiveChannel(
        name: 'HBO TS',
        urls: ['http://fs.local/hbo/mpegts'],
        catchup: 'flussonic-ts',
      );
      expect(
        buildCatchupUrl(flussonicTs, start, end),
        'http://fs.local/hbo/archive-$startSec-2700.ts',
      );

      const shiftCh = LiveChannel(
        name: 'News',
        urls: ['http://shift.local/news.m3u8?auth=1'],
        catchup: 'shift',
        catchupDays: 3,
      );
      expect(
        buildCatchupUrl(shiftCh, start, end, now: now),
        'http://shift.local/news.m3u8?auth=1&utc=$startSec&lutc=$nowSec',
      );

      expect(buildCatchupUrl(shiftCh, end, start, now: now), isNull);
      const plain = LiveChannel(name: 'Plain', urls: ['http://x.local/1.m3u8']);
      expect(buildCatchupUrl(plain, start, end), isNull);

      expect(shiftCh.isWithinCatchupWindow(start, now: now), isTrue);
      expect(
        shiftCh.isWithinCatchupWindow(
          now.subtract(const Duration(days: 4)),
          now: now,
        ),
        isFalse,
      );
      expect(
        shiftCh.isWithinCatchupWindow(
          now.add(const Duration(minutes: 5)),
          now: now,
        ),
        isFalse,
      );
    });
  });

  group('LivePage Favorites, Pinned Tab & Channel Number Badges', () {
    testWidgets(
      'stars channels, pins 收藏 group tab first, displays channel numbers & catchup badge',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final env = await _createEnv();
        addTearDown(() {
          env.manager.dispose();
          env.tempDir.deleteSync(recursive: true);
        });

        await env.manager.addCustomLiveSource(
          const LiveSourceConfig(
            name: '测试直播源',
            url: 'https://live.stub/playlist.m3u',
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: LivePage(
                sourceManager: env.manager,
                onGoSettings: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Pinned 收藏 tab appears before 央视, while default selection shows 央视 when empty
        final favTab = find.byKey(const ValueKey('live_group_favorites'));
        final cctvTab = find.byKey(const ValueKey('live_group_央视_0'));
        expect(favTab, findsOneWidget);
        expect(cctvTab, findsOneWidget);
        expect(
          tester.getRect(favTab).left,
          lessThan(tester.getRect(cctvTab).left),
        );
        expect(find.text('收藏 (0)'), findsOneWidget);

        // Channel numbers & catchup indicator render cleanly
        expect(find.byKey(const ValueKey('live_channel_num_1')), findsOneWidget);
        expect(find.byKey(const ValueKey('live_channel_num_2')), findsOneWidget);
        expect(find.text('01'), findsOneWidget);
        expect(find.text('02'), findsOneWidget);
        expect(find.text('回看'), findsOneWidget);

        // Star CCTV-5 -> persists to StorageService & appears in 收藏 tab
        await tester.tap(find.byKey(const ValueKey('live_fav_btn_CCTV-5')));
        await tester.pumpAndSettle();

        expect(env.storage.isFavoriteLiveChannel('CCTV-5'), isTrue);
        expect(find.text('收藏 (1)'), findsOneWidget);

        // Switch to 收藏 tab -> CCTV-5 is pinned at channel number 01
        await tester.tap(favTab);
        await tester.pumpAndSettle();
        expect(find.text('CCTV-5'), findsOneWidget);
        expect(find.text('CCTV-1'), findsNothing);
        expect(find.text('01'), findsOneWidget);

        // Unstar CCTV-5 -> shows clean empty state
        await tester.tap(find.byKey(const ValueKey('live_fav_btn_CCTV-5')));
        await tester.pumpAndSettle();
        expect(env.storage.isFavoriteLiveChannel('CCTV-5'), isFalse);
        expect(find.text('收藏 (0)'), findsOneWidget);
        expect(find.text('暂无收藏频道'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'auto-focuses 收藏 tab on load when user already has favorited channels',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final env = await _createEnv();
        addTearDown(() {
          env.manager.dispose();
          env.tempDir.deleteSync(recursive: true);
        });

        await env.storage.toggleFavoriteLiveChannel('湖南卫视');
        await env.manager.addCustomLiveSource(
          const LiveSourceConfig(
            name: '移动直播源',
            url: 'https://live.stub/mobile.m3u',
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: LivePage(
                sourceManager: env.manager,
                onGoSettings: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('收藏 (1)'), findsOneWidget);
        expect(find.text('湖南卫视'), findsOneWidget);
        expect(find.text('CCTV-1'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('LibraryPage Local Video, Direct URL & Offline Cache Tab', () {
    testWidgets(
      'launches local video & direct URL vod items and controls offline downloads',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        late _FakeDownloadManager fakeDm;
        final env = await _createEnv(
          downloadManagerBuilder: (storage) {
            fakeDm = _FakeDownloadManager(
              storage: storage,
              fakeCacheBytes: 512 * 1024 * 1024,
              initialTasks: [
                DownloadTask(
                  id: 'dl_done',
                  vodKey: 's1::100',
                  title: '流浪地球2',
                  episodeName: 'HD国语',
                  episodeIndex: 0,
                  sourceUrl: 'https://cdn.example/earth2.mp4',
                  localPath: '/tmp/kineo_cache/earth2.mp4',
                  status: DownloadStatus.completed,
                  progress: 1.0,
                  downloadedBytes: 512 * 1024 * 1024,
                  totalBytes: 512 * 1024 * 1024,
                  createdAt: 1700000000000,
                ),
                DownloadTask(
                  id: 'dl_active',
                  vodKey: 's1::200',
                  title: '三体',
                  episodeName: '第01集',
                  episodeIndex: 0,
                  sourceUrl: 'https://cdn.example/santi_01.m3u8',
                  status: DownloadStatus.downloading,
                  progress: 0.45,
                  downloadedBytes: 180 * 1024 * 1024,
                  totalBytes: 400 * 1024 * 1024,
                  speedBps: 4.5 * 1024 * 1024,
                  createdAt: 1700000001000,
                ),
              ],
            );
            return fakeDm;
          },
        );
        addTearDown(() {
          env.manager.dispose();
          env.tempDir.deleteSync(recursive: true);
        });

        final launchedVods = <VodItem>[];

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: LibraryPage(
                sourceManager: env.manager,
                onResumeHistory: (_) {},
                onOpenDetail: (_) {},
                onLaunchVod: launchedVods.add,
                onPickLocalVideoPath: () async => '/movies/Interstellar.4K.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Play Local Video quick button
        await tester.tap(find.byKey(const ValueKey('library_play_local_btn')));
        await tester.pumpAndSettle();
        expect(launchedVods.length, 1);
        expect(launchedVods.last.siteKey, 'local_file');
        expect(launchedVods.last.title, 'Interstellar.4K');
        expect(
          launchedVods.last.playSources.first.episodes.first.url,
          '/movies/Interstellar.4K.mkv',
        );

        // 2. Open Direct URL dialog: rejects invalid URL inline, then launches valid stream
        await tester.tap(find.byKey(const ValueKey('library_play_url_btn')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('direct_url_input')),
          'not-a-valid-url',
        );
        await tester.tap(find.byKey(const ValueKey('direct_url_submit_btn')));
        await tester.pumpAndSettle();
        expect(find.textContaining('有效的网络流媒体地址'), findsOneWidget);
        expect(launchedVods.length, 1);

        await tester.enterText(
          find.byKey(const ValueKey('direct_url_input')),
          'https://stream.example.com/live/demo.m3u8',
        );
        await tester.enterText(
          find.byKey(const ValueKey('direct_url_title_input')),
          '测试直链片源',
        );
        await tester.tap(find.byKey(const ValueKey('direct_url_submit_btn')));
        await tester.pumpAndSettle();

        expect(launchedVods.length, 2);
        expect(launchedVods.last.siteKey, 'direct_url');
        expect(launchedVods.last.title, '测试直链片源');
        expect(
          launchedVods.last.playSources.first.episodes.first.url,
          'https://stream.example.com/live/demo.m3u8',
        );

        // 3. Switch to 离线缓存 tab -> renders telemetry, pause/resume/delete & tap-to-play
        expect(find.text('离线缓存 (2)'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('library_seg_downloads')));
        await tester.pumpAndSettle();

        expect(find.text('流浪地球2'), findsOneWidget);
        expect(find.text('三体'), findsOneWidget);
        expect(find.text('已完成'), findsOneWidget);
        expect(find.text('下载中'), findsOneWidget);
        expect(find.textContaining('4.5 MB/s'), findsOneWidget);

        // Pause downloading task -> flips to 已暂停, then Resume
        await tester.tap(find.byKey(const ValueKey('dl_pause_dl_active')));
        await tester.pumpAndSettle();
        expect(fakeDm.pausedIds, contains('dl_active'));
        expect(find.text('已暂停'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('dl_resume_dl_active')));
        await tester.pumpAndSettle();
        expect(fakeDm.resumedIds, contains('dl_active'));

        // Tap completed task -> launches local cached file in PlayerPage.vod
        await tester.tap(find.byKey(const ValueKey('dl_play_dl_done')));
        await tester.pumpAndSettle();
        expect(launchedVods.length, 3);
        expect(launchedVods.last.siteKey, 'local_file');
        expect(launchedVods.last.title, '流浪地球2 · HD国语');
        expect(
          launchedVods.last.playSources.first.episodes.first.url,
          '/tmp/kineo_cache/earth2.mp4',
        );

        // Delete active task -> count drops to (1)
        await tester.tap(find.byKey(const ValueKey('dl_delete_dl_active')));
        await tester.pumpAndSettle();
        expect(fakeDm.deletedIds, contains('dl_active'));
        expect(find.text('离线缓存 (1)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('renders cleanly on narrow mobile viewport with zero overflow',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final env = await _createEnv();
      addTearDown(() {
        env.manager.dispose();
        env.tempDir.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(
            body: LibraryPage(
              sourceManager: env.manager,
              onResumeHistory: (_) {},
              onOpenDetail: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('library_play_local_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('library_play_url_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('library_seg_downloads')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('SettingsPage Global Player Preferences & Offline Cache', () {
    testWidgets(
      'persists extended speed, aspect ratio, PlayerPreferences toggles, subtitle style & clears offline cache',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        late _FakeDownloadManager fakeDm;
        final env = await _createEnv(
          downloadManagerBuilder: (storage) {
            fakeDm = _FakeDownloadManager(
              storage: storage,
              fakeCacheBytes: 256 * 1024 * 1024,
              initialTasks: [
                DownloadTask(
                  id: 'cached_1',
                  vodKey: 's1::1',
                  title: '缓存影片',
                  episodeName: '正片',
                  episodeIndex: 0,
                  sourceUrl: 'https://cdn.example/a.mp4',
                  localPath: '/tmp/a.mp4',
                  status: DownloadStatus.completed,
                  progress: 1.0,
                  totalBytes: 256 * 1024 * 1024,
                  downloadedBytes: 256 * 1024 * 1024,
                  createdAt: 1700000000000,
                ),
              ],
            );
            return fakeDm;
          },
        );
        addTearDown(() {
          env.manager.dispose();
          env.tempDir.deleteSync(recursive: true);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(body: SettingsPage(sourceManager: env.manager)),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> scrollAndTap(Finder finder) async {
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        // Toggle autoNextEpisode (true -> false)
        await scrollAndTap(
          find.byKey(const ValueKey('settings_auto_next_switch')),
        );
        expect(env.storage.getPlayerPreferences().autoNextEpisode, isFalse);

        // Toggle cellularWarningEnabled (true -> false)
        await scrollAndTap(
          find.byKey(const ValueKey('settings_cellular_warning_switch')),
        );
        expect(
          env.storage.getPlayerPreferences().cellularWarningEnabled,
          isFalse,
        );

        // Toggle danmakuProtectSubtitle (true -> false)
        await scrollAndTap(
          find.byKey(const ValueKey('settings_danmaku_protect_subtitle_switch')),
        );
        expect(
          env.storage.getPlayerPreferences().danmakuProtectSubtitle,
          isFalse,
        );

        // Toggle audioPassthrough (false -> true)
        await scrollAndTap(
          find.byKey(const ValueKey('settings_audio_passthrough_switch')),
        );
        expect(env.storage.getPlayerPreferences().audioPassthrough, isTrue);

        // Extended speeds: verify 0.5x, 1.75x, 2.5x exist & persist 1.75x
        expect(find.byKey(const ValueKey('settings_speed_0.5')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings_speed_2.5')), findsOneWidget);
        await scrollAndTap(find.byKey(const ValueKey('settings_speed_1.75')));
        expect(env.storage.defaultSpeed, closeTo(1.75, 0.001));

        // Extended aspect ratios: 拉伸 ('fill') & 去黑边 ('crop21_9')
        expect(find.byKey(const ValueKey('settings_aspect_fill')), findsOneWidget);
        await scrollAndTap(
          find.byKey(const ValueKey('settings_aspect_crop21_9')),
        );
        expect(env.storage.aspectRatioMode, 'crop21_9');

        // Long-press speed 3.0x
        await scrollAndTap(
          find.byKey(const ValueKey('settings_long_press_speed_3.0')),
        );
        expect(
          env.storage.getPlayerPreferences().longPressSpeed,
          closeTo(3.0, 0.001),
        );

        // Subtitle font size & opacity sliders exist and update preferences
        final fontSliderFinder =
            find.byKey(const ValueKey('settings_subtitle_font_slider'));
        await tester.ensureVisible(fontSliderFinder);
        await tester.pumpAndSettle();
        final fontSlider = tester.widget<Slider>(fontSliderFinder);
        fontSlider.onChanged!(36.0);
        await tester.pumpAndSettle();
        expect(
          env.storage.getPlayerPreferences().subtitleStyle.fontSize,
          closeTo(36.0, 0.01),
        );

        final opacitySliderFinder =
            find.byKey(const ValueKey('settings_subtitle_opacity_slider'));
        await tester.ensureVisible(opacitySliderFinder);
        await tester.pumpAndSettle();
        final opacitySlider = tester.widget<Slider>(opacitySliderFinder);
        opacitySlider.onChanged!(0.8);
        await tester.pumpAndSettle();
        expect(
          env.storage.getPlayerPreferences().subtitleStyle.backgroundOpacity,
          closeTo(0.8, 0.01),
        );

        // Offline cache size displayed & clear all works
        final cacheTextFinder =
            find.byKey(const ValueKey('settings_offline_cache_size_text'));
        await tester.ensureVisible(cacheTextFinder);
        await tester.pumpAndSettle();
        expect(find.textContaining('256.0 MB'), findsOneWidget);

        await scrollAndTap(
          find.byKey(const ValueKey('settings_clear_offline_cache_btn')),
        );
        await tester.tap(
          find.byKey(const ValueKey('settings_confirm_clear_offline_btn')),
        );
        await tester.pumpAndSettle();

        expect(fakeDm.clearedAll, isTrue);
        expect(find.textContaining('0 B'), findsOneWidget);

        // Relocated '弹幕设置' section still omitted
        expect(find.text('弹幕设置'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('renders extended player settings cleanly on narrow mobile screen',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final env = await _createEnv();
      addTearDown(() {
        env.manager.dispose();
        env.tempDir.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(body: SettingsPage(sourceManager: env.manager)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('settings_clear_offline_cache_btn')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
