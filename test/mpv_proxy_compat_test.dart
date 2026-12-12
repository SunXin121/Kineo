import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/cloud/local_stream_proxy.dart';
import 'package:kineo/core/player/m3u8_ad_filter.dart';
import 'package:kineo/core/player/player_utils.dart';
import 'package:kineo/core/utils/loopback_no_proxy.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  group('MPV HTTP proxy & HLS AES-128 compatibility', () {
    test('kMpvProtocolWhitelist includes httpproxy and crypto for proxied HLS',
        () {
      expect(
        kMpvProtocolWhitelist,
        containsAll(<String>[
          'udp',
          'rtp',
          'tcp',
          'tls',
          'data',
          'file',
          'http',
          'https',
          'httpproxy',
          'crypto',
        ]),
      );

      const config = PlayerConfiguration(
        bufferSize: 64 * 1024 * 1024,
        protocolWhitelist: kMpvProtocolWhitelist,
      );
      expect(config.protocolWhitelist, contains('httpproxy'));
      expect(config.protocolWhitelist, contains('crypto'));
    });

    test('kMpvStreamLavfOptions avoids reconnect_streamed EOF hang on chunked HLS',
        () {
      expect(kMpvStreamLavfOptions, contains('reconnect=1'));
      expect(kMpvStreamLavfOptions, contains('reconnect_delay_max=5'));
      expect(kMpvStreamLavfOptions, isNot(contains('reconnect_streamed')));
    });

    test('mergeLoopbackNoProxy appends missing loopback entries cleanly', () {
      expect(mergeLoopbackNoProxy(null), 'localhost,127.0.0.1,::1');
      expect(mergeLoopbackNoProxy('   '), 'localhost,127.0.0.1,::1');
      expect(mergeLoopbackNoProxy('localhost'), 'localhost,127.0.0.1,::1');
      expect(
        mergeLoopbackNoProxy(' *.corp.local , 10.0.0.0/8 '),
        '*.corp.local,10.0.0.0/8,localhost,127.0.0.1,::1',
      );
      expect(
        mergeLoopbackNoProxy('LOCALHOST,127.0.0.1', 'example.com,localhost'),
        'LOCALHOST,127.0.0.1,example.com,::1',
      );
      expect(mergeLoopbackNoProxy('example.com,*'), '*');
      expect(mergeLoopbackNoProxy('example.com', '*'), '*');
    });

    test('ensureLoopbackNoProxy succeeds without throwing on desktop platforms',
        () {
      final result = ensureLoopbackNoProxy(force: true);
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
        expect(result, isNotNull);
        final lower = result!.toLowerCase();
        expect(
          lower == '*' ||
              (lower.contains('localhost') &&
                  lower.contains('127.0.0.1') &&
                  lower.contains('::1')),
          isTrue,
        );
      }
    });

    test('rewriteM3u8Playlist preserves AES-128 key for jinying & 360 streams',
        () {
      const jinyingPlaylist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXT-X-MEDIA-SEQUENCE:0
#EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x00000000000000000000000000000000
#EXTINF:10.0,
https://c.baisiweiting.com:18443/hls/1000/20261121/4110544/plist0.ts
#EXTINF:8.0,
https://c.baisiweiting.com:18443/hls/1000/20261121/4110544/plist1.ts
#EXT-X-ENDLIST
''';
      final rewrittenJinying = LocalStreamProxy.rewriteM3u8Playlist(
        jinyingPlaylist,
        Uri.parse('https://hd.kuktxu.com/play/elYxMvga/index.m3u8'),
        token: 'tok_jy',
        port: 18080,
        adFilterConfig: M3u8AdFilterConfig.defaults,
        proxySegments: false,
      );
      expect(
        rewrittenJinying,
        contains(
          '#EXT-X-KEY:METHOD=AES-128,URI="https://hd.kuktxu.com/play/elYxMvga/enc.key",IV=0x00000000000000000000000000000000',
        ),
      );
      expect(
        rewrittenJinying,
        contains(
          'https://c.baisiweiting.com:18443/hls/1000/20261121/4110544/plist0.ts',
        ),
      );

      final zy360Buf = StringBuffer()
        ..writeln('#EXTM3U')
        ..writeln('#EXT-X-VERSION:3')
        ..writeln('#EXT-X-TARGETDURATION:4')
        ..writeln('#EXT-X-PLAYLIST-TYPE:VOD')
        ..writeln('#EXT-X-MEDIA-SEQUENCE:0')
        ..writeln(
          '#EXT-X-KEY:METHOD=AES-128,URI="/20260426/BdEE3O8x/918kb/hls/key.key",IV=0x00000000000000000000000000000000',
        );
      for (var i = 0; i < 40; i++) {
        zy360Buf
          ..writeln('#EXTINF:2.0,')
          ..writeln('/20260426/BdEE3O8x/918kb/hls/main_$i.ts');
      }
      zy360Buf
        ..writeln('#EXT-X-DISCONTINUITY')
        ..writeln('#EXT-X-KEY:METHOD=NONE')
        ..writeln('#EXTINF:5.0,')
        ..writeln('/20261119/ODbur2pn/hls/ad0.ts')
        ..writeln('#EXTINF:5.0,')
        ..writeln('/20261119/ODbur2pn/hls/ad1.ts')
        ..writeln('#EXT-X-DISCONTINUITY')
        ..writeln(
          '#EXT-X-KEY:METHOD=AES-128,URI="/20260426/BdEE3O8x/918kb/hls/key.key",IV=0x00000000000000000000000000000000',
        );
      for (var i = 40; i < 60; i++) {
        zy360Buf
          ..writeln('#EXTINF:2.0,')
          ..writeln('/20260426/BdEE3O8x/918kb/hls/main_$i.ts');
      }
      zy360Buf.writeln('#EXT-X-ENDLIST');

      final rewritten360 = LocalStreamProxy.rewriteM3u8Playlist(
        zy360Buf.toString(),
        Uri.parse('https://vod1.maowushi.com/20260426/BdEE3O8x/918kb/hls/index.m3u8'),
        token: 'tok_360',
        port: 18080,
        adFilterConfig: M3u8AdFilterConfig.defaults,
        proxySegments: false,
      );
      expect(
        rewritten360,
        contains(
          '#EXT-X-KEY:METHOD=AES-128,URI="https://vod1.maowushi.com/20260426/BdEE3O8x/918kb/hls/key.key",IV=0x00000000000000000000000000000000',
        ),
      );
      expect(rewritten360, isNot(contains('ODbur2pn/hls/ad0.ts')));
      expect(rewritten360, isNot(contains('METHOD=NONE')));
      expect(
        rewritten360,
        contains('https://vod1.maowushi.com/20260426/BdEE3O8x/918kb/hls/main_59.ts'),
      );
    });
  });
}
