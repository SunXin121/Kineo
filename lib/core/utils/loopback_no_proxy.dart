import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

typedef _CallocC = ffi.Pointer<ffi.Void> Function(ffi.IntPtr, ffi.IntPtr);
typedef _CallocDart = ffi.Pointer<ffi.Void> Function(int, int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Void>);

typedef _PutenvSC = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
);
typedef _PutenvSDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
);

typedef _PutenvC = ffi.Int32 Function(ffi.Pointer<ffi.Uint8>);
typedef _PutenvDart = int Function(ffi.Pointer<ffi.Uint8>);

typedef _SetEnvVarAC = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
);
typedef _SetEnvVarADart = int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
);

typedef _SetenvPosixC = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Int32,
);
typedef _SetenvPosixDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
  int,
);

/// Loopback hostnames that must always bypass `HTTP_PROXY` / `HTTPS_PROXY` so
/// `libmpv` / FFmpeg connects directly to Kineo's local `127.0.0.1` proxy
/// (`/hls.m3u8`, `/s/<token>/...`) instead of forwarding loopback traffic into
/// Clash / Mihomo / v2ray HTTP proxy ports (which fail with HTTP 502).
const List<String> kLoopbackNoProxyHosts = <String>[
  'localhost',
  '127.0.0.1',
  '::1',
];

bool _loopbackNoProxyApplied = false;

/// Merges [kLoopbackNoProxyHosts] into an existing `NO_PROXY` / `no_proxy`
/// comma-separated list while preserving order and deduplicating case-insensitively.
///
/// If [existing] already contains `*`, returns `*` unchanged.
String mergeLoopbackNoProxy(String? existing, [String? secondary]) {
  final parts = <String>[];
  final seenLower = <String>{};

  void addRaw(String? raw) {
    if (raw == null || raw.trim().isEmpty) return;
    for (final segment in raw.split(',')) {
      final token = segment.trim();
      if (token.isEmpty) continue;
      if (token == '*') {
        parts
          ..clear()
          ..add('*');
        seenLower
          ..clear()
          ..add('*');
        return;
      }
      if (seenLower.add(token.toLowerCase())) {
        parts.add(token);
      }
    }
  }

  addRaw(existing);
  if (!seenLower.contains('*')) {
    addRaw(secondary);
  }
  if (seenLower.contains('*')) {
    return '*';
  }

  for (final host in kLoopbackNoProxyHosts) {
    if (seenLower.add(host.toLowerCase())) {
      parts.add(host);
    }
  }
  return parts.join(',');
}

String _readCurrentNoProxyFromEnvironment() {
  final values = <String>[];
  for (final entry in Platform.environment.entries) {
    if (entry.key.toLowerCase() == 'no_proxy') {
      final v = entry.value.trim();
      if (v.isNotEmpty) {
        values.add(v);
      }
    }
  }
  return values.join(',');
}

/// Ensures both `no_proxy` and `NO_PROXY` in the native C runtime environment
/// include [kLoopbackNoProxyHosts] on desktop platforms (Windows / macOS / Linux).
///
/// On Windows, `libmpv-2.dll` (FFmpeg `libavformat/http.c`) reads `no_proxy`
/// from the UCRT (`ucrtbase.dll`) environment table rather than Win32 PEB alone,
/// so we update `ucrtbase.dll` (`_putenv_s`), Win32 (`SetEnvironmentVariableA`),
/// and `msvcrt.dll` (`_putenv`, if loaded). Safe to call multiple times; never throws.
String? ensureLoopbackNoProxy({bool force = false}) {
  if (kIsWeb) return null;
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
    return null;
  }
  final merged = mergeLoopbackNoProxy(_readCurrentNoProxyFromEnvironment());
  if (_loopbackNoProxyApplied && !force) {
    return merged;
  }

  try {
    if (Platform.isWindows) {
      _applyWindowsNoProxy(merged);
    } else {
      _applyPosixNoProxy(merged);
    }
    _loopbackNoProxyApplied = true;
  } catch (_) {
    // Best-effort native environment update; never crash startup or playback.
  }

  return merged;
}

ffi.Pointer<ffi.Uint8> _allocCString(
  _CallocDart callocFn,
  String value,
  List<ffi.Pointer<ffi.Void>> allocs,
) {
  final bytes = utf8.encode(value);
  final raw = callocFn(1, bytes.length + 1);
  if (raw == ffi.nullptr) {
    throw StateError('Failed to allocate C string buffer');
  }
  allocs.add(raw);
  final ptr = raw.cast<ffi.Uint8>();
  for (var i = 0; i < bytes.length; i++) {
    ptr[i] = bytes[i];
  }
  ptr[bytes.length] = 0;
  return ptr;
}

void _applyWindowsNoProxy(String value) {
  final ucrt = ffi.DynamicLibrary.open('ucrtbase.dll');
  final callocFn = ucrt.lookupFunction<_CallocC, _CallocDart>('calloc');
  final freeFn = ucrt.lookupFunction<_FreeC, _FreeDart>('free');
  final putenvS = ucrt.lookupFunction<_PutenvSC, _PutenvSDart>('_putenv_s');

  final allocs = <ffi.Pointer<ffi.Void>>[];
  try {
    final lowerKey = _allocCString(callocFn, 'no_proxy', allocs);
    final upperKey = _allocCString(callocFn, 'NO_PROXY', allocs);
    final valPtr = _allocCString(callocFn, value, allocs);

    putenvS(lowerKey, valPtr);
    putenvS(upperKey, valPtr);

    try {
      final kernel32 = ffi.DynamicLibrary.open('kernel32.dll');
      final setEnvA = kernel32.lookupFunction<_SetEnvVarAC, _SetEnvVarADart>(
        'SetEnvironmentVariableA',
      );
      setEnvA(lowerKey, valPtr);
      setEnvA(upperKey, valPtr);
    } catch (_) {
      // Optional Win32 PEB sync.
    }

    try {
      final msvcrt = ffi.DynamicLibrary.open('msvcrt.dll');
      final putenv = msvcrt.lookupFunction<_PutenvC, _PutenvDart>('_putenv');
      final lowerPair = _allocCString(callocFn, 'no_proxy=$value', allocs);
      final upperPair = _allocCString(callocFn, 'NO_PROXY=$value', allocs);
      putenv(lowerPair);
      putenv(upperPair);
    } catch (_) {
      // Optional legacy MSVCRT sync.
    }
  } finally {
    for (final p in allocs) {
      freeFn(p);
    }
  }
}

void _applyPosixNoProxy(String value) {
  final proc = ffi.DynamicLibrary.process();
  final callocFn = proc.lookupFunction<_CallocC, _CallocDart>('calloc');
  final freeFn = proc.lookupFunction<_FreeC, _FreeDart>('free');
  final setenvFn =
      proc.lookupFunction<_SetenvPosixC, _SetenvPosixDart>('setenv');

  final allocs = <ffi.Pointer<ffi.Void>>[];
  try {
    final lowerKey = _allocCString(callocFn, 'no_proxy', allocs);
    final upperKey = _allocCString(callocFn, 'NO_PROXY', allocs);
    final valPtr = _allocCString(callocFn, value, allocs);
    setenvFn(lowerKey, valPtr, 1);
    setenvFn(upperKey, valPtr, 1);
  } finally {
    for (final p in allocs) {
      freeFn(p);
    }
  }
}
