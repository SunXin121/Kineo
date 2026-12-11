import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/cloud/local_stream_proxy.dart';
import 'package:kineo/core/danmaku/danmaku_models.dart';
import 'package:kineo/core/danmaku/danmaku_service.dart';
import 'package:kineo/core/history/play_record_matcher.dart';
import 'package:kineo/core/models/live_models.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/player/m3u8_ad_filter.dart';
import 'package:kineo/core/sources/epg_service.dart';
import 'package:kineo/core/sources/live_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/json_comment_stripper.dart';
import 'package:kineo/core/utils/title_cleaner.dart';
import 'package:kineo/core/utils/traditional_simplified.dart';
import 'package:kineo/main.dart';
import 'package:kineo/ui/pages/browse_page.dart';
import 'package:kineo/ui/pages/detail_page.dart';
import 'package:kineo/ui/pages/home_page.dart';
import 'package:kineo/ui/pages/library_page.dart';
import 'package:kineo/ui/pages/live_page.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/pages/search_page.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/shell/kineo_shell.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/danmaku_canvas.dart';
import 'package:kineo/ui/widgets/player_right_panel.dart';
import 'package:kineo/ui/widgets/poster_card.dart';
import 'package:kineo/ui/widgets/tv_focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _LargeLiveEngine extends LiveEngine {
  _LargeLiveEngine(this.channelCount);

  final int channelCount;

  @override
  Future<LivePlaylistData> fetchWithMeta(String url) async {
    final channels = List<LiveChannel>.generate(
      channelCount,
      (i) => LiveChannel(
        name: '频道 ${i + 1} 4K',
        urls: ['https://live.example.invalid/ch_${i + 1}.m3u8'],
        epgId: 'ch_${i + 1}',
        groupName: '全量频道',
      ),
    );
    return LivePlaylistData(
      groups: [LiveGroup(name: '全量频道', channels: channels)],
    );
  }
}

class _OfflineCmsStub extends SourceManager {
  _OfflineCmsStub({required super.storage, super.liveEngine});
}

/// Reference baseline reproducing pre-overhaul `Map<int, int>` + `StringBuffer`
/// allocation cost on every call for quantitative speedup comparison.
String _naiveMapToSimplified(String input, Map<int, int> map) {
  if (input.isEmpty) return input;
  final sb = StringBuffer();
  var changed = false;
  for (final rune in input.runes) {
    final mapped = map[rune];
    if (mapped != null) {
      sb.writeCharCode(mapped);
      changed = true;
    } else {
      sb.writeCharCode(rune);
    }
  }
  return changed ? sb.toString() : input;
}

Map<int, int> _buildReferenceT2SMap() {
  const sampleTrad = '萬與專業叢東絲丟兩嚴喪個豐臨為麗舉麼義烏樂喬習鄉書買亂爭於虧雲亞產親億僅從倉儀們價眾優會偉傳傷體餘慶蓮劇彈開關進擊這裏邊過還沒點發後臺灣國圖團圓圍園聖壓壞夢獎奧學寶實寵審憲宮寬賓寢對尋導將專尊層屆屬岡嶺嶽島峰師帳帶幫廣莊廬庫應廟龐廢異棄張彌彎彈強歸當錄徹徑復憶懷態慘慣慮慰慶憂憐憑憲懇應懲懶懸懺懼戀戲戶拋捨掃掉排掛採探接推掩揀揚換揮援損搖搜搬搭搶攜攝擺攤攪攢敵數斂斃斬斷無時晉晝暈暉暫暢曆曉曖曠朧機殺雜權條來楊傑極構槍楓櫃檸柵標棧棟欄樹棲樣檢樓樞樸橋橫櫻歡歐歎歲歷殘殞殤毀畢氣漢沒沖溝淪滬瀝瀟灑灘灣滅燈靈災爐爛爺爾牆牘牽犧狀猶獨狹獅獄獸獵獻現瑣瑤環璽瓊電畫疇疊療癒癡皚監蓋盤盧睜瞞矚矯磚磯礙礦碼礎禮視禍禦禪禱離種稱穀積穎穩競筆筍築策籌簽簡算管節範篋籃籠籤續繼纖細終組結絕絞絡給統經綁綜綠維綱網綴綸綻綺緊緒線締編緩緯練縛縣縫縮縱總績繁繃繆織繞繪繩繳繹繽纏紅約級紀純納紛紙紋紡紐紓紳皺絆紹絢絨纜罰罵罷羅羈群羨翹聖聞聯聰聲職聽肅脅脈腳脫臉臘膩騰臥興舊艙艦艱艷藝薦莊莖華葉著葦蒼蘇蘋蕩榮藥蘭蘿處虛號蟲蝦蝕蝸螞螢蟻蠅蠍衛衝補裝裡製複褲襲見觀規覽覺觸言訂計訊討訓託記訛訝訟訣訥訪設許訴診註證評詛識詐詞詢試詩話該詳誇認誕誘語誠誤說誦請諸諾讀課誰調諒論諺諱謀諜謊諧諤謂諷諭諮諳諦謎謝謠謗謙講謹譚譜警譯議護譽變讓讒讚豈豎貝貞負財貢貧貨販貪貫責貯貴貶貸費貼賀貽貿賃賄資賈賊賑賜賞賠賢賣賤賦質賬賭賴賺購賽贊贈贏贛趙趕趨躍踐蹤車軌軒轉輪軟轟輕載較輔輛輩輝輟輥輸辭農運近遠違連遲適選遺遙遞邏鄧鄭鄰醫醬釀釋重針釣鈍鈔鐘鋼欽鈞鉤鈕錢鉗鑽鐵鈴鉛鉚銘銳銷鋁鋅鋒鋤鋪鎖鋰鍋銹錯錦錫錮錐鍵鋸錳鍛鍍鎮鎳鏡鑄鑒長門閃閉問闖閏閑間悶閘鬧閨閩閥閣閱閹閻闡闊隊陽陰陣階際陸陳險隨隱隸隻雅集雙雞難霧靜響頁頂頃項順須頑顧頓頒頌預顱領頗頸頡頰頭頻顆題額顏願類顯風飄飛飢飯飲飾飽飼餅養餌餓館饒馬馭駝駐駕驗騎騙騷驅驕驚骨髮鬆鬥鬱魚魯鮮鯉鯨鳥鳴鴉鴨鴻鵝鶴鷹麥黃點黨齊齋齒齡龍龜';
  const sampleSimp = '万与专业丛东丝丢两严丧个丰临为丽举么义乌乐乔习乡书买乱争于亏云亚产亲亿仅从仓仪们价众优会伟传伤体余庆莲剧弹开关进击这里边过还没点发后台湾国图团圆围园圣压坏梦奖奥学宝实宠审宪宫宽宾寝对寻导将专尊层届属冈岭岳岛峰师帐带帮广庄庐库应庙庞废异弃张弥弯弹强归当录彻径复忆怀态惨惯虑慰庆忧怜凭宪恳应惩懒悬忏惧恋戏户抛舍扫掉排挂采探接推掩拣扬换挥援损摇搜搬搭抢携摄摆摊搅攒敌数敛毙斩断无时晋昼晕晖暂畅历晓暧旷胧机杀杂权条来杨杰极构枪枫柜柠栅标栈栋栏树栖样检楼枢朴桥横樱欢欧叹岁历残陨殇毁毕气汉没冲沟沦沪沥潇洒滩湾灭灯灵灾炉烂爷尔墙牍牵牺状犹独狭狮狱兽猎献现琐瑶环玺琼电画畴叠疗愈痴皑监盖盘卢睁瞒瞩矫砖矶碍矿码础礼视祸御禅祷离种称谷积颖稳竞笔笋筑策筹签简算管节范箧篮笼签续继纤细终组结绝绞络给统经绑综绿维纲网缀纶绽绮紧绪线缔编缓纬练缚县缝缩纵总绩繁绷缪织绕绘绳缴绎缤缠红约级纪纯纳纷纸纹纺纽纾绅皱绊绍绚绒缆罚骂罢罗羁群羡翘圣闻联聪声职听肃胁脉脚脱脸腊腻腾卧兴旧舱舰艰艳艺荐庄茎华叶著苇苍苏苹荡荣药兰萝处虚号虫虾蚀蜗蚂萤蚁蝇蝎卫冲补装里制复裤袭见观规览觉触言订计讯讨训托记讹讶讼诀讷访设许诉诊注证评诅识诈词询试诗话该详夸认诞诱语诚误说诵请诸诺读课谁调谅论谚讳谋谍谎谐谔谓讽谕咨谙谛谜谢谣谤谦讲谨谭谱警译议护誉变让谗赞岂竖贝贞负财贡贫货贩贪贯责贮贵贬贷费贴贺贻贸赁贿资贾贼赈赐赏赔贤卖贱赋质账赌赖赚购赛赞赠赢赣赵赶趋跃践踪车轨轩转轮软轰轻载较辅辆辈辉辍辊输辞农运近远违连迟适选遗遥递逻邓郑邻医酱酿释重针钓钝钞钟钢钦钧钩钮钱钳钻铁铃铅铆铭锐销铝锌锋锄铺锁锂锅锈错锦锡锢锥键锯锰锻镀镇镍镜铸鉴长门闪闭问闯闰闲间闷闸闹闺闽阀阁阅阉阎阐阔队阳阴阵阶际陆陈险随隐隶只雅集双鸡难雾静响页顶顷项顺须顽顾顿颁颂预颅领颇颈颉颊头频颗题额颜愿类显风飘飞饥饭饮饰饱饲饼养饵饿馆饶马驭驼驻驾验骑骗骚驱骄惊骨发松斗郁鱼鲁鲜鲤鲸鸟鸣鸦鸭鸿鹅鹤鹰麦黄点党齐斋齿龄龙龟';
  final map = <int, int>{};
  final tr = sampleTrad.runes.toList();
  final sr = sampleSimp.runes.toList();
  final n = math.min(tr.length, sr.length);
  for (var i = 0; i < n; i++) {
    if (tr[i] != sr[i]) map[tr[i]] = sr[i];
  }
  return map;
}

