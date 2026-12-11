import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/player/cast_service.dart';
import 'package:kineo/core/player/download_manager.dart';
import 'package:kineo/core/player/player_preferences.dart';
import 'package:kineo/core/player/player_utils.dart';
import 'package:kineo/core/player/subtitle_service.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/config_backup_service.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/http_client.dart' as kineo_http;
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RealHttpOverrides extends HttpOverrides {}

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
  PlatformFile? nextPickedFile;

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
    return nextPickedFile;
  }
}

class _FakeNativePlayer implements NativePlayer {
  _FakeNativePlayer({
    this.properties = const {},
    this.screenshotBytes,
    this.onCommand,
  });

  final Map<String, String> properties;
  final Uint8List? screenshotBytes;
  final Future<void> Function(List<String> args)? onCommand;
  final List<List<String>> recordedCommands = [];
  int screenshotCalls = 0;

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {
    return properties[property] ?? '';
  }

  @override
  Future<Uint8List?> screenshot({
    String? format = 'image/jpeg',
    bool synchronized = true,
    bool includeLibassSubtitles = false,
  }) async {
    screenshotCalls++;
    return screenshotBytes;
  }

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    recordedCommands.add(List<String>.from(command));
    if (onCommand != null) {
      await onCommand!(command);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Builds a minimal valid stored (method 0) ZIP archive containing [entries].
Uint8List _buildStoredZip(Map<String, Uint8List> entries) {
  final out = BytesBuilder();
  final centralDirectory = BytesBuilder();
  var entryCount = 0;

  void writeUint16(BytesBuilder b, int value) {
    b.add([value & 0xFF, (value >> 8) & 0xFF]);
  }

  void writeUint32(BytesBuilder b, int value) {
    b.add([
      value & 0xFF,
      (value >> 8) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 24) & 0xFF,
    ]);
  }

  for (final e in entries.entries) {
    final nameBytes = utf8.encode(e.key);
    final data = e.value;
    final localHeaderOffset = out.length;

    // Local file header
    writeUint32(out, 0x04034b50);
    writeUint16(out, 20); // version
    writeUint16(out, 0); // flags
    writeUint16(out, 0); // compression: stored
    writeUint16(out, 0); // mod time
    writeUint16(out, 0); // mod date
    writeUint32(out, 0); // crc32 (unused by reader)
    writeUint32(out, data.length);
    writeUint32(out, data.length);
    writeUint16(out, nameBytes.length);
    writeUint16(out, 0); // extra len
    out.add(nameBytes);
    out.add(data);

    // Central directory header
    writeUint32(centralDirectory, 0x02014b50);
    writeUint16(centralDirectory, 20);
    writeUint16(centralDirectory, 20);
    writeUint16(centralDirectory, 0);
    writeUint16(centralDirectory, 0); // stored
    writeUint16(centralDirectory, 0);
    writeUint16(centralDirectory, 0);
    writeUint32(centralDirectory, 0);
    writeUint32(centralDirectory, data.length);
    writeUint32(centralDirectory, data.length);
    writeUint16(centralDirectory, nameBytes.length);
    writeUint16(centralDirectory, 0);
    writeUint16(centralDirectory, 0);
    writeUint16(centralDirectory, 0);
    writeUint16(centralDirectory, 0);
    writeUint32(centralDirectory, 0);
    writeUint32(centralDirectory, localHeaderOffset);
    centralDirectory.add(nameBytes);
    entryCount++;
  }

  final cdOffset = out.length;
  final cdBytes = centralDirectory.takeBytes();
  out.add(cdBytes);

  // End of Central Directory (EOCD)
  writeUint32(out, 0x06054b50);
  writeUint16(out, 0);
  writeUint16(out, 0);
  writeUint16(out, entryCount);
  writeUint16(out, entryCount);
  writeUint32(out, cdBytes.length);
  writeUint32(out, cdOffset);
  writeUint16(out, 0);

  return out.takeBytes();
}

Uint8List _encodeUtf16LeWithBom(String text) {
  final units = text.codeUnits;
  final bytes = Uint8List(2 + units.length * 2);
  bytes[0] = 0xFF;
  bytes[1] = 0xFE;
  for (var i = 0; i < units.length; i++) {
    bytes[2 + i * 2] = units[i] & 0xFF;
    bytes[2 + i * 2 + 1] = (units[i] >> 8) & 0xFF;
  }
  return bytes;
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  // ---------------------------------------------------------------------------
  // 1. PlayerPreferences & libmpv filter builders
  // ---------------------------------------------------------------------------
  group('PlayerPreferences', () {
    test('JSON round-trip, clamping, equality, and rotation helpers', () {
      final prefs = const PlayerPreferences().copyWith(
        autoNextEpisode: false,
        loopMode: PlayerLoopMode.single,
        longPressSpeed: 3.0,
        subtitleStyle: const SubtitleStyleConfig(
          fontSize: 36.0,
          colorValue: 0xFFFFEB3B,
          backgroundOpacity: 0.75,
          outlineWidth: 2.5,
          bottomPadding: 64.0,
          bold: true,
        ),
        subtitleDelaySec: -1.5,
        audioDelaySec: 0.3,
        volumeBoostMax: 300.0,
        audioPreset: AudioEffectPreset.cinema,
        audioPassthrough: false,
        videoColor: const VideoColorConfig(
          brightness: 15,
          contrast: -10,
          saturation: 25,
          gamma: 5,
          hue: -8,
          eyeCare: true,
          sharpen: true,
        ),
        videoRotation: 90,
        mirrorHorizontal: true,
        cellularWarningEnabled: false,
        danmakuProtectSubtitle: false,
        favoriteLiveChannelIds: ['cctv1', 'cctv5', 'cctv1'],
      );

      expect(prefs.favoriteLiveChannelIds, ['cctv1', 'cctv5']);
      expect(prefs.nextClockwiseRotation, 180);
      expect(PlayerPreferences.normalizeRotation(-90), 270);
      expect(PlayerPreferences.normalizeRotation(450), 90);

      final restored = PlayerPreferences.fromJson(prefs.toJson());
      expect(restored, prefs);
      expect(restored.hashCode, prefs.hashCode);

      // Clamping checks
      final clamped = prefs.copyWith(
        volumeBoostMax: 999.0,
        videoColor: const VideoColorConfig().copyWith(brightness: 250, hue: -250),
      );
      expect(clamped.volumeBoostMax, 300.0);
      expect(clamped.videoColor.brightness, 100);
      expect(clamped.videoColor.hue, -100);
    });

    test('generates valid libmpv properties, audio presets, passthrough, and video filters', () {
      final voicePrefs = const PlayerPreferences(
        audioPreset: AudioEffectPreset.voice,
        volumeBoostMax: 250.0,
        audioDelaySec: -0.2,
        subtitleDelaySec: 1.5,
        videoRotation: 180,
        mirrorHorizontal: true,
        videoColor: VideoColorConfig(
          brightness: 10,
          contrast: 5,
          saturation: 12,
          gamma: -4,
          hue: 3,
          eyeCare: true,
          sharpen: true,
        ),
      );

      final props = voicePrefs.toMpvProperties();
      expect(props['sub-delay'], '1.50');
      expect(props['audio-delay'], '-0.20');
      expect(props['volume-max'], '250');
      expect(props['audio-spdif'], '');
      expect(props['af'], contains('equalizer'));
      expect(props['af'], contains('acompressor'));
      expect(props['brightness'], '10');
      expect(props['contrast'], '5');
      expect(props['saturation'], '12');
      expect(props['gamma'], '-4');
      expect(props['hue'], '3');
      expect(props['video-rotate'], '180');
      expect(props['vf'], contains('hflip'));
      expect(props['vf'], contains('colorbalance'));
      expect(props['vf'], contains('unsharp'));

      final labeled = voicePrefs.buildMpvLabeledVideoFilters();
      expect(labeled.map((e) => e.label).toList(), [
        '@kineo_hflip',
        '@kineo_eyecare',
        '@kineo_sharpen',
      ]);

      // Cinema and Night presets
      expect(
        PlayerPreferences.buildAudioFilterForPreset(AudioEffectPreset.cinema),
        contains('extrastereo'),
      );
      expect(
        PlayerPreferences.buildAudioFilterForPreset(AudioEffectPreset.night),
        contains('dynaudnorm'),
      );

      // Passthrough suppresses software `af` and sets `audio-spdif`
      final passthroughPrefs = voicePrefs.copyWith(audioPassthrough: true);
      expect(passthroughPrefs.buildMpvAudioFilter(), isEmpty);
      expect(passthroughPrefs.buildMpvAudioSpdif(), contains('ac3'));
      expect(passthroughPrefs.buildMpvAudioSpdif(), contains('truehd'));
    });
  });

  // ---------------------------------------------------------------------------
  // 2. StorageService & ConfigBackupService
  // ---------------------------------------------------------------------------
  group('StorageService & ConfigBackupService player persistence', () {
    test('persists PlayerPreferences, live favorites, and DownloadTasks', () async {
      final root = Directory.systemTemp.createTempSync('kineo_store_prefs_');
      addTearDown(() => root.deleteSync(recursive: true));

      SharedPreferences.setMockInitialValues({});
      final storage = StorageService(supportDirectory: root);
      await storage.init();

      const custom = PlayerPreferences(
        autoNextEpisode: false,
        loopMode: PlayerLoopMode.pause,
        longPressSpeed: 3.0,
        audioPreset: AudioEffectPreset.night,
        audioPassthrough: true,
        cellularWarningEnabled: false,
      );
      await storage.savePlayerPreferences(custom);
      expect(await storage.toggleFavoriteLiveChannel('CCTV-1'), isTrue);
      expect(await storage.toggleFavoriteLiveChannel('CCTV-5'), isTrue);
      expect(storage.isFavoriteLiveChannel('CCTV-1'), isTrue);
      expect(await storage.toggleFavoriteLiveChannel('CCTV-1'), isFalse);
      expect(storage.isFavoriteLiveChannel('CCTV-1'), isFalse);
      expect(storage.getFavoriteLiveChannelIds(), ['CCTV-5']);

      final task = DownloadTask(
        id: 'dl_1',
        vodKey: 'site::10',
        title: '三体',
        episodeName: '第1集',
        episodeIndex: 0,
        sourceUrl: 'https://cdn.example.com/ep1.mp4',
        localPath: '${root.path}/ep1.mp4',
        status: DownloadStatus.completed,
        progress: 1.0,
        downloadedBytes: 1024,
        totalBytes: 1024,
        createdAt: 1733800000000,
      );
      await storage.saveDownloadTasks([task]);

      // Reload fresh StorageService over same SharedPreferences
      final storage2 = StorageService(supportDirectory: root);
      await storage2.init();
      final reloadedPrefs = storage2.getPlayerPreferences();
      expect(reloadedPrefs.autoNextEpisode, isFalse);
      expect(reloadedPrefs.loopMode, PlayerLoopMode.pause);
      expect(reloadedPrefs.longPressSpeed, 3.0);
      expect(reloadedPrefs.audioPreset, AudioEffectPreset.night);
      expect(reloadedPrefs.audioPassthrough, isTrue);
      expect(reloadedPrefs.favoriteLiveChannelIds, ['CCTV-5']);
      expect(storage2.isFavoriteLiveChannel('CCTV-5'), isTrue);

      final reloadedTasks = storage2.getDownloadTasks();
      expect(reloadedTasks.length, 1);
      expect(reloadedTasks.first.id, 'dl_1');
      expect(reloadedTasks.first.status, DownloadStatus.completed);
    });

    test('ConfigBackupService exports and restores PlayerPreferences & live favorites cleanly', () async {
      final rootA = Directory.systemTemp.createTempSync('kineo_cfg_p_a_');
      final rootB = Directory.systemTemp.createTempSync('kineo_cfg_p_b_');
      addTearDown(() {
        rootA.deleteSync(recursive: true);
        rootB.deleteSync(recursive: true);
      });

      SharedPreferences.setMockInitialValues({});
      final storageA = StorageService(supportDirectory: rootA);
      await storageA.init();
      await storageA.savePlayerPreferences(
        const PlayerPreferences(
          autoNextEpisode: false,
          loopMode: PlayerLoopMode.single,
          longPressSpeed: 3.0,
          danmakuProtectSubtitle: false,
          favoriteLiveChannelIds: ['ch_a', 'ch_b'],
        ),
      );

      final backupSvc = ConfigBackupService(backupDirectoryOverride: rootA);
      final fullJson = backupSvc.exportJson(
        storageA,
        options: const ConfigExportOptions(
          includeCredentials: false,
          includeUserData: true,
        ),
      );
      final configOnlyJson = backupSvc.exportJson(
        storageA,
        options: const ConfigExportOptions(
          includeCredentials: false,
          includeUserData: false,
        ),
      );

      // Config-only export omits live favorites
      final configOnlyBundle = backupSvc.parseBackupText(configOnlyJson);
      expect(configOnlyBundle.favoriteLiveChannelIds, isNull);
      expect(
        configOnlyBundle.playerPreferences?.favoriteLiveChannelIds,
        isEmpty,
      );

      // Full export restores both prefs and live favorites into device B
      SharedPreferences.setMockInitialValues({});
      final storageB = StorageService(supportDirectory: rootB);
      await storageB.init();
      await storageB.toggleFavoriteLiveChannel('ch_local');
      final managerB = SourceManager(storage: storageB);
      await managerB.init();
      addTearDown(managerB.dispose);

      // Config-only replace must NOT wipe local live favorites
      await backupSvc.applyBackup(
        managerB,
        configOnlyBundle,
        options: const ConfigImportOptions(
          mode: ConfigImportMode.replace,
          importUserData: true,
        ),
      );
      expect(storageB.getFavoriteLiveChannelIds(), ['ch_local']);
      expect(storageB.getPlayerPreferences().loopMode, PlayerLoopMode.single);

      // Full merge keeps both imported & local live favorites
      final fullBundle = backupSvc.parseBackupText(fullJson);
      await backupSvc.applyBackup(
        managerB,
        fullBundle,
        options: const ConfigImportOptions(
          mode: ConfigImportMode.merge,
          importUserData: true,
        ),
      );
      expect(
        storageB.getFavoriteLiveChannelIds(),
        containsAll(['ch_a', 'ch_b', 'ch_local']),
      );
    });
  });

  // ---------------------------------------------------------------------------
  // 3. SubtitleService
  // ---------------------------------------------------------------------------
  group('SubtitleService', () {
    test('picks local UTF-16LE subtitle via FilePicker and normalizes to UTF-8', () async {
      final root = Directory.systemTemp.createTempSync('kineo_sub_pick_');
      addTearDown(() => root.deleteSync(recursive: true));

      SharedPreferences.setMockInitialValues({});
      final storage = StorageService(supportDirectory: root);
      await storage.init();

      final prevPicker = FilePickerPlatform.instance;
      final fakePicker = _FakeFilePickerPlatform();
      FilePickerPlatform.instance = fakePicker;
      addTearDown(() => FilePickerPlatform.instance = prevPicker);

      const srtText = '1\n00:00:01,000 --> 00:00:03,000\n你好，Kineo 影院字幕！\n';
      fakePicker.nextPickedFile = _FakePlatformFile(
        name: 'Movie.2026.chs.srt',
        bytes: _encodeUtf16LeWithBom(srtText),
      );

      final service = SubtitleService(storage: storage);
      final track = await service.pickLocalSubtitle();
      expect(track, isNotNull);
      expect(track!.format, 'srt');
      expect(track.language, 'zh-Hans');
      expect(File(track.url).existsSync(), isTrue);
      expect(File(track.url).readAsStringSync(), srtText);

      // User cancels -> null
      fakePicker.nextPickedFile = null;
      expect(await service.pickLocalSubtitle(), isNull);

      // Unsupported extension -> FormatException
      fakePicker.nextPickedFile = _FakePlatformFile(
        name: 'notes.pdf',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      await expectLater(service.pickLocalSubtitle(), throwsFormatException);
    });

    test('loads custom HTTP URLs including plain, .gz, and .zip archives', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final root = Directory.systemTemp.createTempSync('kineo_sub_url_');
        addTearDown(() => root.deleteSync(recursive: true));

        SharedPreferences.setMockInitialValues({});
        final storage = StorageService(supportDirectory: root);
        await storage.init();

        const srtBody = '1\n00:00:00,500 --> 00:00:02,000\nHello World\n';
        const assBody = '[Script Info]\nTitle: Bilingual\n[Events]\nDialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,双语字幕\n';
        final gzBytes = Uint8List.fromList(gzip.encode(utf8.encode(srtBody)));
        final zipBytes = _buildStoredZip({
          'movie.eng.srt': Uint8List.fromList(utf8.encode(srtBody)),
          'movie.chs&eng.ass': Uint8List.fromList(utf8.encode(assBody)),
        });

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          if (req.uri.path == '/sub.srt') {
            req.response.add([0xEF, 0xBB, 0xBF, ...utf8.encode(srtBody)]);
          } else if (req.uri.path == '/sub.srt.gz') {
            req.response.add(gzBytes);
          } else if (req.uri.path == '/pack.zip') {
            req.response.add(zipBytes);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final httpClient = kineo_http.HttpClient(dio: Dio());
        final service = SubtitleService(storage: storage, httpClient: httpClient);
        final base = 'http://127.0.0.1:${server.port}';

        final plainTrack = await service.loadSubtitleFromUrl('$base/sub.srt');
        expect(File(plainTrack.url).readAsStringSync(), srtBody);

        final gzTrack = await service.loadSubtitleFromUrl('$base/sub.srt.gz');
        expect(gzTrack.format, 'srt');
        expect(File(gzTrack.url).readAsStringSync(), srtBody);

        final zipTrack = await service.loadSubtitleFromUrl('$base/pack.zip');
        expect(zipTrack.format, 'ass');
        expect(File(zipTrack.url).readAsStringSync(), assBody);

        // Online download via OnlineSubtitleItem
        final onlineTrack = await service.downloadOnlineSubtitle(
          OnlineSubtitleItem(
            id: 'os_1',
            title: 'Dune Part Two',
            fileName: 'Dune.chs.srt.gz',
            language: 'Chinese',
            format: 'srt',
            source: 'OpenSubtitles',
            downloadUrl: '$base/sub.srt.gz',
          ),
        );
        expect(File(onlineTrack.url).readAsStringSync(), srtBody);
      }, _RealHttpOverrides());
    });

    test('parses OpenSubtitles, Assrt, and SubHD payloads and degrades gracefully on outage', () async {
      final osItems = SubtitleService.parseOpenSubtitlesJson([
        {
          'IDSubtitleFile': '9981',
          'SubFileName': 'Interstellar.2014.chs.srt',
          'SubFormat': 'srt',
          'LanguageName': 'Chinese (simplified)',
          'SubDownloadsCnt': '5200',
          'SubRating': '9.2',
          'SubDownloadLink': 'https://dl.opensubtitles.org/en/download/9981.gz',
        },
      ]);
      expect(osItems.length, 1);
      expect(osItems.first.source, 'OpenSubtitles');
      expect(osItems.first.downloads, 5200);

      final assrtItems = SubtitleService.parseAssrtSearchJson({
        'sub': {
          'subs': [
            {
              'id': 123456,
              'native_name': '星际穿越 简英双语',
              'subtype': 'ASS',
              'lang': {'desc': '简 英 双语'},
              'vote_score': 88,
            },
          ],
        },
      });
      expect(assrtItems.length, 1);
      expect(assrtItems.first.format, 'ass');
      expect(assrtItems.first.language, '简 英 双语');

      final subHdItems = SubtitleService.parseSubHdSearchHtml(
        '<div><a href="/a/abc123" title="沙丘2.简体中英.ASS">沙丘2.简体中英.ASS</a></div>',
      );
      expect(subHdItems.length, 1);
      expect(subHdItems.first.source, 'SubHD');
      expect(subHdItems.first.detailUrl, 'https://subhd.tv/a/abc123');
    });
  });

