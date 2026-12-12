import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/player/platform_media_bridge.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/update/app_update_service.dart';
import 'package:kineo/core/utils/http_client.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _StubResponseHandler = Future<ResponseBody> Function(
  RequestOptions options,
);

class _StubHttpAdapter implements HttpClientAdapter {
  _StubHttpAdapter(this.handler);

  final _StubResponseHandler handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

HttpClient _makeStubHttpClient(_StubHttpAdapter adapter) {
  final dio = Dio(
    BaseOptions(
      responseType: ResponseType.plain,
      validateStatus: (status) => status != null && status >= 200 && status < 400,
    ),
  )..httpClientAdapter = adapter;
  return HttpClient(dio: dio);
}

ResponseBody _jsonResponse(
  Object body, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      ...?headers,
    },
  );
}

void main() {
  group('AppUpdateService version comparison & parsing', () {
    test('defaultCurrentVersion stays synced with pubspec.yaml', () {
      final pubspecText = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(r'^version:\s*([^\s+#]+)', multiLine: true)
          .firstMatch(pubspecText);
      expect(match, isNotNull);
      expect(
        AppUpdateService.defaultCurrentVersion,
        equals(match!.group(1)!.trim()),
      );
    });

    test('compareVersions handles v-prefix, multi-digit, build & pre-release', () {
      expect(AppUpdateService.compareVersions('v1.0.21', '1.0.20'), greaterThan(0));
      expect(AppUpdateService.compareVersions('V1.0.20', '1.0.20+21'), equals(0));
      expect(AppUpdateService.compareVersions('1.0.19', '1.0.20'), lessThan(0));
      expect(AppUpdateService.compareVersions('1.0.20', '1.0.9'), greaterThan(0));
      expect(AppUpdateService.compareVersions('1.1.0', '1.0.99'), greaterThan(0));
      expect(AppUpdateService.compareVersions('1.0', '1.0.0'), equals(0));
      expect(AppUpdateService.compareVersions('1.0.20.1', '1.0.20'), greaterThan(0));
      expect(
        AppUpdateService.compareVersions('1.0.21-beta.1', '1.0.20'),
        greaterThan(0),
      );
      expect(
        AppUpdateService.compareVersions('1.0.21-beta.1', '1.0.21'),
        lessThan(0),
      );
      expect(
        AppUpdateService.compareVersions('1.0.21-rc.10', '1.0.21-rc.2'),
        greaterThan(0),
      );
      expect(AppUpdateService.compareVersions('nightly', '1.0.20'), equals(0));
    });

    test('extractTagFromReleaseUrl parses GitHub release tag URLs', () {
      expect(
        AppUpdateService.extractTagFromReleaseUrl(
          'https://github.com/SunXin121/Kineo/releases/tag/v1.0.21',
        ),
        'v1.0.21',
      );
      expect(
        AppUpdateService.extractTagFromReleaseUrl(
          'https://github.com/SunXin121/Kineo/releases',
        ),
        isNull,
      );
    });

    test('preferredAssetForPlatform matches expected Kineo release binaries', () {
      const release = AppReleaseInfo(
        tagName: 'v1.0.21',
        version: '1.0.21',
        title: 'Kineo v1.0.21',
        htmlUrl: 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.21',
        assets: [
          AppReleaseAsset(
            name: 'SHA256SUMS.txt',
            downloadUrl: 'https://example.test/SHA256SUMS.txt',
            sizeBytes: 512,
          ),
          AppReleaseAsset(
            name: 'Kineo-v1.0.21-macos-arm64.dmg',
            downloadUrl: 'https://example.test/macos.dmg',
            sizeBytes: 35 * 1024 * 1024,
          ),
          AppReleaseAsset(
            name: 'Kineo-v1.0.21-windows-x64.zip',
            downloadUrl: 'https://example.test/win.zip',
            sizeBytes: 40 * 1024 * 1024,
          ),
          AppReleaseAsset(
            name: 'Kineo-v1.0.21-windows-x64-setup.exe',
            downloadUrl: 'https://example.test/win-setup.exe',
            sizeBytes: 39 * 1024 * 1024,
          ),
          AppReleaseAsset(
            name: 'Kineo-v1.0.21-linux-x64.AppImage',
            downloadUrl: 'https://example.test/linux.AppImage',
            sizeBytes: 42 * 1024 * 1024,
          ),
          AppReleaseAsset(
            name: 'Kineo-v1.0.21-android-arm64_v8a.apk',
            downloadUrl: 'https://example.test/android.apk',
            sizeBytes: 28 * 1024 * 1024,
          ),
          AppReleaseAsset(
            name: 'Kineo-v1.0.21-ios-unsigned.ipa',
            downloadUrl: 'https://example.test/ios.ipa',
            sizeBytes: 24 * 1024 * 1024,
          ),
        ],
      );

      expect(
        release.preferredAssetForPlatform(platformOverride: 'macos')?.name,
        'Kineo-v1.0.21-macos-arm64.dmg',
      );
      expect(
        release.preferredAssetForPlatform(platformOverride: 'windows')?.name,
        'Kineo-v1.0.21-windows-x64-setup.exe',
      );
      const portableOnlyRelease = AppReleaseInfo(
        tagName: 'v1.0.20',
        version: '1.0.20',
        title: 'Kineo v1.0.20',
        htmlUrl: 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.20',
        assets: [
          AppReleaseAsset(
            name: 'Kineo-v1.0.20-windows-x64.zip',
            downloadUrl: 'https://example.test/win-portable.zip',
            sizeBytes: 40 * 1024 * 1024,
          ),
        ],
      );
      expect(
        portableOnlyRelease
            .preferredAssetForPlatform(platformOverride: 'windows')
            ?.name,
        'Kineo-v1.0.20-windows-x64.zip',
      );
      expect(
        release.preferredAssetForPlatform(platformOverride: 'linux')?.name,
        'Kineo-v1.0.21-linux-x64.AppImage',
      );
      expect(
        release.preferredAssetForPlatform(platformOverride: 'android')?.name,
        'Kineo-v1.0.21-android-arm64_v8a.apk',
      );
      expect(
        release.preferredAssetForPlatform(platformOverride: 'ios')?.name,
        'Kineo-v1.0.21-ios-unsigned.ipa',
      );
    });
  });

  group('AppUpdateService GitHub API & fallback behavior', () {
    test('detects newer GitHub release and caches result within TTL', () async {
      var now = DateTime.utc(2026, 12, 12, 12, 0, 0);
      final adapter = _StubHttpAdapter((options) async {
        expect(
          options.uri.toString(),
          'https://api.github.com/repos/SunXin121/Kineo/releases/latest',
        );
        return _jsonResponse({
          'tag_name': 'v1.0.21',
          'name': 'Kineo v1.0.21',
          'html_url': 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.21',
          'body': '- 修复播放器问题\n- 新增自动检查更新',
          'published_at': '2026-12-12T10:30:00Z',
          'prerelease': false,
          'assets': [
            {
              'name': 'Kineo-v1.0.21-linux-x64.AppImage',
              'browser_download_url':
                  'https://github.com/SunXin121/Kineo/releases/download/v1.0.21/Kineo-v1.0.21-linux-x64.AppImage',
              'size': 45000000,
            },
          ],
        });
      });

      final service = AppUpdateService(
        httpClient: _makeStubHttpClient(adapter),
        currentVersion: '1.0.20',
        clock: () => now,
      );
      addTearDown(service.dispose);

      final first = await service.checkForUpdates();
      expect(first.status, AppUpdateStatus.updateAvailable);
      expect(first.hasUpdate, isTrue);
      expect(first.latestRelease?.tagName, 'v1.0.21');
      expect(first.latestRelease?.assets.length, 1);
      expect(adapter.requests.length, 1);

      // Within cache TTL -> reused without another HTTP request.
      now = now.add(const Duration(minutes: 3));
      final cached = await service.checkForUpdates();
      expect(cached.status, AppUpdateStatus.updateAvailable);
      expect(adapter.requests.length, 1);

      // Forced check bypasses TTL.
      final forced = await service.checkForUpdates(force: true);
      expect(forced.status, AppUpdateStatus.updateAvailable);
      expect(adapter.requests.length, 2);
    });

    test('reports upToDate when latest GitHub release matches or is older', () async {
      final adapter = _StubHttpAdapter((_) async {
        return _jsonResponse({
          'tag_name': 'v1.0.20',
          'name': 'Kineo v1.0.20',
          'html_url': 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.20',
          'body': 'Current build',
        });
      });

      final service = AppUpdateService(
        httpClient: _makeStubHttpClient(adapter),
        currentVersion: '1.0.20',
      );
      addTearDown(service.dispose);

      final result = await service.checkForUpdates();
      expect(result.status, AppUpdateStatus.upToDate);
      expect(result.hasUpdate, isFalse);
      expect(result.latestRelease?.displayTag, 'v1.0.20');
    });

    test('falls back to web redirect endpoint when GitHub API returns 403 rate limit',
        () async {
      final adapter = _StubHttpAdapter((options) async {
        if (options.uri.host == 'api.github.com') {
          return _jsonResponse({'message': 'API rate limit exceeded'}, statusCode: 403);
        }
        expect(
          options.uri.toString(),
          'https://github.com/SunXin121/Kineo/releases/latest',
        );
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': [
              'https://github.com/SunXin121/Kineo/releases/tag/v1.0.22',
            ],
          },
        );
      });

      final service = AppUpdateService(
        httpClient: _makeStubHttpClient(adapter),
        currentVersion: '1.0.20',
      );
      addTearDown(service.dispose);

      final result = await service.checkForUpdates();
      expect(result.status, AppUpdateStatus.updateAvailable);
      expect(result.latestRelease?.tagName, 'v1.0.22');
      expect(
        result.latestRelease?.htmlUrl,
        'https://github.com/SunXin121/Kineo/releases/tag/v1.0.22',
      );
      expect(adapter.requests.length, 2);
    });

    test('falls back to /releases list when /releases/latest returns 404', () async {
      final adapter = _StubHttpAdapter((options) async {
        if (options.uri.path.endsWith('/releases/latest')) {
          return _jsonResponse({'message': 'Not Found'}, statusCode: 404);
        }
        return _jsonResponse([
          {
            'tag_name': 'v1.0.99-draft',
            'draft': true,
          },
          {
            'tag_name': 'v1.0.21-rc.1',
            'name': 'Kineo v1.0.21-rc.1',
            'html_url': 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.21-rc.1',
            'draft': false,
            'prerelease': true,
          },
        ]);
      });

      final service = AppUpdateService(
        httpClient: _makeStubHttpClient(adapter),
        currentVersion: '1.0.20',
      );
      addTearDown(service.dispose);

      final result = await service.checkForUpdates();
      expect(result.status, AppUpdateStatus.updateAvailable);
      expect(result.latestRelease?.tagName, 'v1.0.21-rc.1');
      expect(result.latestRelease?.prerelease, isTrue);
    });

    test('handles network errors cleanly and does not cache failed checks', () async {
      var attempt = 0;
      final adapter = _StubHttpAdapter((options) async {
        attempt++;
        if (attempt == 1) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'SocketException: Failed host lookup',
          );
        }
        return _jsonResponse({
          'tag_name': 'v1.0.20',
          'name': 'Kineo v1.0.20',
          'html_url': 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.20',
        });
      });

      final service = AppUpdateService(
        httpClient: _makeStubHttpClient(adapter),
        currentVersion: '1.0.20',
      );
      addTearDown(service.dispose);

      final failed = await service.checkForUpdates();
      expect(failed.status, AppUpdateStatus.error);
      expect(failed.errorMessage, contains('GitHub'));

      // Subsequent non-forced call retries because error is not cached.
      final recovered = await service.checkForUpdates();
      expect(recovered.status, AppUpdateStatus.upToDate);
      expect(attempt, 2);
    });

    test('deduplicates concurrent checkForUpdates calls', () async {
      final completer = Completer<ResponseBody>();
      final adapter = _StubHttpAdapter((_) => completer.future);
      final service = AppUpdateService(
        httpClient: _makeStubHttpClient(adapter),
        currentVersion: '1.0.20',
      );
      addTearDown(service.dispose);

      final f1 = service.checkForUpdates();
      final f2 = service.checkForUpdates();
      expect(identical(f1, f2), isTrue);
      expect(service.state.status, AppUpdateStatus.checking);

      completer.complete(
        _jsonResponse({
          'tag_name': 'v1.0.21',
          'html_url': 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.21',
        }),
      );

      final results = await Future.wait([f1, f2]);
      expect(results[0].status, AppUpdateStatus.updateAvailable);
      expect(results[1].status, AppUpdateStatus.updateAvailable);
      expect(adapter.requests.length, 1);
    });
  });

  group('PlatformMediaBridge.openExternalUrl', () {
    test('validates scheme and invokes external launcher', () async {
      final opened = <String>[];
      final bridge = PlatformMediaBridge.test(
        externalUrlLauncher: (url) async {
          opened.add(url);
          return true;
        },
      );
      addTearDown(bridge.dispose);

      expect(await bridge.openExternalUrl('javascript:alert(1)'), isFalse);
      expect(await bridge.openExternalUrl('file:///etc/passwd'), isFalse);
      expect(await bridge.openExternalUrl(''), isFalse);
      expect(opened, isEmpty);

      expect(
        await bridge.openExternalUrl('https://github.com/SunXin121/Kineo'),
        isTrue,
      );
      expect(opened, ['https://github.com/SunXin121/Kineo']);
    });
  });

  group('SettingsPage About section & automatic GitHub update UI', () {
    Future<({SourceManager manager, Directory tempDir})> createEnv({
      required _StubHttpAdapter adapter,
      String currentVersion = '1.0.20',
    }) async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_update_ui_');
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      final updateService = AppUpdateService(
        httpClient: _makeStubHttpClient(adapter),
        currentVersion: currentVersion,
      );
      final manager = SourceManager(
        storage: storage,
        appUpdateService: updateService,
      );
      await manager.init();
      return (manager: manager, tempDir: tempDir);
    }

    testWidgets(
      'auto-checks GitHub on mount, renders update available state, opens release notes & download link',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final adapter = _StubHttpAdapter((_) async {
          return _jsonResponse({
            'tag_name': 'v1.0.21',
            'name': 'Kineo v1.0.21',
            'html_url': 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.21',
            'body': '## 本次更新\n- 精简设置页面\n- 关于页支持 GitHub 自动检查更新',
            'published_at': '2026-12-12T08:00:00Z',
            'assets': [
              {
                'name': 'Kineo-v1.0.21-linux-x64.AppImage',
                'browser_download_url':
                    'https://github.com/SunXin121/Kineo/releases/download/v1.0.21/Kineo-v1.0.21-linux-x64.AppImage',
                'size': 42 * 1024 * 1024,
              },
              {
                'name': 'Kineo-v1.0.21-macos-arm64.dmg',
                'browser_download_url':
                    'https://github.com/SunXin121/Kineo/releases/download/v1.0.21/Kineo-v1.0.21-macos-arm64.dmg',
                'size': 38 * 1024 * 1024,
              },
            ],
          });
        });

        final env = await createEnv(adapter: adapter);
        addTearDown(() {
          env.manager.dispose();
          env.tempDir.deleteSync(recursive: true);
        });

        final openedUrls = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.light(),
            home: Scaffold(
              body: SettingsPage(
                sourceManager: env.manager,
                onOpenExternalUrl: (url) async {
                  openedUrls.add(url);
                  return true;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Automatic check fired once on mount.
        expect(adapter.requests.length, 1);

        // About sits below Config Backup & Restore.
        expect(find.text('配置备份与恢复'), findsOneWidget);
        expect(find.text('关于'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('关于')).dy,
          greaterThan(tester.getTopLeft(find.text('配置备份与恢复')).dy),
        );

        expect(find.text('Kineo v1.0.20'), findsOneWidget);
        expect(find.text('NEW v1.0.21'), findsOneWidget);
        expect(find.text('发现新版本 v1.0.21'), findsOneWidget);

        // Tap 前往下载 -> opens release page URL.
        final downloadBtn =
            find.byKey(const ValueKey('settings_about_download_btn'));
        await tester.ensureVisible(downloadBtn);
        await tester.pumpAndSettle();
        await tester.tap(downloadBtn);
        await tester.pumpAndSettle();
        expect(
          openedUrls,
          ['https://github.com/SunXin121/Kineo/releases/tag/v1.0.21'],
        );

        // Tap 更新日志 -> opens release notes dialog.
        final changelogBtn =
            find.byKey(const ValueKey('settings_about_changelog_btn'));
        await tester.ensureVisible(changelogBtn);
        await tester.pumpAndSettle();
        await tester.tap(changelogBtn);
        await tester.pumpAndSettle();
        expect(find.text('v1.0.20 → v1.0.21'), findsOneWidget);
        expect(find.textContaining('关于页支持 GitHub 自动检查更新'), findsOneWidget);

        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();

        // Manual re-check forces a fresh GitHub request.
        final checkBtn = find.byKey(const ValueKey('settings_check_update_btn'));
        await tester.ensureVisible(checkBtn);
        await tester.pumpAndSettle();
        await tester.tap(checkBtn);
        await tester.pumpAndSettle();
        expect(adapter.requests.length, 2);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders up-to-date state cleanly and copies link if browser launch fails',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String? copiedClipboard;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedClipboard = (call.arguments as Map?)?['text']?.toString();
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        final adapter = _StubHttpAdapter((_) async {
          return _jsonResponse({
            'tag_name': 'v1.0.20',
            'name': 'Kineo v1.0.20',
            'html_url': 'https://github.com/SunXin121/Kineo/releases/tag/v1.0.20',
          });
        });

        final env = await createEnv(adapter: adapter);
        addTearDown(() {
          env.manager.dispose();
          env.tempDir.deleteSync(recursive: true);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: SettingsPage(
                sourceManager: env.manager,
                onOpenExternalUrl: (_) async => false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('当前已是最新版本'), findsOneWidget);
        expect(find.byKey(const ValueKey('settings_about_download_btn')), findsNothing);

        final repoBtn = find.byKey(const ValueKey('settings_github_repo_btn'));
        await tester.ensureVisible(repoBtn);
        await tester.pumpAndSettle();
        await tester.tap(repoBtn);
        await tester.pumpAndSettle();

        expect(copiedClipboard, 'https://github.com/SunXin121/Kineo');
        expect(find.text('已复制链接，请在浏览器中打开'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