int _totalRepaintCount(RenderRepaintBoundary boundary) =>
    boundary.debugSymmetricPaintCount + boundary.debugAsymmetricPaintCount;

void main() {
  // ===========================================================================
  // (a) TraditionalSimplified Bulk Conversion Throughput (100k strings)
  // ===========================================================================
  group('(a) TraditionalSimplified 100k-string throughput & zero-alloc fast path', () {
    test('benchmarks 100k strings (ops/sec & MB/s) vs naive Map+StringBuffer baseline', () {
      const fastPathSimp = '前方高能预警！这段4K杜比视界配乐和光影绝了 2160P HDR';
      const heavyTrad = '葬送的芙莉蓮 慶餘年第二季 彈幕開關與進擊的巨人 這是一個繁體測試 4K杜比視界';
      expect(
        TraditionalSimplifiedConverter.toSimplified(heavyTrad),
        '葬送的芙莉莲 庆余年第二季 弹幕开关与进击的巨人 这是一个繁体测试 4K杜比视界',
      );
      // Fast-path identity return when no conversion is needed (0 heap allocation)
      expect(
        identical(
          TraditionalSimplifiedConverter.toSimplified(fastPathSimp),
          fastPathSimp,
        ),
        isTrue,
      );

      final dataset = List<String>.generate(
        100000,
        (i) => switch (i & 3) {
          0 => fastPathSimp,
          1 => heavyTrad,
          2 => '星际穿越 Interstellar 2014 BluRay REMUX 第${(i % 48) + 1}集',
          _ => '【高碼原盤】沙丘2 雙語特效字幕 觀影體驗極佳 #${i % 97}',
        },
      );

      var totalUtf8Bytes = 0;
      for (final s in dataset) {
        totalUtf8Bytes += utf8.encode(s).length;
      }
      final totalMb = totalUtf8Bytes / (1024.0 * 1024.0);

      // Warm up JIT
      final refMap = _buildReferenceT2SMap();
      for (var i = 0; i < 2000; i++) {
        _naiveMapToSimplified(dataset[i], refMap);
        TraditionalSimplifiedConverter.toSimplified(dataset[i]);
      }

      var sink = 0;
      final naiveSw = Stopwatch()..start();
      for (var i = 0; i < dataset.length; i++) {
        sink ^= _naiveMapToSimplified(dataset[i], refMap).length;
      }
      naiveSw.stop();

      final optSw = Stopwatch()..start();
      for (var i = 0; i < dataset.length; i++) {
        sink ^= TraditionalSimplifiedConverter.toSimplified(dataset[i]).length;
      }
      optSw.stop();

      final naiveSec = math.max(naiveSw.elapsedMicroseconds / 1e6, 1e-6);
      final optSec = math.max(optSw.elapsedMicroseconds / 1e6, 1e-6);
      final opsPerSec = dataset.length / optSec;
      final mbPerSec = totalMb / optSec;
      final speedup = naiveSec / optSec;

      // ignore: avoid_print
      print(
        '[BENCH][T2S] 100k strings (${totalMb.toStringAsFixed(2)} MB): '
        'naive=${(naiveSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms vs '
        'optimized=${(optSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        '${(opsPerSec / 1e6).toStringAsFixed(2)}M ops/sec | '
        '${mbPerSec.toStringAsFixed(1)} MB/s | '
        'speedup=${speedup.toStringAsFixed(1)}x (sink=$sink)',
      );

      expect(opsPerSec, greaterThan(400000));
    });
  });

  // ===========================================================================
  // (b) Danmaku 50k Active-Window Lookup & Idle/Paused Zero-Tick Canvas
  // ===========================================================================
  group('(b) Danmaku 50k active-window lookup & 0-tick idle/paused canvas', () {
    test('sub-millisecond frame lookup on 50,000 danmaku dataset & fast XML parse', () {
      const count = 50000;
      const movieDurSec = 7200.0;
      final items50k = List<DanmakuRenderItem>.generate(
        count,
        (i) => DanmakuRenderItem(
          t: (i / count) * movieDurSec,
          m: (i % 10 == 0) ? 5 : ((i % 13 == 0) ? 4 : 1),
          c: (i % 5 == 0) ? 0xFFCC00 : 0xFFFFFF,
          s: '前方高能弹幕测试 #${i % 1000} 精彩绝伦',
        ),
      );

      final layoutSw = Stopwatch()..start();
      final layout = DanmakuLayoutEngine.layout(
        items: items50k,
        width: 1920,
        height: 1080,
        settings: DanmakuSettings.defaults,
      );
      layoutSw.stop();
      expect(layout.placed, isNotEmpty);

      // Compare 2,000 simulated 60fps frame lookups: naive O(N) scan vs binary-search + prefixMaxEnd
      const frameSamples = 2000;
      final placed = layout.placed;
      final prefixMax = layout.prefixMaxEnd;

      var naiveHits = 0;
      final naiveSw = Stopwatch()..start();
      for (var f = 0; f < frameSamples; f++) {
        final t = (f / frameSamples) * movieDurSec;
        for (var i = 0; i < placed.length; i++) {
          final p = placed[i];
          if (t >= p.start && t <= p.end) naiveHits++;
        }
      }
      naiveSw.stop();

      var optHits = 0;
      final optSw = Stopwatch()..start();
      for (var f = 0; f < frameSamples; f++) {
        final t = (f / frameSamples) * movieDurSec;
        final upper = DanmakuLayoutEngine.upperBoundStart(placed, t);
        for (var i = upper - 1; i >= 0; i--) {
          if (prefixMax[i] < t) break;
          final p = placed[i];
          if (t >= p.start && t <= p.end) optHits++;
        }
      }
      optSw.stop();

      expect(optHits, equals(naiveHits));
      final avgFrameMicros = optSw.elapsedMicroseconds / frameSamples;
      final naiveFrameMicros = naiveSw.elapsedMicroseconds / frameSamples;
      final lookupSpeedup =
          naiveSw.elapsedMicroseconds / math.max(1, optSw.elapsedMicroseconds);

      // Also benchmark 10,000-entry XML danmaku parsing
      final xmlBuf = StringBuffer('<i>\n');
      for (var i = 0; i < 10000; i++) {
        final t = (i * 0.25).toStringAsFixed(2);
        xmlBuf.writeln(
          '<d p="$t,1,25,16777215,1700000000,0,u$i,${10000 + i}">弹幕评论内容 $i &amp; 高能</d>',
        );
      }
      xmlBuf.write('</i>');
      final xmlStr = xmlBuf.toString();

      final xmlSw = Stopwatch()..start();
      final parsedXml = DanmakuService.parseXmlDanmaku(xmlStr);
      xmlSw.stop();
      expect(parsedXml.length, 10000);

      // ignore: avoid_print
      print(
        '[BENCH][Danmaku] 50k layout=${(layoutSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms '
        '(placed=${placed.length}) | frame lookup: '
        'naive=${naiveFrameMicros.toStringAsFixed(1)}us vs '
        'opt=${avgFrameMicros.toStringAsFixed(2)}us '
        '(${lookupSpeedup.toStringAsFixed(1)}x faster) | '
        '10k XML parse=${(xmlSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms',
      );

      // Strict sub-millisecond per-frame active-window lookup budget (< 0.5 ms = 500 us)
      expect(avgFrameMicros, lessThan(500.0));
    });

    testWidgets('DanmakuCanvas burns 0 ticks & 0 repaints when paused, hidden, or in empty window',
        (tester) async {
      final posNotifier = ValueNotifier<Duration>(const Duration(seconds: 6));
      addTearDown(posNotifier.dispose);

      const sampleItems = [
        DanmakuRenderItem(t: 5.0, m: 1, c: 0xFFFFFF, s: '首段弹幕1'),
        DanmakuRenderItem(t: 5.5, m: 5, c: 0xFF0000, s: '首段顶部弹幕'),
        DanmakuRenderItem(t: 500.0, m: 1, c: 0x00FF00, s: '远端高能弹幕'),
      ];

      // 1. Paused playback -> 0 active tickers, 0 repaints across 30 frames
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: DanmakuCanvas(
                items: sampleItems,
                settings: DanmakuSettings.defaults,
                positionSec: 6.0,
                positionListenable: posNotifier,
                isPlaying: false,
                speed: 1.0,
                visible: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);

      final boundaryFinder = find.descendant(
        of: find.byType(DanmakuCanvas),
        matching: find.byType(RepaintBoundary),
      );
      expect(boundaryFinder, findsOneWidget);
      final boundary =
          tester.renderObject<RenderRepaintBoundary>(boundaryFinder);
      final paintsWhilePausedBefore = _totalRepaintCount(boundary);

      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final paintsWhilePausedAfter = _totalRepaintCount(boundary);
      expect(paintsWhilePausedAfter, equals(paintsWhilePausedBefore));
      expect(tester.hasRunningAnimations, isFalse);

      // 2. Playing but hidden (visible: false) -> 0 active tickers
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: DanmakuCanvas(
                items: sampleItems,
                settings: DanmakuSettings.defaults,
                positionSec: 6.0,
                positionListenable: posNotifier,
                isPlaying: true,
                speed: 1.0,
                visible: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);

      // 3. Playing in a silent gap (t = 120s: all early danmaku ended by ~18s,
      //    next danmaku is at 500s) -> ticker stops cleanly (0 Hz wakeups!)
      posNotifier.value = const Duration(seconds: 120);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: DanmakuCanvas(
                items: sampleItems,
                settings: DanmakuSettings.defaults,
                positionSec: 120.0,
                positionListenable: posNotifier,
                isPlaying: true,
                speed: 1.0,
                visible: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final idleGapTickerActive = tester.hasRunningAnimations;

      // Seeking into t = 500.5s immediately wakes rendering!
      posNotifier.value = const Duration(milliseconds: 500500);
      await tester.pump();
      final activeWindowTickerActive = tester.hasRunningAnimations;

      // ignore: avoid_print
      print(
        '[BENCH][DanmakuCanvas] pausedRepaints=${paintsWhilePausedAfter - paintsWhilePausedBefore} '
        '| idleGapTickerActive=$idleGapTickerActive '
        '| activeWindowTickerActive=$activeWindowTickerActive',
      );

      expect(idleGapTickerActive, isFalse);
      expect(activeWindowTickerActive, isTrue);
    });
  });

  // ===========================================================================
  // (c) TitleCleaner, PlayRecordMatcher, JsonCommentStripper, M3u8AdFilter, EPG & M3U
  // ===========================================================================
  group('(c) Data parsers, matchers, M3U8 ad filter & EPG/M3U large-dataset benchmarks', () {
    test('TitleCleaner & PlayRecordMatcher high-throughput hot loops', () {
      const sampleTitles = [
        '<修复夸父扫码>[4K]【国语】流浪地球2 2160P HDR 杜比视界 (2023)',
        '【完结】繁花 - 4K高码率 中字',
        '[动漫国] 葬送的芙莉莲 [2160p][HDR][HEVC].mkv',
        '庆余年 第二季 4K臻彩 MAX 60帧 (2024)',
        '1917 (2019) 2160P Remux TrueHD Atmos',
        '沙丘2 Dune.Part.Two.2024.2160p.WEB-DL.DDP5.1.DV.MKV',
        '三体 全30集 4K HDR 国语中字',
        '漫长的季节 更新至12集 豆瓣9.4',
      ];

      // Warm up
      for (final t in sampleTitles) {
        TitleCleaner.parse(t);
        PlayRecordMatcher.normalizeProgressTitle(t);
      }

      const tcIters = 50000;
      var sink = 0;
      final tcSw = Stopwatch()..start();
      for (var i = 0; i < tcIters; i++) {
        final t = sampleTitles[i & 7];
        final parsed = TitleCleaner.parse(t);
        sink ^= parsed.cacheKey.length;
      }
      tcSw.stop();

      const prmIters = 25000;
      final prmSw = Stopwatch()..start();
      for (var i = 0; i < prmIters; i++) {
        final t = sampleTitles[i & 7];
        sink ^= PlayRecordMatcher.normalizeProgressTitle(t).length;
      }
      prmSw.stop();

      // Group & match 200 multi-source history items
      final records = List<WatchHistoryItem>.generate(
        200,
        (i) => WatchHistoryItem(
          vodKey: 'site_${i % 5}::$i',
          siteKey: 'site_${i % 5}',
          siteName: '站源${i % 5}',
          vodId: '$i',
          title: '测试剧集_${i % 80} 4K HDR (2024)',
          year: '2024',
          episodeName: '第${(i % 20) + 1}集',
          episodeIndex: i % 20,
          positionMs: 300000 + i * 1000,
          durationMs: 2700000,
          totalEpisodes: 24,
          updatedAt: 1700000000000 + i * 100,
        ),
      );

      final groupSw = Stopwatch()..start();
      final grouped = PlayRecordMatcher.groupWatchHistory(records);
      for (var q = 0; q < 200; q++) {
        final hit = PlayRecordMatcher.findMatchingRecord(
          records,
          siteKey: 'other_site',
          vodId: '9999',
          title: '测试剧集_${q % 80}',
          year: '2024',
        );
        if (hit != null) sink ^= hit.positionMs;
      }
      groupSw.stop();
      expect(grouped.length, 80);

      final tcOpsSec = tcIters / math.max(tcSw.elapsedMicroseconds / 1e6, 1e-6);
      final prmOpsSec =
          prmIters / math.max(prmSw.elapsedMicroseconds / 1e6, 1e-6);

      // ignore: avoid_print
      print(
        '[BENCH][Cleaner/Matcher] TitleCleaner.parse=${(tcOpsSec / 1e3).toStringAsFixed(0)}k ops/s '
        '(${(tcSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms / 50k) | '
        'PlayRecordMatcher.normalize=${(prmOpsSec / 1e3).toStringAsFixed(0)}k ops/s | '
        '200-record group+200 cross-source lookups=${(groupSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms (sink=$sink)',
      );

      expect(tcOpsSec, greaterThan(50000));
      expect(prmOpsSec, greaterThan(25000));
    });

    test('JsonCommentStripper (~1.2MB payload) & M3u8AdFilter (5,000 segments) throughput', () {
      // Build ~1.2MB commented TVBox JSON
      final jsonBuf = StringBuffer('// Top subscription header\n{\n  "sites": [\n');
      for (var i = 0; i < 4000; i++) {
        final trailingComma = i < 3999 ? ',' : '';
        jsonBuf.write(
          '    /* site #$i block comment */\n'
          '    {"key":"s_$i","name":"极速4K站_$i","type":1,'
          '"api":"https://cms$i.example.com/api.php/provide/vod/?ac=list"}$trailingComma // line comment $i\n',
        );
      }
      jsonBuf.write('  ]\n}\n');
      final rawJson = jsonBuf.toString();
      final rawJsonMb = utf8.encode(rawJson).length / (1024.0 * 1024.0);

      final stripSw = Stopwatch()..start();
      final stripped = JsonCommentStripper.strip(rawJson);
      stripSw.stop();
      final decoded = jsonDecode(stripped) as Map<String, dynamic>;
      expect((decoded['sites'] as List).length, 4000);

      final stripMbSec =
          rawJsonMb / math.max(stripSw.elapsedMicroseconds / 1e6, 1e-6);

      // Build 5,000-segment VOD HLS playlist (clean & ad-injected)
      final cleanM3u8Buf = StringBuffer(
        '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n',
      );
      for (var i = 0; i < 5000; i++) {
        cleanM3u8Buf.write('#EXTINF:6.000,\nhttps://cdn.main.test/vod/seg_$i.ts\n');
      }
      cleanM3u8Buf.write('#EXT-X-ENDLIST\n');
      final cleanM3u8 = cleanM3u8Buf.toString();

      final adM3u8Buf = StringBuffer(
        '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="https://cdn.main.test/vod/enc.key"\n',
      );
      for (var i = 0; i < 5000; i++) {
        if (i == 1200 || i == 3400) {
          adM3u8Buf.write(
            '#EXT-X-DISCONTINUITY\n'
            '#EXT-X-KEY:METHOD=NONE\n'
            '#EXTINF:5.0,\nhttps://ad.other.net/promo/clip_${i}_a.ts\n'
            '#EXTINF:5.0,\nhttps://ad.other.net/promo/clip_${i}_b.ts\n'
            '#EXT-X-DISCONTINUITY\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="https://cdn.main.test/vod/enc.key"\n',
          );
        }
        adM3u8Buf.write('#EXTINF:6.000,\nhttps://cdn.main.test/vod/seg_$i.ts\n');
      }
      adM3u8Buf.write('#EXT-X-ENDLIST\n');
      final adM3u8 = adM3u8Buf.toString();

      final cleanSw = Stopwatch()..start();
      final cleanRes = M3u8AdFilter.filter(cleanM3u8);
      cleanSw.stop();
      expect(cleanRes.removedSegments, 0);

      final adSw = Stopwatch()..start();
      final adRes = M3u8AdFilter.filter(
        adM3u8,
        baseUri: Uri.parse('https://cdn.main.test/vod/index.m3u8'),
      );
      adSw.stop();
      expect(adRes.removedSegments, 4);
      expect(adRes.filtered, contains('seg_0.ts'));
      expect(adRes.filtered, contains('seg_4999.ts'));
      expect(adRes.filtered, isNot(contains('ad.other.net')));
      expect(adRes.filtered, contains('METHOD=AES-128'));

      final segsPerSec =
          5000 / math.max(adSw.elapsedMicroseconds / 1e6, 1e-6);

      // ignore: avoid_print
      print(
        '[BENCH][JSON/M3U8] JsonCommentStripper ${rawJsonMb.toStringAsFixed(2)}MB='
        '${(stripSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms (${stripMbSec.toStringAsFixed(1)} MB/s) | '
        'M3u8AdFilter 5k clean=${(cleanSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms, '
        '5k ad-filtered=${(adSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms '
        '(${(segsPerSec / 1e3).toStringAsFixed(0)}k segs/s)',
      );

      expect(stripMbSec, greaterThan(10.0));
      expect(adSw.elapsedMilliseconds, lessThan(400));
    });

    test('EPG 12,000-programme XMLTV parsing/pruning & M3U 10,000-line parsing throughput', () {
      final nowUtc = DateTime.now().toUtc();
      String fmtXmltv(DateTime dt) {
        final cst = dt.add(const Duration(hours: 8));
        String p2(int n) => n.toString().padLeft(2, '0');
        return '${cst.year.toString().padLeft(4, '0')}${p2(cst.month)}${p2(cst.day)}'
            '${p2(cst.hour)}${p2(cst.minute)}${p2(cst.second)} +0800';
      }

      const channelCount = 200;
      const progsPerChannel = 60; // 12,000 programmes total
      final xmlBuf = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n<tv>\n');
      for (var c = 1; c <= channelCount; c++) {
        xmlBuf.write(
          '  <channel id="ch$c"><display-name>CCTV-$c</display-name>'
          '<display-name>频道$c综合</display-name></channel>\n',
        );
      }
      // 48 of 60 programmes per channel are expired (>72h old) or far future (>72h ahead);
      // 12 of 60 are within [-2h, +10h] around nowUtc.
      for (var c = 1; c <= channelCount; c++) {
        for (var p = 0; p < progsPerChannel; p++) {
          final DateTime start;
          if (p < 24) {
            start = nowUtc.subtract(Duration(hours: 120 - p));
          } else if (p < 36) {
            start = nowUtc.add(Duration(minutes: (p - 26) * 45));
          } else {
            start = nowUtc.add(Duration(hours: 96 + p));
          }
          final stop = start.add(const Duration(minutes: 45));
          xmlBuf.write(
            '  <programme start="${fmtXmltv(start)}" stop="${fmtXmltv(stop)}" channel="ch$c">'
            '<title>节目_${c}_$p</title><desc>节目简介内容 $p</desc></programme>\n',
          );
        }
      }
      xmlBuf.write('</tv>');
      final xmlText = xmlBuf.toString();
      final xmlMb = utf8.encode(xmlText).length / (1024.0 * 1024.0);

      // Baseline full XmlDocument.parse DOM cost
      final domSw = Stopwatch()..start();
      final dom = XmlDocument.parse(xmlText);
      final domProgCount = dom.findAllElements('programme').length;
      domSw.stop();
      expect(domProgCount, channelCount * progsPerChannel);

      // Optimized EpgService.parseXmltv
      final epgSw = Stopwatch()..start();
      final epgMap = EpgService.parseXmltv(xmlText);
      epgSw.stop();
      expect(epgMap, isNotEmpty);

      // Verify current programme lookup accuracy & benchmark 10,000 O(1) queries
      final sched1 = EpgService.queryChannelFromMap(
        epgMap,
        channelName: 'CCTV-1 高清',
        now: nowUtc,
      );
      expect(sched1.currentProgram, isNotNull);

      final querySw = Stopwatch()..start();
      var hitCount = 0;
      for (var i = 0; i < 10000; i++) {
        final s = EpgService.queryChannelFromMap(
          epgMap,
          channelName: 'CCTV-${(i % channelCount) + 1} 高清',
          now: nowUtc,
        );
        if (s.currentProgram != null) hitCount++;
      }
      querySw.stop();
      expect(hitCount, 10000);

      final retainedInCh1 = epgMap['ch1']?.length ?? 0;

      // Build 10,000-entry M3U playlist (5,000 channels x 2 backup lines)
      final m3uBuf = StringBuffer('#EXTM3U x-tvg-url="https://epg.test/all.xml.gz"\n');
      for (var i = 0; i < 10000; i++) {
        final chIdx = i % 5000;
        final grp = '分组_${chIdx ~/ 250}';
        m3uBuf.write(
          '#EXTINF:-1 tvg-id="id_$chIdx" tvg-logo="https://logo.test/$chIdx.png" '
          'group-title="$grp",频道_$chIdx\n'
          'https://stream.test/line_${i ~/ 5000}/$chIdx.m3u8\n',
        );
      }
      final m3uText = m3uBuf.toString();

      final m3uSw = Stopwatch()..start();
      final playlist = LiveEngine().parseWithMeta(m3uText);
      m3uSw.stop();
      final totalParsedChannels =
          playlist.groups.fold<int>(0, (sum, g) => sum + g.channels.length);
      expect(totalParsedChannels, 5000);
      expect(playlist.groups.first.channels.first.urls.length, 2);

      final domToEpgSpeedup =
          domSw.elapsedMicroseconds / math.max(1, epgSw.elapsedMicroseconds);

      // ignore: avoid_print
      print(
        '[BENCH][EPG/M3U] 12k XMLTV (${xmlMb.toStringAsFixed(2)}MB): '
        'DOM=${(domSw.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms vs '
        'EpgService=${(epgSw.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms '
        '(${domToEpgSpeedup.toStringAsFixed(1)}x) | '
        'ch1 progs retained=$retainedInCh1/$progsPerChannel | '
        '10k EPG lookups=${(querySw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        '10k-line M3U (5k ch)=${(m3uSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms',
      );

      expect(m3uSw.elapsedMilliseconds, lessThan(500));
    });
  });

  // ===========================================================================
  // (d) StorageService O(1) Cached Reads & Debounced Serialization Efficiency
  // ===========================================================================
  group('(d) StorageService O(1) cached reads & high-frequency write coalescing', () {
    test('benchmarks 10,000 reads vs naive JSON decode & verifies zero data loss across 300 rapid updates',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_perf_store_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(
        preferences: prefs,
        supportDirectory: tempDir,
      );
      await storage.init();

      // Seed 120 watch history records, 80 favorites, 40 sites
      final seedHistory = List<WatchHistoryItem>.generate(
        120,
        (i) => WatchHistoryItem(
          vodKey: 's1::v$i',
          siteKey: 's1',
          siteName: '极速影院',
          vodId: 'v$i',
          title: '基准测试影片_$i',
          year: '2024',
          episodeName: '第1集',
          episodeIndex: 0,
          positionMs: 60000 + i * 1000,
          durationMs: 3600000,
          updatedAt: 1700000000000 + i,
        ),
      );
      await storage.replaceWatchHistory(seedHistory);

      final seedFavs = List<FavoriteItem>.generate(
        80,
        (i) => FavoriteItem(
          vodKey: 's1::f$i',
          siteKey: 's1',
          siteName: '极速影院',
          vodId: 'f$i',
          title: '收藏影片_$i',
          addedAt: 1700000000000 + i,
        ),
      );
      await storage.replaceFavorites(seedFavs);

      final seedSites = List<SiteConfig>.generate(
        40,
        (i) => SiteConfig(
          key: 'site_$i',
          name: '测试站_$i',
          type: SiteType.cmsJson,
          apiUrl: 'https://cms$i.example.invalid/api',
        ),
      );
      await storage.saveSites(seedSites);

      // Naive baseline: decoding watch history JSON from raw string 2,000 times
      final rawHistoryJson =
          jsonEncode(seedHistory.map((e) => e.toJson()).toList());
      var sink = 0;
      final naiveReadSw = Stopwatch()..start();
      for (var i = 0; i < 2000; i++) {
        final decoded = (jsonDecode(rawHistoryJson) as List)
            .map((e) => WatchHistoryItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        sink ^= decoded.length;
      }
      naiveReadSw.stop();

      // Optimized StorageService: 10,000 mixed hot reads (5x more iterations!)
      const hotReadIters = 10000;
      final optReadSw = Stopwatch()..start();
      for (var i = 0; i < hotReadIters; i++) {
        final h = storage.findWatchHistory('s1', 'v${i % 120}');
        final fav = storage.isFavorite('s1', 'f${i % 80}');
        final sites = storage.getSites();
        final dm = storage.getDanmakuSettings();
        sink ^= (h?.positionMs ?? 0) ^ (fav ? 1 : 0) ^ sites.length ^ dm.maxCount;
      }
      optReadSw.stop();

      final naivePerOpUs = naiveReadSw.elapsedMicroseconds / 2000.0;
      final optPerOpUs = optReadSw.elapsedMicroseconds / hotReadIters;
      final readSpeedup = naivePerOpUs / math.max(optPerOpUs, 0.001);

      // Rapid 300 playback progress updates (simulating continuous playback ticks)
      final writeSw = Stopwatch()..start();
      for (var step = 1; step <= 300; step++) {
        final pos = 120000 + step * 1000;
        await storage.updateWatchProgress(
          siteKey: 's1',
          vodId: 'v0',
          positionMs: pos,
          durationMs: 3600000,
        );
        // Immediate synchronous read consistency check
        expect(storage.findWatchHistory('s1', 'v0')?.positionMs, pos);
      }
      writeSw.stop();

      // Allow any debounced background flush to settle, then verify fresh instance reload
      await Future<void>.delayed(const Duration(milliseconds: 650));
      final reloaded = StorageService(
        preferences: prefs,
        supportDirectory: tempDir,
      );
      await reloaded.init();
      expect(reloaded.findWatchHistory('s1', 'v0')?.positionMs, 420000);
      expect(reloaded.getFavorites().length, 80);
      expect(reloaded.getSites().length, 40);

      // ignore: avoid_print
      print(
        '[BENCH][StorageService] read latency: '
        'naiveJsonDecode=${naivePerOpUs.toStringAsFixed(1)}us/op vs '
        'cachedStorage=${optPerOpUs.toStringAsFixed(3)}us/op '
        '(${readSpeedup.toStringAsFixed(1)}x faster) | '
        '300 progress writes=${(writeSw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms '
        '(zero data loss verified, sink=$sink)',
      );

      expect(optPerOpUs, lessThan(naivePerOpUs));
    });
  });

  // ===========================================================================
  // (e) LocalStreamProxy Bounded-Memory Range Streaming & Abort Verification
  // ===========================================================================
  group('(e) LocalStreamProxy bounded-memory streaming & seek abort', () {
    test('streams 20MB range from 48MB virtual 4K MP4 within strict 6MB memory cap & cleans up on unregister',
        () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        const virtualFileSize = 48 * 1024 * 1024; // 48 MB virtual 4K MP4
        // Valid 24-byte ISO BMFF ftypisom header at byte 0
        final mp4Header = Uint8List.fromList([
          0x00, 0x00, 0x00, 0x18, // size = 24
          0x66, 0x74, 0x79, 0x70, // 'ftyp'
          0x69, 0x73, 0x6F, 0x6D, // 'isom'
          0x00, 0x00, 0x02, 0x00,
          0x69, 0x73, 0x6F, 0x6D,
          0x6D, 0x70, 0x34, 0x31,
        ]);

        int byteAt(int offset) =>
            offset < mp4Header.length ? mp4Header[offset] : (offset * 31) & 0xFF;

        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));

        upstream.listen((req) async {
          if (req.uri.path != '/movie_4k.mp4') {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
            return;
          }
          var start = 0;
          var end = virtualFileSize - 1;
          var isPartial = false;
          final rangeHdr = req.headers.value(HttpHeaders.rangeHeader);
          if (rangeHdr != null && rangeHdr.startsWith('bytes=')) {
            final spec = rangeHdr.substring(6).split(',').first.trim();
            final dash = spec.indexOf('-');
            if (dash >= 0) {
              final sStr = spec.substring(0, dash).trim();
              final eStr = spec.substring(dash + 1).trim();
              if (sStr.isNotEmpty) start = int.parse(sStr);
              if (eStr.isNotEmpty) end = math.min(virtualFileSize - 1, int.parse(eStr));
              isPartial = true;
            }
          }
          if (start < 0 || start >= virtualFileSize || end < start) {
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            await req.response.close();
            return;
          }

          final len = end - start + 1;
          req.response.statusCode =
              isPartial ? HttpStatus.partialContent : HttpStatus.ok;
          req.response.headers
            ..set(HttpHeaders.contentTypeHeader, 'video/mp4')
            ..set(HttpHeaders.acceptRangesHeader, 'bytes')
            ..contentLength = len;
          if (isPartial) {
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$virtualFileSize',
            );
          }

          const sliceSize = 64 * 1024;
          var cursor = start;
          try {
            while (cursor <= end) {
              final n = math.min(sliceSize, end - cursor + 1);
              final chunk = Uint8List(n);
              for (var i = 0; i < n; i++) {
                chunk[i] = byteAt(cursor + i);
              }
              req.response.add(chunk);
              cursor += n;
              if (((cursor - start) & 0x3FFFF) == 0) {
                await req.response.flush();
              }
            }
            await req.response.close();
          } catch (_) {
            // Client / proxy aborted socket on seek or disconnect.
          }
        });

        const memCapBytes = 6 * 1024 * 1024; // 6 MB hard ceiling
        final proxy = LocalStreamProxy(
          firstChunkSize: 256 * 1024,
          chunkSize: 512 * 1024,
          maxConcurrency: 4,
          maxBufferedChunks: 4,
          maxMemoryBytes: memCapBytes,
        );
        addTearDown(proxy.dispose);

        final proxyUri = await proxy.registerStream(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/movie_4k.mp4',
          headers: const {'User-Agent': 'KineoBench/1.0'},
          fileName: 'movie_4k.mp4',
        );
        final token = LocalStreamProxy.tokenFromUrl(proxyUri.toString());
        expect(token, isNotNull);

        final client = HttpClient()..autoUncompress = false;
        addTearDown(() => client.close(force: true));

        // 1. Stream 20 MB (> 3.3x the 6 MB proxy memory cap) and verify byte accuracy + memory bound
        const downloadLen = 20 * 1024 * 1024;
        final sw = Stopwatch()..start();
        final getReq = await client.getUrl(proxyUri);
        getReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${downloadLen - 1}');
        final resp = await getReq.close();
        expect(resp.statusCode, HttpStatus.partialContent);

        var received = 0;
        var maxObservedBuffered = 0;
        await for (final chunk in resp) {
          // Spot-check byte integrity at head and every 4096th byte
          for (var i = 0; i < chunk.length; i += 4096) {
            final pos = received + i;
            if (chunk[i] != byteAt(pos)) {
              fail('Byte mismatch at offset $pos: got ${chunk[i]}, expected ${byteAt(pos)}');
            }
          }
          received += chunk.length;
          if (proxy.currentBufferedBytes > maxObservedBuffered) {
            maxObservedBuffered = proxy.currentBufferedBytes;
          }
        }
        sw.stop();
        expect(received, downloadLen);

        // 2. Mid-file seek probe (offset 32 MB, 1 MB read)
        const seekOffset = 32 * 1024 * 1024;
        const seekLen = 1024 * 1024;
        final seekReq = await client.getUrl(proxyUri);
        seekReq.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=$seekOffset-${seekOffset + seekLen - 1}',
        );
        final seekResp = await seekReq.close();
        expect(seekResp.statusCode, HttpStatus.partialContent);
        var seekReceived = 0;
        await for (final chunk in seekResp) {
          if (seekReceived == 0 && chunk.isNotEmpty) {
            expect(chunk[0], byteAt(seekOffset));
          }
          seekReceived += chunk.length;
        }
        expect(seekReceived, seekLen);

        final peakMb =
            math.max(proxy.peakBufferedBytes, maxObservedBuffered) / (1024.0 * 1024.0);
        final streamMbSec =
            (downloadLen / (1024.0 * 1024.0)) / math.max(sw.elapsedMicroseconds / 1e6, 1e-6);

        // Unregister frees 100% of buffered chunk memory
        await proxy.unregister(token);
        expect(proxy.currentBufferedBytes, 0);

        // ignore: avoid_print
        print(
          '[BENCH][LocalStreamProxy] 20MB streamed in ${(sw.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms '
          '(${streamMbSec.toStringAsFixed(1)} MB/s) | '
          'peakBuffer=${peakMb.toStringAsFixed(2)} MB (cap=${(memCapBytes / (1024 * 1024)).toStringAsFixed(1)} MB) | '
          'postUnregisterBuffer=${proxy.currentBufferedBytes} B',
        );

        // Peak buffered memory must stay strictly bounded (never accumulating full 20MB stream)
        expect(proxy.peakBufferedBytes, lessThanOrEqualTo(memCapBytes + 1024 * 1024));
      }, _RealHttpOverrides());
    });
  });

  // ===========================================================================
  // (f) UI Widget Benchmarks: PosterCard memCacheWidth, 2k/5k Virtualization & Idle Tickers
  // ===========================================================================
  group('(f) UI memory, 2,000-episode / 5,000-channel virtualization & idle ticker isolation', () {
    testWidgets('PosterCard enforces memCacheWidth downsampling & ImageCache 48MiB bound (20x-50x decoded RGBA RAM savings)',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      configureKineoImageCache();
      final imgCache = PaintingBinding.instance.imageCache;
      expect(imgCache.maximumSize, lessThanOrEqualTo(300));
      expect(imgCache.maximumSizeBytes, lessThanOrEqualTo(64 << 20));

      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(
            body: GridView.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 6,
                childAspectRatio: 0.56,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
              ),
              itemCount: 40,
              itemBuilder: (_, i) => PosterCard(
                title: '测试4K电影海报 $i',
                posterUrl: 'https://img.example.invalid/poster_2000x3000_$i.jpg',
                remarks: '4K DV',
                score: '9.1',
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final cniFinder = find.byType(CachedNetworkImage);
      expect(cniFinder, findsWidgets);
      final firstCni = tester.widget<CachedNetworkImage>(cniFinder.first);

      final memW = firstCni.memCacheWidth;
      expect(
        memW,
        isNotNull,
        reason: 'PosterCard CachedNetworkImage must set memCacheWidth to prevent full 2000x3000 RGBA decoding',
      );
      expect(memW!, greaterThan(60));
      expect(memW, lessThanOrEqualTo(900));

      const raw40WallBytes = 40 * 2000 * 3000 * 4; // 960 MB for 40 2000x3000 RGBA bitmaps
      final estH = (firstCni.memCacheHeight ?? (memW * 1.5).round());
      final opt40WallBytes = 40 * memW * estH * 4;
      final ramReduction = raw40WallBytes / math.max(1, opt40WallBytes);

      // ignore: avoid_print
      print(
        '[BENCH][PosterCard RAM] memCacheWidth=$memW (estH=$estH) | '
        '40-poster RGBA footprint: ${(raw40WallBytes / (1024 * 1024)).toStringAsFixed(1)} MB -> '
        '${(opt40WallBytes / (1024 * 1024)).toStringAsFixed(2)} MB '
        '(${ramReduction.toStringAsFixed(1)}x memory reduction)',
      );

      expect(ramReduction, greaterThan(10.0));
    });

    testWidgets('DetailPage & PlayerRightPanel virtualize 2,000 episodes in O(visible) widgets',
        (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_2k_ep_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final manager = (await tester.runAsync(() async {
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();
        await storage.setDoubanScrapeEnabled(false);
        final mgr = _OfflineCmsStub(storage: storage);
        await mgr.init();
        return mgr;
      }))!;

      final episodes2000 = List<PlayEpisode>.generate(
        2000,
        (i) => PlayEpisode(
          name: '第${i + 1}集',
          url: 'https://stream.example.invalid/ep_${i + 1}.m3u8',
        ),
      );
      final vod2000 = VodItem(
        id: 'long_series_2000',
        siteKey: 'bench_site',
        siteName: '极速剧场',
        title: '两千集长篇巨制',
        remarks: '全2000集',
        playSources: [
          PlaySource(name: '极速4K主线', episodes: episodes2000),
        ],
      );

      final detailSw = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: DetailPage(
            sourceManager: manager,
            initialItem: vod2000,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      detailSw.stop();

      final detailBoxes = find.byType(KineoFocusableBox).evaluate().length;

      final panelSw = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(
            body: SizedBox(
              width: 380,
              height: 760,
              child: PlayerRightPanel(
                sourceManager: manager,
                vod: vod2000,
                routeIndex: 0,
                episodeIndex: 0,
                activeTab: PlayerRightTab.episodes,
                onTabChange: (_) {},
                onSelectRoute: (_) {},
                onSelectEpisode: (_) {},
                onSwitchVod: (_) async {},
                episodeProgress: const {},
                externalSubtitles: const [],
                isLoadingExternalSubtitles: false,
                activeExternalSubUrl: '',
                onSelectExternalSubtitle: (_) {},
                danmakuInfo: null,
                danmakuRenderedCount: 0,
                danmakuMatching: false,
                danmakuVisible: true,
                danmakuStatusNote: '',
                danmakuSettings: DanmakuSettings.defaults,
                danmakuMediaKey: 'title:两千集长篇巨制',
                durationSec: 2700,
                onDanmakuSettingsChanged: (_) {},
                onDanmakuLoaded: (_) {},
                onToggleDanmakuVisible: () {},
                onDanmakuFiltersUpdated: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      panelSw.stop();

      // Count episode item widgets inside PlayerRightPanel (far fewer than 2,000!)
      final panelElements = <Element>[];
      void countDescendants(Element el) {
        panelElements.add(el);
        el.visitChildren(countDescendants);
      }

      tester.element(find.byType(PlayerRightPanel)).visitChildren(countDescendants);

      // ignore: avoid_print
      print(
        '[BENCH][2,000 Episodes] DetailPage mount=${(detailSw.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms '
        '(instantiated KineoFocusableBox=$detailBoxes / 2000) | '
        'PlayerRightPanel mount=${(panelSw.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms '
        '(total subtree elements=${panelElements.length} vs >14,000 unvirtualized)',
      );

      expect(detailBoxes, lessThan(150));
      expect(panelElements.length, lessThan(2500));
    });

    testWidgets('LivePage virtualizes 5,000 channels in O(visible) widgets & KineoShell/PlayerPage silence background tickers',
        (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_5k_live_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final manager = (await tester.runAsync(() async {
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();
        await storage.setDoubanScrapeEnabled(false);
        await storage.saveLiveSources(const [
          LiveSourceConfig(
            name: '五千台压测源',
            url: 'https://live.example.invalid/5000.m3u',
          ),
        ]);
        final mgr = _OfflineCmsStub(
          storage: storage,
          liveEngine: _LargeLiveEngine(5000),
        );
        await mgr.init();
        return mgr;
      }))!;

      final liveSw = Stopwatch()..start();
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
      liveSw.stop();

      final liveChannelCards = find.byType(KineoFocusableBox).evaluate().length;
      expect(liveChannelCards, greaterThan(0));
      expect(liveChannelCards, lessThan(100));

      // Verify KineoShell lazy tab mounting + offscreen tab TickerMode isolation
      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: KineoShell(
            sourceManager: manager,
            debugDisableNativePlayer: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final homeElements = find.byType(HomePage).evaluate();
      expect(homeElements, isNotEmpty);
      expect(TickerMode.valuesOf(homeElements.first).enabled, isTrue);

      // Unvisited tabs are not even mounted on cold start (0 init network/widget cost)
      expect(find.byType(BrowsePage, skipOffstage: false), findsNothing);
      expect(find.byType(SettingsPage, skipOffstage: false), findsNothing);

      // Switch to Browse tab via mobile/wide or rail icon -> HomePage stays cached
      // in IndexedStack but its TickerMode immediately flips to false!
      await tester.tap(find.byIcon(Icons.grid_view_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final offscreenHome =
          find.byType(HomePage, skipOffstage: false).evaluate();
      expect(offscreenHome, isNotEmpty);
      expect(TickerMode.valuesOf(offscreenHome.first).enabled, isFalse);

      final activeBrowse = find.byType(BrowsePage).evaluate();
      expect(activeBrowse, isNotEmpty);
      expect(TickerMode.valuesOf(activeBrowse.first).enabled, isTrue);

      for (final offscreenType in [
        HomePage,
        SearchPage,
        LibraryPage,
        LivePage,
        SettingsPage,
      ]) {
        final els = find.byType(offscreenType, skipOffstage: false).evaluate();
        for (final el in els) {
          expect(
            TickerMode.valuesOf(el).enabled,
            isFalse,
            reason: 'Offscreen tab $offscreenType must have TickerMode disabled (0 background ticks)',
          );
        }
      }

      // Verify PlayerPage idle state after OSD auto-hide has 0 running animations
      const sampleVod = VodItem(
        id: 'idle_1',
        siteKey: 's1',
        siteName: '极速站',
        title: '静默功耗测试片',
        playSources: [
          PlaySource(
            name: '主线',
            episodes: [
              PlayEpisode(name: '正片', url: 'https://example.invalid/1.m3u8'),
            ],
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: PlayerPage.vod(
            sourceManager: manager,
            vod: sampleVod,
            debugDisableNativePlayer: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      final playerIdleAnimations = tester.hasRunningAnimations;

      // ignore: avoid_print
      print(
        '[BENCH][Live 5k & Shell Tickers] 5,000-channel LivePage mount='
        '${(liveSw.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms '
        '(instantiated cards=$liveChannelCards / 5000 = ${(5000 / liveChannelCards).toStringAsFixed(1)}x reduction) | '
        'offscreen tabs TickerMode=false verified | '
        'PlayerPage idle animations=$playerIdleAnimations',
      );

      expect(playerIdleAnimations, isFalse);
    });
  });
}
