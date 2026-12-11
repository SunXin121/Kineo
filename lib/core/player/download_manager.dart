import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../storage/storage_service.dart';
import '../utils/http_client.dart' as kineo_http;

/// Lifecycle state of an offline media download task.
enum DownloadStatus {
  queued('queued', '等待中'),
  downloading('downloading', '下载中'),
  paused('paused', '已暂停'),
  completed('completed', '已完成'),
  failed('failed', '失败');

  const DownloadStatus(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static DownloadStatus fromStorageKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'downloading' => DownloadStatus.downloading,
      'paused' => DownloadStatus.paused,
      'completed' || 'done' => DownloadStatus.completed,
      'failed' || 'error' => DownloadStatus.failed,
      _ => DownloadStatus.queued,
    };
  }
}

/// Persistent metadata and live telemetry for a single offline download task.
class DownloadTask {
  const DownloadTask({
    required this.id,
    required this.vodKey,
    required this.title,
    required this.episodeName,
    required this.episodeIndex,
    this.posterUrl = '',
    required this.sourceUrl,
    this.headers = const {},
    this.localPath = '',
    this.status = DownloadStatus.queued,
    this.progress = 0.0,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.speedBps = 0.0,
    this.error = '',
    required this.createdAt,
  });

  final String id;
  final String vodKey;
  final String title;
  final String episodeName;
  final int episodeIndex;
  final String posterUrl;
  final String sourceUrl;
  final Map<String, String> headers;
  final String localPath;
  final DownloadStatus status;
  final double progress;
  final int downloadedBytes;
  final int totalBytes;
  final double speedBps;
  final String error;
  final int createdAt;

  bool get isCompleted =>
      status == DownloadStatus.completed && localPath.isNotEmpty;
  bool get isDownloading => status == DownloadStatus.downloading;
  bool get isQueued => status == DownloadStatus.queued;
  bool get isPaused => status == DownloadStatus.paused;
  bool get isFailed => status == DownloadStatus.failed;
  bool get isActive => isDownloading || isQueued;

  String get formattedSize {
    if (totalBytes > 0) {
      if (isCompleted) return DownloadManager.formatBytes(totalBytes);
      return '${DownloadManager.formatBytes(downloadedBytes)} / '
          '${DownloadManager.formatBytes(totalBytes)}';
    }
    if (downloadedBytes > 0) {
      return DownloadManager.formatBytes(downloadedBytes);
    }
    return '';
  }

  String get formattedSpeed {
    if (!isDownloading || speedBps <= 0) return '';
    return '${DownloadManager.formatBytes(speedBps.round())}/s';
  }

  DownloadTask copyWith({
    String? id,
    String? vodKey,
    String? title,
    String? episodeName,
    int? episodeIndex,
    String? posterUrl,
    String? sourceUrl,
    Map<String, String>? headers,
    String? localPath,
    DownloadStatus? status,
    double? progress,
    int? downloadedBytes,
    int? totalBytes,
    double? speedBps,
    String? error,
    int? createdAt,
  }) {
    return DownloadTask(
      id: id ?? this.id,
      vodKey: vodKey ?? this.vodKey,
      title: title ?? this.title,
      episodeName: episodeName ?? this.episodeName,
      episodeIndex: episodeIndex ?? this.episodeIndex,
      posterUrl: posterUrl ?? this.posterUrl,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      headers: headers ?? this.headers,
      localPath: localPath ?? this.localPath,
      status: status ?? this.status,
      progress: (progress ?? this.progress).clamp(0.0, 1.0),
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      speedBps: speedBps ?? this.speedBps,
      error: error ?? this.error,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'vodKey': vodKey,
        'title': title,
        'episodeName': episodeName,
        'episodeIndex': episodeIndex,
        if (posterUrl.isNotEmpty) 'posterUrl': posterUrl,
        'sourceUrl': sourceUrl,
        if (headers.isNotEmpty) 'headers': headers,
        if (localPath.isNotEmpty) 'localPath': localPath,
        'status': status.storageKey,
        'progress': progress,
        'downloadedBytes': downloadedBytes,
        'totalBytes': totalBytes,
        'speedBps': speedBps,
        if (error.isNotEmpty) 'error': error,
        'createdAt': createdAt,
      };

  factory DownloadTask.fromJson(Map<String, dynamic> json) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        final key = k.toString().trim();
        if (key.isNotEmpty) {
          headers[key] = (v ?? '').toString();
        }
      });
    }
    return DownloadTask(
      id: (json['id'] ?? '').toString(),
      vodKey: (json['vodKey'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      episodeName: (json['episodeName'] ?? '').toString(),
      episodeIndex:
          json['episodeIndex'] is num ? (json['episodeIndex'] as num).toInt() : 0,
      posterUrl: (json['posterUrl'] ?? '').toString(),
      sourceUrl: (json['sourceUrl'] ?? '').toString(),
      headers: Map<String, String>.unmodifiable(headers),
      localPath: (json['localPath'] ?? '').toString(),
      status: DownloadStatus.fromStorageKey(json['status']?.toString()),
      progress: json['progress'] is num
          ? (json['progress'] as num).toDouble().clamp(0.0, 1.0)
          : 0.0,
      downloadedBytes: json['downloadedBytes'] is num
          ? (json['downloadedBytes'] as num).toInt()
          : 0,
      totalBytes:
          json['totalBytes'] is num ? (json['totalBytes'] as num).toInt() : 0,
      speedBps:
          json['speedBps'] is num ? (json['speedBps'] as num).toDouble() : 0.0,
      error: (json['error'] ?? '').toString(),
      createdAt: json['createdAt'] is num
          ? (json['createdAt'] as num).toInt()
          : DateTime.now().millisecondsSinceEpoch,
    );
  }
}