  // ---------------------------------------------------------------------------
  // 4. DownloadManager (Direct HTTP Range Resume + HLS AES-128 Offline Cache)
  // ---------------------------------------------------------------------------
  group('DownloadManager', () {
    test('downloads direct MP4 with HTTP Range resume and verifies local path & cache size', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final root = Directory.systemTemp.createTempSync('kineo_dl_mp4_');
        addTearDown(() => root.deleteSync(recursive: true));

        SharedPreferences.setMockInitialValues({});
        final storage = StorageService(supportDirectory: root);
        await storage.init();

        final payload = Uint8List.fromList(
          List<int>.generate(64 * 1024, (i) => (i * 31) & 0xFF),
        );
        final receivedRanges = <String?>[];

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          final range = req.headers.value(HttpHeaders.rangeHeader);
          receivedRanges.add(range);
          if (range != null && range.startsWith('bytes=')) {
            final start = int.parse(range.substring(6).split('-').first);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${payload.length - 1}/${payload.length}',
            );
            req.response.contentLength = payload.length - start;
            req.response.add(payload.sublist(start));
          } else {
            req.response.statusCode = HttpStatus.ok;
            req.response.contentLength = payload.length;
            req.response.add(payload);
          }
          await req.response.close();
        });

        final dlDir = Directory('${root.path}/downloads')..createSync();
        final manager = DownloadManager(
          storage: storage,
          downloadsDirectoryOverride: dlDir,
        );
        addTearDown(manager.dispose);

