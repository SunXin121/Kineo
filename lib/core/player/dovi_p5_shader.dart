import 'dart:io';

/// Legacy 3-state alias retained for compatibility with existing callers/tests.
enum DoviCorrectionMode {
  auto,
  on,
  off,
}

/// Dual-engine routing preference exposed in the player OSD.
enum DoviEnginePreference {
  auto,
  nativeEdr,
  gpuShader,
  off,
}

/// Resolved playback/color engine for the current stream.
enum ActiveDoviEngine {
  none,
  nativeAppleEdr,
  mpvGpuShader,
}

/// Runtime metadata used to decide whether Dolby Vision Profile 5 color
/// remapping or Apple native `AVPlayerLayer` EDR passthrough should be active
/// without affecting SDR, HDR10, HLG, or backward-compatible P7/P8 on `libmpv`.
class DoviDetectionInput {
  const DoviDetectionInput({
    this.title = '',
    this.routeName = '',
    this.episodeName = '',
    this.fileName = '',
    this.qualityLabel = '',
    this.streamUrl = '',
    this.container,
    this.containerDoviProfile,
    this.colormatrix,
    this.colorlevels,
    this.primaries,
    this.gamma,
    this.pixelformat,
    this.hwPixelformat,
    this.nativeEdrFailed = false,
  });

  final String title;
  final String routeName;
  final String episodeName;
  final String fileName;
  final String qualityLabel;
  final String streamUrl;
  final String? container;
  final int? containerDoviProfile;
  final String? colormatrix;
  final String? colorlevels;
  final String? primaries;
  final String? gamma;
  final String? pixelformat;
  final String? hwPixelformat;
  final bool nativeEdrFailed;

  /// Cloud-transcoded playback variants (e.g. `4K 流畅`, `2K`, `超清`, `.m3u8`)
  /// are re-encoded by Quark/UC servers into standard SDR/BT.709.
  bool get isCloudTranscoded {
    final q = qualityLabel.trim().toLowerCase();
    final u = streamUrl.trim().toLowerCase();
    if (u.contains('.m3u8')) return true;
    if (q.isEmpty || q == '直链') return false;
    if (q.contains('原画') || q.contains('raw') || q.contains('杜比')) {
      return false;
    }
    if (q.contains('流畅') ||
        q.contains('超清') ||
        q.contains('高清') ||
        q.contains('标清') ||
        q.contains('2k') ||
        q.contains('1080') ||
        q.contains('720')) {
      return true;
    }
    return false;
  }

  /// Normalized container family (`'mp4'`, `'mkv'`, `'m3u8'`, or `null`).
  String? get normalizedContainer {
    final c = (container ?? '').trim().toLowerCase();
    if (c == 'mp4' || c == 'mov' || c == 'm4v') return 'mp4';
    if (c == 'mkv' || c == 'webm') return 'mkv';
    if (c == 'm3u8' || c == 'hls') return 'm3u8';

    for (var idx = 0; idx < 2; idx++) {
      final candidate = idx == 0 ? fileName : streamUrl;
      if (candidate.isEmpty) continue;
      var end = candidate.length;
      final qIdx = candidate.indexOf('?');
      if (qIdx >= 0 && qIdx < end) end = qIdx;
      final hIdx = candidate.indexOf('#');
      if (hIdx >= 0 && hIdx < end) end = hIdx;
      final clean = candidate.substring(0, end).trim().toLowerCase();
      if (clean.endsWith('.mp4') ||
          clean.endsWith('.mov') ||
          clean.endsWith('.m4v')) {
        return 'mp4';
      }
      if (clean.endsWith('.mkv') || clean.endsWith('.webm')) {
        return 'mkv';
      }
      if (clean.endsWith('.m3u8')) {
        return 'm3u8';
      }
    }
    return null;
  }

  /// Whether Apple's `AVPlayerLayer` can natively demux & render this container
  /// with 1600-nit XDR/EDR passthrough (MP4 / MOV / HLS; never MKV).
  bool get supportsAppleNativeEdr {
    if (nativeEdrFailed) return false;
    final nc = normalizedContainer;
    return nc == 'mp4' || nc == 'm3u8';
  }
}

