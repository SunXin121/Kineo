import 'dart:convert';
import 'dart:typed_data';

/// Strips `//` line comments and `/* ... */` block comments from JSON-like TVBox
/// subscriptions without corrupting string literals such as `https://...`, and
/// handles UTF-8 BOM and basic Base64-wrapped subscription payloads.
abstract final class JsonCommentStripper {
  static const int _cuTab = 0x09;
  static const int _cuLf = 0x0A;
  static const int _cuCr = 0x0D;
  static const int _cuSpace = 0x20;
  static const int _cuQuote = 0x22;
  static const int _cuHash = 0x23;
  static const int _cuPlus = 0x2B;
  static const int _cuDash = 0x2D;
  static const int _cuSlash = 0x2F;
  static const int _cuStar = 0x2A;
  static const int _cu0 = 0x30;
  static const int _cu9 = 0x39;
  static const int _cuEq = 0x3D;
  static const int _cuA = 0x41;
  static const int _cuZ = 0x5A;
  static const int _cuBackslash = 0x5C;
  static const int _cuUnderscore = 0x5F;
  static const int _cua = 0x61;
  static const int _cuz = 0x7A;
  static const int _cuBom = 0xFEFF;

  /// Strips UTF-8 BOM and all JSON comments outside of double-quoted strings
  /// using a single-pass code-unit slice scanner (zero per-character String
  /// allocations and zero allocation on clean JSON).
  static String strip(String input) {
    final len = input.length;
    if (len == 0) return '';

    final start = input.codeUnitAt(0) == _cuBom ? 1 : 0;
    if (start >= len) return '';

    // Fast path: when no comment markers exist anywhere in the payload, return
    // immediately without scanning or allocating a StringBuffer.
    if (!input.contains('//', start) &&
        !input.contains('/*', start) &&
        !input.contains('#', start)) {
      return start == 0 ? input : input.substring(start);
    }

    StringBuffer? out;
    var i = start;
    var sliceStart = start;
    var inString = false;
    var escaped = false;
    var atLineStart = true;

    while (i < len) {
      final c = input.codeUnitAt(i);

      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == _cuBackslash) {
          escaped = true;
        } else if (c == _cuQuote) {
          inString = false;
        }
        i++;
        continue;
      }

      if (c == _cuQuote) {
        inString = true;
        atLineStart = false;
        i++;
        continue;
      }

      if (c == _cuSlash && i + 1 < len) {
        final next = input.codeUnitAt(i + 1);
        if (next == _cuSlash) {
          // `//` line comment: flush clean slice before `//`, advance to EOL.
          final buf = out ??= StringBuffer();
          if (i > sliceStart) {
            buf.write(input.substring(sliceStart, i));
          }
          i += 2;
          while (i < len) {
            final lc = input.codeUnitAt(i);
            if (lc == _cuLf || lc == _cuCr) break;
            i++;
          }
          sliceStart = i;
          atLineStart = true;
          continue;
        }
        if (next == _cuStar) {
          // `/* ... */` block comment: preserve embedded `\n` line breaks.
          final buf = out ??= StringBuffer();
          if (i > sliceStart) {
            buf.write(input.substring(sliceStart, i));
          }
          i += 2;
          while (i < len) {
            final bc = input.codeUnitAt(i);
            if (bc == _cuStar &&
                i + 1 < len &&
                input.codeUnitAt(i + 1) == _cuSlash) {
              i += 2;
              break;
            }
            if (bc == _cuLf) {
              buf.writeCharCode(_cuLf);
              atLineStart = true;
            }
            i++;
          }
          sliceStart = i;
          continue;
        }
      }

      // Some TVBox configs use `#` full-line comments at the beginning of a line.
      if (c == _cuHash && atLineStart) {
        final buf = out ??= StringBuffer();
        if (i > sliceStart) {
          buf.write(input.substring(sliceStart, i));
        }
        i++;
        while (i < len) {
          final lc = input.codeUnitAt(i);
          if (lc == _cuLf || lc == _cuCr) break;
          i++;
        }
        sliceStart = i;
        atLineStart = true;
        continue;
      }

