import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'playback_work_queue.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:iboard_app/models/file_model.dart'; // Changed import
import 'package:logger/logger.dart';

class FileManager {
  final Dio _dio;
  final Logger _logger = Logger();
  static const String _cacheSubDir = 'file_cache';

  static final _inFlight = <String, MediaWork<File>>{};
  final Future<Directory> Function() _documentsDirectory;

  FileManager({Dio? dio, Future<Directory> Function()? documentsDirectory})
      : _documentsDirectory =
            documentsDirectory ?? getApplicationDocumentsDirectory,
        _dio = dio ??
            Dio(BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12)));

  Future<String> _getCacheDirectoryPath() async {
    final Directory appDir = await _documentsDirectory();
    final String cachePath = p.join(appDir.path, _cacheSubDir);
    final Directory cacheDir = Directory(cachePath);
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
      // _logger.i('Created cache directory: $cachePath');
    }
    return cachePath;
  }

  Future<File?> getFile(FileModel fileModel, {bool prefetch = false}) async {
    try {
      final dir = await _getCacheDirectoryPath();
      final uri = Uri.parse(fileModel.url);
      if (!{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty)
        return null;
      final name =
          p.basename(uri.path).replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
      final key = fileModel.md5.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final identity = key.isEmpty
          ? sha256.convert(uri.toString().codeUnits).toString()
          : key;
      final file = File(p.join(dir, '${identity}_$name'));
      if (await file.exists() && await file.length() > 0) {
        fileModel.localFilePath = file.path;
        return file;
      }
      final priority =
          prefetch ? MediaPriority.prefetch : MediaPriority.visible;
      final job = _inFlight.putIfAbsent(
          file.path,
          () => PlaybackWorkQueue.shared
              .add(priority, () => _download(uri, file, fileModel.md5)));
      job.promote(priority);
      try {
        final result = await job.result;
        fileModel.localFilePath = result.path;
        return result;
      } finally {
        if (identical(_inFlight[file.path], job)) _inFlight.remove(file.path);
      }
    } catch (e) {
      _logger.w('Media file unavailable', error: e);
      return null;
    }
  }

  Future<File> _download(Uri uri, File target, String checksum) async {
    final partial = File('${target.path}.part');
    final cancel = CancelToken();
    final deadline = Timer(
        const Duration(seconds: 45), () => cancel.cancel('media deadline'));
    try {
      if (await target.exists() && await target.length() > 0) return target;
      await _dio.downloadUri(uri, partial.path, cancelToken: cancel);
      if (await partial.length() == 0)
        throw const FormatException('Empty media');
      if (RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(checksum)) {
        final digest = await md5.bind(partial.openRead()).first;
        if (digest.toString() != checksum.toLowerCase()) {
          throw const FormatException('Media checksum mismatch');
        }
      }
      return await partial.rename(target.path);
    } finally {
      deadline.cancel();
      if (await partial.exists()) await partial.delete();
    }
  }

  Future<void> clearCache() async {
    try {
      final String cacheDirPath = await _getCacheDirectoryPath();
      final Directory cacheDir = Directory(cacheDirPath);
      if (await cacheDir.exists()) {
        await cacheDir.delete(recursive: true);
        // _logger.i('Cache cleared: $cacheDirPath');
        await cacheDir.create(recursive: true); // Recreate after deleting
      }
    } catch (e, stackTrace) {
      _logger.e('Error clearing cache', error: e, stackTrace: stackTrace);
    }
  }

  Future<double> getCacheSize() async {
    try {
      final String cacheDirPath = await _getCacheDirectoryPath();
      final Directory cacheDir = Directory(cacheDirPath);
      if (!await cacheDir.exists()) {
        return 0.0;
      }

      int totalSize = 0;
      final List<FileSystemEntity> entities = await cacheDir.list().toList();
      for (FileSystemEntity entity in entities) {
        if (entity is File) {
          totalSize += await entity.length();
        }
      }
      return totalSize / (1024 * 1024); // Size in MB
    } catch (e, stackTrace) {
      _logger.e('Error getting cache size', error: e, stackTrace: stackTrace);
      return 0.0;
    }
  }
}
