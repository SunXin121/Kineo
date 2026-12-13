import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/cloud/baidu_drive.dart';
import 'package:kineo/core/cloud/pan_resolver.dart';
import 'package:kineo/core/cloud/quark_drive.dart';
import 'package:kineo/core/cloud/uc_drive.dart';
import 'package:kineo/core/danmaku/danmaku_models.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/pansou/pansou_models.dart';
import 'package:kineo/core/player/m3u8_ad_filter.dart';
import 'package:kineo/core/sources/lan_push_server.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/config_backup_service.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _OfflineQuarkDrive extends QuarkDriveEngine {
  @override
  Future<CloudAccountInfo?> verifyCookie(String cookie) async => null;
}

class _OfflineUcDrive extends UcDriveEngine {
  @override
  Future<CloudAccountInfo?> verifyCookie(String cookie) async => null;
}

class _OfflineBaiduDrive extends BaiduDriveEngine {
  @override
  Future<CloudAccountInfo?> verifyCookie(String cookie) async => null;
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    required this.name,
    required this.bytes,
  }) : uri = Uri.file('/tmp/$name');

  @override
  final String name;

  @override
  final Uri uri;

  final Uint8List bytes;

  @override
  Never get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => bytes.length;

  @override
  Future<int?> length() async => bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(bytes);
}

class _FakeFilePickerPlatform extends FilePickerPlatform {
  _FakeFilePickerPlatform({
    required this.saveDir,
  });

  final Directory saveDir;
  PlatformFile? nextPickedFile;
  bool throwOnSave = false;
  int saveCalls = 0;
  int pickCalls = 0;
  String? lastSavedFileName;
  Uint8List? lastSavedBytes;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    saveCalls++;
    if (throwOnSave) {
      throw MissingPluginException('No native save dialog');
    }
    lastSavedFileName = fileName;
    lastSavedBytes = bytes;
    final out = File('${saveDir.path}/$fileName');
    await out.writeAsBytes(bytes, flush: true);
    return out.uri;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    pickCalls++;
    return nextPickedFile;
  }
}

Future<void> _settleIo(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pumpAndSettle();
}

