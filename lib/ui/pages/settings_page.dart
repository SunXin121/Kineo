import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/cloud/baidu_drive.dart';
import '../../core/cloud/quark_drive.dart';
import '../../core/models/site_config.dart';
import '../../core/pansou/pansou_models.dart';
import '../../core/player/platform_media_bridge.dart';
import '../../core/sources/lan_push_server.dart';
import '../../core/sources/source_manager.dart';
import '../../core/storage/config_backup_service.dart';
import '../../core/storage/storage_service.dart';
import '../../core/update/app_update_service.dart';
import '../theme/kineo_theme.dart';
import '../widgets/tv_focusable.dart';

/// Complete Cinema Settings Page:
/// 1. Subscription import, custom site creation (`panHtml`/`cmsJson`/`cmsXml`),
///    site & live source management.
/// 2. Quark, UC & Baidu Drive binding and `/Kineo_Temp` cleanup.
/// 3. Keyless Douban & optional TMDB metadata scraper settings & cache stats.
/// 4. Configuration backup & restore, followed by the About card with automatic
///    GitHub Releases update checks.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.sourceManager,
    this.onOpenExternalUrl,
  });

  final SourceManager sourceManager;

  /// Optional external browser opener override (defaults to
  /// [PlatformMediaBridge.openExternalUrl]).
  final Future<bool> Function(String url)? onOpenExternalUrl;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static final RegExp _listSplitRegExp = RegExp(r'[\r\n,，]+');

  final TextEditingController _subUrlController = TextEditingController();
  final TextEditingController _tmdbController = TextEditingController();
  final TextEditingController _pansouApiUrlController = TextEditingController();
  final TextEditingController _pansouUserController = TextEditingController();
  final TextEditingController _pansouPassController = TextEditingController();
  final TextEditingController _pansouBlacklistController =
      TextEditingController();
  final TextEditingController _defaultEpgUrlController =
      TextEditingController();
  final FocusNode _settingsRootFocus = FocusNode(debugLabel: 'SettingsRoot');

  bool _isImporting = false;
  bool _isExportingConfig = false;
  bool _isImportingConfig = false;
  String? _lastExportedConfigPath;
  bool _testingPansou = false;
  CloudAccountInfo? _quarkAccount;
  CloudAccountInfo? _ucAccount;
  CloudAccountInfo? _baiduAccount;
  bool _checkingQuark = false;
  bool _checkingUc = false;
  bool _checkingBaidu = false;
  int _metaCacheCount = 0;

  @override
  void initState() {
    super.initState();
    final storage = widget.sourceManager.storage;
    if (storage.isInitialized) {
      _syncControllersFromStorage();
      _loadAsyncStatuses();
    }
    widget.sourceManager.addListener(_onManagerChanged);
    widget.sourceManager.appUpdateService.addListener(_onUpdateStateChanged);
    FocusManager.instance.addListener(_onGlobalFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(widget.sourceManager.appUpdateService.checkForUpdates());
    });
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceManager != widget.sourceManager) {
      oldWidget.sourceManager.removeListener(_onManagerChanged);
      oldWidget.sourceManager.appUpdateService
          .removeListener(_onUpdateStateChanged);
      widget.sourceManager.addListener(_onManagerChanged);
      widget.sourceManager.appUpdateService.addListener(_onUpdateStateChanged);
      if (widget.sourceManager.storage.isInitialized) {
        _syncControllersFromStorage();
        unawaited(_loadAsyncStatuses());
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(widget.sourceManager.appUpdateService.checkForUpdates());
      });
    }
  }

  void _syncControllersFromStorage() {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return;
    _subUrlController.text = storage.subscriptionUrl;
    _tmdbController.text = storage.tmdbToken;
    final ps = storage.getPansouSettings();
    _pansouApiUrlController.text = ps.apiUrl;
    _pansouUserController.text = ps.username;
    _pansouPassController.text = ps.password;
    _pansouBlacklistController.text = ps.keywordBlacklist.join(', ');
    _defaultEpgUrlController.text = storage.defaultEpgUrl;
    if (storage.quarkCookie.trim().isEmpty) _quarkAccount = null;
    if (storage.ucCookie.trim().isEmpty) _ucAccount = null;
    if (storage.baiduCookie.trim().isEmpty) _baiduAccount = null;
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onGlobalFocusChanged);
    widget.sourceManager.appUpdateService.removeListener(_onUpdateStateChanged);
    widget.sourceManager.removeListener(_onManagerChanged);
    _settingsRootFocus.dispose();
    _subUrlController.dispose();
    _tmdbController.dispose();
    _pansouApiUrlController.dispose();
    _pansouUserController.dispose();
    _pansouPassController.dispose();
    _pansouBlacklistController.dispose();
    _defaultEpgUrlController.dispose();
    super.dispose();
  }

  void _onGlobalFocusChanged() {
    if (!mounted) return;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || primary.context == null) return;
    var cur = primary.parent;
    var insideSettings = false;
    while (cur != null) {
      if (cur == _settingsRootFocus) {
        insideSettings = true;
        break;
      }
      cur = cur.parent;
    }
    if (!insideSettings) return;
    if (!KineoFocusNavigationTracker.isRecentDirectionalNavigation) return;
    final ctx = primary.context!;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !ctx.mounted) return;
      if (Scrollable.maybeOf(ctx) != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _onManagerChanged() {
    if (mounted) setState(() {});
  }

  void _onUpdateStateChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _checkForUpdatesManually() async {
    final result = await widget.sourceManager.appUpdateService
        .checkForUpdates(force: true);
    if (!mounted) return;
    if (result.hasUpdate && result.latestRelease != null) {
      _toast('发现新版本 ${result.latestRelease!.displayTag}');
    } else if (result.isUpToDate) {
      _toast('当前已是最新版本 (${result.currentVersionTag})');
    } else if (result.hasError) {
      _toast(
        result.errorMessage.isNotEmpty
            ? result.errorMessage
            : '检查更新失败，请稍后重试',
      );
    }
  }

  Future<void> _openExternalUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    final opener =
        widget.onOpenExternalUrl ?? PlatformMediaBridge.instance.openExternalUrl;
    var opened = false;
    try {
      opened = await opener(trimmed);
    } catch (_) {
      opened = false;
    }
    if (!mounted) return;
    if (!opened) {
      await Clipboard.setData(ClipboardData(text: trimmed));
      if (mounted) _toast('已复制链接，请在浏览器中打开');
    }
  }

  Future<void> _showReleaseNotesDialog(
    AppReleaseInfo release,
    String currentVersion,
  ) async {
    final preferredAsset = release.preferredAssetForPlatform();
    final publishedDate = _formatReleaseDate(release.publishedAt);

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final dp = ctx.kineo;
        return AlertDialog(
          backgroundColor: dp.surface,
          title: Row(
            children: [
              Icon(Icons.system_update_alt_rounded, color: dp.red, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  release.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: dp.red.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'v$currentVersion → ${release.displayTag}',
                          style: TextStyle(
                            color: dp.red,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (publishedDate.isNotEmpty)
                        Text(
                          '发布于 $publishedDate',
                          style: TextStyle(
                            color: dp.textMuted,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                  if (preferredAsset != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: dp.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: dp.hairline),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.inventory_2_outlined,
                            size: 16,
                            color: dp.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  preferredAsset.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: dp.textPrimary,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (preferredAsset.formattedSize.isNotEmpty)
                                  Text(
                                    '当前平台推荐安装包 · ${preferredAsset.formattedSize}',
                                    style: TextStyle(
                                      color: dp.textMuted,
                                      fontSize: 11.5,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              unawaited(
                                _openExternalUrl(preferredAsset.downloadUrl),
                              );
                            },
                            child: const Text('直接下载'),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: dp.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: dp.hairline),
                    ),
                    child: SelectableText(
                      release.body.isNotEmpty
                          ? release.body
                          : '暂无更新说明，请前往 GitHub Releases 查看完整发布详情。',
                      style: TextStyle(
                        color: dp.textPrimary,
                        fontSize: 12.5,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: release.htmlUrl));
                if (ctx.mounted) Navigator.of(ctx).pop();
                if (mounted) _toast('已复制发布页链接');
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('复制链接'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                unawaited(_openExternalUrl(release.htmlUrl));
              },
              icon: const Icon(Icons.download_rounded, size: 16),
              label: const Text('前往下载'),
            ),
          ],
        );
      },
    );
  }

  static String _formatReleaseDate(DateTime? dt) {
    if (dt == null) return '';
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _loadAsyncStatuses() async {
    final storage = widget.sourceManager.storage;
    final count = await widget.sourceManager.mediaMetaService.getDiskCacheCount();
    if (!mounted) return;
    setState(() {
      _metaCacheCount = count;
    });

    if (storage.quarkCookie.trim().isNotEmpty) {
      if (!mounted) return;
      setState(() => _checkingQuark = true);
      final info = await widget.sourceManager.panResolver.quark
          .verifyCookie(storage.quarkCookie);
      if (!mounted) return;
      setState(() {
        _quarkAccount = info;
        _checkingQuark = false;
      });
    }

    if (storage.ucCookie.trim().isNotEmpty) {
      if (!mounted) return;
      setState(() => _checkingUc = true);
      final info = await widget.sourceManager.panResolver.uc
          .verifyCookie(storage.ucCookie);
      if (!mounted) return;
      setState(() {
        _ucAccount = info;
        _checkingUc = false;
      });
    }

    if (storage.baiduCookie.trim().isNotEmpty) {
      if (!mounted) return;
      setState(() => _checkingBaidu = true);
      final info = await widget.sourceManager.panResolver.baidu
          .verifyCookie(storage.baiduCookie);
      if (!mounted) return;
      setState(() {
        _baiduAccount = info;
        _checkingBaidu = false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Subscription & Site Management Actions
  // ---------------------------------------------------------------------------

  static String _formatAdditiveImportMessage(SubscriptionImportResult res) {
    final addedSites = res.effectiveAddedSitesCount;
    final addedDuanju = res.effectiveAddedDuanjuSourcesCount;
    final addedLives = res.effectiveAddedLivesCount;
    final dupTotal = res.skippedDuplicateSitesCount +
        res.skippedDuplicateDuanjuSourcesCount +
        res.skippedDuplicateLivesCount;

    if (addedSites == 0 && addedDuanju == 0 && addedLives == 0) {
      if (dupTotal > 0) {
        final jarNote = res.skippedJarCount > 0
            ? '（已跳过 ${res.skippedJarCount} 个安卓 .jar 站源）'
            : '';
        return '所导入的站源、短剧源或直播源均已存在，未重复添加$jarNote';
      }
      if (res.skippedJarCount > 0) {
        return '未发现可用的跨平台站源，已跳过 ${res.skippedJarCount} 个安卓 .jar 站源';
      }
      return '未发现可用的跨平台站源、短剧源或直播源';
    }

    final addedParts = <String>[
      if (addedSites > 0) '新增 $addedSites 个站源',
      if (addedDuanju > 0) '新增 $addedDuanju 个短剧源',
      if (addedLives > 0) '新增 $addedLives 个直播源',
    ];
    final notes = <String>[
      if (dupTotal > 0) '忽略 $dupTotal 个已存在',
      if (res.skippedJarCount > 0) '已跳过 ${res.skippedJarCount} 个安卓 .jar 站源',
    ];
    final suffix = notes.isNotEmpty ? '（${notes.join('，')}）' : '';
    return '已${addedParts.join('、')}$suffix';
  }

  Future<void> _importSubscription() async {
    final url = _subUrlController.text.trim();
    if (url.isEmpty) {
      _toast('请先输入订阅或站源 URL');
      return;
    }
    setState(() => _isImporting = true);
    try {
      final res = await widget.sourceManager.importSubscription(url);
      if (!mounted) return;
      _toast(_formatAdditiveImportMessage(res));
      if (res.effectiveAddedSitesCount > 0) {
        unawaited(widget.sourceManager.loadHome(forceRefresh: true));
      }
    } catch (e) {
      if (mounted) _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  Future<void> _showAddSiteDialog() async {
    final result = await showDialog<
        ({String name, String url, SiteType type, String danmakuUrl})>(
      context: context,
      builder: (_) => const _AddSiteDialog(),
    );
    if (!mounted || result == null) return;

    final site = widget.sourceManager.subscriptionLoader.buildCustomSite(
      name: result.name.isNotEmpty ? result.name : result.url,
      apiUrl: result.url,
      type: result.type,
      danmakuUrl: result.danmakuUrl,
    );
    await widget.sourceManager.addCustomSite(site);
    await widget.sourceManager.setActiveSite(site.key);
    _toast('已添加站源「${site.name}」');
  }

  Future<void> _showAddDuanjuDialog() async {
    final result = await showDialog<
        ({String name, String url, SiteType type, String danmakuUrl})>(
      context: context,
      builder: (_) => const _AddSiteDialog(isDuanju: true),
    );
    if (!mounted || result == null) return;

    final source = widget.sourceManager.subscriptionLoader.buildCustomSite(
      name: result.name.isNotEmpty ? result.name : result.url,
      apiUrl: result.url,
      type: result.type,
      danmakuUrl: result.danmakuUrl,
    );
    await widget.sourceManager.addCustomDuanjuSource(source);
    _toast('已添加短剧源「${source.name}」');
  }

  Future<void> _showAddLiveDialog() async {
    final result = await showDialog<({String name, String url, String epgUrl})>(
      context: context,
      builder: (_) => const _AddLiveDialog(),
    );
    if (!mounted || result == null) return;

    await widget.sourceManager.addCustomLiveSource(
      LiveSourceConfig(
        name: result.name.isNotEmpty ? result.name : '自定义直播源',
        url: result.url,
        epgUrl: result.epgUrl,
      ),
    );
    _toast('已添加直播源');
  }

  Future<void> _showLanBackupQrDialog() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _LanBackupQrDialog(
        sourceManager: widget.sourceManager,
        onBackupApplied: (result) {
          if (!mounted || !result.ok) return;
          _syncControllersFromStorage();
          unawaited(_loadAsyncStatuses());
          setState(() {});
          _toast('配置恢复成功：${result.message}');
        },
      ),
    );
  }

  Future<void> _showPasteJsonImportDialog() async {
    final rawJson = await showDialog<String>(
      context: context,
      builder: (_) => const _PasteJsonImportDialog(),
    );
    if (!mounted || rawJson == null || rawJson.trim().isEmpty) return;

    final trimmed = rawJson.trim();
    if (ConfigBackupService.isKineoConfigBackupText(trimmed)) {
      try {
        final bundle = widget.sourceManager.configBackupService.parseBackupText(
          trimmed,
          subscriptionLoader: widget.sourceManager.subscriptionLoader,
        );
        await _confirmAndApplyConfigBundle(
          bundle,
          sourceLabel: '粘贴的 JSON 配置',
        );
      } catch (e) {
        if (mounted) {
          _toast(
            '配置解析失败：${e.toString().replaceFirst('FormatException: ', '')}',
          );
        }
      }
      return;
    }

    try {
      final res = widget.sourceManager.subscriptionLoader
          .parseSubscriptionText(trimmed);
      if (res.sites.isEmpty && res.duanjuSources.isEmpty && res.lives.isEmpty) {
        _toast('导入失败：JSON 中未识别到有效站源、短剧源或直播源');
        return;
      }
      final applied = await widget.sourceManager.applySubscriptionResult(res);
      if (!mounted) return;
      if (applied.effectiveAddedSitesCount > 0) {
        unawaited(widget.sourceManager.loadHome(forceRefresh: true));
      }
      _toast(_formatAdditiveImportMessage(applied));
    } catch (e) {
      if (mounted) _toast('JSON 导入失败：$e');
    }
  }

  // ---------------------------------------------------------------------------
  // Configuration Backup & Restore Actions (File-Based)
  // ---------------------------------------------------------------------------

  static const ConfigExportOptions _fullExportOptions = ConfigExportOptions(
    includeCredentials: true,
    includeUserData: true,
    prettyPrint: true,
  );

  Future<void> _exportConfigToFile() async {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized || _isExportingConfig) return;
    setState(() => _isExportingConfig = true);
    try {
      final now = DateTime.now();
      final fileName = ConfigBackupService.buildBackupFileName(now: now);
      final jsonContent = widget.sourceManager.configBackupService.exportJson(
        storage,
        options: _fullExportOptions,
        exportedAt: now.toUtc(),
      );
      final bytes = Uint8List.fromList(utf8.encode(jsonContent));

      String? savedLabel;
      var userCancelled = false;
      try {
        final savedUri = await FilePicker.saveFile(
          dialogTitle: '导出配置文件',
          fileName: fileName,
          bytes: bytes,
          mimeType: 'application/json',
          darwinOptions: const DarwinOptions(saveExtensions: ['json']),
          windowsOptions: const WindowsOptions(saveExtensions: ['json']),
          linuxOptions: const LinuxOptions(saveExtensions: ['json']),
        );
        if (savedUri == null) {
          userCancelled = true;
        } else {
          savedLabel = savedUri.scheme == 'file'
              ? savedUri.toFilePath()
              : (savedUri.pathSegments.isNotEmpty
                  ? savedUri.pathSegments.last
                  : fileName);
        }
      } catch (_) {
        // Fallback for TV / headless environments without native save dialogs.
        final file = await widget.sourceManager.configBackupService.exportToFile(
          storage,
          options: _fullExportOptions,
          now: now,
        );
        savedLabel = file.path;
      }

      if (!mounted || userCancelled || savedLabel == null) return;
      setState(() => _lastExportedConfigPath = savedLabel);
      _toast('全部配置已导出：$savedLabel');
    } catch (e) {
      if (mounted) _toast('导出配置文件失败：$e');
    } finally {
      if (mounted) setState(() => _isExportingConfig = false);
    }
  }

  Future<void> _pickAndImportConfigFile() async {
    if (_isImportingConfig) return;
    try {
      final isDesktop =
          Platform.isMacOS || Platform.isWindows || Platform.isLinux;
      final picked = await FilePicker.pickFile(
        dialogTitle: '选择配置文件',
        type: isDesktop ? FileType.custom : FileType.any,
        allowedExtensions: isDesktop ? const ['json', 'txt'] : null,
      );
      if (!mounted || picked == null) return;

      final size = picked.lengthSync() ?? await picked.length();
      if (size != null && size > ConfigBackupService.maxBackupBytes) {
        _toast('配置文件超过 8 MB 大小限制');
        return;
      }

      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.isEmpty) {
        _toast('所选配置文件为空');
        return;
      }
      if (bytes.length > ConfigBackupService.maxBackupBytes) {
        _toast('配置文件超过 8 MB 大小限制');
        return;
      }

      final String rawText;
      try {
        rawText = utf8.decode(bytes);
      } catch (_) {
        _toast('配置文件不是有效的 UTF-8 文本文件');
        return;
      }

      final bundle = widget.sourceManager.configBackupService.parseBackupText(
        rawText,
        subscriptionLoader: widget.sourceManager.subscriptionLoader,
      );
      await _confirmAndApplyConfigBundle(
        bundle,
        sourceLabel: picked.name.isNotEmpty ? picked.name : '已选配置文件',
      );
    } on FormatException catch (e) {
      if (mounted) {
        _toast('配置解析失败：${e.message}');
      }
    } catch (e) {
      if (!mounted) return;
      if (e is MissingPluginException ||
          e is UnsupportedError ||
          e is PlatformException) {
        _toast('当前设备暂不支持系统文件选择器，请使用「扫码上传」导入配置');
      } else {
        _toast('读取配置文件失败：$e');
      }
    }
  }

  Future<void> _confirmAndApplyConfigBundle(
    ConfigBackupBundle bundle, {
    required String sourceLabel,
  }) async {
    if (_isImportingConfig) return;
    final selectedMode = await showDialog<ConfigImportMode>(
      context: context,
      builder: (_) => _ConfigImportConfirmDialog(
        bundle: bundle,
        sourceLabel: sourceLabel,
      ),
    );
    if (!mounted || selectedMode == null) return;

    setState(() => _isImportingConfig = true);
    try {
      final result = await widget.sourceManager.configBackupService.applyBackup(
        widget.sourceManager,
        bundle,
        options: ConfigImportOptions(
          mode: selectedMode,
          importCredentials: true,
          importUserData: true,
          refreshHome: (bundle.sites?.isNotEmpty ?? false),
        ),
      );
      if (!mounted) return;
      _syncControllersFromStorage();
      setState(() {});
      unawaited(_loadAsyncStatuses());
      _toast(result.summaryMessage);
    } catch (e) {
      if (mounted) _toast('导入配置失败：$e');
    } finally {
      if (mounted) setState(() => _isImportingConfig = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Quark QR Login & Cookie Actions
  // ---------------------------------------------------------------------------

  Future<void> _showQuarkQrLoginDialog() async {
    final cookie = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CasQrLoginDialog(
        title: '夸克网盘扫码登录',
        pendingHint: '请使用手机夸克 App 扫描二维码',
        createSession: widget.sourceManager.panResolver.quark.createQrLoginSession,
        pollStatus: widget.sourceManager.panResolver.quark.pollQrLogin,
      ),
    );
    if (cookie != null && cookie.isNotEmpty) {
      await widget.sourceManager.storage.setQuarkCookie(cookie);
      final info =
          await widget.sourceManager.panResolver.quark.verifyCookie(cookie);
      if (mounted) {
        setState(() => _quarkAccount = info);
        _toast(
          info != null
              ? '夸克网盘绑定成功：${info.nickname}'
              : '夸克 Cookie 已保存',
        );
      }
    }
  }

  Future<void> _showUcQrLoginDialog() async {
    final cookie = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CasQrLoginDialog(
        title: 'UC 网盘扫码登录',
        pendingHint: '请使用手机 UC App 扫描二维码',
        createSession: widget.sourceManager.panResolver.uc.createQrLoginSession,
        pollStatus: widget.sourceManager.panResolver.uc.pollQrLogin,
      ),
    );
    if (cookie != null && cookie.isNotEmpty) {
      await widget.sourceManager.storage.setUcCookie(cookie);
      final info =
          await widget.sourceManager.panResolver.uc.verifyCookie(cookie);
      if (mounted) {
        setState(() => _ucAccount = info);
        _toast(
          info != null ? 'UC 网盘绑定成功：${info.nickname}' : 'UC Cookie 已保存',
        );
      }
    }
  }

  Future<void> _showPasteCookieDialog({required bool isQuark}) async {
    final initialValue = isQuark
        ? widget.sourceManager.storage.quarkCookie
        : widget.sourceManager.storage.ucCookie;
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => _PasteCookieDialog(
        title: isQuark ? '手动绑定夸克 Cookie' : '手动绑定 UC 网盘 Cookie',
        initialCookie: initialValue,
      ),
    );
    if (!mounted || raw == null) return;

    final trimmed = raw.trim();
    if (isQuark) {
      await widget.sourceManager.storage.setQuarkCookie(trimmed);
      final info = trimmed.isEmpty
          ? null
          : await widget.sourceManager.panResolver.quark.verifyCookie(trimmed);
      if (mounted) {
        setState(() => _quarkAccount = info);
        _toast(
          trimmed.isEmpty
              ? '已解绑夸克网盘'
              : (info != null
                  ? '夸克验证通过：${info.nickname}'
                  : 'Cookie 已保存，但未能验证昵称，请确认是否完整有效'),
        );
      }
    } else {
      await widget.sourceManager.storage.setUcCookie(trimmed);
      final info = trimmed.isEmpty
          ? null
          : await widget.sourceManager.panResolver.uc.verifyCookie(trimmed);
      if (mounted) {
        setState(() => _ucAccount = info);
        _toast(
          trimmed.isEmpty
              ? '已解绑 UC 网盘'
              : (info != null
                  ? 'UC 验证通过：${info.nickname}'
                  : 'Cookie 已保存，但未能验证账号状态，请确认是否完整有效'),
        );
      }
    }
  }

  Future<void> _clearCloudTemp({required bool isQuark}) async {
    try {
      final count = isQuark
          ? await widget.sourceManager.panResolver.quark.clearTempFolder(
              widget.sourceManager.storage.quarkCookie,
            )
          : await widget.sourceManager.panResolver.uc.clearTempFolder(
              widget.sourceManager.storage.ucCookie,
            );
      _toast(
        count > 0
            ? '已清理 /Kineo_Temp 内 $count 个临时转存文件'
            : '/Kineo_Temp 目录已为空',
      );
    } catch (e) {
      _toast('清理失败：$e');
    }
  }

  Future<void> _showBaiduQrLoginDialog() async {
    final cookie = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BaiduQrLoginDialog(
        baiduEngine: widget.sourceManager.panResolver.baidu,
      ),
    );
    if (cookie != null && cookie.isNotEmpty) {
      await widget.sourceManager.storage.setBaiduCookie(cookie);
      final info =
          await widget.sourceManager.panResolver.baidu.verifyCookie(cookie);
      if (mounted) {
        setState(() => _baiduAccount = info);
        _toast(
          info != null
              ? '百度网盘绑定成功：${info.nickname}'
              : '百度 Cookie 已保存',
        );
      }
    }
  }

  Future<void> _showPasteBaiduCookieDialog() async {
    final initialValue = widget.sourceManager.storage.baiduCookie;
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => _PasteCookieDialog(
        title: '手动绑定百度网盘 Cookie',
        initialCookie: initialValue,
      ),
    );
    if (!mounted || raw == null) return;

    final cleaned = BaiduDriveEngine.normalizeCookieInput(raw);
    await widget.sourceManager.storage.setBaiduCookie(cleaned);
    final info = cleaned.isEmpty
        ? null
        : await widget.sourceManager.panResolver.baidu.verifyCookie(cleaned);
    if (mounted) {
      setState(() => _baiduAccount = info);
      _toast(
        cleaned.isEmpty
            ? '已解绑百度网盘'
            : (info != null
                ? '百度验证通过：${info.nickname}'
                : 'Cookie 已保存，但未能验证账号状态，请确认 BDUSS / STOKEN 完整'),
      );
    }
  }

  Future<void> _clearBaiduTemp() async {
    try {
      final count = await widget.sourceManager.panResolver.baidu.clearTempFolder(
        widget.sourceManager.storage.baiduCookie,
      );
      _toast(
        count > 0
            ? '已清理 /Kineo_Temp 内 $count 个临时目录'
            : '/Kineo_Temp 目录已为空',
      );
    } catch (e) {
      _toast('清理失败：$e');
    }
  }

  String _formatBaiduStatusText(bool initialized, String rawCookie) {
    if (_checkingBaidu) return '正在校验账号与会员状态...';
    if (_baiduAccount != null) {
      final acc = _baiduAccount!;
      final vipLabel = acc.vipType >= 2
          ? 'SVIP 超级会员 · 自动原画极速'
          : (acc.vipType == 1
              ? 'VIP 会员 · 自动 1080P 免限速'
              : '普通免费用户 · 自动 1080P 免限速');
      final quota = acc.totalBytes > 0
          ? ' · 已用 ${formatBytes(acc.usedBytes)} / ${formatBytes(acc.totalBytes)}'
          : '';
      return '已绑定：${acc.nickname} · $vipLabel$quota';
    }
    if (initialized && rawCookie.trim().isNotEmpty) {
      return '已保存 Cookie';
    }
    return '未绑定';
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ---------------------------------------------------------------------------
  // PanSou Settings Actions
  // ---------------------------------------------------------------------------

  List<String> _parseBlacklistInput(String raw) {
    return raw
        .split(_listSplitRegExp)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  Future<void> _savePansouFromInputs() async {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return;
    final current = storage.getPansouSettings();
    final next = current.copyWith(
      apiUrl: _pansouApiUrlController.text.trim(),
      username: _pansouUserController.text.trim(),
      password: _pansouPassController.text,
      keywordBlacklist: _parseBlacklistInput(_pansouBlacklistController.text),
      prioritizeConfigured: true,
      autoCheck: true,
    );
    await widget.sourceManager.savePansouSettings(next);
    if (mounted) {
      setState(() {});
      _toast('PanSou 盘搜配置已保存');
    }
  }

  Future<void> _testPansouConnection() async {
    if (_testingPansou) return;
    final url = _pansouApiUrlController.text.trim();
    if (url.isEmpty) {
      _toast('请先填写 PanSou API 地址');
      return;
    }
    setState(() => _testingPansou = true);
    try {
      final msg = await widget.sourceManager.pansouService.healthCheck(url);
      _toast(msg);
    } catch (e) {
      _toast('连接测试失败：${e.toString().replaceFirst('PansouException: ', '')}');
    } finally {
      if (mounted) setState(() => _testingPansou = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
    final storage = widget.sourceManager.storage;
    final initialized = storage.isInitialized;
    final sites = widget.sourceManager.sites;
    final duanjuSources = widget.sourceManager.duanjuSources;
    final activeKey = widget.sourceManager.activeSite?.key ?? '';
    final lives = widget.sourceManager.liveSources;
    final viewPadding = MediaQuery.paddingOf(context);

    return Focus(
      focusNode: _settingsRootFocus,
      canRequestFocus: false,
      skipTraversal: true,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          isWide ? 36 : 16,
          22 + viewPadding.top,
          (isWide ? 36 : 16) + viewPadding.right,
          42 + viewPadding.bottom,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '影院设置',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 16),

                // 1. Subscription & Sites
                _SettingsSection(
                  title: '站源与订阅',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: KineoTvTextField(
                              key: const ValueKey('settings_sub_url_input'),
                              controller: _subUrlController,
                              decoration: InputDecoration(
                                hintText: '输入订阅或站源 URL（仅新增）',
                                prefixIcon: Icon(
                                  Icons.link_rounded,
                                  color: p.textSecondary,
                                ),
                              ),
                              onSubmitted: (_) => _importSubscription(),
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton.icon(
                            key: const ValueKey('settings_sub_import_btn'),
                            onPressed: _isImporting ? null : _importSubscription,
                            icon: _isImporting
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.download_rounded, size: 18),
                            label: const Text('导入'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _ResponsiveFourButtonBar(
                        buttons: [
                          (compact) => OutlinedButton.icon(
                                key: const ValueKey('settings_paste_json_btn'),
                                style: compact ? _compactActionBtnStyle : null,
                                onPressed: _showPasteJsonImportDialog,
                                icon: Icon(
                                  Icons.data_object_rounded,
                                  size: compact ? 15 : 17,
                                ),
                                label: Text(
                                  '粘贴JSON',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: compact
                                      ? const TextStyle(fontSize: 12)
                                      : null,
                                ),
                              ),
                          (compact) => OutlinedButton.icon(
                                key: const ValueKey('settings_add_site_btn'),
                                style: compact ? _compactActionBtnStyle : null,
                                onPressed: _showAddSiteDialog,
                                icon: Icon(
                                  Icons.add_rounded,
                                  size: compact ? 15 : 17,
                                ),
                                label: Text(
                                  '添加站源',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: compact
                                      ? const TextStyle(fontSize: 12)
                                      : null,
                                ),
                              ),
                          (compact) => OutlinedButton.icon(
                                key: const ValueKey('settings_add_duanju_btn'),
                                style: compact ? _compactActionBtnStyle : null,
                                onPressed: _showAddDuanjuDialog,
                                icon: Icon(
                                  Icons.bolt_rounded,
                                  size: compact ? 15 : 17,
                                ),
                                label: Text(
                                  '添加短剧',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: compact
                                      ? const TextStyle(fontSize: 12)
                                      : null,
                                ),
                              ),
                          (compact) => OutlinedButton.icon(
                                key: const ValueKey('settings_add_live_btn'),
                                style: compact ? _compactActionBtnStyle : null,
                                onPressed: _showAddLiveDialog,
                                icon: Icon(
                                  Icons.live_tv_rounded,
                                  size: compact ? 15 : 17,
                                ),
                                label: Text(
                                  '添加直播',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: compact
                                      ? const TextStyle(fontSize: 12)
                                      : null,
                                ),
                              ),
                        ],
                      ),
                    if (sites.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Text(
                        '已导入站源 (${sites.length})',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final site in sites)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: site.key == activeKey
                                ? p.red.withValues(alpha: p.isDark ? 0.12 : 0.08)
                                : p.surfaceElevated,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: site.key == activeKey ? p.red : p.hairline,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                site.isPanSite
                                    ? Icons.cloud_done_rounded
                                    : Icons.dns_outlined,
                                size: 18,
                                color: site.isPanSite ? p.gold : p.textSecondary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      site.name,
                                      style: TextStyle(
                                        color: p.textPrimary,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      '${site.type.name} · ${site.apiUrl}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.textMuted,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (site.key == activeKey)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.red,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text(
                                    '当前',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                )
                              else
                                TextButton(
                                  onPressed: () =>
                                      widget.sourceManager.setActiveSite(site.key),
                                  child: const Text('设为当前'),
                                ),
                              IconButton(
                                key: ValueKey(
                                  'settings_site_to_duanju_${site.key}',
                                ),
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: () async {
                                  final moved = await widget.sourceManager
                                      .moveSiteToDuanju(site.key);
                                  if (moved && mounted) {
                                    _toast('已将「${site.name}」移至短剧源');
                                  }
                                },
                                icon: Icon(
                                  Icons.bolt_rounded,
                                  size: 18,
                                  color: p.textMuted,
                                ),
                                tooltip: '移至短剧源',
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: () =>
                                    widget.sourceManager.removeSite(site.key),
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: p.textMuted,
                                ),
                                tooltip: '删除站源',
                              ),
                            ],
                          ),
                        ),
                    ],
                    if (duanjuSources.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        '短剧订阅源 (${duanjuSources.length})',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final src in duanjuSources)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: p.surfaceElevated,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: p.hairline),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                src.isPanSite
                                    ? Icons.cloud_done_rounded
                                    : Icons.bolt_rounded,
                                size: 18,
                                color: src.isPanSite ? p.gold : p.red,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      src.name,
                                      style: TextStyle(
                                        color: p.textPrimary,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      '${src.type.name} · ${src.apiUrl}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.textMuted,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                key: ValueKey(
                                  'settings_duanju_to_site_${src.key}',
                                ),
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: () async {
                                  final moved = await widget.sourceManager
                                      .moveDuanjuToSite(src.key);
                                  if (moved && mounted) {
                                    _toast('已将「${src.name}」移至普通站源');
                                  }
                                },
                                icon: Icon(
                                  Icons.dns_outlined,
                                  size: 18,
                                  color: p.textMuted,
                                ),
                                tooltip: '移至普通站源',
                              ),
                              IconButton(
                                key: ValueKey(
                                  'settings_remove_duanju_${src.key}',
                                ),
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: () => widget.sourceManager
                                    .removeDuanjuSource(src.key),
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: p.textMuted,
                                ),
                                tooltip: '删除短剧源',
                              ),
                            ],
                          ),
                        ),
                    ],
                    if (lives.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        '直播订阅源 (${lives.length})',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final live in lives)
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          tileColor: p.surfaceElevated,
                          title: Text(
                            live.name,
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 13.5,
                            ),
                          ),
                          subtitle: Text(
                            live.epgUrl.isNotEmpty
                                ? '${live.url}\nEPG: ${live.epgUrl}'
                                : live.url,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textMuted,
                              fontSize: 11.5,
                            ),
                          ),
                          trailing: IconButton(
                            onPressed: () =>
                                widget.sourceManager.removeLiveSource(live.url),
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                              color: p.textMuted,
                            ),
                          ),
                        ),
                    ],
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: KineoTvTextField(
                            controller: _defaultEpgUrlController,
                            decoration: const InputDecoration(
                              labelText: '默认 EPG 节目单',
                              hintText: 'https://epg.example.com/e.xml.gz',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton(
                          key: const ValueKey('settings_save_epg_btn'),
                          onPressed: () async {
                            await widget.sourceManager.setDefaultEpgUrl(
                              _defaultEpgUrlController.text.trim(),
                            );
                            _toast('默认 EPG 节目单地址已保存');
                          },
                          child: const Text('保存'),
                        ),
                        const SizedBox(width: 6),
                        OutlinedButton(
                          onPressed: () async {
                            await storage.clearEpgCache();
                            widget.sourceManager.epgService.clearMemoryCache();
                            _toast('已清理 EPG 节目单缓存');
                          },
                          child: const Text('清缓存'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // 2. Quark, UC & Baidu Cloud Binding
              _SettingsSection(
                title: '网盘绑定',
                child: Column(
                  children: [
                    _CloudBindCard(
                      key: const ValueKey('settings_quark_card'),
                      title: '夸克网盘',
                      statusText: _checkingQuark
                          ? '正在校验...'
                          : _quarkAccount != null
                              ? '已绑定：${_quarkAccount!.nickname}'
                                  '${_quarkAccount!.totalBytes > 0 ? ' · 已用 ${formatBytes(_quarkAccount!.usedBytes)} / ${formatBytes(_quarkAccount!.totalBytes)}' : ''}'
                              : (initialized && storage.quarkCookie.isNotEmpty
                                  ? '已保存 Cookie'
                                  : '未绑定'),
                      bound: initialized && storage.quarkCookie.isNotEmpty,
                      qrBtnKey: const ValueKey('settings_quark_qr_btn'),
                      pasteBtnKey: const ValueKey('settings_quark_paste_btn'),
                      clearBtnKey: const ValueKey('settings_quark_clear_temp_btn'),
                      onQrLogin: _showQuarkQrLoginDialog,
                      onPaste: () => _showPasteCookieDialog(isQuark: true),
                      onClear: initialized && storage.quarkCookie.isNotEmpty
                          ? () => _clearCloudTemp(isQuark: true)
                          : null,
                    ),
                    const SizedBox(height: 12),
                    _CloudBindCard(
                      key: const ValueKey('settings_uc_card'),
                      title: 'UC 网盘',
                      statusText: _checkingUc
                          ? '正在校验...'
                          : _ucAccount != null
                              ? '已绑定：${_ucAccount!.nickname}'
                                  '${_ucAccount!.totalBytes > 0 ? ' · 已用 ${formatBytes(_ucAccount!.usedBytes)} / ${formatBytes(_ucAccount!.totalBytes)}' : ''}'
                              : (initialized && storage.ucCookie.isNotEmpty
                                  ? '已保存 Cookie'
                                  : '未绑定'),
                      bound: initialized && storage.ucCookie.isNotEmpty,
                      qrBtnKey: const ValueKey('settings_uc_qr_btn'),
                      pasteBtnKey: const ValueKey('settings_uc_paste_btn'),
                      clearBtnKey: const ValueKey('settings_uc_clear_temp_btn'),
                      onQrLogin: _showUcQrLoginDialog,
                      onPaste: () => _showPasteCookieDialog(isQuark: false),
                      onClear: initialized && storage.ucCookie.isNotEmpty
                          ? () => _clearCloudTemp(isQuark: false)
                          : null,
                    ),
                    const SizedBox(height: 12),
                    _CloudBindCard(
                      key: const ValueKey('settings_baidu_card'),
                      title: '百度网盘',
                      statusText: _formatBaiduStatusText(
                        initialized,
                        initialized ? storage.baiduCookie : '',
                      ),
                      bound:
                          initialized && storage.baiduCookie.trim().isNotEmpty,
                      qrBtnKey: const ValueKey('settings_baidu_qr_btn'),
                      pasteBtnKey: const ValueKey('settings_baidu_paste_btn'),
                      clearBtnKey:
                          const ValueKey('settings_baidu_clear_temp_btn'),
                      onQrLogin: _showBaiduQrLoginDialog,
                      onPaste: _showPasteBaiduCookieDialog,
                      onClear:
                          initialized && storage.baiduCookie.trim().isNotEmpty
                              ? _clearBaiduTemp
                              : null,
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // 2.5 PanSou Cloud Search Settings
              _buildPansouSection(p: p, initialized: initialized, storage: storage),

              const SizedBox(height: 18),

              // 3. Metadata Scraper
              _SettingsSection(
                title: '剧照刮削与缓存',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _TvSwitchTile(
                      title: '启用豆瓣剧照刮削',
                      value: initialized ? storage.doubanScrapeEnabled : true,
                      onChanged: (v) async {
                        await storage.setDoubanScrapeEnabled(v);
                        if (mounted) setState(() {});
                      },
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: KineoTvTextField(
                            controller: _tmdbController,
                            decoration: const InputDecoration(
                              labelText: 'TMDB API Key（可选）',
                              hintText: '留空使用豆瓣剧照',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: () async {
                            await storage
                                .setTmdbToken(_tmdbController.text.trim());
                            _toast('TMDB 配置已保存');
                          },
                          child: const Text('保存'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '本地剧照缓存：$_metaCacheCount 条',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textSecondary,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton.icon(
                          onPressed: () async {
                            await widget.sourceManager.mediaMetaService
                                .clearAllCache();
                            if (mounted) {
                              setState(() => _metaCacheCount = 0);
                              _toast('已清空全部本地剧照缓存');
                            }
                          },
                          icon: const Icon(
                            Icons.cleaning_services_outlined,
                            size: 16,
                          ),
                          label: const Text('清缓存'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // 4. Configuration Backup & Restore
              _buildConfigBackupSection(
                p: p,
                initialized: initialized,
                storage: storage,
              ),

              const SizedBox(height: 18),

              // 5. About & GitHub Auto-Update (bottom)
              _buildAboutSection(p: p),
            ],
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildAboutSection({required KineoPalette p}) {
    final updateService = widget.sourceManager.appUpdateService;
    final updateState = updateService.state;
    final release = updateState.latestRelease;
    final publishedDate = _formatReleaseDate(release?.publishedAt);

    final Color borderColor = switch (updateState.status) {
      AppUpdateStatus.updateAvailable => p.red.withValues(alpha: 0.45),
      AppUpdateStatus.upToDate => p.success.withValues(alpha: 0.45),
      AppUpdateStatus.error => p.warning.withValues(alpha: 0.45),
      AppUpdateStatus.checking || AppUpdateStatus.idle => p.hairline,
    };

    final String statusTitle = switch (updateState.status) {
      AppUpdateStatus.checking => '正在从 GitHub 检查更新...',
      AppUpdateStatus.updateAvailable =>
        '发现新版本 ${release?.displayTag ?? ''}',
      AppUpdateStatus.upToDate => '当前已是最新版本',
      AppUpdateStatus.error => updateState.errorMessage.isNotEmpty
          ? updateState.errorMessage
          : '检查更新失败，请稍后重试',
      AppUpdateStatus.idle => '自动从 GitHub 仓库检查更新',
    };

    final String statusSubtitle = switch (updateState.status) {
      AppUpdateStatus.updateAvailable => [
          if (publishedDate.isNotEmpty) '发布于 $publishedDate',
          'GitHub: ${updateService.repoOwner}/${updateService.repoName}',
        ].join(' · '),
      AppUpdateStatus.upToDate => release != null
          ? 'GitHub 最新版本：${release.displayTag} · ${updateService.repoOwner}/${updateService.repoName}'
          : 'GitHub 仓库：${updateService.repoOwner}/${updateService.repoName}',
      AppUpdateStatus.checking ||
      AppUpdateStatus.error ||
      AppUpdateStatus.idle =>
        'GitHub 仓库：${updateService.repoOwner}/${updateService.repoName}',
    };

    final Widget statusLeading = switch (updateState.status) {
      AppUpdateStatus.checking => SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: p.red,
          ),
        ),
      AppUpdateStatus.updateAvailable => Icon(
          Icons.system_update_alt_rounded,
          size: 18,
          color: p.red,
        ),
      AppUpdateStatus.upToDate => Icon(
          Icons.check_circle_outline_rounded,
          size: 18,
          color: p.success,
        ),
      AppUpdateStatus.error => Icon(
          Icons.cloud_off_rounded,
          size: 18,
          color: p.warning,
        ),
      AppUpdateStatus.idle => Icon(
          Icons.update_rounded,
          size: 18,
          color: p.textSecondary,
        ),
    };

    return _SettingsSection(
      key: const ValueKey('settings_about_section'),
      title: '关于',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const KineoBrandMark(logoSize: 28, fontSize: 16),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(
                      updateState.currentAppLabel,
                      key: const ValueKey('settings_about_version_text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (updateState.hasUpdate && release != null)
                      Container(
                        key: const ValueKey('settings_about_new_badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: p.red,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'NEW ${release.displayTag}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            key: const ValueKey('settings_update_status_card'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: p.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: statusLeading,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        statusTitle,
                        key: const ValueKey('settings_update_status_text'),
                        style: TextStyle(
                          color: updateState.hasUpdate ? p.red : p.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        statusSubtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (updateState.hasUpdate && release != null) ...[
                FilledButton.icon(
                  key: const ValueKey('settings_about_download_btn'),
                  onPressed: () => _openExternalUrl(release.htmlUrl),
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: const Text('前往下载'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('settings_about_changelog_btn'),
                  onPressed: () => _showReleaseNotesDialog(
                    release,
                    updateState.currentVersion,
                  ),
                  icon: const Icon(Icons.article_outlined, size: 16),
                  label: const Text('更新日志'),
                ),
              ],
              OutlinedButton.icon(
                key: const ValueKey('settings_check_update_btn'),
                onPressed:
                    updateState.isChecking ? null : _checkForUpdatesManually,
                icon: updateState.isChecking
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: p.red,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded, size: 16),
                label: Text(
                  updateState.isChecking
                      ? '检查中...'
                      : (updateState.hasError
                          ? '重试检查'
                          : (updateState.hasUpdate ? '重新检查' : '检查更新')),
                ),
              ),
              OutlinedButton.icon(
                key: const ValueKey('settings_github_repo_btn'),
                onPressed: () => _openExternalUrl(updateService.repoUrl),
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('GitHub 仓库'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static final ButtonStyle _compactActionBtnStyle = OutlinedButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
    minimumSize: const Size(0, 36),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  static final ButtonStyle _compactFilledBtnStyle = FilledButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
    minimumSize: const Size(0, 36),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  Widget _buildConfigBackupSection({
    required KineoPalette p,
    required bool initialized,
    required StorageService storage,
  }) {
    final counts = ConfigBackupService.inspectCurrentStorage(storage);
    final summaryText =
        '${counts.sites} 站源 · ${counts.duanjuSources} 短剧 · ${counts.lives} 直播 · '
        '${counts.credentials} 凭据 · '
        '${counts.watchHistory} 历史 · ${counts.favorites} 收藏';

    return _SettingsSection(
      title: '配置备份与恢复',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            summaryText,
            style: TextStyle(
              color: p.textSecondary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 12),
          _ResponsiveThreeButtonBar(
            flexes: const [3, 3, 4],
            buttons: [
              (compact) => FilledButton.icon(
                    key: const ValueKey('settings_config_export_file_btn'),
                    style: compact ? _compactFilledBtnStyle : null,
                    onPressed: (!initialized || _isExportingConfig)
                        ? null
                        : _exportConfigToFile,
                    icon: _isExportingConfig
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Icon(
                            Icons.file_upload_outlined,
                            size: compact ? 15 : 17,
                          ),
                    label: Text(
                      '导出',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? const TextStyle(fontSize: 12.5) : null,
                    ),
                  ),
              (compact) => OutlinedButton.icon(
                    key: const ValueKey('settings_config_import_file_btn'),
                    style: compact ? _compactActionBtnStyle : null,
                    onPressed: (!initialized || _isImportingConfig)
                        ? null
                        : _pickAndImportConfigFile,
                    icon: _isImportingConfig
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.red,
                            ),
                          )
                        : Icon(
                            Icons.file_download_outlined,
                            size: compact ? 15 : 17,
                          ),
                    label: Text(
                      '导入',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? const TextStyle(fontSize: 12.5) : null,
                    ),
                  ),
              (compact) => OutlinedButton.icon(
                    key: const ValueKey('settings_config_lan_sync_btn'),
                    style: compact ? _compactActionBtnStyle : null,
                    onPressed: initialized ? _showLanBackupQrDialog : null,
                    icon: Icon(
                      Icons.qr_code_2_rounded,
                      size: compact ? 15 : 17,
                    ),
                    label: Text(
                      '扫码上传',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? const TextStyle(fontSize: 12.5) : null,
                    ),
                  ),
            ],
          ),
          if (_lastExportedConfigPath != null &&
              _lastExportedConfigPath!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.success.withValues(alpha: 0.45)),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.check_circle_outline_rounded,
                    size: 16,
                    color: p.success,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '最近导出：$_lastExportedConfigPath',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPansouSection({
    required KineoPalette p,
    required bool initialized,
    required StorageService storage,
  }) {
    final ps = initialized ? storage.getPansouSettings() : PansouSettings.defaults;

    return _SettingsSection(
      title: 'PanSou 盘搜配置',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TvSwitchTile(
            title: '启用 PanSou 盘搜',
            value: ps.enabled,
            onChanged: (v) async {
              await widget.sourceManager.savePansouSettings(
                ps.copyWith(
                  enabled: v,
                  prioritizeConfigured: true,
                  autoCheck: true,
                ),
              );
              if (mounted) setState(() {});
            },
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: KineoTvTextField(
                  controller: _pansouApiUrlController,
                  decoration: InputDecoration(
                    labelText: 'PanSou API 地址',
                    hintText: 'https://pansou.example.com',
                    prefixIcon: Icon(
                      Icons.cloud_outlined,
                      color: p.textSecondary,
                    ),
                  ),
                  onSubmitted: (_) => _savePansouFromInputs(),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _testingPansou ? null : _testPansouConnection,
                child: Text(_testingPansou ? '测试中...' : '测试'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _savePansouFromInputs,
                child: const Text('保存'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: KineoTvTextField(
                  controller: _pansouUserController,
                  decoration: const InputDecoration(
                    labelText: '用户名（可选）',
                  ),
                  onSubmitted: (_) => _savePansouFromInputs(),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: KineoTvTextField(
                  controller: _pansouPassController,
                  decoration: const InputDecoration(
                    labelText: '密码（可选）',
                  ),
                  onSubmitted: (_) => _savePansouFromInputs(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          KineoTvTextField(
            controller: _pansouBlacklistController,
            decoration: const InputDecoration(
              labelText: '关键词黑名单',
              hintText: '逗号分隔，如：抢先版, 枪版',
            ),
            onSubmitted: (_) => _savePansouFromInputs(),
          ),
        ],
      ),
    );
  }

}

class _TvSwitchTile extends StatelessWidget {
  const _TvSwitchTile({
    required this.title,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return KineoFocusableBox(
      onTap: () => onChanged(!value),
      builder: (_, focused, hovered) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: focused || hovered ? p.surfaceElevated : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: focused
                ? p.focusBorder
                : (hovered ? p.hairlineStrong : p.hairline),
            width: focused ? 2.0 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: focused ? p.textEmphasis : p.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 12),
            ExcludeFocus(
              child: IgnorePointer(
                child: Switch(
                  value: value,
                  onChanged: (_) {},
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    super.key,
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: p.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

/// Renders 4 action buttons as a balanced 2×2 grid on narrow mobile viewports
/// (`< 520px`) while relaxing into a natural [Wrap] on wider desktop screens.
class _ResponsiveFourButtonBar extends StatelessWidget {
  const _ResponsiveFourButtonBar({
    required this.buttons,
  });

  final List<Widget Function(bool compact)> buttons;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, constraints) {
        final compact = constraints.maxWidth < 520;
        if (compact) {
          return Column(
            children: [
              Row(
                children: [
                  Expanded(child: buttons[0](true)),
                  const SizedBox(width: 8),
                  Expanded(child: buttons[1](true)),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: buttons[2](true)),
                  const SizedBox(width: 8),
                  Expanded(child: buttons[3](true)),
                ],
              ),
            ],
          );
        }
        return Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            for (final builder in buttons) builder(false),
          ],
        );
      },
    );
  }
}

/// Renders 3 action buttons on a single clean row on narrow mobile viewports
/// (`< 520px`) while relaxing into a natural [Wrap] on wider desktop screens.
class _ResponsiveThreeButtonBar extends StatelessWidget {
  const _ResponsiveThreeButtonBar({
    required this.buttons,
    this.flexes = const [1, 1, 1],
  });

  final List<Widget Function(bool compact)> buttons;
  final List<int> flexes;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, constraints) {
        final compact = constraints.maxWidth < 520;
        if (compact) {
          return Row(
            children: [
              for (var i = 0; i < buttons.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  flex: i < flexes.length ? flexes[i] : 1,
                  child: buttons[i](true),
                ),
              ],
            ],
          );
        }
        return Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            for (final builder in buttons) builder(false),
          ],
        );
      },
    );
  }
}

class _CloudBindCard extends StatelessWidget {
  const _CloudBindCard({
    super.key,
    required this.title,
    required this.statusText,
    required this.bound,
    required this.onQrLogin,
    required this.onPaste,
    required this.onClear,
    this.qrBtnKey,
    this.pasteBtnKey,
    this.clearBtnKey,
  });

  final String title;
  final String statusText;
  final bool bound;
  final VoidCallback onQrLogin;
  final VoidCallback onPaste;
  final VoidCallback? onClear;
  final Key? qrBtnKey;
  final Key? pasteBtnKey;
  final Key? clearBtnKey;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: bound ? p.success.withValues(alpha: 0.45) : p.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                bound ? Icons.check_circle_rounded : Icons.cloud_outlined,
                color: bound ? p.success : p.textSecondary,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            statusText,
            style: TextStyle(
              color: p.textSecondary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 12),
          _ResponsiveThreeButtonBar(
            flexes: const [4, 3, 3],
            buttons: [
              (compact) => FilledButton.icon(
                    key: qrBtnKey,
                    style: compact
                        ? _SettingsPageState._compactFilledBtnStyle
                        : null,
                    onPressed: onQrLogin,
                    icon: Icon(
                      Icons.qr_code_rounded,
                      size: compact ? 15 : 17,
                    ),
                    label: Text(
                      '扫码登录',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? const TextStyle(fontSize: 12) : null,
                    ),
                  ),
              (compact) => OutlinedButton(
                    key: pasteBtnKey,
                    style: compact
                        ? _SettingsPageState._compactActionBtnStyle
                        : null,
                    onPressed: onPaste,
                    child: Text(
                      '粘贴',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? const TextStyle(fontSize: 12) : null,
                    ),
                  ),
              (compact) => OutlinedButton(
                    key: clearBtnKey,
                    style: compact
                        ? _SettingsPageState._compactActionBtnStyle
                        : null,
                    onPressed: onClear,
                    child: Text(
                      '清理',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? const TextStyle(fontSize: 12) : null,
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Official CAS QR code login modal for Quark & UC Drive with 2s auto-polling.
class _CasQrLoginDialog extends StatefulWidget {
  const _CasQrLoginDialog({
    required this.title,
    required this.pendingHint,
    required this.createSession,
    required this.pollStatus,
  });

  final String title;
  final String pendingHint;
  final Future<QuarkQrSession> Function() createSession;
  final Future<QuarkQrPollResult> Function(String token) pollStatus;

  @override
  State<_CasQrLoginDialog> createState() => _CasQrLoginDialogState();
}

class _CasQrLoginDialogState extends State<_CasQrLoginDialog> {
  QuarkQrSession? _session;
  String _statusText = '正在生成二维码...';
  bool _loading = true;
  bool _expired = false;
  bool _isPolling = false;
  bool _completed = false;
  int _sessionSeq = 0;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _initQrSession();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _initQrSession() async {
    _pollTimer?.cancel();
    final seq = ++_sessionSeq;
    setState(() {
      _loading = true;
      _expired = false;
      _completed = false;
      _isPolling = false;
      _statusText = '正在生成二维码...';
    });

    try {
      final session = await widget.createSession();
      if (!mounted || _completed || seq != _sessionSeq) return;
      setState(() {
        _session = session;
        _loading = false;
        _statusText = widget.pendingHint;
      });
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _pollStatus(),
      );
    } catch (e) {
      if (!mounted || _completed || seq != _sessionSeq) return;
      setState(() {
        _loading = false;
        _expired = true;
        _statusText = '生成二维码失败：$e';
      });
    }
  }

  Future<void> _pollStatus() async {
    final session = _session;
    if (_isPolling || _completed || session == null || !mounted) return;
    _isPolling = true;
    final seq = _sessionSeq;
    try {
      final res = await widget.pollStatus(session.token);
      if (!mounted || _completed || seq != _sessionSeq) return;

      switch (res.status) {
        case QuarkQrStatus.pending:
          setState(() => _statusText = widget.pendingHint);
        case QuarkQrStatus.scanned:
          setState(() => _statusText = '已扫码，请在手机端确认登录');
        case QuarkQrStatus.confirmed:
          _completed = true;
          _pollTimer?.cancel();
          Navigator.of(context).pop(res.cookie);
        case QuarkQrStatus.expired:
          _pollTimer?.cancel();
          setState(() {
            _expired = true;
            _statusText = '二维码已过期，请点击刷新';
          });
        case QuarkQrStatus.error:
          setState(() => _statusText = res.message);
      }
    } finally {
      _isPolling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 224,
              height: 224,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.hairline),
              ),
              alignment: Alignment.center,
              child: _loading
                  ? CircularProgressIndicator(color: p.red)
                  : (_session != null
                      ? QrImageView(
                          data: _session!.qrUrl,
                          version: QrVersions.auto,
                          size: 200,
                          backgroundColor: Colors.white,
                        )
                      : Icon(
                          Icons.error_outline_rounded,
                          color: p.red,
                          size: 48,
                        )),
            ),
            const SizedBox(height: 14),
            Text(
              _statusText,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 13.5,
              ),
            ),
            if (_expired) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _initQrSession,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('刷新二维码'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// Zero-AppKey official Baidu Passport QR login modal with 2s polling & TV D-Pad close.
class _BaiduQrLoginDialog extends StatefulWidget {
  const _BaiduQrLoginDialog({required this.baiduEngine});

  final BaiduDriveEngine baiduEngine;

  @override
  State<_BaiduQrLoginDialog> createState() => _BaiduQrLoginDialogState();
}

class _BaiduQrLoginDialogState extends State<_BaiduQrLoginDialog> {
  BaiduQrSession? _session;
  String _statusText = '正在生成百度网盘官方登录二维码...';
  bool _loading = true;
  bool _expired = false;
  bool _isPolling = false;
  bool _completed = false;
  int _sessionSeq = 0;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _initQrSession();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _initQrSession() async {
    _pollTimer?.cancel();
    final seq = ++_sessionSeq;
    setState(() {
      _loading = true;
      _expired = false;
      _completed = false;
      _isPolling = false;
      _statusText = '正在生成百度网盘官方登录二维码...';
    });

    try {
      final session = await widget.baiduEngine.createQrLoginSession();
      if (!mounted || _completed || seq != _sessionSeq) return;
      setState(() {
        _session = session;
        _loading = false;
        _statusText = '请使用手机百度 / 百度网盘 App 扫描下方二维码';
      });
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _pollStatus(),
      );
    } catch (e) {
      if (!mounted || _completed || seq != _sessionSeq) return;
      setState(() {
        _loading = false;
        _expired = true;
        _statusText = '生成二维码失败：$e';
      });
    }
  }

  Future<void> _pollStatus() async {
    final session = _session;
    if (_isPolling || _completed || session == null || !mounted) return;
    _isPolling = true;
    final seq = _sessionSeq;
    try {
      final res = await widget.baiduEngine.pollQrLogin(session);
      if (!mounted || _completed || seq != _sessionSeq) return;

      switch (res.status) {
        case BaiduQrStatus.pending:
          setState(() => _statusText = '请使用手机百度 / 百度网盘 App 扫描下方二维码');
        case BaiduQrStatus.scanned:
          setState(() => _statusText = '已扫码，请在手机端点击「确认登录」');
        case BaiduQrStatus.confirmed:
          _completed = true;
          _pollTimer?.cancel();
          Navigator.of(context).pop(res.cookie);
        case BaiduQrStatus.expired:
          _pollTimer?.cancel();
          setState(() {
            _expired = true;
            _statusText = '二维码已过期，请点击刷新重新生成';
          });
        case BaiduQrStatus.error:
          setState(() => _statusText = res.message);
      }
    } finally {
      _isPolling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
        const SingleActivator(LogicalKeyboardKey.browserBack): () =>
            Navigator.of(context).pop(),
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            Navigator.of(context).pop(),
        const SingleActivator(LogicalKeyboardKey.select): () =>
            Navigator.of(context).pop(),
      },
      child: AlertDialog(
        title: const Text('百度网盘官方扫码登录（零 AppKey）'),
        content: SizedBox(
          width: 300,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 224,
                height: 224,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: p.hairline),
                ),
                alignment: Alignment.center,
                child: _loading
                    ? CircularProgressIndicator(color: p.red)
                    : (_session != null
                        ? Image.network(
                            _session!.qrImageUrl,
                            width: 200,
                            height: 200,
                            cacheWidth:
                                (200 * MediaQuery.devicePixelRatioOf(context))
                                    .round()
                                    .clamp(200, 600),
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => Icon(
                              Icons.qr_code_2_rounded,
                              color: p.red,
                              size: 64,
                            ),
                          )
                        : Icon(
                            Icons.error_outline_rounded,
                            color: p.red,
                            size: 48,
                          )),
              ),
              const SizedBox(height: 14),
              Text(
                _statusText,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 13.5,
                ),
              ),
              if (_expired) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _initQrSession,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const Text('刷新二维码'),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

bool _isValidHttpUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

class _AddSiteDialog extends StatefulWidget {
  const _AddSiteDialog({this.isDuanju = false});

  final bool isDuanju;

  @override
  State<_AddSiteDialog> createState() => _AddSiteDialogState();
}

class _AddSiteDialogState extends State<_AddSiteDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _danmakuCtrl = TextEditingController();
  late SiteType _selectedType =
      widget.isDuanju ? SiteType.cmsJson : SiteType.panHtml;
  String _errorText = '';
  String _danmakuError = '';

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _danmakuCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _urlCtrl.text.trim();
    if (!_isValidHttpUrl(url)) {
      setState(() => _errorText = '请输入有效的 http:// 或 https:// 地址');
      return;
    }
    final danmakuUrl = _danmakuCtrl.text.trim();
    final lowerDanmaku = danmakuUrl.toLowerCase();
    if (danmakuUrl.isNotEmpty &&
        !lowerDanmaku.startsWith('http://') &&
        !lowerDanmaku.startsWith('https://') &&
        !danmakuUrl.startsWith('/')) {
      setState(() => _danmakuError = '请输入 http(s):// 或相对路径模板（可留空）');
      return;
    }
    Navigator.of(context).pop((
      name: _nameCtrl.text.trim(),
      url: url,
      type: _selectedType,
      danmakuUrl: danmakuUrl,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isDuanju = widget.isDuanju;
    final typeChoices = isDuanju
        ? const [
            (SiteType.cmsJson, '苹果 CMS JSON'),
            (SiteType.cmsXml, '苹果 CMS XML'),
            (SiteType.panHtml, '网盘目录站 (panHtml)'),
          ]
        : const [
            (SiteType.panHtml, '网盘目录站 (panHtml)'),
            (SiteType.cmsJson, '苹果 CMS JSON'),
            (SiteType.cmsXml, '苹果 CMS XML'),
          ];
    return AlertDialog(
      title: Text(isDuanju ? '添加短剧源' : '手动添加站源'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const ValueKey('add_site_name_input'),
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: isDuanju ? '短剧源名称' : '站源名称',
                  hintText: isDuanju ? '例如：红果短剧' : '例如：我的 4K 网盘站',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('add_site_url_input'),
                controller: _urlCtrl,
                decoration: InputDecoration(
                  labelText: isDuanju ? '短剧源地址 / API URL' : '站源地址 / API URL',
                  hintText: 'https://...',
                  errorText: _errorText.isNotEmpty ? _errorText : null,
                ),
                onChanged: (_) {
                  if (_errorText.isNotEmpty) setState(() => _errorText = '');
                },
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('add_site_danmaku_input'),
                controller: _danmakuCtrl,
                decoration: InputDecoration(
                  labelText: '弹幕接口 / 模板（可选）',
                  hintText: 'https://.../danmaku/{vodId}/{playId}.xml 或 ?url={playUrl}',
                  errorText: _danmakuError.isNotEmpty ? _danmakuError : null,
                ),
                onChanged: (_) {
                  if (_danmakuError.isNotEmpty) {
                    setState(() => _danmakuError = '');
                  }
                },
              ),
              const SizedBox(height: 14),
              Text(
                '解析类型',
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final entry in typeChoices)
                    ChoiceChip(
                      label: Text(entry.$2),
                      selected: _selectedType == entry.$1,
                      selectedColor: p.red,
                      backgroundColor: p.surfaceElevated,
                      labelStyle: TextStyle(
                        color: _selectedType == entry.$1
                            ? Colors.white
                            : p.textPrimary,
                        fontSize: 12,
                      ),
                      onSelected: (_) => setState(() => _selectedType = entry.$1),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('add_site_submit_btn'),
          onPressed: _submit,
          child: const Text('添加'),
        ),
      ],
    );
  }
}

class _AddLiveDialog extends StatefulWidget {
  const _AddLiveDialog();

  @override
  State<_AddLiveDialog> createState() => _AddLiveDialogState();
}

class _AddLiveDialogState extends State<_AddLiveDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _epgCtrl = TextEditingController();
  String _errorText = '';

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _epgCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _urlCtrl.text.trim();
    if (!_isValidHttpUrl(url)) {
      setState(() => _errorText = '请输入有效的 http:// 或 https:// 直播地址');
      return;
    }
    final epgUrl = _epgCtrl.text.trim();
    if (epgUrl.isNotEmpty && !_isValidHttpUrl(epgUrl)) {
      setState(() => _errorText = 'EPG 地址需以 http:// 或 https:// 开头');
      return;
    }
    Navigator.of(context).pop(
      (name: _nameCtrl.text.trim(), url: url, epgUrl: epgUrl),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('添加直播源 (M3U / TXT)'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: '名称',
                hintText: '例如：高清直播源',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlCtrl,
              decoration: InputDecoration(
                labelText: 'M3U 或 #genre# TXT 地址',
                hintText: 'https://...',
                errorText: _errorText.isNotEmpty ? _errorText : null,
              ),
              onChanged: (_) {
                if (_errorText.isNotEmpty) setState(() => _errorText = '');
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _epgCtrl,
              decoration: const InputDecoration(
                labelText: '可选 XMLTV / .xml.gz 节目单地址',
                hintText: '留空则自动读取 M3U x-tvg-url 或全局默认 EPG',
              ),
              onChanged: (_) {
                if (_errorText.isNotEmpty) setState(() => _errorText = '');
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _PasteCookieDialog extends StatefulWidget {
  const _PasteCookieDialog({
    required this.title,
    required this.initialCookie,
  });

  final String title;
  final String initialCookie;

  @override
  State<_PasteCookieDialog> createState() => _PasteCookieDialogState();
}

class _PasteCookieDialogState extends State<_PasteCookieDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialCookie);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 460,
        child: TextField(
          controller: _ctrl,
          maxLines: 5,
          decoration: const InputDecoration(
            hintText: '粘贴完整的网页端 Cookie 字符串...',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text),
          child: const Text('校验并保存'),
        ),
      ],
    );
  }
}

/// Ephemeral LAN QR backup upload modal: starts [LanPushServer] on open and
/// strictly stops it on close / dispose so zero ports stay open when idle.
class _LanBackupQrDialog extends StatefulWidget {
  const _LanBackupQrDialog({
    required this.sourceManager,
    required this.onBackupApplied,
  });

  final SourceManager sourceManager;
  final void Function(LanPushResult result) onBackupApplied;

  @override
  State<_LanBackupQrDialog> createState() => _LanBackupQrDialogState();
}

class _LanBackupQrDialogState extends State<_LanBackupQrDialog> {
  late final LanPushServer _server;
  String? _uploadUrl;
  bool _starting = true;
  bool _lastOk = false;
  String _statusText = '正在启动局域网服务...';

  @override
  void initState() {
    super.initState();
    _server = LanPushServer(
      onPush: _handleIncomingBackup,
      onExportConfig: ({
        required bool includeCredentials,
        required bool includeUserData,
      }) async {
        return widget.sourceManager.configBackupService.exportJson(
          widget.sourceManager.storage,
          options: ConfigExportOptions(
            includeCredentials: includeCredentials,
            includeUserData: includeUserData,
          ),
        );
      },
    );
    _startServer();
  }

  @override
  void dispose() {
    unawaited(_server.stop());
    super.dispose();
  }

  Future<void> _startServer() async {
    try {
      final baseUrl = await _server.start();
      if (!mounted) {
        await _server.stop();
        return;
      }
      setState(() {
        _uploadUrl = baseUrl;
        _starting = false;
        _statusText = '同 Wi-Fi 扫码即可上传或下载配置文件';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _statusText = '服务启动失败：$e';
      });
    }
  }

  Future<LanPushResult> _handleIncomingBackup(LanPushPayload payload) async {
    if (mounted) {
      setState(() {
        _lastOk = false;
        _statusText = '正在恢复配置...';
      });
    }
    final result = await LanPushServer.applyPayloadToSourceManager(
      widget.sourceManager,
      payload,
    );
    if (mounted) {
      setState(() {
        _lastOk = result.ok;
        _statusText = result.ok ? '已恢复：${result.message}' : '恢复失败：${result.message}';
      });
      widget.onBackupApplied(result);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final url = _uploadUrl;

    return AlertDialog(
      backgroundColor: p.surface,
      title: Row(
        children: [
          Icon(Icons.qr_code_2_rounded, color: p.red, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '扫码上传配置',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 224,
                height: 224,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: p.hairline),
                ),
                alignment: Alignment.center,
                child: _starting
                    ? CircularProgressIndicator(color: p.red)
                    : (url != null
                        ? QrImageView(
                            data: url,
                            version: QrVersions.auto,
                            size: 200,
                            backgroundColor: Colors.white,
                          )
                        : Icon(
                            Icons.wifi_off_rounded,
                            color: p.red,
                            size: 48,
                          )),
              ),
              if (url != null) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.hairline),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          url,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: '复制地址',
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: url));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已复制地址')),
                          );
                        },
                        icon: Icon(
                          Icons.copy_rounded,
                          size: 16,
                          color: p.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: _lastOk
                      ? p.success.withValues(alpha: 0.14)
                      : p.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _lastOk
                        ? p.success.withValues(alpha: 0.45)
                        : p.hairline,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _lastOk
                          ? Icons.check_circle_rounded
                          : Icons.cell_tower_rounded,
                      size: 18,
                      color: _lastOk ? p.success : p.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _statusText,
                        style: TextStyle(
                          color: _lastOk ? p.success : p.textSecondary,
                          fontSize: 12.5,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// Standalone StatefulWidget modal for pasting full subscription JSON text
/// (e.g. `kineo_sources.json` or Base64 TVBox config) with self-managed controller.
class _PasteJsonImportDialog extends StatefulWidget {
  const _PasteJsonImportDialog();

  @override
  State<_PasteJsonImportDialog> createState() => _PasteJsonImportDialogState();
}

class _PasteJsonImportDialogState extends State<_PasteJsonImportDialog> {
  final TextEditingController _ctrl = TextEditingController();
  String _errorText = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      setState(() => _errorText = '请先粘贴 JSON 配置内容');
      return;
    }
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return AlertDialog(
      backgroundColor: p.surface,
      title: const Text('粘贴 JSON 导入'),
      content: SizedBox(
        width: 520,
        child: TextField(
          controller: _ctrl,
          maxLines: 10,
          style: const TextStyle(fontSize: 12.5, height: 1.4),
          decoration: InputDecoration(
            hintText:
                '{\n  "sites": [ ... ],\n  "duanjuSources": [ ... ],\n  "lives": [ ... ]\n}',
            errorText: _errorText.isNotEmpty ? _errorText : null,
          ),
          onChanged: (_) {
            if (_errorText.isNotEmpty) setState(() => _errorText = '');
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.file_download_done_rounded, size: 18),
          label: const Text('导入'),
        ),
      ],
    );
  }
}

/// Clean file-based configuration import confirmation modal showing the parsed
/// summary and Merge vs Replace selection after picking a `.json` config file.
class _ConfigImportConfirmDialog extends StatefulWidget {
  const _ConfigImportConfirmDialog({
    required this.bundle,
    required this.sourceLabel,
  });

  final ConfigBackupBundle bundle;
  final String sourceLabel;

  @override
  State<_ConfigImportConfirmDialog> createState() =>
      _ConfigImportConfirmDialogState();
}

class _ConfigImportConfirmDialogState
    extends State<_ConfigImportConfirmDialog> {
  ConfigImportMode _mode = ConfigImportMode.merge;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final summary = widget.bundle.summary;

    return AlertDialog(
      backgroundColor: p.surface,
      title: Row(
        children: [
          Icon(Icons.settings_backup_restore_rounded, color: p.red, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '确认导入配置',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                key: const ValueKey('config_import_preview_card'),
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: p.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: p.success.withValues(alpha: 0.45),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: (summary.isLegacySubscriptionOnly
                                    ? p.gold
                                    : p.success)
                                .withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            summary.isLegacySubscriptionOnly
                                ? '兼容订阅 JSON'
                                : 'Kineo 配置备份 v${summary.schemaVersion}',
                            style: TextStyle(
                              color: summary.isLegacySubscriptionOnly
                                  ? p.gold
                                  : p.success,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (widget.sourceLabel.isNotEmpty)
                          Text(
                            widget.sourceLabel,
                            style: TextStyle(
                              color: p.textMuted,
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      summary.toCompactSummary(),
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                    if (summary.exportedAt.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        '导出时间：${summary.exportedAt}',
                        style: TextStyle(
                          color: p.textMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                    if (summary.warnings.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      for (final w in summary.warnings)
                        Text(
                          '提示：$w',
                          style: TextStyle(
                            color: p.gold,
                            fontSize: 11.5,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '导入方式',
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  KineoFocusPill(
                    key: const ValueKey('config_import_mode_merge'),
                    label: '合并导入',
                    selected: _mode == ConfigImportMode.merge,
                    showSelectedCheck: true,
                    fontSize: 12,
                    borderRadius: 10,
                    backgroundColor: p.surfaceElevated,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    onSelect: () =>
                        setState(() => _mode = ConfigImportMode.merge),
                  ),
                  KineoFocusPill(
                    key: const ValueKey('config_import_mode_replace'),
                    label: '覆盖导入',
                    selected: _mode == ConfigImportMode.replace,
                    showSelectedCheck: true,
                    fontSize: 12,
                    borderRadius: 10,
                    backgroundColor: p.surfaceElevated,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    onSelect: () =>
                        setState(() => _mode = ConfigImportMode.replace),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          key: const ValueKey('config_import_apply_btn'),
          onPressed: () => Navigator.of(context).pop(_mode),
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('确认导入'),
        ),
      ],
    );
  }
}
