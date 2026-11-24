import '../managers/playlist_refresh.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:iboard_app/http/api_client.dart';
import 'package:iboard_app/models/announcement_model.dart';
import 'package:iboard_app/providers/app_data_provider.dart'; // Assuming AppDataProvider is here
import 'package:iboard_app/managers/file_manager.dart'; // 引入 FileManager
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'package:iboard_app/providers/announcement_carousel_provider.dart';

class AnnouncementProvider extends ChangeNotifier {
  final Logger _logger = Logger();
  // 原始通告数据缓存key
  static const String _announcementsDataKey = 'announcements_data';

  final ApiClient _apiClient;
  final AppDataProvider
      _appDataProvider; // To access token and deviceId if needed
  final FileManager _fileManager;

  // 轮播Provider引用
  AnnouncementCarouselProvider? _announcementCarouselProvider;

  List<AnnouncementModel> _announcements = [];
  List<AnnouncementModel> _carouselAnnouncements = [];
  late final Future<void> cacheReady;
  bool _disposed = false;
  bool _isLoading = false;
  String? _error;
  Timer? _updateTimer; // 定时更新定时器
  bool _isPeriodicUpdateActive = false; // 是否正在进行定期更新

  // Getters
  List<AnnouncementModel> get announcements => _announcements;
  List<AnnouncementModel> get carouselAnnouncements => _carouselAnnouncements;
  bool get isLoading => _isLoading;
  String? get error => _error;
  ApiClient get apiClient => _apiClient; // 添加apiClient getter用于比较
  bool get isPeriodicUpdateActive => _isPeriodicUpdateActive;

  AnnouncementProvider(
      this._apiClient, this._appDataProvider, this._fileManager) {
    cacheReady = _loadAnnouncementsFromCache();
  }

  List<AnnouncementModel> _parseAnnouncementList(Object? value) {
    if (value is! List) {
      return [];
    }

    final announcements = <AnnouncementModel>[];
    for (final item in value) {
      try {
        AnnouncementModel? announcement;
        if (item is Map<String, dynamic>) {
          announcement = AnnouncementModel.fromJson(item);
        } else if (item is Map) {
          announcement = AnnouncementModel.fromJson(
            item.map((key, value) => MapEntry(key.toString(), value)),
          );
        }

        if (announcement == null) {
          continue;
        }
        if (_isDisplayableAnnouncement(announcement)) {
          announcements.add(announcement);
        } else {
          _logger.w('跳過缺少文件資料的通告: id=${announcement.id}');
        }
      } catch (e) {
        _logger.w('跳過無效通告項', error: e);
      }
    }
    return announcements;
  }

  bool _isDisplayableAnnouncement(AnnouncementModel announcement) {
    return announcement.file.url.isNotEmpty &&
        announcement.file.mimeType.isNotEmpty;
  }

  List<AnnouncementModel> _decodeCachedAnnouncements(String jsonString) {
    try {
      return _parseAnnouncementList(json.decode(jsonString));
    } catch (e) {
      _logger.w('通告緩存JSON格式無效', error: e);
      return [];
    }
  }