/// Cross-platform OpenGL / GLES / ANGLE `//!HOOK MAIN` shader generator,
/// Profile 5 (`dvhe.05` / `IPT-PQ-c2`) detector, and Apple `AVPlayerLayer`
/// dual-engine router.
abstract final class DoviP5Shader {
  static final RegExp _doviTitleRegex = RegExp(
    r'(?:^|[^a-z0-9])(dv|dovi|dolby[\s._-]*vision|dvh1|dvhe(?:\.?0?5)?)(?:$|[^a-z0-9])|杜比视界|杜比(?!(?:音效|全景声|声|音轨|音频|[\s._-]*(?:atmos|audio|truehd|ac-?3|eac-?3|ddp?|5\.1|7\.1)))',
    caseSensitive: false,
  );

  static final RegExp _hdrCompatGamma = RegExp(r'^(pq|st2084|hlg|arib-std-b67)$');

  /// Memoized GLSL hook shader source for the 6 `(matrixKey, levelsKey)` pairs.
  static final Map<String, String> _shaderSourceCache = <String, String>{};

  /// Memoized on-disk `.glsl` handles keyed by absolute file path to avoid
  /// redundant synchronous/async disk reads during playback `video-params` ticks.
  static final Map<String, String> _writtenShaderContents = <String, String>{};

  /// Unique mpv video-filter label used to add, atomically replace, and remove
  /// the Dolby Vision `libplacebo` filter without disturbing other filters.
  static const String libplaceboFilterLabel = '@kineo_dovi';

  /// Returns true when `libmpv` reports `video-params/colormatrix == "dolbyvision"`,
  /// which uniquely identifies Dolby Vision Profile 5 (`IPT-PQ-c2`) frames whose
  /// RPU metadata was decoded by FFmpeg/libmpv.
  static bool isDoviColorMatrix(String? colormatrix) {
    final cm = (colormatrix ?? '').trim().toLowerCase();
    return cm == 'dolbyvision' || cm == 'dovi';
  }

  /// Returns true when `video-params` carries standard HDR10 / HLG VUI tags
  /// (`bt.2020` primaries or `pq`/`st2084`/`hlg` transfer).
  static bool isHdrColorParams({String? primaries, String? gamma}) {
    final prim = (primaries ?? '').trim().toLowerCase();
    final g = (gamma ?? '').trim().toLowerCase();
    return prim == 'bt.2020' || _hdrCompatGamma.hasMatch(g);
  }

  /// Decides whether `libplacebo` should invoke the fallback IPT-PQ-c2
  /// `custom_shader_path` hook instead of relying purely on native RPU/HDR
  /// decoding (`apply_dolbyvision=true`).
  ///
  /// Returns `true` ONLY when `libmpv` has already reported non-empty
  /// `video-params` that carry NEITHER Dolby Vision RPU (`dolbyvision`) NOR
  /// HDR10/HLG VUI (`bt.2020` / `pq` / `hlg`) — i.e., a stripped Profile 5 rip
  /// without per-frame RPU side data.
  static bool shouldUseCustomShaderInLibplacebo({
    String? colormatrix,
    String? primaries,
    String? gamma,
  }) {
    final cm = (colormatrix ?? '').trim().toLowerCase();
    if (cm.isEmpty) return false;
    if (isDoviColorMatrix(cm)) return false;
    if (isHdrColorParams(primaries: primaries, gamma: gamma)) return false;
    return true;
  }