Future<({StorageService storage, SourceManager manager, Directory backupDir})>
    _createEnv({
  required Directory rootDir,
  Map<String, Object> initialPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final supportDir = Directory('${rootDir.path}/support')..createSync(recursive: true);
  final backupDir = Directory('${rootDir.path}/backups')..createSync(recursive: true);
  final storage = StorageService(supportDirectory: supportDir);
  await storage.init();
  final resolver = PanResolver(
    storage: storage,
    quarkDrive: _OfflineQuarkDrive(),
    ucDrive: _OfflineUcDrive(),
    baiduDrive: _OfflineBaiduDrive(),
  );
  final backupService = ConfigBackupService(backupDirectoryOverride: backupDir);
  final manager = SourceManager(
    storage: storage,
    panResolver: resolver,
    configBackupService: backupService,
  );
  await manager.init();
  return (storage: storage, manager: manager, backupDir: backupDir);
}

Future<void> _seedRichConfig(StorageService storage, SourceManager manager) async {
  await storage.setSubscriptionUrl('https://sub.example.com/kineo_sources.json');
  await storage.saveSites(const [
    SiteConfig(
      key: 'wogg_4k',
      name: '玩偶哥哥 4K',
      type: SiteType.panHtml,
      apiUrl: 'https://wogg.example.com',
      order: 1,
    ),
    SiteConfig(
      key: 'cms_fast',
      name: '极速采集站',
      type: SiteType.cmsJson,
      apiUrl: 'https://cms.example.com/api.php/provide/vod/',
      order: 2,
    ),
  ]);
  await storage.setActiveSiteKey('cms_fast');
  await storage.saveDuanjuSources(const [
    SiteConfig(
      key: 'hongguo_dj',
      name: '红果短剧',
      type: SiteType.cmsJson,
      apiUrl: 'https://duanju.example.com/api.php/provide/vod/',
      danmakuUrl: 'https://duanju.example.com/danmaku/{vodId}/{playId}.xml',
      order: 0,
    ),
  ]);
  await storage.saveLiveSources(const [
    LiveSourceConfig(
      name: '高清卫视',
      url: 'https://live.example.com/tv.m3u',
      epgUrl: 'https://epg.example.com/tv.xml.gz',
    ),
  ]);
  await storage.setDefaultEpgUrl('https://epg.example.com/default.xml.gz');
  await storage.setThemeMode(KineoThemeMode.light);
  await storage.setDoubanScrapeEnabled(false);
  await storage.setHardwareDecode(false);
  await storage.setDefaultSpeed(1.5);
  await storage.setAspectRatioMode('16:9');
  await storage.savePansouSettings(
    const PansouSettings(
      enabled: true,
      apiUrl: 'https://pansou.example.com',
      username: 'alice',
      password: 'secret-password',
      keywordBlacklist: ['枪版', '预告'],
      prioritizeConfigured: false,
      autoCheck: false,
      enabledCloudTypes: ['quark', 'baidu'],
    ),
  );
  await storage.saveDanmakuSettings(
    const DanmakuSettings(
      enabled: true,
      sourceOrder: ['douban', '360', 'bilibili', 'dandan'],
      bilibiliCookie: 'SESSDATA=custom-dm-token',
      enableThirdPartyFallback: false,
      maxCount: 10000,
      traditionalToSimplified: true,
      opacity: 0.72,
      fontSize: 44.0,
    ),
  );
  await storage.addDanmakuFilter(
    pattern: '剧透',
    isRegex: false,
    note: '防剧透',
  );
  await storage.addDanmakuFilter(
    pattern: r'^刷屏\d+$',
    isRegex: true,
    note: '正则屏蔽',
  );
  await storage.saveAdFilterConfig(
    const M3u8AdFilterConfig(
      enabled: true,
      filterDiscontinuityAds: false,
      stripDiscontinuity: true,
      customKeywords: ['promo_cdn', '/adv/'],
      customRegexPatterns: [r'ad_\d+\.ts$'],
    ),
  );
  await storage.setQuarkCookie('__pus=quark_secret_123');
  await storage.setUcCookie('__pus=uc_secret_456');
  await storage.setBaiduCookie('BDUSS=bd_secret_789; STOKEN=st_secret');
  await storage.setTmdbToken('tmdb_bearer_secret');

  await storage.upsertWatchHistory(
    const WatchHistoryItem(
      vodKey: 'cms_fast::101',
      siteKey: 'cms_fast',
      siteName: '极速采集站',
      vodId: '101',
      title: '星际穿越',
      year: '2014',
      episodeName: '正片',
      episodeIndex: 0,
      positionMs: 1200000,
      durationMs: 7200000,
      updatedAt: 1733800000000,
    ),
  );
  await storage.addFavorite(
    const FavoriteItem(
      vodKey: 'wogg_4k::202',
      siteKey: 'wogg_4k',
      siteName: '玩偶哥哥 4K',
      vodId: '202',
      title: '沙丘2',
      year: '2024',
      addedAt: 1733800001000,
    ),
  );
  await storage.addSearchHistory('庆余年');
  await storage.addSearchHistory('沙丘');
  await storage.saveDanmakuMemory(
    const DanmakuMemoryRecord(
      mediaKey: 'movie::interstellar',
      animeId: 4242,
      animeTitle: '星际穿越',
      updatedAt: 1733800002000,
    ),
  );

  await manager.reloadFromStorage();
}

void main() {
  group('ConfigBackupService', () {
    test('full round-trip export -> parse -> replace restores every setting and user record', () async {
      final rootA = Directory.systemTemp.createTempSync('kineo_bak_a_');
      final rootB = Directory.systemTemp.createTempSync('kineo_bak_b_');
      addTearDown(() {
        rootA.deleteSync(recursive: true);
        rootB.deleteSync(recursive: true);
      });

      final envA = await _createEnv(rootDir: rootA);
      await _seedRichConfig(envA.storage, envA.manager);

      final jsonStr = envA.manager.configBackupService.exportJson(
        envA.storage,
        options: const ConfigExportOptions(
          includeCredentials: true,
          includeUserData: true,
        ),
        exportedAt: DateTime.utc(2026, 12, 10, 6, 30, 0),
      );

      expect(ConfigBackupService.isKineoConfigBackupText(jsonStr), isTrue);

      final envB = await _createEnv(rootDir: rootB);
      final bundle = envB.manager.configBackupService.parseBackupText(
        jsonStr,
        subscriptionLoader: envB.manager.subscriptionLoader,
      );
      expect(bundle.summary.siteCount, 2);
      expect(bundle.summary.liveCount, 1);
      expect(bundle.summary.credentialCount, 6);
      expect(bundle.summary.watchHistoryCount, 1);
      expect(bundle.summary.favoritesCount, 1);
      expect(bundle.summary.searchHistoryCount, 2);
      expect(bundle.summary.danmakuMemoryCount, 1);

      final result = await envB.manager.configBackupService.applyBackup(
        envB.manager,
        bundle,
        options: const ConfigImportOptions(
          mode: ConfigImportMode.replace,
          importCredentials: true,
          importUserData: true,
        ),
      );

      expect(result.sitesImported, 2);
      expect(result.liveSourcesImported, 1);
      expect(result.credentialsImported, 6);
      expect(result.danmakuFiltersImported, 2);
      expect(result.watchHistoryImported, 1);
      expect(result.favoritesImported, 1);

      // Verify StorageService & in-memory SourceManager match 1:1
      expect(envB.storage.subscriptionUrl, 'https://sub.example.com/kineo_sources.json');
      expect(envB.manager.sites.map((s) => s.key).toList(), ['wogg_4k', 'cms_fast']);
      expect(envB.manager.activeSiteKey, 'cms_fast');
      expect(envB.manager.liveSources.single.epgUrl, 'https://epg.example.com/tv.xml.gz');
      expect(envB.storage.defaultEpgUrl, 'https://epg.example.com/default.xml.gz');
      expect(envB.manager.themeMode, KineoThemeMode.light);
      expect(envB.storage.themeMode, KineoThemeMode.light);
      expect(envB.storage.doubanScrapeEnabled, isFalse);
      expect(envB.storage.hardwareDecode, isFalse);
      expect(envB.storage.defaultSpeed, 1.5);
      expect(envB.storage.aspectRatioMode, '16:9');

      final ps = envB.storage.getPansouSettings();
      expect(ps.apiUrl, 'https://pansou.example.com');
      expect(ps.username, 'alice');
      expect(ps.password, 'secret-password');
      expect(ps.keywordBlacklist, ['枪版', '预告']);
      expect(ps.enabledCloudTypes, ['quark', 'baidu']);

      // Legacy unsupported clouds (e.g. 115/aliyun) are filtered to quark/uc/baidu only
      final sanitizedLegacyPs = PansouSettings.fromJson({
        'enabledCloudTypes': ['quark', '115', 'aliyun', 'uc', 'xunlei'],
      });
      expect(sanitizedLegacyPs.enabledCloudTypes, ['quark', 'uc']);

      final dm = envB.storage.getDanmakuSettings();
      expect(dm.sourceOrder, ['douban', '360', 'bilibili', 'dandan']);
      expect(dm.bilibiliCookie, 'SESSDATA=custom-dm-token');
      expect(dm.enableThirdPartyFallback, isFalse);
      expect(dm.maxCount, 10000);
      expect(dm.traditionalToSimplified, isTrue);
      expect(dm.opacity, closeTo(0.72, 0.001));
      expect(envB.storage.getDanmakuFilters(), hasLength(2));

      final ad = envB.storage.getAdFilterConfig();
      expect(ad.filterDiscontinuityAds, isFalse);
      expect(ad.customKeywords, ['promo_cdn', '/adv/']);
      expect(ad.customRegexPatterns, [r'ad_\d+\.ts$']);

      expect(envB.storage.quarkCookie, '__pus=quark_secret_123');
      expect(envB.storage.ucCookie, '__pus=uc_secret_456');
      expect(envB.storage.baiduCookie, 'BDUSS=bd_secret_789; STOKEN=st_secret');
      expect(envB.storage.tmdbToken, 'tmdb_bearer_secret');

      expect(envB.storage.getWatchHistory().single.title, '星际穿越');
      expect(envB.storage.getFavorites().single.title, '沙丘2');
      expect(envB.storage.getSearchHistory(), ['沙丘', '庆余年']);
      expect(
        envB.storage.getDanmakuMemory('movie::interstellar')?.animeId,
        4242,
      );
    });

    test('sanitized export strips credentials and optional user data completely', () async {
      final root = Directory.systemTemp.createTempSync('kineo_bak_strip_');
      addTearDown(() => root.deleteSync(recursive: true));

      final env = await _createEnv(rootDir: root);
      await _seedRichConfig(env.storage, env.manager);

      final jsonStr = env.manager.configBackupService.exportJson(
        env.storage,
        options: const ConfigExportOptions(
          includeCredentials: false,
          includeUserData: false,
        ),
      );
      final map = jsonDecode(jsonStr) as Map<String, dynamic>;
      expect(map['includesCredentials'], isFalse);
      expect(map['includesUserData'], isFalse);
      expect(map.containsKey('credentials'), isFalse);
      expect(map.containsKey('userData'), isFalse);

      final cfg = map['config'] as Map<String, dynamic>;
      final ps = cfg['pansou'] as Map<String, dynamic>;
      expect(ps['apiUrl'], 'https://pansou.example.com');
      expect(ps['username'], '');
      expect(ps['password'], '');

      final dm = cfg['danmaku'] as Map<String, dynamic>;
      expect(dm['sourceOrder'], ['douban', '360', 'bilibili', 'dandan']);
      expect(dm['bilibiliCookie'], '');
      expect(dm['doubanCookie'], '');
      expect(dm['dandanplayAccount'], '');
      expect(dm['dandanplayPassword'], '');

      expect(jsonStr, isNot(contains('quark_secret_123')));
      expect(jsonStr, isNot(contains('bd_secret_789')));
      expect(jsonStr, isNot(contains('tmdb_bearer_secret')));
      expect(jsonStr, isNot(contains('secret-password')));
      expect(jsonStr, isNot(contains('custom-dm-token')));
    });

    test('merge mode preserves existing local sites, cookies, newer progress and filters', () async {
      final rootSrc = Directory.systemTemp.createTempSync('kineo_bak_m_src_');
      final rootDst = Directory.systemTemp.createTempSync('kineo_bak_m_dst_');
      addTearDown(() {
        rootSrc.deleteSync(recursive: true);
        rootDst.deleteSync(recursive: true);
      });

      final src = await _createEnv(rootDir: rootSrc);
      await _seedRichConfig(src.storage, src.manager);
      // Export WITHOUT credentials, WITH userData (older history timestamp)
      final exportedNoCreds = src.manager.configBackupService.exportJson(
        src.storage,
        options: const ConfigExportOptions(
          includeCredentials: false,
          includeUserData: true,
        ),
      );

      final dst = await _createEnv(rootDir: rootDst);
      await dst.storage.saveSites(const [
        SiteConfig(
          key: 'local_only',
          name: '本地保留站',
          type: SiteType.cmsJson,
          apiUrl: 'https://local.example.com/api',
          order: 0,
        ),
      ]);
      await dst.storage.setQuarkCookie('local_quark_keep');
      await dst.storage.savePansouSettings(
        const PansouSettings(
          apiUrl: 'https://old.pansou',
          username: 'local_user',
          password: 'local_password',
        ),
      );
      await dst.storage.addDanmakuFilter(pattern: '本地词');
      // Newer progress for same movie 星际穿越
      await dst.storage.upsertWatchHistory(
        const WatchHistoryItem(
          vodKey: 'local_only::999',
          siteKey: 'local_only',
          siteName: '本地保留站',
          vodId: '999',
          title: '星际穿越',
          year: '2014',
          episodeName: '正片',
          positionMs: 3600000,
          durationMs: 7200000,
          updatedAt: 1733900000000,
        ),
      );
      await dst.manager.reloadFromStorage();

      final bundle = dst.manager.configBackupService.parseBackupText(
        exportedNoCreds,
      );
      await dst.manager.configBackupService.applyBackup(
        dst.manager,
        bundle,
        options: const ConfigImportOptions(
          mode: ConfigImportMode.merge,
          importCredentials: true,
          importUserData: true,
        ),
      );

      // Merged sites contain both local_only and imported sites
      expect(
        dst.manager.sites.map((s) => s.key).toList(),
        ['local_only', 'wogg_4k', 'cms_fast'],
      );
      // Existing local cookie & pansou creds NOT wiped by credential-free backup
      expect(dst.storage.quarkCookie, 'local_quark_keep');
      expect(dst.storage.getPansouSettings().username, 'local_user');
      expect(dst.storage.getPansouSettings().password, 'local_password');
      // Danmaku filters merged (1 local + 2 imported)
      expect(dst.storage.getDanmakuFilters(), hasLength(3));
      // Newer local watch progress preserved over older backup row for same movie
      final hist = dst.storage.getWatchHistory();
      expect(hist, hasLength(1));
      expect(hist.single.positionMs, 3600000);
    });

    test('parses Base64 backup, legacy TVBox JSON, invalid regex warnings, and rejects malformed input', () async {
      final service = const ConfigBackupService();

      // 1. Base64 wrapped Kineo backup with invalid regex + future schemaVersion + bad speed/aspect
      final rawObj = {
        'format': ConfigBackupService.formatId,
        'schemaVersion': 99,
        'config': {
          'defaultSpeed': 99.0,
          'aspectRatioMode': 'weird_ratio',
          'danmakuFilters': [
            {'pattern': '正常关键词', 'isRegex': false},
            {'pattern': '[unclosed_regex', 'isRegex': true},
          ],
        },
      };
      final b64 = base64Encode(utf8.encode(jsonEncode(rawObj)));
      final parsedB64 = service.parseBackupText(b64);
      expect(parsedB64.defaultSpeed, 4.0);
      expect(parsedB64.aspectRatioMode, 'fit');
      expect(parsedB64.danmakuFilters, hasLength(1));
      expect(parsedB64.warnings, hasLength(2));

      // 2. Legacy commented TVBox subscription JSON
      const tvbox = '''
// comment
{
  "sites": [
    {"key": "tvb_1", "name": "TVBox 站点", "type": 1, "api": "https://tvb.example.com/api"}
  ],
  "lives": [
    {"name": "TVBox 直播", "url": "https://tvb.example.com/live.m3u"}
  ]
}
''';
      expect(ConfigBackupService.isKineoConfigBackupText(tvbox), isFalse);
      final parsedLegacy = service.parseBackupText(tvbox);
      expect(parsedLegacy.isLegacySubscriptionOnly, isTrue);
      expect(parsedLegacy.sites, hasLength(1));
      expect(parsedLegacy.liveSources, hasLength(1));

      // 3. Invalid inputs throw FormatException
      expect(() => service.parseBackupText(''), throwsFormatException);
      expect(() => service.parseBackupText('not json at all'), throwsFormatException);
      expect(() => service.parseBackupText('{}'), throwsFormatException);
    });

    test('exports to local timestamped file, discovers sorted backups, and reads file back', () async {
      final root = Directory.systemTemp.createTempSync('kineo_bak_io_');
      addTearDown(() => root.deleteSync(recursive: true));

      final env = await _createEnv(rootDir: root);
      await _seedRichConfig(env.storage, env.manager);

      final file1 = await env.manager.configBackupService.exportToFile(
        env.storage,
        now: DateTime(2026, 12, 10, 14, 0, 1),
      );
      final file2 = await env.manager.configBackupService.exportToFile(
        env.storage,
        now: DateTime(2026, 12, 10, 14, 5, 9),
      );
      // Unrelated json file should be ignored by discovery
      File('${env.backupDir.path}/other_notes.json').writeAsStringSync('{"a":1}');

      expect(file1.existsSync(), isTrue);
      expect(file2.existsSync(), isTrue);
      expect(file1.path, endsWith('kineo_config_20261210_140001.json'));
      expect(file2.path, endsWith('kineo_config_20261210_140509.json'));

      // Make file2 strictly newer on mtime for deterministic sort assertion
      file1.setLastModifiedSync(DateTime(2026, 12, 10, 14, 0, 1));
      file2.setLastModifiedSync(DateTime(2026, 12, 10, 14, 5, 9));

      final listed = await env.manager.configBackupService.listLocalBackupFiles(
        storage: env.storage,
      );
      expect(listed.map((f) => f.fileName).toList(), [
        'kineo_config_20261210_140509.json',
        'kineo_config_20261210_140001.json',
      ]);

      // Read back with surrounding quotes (common on macOS/Windows drag-drop)
      final readBundle = await env.manager.configBackupService.readBackupFile(
        '"${file2.path}"',
      );
      expect(readBundle.summary.siteCount, 2);
      expect(readBundle.summary.credentialCount, 6);
    });
  });

  group('LanPushServer full config export & restore', () {
    test('GET /api/export downloads config attachment and POST full_config restores device', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
      final rootA = Directory.systemTemp.createTempSync('kineo_lan_exp_a_');
      final rootB = Directory.systemTemp.createTempSync('kineo_lan_exp_b_');
      addTearDown(() {
        rootA.deleteSync(recursive: true);
        rootB.deleteSync(recursive: true);
      });

      final envA = await _createEnv(rootDir: rootA);
      await _seedRichConfig(envA.storage, envA.manager);

      final envB = await _createEnv(rootDir: rootB);

      final server = LanPushServer(
        preferredPort: 0,
        onExportConfig: ({
          required bool includeCredentials,
          required bool includeUserData,
        }) async =>
            envA.manager.configBackupService.exportJson(
          envA.storage,
          options: ConfigExportOptions(
            includeCredentials: includeCredentials,
            includeUserData: includeUserData,
          ),
        ),
        onPush: (payload) =>
            LanPushServer.applyPayloadToSourceManager(envB.manager, payload),
      );
      addTearDown(server.stop);
      await server.start();
      final port = server.port!;

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // 1. GET / serves file-upload-only backup UI without paste textarea or checkboxes
      final homeReq = await client.getUrl(Uri.parse('http://127.0.0.1:$port/'));
      final homeRes = await homeReq.close();
      final html = await utf8.decodeStream(homeRes);
      expect(homeRes.statusCode, HttpStatus.ok);
      expect(html, contains('配置备份'));
      expect(html, contains('选择配置文件 (.json)'));
      expect(html, contains('下载全部配置文件 (.json)'));
      expect(html, contains('/api/export'));
      expect(html, isNot(contains('id="backupText"')));
      expect(html, isNot(contains('id="expCreds"')));
      expect(html, isNot(contains('id="impCreds"')));

      // 2. GET /api/export?credentials=0&userdata=0 returns sanitized JSON attachment
      final sanitizedReq = await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/api/export?credentials=0&userdata=0'),
      );
      final sanitizedRes = await sanitizedReq.close();
      final sanitizedBody = await utf8.decodeStream(sanitizedRes);
      expect(sanitizedRes.statusCode, HttpStatus.ok);
      expect(
        sanitizedRes.headers.value('content-disposition'),
        contains('kineo_config_'),
      );
      expect(sanitizedBody, isNot(contains('quark_secret_123')));

      // 3. GET /api/export?credentials=1&userdata=1 returns complete backup
      final fullReq = await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/api/export?credentials=1&userdata=1'),
      );
      final fullRes = await fullReq.close();
      final fullBody = await utf8.decodeStream(fullRes);
      expect(fullRes.statusCode, HttpStatus.ok);
      expect(fullBody, contains('quark_secret_123'));

      // 4. POST /api/push type=full_config restores envB cleanly
      final postReq =
          await client.postUrl(Uri.parse('http://127.0.0.1:$port/api/push'));
      postReq.headers.contentType = ContentType.json;
      postReq.write(
        jsonEncode({
          'type': 'full_config',
          'value': fullBody,
          'mode': 'replace',
          'importCredentials': true,
          'importUserData': true,
        }),
      );
      final postRes = await postReq.close();
      final postJson =
          jsonDecode(await utf8.decodeStream(postRes)) as Map<String, dynamic>;
      expect(postRes.statusCode, HttpStatus.ok);
      expect(postJson['ok'], isTrue);
      expect(postJson['siteCount'], 2);
      expect(envB.manager.themeMode, KineoThemeMode.light);
      expect(envB.storage.quarkCookie, '__pus=quark_secret_123');
      expect(envB.storage.defaultEpgUrl, 'https://epg.example.com/default.xml.gz');
      }, _RealHttpOverrides());
    });
  });

  group('SettingsPage file-based backup & cloud selector UI', () {
    testWidgets(
      'exports full config via platform file picker, imports via platform picker with zero clipboard/paste UI, and restricts cloud selector to Quark/UC/Baidu',
      (tester) async {
        final rootA = Directory.systemTemp.createTempSync('kineo_ui_bak_a_');
        final rootB = Directory.systemTemp.createTempSync('kineo_ui_bak_b_');
        final rootC = Directory.systemTemp.createTempSync('kineo_ui_bak_c_');
        final pickerSaveDir =
            Directory.systemTemp.createTempSync('kineo_ui_picker_');
        addTearDown(() {
          rootA.deleteSync(recursive: true);
          rootB.deleteSync(recursive: true);
          rootC.deleteSync(recursive: true);
          pickerSaveDir.deleteSync(recursive: true);
        });

        final origPicker = FilePickerPlatform.instance;
        final fakePicker = _FakeFilePickerPlatform(saveDir: pickerSaveDir);
        FilePickerPlatform.instance = fakePicker;
        addTearDown(() => FilePickerPlatform.instance = origPicker);

        final envA = (await tester.runAsync(() async {
          final env = await _createEnv(rootDir: rootA);
          await _seedRichConfig(env.storage, env.manager);
          return env;
        }))!;

        // 1. Desktop viewport (1280x800): verify simplified UI + cloud drive selector
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(body: SettingsPage(sourceManager: envA.manager)),
          ),
        );
        await tester.pumpAndSettle();

        // Streamlined Settings: no Appearance & Theme, no TV Quick Actions,
        // no phone QR push, no PanSou cloud-scope selector, backup at bottom
        expect(find.text('TV / 快捷操作'), findsNothing);
        expect(find.text('外观与主题'), findsNothing);
        expect(find.text('手机扫码推送（TV 推荐）'), findsNothing);
        expect(find.text('配置备份与恢复'), findsOneWidget);
        expect(find.text('一键导入导出配置'), findsNothing);
        expect(find.text('一键复制配置'), findsNothing);
        expect(find.text('从剪贴板导入'), findsNothing);
        expect(
          find.byKey(const ValueKey('settings_backup_toggle_credentials')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('settings_backup_toggle_userdata')),
          findsNothing,
        );

        // Cloud drive scope selector removed from Settings (moved to cloud search UI)
        for (final code in const [
          'quark',
          'uc',
          'baidu',
          'tianyi',
          '123',
          'mobile',
          '115',
          'aliyun',
          'xunlei',
        ]) {
          expect(
            find.byKey(ValueKey('settings_pansou_cloud_$code')),
            findsNothing,
          );
        }

        // All 3 cloud cards unify actions to (扫码登录, 粘贴, 清理)
        expect(find.text('扫码登录'), findsNWidgets(3));
        expect(find.text('粘贴'), findsNWidgets(3));
        expect(find.text('清理'), findsNWidgets(3));

        // 播放器与关于 removed; 关于 is placed at the bottom (below 配置备份与恢复)
        expect(find.text('播放器与关于'), findsNothing);
        expect(find.text('关于'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('关于')).dy,
          greaterThan(tester.getTopLeft(find.text('配置备份与恢复')).dy),
        );

        // Export full config via native save picker
        final exportFileBtn =
            find.byKey(const ValueKey('settings_config_export_file_btn'));
        await tester.ensureVisible(exportFileBtn);
        await tester.tap(exportFileBtn);
        await _settleIo(tester);

        expect(fakePicker.saveCalls, 1);
        expect(fakePicker.lastSavedBytes, isNotNull);
        final exportedJson = utf8.decode(fakePicker.lastSavedBytes!);
        expect(exportedJson, contains('"format": "kineo_config_backup"'));
        expect(exportedJson, contains('quark_secret_123'));
        expect(exportedJson, contains('星际穿越'));
        expect(find.textContaining('最近导出：'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 2. Fresh device on narrow mobile viewport (390x844): import directly via platform picker
        final envB = (await tester.runAsync(() async {
          return _createEnv(rootDir: rootB);
        }))!;

        fakePicker.nextPickedFile = _FakePlatformFile(
          name: fakePicker.lastSavedFileName ?? 'kineo_config_test.json',
          bytes: fakePicker.lastSavedBytes!,
        );

        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(body: SettingsPage(sourceManager: envB.manager)),
          ),
        );
        await tester.pumpAndSettle();

        // Verify 4-button action bar fits cleanly in 2×2 grid on 390px mobile!
        final pasteJsonRect =
            tester.getRect(find.byKey(const ValueKey('settings_paste_json_btn')));
        final addSiteRect =
            tester.getRect(find.byKey(const ValueKey('settings_add_site_btn')));
        final addDuanjuRect =
            tester.getRect(find.byKey(const ValueKey('settings_add_duanju_btn')));
        final addLiveRect =
            tester.getRect(find.byKey(const ValueKey('settings_add_live_btn')));
        expect((pasteJsonRect.top - addSiteRect.top).abs(), lessThan(2.0));
        expect((addDuanjuRect.top - addLiveRect.top).abs(), lessThan(2.0));
        expect(addDuanjuRect.top, greaterThan(pasteJsonRect.bottom));
        expect(addSiteRect.right, lessThanOrEqualTo(390.0));
        expect(addLiveRect.right, lessThanOrEqualTo(390.0));

        final exportBtnMob =
            find.byKey(const ValueKey('settings_config_export_file_btn'));
        final importFileBtn =
            find.byKey(const ValueKey('settings_config_import_file_btn'));
        final lanSyncBtnMob =
            find.byKey(const ValueKey('settings_config_lan_sync_btn'));
        await tester.ensureVisible(importFileBtn);
        await tester.pumpAndSettle();
        final expRect = tester.getRect(exportBtnMob);
        final impRect = tester.getRect(importFileBtn);
        final lanRect = tester.getRect(lanSyncBtnMob);
        expect((expRect.top - impRect.top).abs(), lessThan(2.0));
        expect((impRect.top - lanRect.top).abs(), lessThan(2.0));
        expect(lanRect.right, lessThanOrEqualTo(390.0));

        await tester.tap(importFileBtn);
        await _settleIo(tester);

        expect(fakePicker.pickCalls, 1);

        // Clean confirmation dialog: preview card + mode selection, NO paste/path fields
        expect(
          find.byKey(const ValueKey('config_import_preview_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('config_import_raw_field')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('config_import_path_field')),
          findsNothing,
        );
        expect(find.textContaining('2 个站源'), findsOneWidget);

        // Switch to Replace mode and apply
        final replaceModePill =
            find.byKey(const ValueKey('config_import_mode_replace'));
        await tester.ensureVisible(replaceModePill);
        await tester.tap(replaceModePill);
        await tester.pumpAndSettle();

        final applyBtn = find.byKey(const ValueKey('config_import_apply_btn'));
        await tester.tap(applyBtn);
        await _settleIo(tester);

        // Verify ALL state restored cleanly on mobile viewport with zero overflow
        expect(envB.manager.sites, hasLength(2));
        expect(envB.manager.duanjuSources, hasLength(1));
        expect(envB.manager.duanjuSources.first.key, 'hongguo_dj');
        expect(envB.manager.themeMode, KineoThemeMode.light);
        expect(envB.storage.quarkCookie, '__pus=quark_secret_123');
        expect(
          envB.storage.defaultEpgUrl,
          'https://epg.example.com/default.xml.gz',
        );
        expect(
          envB.storage.getPansouSettings().apiUrl,
          'https://pansou.example.com',
        );
        expect(envB.storage.getWatchHistory(), hasLength(1));
        expect(envB.storage.getFavorites(), hasLength(1));
        expect(tester.takeException(), isNull);

        // 3. Verify export fallback when native save picker is unavailable (e.g. Android TV)
        final envC = (await tester.runAsync(() async {
          final env = await _createEnv(rootDir: rootC);
          await _seedRichConfig(env.storage, env.manager);
          return env;
        }))!;
        fakePicker.throwOnSave = true;

        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(body: SettingsPage(sourceManager: envC.manager)),
          ),
        );
        await tester.pumpAndSettle();

        final exportBtnC =
            find.byKey(const ValueKey('settings_config_export_file_btn'));
        await tester.ensureVisible(exportBtnC);
        await tester.tap(exportBtnC);
        await _settleIo(tester);

        final fallbackFiles = envC.backupDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.json'))
            .toList();
        expect(fallbackFiles, hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
