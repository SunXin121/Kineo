import 'dart:convert';
import 'dart:typed_data';

import 'package:brotli_fast/brotli_fast.dart';
import 'package:crypto/crypto.dart' as crypto;

/// Pure-Dart cryptographic, decompression, protobuf wire-parsing, and encoding
/// primitives shared by all built-in Danmaku sources (zero FFI dependencies).
abstract final class DanmakuCodec {
  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _htmlEntityRe = RegExp(
    r'&(?:#(\d+)|#x([0-9a-fA-F]+)|([a-zA-Z]+));',
  );
  static final RegExp _year4Re = RegExp(r'((?:19|20)\d{2})');

  static const String _hexDigits = '0123456789abcdef';

  static const Map<String, String> _namedHtmlEntities = {
    'lt': '<',
    'gt': '>',
    'amp': '&',
    'quot': '"',
    'apos': "'",
    'nbsp': ' ',
  };

  // ---------------------------------------------------------------------------
  // Hashing & MAC (MD5, SHA-256, HMAC-SHA256, SM3, djb2)
  // ---------------------------------------------------------------------------

  static String md5Hex(String input) =>
      crypto.md5.convert(utf8.encode(input)).toString();

  static String md5BytesHex(List<int> bytes) =>
      crypto.md5.convert(bytes).toString();

  static Uint8List sha256Bytes(List<int> bytes) =>
      Uint8List.fromList(crypto.sha256.convert(bytes).bytes);

  static String hmacSha256Base64(String key, String message) {
    final hmac = crypto.Hmac(crypto.sha256, utf8.encode(key));
    final digest = hmac.convert(utf8.encode(message));
    return base64Encode(digest.bytes);
  }

  /// Stable numeric anime/episode ID hash (djb2, >= 10000, <= 9999999).
  static int stableNumericId(String sid) {
    var hash = 5381;
    for (var i = 0; i < sid.length; i++) {
      hash = ((hash * 33) ^ sid.codeUnitAt(i)) & 0xFFFFFFFF;
    }
    hash = hash % 9999999;
    return hash < 10000 ? hash + 10000 : hash;
  }

  /// Stable positive 31-bit FNV-1a hash for episode IDs so episodes across
  /// different sources/animes never collide.
  static int stableEpisodeId(String seed) {
    var hash = 0x811c9dc5;
    final bytes = utf8.encode(seed);
    for (var i = 0; i < bytes.length; i++) {
      hash ^= bytes[i];
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    if (hash < 100000) hash += 100000;
    return hash;
  }

  /// Pure-Dart SM3 digest (GB/T 32905-2016) used for ByteDance Argus signing.
  static Uint8List sm3Bytes(List<int> input) {
    final bytes = input is Uint8List ? input : Uint8List.fromList(input);
    final paddedLen = ((bytes.length + 9 + 63) ~/ 64) * 64;
    final padded = Uint8List(paddedLen);
    padded.setRange(0, bytes.length, bytes);
    padded[bytes.length] = 0x80;

    final bitLen = bytes.length * 8;
    for (var i = 0; i < 8; i++) {
      padded[paddedLen - 1 - i] = (bitLen >> (i * 8)) & 0xFF;
    }

    int rotl(int v, int n) {
      final s = n & 31;
      final u = v & 0xFFFFFFFF;
      if (s == 0) return u;
      return ((u << s) | (u >>> (32 - s))) & 0xFFFFFFFF;
    }

    int p0(int x) => (x ^ rotl(x, 9) ^ rotl(x, 17)) & 0xFFFFFFFF;
    int p1(int x) => (x ^ rotl(x, 15) ^ rotl(x, 23)) & 0xFFFFFFFF;

    final state = Uint32List.fromList(const [
      0x7380166f,
      0x4914b2b9,
      0x172442d7,
      0xda8a0600,
      0xa96f30bc,
      0x163138aa,
      0xe38dee4d,
      0xb0fb0e4e,
    ]);

    final w = Uint32List(68);
    final wPrime = Uint32List(64);

    for (var offset = 0; offset < padded.length; offset += 64) {
      for (var i = 0; i < 16; i++) {
        final p = offset + i * 4;
        w[i] = ((padded[p] << 24) |
                (padded[p + 1] << 16) |
                (padded[p + 2] << 8) |
                padded[p + 3]) &
            0xFFFFFFFF;
      }
      for (var i = 16; i < 68; i++) {
        w[i] = (p1(w[i - 16] ^ w[i - 9] ^ rotl(w[i - 3], 15)) ^
                rotl(w[i - 13], 7) ^
                w[i - 6]) &
            0xFFFFFFFF;
      }
      for (var i = 0; i < 64; i++) {
        wPrime[i] = (w[i] ^ w[i + 4]) & 0xFFFFFFFF;
      }

      var a = state[0];
      var b = state[1];
      var c = state[2];
      var d = state[3];
      var e = state[4];
      var f = state[5];
      var g = state[6];
      var h = state[7];

      for (var i = 0; i < 64; i++) {
        final tj = i < 16 ? 0x79cc4519 : 0x7a879d8a;
        final ss1 = rotl((rotl(a, 12) + e + rotl(tj, i)) & 0xFFFFFFFF, 7);
        final ss2 = (ss1 ^ rotl(a, 12)) & 0xFFFFFFFF;
        final ff = i < 16 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c));
        final gg = i < 16 ? (e ^ f ^ g) : ((e & f) | ((~e & 0xFFFFFFFF) & g));
        final tt1 = (ff + d + ss2 + wPrime[i]) & 0xFFFFFFFF;
        final tt2 = (gg + h + ss1 + w[i]) & 0xFFFFFFFF;
        d = c;
        c = rotl(b, 9);
        b = a;
        a = tt1;
        h = g;
        g = rotl(f, 19);
        f = e;
        e = p0(tt2);
      }

      state[0] = (state[0] ^ a) & 0xFFFFFFFF;
      state[1] = (state[1] ^ b) & 0xFFFFFFFF;
      state[2] = (state[2] ^ c) & 0xFFFFFFFF;
      state[3] = (state[3] ^ d) & 0xFFFFFFFF;
      state[4] = (state[4] ^ e) & 0xFFFFFFFF;
      state[5] = (state[5] ^ f) & 0xFFFFFFFF;
      state[6] = (state[6] ^ g) & 0xFFFFFFFF;
      state[7] = (state[7] ^ h) & 0xFFFFFFFF;
    }