  /// Escapes a filesystem path for embedding inside an FFmpeg `lavfi` option
  /// value.
  static String escapeLavfiOptionValue(String value) {
    return value
        .replaceAll(r'\', r'\\')
        .replaceAll(':', r'\:')
        .replaceAll("'", r"\'")
        .replaceAll(',', r'\,')
        .replaceAll('[', r'\[')
        .replaceAll(']', r'\]');
  }

  /// Builds an mpv `vf` specification (`@kineo_dovi:lavfi=[libplacebo=...]`)
  /// that decodes per-frame Dolby Vision Profile 5/8 RPU metadata and tone-maps
  /// to BT.709 SDR via Vulkan `libplacebo`.
  ///
  /// Because `vf` runs inside `libmpv`'s filter graph before `vo=libmpv`, this
  /// works identically under both `MPV_RENDER_API_TYPE_OPENGL` and
  /// `MPV_RENDER_API_TYPE_SW` (where `glsl-shaders` are silently ignored).
  static String buildLibplaceboVfSpec({
    String? customShaderPath,
    String? shaderCacheDir,
  }) {
    final opts = <String>[
      'apply_dolbyvision=true',
      'tonemapping=bt.2390',
      'gamut_mode=perceptual',
      'colorspace=bt709',
      'color_primaries=bt709',
      'color_trc=bt709',
      'range=limited',
      'format=yuv420p',
    ];
    if (customShaderPath != null && customShaderPath.trim().isNotEmpty) {
      opts.add(
        'custom_shader_path=${escapeLavfiOptionValue(customShaderPath.trim())}',
      );
    }
    if (shaderCacheDir != null && shaderCacheDir.trim().isNotEmpty) {
      opts.add(
        'shader_cache=${escapeLavfiOptionValue(shaderCacheDir.trim())}',
      );
    }
    return '$libplaceboFilterLabel:lavfi=[libplacebo=${opts.join(':')}]';
  }

  /// Returns true when [text] contains a Dolby Vision indicator while safely
  /// ignoring unrelated tokens such as `DVD`.
  static bool hasDoviTitleSignal(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return false;
    return _doviTitleRegex.hasMatch(clean);
  }

  static bool _hasInputDoviTitleSignal(DoviDetectionInput input) {
    return hasDoviTitleSignal(input.fileName) ||
        hasDoviTitleSignal(input.episodeName) ||
        hasDoviTitleSignal(input.routeName) ||
        hasDoviTitleSignal(input.title) ||
        hasDoviTitleSignal(input.qualityLabel);
  }

  /// Decides the active playback/color engine for [input] given [isApple]
  /// (`Platform.isIOS || Platform.isMacOS`) and user [preference].
  static ActiveDoviEngine selectEngine(
    DoviDetectionInput input, {
    required bool isApple,
    DoviEnginePreference preference = DoviEnginePreference.auto,
  }) {
    if (preference == DoviEnginePreference.off) {
      return ActiveDoviEngine.none;
    }
    if (preference == DoviEnginePreference.gpuShader) {
      return ActiveDoviEngine.mpvGpuShader;
    }
    if (preference == DoviEnginePreference.nativeEdr) {
      if (isApple && input.supportsAppleNativeEdr) {
        return ActiveDoviEngine.nativeAppleEdr;
      }
      return ActiveDoviEngine.mpvGpuShader;
    }

    // Auto mode:
    final cProf = input.containerDoviProfile;
    final isConfirmedDovi = cProf == 5 ||
        cProf == 8 ||
        cProf == 7 ||
        isDoviColorMatrix(input.colormatrix);
    final pf = (input.pixelformat ?? '').trim().toLowerCase();
    final hwpf = (input.hwPixelformat ?? '').trim().toLowerCase();
    final isExplicit8Bit =
        (_isExplicit8Bit(pf) || _isExplicit8Bit(hwpf)) && cProf != 5;
    final hasTitleDovi = !input.isCloudTranscoded &&
        !isExplicit8Bit &&
        _hasInputDoviTitleSignal(input);

    if (isApple &&
        !input.isCloudTranscoded &&
        input.supportsAppleNativeEdr &&
        (isConfirmedDovi || hasTitleDovi)) {
      return ActiveDoviEngine.nativeAppleEdr;
    }

    if (shouldApplyCorrection(input, mode: DoviCorrectionMode.auto)) {
      return ActiveDoviEngine.mpvGpuShader;
    }
    return ActiveDoviEngine.none;
  }

  /// Decides whether `libmpv` Profile 5 GPU color correction should be active.
  static bool shouldApplyCorrection(
    DoviDetectionInput input, {
    DoviCorrectionMode mode = DoviCorrectionMode.auto,
  }) {
    if (mode == DoviCorrectionMode.on) return true;
    if (mode == DoviCorrectionMode.off) return false;

    // Guardrail 1: Cloud-transcoded streams are already converted to SDR.
    if (input.isCloudTranscoded) {
      return false;
    }

    // Trigger 0: FFmpeg/libmpv decoded Dolby Vision Profile 5 RPU metadata and
    // tagged `colormatrix == 'dolbyvision'`. Note that libmpv simultaneously
    // reports `primaries == 'bt.2020'` and `gamma == 'pq'` on these frames, so
    // this check MUST precede the HDR10 / HLG / Profile 8 guardrail below.
    if (isDoviColorMatrix(input.colormatrix)) {
      return true;
    }

    // Guardrail 2: Backward-compatible HDR10 / HLG / DoVi Profile 8 streams
    // carry bt.2020 or pq/hlg VUI (without colormatrix='dolbyvision') and
    // must NEVER be re-mapped as Profile 5.
    if (isHdrColorParams(primaries: input.primaries, gamma: input.gamma)) {
      return false;
    }

    // Guardrail 3: Container explicitly identifies backward-compatible P7 / P8.
    final cProf = input.containerDoviProfile;
    if (cProf != null && cProf != 5) {
      return false;
    }

    // Trigger A: Binary container `dvcC` / `dvh1` confirmed Profile 5.
    if (cProf == 5) {
      return true;
    }

    // Guardrail 4: Explicit 8-bit SDR pixel formats without `dvcC=5`.
    final pf = (input.pixelformat ?? '').trim().toLowerCase();
    final hwpf = (input.hwPixelformat ?? '').trim().toLowerCase();
    if (_isExplicit8Bit(pf) || _isExplicit8Bit(hwpf)) {
      return false;
    }

    // Trigger B: Filename / title / episode / route indicates Dolby Vision.
    return _hasInputDoviTitleSignal(input);
  }

  static bool _isExplicit8Bit(String fmt) {
    if (fmt.isEmpty) return false;
    return fmt == 'yuv420p' ||
        fmt == 'yuvj420p' ||
        fmt == 'nv12' ||
        fmt == 'nv21';
  }

  /// Normalizes `mpv`'s `video-params/colormatrix` into one of `bt.709`,
  /// `bt.601`, or `bt.2020-ncl`.
  ///
  /// Note: `libmpv`'s `mp_get_csp_matrix` maps `MP_CSP_DOLBYVISION`
  /// (`colormatrix == "dolbyvision"`), `bt.2100-pq`, and `bt.2100-hlg` to
  /// `MP_CSP_BT_2020_NC` (`bt.2020-ncl`), so `HOOK MAIN` must invert using
  /// BT.2020-NCL coefficients to recover exact `(I, P, T)` codewords.
  static String normalizeColorMatrix(String? colormatrix) {
    final cm = (colormatrix ?? '').trim().toLowerCase();
    if (cm.contains('2020') || cm.contains('2100') || isDoviColorMatrix(cm)) {
      return 'bt.2020-ncl';
    }
    if (cm.contains('601') || cm.contains('smpte')) return 'bt.601';
    return 'bt.709';
  }

  /// Normalizes `mpv`'s `video-params/colorlevels` into `full` or `limited`.
  static String normalizeColorLevels(String? colorlevels) {
    final cl = (colorlevels ?? '').trim().toLowerCase();
    if (cl == 'full' || cl == 'pc') return 'full';
    return 'limited';
  }

  /// Returns the forward RGB->YCbCr coefficients `(Kr, Kb)` matching `mpv`'s
  /// fallback YUV->RGB conversion so `HOOK MAIN` can invert it exactly.
  static ({double kr, double kg, double kb}) lumaCoefficients(String matrixKey) {
    return switch (matrixKey) {
      'bt.601' => (kr: 0.2990, kg: 0.5870, kb: 0.1140),
      'bt.2020-ncl' => (kr: 0.2627, kg: 0.6780, kb: 0.0593),
      _ => (kr: 0.2126, kg: 0.7152, kb: 0.0722),
    };
  }

  /// Generates a portable GLSL `//!HOOK MAIN` shader compatible with OpenGL 3.2,
  /// OpenGL ES 2.0/3.0 (iOS/Android), and ANGLE D3D11 (Windows).
  ///
  /// GPU Energy & ALU Optimizations (for 3840x2160 @ 60fps = 497.7M px/s):
  /// - Hoists RGB->YCbCr and IPT-PQ-c2->LMS' transforms into compile-time
  ///   column-major `const mat3` matrices.
  /// - Fuses `10000.0` (PQ peak nits) * `LMS->BT.2020` * `BT.2020->BT.709` *
  ///   `(1.0 / 200.0)` (200-nit SDR reference white) into ONE single compile-time
  ///   `const mat3 KINEO_LMS_TO_BT709_REF`, eliminating an entire 3x3 matrix
  ///   multiply plus 6 scalar multiply/divide ops per pixel (~7.5 GFLOP/s saved).
  /// - Vectorizes `pq_eotf(vec3)` with precomputed reciprocals and adds a
  ///   warp-coherent black-bar / shadow zero-SFU fast-path (`lms_p <= 1e-6`),
  ///   skipping all 9 transcendental `pow()` SFU ops on 2.39:1 cinema letterbox
  ///   bars (~26.5% of every 4K cinema frame) and fade-to-black frames.
  static String buildHookShader({
    String? colormatrix,
    String? colorlevels,
  }) {
    final matrixKey = normalizeColorMatrix(colormatrix);
    final levelsKey = normalizeColorLevels(colorlevels);
    final cacheKey = '$matrixKey|$levelsKey';
    final cached = _shaderSourceCache[cacheKey];
    if (cached != null) return cached;

    final coef = lumaCoefficients(matrixKey);

    final kr = coef.kr;
    final kg = coef.kg;
    final kb = coef.kb;

    final cbR = -kr / (2.0 * (1.0 - kb));
    final cbG = -kg / (2.0 * (1.0 - kb));
    final crG = -kg / (2.0 * (1.0 - kr));
    final crB = -kb / (2.0 * (1.0 - kr));

    String f(double v) => v.toStringAsFixed(6);

    final rangeBlock = levelsKey == 'full'
        ? '''
    float I = clamp(Y, 0.0, 1.0);
    float P = clamp(Cb, -0.5, 0.5);
    float T = clamp(Cr, -0.5, 0.5);'''
        : '''
    float I = clamp((Y * 219.0 + 16.0) / 255.0, 0.0, 1.0);
    float P = clamp(Cb * 224.0 / 255.0, -0.5, 0.5);
    float T = clamp(Cr * 224.0 / 255.0, -0.5, 0.5);''';

    final shader = '''//!HOOK MAIN
//!DESC Kineo Dolby Vision Profile 5 (IPT-PQ-c2 -> BT.709) [$matrixKey/$levelsKey]
//!BIND HOOKED

const mat3 KINEO_RGB_TO_YCBCR = mat3(
    ${f(kr)}, ${f(cbR)}, 0.500000,
    ${f(kg)}, ${f(cbG)}, ${f(crG)},
    ${f(kb)}, 0.500000, ${f(crB)}
);

// SMPTE ST 2128 / Dolby Vision RPU IPT-PQ-c2 -> LMS' (column-major, 2x chroma range [-0.5, 0.5] -> [-1, 1])
const mat3 KINEO_IPT_TO_LMS = mat3(
    1.000000,  1.000000,  1.000000,
    0.195068, -0.227783,  0.065186,
    0.410400,  0.266357, -1.353760
);

// Fused compile-time (10000.0 / 203.0) * BT2020_TO_BT709 * HPE_LMS_C2_TO_BT2020 (2% crosstalk, 203-nit ITU-R BT.2408 SDR ref)
const mat3 KINEO_LMS_TO_BT709_REF = mat3(
     283.650911,  -58.965335,    0.424944,
    -246.257954,  120.071018,  -11.249176,
      11.857335,  -11.837350,   60.073868
);

vec3 pq_eotf(vec3 v) {
    vec3 p = pow(clamp(v, 0.0, 1.0), vec3(0.0126833135));
    vec3 num = max(p - 0.8359375, 0.0);
    vec3 den = max(vec3(18.8515625) - 18.6875 * p, vec3(0.000001));
    return pow(num / den, vec3(6.2773946360));
}

vec4 hook() {
    vec4 col = HOOKED_tex(HOOKED_pos);
    vec3 ycc = KINEO_RGB_TO_YCBCR * col.rgb;
    float Y = ycc.x;
    float Cb = ycc.y;
    float Cr = ycc.z;

$rangeBlock

    vec3 lms_p = KINEO_IPT_TO_LMS * vec3(I, P, T);
    if (max(lms_p.x, max(lms_p.y, lms_p.z)) <= 0.000001) {
        return vec4(0.0, 0.0, 0.0, col.a);
    }

    vec3 rgb = max(KINEO_LMS_TO_BT709_REF * pq_eotf(lms_p), vec3(0.0));
    rgb = rgb / (vec3(1.0) + rgb * 0.25);
    rgb = pow(clamp(rgb, 0.0, 1.0), vec3(0.45454545));
    return vec4(rgb, col.a);
}
''';
    _shaderSourceCache[cacheKey] = shader;
    return shader;
  }

  /// Returns true when an `mpv` error stream line refers to an optional GLSL
  /// shader file (e.g. `Failed to open .../kineo_dovi_p5_bt_709_limited.glsl.`).
  /// Such errors must never replace an active playback surface with a fatal
  /// blocking error dialog.
  static bool isNonFatalShaderError(String message) {
    final lower = message.trim().toLowerCase();
    if (lower.isEmpty) return false;
    return lower.contains('kineo_dovi_p5_') ||
        lower.contains('kineo_dovi') ||
        lower.contains('.glsl');
  }

  /// Writes a persistent `.glsl` shader file for the specified matrix/levels
  /// into [directory] (defaulting to [Directory.systemTemp]) using an atomic
  /// write-then-rename pattern so `libmpv`'s asynchronous render thread never
  /// observes a missing or truncated file.
  static Future<File> writeTempShaderFile({
    String? colormatrix,
    String? colorlevels,
    Directory? directory,
  }) async {
    final targetDir = directory ?? Directory.systemTemp;
    if (!targetDir.existsSync()) {
      await targetDir.create(recursive: true);
    }
    final matrixKey = normalizeColorMatrix(colormatrix).replaceAll('.', '_');
    final levelsKey = normalizeColorLevels(colorlevels);
    final fileName = 'kineo_dovi_p5_${matrixKey}_$levelsKey.glsl';
    final filePath = '${targetDir.path}${Platform.pathSeparator}$fileName';
    final file = File(filePath);
    final source = buildHookShader(
      colormatrix: colormatrix,
      colorlevels: colorlevels,
    );
    if (_writtenShaderContents[filePath] == source && file.existsSync()) {
      return file;
    }
    try {
      if (file.existsSync() && await file.readAsString() == source) {
        _writtenShaderContents[filePath] = source;
        return file;
      }
    } catch (_) {
      // Fall through to rewrite cleanly.
    }
    final staging = File(
      '${targetDir.path}${Platform.pathSeparator}.$fileName.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await staging.writeAsString(source, flush: true);
      await staging.rename(file.path);
    } catch (_) {
      try {
        if (staging.existsSync()) staging.deleteSync();
      } catch (_) {}
      await file.writeAsString(source, flush: true);
    }
    _writtenShaderContents[filePath] = source;
    return file;
  }
}