class _DownloadCancelToken {
  bool _cancelled = false;
  bool _deleteFilesOnCancel = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;
  bool get deleteFilesOnCancel => _deleteFilesOnCancel;

  void addListener(void Function() cb) {
    if (_cancelled) {
      cb();
    } else {
      _listeners.add(cb);
    }
  }

  void cancel({bool deleteFiles = false}) {
    if (_cancelled) return;
    _cancelled = true;
    _deleteFilesOnCancel = deleteFiles;
    for (final cb in _listeners.toList()) {
      try {
        cb();
      } catch (_) {}
    }
    _listeners.clear();
  }
}

class HlsAssetJob {
  const HlsAssetJob({
    required this.uri,
    required this.localFileName,
    this.byteRangeHeader,
  });

  final Uri uri;
  final String localFileName;
  final String? byteRangeHeader;
}

class ParsedHlsPlan {
  const ParsedHlsPlan({
    required this.rewrittenPlaylist,
    required this.jobs,
  });

  final String rewrittenPlaylist;
  final List<HlsAssetJob> jobs;
}

/// Pure-Dart offline video download & cache manager supporting:
/// - Direct progressive streams (MP4 / MKV / MOV / TS / etc.) with HTTP `Range`
///   byte-offset resume.
/// - HLS `.m3u8` streams (master variant selection, AES-128 `#EXT-X-KEY`
///   download, `#EXT-X-MAP` init segments, concurrent segment downloading with
///   resume, and local `index.m3u8` rewriting for offline `libmpv` playback).
class DownloadManager {
  DownloadManager({
    required this.storage,
    Directory? downloadsDirectoryOverride,
    this.maxConcurrentDownloads = 2,
    this.hlsSegmentConcurrency = 3,
    this.httpClientFactory,
  }) : _downloadsDirOverride = downloadsDirectoryOverride;

  static const String downloadsDirName = 'offline_downloads';
  static final RegExp _uriAttrRegex = RegExp(r'URI="([^"]+)"');
  static final RegExp _contentRangeTotalRegex =
      RegExp(r'bytes\s+\d+-\d+/(\d+)', caseSensitive: false);
  static final RegExp _bandwidthRegex =
      RegExp(r'BANDWIDTH=(\d+)', caseSensitive: false);

  final StorageService storage;
  final Directory? _downloadsDirOverride;
  final int maxConcurrentDownloads;
  final int hlsSegmentConcurrency;
  final HttpClient Function()? httpClientFactory;

  final ValueNotifier<List<DownloadTask>> _tasksNotifier =
      ValueNotifier<List<DownloadTask>>(const []);
  final Map<String, _DownloadCancelToken> _activeTokens = {};
  final Set<String> _runningIds = {};

  List<DownloadTask> _tasks = [];
  bool _initialized = false;
  bool _disposed = false;
  int _idSeq = 0;

  /// Reactive task list observable by UI sheets and the Library offline tab.
  ValueListenable<List<DownloadTask>> get tasksListenable => _tasksNotifier;

  /// Current immutable snapshot of all persisted & active tasks.
  List<DownloadTask> get tasks => _tasksNotifier.value;

  bool get isInitialized => _initialized;