      if (c == _cuLf || c == _cuCr) {
        atLineStart = true;
      } else if (c != _cuSpace && c != _cuTab) {
        atLineStart = false;
      }
      i++;
    }

    if (out == null) {
      return start == 0 ? input : input.substring(start);
    }
    if (sliceStart < len) {
      out.write(input.substring(sliceStart, len));
    }
    return out.toString();
  }

  /// Removes BOM, optionally unwraps Base64-encoded TVBox subscription payloads
  /// (including `<prefix>**<base64>` format and raw Base64 JSON), and strips comments.
  static String decodeSubscriptionPayload(String raw) {
    if (raw.isEmpty) return '';
    var text = raw.codeUnitAt(0) == _cuBom ? raw.substring(1) : raw;
    text = text.trim();
    if (text.isEmpty) return '';

    final firstCu = text.codeUnitAt(0);
    final startsJson = firstCu == 0x7B /* { */ || firstCu == 0x5B /* [ */;

    // 1. Check TVBox `**` Base64 marker (e.g. `header**<base64>`).
    if (!startsJson) {
      final starIdx = text.indexOf('**');
      if (starIdx >= 0) {
        final afterStars = text.substring(starIdx + 2).trim();
        final strippedDecoded = _tryDecodeAndStripBase64Json(afterStars);
        if (strippedDecoded != null) {
          return strippedDecoded;
        }
      }

      // 2. Check pure Base64-wrapped JSON payload.
      if (!text.startsWith('//') && !text.startsWith('/*')) {
        final strippedDecoded = _tryDecodeAndStripBase64Json(text);
        if (strippedDecoded != null) {
          return strippedDecoded;
        }
      }
    }

    return strip(text).trim();
  }

  /// Single-pass Base64 validator + URL-safe normalizer + UTF-8 JSON decoder.
  /// Returns already comment-stripped & trimmed JSON when valid, avoiding
  /// double-stripping and regex compaction allocations.
  static String? _tryDecodeAndStripBase64Json(String candidate) {
    final len = candidate.length;
    if (len < 8) return null;

    // Allocate worst-case byte buffer (+2 for `==` padding) and normalize in 1 pass.
    final normalized = Uint8List(len + 2);
    var outLen = 0;

    for (var i = 0; i < len; i++) {
      final c = candidate.codeUnitAt(i);
      if (c <= _cuSpace) {
        if (c == _cuSpace || c == _cuLf || c == _cuCr || c == _cuTab) {
          continue;
        }
        return null;
      }
      if ((c >= _cuA && c <= _cuZ) ||
          (c >= _cua && c <= _cuz) ||
          (c >= _cu0 && c <= _cu9) ||
          c == _cuPlus ||
          c == _cuSlash ||
          c == _cuEq) {
        normalized[outLen++] = c;
      } else if (c == _cuDash) {
        normalized[outLen++] = _cuPlus;
      } else if (c == _cuUnderscore) {
        normalized[outLen++] = _cuSlash;
      } else {
        return null;
      }
    }

    if (outLen < 8) return null;
    final rem = outLen % 4;
    if (rem == 1) return null;
    if (rem == 2) {
      normalized[outLen++] = _cuEq;
      normalized[outLen++] = _cuEq;
    } else if (rem == 3) {
      normalized[outLen++] = _cuEq;
    }

    try {
      final b64Str = latin1.decode(Uint8List.sublistView(normalized, 0, outLen));
      final bytes = base64Decode(b64Str);
      final decoded = utf8.decode(bytes, allowMalformed: false);
      final stripped = strip(decoded).trim();
      if (stripped.startsWith('{') || stripped.startsWith('[')) {
        return stripped;
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