  ///1，保存通告数据到SharedPreferences缓存
  Future<void> _saveAnnouncementsToCache(
      List<AnnouncementModel> announcements) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final List<Map<String, dynamic>> announcementsJson =
          announcements.map((announcement) => announcement.toJson()).toList();
      final jsonString = json.encode(announcementsJson);
      await prefs.setString(_announcementsDataKey, jsonString);
    } catch (e) {
      _logger.e('保存通告数据到缓存失败', error: e);
    }
  }

  ///2，從SharedPreferences緩存加載通告數據
  Future<void> _loadAnnouncementsFromCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonString = prefs.getString(_announcementsDataKey);
      if (jsonString != null && jsonString.isNotEmpty) {
        final cachedAnnouncements = _decodeCachedAnnouncements(jsonString);

        _announcements = cachedAnnouncements;
        _updateCarouselAnnouncements(); // 更新轮播通告数组

        // 如果已經設置了輪播Provider引用，立即更新
        if (_announcementCarouselProvider != null) {
          _announcementCarouselProvider!
              .updateCarouselList(_carouselAnnouncements);
          _logger
              .i(' 緩存加載完成，已更新輪播Provider: ${_carouselAnnouncements.length} 個通告');
        }

        notifyListeners();
      } else {
        // 缓存中没有数据，也要更新轮播提供者（使用空列表）
        _announcements = [];
        _updateCarouselAnnouncements();

        if (_announcementCarouselProvider != null) {
          _announcementCarouselProvider!
              .updateCarouselList(_carouselAnnouncements);
          _logger.i(' 緩存中無數據，已更新輪播Provider（空列表）');
        }

        notifyListeners();
      }
    } catch (e) {
      _logger.e('从缓存加载通告数据失败', error: e);

      // 即使加载失败，也要确保轮播提供者被通知
      _announcements = [];
      _updateCarouselAnnouncements();

      if (_announcementCarouselProvider != null) {
        _announcementCarouselProvider!
            .updateCarouselList(_carouselAnnouncements);
        _logger.i(' 緩存加載失敗，已更新輪播Provider（空列表）');
      }

      notifyListeners();
    }
  }

  ///4，检查数据是否真的发生了变化
  bool _hasDataChanged(List<AnnouncementModel> newAnnouncements) {
    if (_announcements.length != newAnnouncements.length) {
      return true;
    }

    /// 判断通告list是否变化(只需要比对id即可比对顺序和数据是否对的上)
    for (int i = 0; i < _announcements.length; i++) {
      final old = _announcements[i];
      final newer = newAnnouncements[i];
      if (old.id != newer.id ||
          old.updatedAt != newer.updatedAt ||
          old.file.url != newer.file.url ||
          old.file.md5 != newer.file.md5) {
        return true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    _disposed = true;
    stopPeriodicUpdate();
    // 清理Provider引用
    _announcementCarouselProvider = null;
    super.dispose();
  }

  /// 开始定期更新通告数据
  void startPeriodicUpdate() {
    if (_isPeriodicUpdateActive) {
      _logger.i('开始定期更新通告数据');
      return;
    }

    // 获取更新间隔时间（从设置中获取，單位：分鈡）
    final updateIntervalMinutes =
        _appDataProvider.deviceSettings?.noticeUpdateDuration ?? 5;
    final updateIntervalSeconds = updateIntervalMinutes * 60;
    _isPeriodicUpdateActive = true;

    fetchNotices();

    // 设置定时器进行周期性更新
    _updateTimer =
        Timer.periodic(Duration(seconds: updateIntervalSeconds), (timer) {
      if (_isPeriodicUpdateActive) {
        fetchNotices();
      } else {
        timer.cancel();
      }
    });
  }

  /// 停止定期更新
  void stopPeriodicUpdate() {
    if (_updateTimer != null) {
      _updateTimer!.cancel();
      _updateTimer = null;
    }
    _isPeriodicUpdateActive = false;
  }

  /// 重新初始化Provider（当依赖变化时调用）
  void reinitialize() {
    stopPeriodicUpdate();
    _loadAnnouncementsFromCache();

    // 如果AppDataProvider已登录，重新启动定时更新
    Future.delayed(const Duration(milliseconds: 100), () {
      if (_appDataProvider.isLoggedIn) {
        startPeriodicUpdate();
      }
    });
  }

  Future<void> _smartUpdateAnnouncements(List<AnnouncementModel> incoming) =>
      refreshPlaylist<AnnouncementModel>(
        previous: _announcements,
        incoming: incoming,
        id: (item) => item.id,
        sameMedia: (a, b) =>
            a.file.url == b.file.url && a.file.md5 == b.file.md5,
        prepare: (item) async =>
            !_disposed &&
            await _fileManager.getFile(item.file, prefetch: true) != null,
        publish: (next) async {
          if (_disposed || !_hasDataChanged(next)) return;
          _announcements = next;
          _updateCarouselAnnouncements();
          _announcementCarouselProvider
              ?.updateCarouselList(_carouselAnnouncements);
          await _saveAnnouncementsToCache(_announcements);
          if (!_disposed) notifyListeners();
        },
      );

  ///6，fetchNotices,获取轮播通告数据（支持強制初始化）
  Future<void> fetchNotices({bool forceInit = false}) async {
    if (_disposed || _appDataProvider.token == null || _isLoading) return;
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      await cacheReady;
      final raw = await _apiClient.getCarouselNotices();
      final incoming = _parseAnnouncementList(raw);
      if (raw.isNotEmpty && incoming.isEmpty)
        throw const FormatException('Invalid notice playlist');
      if (!_disposed) await _smartUpdateAnnouncements(incoming);
    } catch (error, stack) {
      _logger.w('Notice refresh failed; retaining current playlist',
          error: error, stackTrace: stack);
    } finally {
      _isLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  // 7,更新轮播通告数组 - 只包含緊急和一般通告
  void _updateCarouselAnnouncements() {
    final filtered = _announcements
        .where((announcement) =>
            announcement.uiType == AnnouncementTypeUi.emergency ||
            announcement.uiType == AnnouncementTypeUi.general)
        .toList();

    // 若過濾後為空但原始非空，臨時使用全部通告參與輪播，避免通告區被清空
    if (filtered.isEmpty && _announcements.isNotEmpty) {
      _carouselAnnouncements = List<AnnouncementModel>.from(_announcements);
      _logger.i(' 警示：過濾後輪播通告為空，臨時使用全部通告進入輪播');
    } else {
      _carouselAnnouncements = filtered;
    }
  }

  // 获取轮播专用通告
  List<AnnouncementModel> getCarouselAnnouncements() {
    return _carouselAnnouncements;
  }

  // Interface to get a specific announcement by ID (if needed)
  AnnouncementModel? getNoticeById(int id) {
    try {
      return _announcements.firstWhere((notice) => notice.id == id);
    } catch (e) {
      return null; // Not found
    }
  }

  /// 设置轮播Provider引用
  void setCarouselProvider(AnnouncementCarouselProvider carouselProvider) {
    _announcementCarouselProvider = carouselProvider;
    _logger.i('设置通告轮播Provider引用');
  }
}
