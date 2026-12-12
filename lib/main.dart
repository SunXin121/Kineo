import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'core/cloud/local_stream_proxy.dart';
import 'core/cloud/pan_resolver.dart';
import 'core/metadata/media_meta_service.dart';
import 'core/sources/default_subscription_bootstrap.dart';
import 'core/sources/source_manager.dart';
import 'core/storage/storage_service.dart';
import 'core/utils/http_client.dart';
import 'core/utils/loopback_no_proxy.dart';
import 'ui/shell/kineo_shell.dart';
import 'ui/theme/kineo_theme.dart';

/// Bounds Flutter's decoded [ImageCache] so poster walls and 4K hero backdrops
/// maintain a predictable, low-footprint GPU/RAM bitmap budget across desktop,
/// mobile, and Android TV devices.
void configureKineoImageCache() {
  final imageCache = PaintingBinding.instance.imageCache;
  imageCache.maximumSize = 180;
  imageCache.maximumSizeBytes = 64 << 20; // 64 MiB
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  configureKineoImageCache();
  ensureLoopbackNoProxy();
  MediaKit.ensureInitialized();

  final storage = StorageService();
  await storage.init();

  final platformBrightness =
      WidgetsBinding.instance.platformDispatcher.platformBrightness;
  final initialBrightness =
      storage.themeMode.resolveBrightness(platformBrightness);
  SystemChrome.setSystemUIOverlayStyle(
    KineoTheme.systemOverlayStyleFor(initialBrightness),
  );

  final httpClient = HttpClient();
  final mediaMetaService = MediaMetaService(
    storage: storage,
    httpClient: httpClient,
  );
  final streamProxy = LocalStreamProxy(dohResolver: httpClient.dohResolver);
  final panResolver = PanResolver(
    storage: storage,
    streamProxy: streamProxy,
  );
  final sourceManager = SourceManager(
    storage: storage,
    httpClient: httpClient,
    panResolver: panResolver,
    mediaMetaService: mediaMetaService,
  );

  await sourceManager.init();

  const bootstrap = DefaultSubscriptionBootstrap();
  if (bootstrap.isEnabled) {
    await bootstrap.applyOfflineFallbackIfNeeded(sourceManager);
  }

  unawaited(sourceManager.loadHome());

  if (bootstrap.isEnabled) {
    unawaited(
      bootstrap.refreshRemoteSilently(sourceManager).then((updated) {
        if (updated) {
          unawaited(sourceManager.loadHome(forceRefresh: true));
        }
      }).catchError((_) {}),
    );
  }

  unawaited(
    sourceManager.appUpdateService
        .checkForUpdates()
        .then((_) {})
        .catchError((_) {}),
  );

  runApp(KineoApp(sourceManager: sourceManager));

  if (!kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _configureDesktopWindow(
        brightness: sourceManager.themeMode.resolveBrightness(
          WidgetsBinding.instance.platformDispatcher.platformBrightness,
        ),
        retryOnNull: true,
      );
    });
  }
}

void _configureDesktopWindow({
  required Brightness brightness,
  bool retryOnNull = false,
}) {
  try {
    final win = WindowManager.instance.getCurrent();
    if (win == null) {
      if (retryOnNull) {
        Future<void>.delayed(
          const Duration(milliseconds: 150),
          () => _configureDesktopWindow(
            brightness: brightness,
            retryOnNull: false,
          ),
        );
      }
      return;
    }
    final palette = KineoPalette.forBrightness(brightness);
    win.title = 'Kineo';
    win.minimumSize = const Size(960, 620).toNative();
    win.setSize(const Size(1280, 780).toNative(), false);
    win.setTitleBarColors(
      palette.canvas.toNative(),
      palette.textPrimary.toNative(),
    );
    win.center();
  } catch (_) {
    // Gracefully skip if window handle is not yet attached.
  }
}

void _syncDesktopTitleBarColors(Brightness brightness) {
  if (kIsWeb || !(Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
    return;
  }
  try {
    final win = WindowManager.instance.getCurrent();
    if (win == null) return;
    final palette = KineoPalette.forBrightness(brightness);
    win.setTitleBarColors(
      palette.canvas.toNative(),
      palette.textPrimary.toNative(),
    );
  } catch (_) {
    // Gracefully skip in headless/test environments or before window attach.
  }
}

class KineoApp extends StatefulWidget {
  const KineoApp({
    super.key,
    required this.sourceManager,
  });

  final SourceManager sourceManager;

  @override
  State<KineoApp> createState() => _KineoAppState();
}

class _KineoAppState extends State<KineoApp> with WidgetsBindingObserver {
  KineoThemeMode _lastThemeMode = KineoThemeMode.dark;
  Brightness? _lastAppliedBrightness;

  @override
  void initState() {
    super.initState();
    configureKineoImageCache();
    WidgetsBinding.instance.addObserver(this);
    _lastThemeMode = widget.sourceManager.themeMode;
    widget.sourceManager.addListener(_onSourceManagerChanged);
    _syncSystemChrome();
  }

  @override
  void didUpdateWidget(covariant KineoApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceManager != widget.sourceManager) {
      oldWidget.sourceManager.removeListener(_onSourceManagerChanged);
      widget.sourceManager.addListener(_onSourceManagerChanged);
      _lastThemeMode = widget.sourceManager.themeMode;
      _syncSystemChrome();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.sourceManager.removeListener(_onSourceManagerChanged);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    _syncSystemChrome();
  }

  void _onSourceManagerChanged() {
    final nextMode = widget.sourceManager.themeMode;
    if (nextMode != _lastThemeMode) {
      _lastThemeMode = nextMode;
      _syncSystemChrome();
      if (mounted) setState(() {});
    }
  }

  void _syncSystemChrome() {
    final platformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final resolved =
        widget.sourceManager.themeMode.resolveBrightness(platformBrightness);
    if (_lastAppliedBrightness == resolved) return;
    _lastAppliedBrightness = resolved;
    SystemChrome.setSystemUIOverlayStyle(
      KineoTheme.systemOverlayStyleFor(resolved),
    );
    _syncDesktopTitleBarColors(resolved);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kineo',
      debugShowCheckedModeBanner: false,
      theme: KineoTheme.light(),
      darkTheme: KineoTheme.dark(),
      themeMode: widget.sourceManager.themeMode.toFlutterThemeMode(),
      themeAnimationDuration: const Duration(milliseconds: 220),
      themeAnimationCurve: Curves.easeOutCubic,
      home: KineoShell(sourceManager: widget.sourceManager),
    );
  }
}
