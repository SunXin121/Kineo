import 'dart:convert';

/// Strips `//` line comments and `/* ... */` block comments from JSON-like TVBox
/// subscriptions without corrupting string literals such as `https://...`, and
/// handles UTF-8 BOM and basic Base64-wrapped subscription payloads.
abstract final class JsonCommentStripper {
  static final RegExp _base64Candidate = RegExp(r'^[A-Za-z0-9+/=_\-\s]+$');

  /// Strips UTF-8 BOM and all JSON comments outside of double-quoted strings.
  static String strip(String input) {
    var src = input;
    if (src.startsWith('\uFEFF')) {
      src = src.substring(1);
    }

    final out = StringBuffer();
    final len = src.length;
    var inString = false;
    var escaped = false;
    var inLineComment = false;
    var inBlockComment = false;

    for (var i = 0; i < len; i++) {
      final ch = src[i];
      final next = i + 1 < len ? src[i + 1] : '';

      if (inLineComment) {
        if (ch == '\n' || ch == '\r') {
          inLineComment = false;
          out.write(ch);
        }
        continue;
      }

      if (inBlockComment) {
        if (ch == '*' && next == '/') {
          inBlockComment = false;
          i++; // skip '/'
        } else if (ch == '\n') {
          out.write('\n');
        }
        continue;
      }

      if (inString) {
        out.write(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }

      // Outside string and comments:
      if (ch == '"') {
        inString = true;
        out.write(ch);
        continue;
      }

      if (ch == '/' && next == '/') {
        inLineComment = true;
        i++; // skip second '/'
        continue;
      }

      if (ch == '/' && next == '*') {
        inBlockComment = true;
        i++; // skip '*'
        continue;
      }

      // Some TVBox configs use `#` full-line comments at the beginning of a line.
      if (ch == '#') {
        final prevNonSpace = _isStartOfLine(src, i);
        if (prevNonSpace) {
          inLineComment = true;
          continue;
        }
      }

      out.write(ch);
    }

    return out.toString();
  }

  /// Removes BOM, optionally unwraps Base64-encoded TVBox subscription payloads
  /// (including `<prefix>**<base64>` format and raw Base64 JSON), and strips comments.
  static String decodeSubscriptionPayload(String raw) {
    var text = raw;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = text.trim();
    if (text.isEmpty) return '';

    // 1. Check TVBox `**` Base64 marker (e.g. `header**<base64>`).
    final starIdx = text.indexOf('**');
    if (starIdx >= 0 && !text.startsWith('{') && !text.startsWith('[')) {
      final afterStars = text.substring(starIdx + 2).trim();
      final decoded = _tryDecodeBase64Json(afterStars);
      if (decoded != null) {
        return strip(decoded).trim();
      }
    }

    // 2. Check pure Base64-wrapped JSON payload.
    if (!text.startsWith('{') &&
        !text.startsWith('[') &&
        !text.startsWith('//') &&
        !text.startsWith('/*')) {
      final decoded = _tryDecodeBase64Json(text);
      if (decoded != null) {
        return strip(decoded).trim();
      }
    }

    return strip(text).trim();
  }

  static bool _isStartOfLine(String src, int index) {
    var j = index - 1;
    while (j >= 0) {
      final c = src[j];
      if (c == '\n' || c == '\r') return true;
      if (c != ' ' && c != '\t') return false;
      j--;
    }
    return true;
  }

  static String? _tryDecodeBase64Json(String candidate) {
    final compact = candidate.replaceAll(RegExp(r'\s+'), '');
    if (compact.length < 8 || !_base64Candidate.hasMatch(compact)) {
      return null;
    }
    try {
      var normalized = compact.replaceAll('-', '+').replaceAll('_', '/');
      final rem = normalized.length % 4;
      if (rem == 2) {
        normalized += '==';
      } else if (rem == 3) {
        normalized += '=';
      } else if (rem == 1) {
        return null;
      }
      final bytes = base64Decode(normalized);
      var decoded = utf8.decode(bytes, allowMalformed: false);
      if (decoded.startsWith('\uFEFF')) {
        decoded = decoded.substring(1);
      }
      final stripped = strip(decoded).trim();
      if (stripped.startsWith('{') || stripped.startsWith('[')) {
        return decoded;
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