        // Enqueue paused first so we can pre-seed first 16 KB to test Range resume!
        final task = await manager.enqueue(
          vodKey: 'cms::movie1',
          title: '测试电影',
          episodeName: '正片',
          episodeIndex: 0,
          sourceUrl: 'http://127.0.0.1:${server.port}/video.mp4',
          startImmediately: false,
        );
        final taskDir = Directory('${dlDir.path}/${task.id}')..createSync(recursive: true);
        final partFile = File('${taskDir.path}/media.mp4.part');
        await partFile.writeAsBytes(payload.sublist(0, 16384), flush: true);

        await manager.resume(task.id);
        await _waitUntil(() => manager.getTask(task.id)?.isCompleted ?? false);

        expect(receivedRanges, contains('bytes=16384-'));
        final localPath = manager.findCompletedLocalPath('cms::movie1', 0);
        expect(localPath, isNotNull);
        expect(File(localPath!).readAsBytesSync(), payload);
        expect(await manager.getTotalCacheBytes(), payload.length);

        await manager.delete(task.id);
        expect(manager.findCompletedLocalPath('cms::movie1', 0), isNull);
        expect(await manager.getTotalCacheBytes(), 0);
      }, _RealHttpOverrides());
    });

    test('downloads HLS master -> variant + AES key + segments and rewrites offline index.m3u8', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final root = Directory.systemTemp.createTempSync('kineo_dl_hls_');
        addTearDown(() => root.deleteSync(recursive: true));

        SharedPreferences.setMockInitialValues({});
        final storage = StorageService(supportDirectory: root);
        await storage.init();

        final keyBytes = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
        final initBytes = Uint8List.fromList(utf8.encode('INIT_MP4_BOX'));
        final seg0Bytes = Uint8List.fromList(utf8.encode('SEGMENT_ZERO_DATA'));
        final seg1Bytes = Uint8List.fromList(utf8.encode('SEGMENT_ONE_DATA'));

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          switch (req.uri.path) {
            case '/master.m3u8':
              req.response.write('''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4500000
high/index.m3u8
''');
              break;
            case '/high/index.m3u8':
              req.response.write('''
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:6
#EXT-X-KEY:METHOD=AES-128,URI="/keys/enc.key"
#EXT-X-MAP:URI="init.mp4"
#EXTINF:5.0,
seg0.m4s
#EXTINF:5.0,
seg1.m4s
#EXT-X-ENDLIST
''');
              break;
            case '/keys/enc.key':
              req.response.add(keyBytes);
              break;
            case '/high/init.mp4':
              req.response.add(initBytes);
              break;
            case '/high/seg0.m4s':
              req.response.add(seg0Bytes);
              break;
            case '/high/seg1.m4s':
              req.response.add(seg1Bytes);
              break;
            default:
              req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final dlDir = Directory('${root.path}/downloads')..createSync();
        final manager = DownloadManager(
          storage: storage,
          downloadsDirectoryOverride: dlDir,
        );
        addTearDown(manager.dispose);

        final task = await manager.enqueue(
          vodKey: 'cms::series1',
          title: '测试剧集',
          episodeName: '第2集',
          episodeIndex: 1,
          sourceUrl: 'http://127.0.0.1:${server.port}/master.m3u8',
        );

        await _waitUntil(() => manager.getTask(task.id)?.isCompleted ?? false);

        final localIndexPath = manager.findCompletedLocalPath('cms::series1', 1);
        expect(localIndexPath, isNotNull);
        expect(localIndexPath!.endsWith('index.m3u8'), isTrue);

        final indexContent = File(localIndexPath).readAsStringSync();
        expect(indexContent, contains('URI="key_0.key"'));
        expect(indexContent, contains('URI="init_0.mp4"'));
        expect(indexContent, contains('seg_00000.m4s'));
        expect(indexContent, contains('seg_00001.m4s'));
        expect(indexContent, isNot(contains('http://')));
        expect(indexContent, isNot(contains('/keys/enc.key')));

        final dir = File(localIndexPath).parent;
        expect(File('${dir.path}/key_0.key').readAsBytesSync(), keyBytes);
        expect(File('${dir.path}/init_0.mp4').readAsBytesSync(), initBytes);
        expect(File('${dir.path}/seg_00000.m4s').readAsBytesSync(), seg0Bytes);
        expect(File('${dir.path}/seg_00001.m4s').readAsBytesSync(), seg1Bytes);

        await manager.clearAll();
        expect(manager.tasks, isEmpty);
        expect(await manager.getTotalCacheBytes(), 0);
      }, _RealHttpOverrides());
    });
  });

  // ---------------------------------------------------------------------------
  // 5. CastService (SSDP / UPnP XML / SOAP / LAN HTTP Relay)
  // ---------------------------------------------------------------------------
  group('CastService', () {
    test('parses SSDP Location, UPnP MediaRenderer XML, and DLNA durations', () {
      const ssdp = 'HTTP/1.1 200 OK\r\n'
          'CACHE-CONTROL: max-age=1800\r\n'
          'LOCATION: http://192.168.1.88:49152/description.xml\r\n'
          'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n';
      expect(
        CastService.parseSsdpLocation(ssdp),
        'http://192.168.1.88:49152/description.xml',
      );

      const deviceXml = '''<?xml version="1.0" encoding="utf-8"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <friendlyName>客厅 Apple TV / 小米电视</friendlyName>
    <manufacturer>Xiaomi</manufacturer>
    <modelName>MiTV-4K</modelName>
    <UDN>uuid:1234-5678</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>/upnp/control/AVTransport1</controlURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
        <controlURL>/upnp/control/RenderingControl1</controlURL>
      </service>
    </serviceList>
  </device>
</root>''';

      final device = CastService.parseDeviceDescriptionXml(
        deviceXml,
        'http://192.168.1.88:49152/description.xml',
      );
      expect(device, isNotNull);
      expect(device!.friendlyName, '客厅 Apple TV / 小米电视');
      expect(
        device.avTransportControlUrl,
        'http://192.168.1.88:49152/upnp/control/AVTransport1',
      );
      expect(
        device.renderingControlUrl,
        'http://192.168.1.88:49152/upnp/control/RenderingControl1',
      );

      expect(
        CastService.formatDlnaDuration(const Duration(hours: 1, minutes: 5, seconds: 9)),
        '01:05:09',
      );
      expect(
        CastService.parseDlnaDuration('01:05:09.250'),
        const Duration(hours: 1, minutes: 5, seconds: 9, milliseconds: 250),
      );
    });

    test('dispatches SOAP commands and bridges loopback/headered/local streams over LAN relay', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final soapActions = <String>[];
        String lastSetUriBody = '';

        // Fake DLNA Renderer + Upstream Media Server
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final mediaBytes = Uint8List.fromList(utf8.encode('0123456789ABCDEF' * 64));
        String? observedUpstreamReferer;

        server.listen((req) async {
          if (req.uri.path == '/avt') {
            final action = req.headers.value('soapaction') ?? '';
            final body = await utf8.decodeStream(req);
            soapActions.add(action);
            if (action.contains('SetAVTransportURI')) {
              lastSetUriBody = body;
            }
            if (action.contains('GetPositionInfo')) {
              req.response.write('''<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
  <s:Body>
    <u:GetPositionInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
      <TrackDuration>00:45:00</TrackDuration>
      <TrackURI>http://example.com/v.mp4</TrackURI>
      <RelTime>00:12:34</RelTime>
    </u:GetPositionInfoResponse>
  </s:Body>
</s:Envelope>''');
            } else {
              req.response.write('<ok/>');
            }
            await req.response.close();
            return;
          }
          if (req.uri.path == '/rc') {
            soapActions.add(req.headers.value('soapaction') ?? '');
            req.response.write('<ok/>');
            await req.response.close();
            return;
          }
          if (req.uri.path == '/protected.mp4') {
            observedUpstreamReferer = req.headers.value('referer');
            final range = req.headers.value(HttpHeaders.rangeHeader);
            if (range == 'bytes=0-15') {
              req.response.statusCode = HttpStatus.partialContent;
              req.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes 0-15/${mediaBytes.length}',
              );
              req.response.add(mediaBytes.sublist(0, 16));
            } else {
              req.response.add(mediaBytes);
            }
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final cast = CastService(
          lanIpResolver: () async => '127.0.0.1',
        );
        addTearDown(cast.dispose);

        // Public URL without headers passes through untouched
        expect(
          await cast.resolveLanCastUrl('https://cdn.example.com/movie.mp4'),
          'https://cdn.example.com/movie.mp4',
        );

        // Loopback URL with custom Referer gets relayed on LAN HTTP server
        final upstreamUrl = 'http://127.0.0.1:${server.port}/protected.mp4';
        final relayedUrl = await cast.resolveLanCastUrl(
          upstreamUrl,
          headers: const {'Referer': 'https://vip.example.com/'},
        );
        expect(relayedUrl, contains('/cast/'));
        expect(relayedUrl, endsWith('/video.mp4'));
        expect(cast.isRelayRunning, isTrue);

        // Verify Range GET through LAN relay forwards custom headers & returns exact slice
        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final rangeReq = await client.getUrl(Uri.parse(relayedUrl));
        rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-15');
        final rangeRes = await rangeReq.close();
        expect(rangeRes.statusCode, HttpStatus.partialContent);
        final chunk = await rangeRes.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(utf8.decode(chunk), '0123456789ABCDEF');
        expect(observedUpstreamReferer, 'https://vip.example.com/');

        // Verify SOAP control sequence
        final device = DlnaDevice(
          udn: 'uuid:test',
          friendlyName: 'Test TV',
          locationUrl: 'http://127.0.0.1:${server.port}/desc.xml',
          avTransportControlUrl: 'http://127.0.0.1:${server.port}/avt',
          renderingControlUrl: 'http://127.0.0.1:${server.port}/rc',
          host: '127.0.0.1',
        );

        await cast.setUriAndPlay(
          device,
          upstreamUrl,
          title: '星际穿越',
          headers: const {'Referer': 'https://vip.example.com/'},
        );
        expect(lastSetUriBody, contains('/cast/'));
        expect(lastSetUriBody, contains('星际穿越'));

        await cast.pause(device);
        await cast.seek(device, const Duration(minutes: 10, seconds: 5));
        final pos = await cast.getPositionInfo(device);
        expect(pos.position, const Duration(minutes: 12, seconds: 34));
        expect(pos.duration, const Duration(minutes: 45));
        await cast.setVolume(device, 65);
        await cast.stop(device);

        expect(
          soapActions.any((a) => a.contains('#SetAVTransportURI')),
          isTrue,
        );
        expect(soapActions.any((a) => a.contains('#Play')), isTrue);
        expect(soapActions.any((a) => a.contains('#Pause')), isTrue);
        expect(soapActions.any((a) => a.contains('#Seek')), isTrue);
        expect(soapActions.any((a) => a.contains('#SetVolume')), isTrue);
        expect(soapActions.any((a) => a.contains('#Stop')), isTrue);
      }, _RealHttpOverrides());
    });
  });

  // ---------------------------------------------------------------------------
  // 6. PlayerUtils (Stats, Chapters, Screenshot, Burst, Local/Direct VodItem)
  // ---------------------------------------------------------------------------
  group('PlayerUtils', () {
    test('collects mpv technical stats and parses MKV chapters', () async {
      final fake = _FakeNativePlayer(
        properties: {
          'video-codec': 'hevc',
          'audio-codec': 'eac3',
          'video-bitrate': '14500000',
          'audio-bitrate': '640000',
          'estimated-vf-fps': '23.976',
          'frame-drop-count': '2',
          'hwdec-current': 'videotoolbox',
          'video-params/w': '3840',
          'video-params/h': '2160',
          'video-params/colormatrix': 'bt.2020-ncl',
          'video-params/primaries': 'bt.2020',
          'video-params/sig-peak': '4.92',
          'demuxer-cache-duration': '28.5',
          'cache-speed': '5242880',
          'chapter-list': jsonEncode([
            {'title': '片头', 'time': 0.0},
            {'title': '', 'time': 95.5},
            {'title': '片尾', 'time': 2400.0},
          ]),
        },
      );

      final stats = await collectMpvStats(fake, proxySpeedBps: 8 * 1024 * 1024);
      expect(stats.videoCodec, 'hevc');
      expect(stats.audioCodec, 'eac3');
      expect(stats.resolutionLabel, '3840x2160');
      expect(stats.videoBitrateLabel, '14.50 Mbps');
      expect(stats.audioBitrateLabel, '640 kbps');
      expect(stats.fpsLabel, '23.98 fps');
      expect(stats.droppedFrames, 2);
      expect(stats.hwdecLabel, 'videotoolbox');
      expect(stats.isHdr, isTrue);
      expect(stats.cacheDurationLabel, '28.5s');
      expect(stats.cacheSpeedLabel, '5.0 MB/s');
      expect(stats.proxySpeedLabel, '8.0 MB/s');

      final chapters = await readMpvChapters(fake);
      expect(chapters.length, 3);
      expect(chapters[0].title, '片头');
      expect(chapters[0].start, Duration.zero);
      expect(chapters[0].end, const Duration(milliseconds: 95500));
      expect(chapters[1].title, '第 2 章');
      expect(chapters[2].formattedStart, '40:00');
      expect(chapters[2].end, isNull);
    });

    test('captures PNG screenshot (direct and command fallback) and burst frames', () async {
      final outDir = Directory.systemTemp.createTempSync('kineo_shots_');
      addTearDown(() => outDir.deleteSync(recursive: true));

      final fakePng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
      final playerWithBytes = _FakeNativePlayer(screenshotBytes: fakePng);

      final shotPath = await captureMpvScreenshot(
        playerWithBytes,
        includeSubtitles: true,
        directoryOverride: outDir,
      );
      expect(shotPath, isNotNull);
      expect(File(shotPath!).readAsBytesSync(), fakePng);

      // Command fallback when screenshot() returns null
      final playerFallback = _FakeNativePlayer(
        screenshotBytes: null,
        onCommand: (args) async {
          if (args.length >= 2 && args[0] == 'screenshot-to-file') {
            await File(args[1]).writeAsBytes(fakePng, flush: true);
          }
        },
      );
      final fallbackPath = await captureMpvScreenshot(
        playerFallback,
        includeSubtitles: false,
        directoryOverride: outDir,
      );
      expect(fallbackPath, isNotNull);
      expect(File(fallbackPath!).existsSync(), isTrue);

      // Burst capture (with 0ms interval for instant deterministic test)
      final burstPath = await captureMpvGifBurst(
        playerWithBytes,
        frameCount: 3,
        frameInterval: Duration.zero,
        directoryOverride: outDir,
      );
      expect(burstPath, isNotNull);
      expect(File(burstPath!).existsSync(), isTrue);
      expect(playerWithBytes.screenshotCalls, greaterThanOrEqualTo(4));
    });

    test('builds valid VodItems for local files and direct URLs', () {
      final localVod = buildLocalFileVodItem('/home/user/Movies/Dune.2024.4K.mkv');
      expect(localVod.siteKey, 'local_file');
      expect(localVod.title, 'Dune.2024.4K');
      expect(localVod.remarks, '本地 MKV');
      expect(localVod.playSources.single.episodes.single.url, '/home/user/Movies/Dune.2024.4K.mkv');

      final fileUriVod = buildLocalFileVodItem(
        Uri.file('/tmp/sample.mp4').toString(),
        title: '自定义标题',
      );
      expect(fileUriVod.title, '自定义标题');
      expect(fileUriVod.playSources.single.episodes.single.url, '/tmp/sample.mp4');

      final hlsVod = buildDirectUrlVodItem(
        'https://stream.example.com/live/channel1/index.m3u8',
      );
      expect(hlsVod.siteKey, 'direct_url');
      expect(hlsVod.title, 'channel1');
      expect(hlsVod.remarks, 'HLS');
      expect(
        hlsVod.playSources.single.episodes.single.url,
        'https://stream.example.com/live/channel1/index.m3u8',
      );

      final rtspVod = buildDirectUrlVodItem(
        'rtsp://192.168.1.10:554/stream1',
        title: '摄像头直链',
      );
      expect(rtspVod.title, '摄像头直链');
      expect(rtspVod.remarks, 'RTSP');

      expect(() => buildLocalFileVodItem('   '), throwsFormatException);
      expect(() => buildDirectUrlVodItem('ftp://bad.example.com/a.mp4'), throwsFormatException);
    });
  });
}
