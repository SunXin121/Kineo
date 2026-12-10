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

    for (final candidate in [fileName, streamUrl]) {
      final clean = candidate.split('?').first.split('#').first.trim().toLowerCase();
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
    r'(?:^|[^a-z0-9])(dv|dovi|dolby[\s._-]*vision|dvh1|dvhe(?:\.?0?5)?)(?:$|[^a-z0-9])|杜比视界|杜比',
    caseSensitive: false,
  );

  static final RegExp _hdrCompatGamma = RegExp(r'^(pq|st2084|hlg|arib-std-b67)$');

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
    final combinedNames = [
      input.fileName,
      input.episodeName,
      input.title,
      input.qualityLabel,
    ].where((s) => s.trim().isNotEmpty).join(' ');
    final pf = (input.pixelformat ?? '').trim().toLowerCase();
    final hwpf = (input.hwPixelformat ?? '').trim().toLowerCase();
    final isExplicit8Bit =
        (_isExplicit8Bit(pf) || _isExplicit8Bit(hwpf)) && cProf != 5;
    final hasTitleDovi =
        hasDoviTitleSignal(combinedNames) && !input.isCloudTranscoded && !isExplicit8Bit;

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
    final combined = [
      input.fileName,
      input.episodeName,
      input.title,
      input.qualityLabel,
    ].where((s) => s.trim().isNotEmpty).join(' ');
    return hasDoviTitleSignal(combined);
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
  static String normalizeColorMatrix(String? colormatrix) {
    final cm = (colormatrix ?? '').trim().toLowerCase();
    if (cm.contains('2020')) return 'bt.2020-ncl';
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
  static String buildHookShader({
    String? colormatrix,
    String? colorlevels,
  }) {
    final matrixKey = normalizeColorMatrix(colormatrix);
    final levelsKey = normalizeColorLevels(colorlevels);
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

    return '''//!HOOK MAIN
//!DESC Kineo Dolby Vision Profile 5 (IPT-PQ-c2 -> BT.709) [$matrixKey/$levelsKey]
//!BIND HOOKED

float pq_eotf(float v) {
    float p = pow(clamp(v, 0.0, 1.0), 1.0 / 78.84375);
    float num = max(p - 0.8359375, 0.0);
    float den = 18.8515625 - 18.6875 * p;
    return pow(num / max(den, 0.000001), 1.0 / 0.1593017578125);
}

vec4 hook() {
    vec4 col = HOOKED_tex(HOOKED_pos);

    float Y  = dot(col.rgb, vec3(${f(kr)}, ${f(kg)}, ${f(kb)}));
    float Cb = dot(col.rgb, vec3(${f(cbR)}, ${f(cbG)}, 0.500000));
    float Cr = dot(col.rgb, vec3(0.500000, ${f(crG)}, ${f(crB)}));

$rangeBlock

    // Profile 5 IPT-PQ-c2 -> LMS'
    float Lp = 1.000000 * I + 0.095600 * P + 0.286900 * T;
    float Mp = 1.000000 * I - 0.107400 * P + 0.151100 * T;
    float Sp = 1.000000 * I + 0.044500 * P - 0.822600 * T;

    // ST.2084 PQ EOTF -> linear LMS (nits, 10000 peak)
    float L = pq_eotf(Lp) * 10000.0;
    float M = pq_eotf(Mp) * 10000.0;
    float S = pq_eotf(Sp) * 10000.0;

    // LMS -> linear BT.2020
    float R20 =  3.078500 * L - 2.345500 * M + 0.267000 * S;
    float G20 = -0.684500 * L + 1.842400 * M - 0.157900 * S;
    float B20 = -0.025800 * L - 0.082500 * M + 1.108300 * S;

    // Linear BT.2020 -> linear BT.709
    float R709 =  1.660500 * R20 - 0.587600 * G20 - 0.072800 * B20;
    float G709 = -0.124600 * R20 + 1.132900 * G20 - 0.008300 * B20;
    float B709 = -0.018200 * R20 - 0.100600 * G20 + 1.118700 * B20;

    // Highlight roll-off tone mapping (200 nits SDR ref) + BT.1886 gamma
    vec3 rgb = max(vec3(R709, G709, B709), vec3(0.0)) / 200.0;
    rgb = rgb / (vec3(1.0) + rgb * 0.25);
    rgb = pow(clamp(rgb, 0.0, 1.0), vec3(1.0 / 2.2));
    return vec4(rgb, col.a);
}
''';
  }

  /// Writes a temporary `.glsl` file for the specified matrix/levels and returns
  /// its absolute path.
  static Future<File> writeTempShaderFile({
    String? colormatrix,
    String? colorlevels,
  }) async {
    final matrixKey = normalizeColorMatrix(colormatrix).replaceAll('.', '_');
    final levelsKey = normalizeColorLevels(colorlevels);
    final file = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}kineo_dovi_p5_${matrixKey}_$levelsKey.glsl',
    );
    final source = buildHookShader(
      colormatrix: colormatrix,
      colorlevels: colorlevels,
    );
    await file.writeAsString(source, flush: true);
    return file;
  }
}
