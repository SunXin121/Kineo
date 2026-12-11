import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/danmaku/danmaku_models.dart';
import 'package:kineo/core/danmaku/danmaku_service.dart';
import 'package:kineo/core/danmaku/engine/built_in_danmaku_engine.dart';
import 'package:kineo/core/danmaku/engine/danmaku_codec.dart';
import 'package:kineo/core/danmaku/engine/danmaku_source_base.dart';
import 'package:kineo/core/danmaku/engine/sources/anime_sources.dart';
import 'package:kineo/core/danmaku/engine/sources/specialty_sources.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/http_client.dart';
import 'package:kineo/core/utils/traditional_simplified.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/danmaku_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptySource extends BuiltInDanmakuSource {
  _EmptySource(this._key);
  final String _key;
  @override
  String get key => _key;
  @override
  String get displayName => _key;
}

class _StubFallbackSource extends BuiltInDanmakuSource {
  int calls = 0;

  @override
  String get key => 'other';

  @override
  String get displayName => '第三方兜底';

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    calls++;
    return const [
      DanmakuComment(p: '5.00,1,16777215,[other]', m: '兜底弹幕'),
    ];
  }
}

void main() {
  group('DanmakuCodec pure-Dart primitives', () {
    test('SM3 matches official GB/T 32905-2016 test vector for "abc"', () {
      final digest = DanmakuCodec.sm3Bytes(utf8.encode('abc'));
      expect(
        DanmakuCodec.bytesToHex(digest),
        '66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0',
      );
    });

    test('AES-128-CBC encrypt + decrypt round-trip preserves plaintext', () {
      final key = Uint8List.fromList(utf8.encode('f349wghhe784tqwh'));
      final iv = Uint8List.fromList(utf8.encode('d3w8hf94fidk38lk'));
      final plain = utf8.encode('{"hello":"kineo","num":42}');
      final cipher = DanmakuCodec.aesCbcEncrypt(
        Uint8List.fromList(plain),
        key,
        iv,
      );
      final decrypted = DanmakuCodec.aesCbcDecryptNoUnpad(cipher, key, iv);
      final unpadded = DanmakuCodec.pkcs7Unpad(decrypted);
      expect(utf8.decode(unpadded), '{"hello":"kineo","num":42}');
    });

    test('AES-128-ECB & AES-256-ECB decrypt NIST FIPS-197 test vectors', () {
      // FIPS-197 Appendix B (AES-128)
      final k128 = DanmakuCodec.hexToBytes('2b7e151628aed2a6abf7158809cf4f3c');
      final ct128 = DanmakuCodec.hexToBytes('3925841d02dc09fbdc118597196a0b32');
      final pt128 = DanmakuCodec.aesEcbDecrypt(ct128, k128);
      expect(
        DanmakuCodec.bytesToHex(pt128),
        '3243f6a8885a308d313198a2e0370734',
      );

      // FIPS-197 Appendix C.3 (AES-256)
      final k256 = DanmakuCodec.hexToBytes(
        '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f',
      );
      final ct256 = DanmakuCodec.hexToBytes('8ea2b7ca516745bfeafc49904b496089');
      final pt256 = DanmakuCodec.aesEcbDecrypt(ct256, k256);
      expect(
        DanmakuCodec.bytesToHex(pt256),
        '00112233445566778899aabbccddeeff',
      );
    });

    test('Lanerc alphabet restore reverses custom Base64 substitution', () {
      // Forward substitution: 9->1, 1->5, 5->9, +->/, /->-
      expect(LanercDanmakuSource.restoreLanercAlphabet('159/-'), '915+/');
    });

    test('Bilibili protobuf DmSegMobileReply decodes bullet elements', () {
      // Hand-built DmSegMobileReply with 1 DanmakuElem:
      // field 2 (progress=15000ms), field 3 (mode=1), field 5 (color=0xFF0000), field 7 (content="hi")
      final elem = <int>[
        (2 << 3) | 0, 0x98, 0x75, // 15000 = 0x3a98 -> varint 98 75
        (3 << 3) | 0, 1,
        (5 << 3) | 0, 0x80, 0x80, 0xFC, 0x07, // 0xFF0000 = 16711680
        (7 << 3) | 2, 2, 0x68, 0x69, // "hi"
      ];
      final reply = Uint8List.fromList([(1 << 3) | 2, elem.length, ...elem]);
      final decoded = DanmakuCodec.parseBilibiliDmSeg(reply);
      expect(decoded, hasLength(1));
      expect(decoded.first['progress'], 15000);
      expect(decoded.first['mode'], 1);
      expect(decoded.first['color'], 0xFF0000);
      expect(decoded.first['content'], 'hi');
    });

    test('Pure-Dart Brotli decompresses valid brotli stream', () {
      // Standard RFC 7932 brotli empty/short literal "hello":
      // 0x0b 0x02 0x80 0x68 0x65 0x6c 0x6c 0x6f 0x03
      final compressed = Uint8List.fromList(
        const [0x0b, 0x02, 0x80, 0x68, 0x65, 0x6c, 0x6c, 0x6f, 0x03],
      );
      final out = DanmakuCodec.decompressBrotli(compressed);
      expect(utf8.decode(out), 'hello');
    });

    test('Hongguo ByteDance Argus/Gorgon/Ladon signing produces valid headers', () {
      final headers = HongguoDanmakuSource.signRequest(
        'aid=8662&query=test',
        '',
        timestamp: 1700000000,
      );
      expect(headers['X-Khronos'], '1700000000');
      expect(headers['X-Argus'], isNotEmpty);
      expect(headers['X-Ladon'], isNotEmpty);
      expect(headers['X-Gorgon']!.startsWith('8404'), isTrue);
      expect(headers['X-Gorgon']!.length, 52);
    });

    test('TraditionalSimplifiedConverter supports both S2T and T2S', () {
      expect(TraditionalSimplifiedConverter.toSimplified('這是一個繁體測試'), '这是一个繁体测试');
      expect(TraditionalSimplifiedConverter.toTraditional('进击的巨人'), '進擊的巨人');
    });
  });

  group('BuiltInDanmakuEngine registry, routing & settings migration', () {
    test('registers all 23 searchable danmu_api sources', () {
      final engine = BuiltInDanmakuEngine();
      for (final info in allBuiltInDanmakuSources) {
        expect(
          engine.registeredSourceKeys,
          contains(info.key),
          reason: 'Missing built-in source ${info.key}',
        );
      }
      expect(engine.registeredSourceKeys.length, allBuiltInDanmakuSources.length);
    });

    test('routes every platform watch URL and native prefix accurately', () {
      const cases = <String, String>{
        'https://v.qq.com/x/cover/mzc00200/v0042.html': 'tencent',
        'https://www.iqiyi.com/v_12345.html': 'iqiyi',
        'https://www.iq.com/play/12345': 'iqiyi',
        'https://v.youku.com/v_show/id_XNjAw.html': 'youku',
        'https://www.mgtv.com/b/123/456.html': 'imgo',
        'https://www.bilibili.com/video/BV1xx411c7mD': 'bilibili',
        'https://b23.tv/abc123': 'bilibili',
        'https://www.miguvideo.com/p/detail/12345': 'migu',
        'https://tv.sohu.com/v/abcdef.html': 'sohu',
        'https://www.le.com/ptv/vplay/12345.html': 'leshi',
        'https://www.ixigua.com/7123456789': 'xigua',
        'https://www.mddcloud.com.cn/video/abc.html?uuid=def': 'maiduidui',
        'https://www.yfsp.tv/play/abc?id=1&videoId=2': 'aiyifan',
        'https://www.5dm.dev/end/dv123?line=1&link=1': '5dm',
        'https://hongguoduanju.com/player/123/456': 'hongguo',
        'https://ani.gamer.com.tw/animeVideo.php?sn=12345': 'bahamut',
        'renren:100-200': 'renren',
        'hanjutv:hxq:123': 'hanjutv',
        'dandan:10001': 'dandan',
        'animeko:9988': 'animeko',
        'lanerc:55:0': 'lanerc',
        '5dm:123:1:1': '5dm',
        'hongguo:v1:1:2:300': 'hongguo',
      };
      cases.forEach((url, expected) {
        expect(
          BuiltInDanmakuEngine.resolveSourceKeyForUrl(url),
          expected,
          reason: 'Routing mismatch for $url',
        );
      });
    });

    test('third-party fallback respects enableThirdPartyFallback toggle', () async {
      final fallback = _StubFallbackSource();
      final engine = BuiltInDanmakuEngine(
        customSources: {'tencent': _EmptySource('tencent')},
        thirdPartyFallback: fallback,
      );
      final http = HttpClient();

      final disabledCtx = BuiltInDanmakuContext(
        http: http,
        settings: const DanmakuSettings(enableThirdPartyFallback: false),
      );
      final none = await engine.fetchCommentsByUrl(
        'https://v.qq.com/x/cover/a/b.html',
        disabledCtx,
      );
      expect(none, isEmpty);
      expect(fallback.calls, 0);

      final enabledCtx = BuiltInDanmakuContext(
        http: http,
        settings: const DanmakuSettings(enableThirdPartyFallback: true),
      );
      final rescued = await engine.fetchCommentsByUrl(
        'https://v.qq.com/x/cover/a/b.html',
        enabledCtx,
      );
      expect(rescued, hasLength(1));
      expect(rescued.first.m, '兜底弹幕');
      expect(fallback.calls, 1);
    });

    test('DanmakuSettings.fromJson safely migrates legacy external-API JSON', () {
      final migrated = DanmakuSettings.fromJson(const {
        'enabled': true,
        'sourceType': 'custom',
        'apiBase': 'https://old.example.com',
        'apiToken': 'legacy-token',
        'maxCount': 10000,
        'opacity': 0.65,
        'traditionalToSimplified': true,
      });
      expect(migrated.sourceOrder, defaultDanmakuSourceOrder);
      expect(migrated.maxCount, 10000);
      expect(migrated.opacity, closeTo(0.65, 0.001));
      expect(migrated.traditionalToSimplified, isTrue);
      expect(migrated.hasCredentials, isFalse);
    });
  });

  group('Player Menu Danmaku Configuration UI', () {
    testWidgets(
      'DanmakuStyleSheet exposes relocated preferences, all 23 built-in sources, and cache clear',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_dm_sheet_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final storage = StorageService(supportDirectory: tempDir);
        await tester.runAsync(() async {
          await storage.init();
          await storage.writeDanmakuCache(12345, const [
            DanmakuComment(p: '1.0,1,16777215,0', m: 'cached'),
          ]);
        });
        final service = DanmakuService(storage: storage);

        DanmakuSettings latest = DanmakuSettings.defaults;

        tester.view.physicalSize = const Size(1000, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: DanmakuStyleSheet(
                initialSettings: latest,
                danmakuService: service,
                renderedCount: 42,
                visible: true,
                hasLoaded: true,
                onSettingsChanged: (next) => latest = next,
                onToggleVisible: () {},
                onOpenMatchPanel: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to 弹幕源与偏好 tab
        await tester.tap(find.byKey(const ValueKey('danmaku_sheet_tab_engine')));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();

        expect(find.text('启用弹幕系统'), findsOneWidget);
        expect(find.text('自动匹配弹幕'), findsOneWidget);
        expect(find.text('启用弹幕密度热力图'), findsOneWidget);
        expect(find.text('后台预加载下一集弹幕'), findsOneWidget);
        expect(find.text('内置弹幕源'), findsOneWidget);
        expect(find.textContaining('本地缓存：1 集'), findsOneWidget);

        // Toggle heatmap off
        await tester.tap(find.byKey(const ValueKey('danmaku_cfg_heatmap')));
        await tester.pumpAndSettle();
        expect(latest.heatmapEnabled, isFalse);

        // Select 10000 max count cap
        await tester.ensureVisible(find.byKey(const ValueKey('danmaku_cfg_cap_10000')));
        await tester.tap(find.byKey(const ValueKey('danmaku_cfg_cap_10000')));
        await tester.pumpAndSettle();
        expect(latest.maxCount, 10000);

        // Enable Bilibili built-in source
        final biliChip = find.byKey(const ValueKey('danmaku_src_bilibili'));
        await tester.ensureVisible(biliChip);
        await tester.tap(biliChip);
        await tester.pumpAndSettle();
        expect(latest.sourceOrder, contains('bilibili'));

        // Clear local cache (runs real dart:io file deletion inside runAsync)
        final clearBtn = find.byKey(const ValueKey('danmaku_cfg_clear_cache'));
        await tester.ensureVisible(clearBtn);
        await tester.tap(clearBtn);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pumpAndSettle();
        expect(find.textContaining('本地缓存：0 集'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
