import 'dart:io';

import 'package:kineo/core/models/live_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/epg_service.dart';
import 'package:kineo/core/sources/live_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/duanju_page.dart';
import 'package:kineo/ui/pages/live_page.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubCmsEngine extends CmsSourceEngine {
  _StubCmsEngine({required this.homes, required this.categories});

  final Map<String, HomePageData> homes;
  final Map<String, List<VodItem>> categories;

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async =>
      homes[site.key] ?? const HomePageData();

  @override
  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
  }) async =>
      categories['${site.key}::$typeId::$page'] ?? const [];
}

class _StubLiveEngine extends LiveEngine {
  @override
  Future<LivePlaylistData> fetchWithMeta(String url) async {
    return const LivePlaylistData(
      tvgUrl: 'https://epg.stub/guide.xml.gz',
      groups: [
        LiveGroup(
          name: '央视',
          channels: [
            LiveChannel(
              name: 'CCTV-1',
              urls: ['https://stream.stub/cctv1.m3u8'],
              epgId: 'CCTV1',
              groupName: '央视',
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<Map<int, LiveLineProbeResult>> probeGroupChannels(
    List<LiveChannel> channels, {
    int concurrency = 6,
    int maxLinesPerChannel = 2,
    Duration timeout = const Duration(seconds: 5),
    void Function(int channelIndex, LiveLineProbeResult result)?
        onChannelProbed,
    bool Function()? isCancelled,
  }) async {
    final out = <int, LiveLineProbeResult>{};
    for (var i = 0; i < channels.length; i++) {
      final r = LiveLineProbeResult(
        url: channels[i].urls.first,
        ok: true,
        statusCode: 200,
        latencyMs: 42,
        speedBps: 512000,
      );
      out[i] = r;
      onChannelProbed?.call(i, r);
    }
    return out;
  }
}

class _StubEpgService extends EpgService {
  _StubEpgService({required super.storage});

  @override
  Future<EpgProgramMap> loadFeed(
    String epgUrl, {
    bool forceRefresh = false,
  }) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return {
      'cctv1': [
        EpgProgram(
          title: '新闻联播',
          start: '2026-12-10 19:00',
          end: '2026-12-10 19:30',
          startTs: nowSec - 600,
          endTs: nowSec + 1200,
        ),
      ],
    };
  }
}

void main() {
  testWidgets(
      'DuanjuPage, LivePage (EPG + batch probe), and SettingsPage render cleanly with zero overflow',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_ui_enh_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();

    const cmsSite = SiteConfig(
      key: 'dj_site',
      name: '短剧测试站',
      type: SiteType.cmsJson,
      apiUrl: 'https://dj.test/api',
    );
    await storage.saveSites([cmsSite]);

    final cms = _StubCmsEngine(
      homes: {
        'dj_site': const HomePageData(
          categories: [VodCategory(typeId: '99', typeName: '短剧')],
        ),
      },
      categories: {
        'dj_site::99::1': const [
          VodItem(
            id: '1',
            siteKey: 'dj_site',
            siteName: '短剧测试站',
            title: '逆袭人生80集',
            remarks: '全80集',
          ),
        ],
      },
    );

    final manager = SourceManager(
      storage: storage,
      cmsEngine: cms,
      liveEngine: _StubLiveEngine(),
      epgService: _StubEpgService(storage: storage),
    );
    await manager.init();

    // 1. DuanjuPage renders detected source & aggregated short drama card cleanly
    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.dark(),
        home: DuanjuPage(
          sourceManager: manager,
          onOpenDetail: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('短剧聚合'), findsOneWidget);
    expect(find.text('已发现 1 个短剧源'), findsOneWidget);
    expect(find.text('逆袭人生80集'), findsAtLeastNWidgets(1));

    // 2. SettingsPage renders VOD M3U8 Ad Filter, Default EPG, and Subtitle cache controls
    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.dark(),
        home: Scaffold(
          body: SettingsPage(sourceManager: manager),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('默认 EPG 节目单'), findsOneWidget);
    expect(find.text('VOD M3U8 去广告引擎'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings_clear_subtitle_cache_btn')),
      findsOneWidget,
    );

    // 3. LivePage renders EPG program preview & executes batch probe showing 42ms badge
    await manager.addCustomLiveSource(
      const LiveSourceConfig(
        name: '测试直播',
        url: 'https://live.stub/list.m3u',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.dark(),
        home: Scaffold(
          body: LivePage(
            sourceManager: manager,
            onGoSettings: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('live_batch_probe_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('live_epg_btn')), findsOneWidget);
    expect(find.text('CCTV-1'), findsOneWidget);
    expect(find.textContaining('新闻联播'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('live_batch_probe_btn')));
    await tester.pumpAndSettle();
    expect(find.text('42ms'), findsOneWidget);
    expect(find.byKey(const ValueKey('live_sort_latency_pill')), findsOneWidget);
  });

  testWidgets(
      'Mobile LivePage places source/route switcher on dedicated row unobstructed by batch probe and EPG buttons',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_live_mobile_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();

    final manager = SourceManager(
      storage: storage,
      liveEngine: _StubLiveEngine(),
      epgService: _StubEpgService(storage: storage),
    );
    await manager.init();
    await manager.addCustomLiveSource(
      const LiveSourceConfig(
        name: '电信高清线路',
        url: 'https://live.stub/line1.m3u',
      ),
    );
    await manager.addCustomLiveSource(
      const LiveSourceConfig(
        name: '联通备用线路',
        url: 'https://live.stub/line2.m3u',
      ),
    );
    await manager.addCustomLiveSource(
      const LiveSourceConfig(
        name: '移动极速线路',
        url: 'https://live.stub/line3.m3u',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.dark(),
        home: Scaffold(
          body: LivePage(
            sourceManager: manager,
            onGoSettings: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final src0 = find.byKey(const ValueKey('live_src_0'));
    final src1 = find.byKey(const ValueKey('live_src_1'));
    final probeBtn = find.byKey(const ValueKey('live_batch_probe_btn'));
    final epgBtn = find.byKey(const ValueKey('live_epg_btn'));

    expect(src0, findsOneWidget);
    expect(src1, findsOneWidget);
    expect(probeBtn, findsOneWidget);
    expect(epgBtn, findsOneWidget);

    final src0Rect = tester.getRect(src0);
    final src1Rect = tester.getRect(src1);
    final probeRect = tester.getRect(probeBtn);
    final epgRect = tester.getRect(epgBtn);

    // Source/route pills have full width & live cleanly above action buttons with zero overlap.
    expect(src0Rect.width, greaterThan(60));
    expect(src1Rect.width, greaterThan(60));
    expect(src0Rect.overlaps(probeRect), isFalse);
    expect(src0Rect.overlaps(epgRect), isFalse);
    expect(src1Rect.overlaps(probeRect), isFalse);
    expect(src1Rect.overlaps(epgRect), isFalse);
    expect(src0Rect.bottom, lessThanOrEqualTo(probeRect.top));
    expect(src0Rect.bottom, lessThanOrEqualTo(epgRect.top));

    // Switching route and triggering batch probe both work cleanly with zero overflow.
    await tester.tap(src1);
    await tester.pumpAndSettle();
    await tester.tap(probeBtn);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('live_sort_latency_pill')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
