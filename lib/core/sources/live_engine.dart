import 'dart:convert';

import '../models/live_models.dart';
import '../utils/http_client.dart';

/// Live TV playlist engine supporting both `#EXTM3U` and TVBox `#genre#` `.txt`
/// formats, automatically grouping channels and merging duplicate channel names
/// into multi-line failover `urls`.
class LiveEngine {
  LiveEngine({HttpClient? httpClient}) : _http = httpClient ?? HttpClient();

  static final RegExp _extinfAttrRegex = RegExp(r'([\w-]+)="([^"]*)"');
  static final RegExp _genreMarkerRegex = RegExp(r',\s*#genre#\s*$', caseSensitive: false);

  final HttpClient _http;

  Future<List<LiveGroup>> fetchFromUrl(String url) async {
    final text = await _http.getText(url.trim());
    return parse(text);
  }

  /// Auto-detects `#EXTM3U` vs `#genre#` `.txt` format and parses into grouped
  /// channels with aggregated backup stream URLs.
  List<LiveGroup> parse(String rawContent) {
    var text = rawContent;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [];

    if (trimmed.startsWith('#EXTM3U') || trimmed.contains('#EXTINF:')) {
      return parseM3u(trimmed);
    }
    return parseGenreTxt(trimmed);
  }

  List<LiveGroup> parseM3u(String content) {
    final groups = <String, _GroupBuilder>{};
    final lines = const LineSplitter().convert(content);

    String? pendingName;
    String pendingGroup = '默认分组';
    String pendingLogo = '';
    String pendingEpgId = '';
    var pendingHeaders = <String, String>{};

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXTM3U')) continue;

      if (line.startsWith('#EXTINF:')) {
        final commaIdx = line.lastIndexOf(',');
        final metaPart = commaIdx >= 0 ? line.substring(8, commaIdx) : line.substring(8);
        final displayName = commaIdx >= 0 ? line.substring(commaIdx + 1).trim() : '';

        final attrs = <String, String>{};
        for (final m in _extinfAttrRegex.allMatches(metaPart)) {
          attrs[(m.group(1) ?? '').toLowerCase()] = (m.group(2) ?? '').trim();
        }

        pendingName = displayName.isNotEmpty
            ? displayName
            : (attrs['tvg-name'] ?? '未知频道');
        pendingGroup = (attrs['group-title'] ?? '').isNotEmpty
            ? attrs['group-title']!
            : '默认分组';
        pendingLogo = attrs['tvg-logo'] ?? '';
        pendingEpgId = attrs['tvg-id'] ?? '';
        pendingHeaders = <String, String>{};
        continue;
      }

      if (line.startsWith('#EXTVLCOPT:')) {
        final opt = line.substring('#EXTVLCOPT:'.length).trim();
        final eq = opt.indexOf('=');
        if (eq > 0) {
          final k = opt.substring(0, eq).trim().toLowerCase();
          final v = opt.substring(eq + 1).trim();
          if (k == 'http-user-agent') {
            pendingHeaders['User-Agent'] = v;
          } else if (k == 'http-referrer') {
            pendingHeaders['Referer'] = v;
          }
        }
        continue;
      }

      if (line.startsWith('#EXTHTTP:')) {
        try {
          final parsed = jsonDecode(line.substring('#EXTHTTP:'.length).trim());
          if (parsed is Map) {
            parsed.forEach((k, v) {
              pendingHeaders[k.toString()] = (v ?? '').toString();
            });
          }
        } catch (_) {
          // Ignore malformed EXTHTTP.
        }
        continue;
      }

      if (line.startsWith('#')) continue;

      // Stream URL line.
      final streamUrl = _cleanStreamUrl(line);
      if (streamUrl.isEmpty) continue;
      final channelName = (pendingName ?? '').trim().isNotEmpty
          ? pendingName!.trim()
          : streamUrl;

      final groupBuilder = groups.putIfAbsent(
        pendingGroup,
        () => _GroupBuilder(pendingGroup),
      );
      groupBuilder.addChannel(
        name: channelName,
        url: streamUrl,
        logoUrl: pendingLogo,
        epgId: pendingEpgId,
        headers: Map<String, String>.from(pendingHeaders),
      );

      pendingName = null;
      pendingLogo = '';
      pendingEpgId = '';
      pendingHeaders = <String, String>{};
    }

    return groups.values.map((b) => b.build()).toList();
  }

  List<LiveGroup> parseGenreTxt(String content) {
    final groups = <String, _GroupBuilder>{};
    final lines = const LineSplitter().convert(content);
    var currentGroup = '默认分组';

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) {
        continue;
      }

      if (_genreMarkerRegex.hasMatch(line)) {
        final name = line.replaceFirst(_genreMarkerRegex, '').trim();
        if (name.isNotEmpty) {
          currentGroup = name;
          groups.putIfAbsent(currentGroup, () => _GroupBuilder(currentGroup));
        }
        continue;
      }

      final commaIdx = line.indexOf(',');
      if (commaIdx <= 0) continue;

      final channelName = line.substring(0, commaIdx).trim();
      final urlPart = line.substring(commaIdx + 1).trim();
      if (channelName.isEmpty || urlPart.isEmpty) continue;

      final groupBuilder = groups.putIfAbsent(
        currentGroup,
        () => _GroupBuilder(currentGroup),
      );

      // TVBox txt supports multiple backup URLs separated by `#` on the same line.
      for (final candidate in urlPart.split('#')) {
        final cleaned = _cleanStreamUrl(candidate);
        if (cleaned.isNotEmpty) {
          groupBuilder.addChannel(name: channelName, url: cleaned);
        }
      }
    }

    return groups.values
        .map((b) => b.build())
        .where((g) => g.channels.isNotEmpty)
        .toList();
  }

  static String _cleanStreamUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    // Strip optional TVBox `$label` display suffix on stream URLs.
    final dollarIdx = s.indexOf(r'$');
    if (dollarIdx > 0) {
      s = s.substring(0, dollarIdx).trim();
    }
    return s;
  }
}

class _GroupBuilder {
  _GroupBuilder(this.name);

  final String name;
  final Map<String, _ChannelBuilder> _channels = {};

  void addChannel({
    required String name,
    required String url,
    String logoUrl = '',
    String epgId = '',
    Map<String, String> headers = const {},
  }) {
    final builder = _channels.putIfAbsent(
      name,
      () => _ChannelBuilder(name: name, groupName: this.name),
    );
    builder.addUrl(url);
    if (builder.logoUrl.isEmpty && logoUrl.isNotEmpty) {
      builder.logoUrl = logoUrl;
    }
    if (builder.epgId.isEmpty && epgId.isNotEmpty) {
      builder.epgId = epgId;
    }
    if (builder.headers.isEmpty && headers.isNotEmpty) {
      builder.headers.addAll(headers);
    }
  }

  LiveGroup build() {
    return LiveGroup(
      name: name,
      channels: _channels.values.map((c) => c.build()).toList(),
    );
  }
}

class _ChannelBuilder {
  _ChannelBuilder({required this.name, required this.groupName});

  final String name;
  final String groupName;
  final List<String> urls = [];
  String logoUrl = '';
  String epgId = '';
  final Map<String, String> headers = {};

  void addUrl(String url) {
    if (url.isNotEmpty && !urls.contains(url)) {
      urls.add(url);
    }
  }

  LiveChannel build() {
    return LiveChannel(
      name: name,
      urls: List<String>.unmodifiable(urls),
      logoUrl: logoUrl,
      groupName: groupName,
      epgId: epgId,
      headers: Map<String, String>.unmodifiable(headers),
    );
  }
}
