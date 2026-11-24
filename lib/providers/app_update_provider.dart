import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:open_file/open_file.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../http/api_client.dart';
import '../managers/playback_work_queue.dart';
import '../utils/version_util.dart';
import 'apk_transfer.dart';

class AppUpdateProvider extends ChangeNotifier {
  AppUpdateProvider({
    Future<Map<String, dynamic>> Function()? appVersionLoader,
    Future<Map<String, String>> Function()? currentVersionLoader,
    Future<Directory> Function()? cacheDirectory,
    Future<void> Function(String, int)? validateApk,
    Future<bool> Function()? requestInstallPermission,
    Future<void> Function(String)? launchInstaller,
    Dio? dio,
    bool? isAndroid,
  })  : _loadRemote = appVersionLoader ??
            ApiClient(baseUrl: 'http://39.108.49.167:10031').getAppVersion,
        _loadInstalled =
            currentVersionLoader ?? VersionUtil.getCurrentAppVersion,
        _cacheDirectory = cacheDirectory ?? getTemporaryDirectory,
        _validateApk = validateApk ?? _validateAndroidApk,
        _permission = requestInstallPermission ??
            (() async =>
                await Permission.requestInstallPackages.isGranted ||
                (await Permission.requestInstallPackages.request()).isGranted),
        _install = launchInstaller ?? _openApk,
        _android = isAndroid ?? Platform.isAndroid,
        _dio = dio ??
            Dio(BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 15)));

  final Future<Map<String, dynamic>> Function() _loadRemote;
  final Future<Map<String, String>> Function() _loadInstalled;
  final Future<Directory> Function() _cacheDirectory;
  final Future<void> Function(String, int) _validateApk;
  final Future<bool> Function() _permission;
  final Future<void> Function(String) _install;
  final bool _android;
  final Dio _dio;
  Timer? _checkTimer;
  Duration? _interval;
  CancelToken? _cancel;
  bool _disposed = false;
  bool _cancelled = false;
  DateTime? _lastCheck;
  DateTime? _lastProgress;
  ({int code, Uri uri, String key})? _release;
  String? _currentVersion,
      _remoteVersion,
      _remoteVersionNumber,
      _remoteBuildNumber,
      _updateDescription,
      _downloadUrl,
      _error,
      _localApkPath;
  bool _checking = false, _downloading = false, _installing = false;
  int _received = 0, _total = 0;

  String? get currentVersion => _currentVersion;
  String? get remoteVersion => _remoteVersion;
  String? get remoteVersionNumber => _remoteVersionNumber;
  String? get remoteBuildNumber => _remoteBuildNumber;
  String? get updateDescription => _updateDescription;
  String? get downloadUrl => _downloadUrl;
  String? get error => _error;
  bool get hasUpdate => _release != null;
  bool get hasLocalApk => _localApkPath != null;
  bool get isCheckingUpdate => _checking;
  bool get isDownloading => _downloading;
  bool get isInstalling => _installing;
  bool get _busy => _disposed || _checking || _downloading || _installing;
  bool get canCheckUpdate =>
      !_busy &&
      (_lastCheck == null ||
          DateTime.now().difference(_lastCheck!) >= const Duration(seconds: 3));
  bool get canInstall => !_busy && hasLocalApk;
  bool get canDownload => !_busy && hasUpdate && !hasLocalApk;
  double? get progress =>
      _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
  String get downloadProgressText =>
      '${(_received / 1048576).toStringAsFixed(1)} MB';

  Future<void> checkForUpdate({bool autoDownload = false}) async {
    if (!canCheckUpdate) return;
    _lastCheck = DateTime.now();
    _checking = true;
    _error = null;
    _changed();
    try {
      final installed =
          await _loadInstalled().timeout(const Duration(seconds: 5));
      final version = installed['version'] ?? '';
      final build = int.tryParse(installed['buildNumber'] ?? '');
      _currentVersion = VersionUtil.formatVersionInfo(
          version, installed['buildNumber'] ?? '?');
      final response = await _loadRemote().timeout(const Duration(seconds: 25));
      if (_disposed) return;
      final data = response['data'];
      if (data is! Map) throw const UpdateFailure('获取版本信息失败');
      final remote = data['currentVersion'];
      if (remote is! Map) throw const UpdateFailure('远程版本数据为空');
      final remoteVersion = remote['versionNumber']?.toString().trim() ?? '';
      final remoteBuild = remote['buildNumber']?.toString().trim() ?? '';
      final url = remote['downloadUrl']?.toString() ?? '';
      _remoteVersion =
          VersionUtil.formatVersionInfo(remoteVersion, remoteBuild);
      _remoteVersionNumber = remoteVersion;
      _remoteBuildNumber = remoteBuild;
      _downloadUrl = url;
      _updateDescription = remote['description']?.toString();
      final code = int.tryParse(remoteBuild);
      if (build == null ||
          code == null ||
          code <= 0 ||
          code > 2100000000 ||
          !VersionUtil.isValidVersionFormat(remoteVersion)) {
        throw const UpdateFailure('版本號或構建號無效');
      }
      if (!_android ||
          code <= build ||
          VersionUtil.compareVersions(version, remoteVersion) > 0) {
        _release = null;
        _localApkPath = null;
      } else {
        final uri = Uri.tryParse(url);
        if (uri == null ||
            !{'http', 'https'}.contains(uri.scheme) ||
            uri.host.isEmpty) {
          _release = null;
          _localApkPath = null;
          throw const UpdateFailure('安裝包下載地址無效');
        }
        final key =
            sha256.convert('$remoteVersion:$code:$uri'.codeUnits).toString();
        _release = (code: code, uri: uri, key: key);
        _localApkPath = null;
        final target = await _target(key);
        if (await target.exists()) {
          try {
            await _validateApk(target.path, code);
            _localApkPath = target.path;
          } catch (_) {
            await target.delete();
          }
        }
      }
    } catch (e) {
      _error = _message(e, '檢查更新失敗');
    } finally {
      _checking = false;
      _changed();
    }
    if (autoDownload && _error == null && canDownload) unawaited(downloadApk());
  }

  Future<void> downloadApk() async {
    if (!canDownload) return;
    final release = _release!;
    _downloading = true;
    _cancelled = false;
    _received = _total = 0;
    _error = null;
    _changed();
    try {
      final target = await _target(release.key);
      await for (final entry in target.parent.list()) {
        if (entry is File &&
            p.basename(entry.path).startsWith('update_') &&
            entry.path != target.path &&
            !entry.path.startsWith('${target.path}.')) {
          try {
            await entry.delete();
          } on FileSystemException {/* best effort */}
        }
      }
      final transfer = ApkTransfer(_dio, release.uri, target);
      var failures = 0;
      while (!_disposed && !_cancelled) {
        try {
          final done = await PlaybackWorkQueue.shared.add(MediaPriority.update,
              () async {
            if (_disposed || _cancelled) return false;
            final cancel = _cancel = CancelToken();
            final timer = Timer(
                const Duration(minutes: 15), () => cancel.cancel('deadline'));
            try {
              if (!await transfer.run(cancel, _progress)) return false;
              if (cancel.isCancelled) throw const UpdateFailure('下載已逾時');
              try {
                await _validateApk(transfer.part.path, release.code);
              } catch (_) {
                await transfer.clearPartial();
                rethrow;
              }
              if (_disposed || _cancelled) return false;
              await transfer.part.rename(target.path);
              await transfer.clearPartial();
              return true;
            } finally {
              timer.cancel();
              _cancel = null;
            }
          }).result;
          if (done) {
            _localApkPath = target.path;
            break;
          }
        } on DioException catch (e) {
          if (_disposed || _cancelled) break;
          final status = e.response?.statusCode;
          if (status != null && status < 500 && status != 408 && status != 429)
            rethrow;
          if (++failures >= 3) rethrow;
          await Future<void>.delayed(Duration(seconds: 2 * failures));
        }
      }
    } catch (e) {
      if (!_cancelled) _error = _message(e, '下載失敗');
    } finally {
      _downloading = false;
      _changed();
    }
  }

  void _progress(int received, int total) {
    _received = received;
    _total = total;
    final now = DateTime.now();
    if (_lastProgress == null ||
        now.difference(_lastProgress!) >= const Duration(milliseconds: 500)) {
      _lastProgress = now;
      _changed();
    }
  }

  void cancelDownload() {
    _cancelled = true;
    _cancel?.cancel();
  }

  Future<void> installApk() async {
    if (!canInstall) return;
    final path = _localApkPath!;
    _installing = true;
    _error = null;
    _changed();
    try {
      try {
        await _validateApk(path, _release!.code);
      } catch (_) {
        _localApkPath = null;
        final file = File(path);
        if (await file.exists()) await file.delete();
        rethrow;
      }
      if (!_disposed && !await _permission()) {
        throw const UpdateFailure('未允許此應用安裝未知來源的應用程式');
      }
      if (!_disposed) await _install(path);
    } catch (e) {
      _error = _message(e, '無法開啟安裝程式');
    } finally {
      _installing = false;
      _changed();
    }
  }

  void startPeriodicUpdateCheck(
      {Duration interval = const Duration(hours: 1)}) {
    if (!_android || _disposed || _interval == interval) return;
    final first = _interval == null;
    _interval = interval;
    _checkTimer?.cancel();
    _checkTimer =
        Timer.periodic(interval, (_) => checkForUpdate(autoDownload: true));
    if (first) unawaited(checkForUpdate(autoDownload: true));
  }

  Future<File> _target(String key) async {
    final root = await _cacheDirectory();
    final dir = await Directory(p.join(root.path, 'iboard_updates'))
        .create(recursive: true);
    return File(p.join(dir.path, 'update_$key.apk'));
  }

  static Future<void> _validateAndroidApk(String path, int code) =>
      const MethodChannel('iboard/android_maintenance').invokeMethod<void>(
          'validateApk', {'path': path, 'versionCode': code});

  static Future<void> _openApk(String path) async {
    final result = await OpenFile.open(path,
        type: 'application/vnd.android.package-archive');
    if (result.type != ResultType.done) throw UpdateFailure(result.message);
  }

  static String _message(Object error, String fallback) {
    if (error is UpdateFailure) return error.message;
    if (error is PlatformException) return error.message ?? fallback;
    if (error is DioException && error.response?.statusCode != null) {
      return '$fallback (HTTP ${error.response!.statusCode})';
    }
    if (error is TimeoutException || error is DioException)
      return '$fallback：網絡連線中斷或逾時，請重試';
    if (error is FileSystemException) return '$fallback：請檢查設備儲存空間';
    return fallback;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _checkTimer?.cancel();
    _cancel?.cancel();
    super.dispose();
  }
}