  /// Loads persisted download metadata from [StorageService].
  /// Any tasks that were mid-download before app restart are transitioned to
  /// [DownloadStatus.paused] so they can be cleanly resumed.
  Future<void> init() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    if (!storage.isInitialized) return;
    final loaded = storage.getDownloadTasks();
    var mutated = false;
    final restored = <DownloadTask>[];
    for (final task in loaded) {
      if (task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.queued) {
        mutated = true;
        restored.add(
          task.copyWith(
            status: DownloadStatus.paused,
            speedBps: 0.0,
          ),
        );
      } else {
        restored.add(task);
      }
    }
    _tasks = restored;
    _emitTasks(persist: mutated);
  }

  void _ensureInitializedSync() {
    if (_initialized || _disposed) return;
    _initialized = true;
    if (!storage.isInitialized) return;
    final loaded = storage.getDownloadTasks();
    _tasks = loaded.map((t) {
      if (t.status == DownloadStatus.downloading ||
          t.status == DownloadStatus.queued) {
        return t.copyWith(status: DownloadStatus.paused, speedBps: 0.0);
      }
      return t;
    }).toList();
    _tasksNotifier.value = List<DownloadTask>.unmodifiable(_tasks);
  }

  DownloadTask? getTask(String id) {
    _ensureInitializedSync();
    for (final t in _tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  DownloadTask? findTask(String vodKey, int episodeIndex) {
    _ensureInitializedSync();
    for (final t in _tasks) {
      if (t.vodKey == vodKey && t.episodeIndex == episodeIndex) {
        return t;
      }
    }
    return null;
  }

  /// Returns the verified local media path (`.mp4`/`.mkv`/local `index.m3u8`)
  /// if `(vodKey, episodeIndex)` has a completed download present on disk.
  String? findCompletedLocalPath(String vodKey, int episodeIndex) {
    _ensureInitializedSync();
    for (final t in _tasks) {
      if (t.vodKey == vodKey &&
          t.episodeIndex == episodeIndex &&
          t.status == DownloadStatus.completed &&
          t.localPath.isNotEmpty) {
        try {
          if (File(t.localPath).existsSync()) {
            return t.localPath;
          }
        } catch (_) {}
      }
    }
    return null;
  }

  /// Enqueues an episode for offline caching and starts downloading immediately
  /// (subject to [maxConcurrentDownloads]).
  Future<DownloadTask> enqueue({
    required String vodKey,
    required String title,
    required String episodeName,
    required int episodeIndex,
    String posterUrl = '',
    required String sourceUrl,
    Map<String, String> headers = const {},
    bool startImmediately = true,
  }) async {
    await init();
    final trimmedUrl = sourceUrl.trim();
    if (trimmedUrl.isEmpty) {
      throw const FormatException('下载地址不能为空');
    }

    final existingIdx = _tasks.indexWhere(
      (t) => t.vodKey == vodKey && t.episodeIndex == episodeIndex,
    );
    if (existingIdx >= 0) {
      final existing = _tasks[existingIdx];
      if (existing.isCompleted && File(existing.localPath).existsSync()) {
        return existing;
      }
      if (existing.isDownloading || existing.isQueued) {
        return existing;
      }
      final updated = existing.copyWith(
        title: title.trim().isNotEmpty ? title.trim() : existing.title,
        episodeName: episodeName.trim().isNotEmpty
            ? episodeName.trim()
            : existing.episodeName,
        posterUrl:
            posterUrl.trim().isNotEmpty ? posterUrl.trim() : existing.posterUrl,
        sourceUrl: trimmedUrl,
        headers: Map<String, String>.unmodifiable(headers),
        status: startImmediately ? DownloadStatus.queued : DownloadStatus.paused,
        error: '',
        speedBps: 0.0,
      );
      _tasks[existingIdx] = updated;
      _emitTasks(persist: true);
      if (startImmediately) _pumpQueue();
      return updated;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _buildTaskId(vodKey, episodeIndex, now);
    final task = DownloadTask(
      id: id,
      vodKey: vodKey,
      title: title.trim(),
      episodeName: episodeName.trim(),
      episodeIndex: episodeIndex,
      posterUrl: posterUrl.trim(),
      sourceUrl: trimmedUrl,
      headers: Map<String, String>.unmodifiable(headers),
      status: startImmediately ? DownloadStatus.queued : DownloadStatus.paused,
      createdAt: now,
    );
    _tasks.insert(0, task);
    _emitTasks(persist: true);
    if (startImmediately) _pumpQueue();
    return task;
  }

  /// Pauses an active or queued download while preserving partial files on disk
  /// so [resume] continues cleanly via HTTP Range / remaining HLS segments.
  Future<void> pause(String id) async {
    await init();
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    final task = _tasks[idx];
    if (task.isCompleted) return;
    _activeTokens.remove(id)?.cancel(deleteFiles: false);
    _tasks[idx] = task.copyWith(
      status: DownloadStatus.paused,
      speedBps: 0.0,
    );
    _emitTasks(persist: true);
    _pumpQueue();
  }

  /// Resumes a paused or failed download task.
  Future<void> resume(String id) async {
    await init();
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    final task = _tasks[idx];
    if (task.isCompleted || task.isDownloading || task.isQueued) return;
    _tasks[idx] = task.copyWith(
      status: DownloadStatus.queued,
      error: '',
      speedBps: 0.0,
    );
    _emitTasks(persist: true);
    _pumpQueue();
  }

  /// Cancels a download task, cleans up its temporary files, and removes it.
  Future<void> cancel(String id) => delete(id);

  /// Stops a download task if running, deletes all its local files/segments,
  /// and removes it from persistence.
  Future<void> delete(String id) async {
    await init();
    _activeTokens.remove(id)?.cancel(deleteFiles: true);
    final idx = _tasks.indexWhere((t) => t.id == id);
    DownloadTask? removed;
    if (idx >= 0) {
      removed = _tasks.removeAt(idx);
      _emitTasks(persist: true);
    }
    await _deleteTaskFiles(id, localPath: removed?.localPath);
    _pumpQueue();
  }

  /// Stops all active downloads, removes all cached files, and clears metadata.
  Future<void> clearAll() async {
    await init();
    for (final token in _activeTokens.values.toList()) {
      token.cancel(deleteFiles: true);
    }
    _activeTokens.clear();
    _tasks = [];
    _emitTasks(persist: true);

    try {
      final root = await _ensureDownloadsRootDir();
      if (root.existsSync()) {
        for (final entity in root.listSync()) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Calculates total bytes currently occupied by all offline download files.
  Future<int> getTotalCacheBytes() async {
    try {
      final root = await _ensureDownloadsRootDir();
      if (!root.existsSync()) return 0;
      var total = 0;
      for (final entity in root.listSync(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += entity.lengthSync();
          } catch (_) {}
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  /// Releases active downloads and resources cleanly.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final token in _activeTokens.values.toList()) {
      token.cancel(deleteFiles: false);
    }
    _activeTokens.clear();
    _tasksNotifier.dispose();
  }

  // ---------------------------------------------------------------------------
  // Queue Scheduling & Worker Execution
  // ---------------------------------------------------------------------------

  void _pumpQueue() {
    if (_disposed) return;
    while (_runningIds.length < maxConcurrentDownloads) {
      final nextIdx = _tasks.lastIndexWhere(
        (t) => t.status == DownloadStatus.queued && !_runningIds.contains(t.id),
      );
      if (nextIdx < 0) return;
      final task = _tasks[nextIdx];
      _runningIds.add(task.id);
      final token = _DownloadCancelToken();
      _activeTokens[task.id] = token;
      _tasks[nextIdx] = task.copyWith(
        status: DownloadStatus.downloading,
        error: '',
        speedBps: 0.0,
      );
      _emitTasks(persist: true);
      unawaited(_runTask(task.id, token));
    }
  }

  Future<void> _runTask(String taskId, _DownloadCancelToken token) async {
    final client = _createHttpClient();
    token.addListener(() {
      try {
        client.close(force: true);
      } catch (_) {}
    });

    try {
      final task = getTask(taskId);
      if (task == null || token.isCancelled) return;

      final taskDir = await _ensureTaskDir(taskId);
      if (token.isCancelled) return;

      final isHls = _looksLikeHlsUrl(task.sourceUrl);
      if (isHls) {
        await _downloadHlsTask(client, task, taskDir, token);
      } else {
        await _downloadDirectTask(client, task, taskDir, token);
      }
    } catch (e) {
      if (!token.isCancelled && !_disposed) {
        _updateTaskById(
          taskId,
          (t) => t.copyWith(
            status: DownloadStatus.failed,
            speedBps: 0.0,
            error: _friendlyError(e),
          ),
          persist: true,
        );
      }
    } finally {
      try {
        client.close(force: true);
      } catch (_) {}
      if (identical(_activeTokens[taskId], token)) {
        _activeTokens.remove(taskId);
      }
      _runningIds.remove(taskId);
      if (token.deleteFilesOnCancel) {
        await _deleteTaskFiles(taskId);
      }
      if (!_disposed) {
        _pumpQueue();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Direct MP4 / MKV Download with HTTP Range Resume
  // ---------------------------------------------------------------------------

  Future<void> _downloadDirectTask(
    HttpClient client,
    DownloadTask task,
    Directory taskDir,
    _DownloadCancelToken token,
  ) async {
    final ext = _inferMediaExtension(task.sourceUrl);
    final finalFile = File('${taskDir.path}${Platform.pathSeparator}media$ext');
    final partFile =
        File('${taskDir.path}${Platform.pathSeparator}media$ext.part');

    if (finalFile.existsSync() && finalFile.lengthSync() > 0) {
      final size = finalFile.lengthSync();
      _updateTaskById(
        task.id,
        (t) => t.copyWith(
          localPath: finalFile.path,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedBytes: size,
          totalBytes: size,
          speedBps: 0.0,
          error: '',
        ),
        persist: true,
      );
      return;
    }

    var offset = partFile.existsSync() ? partFile.lengthSync() : 0;
    final uri = Uri.parse(task.sourceUrl);

    HttpClientResponse response = await _openHttpRequest(
      client,
      uri,
      headers: task.headers,
      rangeStart: offset > 0 ? offset : null,
    );

    if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
        offset > 0) {
      await response.drain<void>().catchError((_) {});
      if (partFile.existsSync()) {
        await partFile.delete();
      }
      offset = 0;
      response = await _openHttpRequest(
        client,
        uri,
        headers: task.headers,
      );
    }

    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      final code = response.statusCode;
      await response.drain<void>().catchError((_) {});
      throw HttpException('服务器返回异常状态码 ($code)', uri: uri);
    }

    // Auto-detect HLS playlists served under non-.m3u8 URLs.
    final contentType =
        (response.headers.contentType?.mimeType ?? '').toLowerCase();
    if (contentType.contains('mpegurl') || contentType.contains('m3u')) {
      final body = await utf8.decodeStream(response);
      if (body.trimLeft().startsWith('#EXTM3U')) {
        await _downloadHlsFromContent(
          client,
          task,
          uri,
          body,
          taskDir,
          token,
        );
        return;
      }
      throw const FormatException('播放列表格式无效');
    }

    final bool appending;
    int totalBytes;
    if (response.statusCode == HttpStatus.partialContent && offset > 0) {
      appending = true;
      final rangeHeader = response.headers.value(HttpHeaders.contentRangeHeader);
      final parsedTotal = _parseContentRangeTotal(rangeHeader);
      if (parsedTotal != null && parsedTotal > 0) {
        totalBytes = parsedTotal;
      } else if (response.contentLength > 0) {
        totalBytes = offset + response.contentLength;
      } else {
        totalBytes = 0;
      }
    } else {
      appending = false;
      offset = 0;
      totalBytes = response.contentLength > 0 ? response.contentLength : 0;
    }

    var downloaded = offset;
    final raf = await partFile.open(
      mode: appending ? FileMode.append : FileMode.write,
    );
    var lastEmitMs = DateTime.now().millisecondsSinceEpoch;
    var lastPersistMs = lastEmitMs;
    var windowBytes = 0;

    try {
      await for (final chunk in response) {
        if (token.isCancelled || _disposed) {
          return;
        }
        await raf.writeFrom(chunk);
        downloaded += chunk.length;
        windowBytes += chunk.length;

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final elapsedMs = nowMs - lastEmitMs;
        if (elapsedMs >= 220) {
          final speed = elapsedMs > 0 ? (windowBytes * 1000.0) / elapsedMs : 0.0;
          final prog =
              totalBytes > 0 ? (downloaded / totalBytes).clamp(0.0, 0.999) : 0.0;
          final shouldPersist = (nowMs - lastPersistMs) >= 2000;
          if (shouldPersist) lastPersistMs = nowMs;
          _updateTaskById(
            task.id,
            (t) => t.copyWith(
              downloadedBytes: downloaded,
              totalBytes: totalBytes,
              progress: prog,
              speedBps: speed,
            ),
            persist: shouldPersist,
          );
          lastEmitMs = nowMs;
          windowBytes = 0;
        }
      }
      await raf.flush();
    } finally {
      await raf.close();
    }

    if (token.isCancelled || _disposed) return;

    if (finalFile.existsSync()) {
      await finalFile.delete();
    }
    await partFile.rename(finalFile.path);
    final finalSize = finalFile.lengthSync();
    _updateTaskById(
      task.id,
      (t) => t.copyWith(
        localPath: finalFile.path,
        status: DownloadStatus.completed,
        progress: 1.0,
        downloadedBytes: finalSize,
        totalBytes: finalSize,
        speedBps: 0.0,
        error: '',
      ),
      persist: true,
    );
  }

  // ---------------------------------------------------------------------------
  // HLS (.m3u8) Segment + AES Key Downloader & Offline Playlist Rewriter
  // ---------------------------------------------------------------------------

  Future<void> _downloadHlsTask(
    HttpClient client,
    DownloadTask task,
    Directory taskDir,
    _DownloadCancelToken token,
  ) async {
    final indexFile =
        File('${taskDir.path}${Platform.pathSeparator}index.m3u8');
    if (indexFile.existsSync() && indexFile.lengthSync() > 0) {
      final totalDirSize = _computeDirSizeSync(taskDir);
      _updateTaskById(
        task.id,
        (t) => t.copyWith(
          localPath: indexFile.path,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedBytes: totalDirSize,
          totalBytes: totalDirSize,
          speedBps: 0.0,
          error: '',
        ),
        persist: true,
      );
      return;
    }

    final initialUri = Uri.parse(task.sourceUrl);
    final initialText = await _fetchText(client, initialUri, task.headers);
    if (token.isCancelled || _disposed) return;

    await _downloadHlsFromContent(
      client,
      task,
      initialUri,
      initialText,
      taskDir,
      token,
    );
  }

  Future<void> _downloadHlsFromContent(
    HttpClient client,
    DownloadTask task,
    Uri playlistUri,
    String playlistContent,
    Directory taskDir,
    _DownloadCancelToken token,
  ) async {
    var activeUri = playlistUri;
    var activeContent = playlistContent;

    // Resolve master playlist to the highest-bandwidth media variant.
    if (activeContent.contains('#EXT-X-STREAM-INF')) {
      final bestVariantUri = selectBestMasterVariant(activeContent, activeUri);
      if (bestVariantUri != null) {
        activeUri = bestVariantUri;
        activeContent = await _fetchText(client, activeUri, task.headers);
        if (token.isCancelled || _disposed) return;
      }
    }

    final plan = buildOfflineHlsPlan(activeContent, activeUri);
    if (plan.jobs.isEmpty) {
      throw const FormatException('M3U8 播放列表中没有可下载的视频分片');
    }

    var completedCount = 0;
    var downloadedBytes = 0;
    final pendingJobs = <HlsAssetJob>[];

    for (final job in plan.jobs) {
      final f = File('${taskDir.path}${Platform.pathSeparator}${job.localFileName}');
      if (f.existsSync() && f.lengthSync() > 0) {
        completedCount++;
        downloadedBytes += f.lengthSync();
      } else {
        pendingJobs.add(job);
      }
    }

    final totalJobs = plan.jobs.length;
    if (completedCount > 0) {
      _updateTaskById(
        task.id,
        (t) => t.copyWith(
          progress: (completedCount / totalJobs).clamp(0.0, 0.99),
          downloadedBytes: downloadedBytes,
        ),
        persist: false,
      );
    }

    var nextJobIdx = 0;
    Object? firstError;
    var lastEmitMs = DateTime.now().millisecondsSinceEpoch;
    var lastPersistMs = lastEmitMs;
    var windowBytes = 0;

    void reportProgress({bool force = false}) {
      if (token.isCancelled || _disposed) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final elapsedMs = nowMs - lastEmitMs;
      if (!force && elapsedMs < 220) return;
      final speed = elapsedMs > 0 ? (windowBytes * 1000.0) / elapsedMs : 0.0;
      final prog = (completedCount / totalJobs).clamp(0.0, 0.999);
      final estimatedTotal = completedCount > 0
          ? ((downloadedBytes / completedCount) * totalJobs).round()
          : 0;
      final shouldPersist = force || (nowMs - lastPersistMs) >= 2000;
      if (shouldPersist) lastPersistMs = nowMs;
      _updateTaskById(
        task.id,
        (t) => t.copyWith(
          progress: prog,
          downloadedBytes: downloadedBytes,
          totalBytes: estimatedTotal,
          speedBps: speed,
        ),
        persist: shouldPersist,
      );
      lastEmitMs = nowMs;
      windowBytes = 0;
    }

    Future<void> worker() async {
      while (!token.isCancelled && !_disposed && firstError == null) {
        if (nextJobIdx >= pendingJobs.length) return;
        final job = pendingJobs[nextJobIdx++];
        final target = File(
          '${taskDir.path}${Platform.pathSeparator}${job.localFileName}',
        );
        final tmp = File('${target.path}.tmp');
        try {
          final bytes = await _downloadWithRetry(
            client,
            job.uri,
            headers: {
              ...task.headers,
              if (job.byteRangeHeader != null) 'Range': job.byteRangeHeader!,
            },
            token: token,
          );
          if (token.isCancelled || _disposed) return;
          await tmp.writeAsBytes(bytes, flush: true);
          if (target.existsSync()) {
            await target.delete();
          }
          await tmp.rename(target.path);
          completedCount++;
          downloadedBytes += bytes.length;
          windowBytes += bytes.length;
          reportProgress();
        } catch (e) {
          if (tmp.existsSync()) {
            try {
              await tmp.delete();
            } catch (_) {}
          }
          if (!token.isCancelled) {
            firstError ??= e;
          }
          return;
        }
      }
    }

    final workerCount = pendingJobs.length < hlsSegmentConcurrency
        ? pendingJobs.length
        : hlsSegmentConcurrency;
    if (workerCount > 0) {
      await Future.wait(List.generate(workerCount, (_) => worker()));
    }

    if (token.isCancelled || _disposed) return;
    if (firstError != null) {
      throw firstError!;
    }

    final indexFile =
        File('${taskDir.path}${Platform.pathSeparator}index.m3u8');
    final tmpIndex = File('${indexFile.path}.tmp');
    await tmpIndex.writeAsString(plan.rewrittenPlaylist, flush: true);
    if (indexFile.existsSync()) {
      await indexFile.delete();
    }
    await tmpIndex.rename(indexFile.path);

    final totalDirSize = _computeDirSizeSync(taskDir);
    _updateTaskById(
      task.id,
      (t) => t.copyWith(
        localPath: indexFile.path,
        status: DownloadStatus.completed,
        progress: 1.0,
        downloadedBytes: totalDirSize,
        totalBytes: totalDirSize,
        speedBps: 0.0,
        error: '',
      ),
      persist: true,
    );
  }

  /// Selects the highest-bandwidth media playlist URI from an HLS master playlist.
  static Uri? selectBestMasterVariant(String content, Uri baseUri) {
    final lines = const LineSplitter().convert(content);
    Uri? bestUri;
    var bestBandwidth = -1;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
      final bwMatch = _bandwidthRegex.firstMatch(line);
      final bw = bwMatch != null ? (int.tryParse(bwMatch.group(1) ?? '') ?? 0) : 0;

      // Locate next non-empty, non-comment URI line.
      for (var j = i + 1; j < lines.length; j++) {
        final next = lines[j].trim();
        if (next.isEmpty) continue;
        if (next.startsWith('#')) {
          if (next.startsWith('#EXT-X-STREAM-INF')) break;
          continue;
        }
        final resolved = baseUri.resolve(next);
        if (bestUri == null || bw > bestBandwidth) {
          bestBandwidth = bw;
          bestUri = resolved;
        }
        i = j;
        break;
      }
    }
    return bestUri;
  }

  /// Parses an HLS media playlist and returns both the download job list
  /// (AES keys, `#EXT-X-MAP` init segments, media segments) and a rewritten
  /// local `index.m3u8` whose URIs point to local relative filenames.
  static ParsedHlsPlan buildOfflineHlsPlan(String content, Uri baseUri) {
    final lines = const LineSplitter().convert(content);
    final outLines = <String>[];
    final jobs = <HlsAssetJob>[];
    final keyFileByUrl = <String, String>{};
    final mapFileByUrl = <String, String>{};
    var keyIdx = 0;
    var mapIdx = 0;
    var segIdx = 0;
    int? pendingByteRangeLength;
    int? pendingByteRangeOffset;
    var nextByteRangeStart = 0;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXT-X-KEY')) {
        final m = _uriAttrRegex.firstMatch(line);
        if (m != null) {
          final rawUri = m.group(1) ?? '';
          if (rawUri.isNotEmpty) {
            final resolved = baseUri.resolve(rawUri);
            final keyStr = resolved.toString();
            final localName = keyFileByUrl.putIfAbsent(keyStr, () {
              final name = 'key_${keyIdx++}.key';
              jobs.add(HlsAssetJob(uri: resolved, localFileName: name));
              return name;
            });
            outLines.add(
              line.replaceFirst('URI="$rawUri"', 'URI="$localName"'),
            );
            continue;
          }
        }
        outLines.add(line);
        continue;
      }

      if (line.startsWith('#EXT-X-MAP')) {
        final m = _uriAttrRegex.firstMatch(line);
        if (m != null) {
          final rawUri = m.group(1) ?? '';
          if (rawUri.isNotEmpty) {
            final resolved = baseUri.resolve(rawUri);
            final mapStr = resolved.toString();
            final localName = mapFileByUrl.putIfAbsent(mapStr, () {
              final ext = _inferSegmentExtension(resolved.path, fallback: '.mp4');
              final name = 'init_${mapIdx++}$ext';
              jobs.add(HlsAssetJob(uri: resolved, localFileName: name));
              return name;
            });
            outLines.add(
              line.replaceFirst('URI="$rawUri"', 'URI="$localName"'),
            );
            continue;
          }
        }
        outLines.add(line);
        continue;
      }

      if (line.startsWith('#EXT-X-BYTERANGE:')) {
        final spec = line.substring('#EXT-X-BYTERANGE:'.length).trim();
        final parts = spec.split('@');
        final len = int.tryParse(parts[0].trim());
        final off = parts.length > 1 ? int.tryParse(parts[1].trim()) : null;
        if (len != null && len > 0) {
          pendingByteRangeLength = len;
          pendingByteRangeOffset = off ?? nextByteRangeStart;
          nextByteRangeStart = pendingByteRangeOffset + len;
          // Omit #EXT-X-BYTERANGE in rewritten local playlist because each
          // extracted byte-range becomes its own local file.
          continue;
        }
        outLines.add(line);
        continue;
      }

      if (line.startsWith('#')) {
        outLines.add(line);
        continue;
      }

      // Media segment line
      final resolved = baseUri.resolve(line);
      final ext = _inferSegmentExtension(resolved.path, fallback: '.ts');
      final localName = 'seg_${segIdx.toString().padLeft(5, '0')}$ext';
      segIdx++;
      String? rangeHeader;
      if (pendingByteRangeLength != null && pendingByteRangeOffset != null) {
        final end = pendingByteRangeOffset + pendingByteRangeLength - 1;
        rangeHeader = 'bytes=$pendingByteRangeOffset-$end';
        pendingByteRangeLength = null;
        pendingByteRangeOffset = null;
      }
      jobs.add(
        HlsAssetJob(
          uri: resolved,
          localFileName: localName,
          byteRangeHeader: rangeHeader,
        ),
      );
      outLines.add(localName);
    }

    return ParsedHlsPlan(
      rewrittenPlaylist: '${outLines.join('\n')}\n',
      jobs: jobs,
    );
  }

  // ---------------------------------------------------------------------------
  // HTTP & Filesystem Helpers
  // ---------------------------------------------------------------------------

  HttpClient _createHttpClient() {
    if (httpClientFactory != null) {
      return httpClientFactory!();
    }
    return HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 20);
  }

  Future<HttpClientResponse> _openHttpRequest(
    HttpClient client,
    Uri uri, {
    Map<String, String> headers = const {},
    int? rangeStart,
  }) async {
    final request = await client.getUrl(uri);
    var hasUa = false;
    headers.forEach((k, v) {
      if (k.toLowerCase() == 'user-agent') hasUa = true;
      request.headers.set(k, v);
    });
    if (!hasUa) {
      request.headers.set('User-Agent', kineo_http.HttpClient.desktopUserAgent);
    }
    if (rangeStart != null && rangeStart > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$rangeStart-');
    }
    return request.close();
  }

  Future<String> _fetchText(
    HttpClient client,
    Uri uri,
    Map<String, String> headers,
  ) async {
    final response = await _openHttpRequest(client, uri, headers: headers);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final code = response.statusCode;
      await response.drain<void>().catchError((_) {});
      throw HttpException('请求播放列表失败 ($code)', uri: uri);
    }
    return utf8.decodeStream(response);
  }

  Future<Uint8List> _downloadWithRetry(
    HttpClient client,
    Uri uri, {
    required Map<String, String> headers,
    required _DownloadCancelToken token,
    int maxAttempts = 3,
  }) async {
    Object? lastErr;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (token.isCancelled || _disposed) return Uint8List(0);
      try {
        final response = await _openHttpRequest(client, uri, headers: headers);
        if (response.statusCode != HttpStatus.ok &&
            response.statusCode != HttpStatus.partialContent) {
          final code = response.statusCode;
          await response.drain<void>().catchError((_) {});
          throw HttpException('分片下载失败 ($code)', uri: uri);
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (token.isCancelled || _disposed) return Uint8List(0);
          builder.add(chunk);
        }
        return builder.takeBytes();
      } catch (e) {
        lastErr = e;
        if (token.isCancelled || _disposed || attempt == maxAttempts - 1) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
    }
    throw lastErr ?? const HttpException('下载失败');
  }

  Future<Directory> _ensureDownloadsRootDir() async {
    final override = _downloadsDirOverride;
    if (override != null) {
      if (!override.existsSync()) {
        override.createSync(recursive: true);
      }
      return override;
    }
    final support = await storage.getSupportDirectory();
    final dir =
        Directory('${support.path}${Platform.pathSeparator}$downloadsDirName');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  Future<Directory> _ensureTaskDir(String taskId) async {
    final root = await _ensureDownloadsRootDir();
    final safeId = taskId.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    final dir = Directory('${root.path}${Platform.pathSeparator}$safeId');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  Future<void> _deleteTaskFiles(String taskId, {String? localPath}) async {
    try {
      final root = await _ensureDownloadsRootDir();
      final safeId = taskId.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
      final dir = Directory('${root.path}${Platform.pathSeparator}$safeId');
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
    if (localPath != null && localPath.isNotEmpty) {
      try {
        final f = File(localPath);
        if (f.existsSync()) {
          await f.delete();
        }
      } catch (_) {}
    }
  }

  void _updateTaskById(
    String id,
    DownloadTask Function(DownloadTask current) transform, {
    required bool persist,
  }) {
    if (_disposed) return;
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    _tasks[idx] = transform(_tasks[idx]);
    _emitTasks(persist: persist);
  }

  void _emitTasks({required bool persist}) {
    if (_disposed) return;
    final snapshot = List<DownloadTask>.unmodifiable(_tasks);
    _tasksNotifier.value = snapshot;
    if (persist && storage.isInitialized) {
      unawaited(storage.saveDownloadTasks(snapshot).catchError((_) {}));
    }
  }

  String _buildTaskId(String vodKey, int episodeIndex, int nowMs) {
    var hash = 0xcbf29ce484222325;
    for (final b in utf8.encode('$vodKey::$episodeIndex')) {
      hash ^= b;
      hash = (hash * 0x100000001b3) & 0x7FFFFFFFFFFFFFFF;
    }
    final hex = hash.toRadixString(16).padLeft(16, '0');
    return 'dl_${hex}_${nowMs}_${_idSeq++}';
  }

  static bool _looksLikeHlsUrl(String url) {
    final uri = Uri.tryParse(url);
    final path = (uri?.path ?? url).toLowerCase();
    if (path.endsWith('.m3u8')) return true;
    if (path.contains('/api/streaming') && url.toLowerCase().contains('m3u8')) {
      return true;
    }
    return false;
  }

  static String _inferMediaExtension(String url) {
    final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
    const known = ['.mp4', '.mkv', '.mov', '.webm', '.ts', '.flv', '.m4v', '.avi'];
    for (final ext in known) {
      if (path.endsWith(ext)) return ext;
    }
    return '.mp4';
  }

  static String _inferSegmentExtension(
    String path, {
    required String fallback,
  }) {
    final lower = path.toLowerCase();
    const known = ['.ts', '.m4s', '.mp4', '.aac', '.m4a', '.fmp4'];
    for (final ext in known) {
      if (lower.endsWith(ext)) return ext;
    }
    return fallback;
  }

  static int? _parseContentRangeTotal(String? header) {
    if (header == null || header.isEmpty) return null;
    final m = _contentRangeTotalRegex.firstMatch(header);
    if (m == null) return null;
    return int.tryParse(m.group(1) ?? '');
  }

  static int _computeDirSizeSync(Directory dir) {
    if (!dir.existsSync()) return 0;
    var total = 0;
    for (final e in dir.listSync(recursive: true, followLinks: false)) {
      if (e is File) {
        try {
          total += e.lengthSync();
        } catch (_) {}
      }
    }
    return total;
  }

  static String _friendlyError(Object e) {
    final msg = e.toString();
    if (msg.startsWith('HttpException: ')) {
      return msg.substring('HttpException: '.length);
    }
    if (msg.startsWith('FormatException: ')) {
      return msg.substring('FormatException: '.length);
    }
    return msg;
  }

  /// Human-readable byte formatter (e.g. `12.4 MB`, `1.25 GB`).
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024.0;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024.0;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    final gb = mb / 1024.0;
    return '${gb.toStringAsFixed(2)} GB';
  }
}
