import 'package:iboard_app/widgets/carousel/media_playback_watchdog.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:iboard_app/managers/file_manager.dart';
import 'package:iboard_app/models/ad_model.dart';
import 'package:iboard_app/utils/precise_video_pool_manager.dart' as precise;
import 'package:iboard_app/providers/ad_full_carousel_provider.dart';

import 'package:provider/provider.dart';
import 'dart:io';

class FullAdWidget extends StatefulWidget {
  final AdModel ad;
  final FileManager fileManager;
  final VoidCallback? onMediaFailed;
  final Function(String adId, Duration position)?
      onVideoProgressChanged; // 视频进度变化回掉
  final VoidCallback? onVideoDisposed; // 视频资源释放完成回掉
  final Duration? initialPlaybackPosition; // 初始播放位置

  const FullAdWidget({
    super.key,
    required this.ad,
    required this.fileManager,
    this.onMediaFailed,
    this.onVideoProgressChanged,
    this.onVideoDisposed,
    this.initialPlaybackPosition,
  });

  @override
  State<FullAdWidget> createState() => _FullAdWidgetState();
}

class _FullAdWidgetState extends State<FullAdWidget>
    with WidgetsBindingObserver {
  final _watchdog = MediaPlaybackWatchdog();
  bool _failed = false;
  VideoPlayerController? _videoController;

  void _reportFailure() {
    if (!mounted || _failed) return;
    _failed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onMediaFailed?.call();
    });
  }

  bool _isVideoInitialized = false;
  bool _isLoadingVideo = false;
  String? _errorMessage;
  String? _currentFilePath;
  bool _isReleasing = false;
  FullscreenAdProvider? _fullscreenAdProvider;
  late Future<File?> _adFileFuture;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _adFileFuture = widget.fileManager
        .getFile(widget.ad.file)
        .timeout(const Duration(seconds: 12), onTimeout: () => null);
    // 在 initState 中尝试获取 FullscreenAdProvider
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        _fullscreenAdProvider = context.read<FullscreenAdProvider>();
      } catch (e) {
        // 静默处理获取 Provider 失败
      }
    });

    // 仅在视频类型时初始化
    if (widget.ad.file.mimeType.startsWith('video/')) {
      // 延迟初始化，避免阻塞构建
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _initializeVideoPlayer();
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant FullAdWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ad.file.url != widget.ad.file.url ||
        oldWidget.ad.file.localFilePath != widget.ad.file.localFilePath) {
      _adFileFuture = widget.fileManager
          .getFile(widget.ad.file)
          .timeout(const Duration(seconds: 12), onTimeout: () => null);
    }
  }

  /// 初始化视频播放器
  Future<void> _initializeVideoPlayer() async {
    if (_videoController != null || !mounted) return;
    _fullscreenAdProvider ??= context.read<FullscreenAdProvider>();
    final fullscreenAdProvider = _fullscreenAdProvider!;

    setState(() {
      _isLoadingVideo = true;
      _errorMessage = null;
    });

    try {
      final File? localFile = await _adFileFuture;
      if (!mounted) return;

      if (localFile == null || !await localFile.exists()) {
        throw Exception('视频文件未缓存');
      }

      _currentFilePath = localFile.path;

      final controller = await fullscreenAdProvider.preciseVideoPoolManager
          .getInitializedController(
        filePath: _currentFilePath!,
        videoType: precise.VideoType.fullAd,
        autoPlay: true,
        looping: true,
        onError: () {
          if (mounted) {
            setState(() {
              _errorMessage = '视频控制器创建失败，显示默认广告';
              _isLoadingVideo = false;
            });
          }
        },
      );

      if (!mounted) {
        if (controller != null)
          await fullscreenAdProvider.preciseVideoPoolManager.releaseController(
            filePath: localFile.path,
            videoType: precise.VideoType.fullAd,
            forceDispose: true,
          );
        return;
      }
      if (controller == null) throw StateError('Video unavailable');
      _videoController = controller;
      controller.addListener(_onVideoProgressChanged);
      _watchdog.watch(controller, () => mounted && !_isReleasing, () {
        if (mounted) setState(() => _errorMessage = '廣告播放停滯');
        _reportFailure();
      });
      setState(() {
        _isVideoInitialized = true;
        _isLoadingVideo = false;
      });
    } catch (e) {
      _reportFailure();
      if (mounted) {
        setState(() {
          _isLoadingVideo = false;
          _errorMessage = '視頻加載失败';
          _isVideoInitialized = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _watchdog.stop();
    WidgetsBinding.instance.removeObserver(this);
    if (_isReleasing) {
      super.dispose();
      return;
    }

    _isReleasing = true;

    if (_videoController != null && _currentFilePath != null) {
      try {
        _videoController!.removeListener(_onVideoProgressChanged);
      } catch (e) {
        // 静默处理移除监听器错误
      }

      _releaseVideoControllerToPool();
      _videoController = null;
      _currentFilePath = null;
    }

    super.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    if (_videoController != null && _currentFilePath != null) {
      try {
        _videoController!.removeListener(_onVideoProgressChanged);
      } catch (_) {}
      _releaseVideoControllerToPool();
      _videoController = null;
      _currentFilePath = null;
      _isVideoInitialized = false;
    }
    super.didHaveMemoryPressure();
  }

  ///1，视频播放进度变化监听器
  void _onVideoProgressChanged() {
    try {
      if (_videoController != null &&
          _videoController!.value.isInitialized &&
          widget.onVideoProgressChanged != null &&
          mounted) {
        widget.onVideoProgressChanged!(widget.ad.id.toString(), Duration.zero);
      }
    } catch (e) {
      // 静默处理进度监听器错误
    }
  }

  ///5，释放视频控制器到池中
  Future<void> _releaseVideoControllerToPool() async {
    if (_videoController != null && _currentFilePath != null) {
      try {
        final fullscreenAdProvider = _fullscreenAdProvider;
        if (_videoController!.value.isPlaying) {
          await _videoController!.pause();
        }

        if (fullscreenAdProvider != null) {
          await fullscreenAdProvider.preciseVideoPoolManager.releaseController(
            filePath: _currentFilePath!,
            videoType: precise.VideoType.fullAd,
            forceDispose: true,
          );

          if (widget.onVideoDisposed != null) {
            widget.onVideoDisposed!();
          }
        }
      } catch (e) {
        // 静默处理释放控制器错误
      }

      _videoController = null;
      _currentFilePath = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: double.infinity,
      child: Stack(
        children: [
          // 广告内容显示
          _buildAdContent(),
        ],
      ),
    );
  }

  ///6，構建廣告內容
  Widget _buildAdContent() {
    // 根據文件類型顯示不同的內容
    if (widget.ad.file.mimeType.startsWith('image/')) {
      return _buildImageAd();
    } else if (widget.ad.file.mimeType.startsWith('video/')) {
      return _buildVideoAd();
    } else {
      return _buildDefaultAd();
    }
  }

  ///7，構建圖片廣告
  Widget _buildImageAd() {
    return FutureBuilder<File?>(
      future: _adFileFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            width: double.infinity,
            height: double.infinity,
            color: Colors.black,
            child: const Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          );
        }

        if (snapshot.hasData && snapshot.data != null) {
          final localFile = snapshot.data!;
          return SizedBox(
            width: double.infinity,
            height: double.infinity,
            child: Image.file(
              localFile,
              cacheWidth: (MediaQuery.sizeOf(context).width *
                      MediaQuery.devicePixelRatioOf(context))
                  .round()
                  .clamp(1, 1920),
              fit: BoxFit.fill,
              width: double.infinity,
              height: double.infinity,
              errorBuilder: (context, error, stackTrace) {
                _reportFailure();
                return _buildDefaultAd();
              },
            ),
          );
        }

        _reportFailure();
        return _buildDefaultAd();
      },
    );
  }

  ///9，構建視頻廣告
  Widget _buildVideoAd() {
    if (_isLoadingVideo) {
      return Container(
        width: double.infinity,
        height: double.infinity,
        color: Colors.black,
        child: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: Colors.white),
              SizedBox(height: 20),
              SelectableText(
                '正在加載視頻...',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_errorMessage != null ||
        !_isVideoInitialized ||
        _videoController == null) {
      return _buildDefaultAd();
    }

    if (_videoController != null && _videoController!.value.isInitialized) {
      final videoSize = _videoController!.value.size;
      return Container(
        width: double.infinity,
        height: double.infinity,
        color: Colors.black,
        child: FittedBox(
          fit: BoxFit.fill,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: videoSize.width == 0 ? 1 : videoSize.width,
            height: videoSize.height == 0 ? 1 : videoSize.height,
            child: VideoPlayer(_videoController!),
          ),
        ),
      );
    }

    return _buildDefaultAd();
  }

  ///10，構建默認廣告
  Widget _buildDefaultAd() {
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            const Color(0xFF2196F3).withValues(alpha: 0.8),
            const Color(0xFF1976D2).withValues(alpha: 0.9),
          ],
        ),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: Container(
              decoration: const BoxDecoration(),
            ),
          ),
          Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.3),
                      width: 2,
                    ),
                  ),
                  child: const Icon(
                    Icons.play_circle_outline,
                    size: 50,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  widget.ad.title,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                    shadows: [
                      Shadow(
                        offset: Offset(0, 2),
                        blurRadius: 4,
                        color: Colors.black54,
                      ),
                    ],
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                if (widget.ad.description.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40),
                    child: Text(
                      widget.ad.description,
                      style: const TextStyle(
                        fontSize: 16,
                        color: Colors.white,
                        shadows: [
                          Shadow(
                            offset: Offset(0, 1),
                            blurRadius: 2,
                            color: Colors.black54,
                          ),
                        ],
                      ),
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                const SizedBox(height: 30),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    ' 静态广告展示',
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.white,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