    final output = Uint8List(32);
    for (var i = 0; i < 8; i++) {
      output[i * 4] = (state[i] >>> 24) & 0xFF;
      output[i * 4 + 1] = (state[i] >>> 16) & 0xFF;
      output[i * 4 + 2] = (state[i] >>> 8) & 0xFF;
      output[i * 4 + 3] = state[i] & 0xFF;
    }
    return output;
  }

  // ---------------------------------------------------------------------------
  // Hex & Padding
  // ---------------------------------------------------------------------------

  @pragma('vm:prefer-inline')
  static int _hexNibble(int cu) {
    if (cu >= 0x30 && cu <= 0x39) return cu - 0x30;
    if (cu >= 0x61 && cu <= 0x66) return cu - 0x61 + 10;
    if (cu >= 0x41 && cu <= 0x46) return cu - 0x41 + 10;
    return -1;
  }

  static Uint8List hexToBytes(String hex) {
    final len = hex.length;
    var nibbles = 0;
    for (var i = 0; i < len; i++) {
      final cu = hex.codeUnitAt(i);
      if (cu <= 0x20) continue;
      if (_hexNibble(cu) < 0) {
        throw const FormatException('Invalid hex digit');
      }
      nibbles++;
    }
    if (nibbles.isOdd) {
      throw const FormatException('Hex string must have even length');
    }
    final out = Uint8List(nibbles >> 1);
    var outIdx = 0;
    var hi = -1;
    for (var i = 0; i < len; i++) {
      final cu = hex.codeUnitAt(i);
      if (cu <= 0x20) continue;
      final nib = _hexNibble(cu);
      if (hi < 0) {
        hi = nib;
      } else {
        out[outIdx++] = (hi << 4) | nib;
        hi = -1;
      }
    }
    return out;
  }

  static String bytesToHex(List<int> bytes) {
    final n = bytes.length;
    if (n == 0) return '';
    final codes = Uint8List(n * 2);
    for (var i = 0; i < n; i++) {
      final b = bytes[i] & 0xFF;
      codes[i * 2] = _hexDigits.codeUnitAt(b >>> 4);
      codes[i * 2 + 1] = _hexDigits.codeUnitAt(b & 0x0F);
    }
    return String.fromCharCodes(codes);
  }

  static Uint8List pkcs7Pad(List<int> input, {int blockSize = 16}) {
    final padLen = blockSize - (input.length % blockSize);
    final out = Uint8List(input.length + padLen);
    out.setRange(0, input.length, input);
    out.fillRange(input.length, out.length, padLen);
    return out;
  }

  static Uint8List pkcs7Unpad(Uint8List data) {
    if (data.isEmpty) return data;
    final padLen = data[data.length - 1];
    if (padLen < 1 || padLen > 16 || padLen > data.length) {
      throw const FormatException('Invalid PKCS#7 padding');
    }
    for (var i = data.length - padLen; i < data.length; i++) {
      if (data[i] != padLen) {
        throw const FormatException('Invalid PKCS#7 padding');
      }
    }
    return Uint8List.sublistView(data, 0, data.length - padLen);
  }

  // ---------------------------------------------------------------------------
  // Pure-Dart Table-Accelerated AES-128 / AES-192 / AES-256 (ECB & CBC)
  // ---------------------------------------------------------------------------

  static const List<int> _sbox = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b,
    0xfe, 0xd7, 0xab, 0x76, 0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0,
    0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0, 0xb7, 0xfd, 0x93, 0x26,
    0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2,
    0xeb, 0x27, 0xb2, 0x75, 0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0,
    0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84, 0x53, 0xd1, 0x00, 0xed,
    0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f,
    0x50, 0x3c, 0x9f, 0xa8, 0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5,
    0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2, 0xcd, 0x0c, 0x13, 0xec,
    0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14,
    0xde, 0x5e, 0x0b, 0xdb, 0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c,
    0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79, 0xe7, 0xc8, 0x37, 0x6d,
    0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f,
    0x4b, 0xbd, 0x8b, 0x8a, 0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e,
    0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e, 0xe1, 0xf8, 0x98, 0x11,
    0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f,
    0xb0, 0x54, 0xbb, 0x16,
  ];

  static final Uint8List _sboxBytes = Uint8List.fromList(_sbox);

  static final Uint8List _invSboxBytes = () {
    final inv = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      inv[_sbox[i]] = i;
    }
    return inv;
  }();

  static int _gfMulCompute(int a, int b) {
    var p = 0;
    var aa = a & 0xFF;
    var bb = b & 0xFF;
    for (var i = 0; i < 8; i++) {
      if ((bb & 1) != 0) p ^= aa;
      final hi = (aa & 0x80) != 0;
      aa = (aa << 1) & 0xFF;
      if (hi) aa ^= 0x1b;
      bb >>= 1;
    }
    return p;
  }

  static Uint8List _buildGfTable(int factor) {
    final t = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      t[i] = _gfMulCompute(i, factor);
    }
    return t;
  }

  static final Uint8List _gf2 = _buildGfTable(0x02);
  static final Uint8List _gf3 = _buildGfTable(0x03);
  static final Uint8List _gf9 = _buildGfTable(0x09);
  static final Uint8List _gf11 = _buildGfTable(0x0b);
  static final Uint8List _gf13 = _buildGfTable(0x0d);
  static final Uint8List _gf14 = _buildGfTable(0x0e);

  static const List<int> _rcon = [
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36,
  ];

  /// Expands AES key into a flat `Uint8List` of `(nr + 1) * 16` round-key bytes.
  static Uint8List _expandAesKeyFlat(Uint8List key) {
    final keyLen = key.length;
    if (keyLen != 16 && keyLen != 24 && keyLen != 32) {
      throw ArgumentError('AES key must be 16, 24, or 32 bytes');
    }
    final nk = keyLen >> 2;
    final nr = nk + 6;
    final totalWords = 4 * (nr + 1);
    final w = Uint8List(totalWords * 4);
    w.setRange(0, keyLen, key);
    final sbox = _sboxBytes;

    var t0 = 0, t1 = 0, t2 = 0, t3 = 0;
    for (var i = nk; i < totalWords; i++) {
      final prevOff = (i - 1) * 4;
      t0 = w[prevOff];
      t1 = w[prevOff + 1];
      t2 = w[prevOff + 2];
      t3 = w[prevOff + 3];
      if (i % nk == 0) {
        final rot = t0;
        t0 = sbox[t1] ^ _rcon[i ~/ nk];
        t1 = sbox[t2];
        t2 = sbox[t3];
        t3 = sbox[rot];
      } else if (nk > 6 && i % nk == 4) {
        t0 = sbox[t0];
        t1 = sbox[t1];
        t2 = sbox[t2];
        t3 = sbox[t3];
      }
      final nkOff = (i - nk) * 4;
      final outOff = i * 4;
      w[outOff] = w[nkOff] ^ t0;
      w[outOff + 1] = w[nkOff + 1] ^ t1;
      w[outOff + 2] = w[nkOff + 2] ^ t2;
      w[outOff + 3] = w[nkOff + 3] ^ t3;
    }
    return w;
  }

  static void _aesEncryptBlockInto(
    Uint8List src,
    int srcOff,
    Uint8List dst,
    int dstOff,
    Uint8List rk,
    int nr,
    Uint8List state,
    Uint8List tmp,
  ) {
    final sbox = _sboxBytes;
    final gf2 = _gf2;
    final gf3 = _gf3;

    for (var i = 0; i < 16; i++) {
      state[i] = src[srcOff + i] ^ rk[i];
    }

    for (var round = 1; round < nr; round++) {
      // SubBytes + ShiftRows combined
      tmp[0] = sbox[state[0]];
      tmp[1] = sbox[state[5]];
      tmp[2] = sbox[state[10]];
      tmp[3] = sbox[state[15]];
      tmp[4] = sbox[state[4]];
      tmp[5] = sbox[state[9]];
      tmp[6] = sbox[state[14]];
      tmp[7] = sbox[state[3]];
      tmp[8] = sbox[state[8]];
      tmp[9] = sbox[state[13]];
      tmp[10] = sbox[state[2]];
      tmp[11] = sbox[state[7]];
      tmp[12] = sbox[state[12]];
      tmp[13] = sbox[state[1]];
      tmp[14] = sbox[state[6]];
      tmp[15] = sbox[state[11]];

      final rkBase = round * 16;
      for (var c = 0; c < 16; c += 4) {
        final a = tmp[c];
        final b = tmp[c + 1];
        final d = tmp[c + 2];
        final e = tmp[c + 3];
        state[c] = gf2[a] ^ gf3[b] ^ d ^ e ^ rk[rkBase + c];
        state[c + 1] = a ^ gf2[b] ^ gf3[d] ^ e ^ rk[rkBase + c + 1];
        state[c + 2] = a ^ b ^ gf2[d] ^ gf3[e] ^ rk[rkBase + c + 2];
        state[c + 3] = gf3[a] ^ b ^ d ^ gf2[e] ^ rk[rkBase + c + 3];
      }
    }

    final rkEnd = nr * 16;
    dst[dstOff] = sbox[state[0]] ^ rk[rkEnd];
    dst[dstOff + 1] = sbox[state[5]] ^ rk[rkEnd + 1];
    dst[dstOff + 2] = sbox[state[10]] ^ rk[rkEnd + 2];
    dst[dstOff + 3] = sbox[state[15]] ^ rk[rkEnd + 3];
    dst[dstOff + 4] = sbox[state[4]] ^ rk[rkEnd + 4];
    dst[dstOff + 5] = sbox[state[9]] ^ rk[rkEnd + 5];
    dst[dstOff + 6] = sbox[state[14]] ^ rk[rkEnd + 6];
    dst[dstOff + 7] = sbox[state[3]] ^ rk[rkEnd + 7];
    dst[dstOff + 8] = sbox[state[8]] ^ rk[rkEnd + 8];
    dst[dstOff + 9] = sbox[state[13]] ^ rk[rkEnd + 9];
    dst[dstOff + 10] = sbox[state[2]] ^ rk[rkEnd + 10];
    dst[dstOff + 11] = sbox[state[7]] ^ rk[rkEnd + 11];
    dst[dstOff + 12] = sbox[state[12]] ^ rk[rkEnd + 12];
    dst[dstOff + 13] = sbox[state[1]] ^ rk[rkEnd + 13];
    dst[dstOff + 14] = sbox[state[6]] ^ rk[rkEnd + 14];
    dst[dstOff + 15] = sbox[state[11]] ^ rk[rkEnd + 15];
  }

  static void _aesDecryptBlockInto(
    Uint8List src,
    int srcOff,
    Uint8List dst,
    int dstOff,
    Uint8List rk,
    int nr,
    Uint8List state,
    Uint8List tmp,
  ) {
    final invSbox = _invSboxBytes;
    final gf9 = _gf9;
    final gf11 = _gf11;
    final gf13 = _gf13;
    final gf14 = _gf14;

    final rkEnd = nr * 16;
    for (var i = 0; i < 16; i++) {
      state[i] = src[srcOff + i] ^ rk[rkEnd + i];
    }

    for (var round = nr - 1; round >= 1; round--) {
      final rkBase = round * 16;
      // InvShiftRows + InvSubBytes + AddRoundKey combined
      tmp[0] = invSbox[state[0]] ^ rk[rkBase];
      tmp[1] = invSbox[state[13]] ^ rk[rkBase + 1];
      tmp[2] = invSbox[state[10]] ^ rk[rkBase + 2];
      tmp[3] = invSbox[state[7]] ^ rk[rkBase + 3];
      tmp[4] = invSbox[state[4]] ^ rk[rkBase + 4];
      tmp[5] = invSbox[state[1]] ^ rk[rkBase + 5];
      tmp[6] = invSbox[state[14]] ^ rk[rkBase + 6];
      tmp[7] = invSbox[state[11]] ^ rk[rkBase + 7];
      tmp[8] = invSbox[state[8]] ^ rk[rkBase + 8];
      tmp[9] = invSbox[state[5]] ^ rk[rkBase + 9];
      tmp[10] = invSbox[state[2]] ^ rk[rkBase + 10];
      tmp[11] = invSbox[state[15]] ^ rk[rkBase + 11];
      tmp[12] = invSbox[state[12]] ^ rk[rkBase + 12];
      tmp[13] = invSbox[state[9]] ^ rk[rkBase + 13];
      tmp[14] = invSbox[state[6]] ^ rk[rkBase + 14];
      tmp[15] = invSbox[state[3]] ^ rk[rkBase + 15];

      // InvMixColumns via GF(2^8) lookup tables
      for (var c = 0; c < 16; c += 4) {
        final s0 = tmp[c];
        final s1 = tmp[c + 1];
        final s2 = tmp[c + 2];
        final s3 = tmp[c + 3];
        state[c] = gf14[s0] ^ gf11[s1] ^ gf13[s2] ^ gf9[s3];
        state[c + 1] = gf9[s0] ^ gf14[s1] ^ gf11[s2] ^ gf13[s3];
        state[c + 2] = gf13[s0] ^ gf9[s1] ^ gf14[s2] ^ gf11[s3];
        state[c + 3] = gf11[s0] ^ gf13[s1] ^ gf9[s2] ^ gf14[s3];
      }
    }

    dst[dstOff] = invSbox[state[0]] ^ rk[0];
    dst[dstOff + 1] = invSbox[state[13]] ^ rk[1];
    dst[dstOff + 2] = invSbox[state[10]] ^ rk[2];
    dst[dstOff + 3] = invSbox[state[7]] ^ rk[3];
    dst[dstOff + 4] = invSbox[state[4]] ^ rk[4];
    dst[dstOff + 5] = invSbox[state[1]] ^ rk[5];
    dst[dstOff + 6] = invSbox[state[14]] ^ rk[6];
    dst[dstOff + 7] = invSbox[state[11]] ^ rk[7];
    dst[dstOff + 8] = invSbox[state[8]] ^ rk[8];
    dst[dstOff + 9] = invSbox[state[5]] ^ rk[9];
    dst[dstOff + 10] = invSbox[state[2]] ^ rk[10];
    dst[dstOff + 11] = invSbox[state[15]] ^ rk[11];
    dst[dstOff + 12] = invSbox[state[12]] ^ rk[12];
    dst[dstOff + 13] = invSbox[state[9]] ^ rk[13];
    dst[dstOff + 14] = invSbox[state[6]] ^ rk[14];
    dst[dstOff + 15] = invSbox[state[3]] ^ rk[15];
  }

  static Uint8List aesEcbDecrypt(Uint8List cipherBytes, Uint8List keyBytes) {
    if (cipherBytes.isEmpty || cipherBytes.length % 16 != 0) {
      throw ArgumentError('AES-ECB ciphertext must be a multiple of 16 bytes');
    }
    final rk = _expandAesKeyFlat(keyBytes);
    final nr = (rk.length >> 4) - 1;
    final out = Uint8List(cipherBytes.length);
    final state = Uint8List(16);
    final tmp = Uint8List(16);
    for (var i = 0; i < cipherBytes.length; i += 16) {
      _aesDecryptBlockInto(cipherBytes, i, out, i, rk, nr, state, tmp);
    }
    return out;
  }

  static Uint8List aesCbcEncrypt(
    Uint8List plainBytes,
    Uint8List keyBytes,
    Uint8List ivBytes, {
    bool pkcs7Padding = true,
  }) {
    if (ivBytes.length != 16) {
      throw ArgumentError('AES-CBC IV must be 16 bytes');
    }
    final padded = pkcs7Padding ? pkcs7Pad(plainBytes) : plainBytes;
    if (padded.length % 16 != 0) {
      throw ArgumentError(
        'Unpadded AES-CBC plaintext must be a multiple of 16 bytes',
      );
    }
    final rk = _expandAesKeyFlat(keyBytes);
    final nr = (rk.length >> 4) - 1;
    final out = Uint8List(padded.length);
    final xored = Uint8List(16);
    final state = Uint8List(16);
    final tmp = Uint8List(16);

    Uint8List prevBuf = ivBytes;
    var prevOff = 0;
    for (var offset = 0; offset < padded.length; offset += 16) {
      for (var i = 0; i < 16; i++) {
        xored[i] = padded[offset + i] ^ prevBuf[prevOff + i];
      }
      _aesEncryptBlockInto(xored, 0, out, offset, rk, nr, state, tmp);
      prevBuf = out;
      prevOff = offset;
    }
    return out;
  }

  static Uint8List aesCbcDecryptNoUnpad(
    Uint8List cipherBytes,
    Uint8List keyBytes,
    Uint8List ivBytes,
  ) {
    if (ivBytes.length != 16 || cipherBytes.length % 16 != 0) {
      throw ArgumentError('Invalid AES-CBC input');
    }
    final rk = _expandAesKeyFlat(keyBytes);
    final nr = (rk.length >> 4) - 1;
    final out = Uint8List(cipherBytes.length);
    final state = Uint8List(16);
    final tmp = Uint8List(16);

    Uint8List prevBuf = ivBytes;
    var prevOff = 0;
    for (var offset = 0; offset < cipherBytes.length; offset += 16) {
      _aesDecryptBlockInto(cipherBytes, offset, out, offset, rk, nr, state, tmp);
      for (var i = 0; i < 16; i++) {
        out[offset + i] ^= prevBuf[prevOff + i];
      }
      prevBuf = cipherBytes;
      prevOff = offset;
    }
    return out;
  }

  static String? aesEcbDecryptBase64(String cipherB64, String keyStr) {
    try {
      var clean =
          cipherB64.contains(_wsRe) ? cipherB64.replaceAll(_wsRe, '') : cipherB64;
      final rem = clean.length & 3;
      if (rem == 2) {
        clean = '$clean==';
      } else if (rem == 3) {
        clean = '$clean=';
      } else if (rem == 1) {
        return null;
      }
      final cipherBytes = base64Decode(clean);
      final keyBytes = Uint8List.fromList(utf8.encode(keyStr));
      final decrypted = aesEcbDecrypt(cipherBytes, keyBytes);
      final unpadded = pkcs7Unpad(decrypted);
      return utf8.decode(unpadded, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  /// Renren response auto-decoder (JSON or AES-128-ECB Base64).
  static dynamic renrenAutoDecode(dynamic anything) {
    final text =
        anything is String ? anything.trim() : jsonEncode(anything ?? '');
    if (text.isEmpty) return text;
    final firstCu = text.codeUnitAt(0);
    if (firstCu == 0x7B /* { */ || firstCu == 0x5B /* [ */) {
      try {
        return jsonDecode(text);
      } catch (_) {}
    }

    const aesKey = '3b744389882a4067';
    final dec = aesEcbDecryptBase64(text, aesKey);
    if (dec != null) {
      try {
        return jsonDecode(dec);
      } catch (_) {
        return dec;
      }
    }
    try {
      return jsonDecode(text);
    } catch (_) {
      return text;
    }
  }

  // ---------------------------------------------------------------------------
  // Brotli Decompression (Pure Dart)
  // ---------------------------------------------------------------------------

  static Uint8List decompressBrotli(Uint8List bytes) {
    return brotliDecode(bytes);
  }

  // ---------------------------------------------------------------------------
  // Protobuf Wire-Format Decoders (Bilibili seg.so & iQIYI bullet .br)
  // ---------------------------------------------------------------------------

  /// Unboxed 64-bit integer varint reader (zero `BigInt` heap allocations).
  @pragma('vm:prefer-inline')
  static ({int value, int nextOffset}) readVarint(Uint8List bytes, int offset) {
    final len = bytes.length;
    if (offset >= len) {
      throw const FormatException('Truncated protobuf varint');
    }
    final b0 = bytes[offset];
    if (b0 < 0x80) {
      return (value: b0, nextOffset: offset + 1);
    }
    var result = b0 & 0x7f;
    var shift = 7;
    var pos = offset + 1;
    while (pos < len) {
      final b = bytes[pos++];
      if (shift < 63) {
        result |= (b & 0x7f) << shift;
      } else if (shift == 63) {
        result |= (b & 0x01) << 63;
      }
      if (b < 0x80) {
        return (value: result, nextOffset: pos);
      }
      shift += 7;
      if (shift > 70) {
        throw const FormatException('Protobuf varint overflow');
      }
    }
    throw const FormatException('Truncated protobuf varint');
  }

  static int skipProtoField(Uint8List bytes, int offset, int wireType) {
    switch (wireType) {
      case 0:
        return readVarint(bytes, offset).nextOffset;
      case 1:
        return offset + 8;
      case 2:
        final len = readVarint(bytes, offset);
        return len.nextOffset + len.value;
      case 5:
        return offset + 4;
      default:
        return -1;
    }
  }

  /// Parses Bilibili `DmSegMobileReply` protobuf payload (`dm/web/seg.so`).
  static List<Map<String, dynamic>> parseBilibiliDmSeg(Uint8List bytes) {
    final elems = <Map<String, dynamic>>[];
    var offset = 0;
    final totalLen = bytes.length;
    while (offset < totalLen) {
      final keyRes = readVarint(bytes, offset);
      final fieldNumber = keyRes.value >>> 3;
      final wireType = keyRes.value & 0x07;
      offset = keyRes.nextOffset;

      if (fieldNumber != 1 || wireType != 2) {
        final next = skipProtoField(bytes, offset, wireType);
        if (next <= offset || next > totalLen) break;
        offset = next;
        continue;
      }

      final lenRes = readVarint(bytes, offset);
      final start = lenRes.nextOffset;
      final end = start + lenRes.value;
      if (end > totalLen) break;
      offset = end;

      var inner = start;
      int? id;
      int? progress;
      int? mode;
      int? fontsize;
      int? color;
      int? ctime;
      int? weight;
      int? pool;
      int? likeNum;
      String? midHash;
      String? content;
      String? idStr;

      while (inner < end) {
        final tagRes = readVarint(bytes, inner);
        final fn = tagRes.value >>> 3;
        final wt = tagRes.value & 0x07;
        inner = tagRes.nextOffset;

        if (wt == 0) {
          final vRes = readVarint(bytes, inner);
          inner = vRes.nextOffset;
          switch (fn) {
            case 1:
              id = vRes.value;
            case 2:
              progress = vRes.value;
            case 3:
              mode = vRes.value;
            case 4:
              fontsize = vRes.value;
            case 5:
              color = vRes.value;
            case 8:
              ctime = vRes.value;
            case 9:
              weight = vRes.value;
            case 11:
              pool = vRes.value;
            case 15:
              likeNum = vRes.value;
          }
        } else if (wt == 2) {
          final lRes = readVarint(bytes, inner);
          final s = lRes.nextOffset;
          final e = s + lRes.value;
          if (e > end) break;
          inner = e;
          switch (fn) {
            case 6:
              midHash = utf8.decode(
                Uint8List.sublistView(bytes, s, e),
                allowMalformed: true,
              );
            case 7:
              content = utf8.decode(
                Uint8List.sublistView(bytes, s, e),
                allowMalformed: true,
              );
            case 12:
              idStr = utf8.decode(
                Uint8List.sublistView(bytes, s, e),
                allowMalformed: true,
              );
          }
        } else {
          final next = skipProtoField(bytes, inner, wt);
          if (next <= inner || next > end) break;
          inner = next;
        }
      }

      if (content != null && content.trim().isNotEmpty) {
        elems.add(<String, dynamic>{
          'id': ?id,
          'progress': ?progress,
          'mode': ?mode,
          'fontsize': ?fontsize,
          'color': ?color,
          'midHash': ?midHash,
          'content': content,
          'ctime': ?ctime,
          'weight': ?weight,
          'pool': ?pool,
          'idStr': ?idStr,
          'like_num': ?likeNum,
        });
      }
    }
    return elems;
  }

  static List<({int number, int wireType, String value, Uint8List? bytes})>
      parseProtoFields(Uint8List bytes) {
    final fields =
        <({int number, int wireType, String value, Uint8List? bytes})>[];
    var offset = 0;
    final totalLen = bytes.length;
    while (offset < totalLen) {
      final keyRes = readVarint(bytes, offset);
      final number = keyRes.value >>> 3;
      final wireType = keyRes.value & 0x07;
      offset = keyRes.nextOffset;
      if (number == 0) break;

      if (wireType == 0) {
        final vRes = readVarint(bytes, offset);
        fields.add((
          number: number,
          wireType: wireType,
          value: vRes.value.toString(),
          bytes: null,
        ));
        offset = vRes.nextOffset;
      } else if (wireType == 1) {
        fields.add((
          number: number,
          wireType: wireType,
          value: '',
          bytes: null,
        ));
        offset += 8;
      } else if (wireType == 2) {
        final lRes = readVarint(bytes, offset);
        final start = lRes.nextOffset;
        final end = start + lRes.value;
        if (end > totalLen) break;
        final raw = Uint8List.sublistView(bytes, start, end);
        fields.add((
          number: number,
          wireType: wireType,
          value: utf8.decode(raw, allowMalformed: true),
          bytes: raw,
        ));
        offset = end;
      } else if (wireType == 5) {
        fields.add((
          number: number,
          wireType: wireType,
          value: '',
          bytes: null,
        ));
        offset += 4;
      } else {
        break;
      }
    }
    return fields;
  }

  // ---------------------------------------------------------------------------
  // Text, Color, Time & Query Helpers
  // ---------------------------------------------------------------------------

  static String decodeHtmlEntities(String input) {
    if (input.isEmpty || !input.contains('&')) return input;
    return input.replaceAllMapped(_htmlEntityRe, (m) {
      final decStr = m.group(1);
      if (decStr != null) {
        final cp = int.tryParse(decStr);
        return (cp != null && cp >= 0 && cp <= 0x10FFFF)
            ? String.fromCharCode(cp)
            : m.group(0)!;
      }
      final hexStr = m.group(2);
      if (hexStr != null) {
        final cp = int.tryParse(hexStr, radix: 16);
        return (cp != null && cp >= 0 && cp <= 0x10FFFF)
            ? String.fromCharCode(cp)
            : m.group(0)!;
      }
      final named = m.group(3);
      if (named != null) {
        return _namedHtmlEntities[named] ?? m.group(0)!;
      }
      return m.group(0)!;
    });
  }

  /// Zero-allocation hex/decimal color parser (no `RegExp` or `substring` churn).
  static int hexColorToInt(String? raw, {int fallback = 0xFFFFFF}) {
    if (raw == null || raw.isEmpty) return fallback;
    var start = 0;
    var end = raw.length;
    while (start < end && raw.codeUnitAt(start) <= 0x20) {
      start++;
    }
    while (end > start && raw.codeUnitAt(end - 1) <= 0x20) {
      end--;
    }
    if (start < end && raw.codeUnitAt(start) == 0x23 /* # */) {
      start++;
    }
    final spanLen = end - start;
    if (spanLen <= 0) return fallback;

    if (spanLen == 6 || spanLen == 8) {
      final hexStart = spanLen == 8 ? start + 2 : start;
      var validHex = true;
      for (var i = start; i < end; i++) {
        if (_hexNibble(raw.codeUnitAt(i)) < 0) {
          validHex = false;
          break;
        }
      }
      if (validHex) {
        var acc = 0;
        for (var i = hexStart; i < end; i++) {
          acc = (acc << 4) | _hexNibble(raw.codeUnitAt(i));
        }
        return acc & 0xFFFFFF;
      }
    }

    var dec = 0;
    for (var i = start; i < end; i++) {
      final d = raw.codeUnitAt(i) - 0x30;
      if (d < 0 || d > 9) return fallback;
      dec = dec * 10 + d;
      if (dec > 0xFFFFFF) return fallback;
    }
    return dec;
  }

  static double parseTimeToSeconds(dynamic time) {
    if (time == null) return 0;
    if (time is num) return time.toDouble();
    final s = time.toString().trim();
    if (s.isEmpty) return 0;
    final direct = double.tryParse(s);
    if (direct != null) return direct;
    final parts = s.split(':');
    if (parts.length == 3) {
      return (double.tryParse(parts[0].trim()) ?? 0.0) * 3600 +
          (double.tryParse(parts[1].trim()) ?? 0.0) * 60 +
          (double.tryParse(parts[2].trim()) ?? 0.0);
    }
    if (parts.length == 2) {
      return (double.tryParse(parts[0].trim()) ?? 0.0) * 60 +
          (double.tryParse(parts[1].trim()) ?? 0.0);
    }
    return 0;
  }

  static String generateValidStartDate(dynamic year) {
    final s = (year ?? '').toString().trim();
    if (s.isEmpty) return '';
    final m = _year4Re.firstMatch(s);
    if (m != null) return '${m.group(1)}-01-01T00:00:00';
    return '';
  }

  static String buildQueryString(
    Map<String, dynamic> params, {
    bool encode = true,
  }) {
    if (params.isEmpty) return '';
    final buf = StringBuffer();
    var first = true;
    params.forEach((k, v) {
      if (v == null) return;
      if (!first) buf.writeCharCode(0x26 /* & */);
      first = false;
      final val = v.toString();
      if (encode) {
        buf
          ..write(Uri.encodeQueryComponent(k))
          ..writeCharCode(0x3D /* = */)
          ..write(Uri.encodeQueryComponent(val));
      } else {
        buf
          ..write(k)
          ..writeCharCode(0x3D /* = */)
          ..write(val);
      }
    });
    return buf.toString();
  }

  static String sortedQueryString(Map<String, dynamic> params) {
    if (params.isEmpty) return '';
    final keys = params.keys.toList()..sort();
    final buf = StringBuffer();
    var first = true;
    for (var i = 0; i < keys.length; i++) {
      final k = keys[i];
      final v = params[k];
      if (v == null) continue;
      if (!first) buf.writeCharCode(0x26 /* & */);
      first = false;
      buf
        ..write(k)
        ..writeCharCode(0x3D /* = */)
        ..write(v);
    }
    return buf.toString();
  }

  static String renrenGenerateSign(
    String path,
    int timestamp,
    Map<String, dynamic> params,
    String secretKey,
  ) {
    final buf = StringBuffer(path)
      ..write('t')
      ..write(timestamp);
    final keys = params.keys.toList()..sort();
    for (var i = 0; i < keys.length; i++) {
      final k = keys[i];
      final v = params[k];
      if (v != null) {
        buf
          ..write(k)
          ..write(v);
      }
    }
    buf.write(secretKey);
    return md5Hex(buf.toString());
  }
}
