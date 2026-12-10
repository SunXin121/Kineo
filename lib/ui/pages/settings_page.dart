import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/cloud/baidu_drive.dart';
import '../../core/cloud/quark_drive.dart';
import '../../core/danmaku/danmaku_models.dart';
import '../../core/danmaku/danmaku_service.dart';
import '../../core/models/site_config.dart';
import '../../core/pansou/pansou_models.dart';
import '../../core/player/m3u8_ad_filter.dart';
import '../../core/sources/lan_push_server.dart';
import '../../core/sources/source_manager.dart';
import '../../core/storage/config_backup_service.dart';
import '../../core/storage/storage_service.dart';
import '../theme/kineo_theme.dart';
import '../widgets/danmaku_panel.dart';
import '../widgets/tv_focusable.dart';

/// Complete Cinema Settings Page:
/// 1. Subscription import, custom site creation (`panHtml`/`cmsJson`/`cmsXml`),
///    site & live source management.
/// 2. Quark Drive official QR login (`qr_flutter` + 2s auto-polling), manual
///    Cookie binding, UC Drive Cookie binding, and `/Kineo_Temp` cleanup.
/// 3. Keyless Douban & optional TMDB metadata scraper settings & cache stats.
/// 4. Native `libmpv` playback preferences & Kineo v1.0.0 about card.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.sourceManager,
  });

  final SourceManager sourceManager;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _subUrlController = TextEditingController();
  final TextEditingController _tmdbController = TextEditingController();
  final TextEditingController _danmakuApiBaseController =
      TextEditingController();
  final TextEditingController _danmakuApiTokenController =
      TextEditingController();
  final TextEditingController _pansouApiUrlController = TextEditingController();
  final TextEditingController _pansouUserController = TextEditingController();
  final TextEditingController _pansouPassController = TextEditingController();
  final TextEditingController _pansouBlacklistController =
      TextEditingController();
  final TextEditingController _defaultEpgUrlController =
      TextEditingController();
  final TextEditingController _adFilterKeywordsController =
      TextEditingController();
  final FocusNode _settingsRootFocus = FocusNode(debugLabel: 'SettingsRoot');

  bool _isImporting = false;
  bool _isExportingConfig = false;
  bool _isImportingConfig = false;
  bool _backupIncludeCredentials = true;
  bool _backupIncludeUserData = true;
  String? _lastExportedConfigPath;
  bool _testingDanmaku = false;
  bool _testingPansou = false;
  CloudAccountInfo? _quarkAccount;
  CloudAccountInfo? _ucAccount;
  CloudAccountInfo? _baiduAccount;
  bool _checkingQuark = false;
  bool _checkingUc = false;
  bool _checkingBaidu = false;
  int _metaCacheCount = 0;
  DanmakuCacheStats _danmakuCacheStats =
      const DanmakuCacheStats(count: 0, totalBytes: 0);

  @override
  void initState() {
    super.initState();
    final storage = widget.sourceManager.storage;
    if (storage.isInitialized) {
      _syncControllersFromStorage();
      _loadAsyncStatuses();
    }
    widget.sourceManager.addListener(_onManagerChanged);
    FocusManager.instance.addListener(_onGlobalFocusChanged);
  }

  void _syncControllersFromStorage() {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return;
    _subUrlController.text = storage.subscriptionUrl;
    _tmdbController.text = storage.tmdbToken;
    final dm = storage.getDanmakuSettings();
    _danmakuApiBaseController.text = dm.apiBase;
    _danmakuApiTokenController.text = dm.apiToken;
    final ps = storage.getPansouSettings();
    _pansouApiUrlController.text = ps.apiUrl;
    _pansouUserController.text = ps.username;
    _pansouPassController.text = ps.password;
    _pansouBlacklistController.text = ps.keywordBlacklist.join(', ');
    _defaultEpgUrlController.text = storage.defaultEpgUrl;
    _adFilterKeywordsController.text =
        storage.getAdFilterConfig().customKeywords.join(', ');
    if (storage.quarkCookie.trim().isEmpty) _quarkAccount = null;
    if (storage.ucCookie.trim().isEmpty) _ucAccount = null;
    if (storage.baiduCookie.trim().isEmpty) _baiduAccount = null;
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onGlobalFocusChanged);
    widget.sourceManager.removeListener(_onManagerChanged);
    _settingsRootFocus.dispose();
    _subUrlController.dispose();
    _tmdbController.dispose();
    _danmakuApiBaseController.dispose();
    _danmakuApiTokenController.dispose();
    _pansouApiUrlController.dispose();
    _pansouUserController.dispose();
    _pansouPassController.dispose();
    _pansouBlacklistController.dispose();
    _defaultEpgUrlController.dispose();
    _adFilterKeywordsController.dispose();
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

  Future<void> _loadAsyncStatuses() async {
    final storage = widget.sourceManager.storage;
    final count = await widget.sourceManager.mediaMetaService.getDiskCacheCount();
    final dmStats = await storage.getDanmakuCacheStats();
    if (!mounted) return;
    setState(() {
      _metaCacheCount = count;
      _danmakuCacheStats = dmStats;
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
      final msg =
          '导入 ${res.sites.length} 个跨平台站源，已跳过 ${res.skippedJarCount} 个安卓 .jar 站源'
          '${res.lives.isNotEmpty ? '，同步 ${res.lives.length} 个直播源' : ''}';
      _toast(msg);
      if (res.sites.isNotEmpty) {
        unawaited(widget.sourceManager.loadHome(forceRefresh: true));
      }
    } catch (e) {
      if (mounted) _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  Future<void> _showAddSiteDialog() async {
    final result = await showDialog<({String name, String url, SiteType type})>(
      context: context,
      builder: (_) => const _AddSiteDialog(),
    );
    if (!mounted || result == null) return;

    final site = widget.sourceManager.subscriptionLoader.buildCustomSite(
      name: result.name.isNotEmpty ? result.name : result.url,
      apiUrl: result.url,
      type: result.type,
    );
    await widget.sourceManager.addCustomSite(site);
    await widget.sourceManager.setActiveSite(site.key);
    _toast('已添加站源「${site.name}」');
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

  Future<void> _showLanPushQrDialog({String initialTabHash = ''}) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _LanPushQrDialog(
        sourceManager: widget.sourceManager,
        initialTabHash: initialTabHash,
        onPushApplied: (payload, result) {
          if (!mounted || !result.ok) return;
          final storage = widget.sourceManager.storage;
          if (payload.type == LanPushType.fullConfig ||
              payload.type == LanPushType.subscriptionJson) {
            _syncControllersFromStorage();
            unawaited(_loadAsyncStatuses());
          } else if (payload.type == LanPushType.subscriptionUrl) {
            _subUrlController.text = storage.subscriptionUrl;
          } else if (payload.type == LanPushType.tmdbToken) {
            _tmdbController.text = storage.tmdbToken;
          } else if (payload.type == LanPushType.quarkCookie ||
              payload.type == LanPushType.ucCookie ||
              payload.type == LanPushType.baiduCookie) {
            unawaited(_loadAsyncStatuses());
          }
          setState(() {});
          _toast('扫码推送成功：${result.message}');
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
        await _openConfigImportDialog(
          initialBundle: bundle,
          initialRawText: trimmed,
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
      if (res.sites.isEmpty && res.lives.isEmpty) {
        _toast('导入失败：JSON 中未识别到有效站源或直播源');
        return;
      }
      await widget.sourceManager.applySubscriptionResult(res);
      if (!mounted) return;
      if (res.sites.isNotEmpty) {
        unawaited(widget.sourceManager.loadHome(forceRefresh: true));
      }
      final skipNote =
          res.skippedJarCount > 0 ? '（已跳过 ${res.skippedJarCount} 个安卓 .jar 站源）' : '';
      _toast('已导入 ${res.sites.length} 个站源、${res.lives.length} 个直播源$skipNote');
    } catch (e) {
      if (mounted) _toast('JSON 导入失败：$e');
    }
  }

  // ---------------------------------------------------------------------------
  // One-Click Configuration Export & Import Actions
  // ---------------------------------------------------------------------------

  ConfigExportOptions get _currentExportOptions => ConfigExportOptions(
        includeCredentials: _backupIncludeCredentials,
        includeUserData: _backupIncludeUserData,
        prettyPrint: true,
      );

  Future<void> _exportConfigToFile() async {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized || _isExportingConfig) return;
    setState(() => _isExportingConfig = true);
    try {
      final file = await widget.sourceManager.configBackupService.exportToFile(
        storage,
        options: _currentExportOptions,
      );
      if (!mounted) return;
      setState(() => _lastExportedConfigPath = file.path);
      final credNote = _backupIncludeCredentials ? '含网盘凭据' : '不含网盘凭据';
      _toast('配置已导出（$credNote）：${file.path}');
    } catch (e) {
      if (mounted) _toast('导出配置文件失败：$e');
    } finally {
      if (mounted) setState(() => _isExportingConfig = false);
    }
  }

  Future<void> _exportConfigToClipboard() async {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return;
    try {
      final jsonStr = widget.sourceManager.configBackupService.exportJson(
        storage,
        options: _currentExportOptions,
      );
      await Clipboard.setData(ClipboardData(text: jsonStr));
      if (!mounted) return;
      final counts = ConfigBackupService.inspectCurrentStorage(storage);
      final credNote = _backupIncludeCredentials ? '含网盘凭据' : '已脱敏';
      _toast(
        '已一键复制配置到剪贴板（${counts.sites} 站源 · ${counts.lives} 直播 · $credNote）',
      );
    } catch (e) {
      if (mounted) _toast('复制配置失败：$e');
    }
  }

  Future<void> _importConfigFromClipboard() async {
    if (_isImportingConfig) return;
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final raw = clip?.text?.trim() ?? '';
      if (!mounted) return;
      if (raw.isEmpty) {
        _toast('剪贴板为空，可先复制配置或在下方选择本地备份文件');
        await _openConfigImportDialog();
        return;
      }
      final bundle = widget.sourceManager.configBackupService.parseBackupText(
        raw,
        subscriptionLoader: widget.sourceManager.subscriptionLoader,
      );
      await _openConfigImportDialog(
        initialBundle: bundle,
        initialRawText: raw,
      );
    } catch (e) {
      if (!mounted) return;
      _toast(
        '剪贴板配置解析失败：${e.toString().replaceFirst('FormatException: ', '')}',
      );
    }
  }

  Future<void> _openConfigImportDialog({
    ConfigBackupBundle? initialBundle,
    String initialRawText = '',
  }) async {
    if (_isImportingConfig) return;
    final selection =
        await showDialog<({ConfigBackupBundle bundle, ConfigImportOptions options})>(
      context: context,
      builder: (_) => _ConfigImportDialog(
        sourceManager: widget.sourceManager,
        initialBundle: initialBundle,
        initialRawText: initialRawText,
      ),
    );
    if (!mounted || selection == null) return;

    setState(() => _isImportingConfig = true);
    try {
      final result = await widget.sourceManager.configBackupService.applyBackup(
        widget.sourceManager,
        selection.bundle,
        options: ConfigImportOptions(
          mode: selection.options.mode,
          importCredentials: selection.options.importCredentials,
          importUserData: selection.options.importUserData,
          refreshHome: (selection.bundle.sites?.isNotEmpty ?? false),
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
      builder: (_) => _QuarkQrLoginDialog(
        quarkEngine: widget.sourceManager.panResolver.quark,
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
      return '已保存 Cookie（点击刷新或重新绑定）';
    }
    return '未绑定 · 零 AppKey 扫码 / 粘贴 Cookie（SVIP 原画 + 普通号免限速 1080P）';
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ---------------------------------------------------------------------------
  // Danmaku & PanSou Settings Actions
  // ---------------------------------------------------------------------------

  Future<void> _saveDanmakuDraft(DanmakuSettings next) async {
    await widget.sourceManager.saveDanmakuSettings(next);
    if (mounted) setState(() {});
  }

  Future<void> _testDanmakuConnection() async {
    if (_testingDanmaku) return;
    final storage = widget.sourceManager.storage;
    final current = storage.isInitialized
        ? storage.getDanmakuSettings()
        : DanmakuSettings.defaults;
    final draft = current.copyWith(
      apiBase: _danmakuApiBaseController.text.trim(),
      apiToken: _danmakuApiTokenController.text.trim(),
    );
    setState(() => _testingDanmaku = true);
    try {
      final msg =
          await widget.sourceManager.danmakuService.testConnection(draft);
      _toast(msg);
    } catch (e) {
      _toast('弹幕源测试失败：${DanmakuService.formatError(e)}');
    } finally {
      if (mounted) setState(() => _testingDanmaku = false);
    }
  }

  Future<void> _clearDanmakuCache() async {
    final removed =
        await widget.sourceManager.storage.clearDanmakuCache(expiredOnly: false);
    widget.sourceManager.danmakuService.clearMemoryCache();
    final stats = await widget.sourceManager.storage.getDanmakuCacheStats();
    if (!mounted) return;
    setState(() => _danmakuCacheStats = stats);
    _toast(removed > 0 ? '已清空 $removed 集弹幕缓存' : '本地弹幕缓存已为空');
  }

  void _openDanmakuFiltersModal() {
    final p = context.kineo;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      builder: (_) => DanmakuPanelSheet(
        danmakuService: widget.sourceManager.danmakuService,
        mediaTitle: '',
        fileName: '',
        year: '',
        episodeIndex: 0,
        episodeNumber: null,
        seasonNumber: null,
        totalFiles: 1,
        mediaKey: '',
        durationSec: null,
        loadedInfo: null,
        isMatching: false,
        visible: true,
        statusNote: '',
        initialSubTab: 1,
        onDanmakuLoaded: (_) {},
        onToggleVisible: () {},
        onFiltersUpdated: () async {
          if (mounted) setState(() {});
        },
      ),
    );
  }

  List<String> _parseBlacklistInput(String raw) {
    return raw
        .split(RegExp(r'[\r\n,，]+'))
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
    final activeKey = widget.sourceManager.activeSite?.key ?? '';
    final lives = widget.sourceManager.liveSources;
    final currentThemeMode = widget.sourceManager.themeMode;

    final quarkBound = initialized && storage.quarkCookie.trim().isNotEmpty;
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

                // 0. Top TV / Quick Actions card (first D-Pad focus landing target!)
                _buildTvQuickActionsCard(
                  p: p,
                  quarkBound: quarkBound,
                  quarkAccount: _quarkAccount,
                ),
                const SizedBox(height: 18),

                // 0.5 Appearance / Theme Mode Switcher
                _buildThemeSection(
                  p: p,
                  currentThemeMode: currentThemeMode,
                ),
                const SizedBox(height: 18),

                // 0.8 One-Click Configuration Import / Export
                _buildConfigBackupSection(
                  p: p,
                  initialized: initialized,
                  storage: storage,
                ),
                const SizedBox(height: 18),

                // 1. Subscription & Sites
                _SettingsSection(
                  title: '站源与订阅',
                  subtitle: '支持 TVBox JSON 订阅、网盘目录站 (panHtml) 与苹果 CMS JSON/XML',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: KineoTvTextField(
                              controller: _subUrlController,
                              decoration: InputDecoration(
                                hintText: '输入 TVBox JSON 订阅 URL 或单站地址（按确定编辑）',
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
                          label: const Text('一键导入'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: _showLanPushQrDialog,
                          icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                          label: const Text('手机扫码推送（TV 推荐）'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _showPasteJsonImportDialog,
                          icon: const Icon(Icons.data_object_rounded, size: 18),
                          label: const Text('粘贴 JSON 导入'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _showAddSiteDialog,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('手动添加站源'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _showAddLiveDialog,
                          icon: const Icon(Icons.live_tv_rounded, size: 18),
                          label: const Text('添加直播 M3U / TXT'),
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
                              labelText: '默认直播 EPG 节目单 (XMLTV / .xml.gz)',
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
                title: '网盘绑定 (夸克 / UC / 百度)',
                subtitle: '夸克 / UC 自动转存 /Kineo_Temp 原画；百度零 AppKey 扫码双通道（SVIP 原画 / 普通 1080P）',
                child: Column(
                  children: [
                    _CloudBindCard(
                      title: '夸克网盘 (Quark)',
                      statusText: _checkingQuark
                          ? '正在校验账号状态...'
                          : _quarkAccount != null
                              ? '已绑定：${_quarkAccount!.nickname}'
                                  '${_quarkAccount!.totalBytes > 0 ? ' · 已用 ${formatBytes(_quarkAccount!.usedBytes)} / ${formatBytes(_quarkAccount!.totalBytes)}' : ''}'
                              : (initialized && storage.quarkCookie.isNotEmpty
                                  ? '已保存 Cookie（点击刷新或重新绑定）'
                                  : '未绑定 · 扫码即享 4K 原画秒播'),
                      bound: initialized && storage.quarkCookie.isNotEmpty,
                      actions: [
                        FilledButton.icon(
                          onPressed: _showQuarkQrLoginDialog,
                          icon: const Icon(Icons.qr_code_rounded, size: 18),
                          label: const Text('扫码登录'),
                        ),
                        OutlinedButton(
                          onPressed: () =>
                              _showPasteCookieDialog(isQuark: true),
                          child: const Text('手动粘贴 Cookie'),
                        ),
                        if (initialized && storage.quarkCookie.isNotEmpty)
                          OutlinedButton(
                            onPressed: () => _clearCloudTemp(isQuark: true),
                            child: const Text('清理 /Kineo_Temp'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _CloudBindCard(
                      title: 'UC 网盘 (drive.uc.cn)',
                      statusText: _checkingUc
                          ? '正在校验账号状态...'
                          : _ucAccount != null
                              ? '已绑定：${_ucAccount!.nickname}'
                                  '${_ucAccount!.totalBytes > 0 ? ' · 已用 ${formatBytes(_ucAccount!.usedBytes)} / ${formatBytes(_ucAccount!.totalBytes)}' : ''}'
                              : (initialized && storage.ucCookie.isNotEmpty
                                  ? '已保存 Cookie'
                                  : '未绑定 · 支持 UC 分享链接原画直链'),
                      bound: initialized && storage.ucCookie.isNotEmpty,
                      actions: [
                        OutlinedButton.icon(
                          onPressed: () =>
                              _showPasteCookieDialog(isQuark: false),
                          icon: const Icon(Icons.key_rounded, size: 17),
                          label: const Text('手动粘贴 Cookie'),
                        ),
                        if (initialized && storage.ucCookie.isNotEmpty)
                          OutlinedButton(
                            onPressed: () => _clearCloudTemp(isQuark: false),
                            child: const Text('清理 /Kineo_Temp'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _CloudBindCard(
                      key: const ValueKey('settings_baidu_card'),
                      title: '百度网盘 (pan.baidu.com)',
                      statusText: _formatBaiduStatusText(
                        initialized,
                        initialized ? storage.baiduCookie : '',
                      ),
                      bound:
                          initialized && storage.baiduCookie.trim().isNotEmpty,
                      actions: [
                        FilledButton.icon(
                          key: const ValueKey('settings_baidu_qr_btn'),
                          onPressed: _showBaiduQrLoginDialog,
                          icon: const Icon(Icons.qr_code_rounded, size: 18),
                          label: const Text('百度官方扫码'),
                        ),
                        OutlinedButton(
                          key: const ValueKey('settings_baidu_paste_btn'),
                          onPressed: _showPasteBaiduCookieDialog,
                          child: const Text('粘贴 Cookie'),
                        ),
                        if (initialized && storage.baiduCookie.trim().isNotEmpty)
                          OutlinedButton(
                            key: const ValueKey('settings_baidu_clear_temp_btn'),
                            onPressed: _clearBaiduTemp,
                            child: const Text('清理 /Kineo_Temp'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // 2.5 PanSou Cloud Search Settings
              _buildPansouSection(p: p, initialized: initialized, storage: storage),

              const SizedBox(height: 18),

              // 2.6 Danmaku Settings
              _buildDanmakuSection(p: p, initialized: initialized, storage: storage),

              const SizedBox(height: 18),

              // 2.7 VOD M3U8 Ad Filter Settings
              _buildAdFilterSection(
                p: p,
                initialized: initialized,
                storage: storage,
              ),

              const SizedBox(height: 18),

              // 3. Metadata Scraper
              _SettingsSection(
                title: '剧照刮削与缓存',
                subtitle: '免 Key 豆瓣高清 16:9 横版剧照 + 可选 TMDB ClearLogo 增强',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _TvSwitchTile(
                      title: '启用豆瓣免 Key 高清剧照刮削',
                      subtitle: '自动拉取 16:9 横版剧照、评分与简介，本地磁盘缓存 30 天',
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
                              labelText: '可选 TMDB API Key / Bearer Token',
                              hintText: '留空则纯免 Key 走豆瓣高清剧照（按确定编辑）',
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
                          label: const Text('一键清缓存'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // 4. Playback & About
              _SettingsSection(
                title: '播放器与关于',
                subtitle: '原生 libmpv 硬件解码引擎',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _TvSwitchTile(
                      title:
                          '启用 GPU 硬件解码 (VideoToolbox / D3D11 / MediaCodec)',
                      value: initialized ? storage.hardwareDecode : true,
                      onChanged: (v) async {
                        await storage.setHardwareDecode(v);
                        if (mounted) setState(() {});
                      },
                    ),
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          '默认倍速',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.end,
                              children: [
                                for (final rate in const [1.0, 1.25, 1.5, 2.0])
                                  KineoFocusPill(
                                    label: '${rate}x',
                                    selected: initialized &&
                                        (storage.defaultSpeed - rate).abs() <
                                            0.01,
                                    fontSize: 12,
                                    borderRadius: 10,
                                    backgroundColor: p.surfaceElevated,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    onSelect: () async {
                                      await storage.setDefaultSpeed(rate);
                                      if (mounted) setState(() {});
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          '默认画面比例',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.end,
                              children: [
                                for (final mode in const [
                                  ('fit', '适应'),
                                  ('cover', '铺满'),
                                  ('16:9', '16:9'),
                                  ('4:3', '4:3'),
                                ])
                                  KineoFocusPill(
                                    label: mode.$2,
                                    selected: initialized &&
                                        storage.aspectRatioMode == mode.$1,
                                    fontSize: 12,
                                    borderRadius: 10,
                                    backgroundColor: p.surfaceElevated,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    onSelect: () async {
                                      await storage.setAspectRatioMode(mode.$1);
                                      if (mounted) setState(() {});
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '网盘外挂字幕本地缓存（支持 ASS / SRT / VTT / SUP 自动挂载）',
                            style: TextStyle(
                              color: p.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton.icon(
                          key: const ValueKey('settings_clear_subtitle_cache_btn'),
                          onPressed: () async {
                            final removed = await storage.clearSubtitleCache(
                              expiredOnly: false,
                            );
                            _toast('已清理 $removed 个本地字幕缓存文件');
                          },
                          icon: const Icon(
                            Icons.subtitles_off_outlined,
                            size: 16,
                          ),
                          label: const Text('清理字幕缓存'),
                        ),
                      ],
                    ),
                    Divider(height: 28, color: p.hairline),
                    Row(
                      children: [
                        const KineoBrandMark(logoSize: 28, fontSize: 16),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Kineo v1.0.18 · 跨平台原生 4K 影院',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              color: p.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildThemeSection({
    required KineoPalette p,
    required KineoThemeMode currentThemeMode,
  }) {
    final activeSummary = switch (currentThemeMode) {
      KineoThemeMode.dark => '当前：黑曜石深色影院主题',
      KineoThemeMode.light => '当前：晨雾白画廊亮色主题',
      KineoThemeMode.system =>
        '当前：跟随系统（${p.isDark ? '深色' : '亮色'}）',
    };

    const options = [
      (
        mode: KineoThemeMode.dark,
        keyName: 'settings_theme_dark',
        label: '深色',
        icon: Icons.dark_mode_rounded,
      ),
      (
        mode: KineoThemeMode.light,
        keyName: 'settings_theme_light',
        label: '亮色',
        icon: Icons.light_mode_rounded,
      ),
      (
        mode: KineoThemeMode.system,
        keyName: 'settings_theme_system',
        label: '跟随系统',
        icon: Icons.brightness_auto_rounded,
      ),
    ];

    final pills = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final opt in options)
          KineoFocusPill(
            key: ValueKey(opt.keyName),
            label: opt.label,
            selected: currentThemeMode == opt.mode,
            fontSize: 12.5,
            borderRadius: 10,
            backgroundColor: p.surfaceElevated,
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 7,
            ),
            leading: Icon(
              opt.icon,
              size: 15,
              color: currentThemeMode == opt.mode
                  ? Colors.white
                  : p.textSecondary,
            ),
            onSelect: () => widget.sourceManager.setThemeMode(opt.mode),
          ),
      ],
    );

    return _SettingsSection(
      title: '外观与主题',
      subtitle: '支持深色影院、亮色画廊与跟随系统明暗切换',
      child: LayoutBuilder(
        builder: (_, constraints) {
          if (constraints.maxWidth >= 520) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    activeSummary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                pills,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                activeSummary,
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 12),
              pills,
            ],
          );
        },
      ),
    );
  }

  Widget _buildConfigBackupSection({
    required KineoPalette p,
    required bool initialized,
    required StorageService storage,
  }) {
    final counts = ConfigBackupService.inspectCurrentStorage(storage);
    final summaryText =
        '当前本地：${counts.sites} 站源 · ${counts.lives} 直播 · '
        '${counts.credentials} 项凭据/密钥 · '
        '${counts.watchHistory} 历史 · ${counts.favorites} 收藏';

    return _SettingsSection(
      title: '一键导入导出配置',
      subtitle: '打包备份或恢复全部站源、直播、EPG、PanSou、弹幕、去广告、主题、网盘凭据及观影历史',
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
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              KineoFocusPill(
                key: const ValueKey('settings_backup_toggle_credentials'),
                label: _backupIncludeCredentials
                    ? '导出含网盘 Cookie / 密钥'
                    : '导出不含网盘 Cookie / 密钥',
                selected: _backupIncludeCredentials,
                showSelectedCheck: true,
                fontSize: 12,
                borderRadius: 10,
                backgroundColor: p.surfaceElevated,
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                onSelect: () => setState(
                  () => _backupIncludeCredentials = !_backupIncludeCredentials,
                ),
              ),
              KineoFocusPill(
                key: const ValueKey('settings_backup_toggle_userdata'),
                label: _backupIncludeUserData
                    ? '导出含观影历史与收藏'
                    : '导出不含观影历史与收藏',
                selected: _backupIncludeUserData,
                showSelectedCheck: true,
                fontSize: 12,
                borderRadius: 10,
                backgroundColor: p.surfaceElevated,
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                onSelect: () => setState(
                  () => _backupIncludeUserData = !_backupIncludeUserData,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const ValueKey('settings_config_export_file_btn'),
                onPressed: (!initialized || _isExportingConfig)
                    ? null
                    : _exportConfigToFile,
                icon: _isExportingConfig
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.file_upload_outlined, size: 18),
                label: const Text('一键导出文件'),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('settings_config_export_clipboard_btn'),
                onPressed: initialized ? _exportConfigToClipboard : null,
                icon: const Icon(Icons.copy_all_rounded, size: 18),
                label: const Text('一键复制配置'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('settings_config_import_clipboard_btn'),
                onPressed: (!initialized || _isImportingConfig)
                    ? null
                    : _importConfigFromClipboard,
                icon: const Icon(Icons.content_paste_go_rounded, size: 18),
                label: const Text('从剪贴板导入'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('settings_config_import_dialog_btn'),
                onPressed: (!initialized || _isImportingConfig)
                    ? null
                    : () => _openConfigImportDialog(),
                icon: const Icon(Icons.file_download_outlined, size: 18),
                label: const Text('导入文件 / 粘贴'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('settings_config_lan_sync_btn'),
                onPressed: initialized
                    ? () => _showLanPushQrDialog(initialTabHash: 'backup')
                    : null,
                icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                label: const Text('局域网扫码互传'),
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
                  const SizedBox(width: 6),
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: _lastExportedConfigPath!),
                      );
                      _toast('已复制配置文件路径');
                    },
                    child: const Text('复制路径'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAdFilterSection({
    required KineoPalette p,
    required bool initialized,
    required StorageService storage,
  }) {
    final cfg =
        initialized ? storage.getAdFilterConfig() : M3u8AdFilterConfig.defaults;

    Future<void> saveConfig(M3u8AdFilterConfig next) async {
      await widget.sourceManager.saveAdFilterConfig(next);
      if (mounted) setState(() {});
    }

    return _SettingsSection(
      title: 'VOD M3U8 去广告引擎',
      subtitle: '启发式识别异源 #EXT-X-DISCONTINUITY 插播广告块 + 关键词过滤，保留 AES-128 密钥连续性',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TvSwitchTile(
            title: '启用 VOD M3U8 去广告过滤',
            subtitle: '播放苹果 CMS 等点播 HLS 流时自动拦截插播广告分片',
            value: cfg.enabled,
            onChanged: (v) => saveConfig(cfg.copyWith(enabled: v)),
          ),
          if (cfg.enabled) ...[
            const SizedBox(height: 6),
            _TvSwitchTile(
              title: '启发式剔除异源插播广告块',
              subtitle: '自动识别与主片源域名/路径/前缀不一致的短时 Discontinuity 广告片段',
              value: cfg.filterDiscontinuityAds,
              onChanged: (v) =>
                  saveConfig(cfg.copyWith(filterDiscontinuityAds: v)),
            ),
            const SizedBox(height: 6),
            _TvSwitchTile(
              title: '清理 #EXT-X-DISCONTINUITY 标签',
              subtitle: '平滑衔接正片分片，减少播放器切段卡顿',
              value: cfg.stripDiscontinuity,
              onChanged: (v) => saveConfig(cfg.copyWith(stripDiscontinuity: v)),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: KineoTvTextField(
                    controller: _adFilterKeywordsController,
                    decoration: const InputDecoration(
                      labelText: '自定义广告分片关键词（逗号分隔）',
                      hintText: '例如：promo, /adv/, ad_cdn',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  key: const ValueKey('settings_save_adfilter_btn'),
                  onPressed: () async {
                    final kws = _adFilterKeywordsController.text
                        .split(RegExp(r'[,，\n]+'))
                        .map((s) => s.trim())
                        .where((s) => s.isNotEmpty)
                        .toList();
                    await saveConfig(cfg.copyWith(customKeywords: kws));
                    _toast('去广告规则已保存');
                  },
                  child: const Text('保存规则'),
                ),
                const SizedBox(width: 6),
                OutlinedButton.icon(
                  key: const ValueKey('settings_test_adfilter_btn'),
                  onPressed: () => _showAdFilterTestDialog(cfg),
                  icon: const Icon(Icons.science_outlined, size: 16),
                  label: const Text('测试'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _showAdFilterTestDialog(M3u8AdFilterConfig cfg) async {
    const sample = '#EXTM3U\n'
        '#EXT-X-VERSION:3\n'
        '#EXT-X-TARGETDURATION:10\n'
        '#EXTINF:5.0,\n'
        'https://ad.example.com/ads/pre0.ts\n'
        '#EXT-X-DISCONTINUITY\n'
        '#EXTINF:10.0,\n'
        'https://cdn.main.com/hls/seg001.ts\n'
        '#EXTINF:10.0,\n'
        'https://cdn.main.com/hls/seg002.ts\n'
        '#EXT-X-DISCONTINUITY\n'
        '#EXTINF:6.0,\n'
        'https://other.cdn.net/promo/clip1.ts\n'
        '#EXT-X-DISCONTINUITY\n'
        '#EXTINF:10.0,\n'
        'https://cdn.main.com/hls/seg003.ts\n'
        '#EXT-X-ENDLIST';
    final ctrl = TextEditingController(text: sample);
    var res = M3u8AdFilter.filter(sample, config: cfg);

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dCtx, dSetState) {
          final dp = dCtx.kineo;
          return AlertDialog(
            title: const Text('M3U8 去广告引擎测试'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: ctrl,
                      maxLines: 8,
                      style: const TextStyle(
                        fontSize: 12,
                        fontFamily: 'monospace',
                      ),
                      decoration: const InputDecoration(
                        labelText: '粘贴 M3U8 内容',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '剔除 ${res.removedSegments} 个广告分片 · '
                            '移除 ${res.removedDiscontinuities} 个断层标记 · '
                            '节省 ${res.removedDurationSec.toStringAsFixed(1)}s',
                            style: TextStyle(
                              color: res.removedSegments > 0
                                  ? dp.gold
                                  : dp.textSecondary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        FilledButton(
                          onPressed: () {
                            dSetState(() {
                              res = M3u8AdFilter.filter(
                                ctrl.text,
                                config: cfg,
                              );
                            });
                          },
                          child: const Text('执行过滤'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxHeight: 160),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: dp.surfaceElevated,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: dp.hairline),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          res.filtered,
                          style: TextStyle(
                            color: dp.textPrimary,
                            fontSize: 11.5,
                            fontFamily: 'monospace',
                          ),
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
            ],
          );
        },
      ),
    );
    ctrl.dispose();
  }

  Widget _buildPansouSection({
    required KineoPalette p,
    required bool initialized,
    required StorageService storage,
  }) {
    final ps = initialized ? storage.getPansouSettings() : PansouSettings.defaults;
    final enabledClouds = ps.enabledCloudTypes.toSet();

    return _SettingsSection(
      title: 'PanSou 盘搜配置',
      subtitle: '接入自建或公共 PanSou 盘搜 API，自动相关性过滤 + 原生网盘测活与完整度校验',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TvSwitchTile(
            title: '启用 PanSou 盘搜',
            subtitle: '开启后可在搜索页、影片详情页和播放器内一键检索 4K 网盘资源',
            value: ps.enabled,
            onChanged: (v) async {
              await widget.sourceManager.savePansouSettings(
                ps.copyWith(enabled: v),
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
                    hintText: 'https://pansou.example.com（按确定编辑）',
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
                child: Text(_testingPansou ? '测试中...' : '测试连接'),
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
                    hintText: '无需认证请留空',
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
                    hintText: '无需认证请留空',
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
              labelText: '关键词黑名单（逗号或换行分隔）',
              hintText: '例如：抢先版, 枪版, 预告',
            ),
            onSubmitted: (_) => _savePansouFromInputs(),
          ),
          const SizedBox(height: 10),
          _TvSwitchTile(
            title: '优先显示已绑定网盘',
            subtitle: '将已绑定 Cookie 的夸克 / UC / 百度网盘置顶并标记 ★',
            value: ps.prioritizeConfigured,
            onChanged: (v) async {
              await widget.sourceManager.savePansouSettings(
                ps.copyWith(prioritizeConfigured: v),
              );
              if (mounted) setState(() {});
            },
          ),
          const SizedBox(height: 6),
          _TvSwitchTile(
            title: '自动测活并过滤失效 / 缺集链接 (PanCheck)',
            subtitle: '搜索后自动检测分享有效性、文件完整性及多画质分集，仅展示可用资源',
            value: ps.autoCheck,
            onChanged: (v) async {
              await widget.sourceManager.savePansouSettings(
                ps.copyWith(autoCheck: v),
              );
              if (mounted) setState(() {});
            },
          ),
          const SizedBox(height: 12),
          Text(
            '搜索网盘范围（已选 ${enabledClouds.length} 个 · 夸克/UC/百度支持应用内 4K 直播）',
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
              for (final cloud in PansouCloudCatalog.selectableClouds)
                KineoFocusPill(
                  key: ValueKey('settings_pansou_cloud_${cloud.code}'),
                  label: cloud.nativelyPlayable
                      ? '${cloud.label} · 直播'
                      : cloud.label,
                  selected: enabledClouds.contains(cloud.code),
                  showSelectedCheck: true,
                  fontSize: 12,
                  borderRadius: 10,
                  backgroundColor: p.surfaceElevated,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  onSelect: () async {
                    final nextSet = Set<String>.from(enabledClouds);
                    if (nextSet.contains(cloud.code)) {
                      nextSet.remove(cloud.code);
                    } else {
                      nextSet.add(cloud.code);
                    }
                    await widget.sourceManager.savePansouSettings(
                      ps.copyWith(enabledCloudTypes: nextSet.toList()),
                    );
                    if (mounted) setState(() {});
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDanmakuSection({
    required KineoPalette p,
    required bool initialized,
    required StorageService storage,
  }) {
    final dm = initialized ? storage.getDanmakuSettings() : DanmakuSettings.defaults;
    final filterCount = initialized ? storage.getDanmakuFilters().length : 0;

    return _SettingsSection(
      title: '弹幕设置 (DanDanPlay)',
      subtitle: '内置与自定义弹幕源、3 级自动匹配记忆、密度热力图、繁转简、屏蔽词与本地 XML 导入',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TvSwitchTile(
            title: '启用弹幕系统',
            subtitle: '播放点播影片时启用弹幕渲染、自动匹配及热力图（样式可在播放器内实时微调）',
            value: dm.enabled,
            onChanged: (v) => _saveDanmakuDraft(dm.copyWith(enabled: v)),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                '弹幕源',
                style: TextStyle(color: p.textPrimary, fontSize: 14),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    KineoFocusPill(
                      key: const ValueKey('settings_danmaku_builtin'),
                      label: '内置弹幕源',
                      selected: dm.sourceType == 'builtin',
                      fontSize: 12,
                      borderRadius: 10,
                      backgroundColor: p.surfaceElevated,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      onSelect: () => _saveDanmakuDraft(
                        dm.copyWith(sourceType: 'builtin'),
                      ),
                    ),
                    KineoFocusPill(
                      key: const ValueKey('settings_danmaku_custom'),
                      label: '自定义弹幕源',
                      selected: dm.sourceType == 'custom',
                      fontSize: 12,
                      borderRadius: 10,
                      backgroundColor: p.surfaceElevated,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      onSelect: () => _saveDanmakuDraft(
                        dm.copyWith(sourceType: 'custom'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (dm.sourceType == 'custom') ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: KineoTvTextField(
                    controller: _danmakuApiBaseController,
                    decoration: const InputDecoration(
                      labelText: '自定义弹幕 API 地址',
                      hintText: 'http://localhost:9321',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: KineoTvTextField(
                    controller: _danmakuApiTokenController,
                    decoration: const InputDecoration(
                      labelText: 'API Token（可选）',
                      hintText: '留空或填路径 Token',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () async {
                    await _saveDanmakuDraft(
                      dm.copyWith(
                        apiBase: _danmakuApiBaseController.text.trim(),
                        apiToken: _danmakuApiTokenController.text.trim(),
                      ),
                    );
                    _toast('自定义弹幕源已保存');
                  },
                  child: const Text('保存'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          _TvSwitchTile(
            title: '自动匹配弹幕',
            subtitle: '优先复用番剧匹配记忆，再按文件名与剧名自动搜索匹配',
            value: dm.autoMatch,
            onChanged: (v) => _saveDanmakuDraft(dm.copyWith(autoMatch: v)),
          ),
          const SizedBox(height: 6),
          _TvSwitchTile(
            title: '开播时默认自动加载弹幕',
            value: dm.defaultAutoLoad,
            onChanged: (v) => _saveDanmakuDraft(dm.copyWith(defaultAutoLoad: v)),
          ),
          const SizedBox(height: 6),
          _TvSwitchTile(
            title: '启用弹幕密度热力图',
            subtitle: '在播放器进度条上方展示高能密度曲线并支持点击跳转',
            value: dm.heatmapEnabled,
            onChanged: (v) => _saveDanmakuDraft(dm.copyWith(heatmapEnabled: v)),
          ),
          const SizedBox(height: 6),
          _TvSwitchTile(
            title: '弹幕繁体转简体',
            value: dm.traditionalToSimplified,
            onChanged: (v) =>
                _saveDanmakuDraft(dm.copyWith(traditionalToSimplified: v)),
          ),
          const SizedBox(height: 6),
          _TvSwitchTile(
            title: '后台预加载下一集弹幕',
            value: dm.preloadNext,
            onChanged: (v) => _saveDanmakuDraft(dm.copyWith(preloadNext: v)),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '单集弹幕上限',
                style: TextStyle(color: p.textPrimary, fontSize: 14),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.end,
                    children: [
                      for (final cap in const [2000, 4000, 6000, 10000, 20000])
                        KineoFocusPill(
                          label: '$cap',
                          selected: dm.maxCount == cap,
                          fontSize: 12,
                          borderRadius: 10,
                          backgroundColor: p.surfaceElevated,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          onSelect: () =>
                              _saveDanmakuDraft(dm.copyWith(maxCount: cap)),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _testingDanmaku ? null : _testDanmakuConnection,
                icon: const Icon(Icons.network_check_rounded, size: 16),
                label: Text(_testingDanmaku ? '测试中...' : '测试弹幕源'),
              ),
              OutlinedButton.icon(
                onPressed: _openDanmakuFiltersModal,
                icon: const Icon(Icons.block_rounded, size: 16),
                label: Text('管理屏蔽规则 ($filterCount)'),
              ),
              OutlinedButton.icon(
                onPressed: _clearDanmakuCache,
                icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                label: const Text('清空弹幕缓存'),
              ),
              Text(
                '本地缓存：${_danmakuCacheStats.count} 集 (${formatBytes(_danmakuCacheStats.totalBytes)})',
                style: TextStyle(color: p.textSecondary, fontSize: 12.5),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTvQuickActionsCard({
    required KineoPalette p,
    required bool quarkBound,
    required CloudAccountInfo? quarkAccount,
  }) {
    final quarkSubtitle = quarkBound
        ? (quarkAccount != null
            ? '已绑定：${quarkAccount.nickname} · 按确定重新扫码'
            : '已绑定夸克网盘 · 按确定刷新或重新扫码')
        : '手机夸克扫码 · 免填 Cookie 秒开 4K 无损原画';

    return _SettingsSection(
      title: 'TV / 快捷操作',
      subtitle: '遥控器进设置首屏直达，按确定即可呼出大屏二维码',
      child: LayoutBuilder(
        builder: (_, constraints) {
          final sideBySide = constraints.maxWidth >= 520;
          final leftCard = _TvQuickActionTile(
            key: const ValueKey('settings_quick_quark_qr'),
            icon: quarkBound
                ? Icons.verified_rounded
                : Icons.qr_code_scanner_rounded,
            accentColor: quarkBound ? p.success : p.red,
            badgeText: quarkBound ? '已绑定' : '4K 推荐',
            title: '夸克扫码登录（4K 原盘）',
            subtitle: quarkSubtitle,
            onTap: _showQuarkQrLoginDialog,
          );
          final rightCard = _TvQuickActionTile(
            key: const ValueKey('settings_quick_lan_push'),
            icon: Icons.qr_code_2_rounded,
            accentColor: p.gold,
            badgeText: 'TV 导源',
            title: '手机扫码推送配置（TV 导源）',
            subtitle: '手机浏览器扫码 · 一键备份导出 / 恢复整机配置、订阅或 Cookie',
            onTap: _showLanPushQrDialog,
          );

          if (sideBySide) {
            return Row(
              children: [
                Expanded(child: leftCard),
                const SizedBox(width: 14),
                Expanded(child: rightCard),
              ],
            );
          }
          return Column(
            children: [
              leftCard,
              const SizedBox(height: 12),
              rightCard,
            ],
          );
        },
      ),
    );
  }
}

class _TvQuickActionTile extends StatelessWidget {
  const _TvQuickActionTile({
    super.key,
    required this.icon,
    required this.accentColor,
    required this.badgeText,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color accentColor;
  final String badgeText;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return KineoFocusableBox(
      onTap: onTap,
      builder: (_, focused, hovered) => AnimatedScale(
        scale: focused ? 1.02 : 1.0,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                accentColor.withValues(
                  alpha: focused
                      ? (p.isDark ? 0.26 : 0.16)
                      : (p.isDark ? 0.14 : 0.08),
                ),
                p.surfaceElevated,
              ],
            ),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: focused
                  ? p.focusBorder
                  : accentColor.withValues(alpha: hovered ? 0.72 : 0.42),
              width: focused ? 2.2 : 1.2,
            ),
            boxShadow: focused
                ? [
                    BoxShadow(
                      color: p.focusGlow,
                      blurRadius: 14,
                    ),
                  ]
                : const [],
          ),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: p.isDark ? 0.2 : 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: accentColor.withValues(alpha: 0.45),
                  ),
                ),
                child: Icon(icon, color: accentColor, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: accentColor.withValues(
                              alpha: p.isDark ? 0.22 : 0.14,
                            ),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: accentColor.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(
                              color: accentColor,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TvSwitchTile extends StatelessWidget {
  const _TvSwitchTile({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: focused ? p.textEmphasis : p.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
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
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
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
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 16),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _CloudBindCard extends StatelessWidget {
  const _CloudBindCard({
    super.key,
    required this.title,
    required this.statusText,
    required this.bound,
    required this.actions,
  });

  final String title;
  final String statusText;
  final bool bound;
  final List<Widget> actions;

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
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: actions,
          ),
        ],
      ),
    );
  }
}

/// Real Quark official QR code login modal with 2-second automatic polling.
class _QuarkQrLoginDialog extends StatefulWidget {
  const _QuarkQrLoginDialog({required this.quarkEngine});

  final QuarkDriveEngine quarkEngine;

  @override
  State<_QuarkQrLoginDialog> createState() => _QuarkQrLoginDialogState();
}

class _QuarkQrLoginDialogState extends State<_QuarkQrLoginDialog> {
  QuarkQrSession? _session;
  String _statusText = '正在生成夸克官方登录二维码...';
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
      _statusText = '正在生成夸克官方登录二维码...';
    });

    try {
      final session = await widget.quarkEngine.createQrLoginSession();
      if (!mounted || _completed || seq != _sessionSeq) return;
      setState(() {
        _session = session;
        _loading = false;
        _statusText = '请使用手机夸克 App 扫描下方二维码';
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
      final res = await widget.quarkEngine.pollQrLogin(session.token);
      if (!mounted || _completed || seq != _sessionSeq) return;

      switch (res.status) {
        case QuarkQrStatus.pending:
          setState(() => _statusText = '请使用手机夸克 App 扫描下方二维码');
        case QuarkQrStatus.scanned:
          setState(() => _statusText = '已扫码，请在手机上点击「确认登录」');
        case QuarkQrStatus.confirmed:
          _completed = true;
          _pollTimer?.cancel();
          Navigator.of(context).pop(res.cookie);
        case QuarkQrStatus.expired:
          _pollTimer?.cancel();
          setState(() {
            _expired = true;
            _statusText = '二维码已过期，请点击刷新重新生成';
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
      title: const Text('夸克网盘官方扫码登录'),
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
  const _AddSiteDialog();

  @override
  State<_AddSiteDialog> createState() => _AddSiteDialogState();
}

class _AddSiteDialogState extends State<_AddSiteDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _urlCtrl = TextEditingController();
  SiteType _selectedType = SiteType.panHtml;
  String _errorText = '';

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _urlCtrl.text.trim();
    if (!_isValidHttpUrl(url)) {
      setState(() => _errorText = '请输入有效的 http:// 或 https:// 地址');
      return;
    }
    Navigator.of(context).pop((
      name: _nameCtrl.text.trim(),
      url: url,
      type: _selectedType,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return AlertDialog(
      title: const Text('手动添加站源'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: '站源名称',
                hintText: '例如：我的 4K 网盘站',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlCtrl,
              decoration: InputDecoration(
                labelText: '站源地址 / API URL',
                hintText: 'https://...',
                errorText: _errorText.isNotEmpty ? _errorText : null,
              ),
              onChanged: (_) {
                if (_errorText.isNotEmpty) setState(() => _errorText = '');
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
                for (final entry in const [
                  (SiteType.panHtml, '网盘目录站 (panHtml)'),
                  (SiteType.cmsJson, '苹果 CMS JSON'),
                  (SiteType.cmsXml, '苹果 CMS XML'),
                ])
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
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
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

/// Ephemeral LAN QR push modal: starts [LanPushServer] on open and strictly
/// stops it on close / dispose so zero ports stay open when idle.
class _LanPushQrDialog extends StatefulWidget {
  const _LanPushQrDialog({
    required this.sourceManager,
    required this.onPushApplied,
    this.initialTabHash = '',
  });

  final SourceManager sourceManager;
  final void Function(LanPushPayload payload, LanPushResult result) onPushApplied;
  final String initialTabHash;

  @override
  State<_LanPushQrDialog> createState() => _LanPushQrDialogState();
}

class _LanPushQrDialogState extends State<_LanPushQrDialog> {
  late final LanPushServer _server;
  String? _pushUrl;
  bool _starting = true;
  bool _lastPushOk = false;
  String _statusText = '正在启动局域网推送服务...';

  @override
  void initState() {
    super.initState();
    _server = LanPushServer(
      onPush: _handleIncomingPush,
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
      final hash = widget.initialTabHash.trim();
      final url = hash.isNotEmpty ? '$baseUrl#$hash' : baseUrl;
      setState(() {
        _pushUrl = url;
        _starting = false;
        _statusText = hash == 'backup'
            ? '手机或电脑连同一 Wi-Fi 扫码，即可一键下载整机配置备份或上传恢复'
            : '手机连同一 Wi-Fi 扫码，即可推送订阅链接、整机备份、JSON 或网盘 Cookie';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _statusText = '局域网服务启动失败：$e';
      });
    }
  }

  Future<LanPushResult> _handleIncomingPush(LanPushPayload payload) async {
    if (mounted) {
      setState(() {
        _lastPushOk = false;
        _statusText = '正在接收并导入手机推送配置...';
      });
    }
    final result = await LanPushServer.applyPayloadToSourceManager(
      widget.sourceManager,
      payload,
    );
    if (mounted) {
      setState(() {
        _lastPushOk = result.ok;
        _statusText = result.ok ? '已接收：${result.message}' : '推送失败：${result.message}';
      });
      widget.onPushApplied(payload, result);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final url = _pushUrl;

    return AlertDialog(
      backgroundColor: p.surface,
      title: Row(
        children: [
          Icon(Icons.qr_code_2_rounded, color: p.red, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '手机扫码局域网推送',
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
                            const SnackBar(content: Text('已复制局域网推送地址')),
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
                  color: _lastPushOk
                      ? p.success.withValues(alpha: 0.14)
                      : p.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _lastPushOk
                        ? p.success.withValues(alpha: 0.45)
                        : p.hairline,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _lastPushOk
                          ? Icons.check_circle_rounded
                          : Icons.cell_tower_rounded,
                      size: 18,
                      color: _lastPushOk ? p.success : p.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _statusText,
                        style: TextStyle(
                          color: _lastPushOk ? p.success : p.textSecondary,
                          fontSize: 12.5,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '关闭此窗口将立即停止本地端口监听',
                style: TextStyle(
                  color: p.textMuted,
                  fontSize: 11.5,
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
          child: const Text('完成并关闭服务'),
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
      title: const Text('粘贴 JSON 导入配置'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '支持直接粘贴整份 kineo_sources.json、带注释的 TVBox JSON 或 Base64 文本。',
              style: TextStyle(
                color: p.textSecondary,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ctrl,
              maxLines: 10,
              style: const TextStyle(fontSize: 12.5, height: 1.4),
              decoration: InputDecoration(
                hintText: '{\n  "sites": [ ... ],\n  "lives": [ ... ]\n}',
                errorText: _errorText.isNotEmpty ? _errorText : null,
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
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.file_download_done_rounded, size: 18),
          label: const Text('一键解析导入'),
        ),
      ],
    );
  }
}

/// Unified one-click configuration import modal supporting:
/// - Auto-discovered local `kineo_config_*.json` backup files
/// - Direct file path loading
/// - Clipboard / manual JSON or Base64 paste
/// - Live parsed summary preview, Merge vs Replace mode, and credential/userData toggles
class _ConfigImportDialog extends StatefulWidget {
  const _ConfigImportDialog({
    required this.sourceManager,
    this.initialBundle,
    this.initialRawText = '',
  });

  final SourceManager sourceManager;
  final ConfigBackupBundle? initialBundle;
  final String initialRawText;

  @override
  State<_ConfigImportDialog> createState() => _ConfigImportDialogState();
}

class _ConfigImportDialogState extends State<_ConfigImportDialog> {
  final TextEditingController _pathCtrl = TextEditingController();
  late final TextEditingController _rawCtrl;

  List<LocalBackupFileInfo> _localFiles = const [];
  bool _loadingFiles = true;
  ConfigBackupBundle? _parsedBundle;
  String _selectedSourceLabel = '';
  String _errorText = '';
  ConfigImportMode _mode = ConfigImportMode.merge;
  bool _importCredentials = true;
  bool _importUserData = true;

  @override
  void initState() {
    super.initState();
    _rawCtrl = TextEditingController(text: widget.initialRawText);
    _parsedBundle = widget.initialBundle;
    if (widget.initialBundle != null) {
      _selectedSourceLabel = '已从剪贴板解析';
    }
    _loadLocalBackupFiles();
  }

  @override
  void dispose() {
    _pathCtrl.dispose();
    _rawCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadLocalBackupFiles() async {
    try {
      final files = await widget.sourceManager.configBackupService
          .listLocalBackupFiles(storage: widget.sourceManager.storage);
      if (!mounted) return;
      setState(() {
        _localFiles = files;
        _loadingFiles = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingFiles = false);
    }
  }

  Future<void> _loadFromFilePath(String path, {String? label}) async {
    try {
      final bundle = await widget.sourceManager.configBackupService
          .readBackupFile(
        path,
        subscriptionLoader: widget.sourceManager.subscriptionLoader,
      );
      if (!mounted) return;
      setState(() {
        _parsedBundle = bundle;
        _selectedSourceLabel = label ?? path;
        _errorText = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = e.toString().replaceFirst('FormatException: ', '');
      });
    }
  }

  Future<void> _pasteFromClipboard() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = clip?.text?.trim() ?? '';
    if (!mounted) return;
    if (raw.isEmpty) {
      setState(() => _errorText = '剪贴板为空');
      return;
    }
    _rawCtrl.text = raw;
    _parseRawText(raw, sourceLabel: '剪贴板内容');
  }

  bool _parseRawText(String raw, {String sourceLabel = '粘贴内容'}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _parsedBundle = null;
        _errorText = '请先选择备份文件、读取文件路径或粘贴配置 JSON';
      });
      return false;
    }
    try {
      final bundle = widget.sourceManager.configBackupService.parseBackupText(
        trimmed,
        subscriptionLoader: widget.sourceManager.subscriptionLoader,
      );
      setState(() {
        _parsedBundle = bundle;
        _selectedSourceLabel = sourceLabel;
        _errorText = '';
      });
      return true;
    } catch (e) {
      setState(() {
        _parsedBundle = null;
        _errorText = e.toString().replaceFirst('FormatException: ', '');
      });
      return false;
    }
  }

  void _trySilentAutoParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      if (_parsedBundle != null || _errorText.isNotEmpty) {
        setState(() {
          _parsedBundle = null;
          _selectedSourceLabel = '';
          _errorText = '';
        });
      }
      return;
    }
    try {
      final bundle = widget.sourceManager.configBackupService.parseBackupText(
        trimmed,
        subscriptionLoader: widget.sourceManager.subscriptionLoader,
      );
      setState(() {
        _parsedBundle = bundle;
        _selectedSourceLabel = '粘贴内容';
        _errorText = '';
      });
    } catch (_) {
      if (_errorText.isNotEmpty) {
        setState(() => _errorText = '');
      }
    }
  }

  void _apply() {
    if (_parsedBundle == null) {
      if (!_parseRawText(_rawCtrl.text)) return;
    }
    final bundle = _parsedBundle;
    if (bundle == null) return;
    Navigator.of(context).pop((
      bundle: bundle,
      options: ConfigImportOptions(
        mode: _mode,
        importCredentials: _importCredentials,
        importUserData: _importUserData,
      ),
    ));
  }

  String _formatDateTime(DateTime dt) {
    final local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final bundle = _parsedBundle;
    final summary = bundle?.summary;

    return AlertDialog(
      backgroundColor: p.surface,
      title: Row(
        children: [
          Icon(Icons.settings_backup_restore_rounded, color: p.red, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '一键导入配置',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 1. Auto-discovered local backups
              if (_loadingFiles)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    '正在扫描本地备份文件...',
                    style: TextStyle(color: p.textMuted, fontSize: 12),
                  ),
                )
              else if (_localFiles.isNotEmpty) ...[
                Text(
                  '本地备份文件（点击一键加载）',
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                for (final info in _localFiles.take(5))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: KineoFocusableBox(
                      key: ValueKey('config_backup_file_${info.fileName}'),
                      onTap: () {
                        _pathCtrl.text = info.path;
                        unawaited(
                          _loadFromFilePath(info.path, label: info.fileName),
                        );
                      },
                      builder: (_, focused, hovered) {
                        final selected = _selectedSourceLabel == info.fileName;
                        return Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: selected
                                ? p.red.withValues(alpha: p.isDark ? 0.16 : 0.1)
                                : (focused || hovered
                                    ? p.surfaceHover
                                    : p.surfaceElevated),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: focused
                                  ? p.focusBorder
                                  : (selected ? p.red : p.hairline),
                              width: focused ? 1.8 : 1.0,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                selected
                                    ? Icons.check_circle_rounded
                                    : Icons.description_outlined,
                                size: 17,
                                color: selected ? p.red : p.textSecondary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      info.fileName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.textPrimary,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      '${_formatDateTime(info.modifiedAt)} · '
                                      '${formatBytes(info.sizeBytes)}',
                                      style: TextStyle(
                                        color: p.textMuted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 8),
              ],

              // 2. Direct file path input
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('config_import_path_field'),
                      controller: _pathCtrl,
                      style: const TextStyle(fontSize: 12.5),
                      decoration: const InputDecoration(
                        labelText: '本地配置文件路径（可选）',
                        hintText: '/path/to/kineo_config_xxx.json',
                        isDense: true,
                      ),
                      onSubmitted: (v) => _loadFromFilePath(v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('config_import_load_path_btn'),
                    onPressed: () => _loadFromFilePath(_pathCtrl.text),
                    child: const Text('读取'),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 3. Raw JSON / Base64 paste area
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '或直接粘贴配置 JSON / Base64（也兼容 TVBox 订阅 JSON）',
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('config_import_paste_btn'),
                    onPressed: _pasteFromClipboard,
                    icon: const Icon(Icons.content_paste_rounded, size: 15),
                    label: const Text('粘贴剪贴板'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              TextField(
                key: const ValueKey('config_import_raw_field'),
                controller: _rawCtrl,
                maxLines: 5,
                style: const TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  height: 1.35,
                ),
                decoration: InputDecoration(
                  hintText:
                      '{"format": "kineo_config_backup", "config": { ... }}',
                  errorText: _errorText.isNotEmpty ? _errorText : null,
                ),
                onChanged: _trySilentAutoParse,
              ),

              // 4. Live parsed preview & import options
              if (bundle != null && summary != null) ...[
                const SizedBox(height: 14),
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
                                  : 'Kineo 整机配置备份 v${summary.schemaVersion}',
                              style: TextStyle(
                                color: summary.isLegacySubscriptionOnly
                                    ? p.gold
                                    : p.success,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (_selectedSourceLabel.isNotEmpty)
                            Text(
                              _selectedSourceLabel,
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
                const SizedBox(height: 12),
                Text(
                  '导入方式',
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    KineoFocusPill(
                      key: const ValueKey('config_import_mode_merge'),
                      label: '合并导入（保留现有，推荐）',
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
                      label: '覆盖导入（完全替换）',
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
                if (bundle.hasCredentialsSection || bundle.hasUserDataSection) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (bundle.hasCredentialsSection)
                        KineoFocusPill(
                          key: const ValueKey('config_import_toggle_credentials'),
                          label: '导入网盘 Cookie / 密钥',
                          selected: _importCredentials,
                          showSelectedCheck: true,
                          fontSize: 12,
                          borderRadius: 10,
                          backgroundColor: p.surfaceElevated,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          onSelect: () => setState(
                            () => _importCredentials = !_importCredentials,
                          ),
                        ),
                      if (bundle.hasUserDataSection)
                        KineoFocusPill(
                          key: const ValueKey('config_import_toggle_userdata'),
                          label: '导入观影历史与收藏',
                          selected: _importUserData,
                          showSelectedCheck: true,
                          fontSize: 12,
                          borderRadius: 10,
                          backgroundColor: p.surfaceElevated,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          onSelect: () => setState(
                            () => _importUserData = !_importUserData,
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        if (bundle == null)
          OutlinedButton(
            onPressed: () => _parseRawText(_rawCtrl.text),
            child: const Text('解析预览'),
          ),
        FilledButton.icon(
          key: const ValueKey('config_import_apply_btn'),
          onPressed: _apply,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('一键应用配置'),
        ),
      ],
    );
  }
}
