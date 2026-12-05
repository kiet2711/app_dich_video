import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:dio/dio.dart';
import 'package:media_kit/media_kit.dart';
import 'package:convert/convert.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import '../../../data/model/history_item.dart';
import '../../../data/model/subtitle_document.dart';
import '../../../data/model/voice_model.dart';
import '../../../data/model/watch_later_item.dart';
import '../../../data/repository/history_repository.dart';
import '../../../data/repository/settings_repository.dart';
import '../../../data/repository/watch_later_repository.dart';
import '../../../domain/ai/live/live_pcm_stream_extractor.dart';
import '../../../domain/ai/live/live_stream_translator.dart';
import '../../../domain/ai/offline_mlkit_translator.dart';
import '../../../domain/media/audio_extractor.dart';
import '../../../domain/media/hongguo/feed_byte_cache_server.dart';
import '../../../domain/media/hongguo/hongguo_cloud_account_service.dart';
import '../../../domain/media/hongguo/hongguo_codec_capabilities.dart';
import '../../../domain/media/hongguo/hongguo_discovery_service.dart';
import '../../../domain/media/hongguo/hongguo_feed_warmup_service.dart';
import '../../../domain/media/hongguo/hongguo_local_engine.dart';
import '../../../domain/media/hongguo/hongguo_playback_routes.dart';
import '../../../domain/media/hongguo/hongguo_remote_video.dart';
import '../../../domain/media/hongguo/hongguo_similar_engine.dart';
import '../../../domain/media/hongguo/hongguo_stream_proxy_server.dart';
import '../hongguo_related_sheet.dart';
import '../hongguo_resolver_mode_selector.dart';
import '../../../domain/media/hongguo_resolver.dart';
import '../../../domain/media/multi_thread_downloader.dart';
import '../../../domain/media/network_header_helper.dart';
import '../../../domain/media/video_cache_manager.dart';
import '../../../domain/pipeline/subtitling_pipeline.dart';
import '../../../domain/tts/audio_file_validator.dart';
import '../../../domain/tts/tts_cache_helper.dart';
import '../../../domain/tts/tts_generation_manager.dart';
import '../../../player/app_player_controller.dart';
import '../../../player/tts_audio_scheduler.dart';
import '../../player/dual_volume_sheet.dart';
import '../../player/live_translate_sheet.dart';
import '../../player/subtitle_control_sheet.dart';
import '../../player/subtitle_overlay.dart';
import '../../settings/settings_screen.dart';
import '../../theme/app_theme.dart';

export '../../../domain/media/hongguo/hongguo_feed_warmup_service.dart'
    show FeedDramaPageItem;

/// Tính trạng thái ban đầu của nút Tự đổi tập khi mở Feed.
/// Ở trang lướt đề xuất thông thường (`isDramaEpisodeMode == false`), luôn reset về tắt (`false`).
bool resolveHongguoFeedAutoNextOnBootstrap({
  required bool isDramaEpisodeMode,
  required bool persistedSetting,
}) => isDramaEpisodeMode && persistedSetting;

/// Hành động tự động bật phụ đề/lồng tiếng ngay khi mở Feed từ trang chi tiết phim.
enum HongguoFeedInitialAction { none, vietsub, dubbing }

/// Màn hình lướt video ngắn Hồng Quả dạng Shorts / TikTok Feed
/// Thiết kế chuẩn 90% giao diện gốc ByteDance / Douyin Short Drama:
/// - Hai chế độ liền mạch: Lướt khám phá (Discover Feed) và Xem trọn bộ (Drama Episode Mode)
/// - Bottom Sheet chọn tập chuẩn ByteDance với phân trang dải tập (1-30, 31-60...), lưới 6 cột và icon sóng nhạc 'ıll'
/// - Thanh tua Scrubber cảm ứng mượt mà với bong bóng thời gian thực
/// - Bộ điều tốc độ phát (1.0x, 1.25x, 1.5x, 2.0x) và nút xoay toàn màn hình
class HongguoFeedScreen extends StatefulWidget {
  final HongguoDramaDetail? initialDrama;
  final int initialEpisodeIndex;
  final int? initialPositionMs;
  final HongguoFeedInitialAction initialTranslationAction;
  final List<HongguoDramaItem>? discoverDramas;
  @visibleForTesting
  final bool enablePlayer;
  @visibleForTesting
  static bool? testOverrideEnablePlayer;

  const HongguoFeedScreen({
    super.key,
    this.initialDrama,
    this.initialEpisodeIndex = 1,
    this.initialPositionMs,
    this.initialTranslationAction = HongguoFeedInitialAction.none,
    this.discoverDramas,
    this.enablePlayer = true,
  });

  @override
  State<HongguoFeedScreen> createState() => _HongguoFeedScreenState();
}

class _HongguoFeedScreenState extends State<HongguoFeedScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final HongguoResolver _resolver = HongguoResolver();
  late PageController _pageController;

  bool get _effectiveEnablePlayer =>
      HongguoFeedScreen.testOverrideEnablePlayer ?? widget.enablePlayer;

  // Danh sách các trang hiện đang hiển thị
  final List<FeedDramaPageItem> _feedItems = [];
  int _currentIndex = 0;
  bool _isLoadingMore = false;
  bool _isInitialFeedLoading = false;
  String? _feedLoadError;

  // Quản lý chế độ: Đang lướt khám phá nhiều phim (false) hay đang xem các tập của 1 phim (true)
  bool _isDramaEpisodeMode = false;
  HongguoDramaDetail? _currentDramaDetail;
  // Lưu lại danh sách khám phá để quay về khi bấm Back
  List<FeedDramaPageItem> _savedDiscoverItems = [];
  int _savedDiscoverIndex = 0;

  // Quản lý 4 Tab khám phá giống app Hồng Quả gốc:
  // 'follow' (Quan tâm) | 'comic' (Mạn kịch) | 'real' (Người thật) | 'discover' (Đề xuất)
  static const String _tabFollow = 'follow';
  static const String _tabComic = 'comic';
  static const String _tabReal = 'real';
  static const String _tabDiscover = 'discover';

  String _currentFeedTab = _tabDiscover;
  HongguoDiscoveryCursor? _comicCursor;
  HongguoDiscoveryCursor? _realCursor;
  HongguoDiscoverySelection? _comicSelectionOverride;
  HongguoDiscoverySelection? _realSelectionOverride;
  int _followSeedOffset = 0;

  void _saveFeedPreferences() {
    if (_settings == null || _isDramaEpisodeMode) return;
    _settings!.hongguoFeedTab = _currentFeedTab;
  }

  // Lưu vị trí video đang xem của từng tab để khôi phục mượt mà như TikTok
  final Map<String, int> _tabCurrentIndices = {
    _tabFollow: 0,
    _tabComic: 0,
    _tabReal: 0,
    _tabDiscover: 0,
  };

  // Cache danh sách cho từng tab để chuyển qua lại mượt mà không phải tải lại
  final List<FeedDramaPageItem> _followFeedItems = [];
  final List<FeedDramaPageItem> _comicFeedItems = [];
  final List<FeedDramaPageItem> _realFeedItems = [];
  final List<FeedDramaPageItem> _discoverFeedItems = [];

  // Pool player tinh gọn chuẩn TikTok: 1 active + tối đa 2 standby (N+1 & N-1 = tối đa 3 decoder,
  // an toàn phần cứng trên mọi máy Android/iOS), kết hợp FeedByteCacheServer nạp trước 1.5MB đầu
  // của N+1..N+4 và giữ chunk của N-1..N-4 trong RAM/Disk LRU.
  static const int _maxStandbyPlayers = 2;
  AppPlayerController? _activeController;
  String? _activeMediaKey;
  final List<_FeedStandbyEntry> _standbyEntries = [];
  int? _activePageIndex;
  int _dramaEpisodeSessionKey = 0;
  int _feedGeneration = 0;
  int _activationRequestId = 0;
  Future<void> _playerSwitchTail = Future<void>.value();

  // Nguồn phát trực tiếp (URL + Content Key CENC) đã nạp trước trong RAM
  final Map<String, HongguoFeedPreparedSource> _preloadedSources = {};
  final Set<String> _preloadingMediaKeys = {};

  // Bộ bảo vệ băng thông và nạp trước bậc thang (Bandwidth Gatekeeper)
  CancelToken? _cascadingPreloadCancelToken;

  void _cancelCascadingPreload() {
    final token = _cascadingPreloadCancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel('Bandwidth gatekeeper: prioritizing active stream');
    }
    _cascadingPreloadCancelToken = null;
  }

  void _scheduleCascadingPreloadIfNeeded() {
    if (!mounted || _isPlayerBuffering || _activeController == null) return;
    if (!_activeController!.value.isPlaying || _isManuallyPaused) return;
    Future.delayed(const Duration(milliseconds: 350), () {
      if (!mounted || _isPlayerBuffering || _activeController == null) return;
      if (!_activeController!.value.isPlaying || _isManuallyPaused) return;
      if (_cascadingPreloadCancelToken == null ||
          _cascadingPreloadCancelToken!.isCancelled) {
        unawaited(_preloadAheadEpisodes(_currentIndex));
      }
    });
  }

  // Watchdog giám sát chống đứng hình 1s & hạ cấp tự động
  Timer? _stallWatchdog;
  Duration _lastObservedPos = Duration.zero;
  int _stallTickCount = 0;
  String _preferredQuality = '1080';
  HongguoVideoInfo? _activeVideoInfo;
  final Set<String> _excludedRenditionKeys = <String>{};
  int _downgradeAttempts = 0;
  bool _isRecoveringDowngrade = false;
  StreamSubscription<String>? _errorSub;

  bool _isLoadingVideo = false;
  bool _showLoadingIndicator = false;
  bool _isPlayerBuffering = false;
  String? _errorMessage;
  bool _isManuallyPaused = false;
  bool _showPlayPauseAnim = false;
  Timer? _loadingIndicatorTimer;

  // Animation thả tim khi double tap
  bool _showHeartAnim = false;
  Offset _heartAnimPos = Offset.zero;

  // Tốc độ phát video & cử chỉ giữ cạnh 2x kiểu TikTok
  double _playbackSpeed = 1.0;
  bool _isTemp2xActive = false;
  bool _isHoldingSide2x = false;
  bool _temp2xWillLock = false;
  bool _is2xLocked = false;
  double _speedBeforeTemp2x = 1.0;
  double _speedBeforeLock2x = 1.0;

  // Trạng thái kéo thanh tua (Scrubber)
  bool _isScrubbing = false;
  double _scrubValue = 0.0; // 0.0 -> 1.0

  // Chế độ xoay màn hình ngang
  bool _isLandscapeFullscreen = false;

  // Chế độ ẩn toàn bộ giao diện để xem không bị che (Clean View Mode)
  bool _isCleanMode = false;
  double _edgeSwipeDistance = 0.0;

  // Quản lý mở rộng mô tả phim
  bool _isDescriptionExpanded = false;

  // Subscriptions của Player
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _bufferingSub;
  Duration _currentPos = Duration.zero;
  Duration _currentDur = Duration.zero;
  final ValueNotifier<int> _playbackRevision = ValueNotifier<int>(0);

  // Cấu hình ứng dụng và phụ đề
  SettingsRepository? _settings;
  String _resolverEngine = 'local';

  // Quản lý Phụ đề & Lồng tiếng trực tiếp trên Feed (Key là duy nhất: {seriesId}_ep{episodeIndex})
  final Map<String, SubtitleDocument> _episodeDocuments = {};

  /// Định danh duy nhất cho tài liệu phụ đề của từng video
  String _getVideoDocKey(FeedDramaPageItem item) {
    return '${item.detail.seriesId}_ep${item.episodeIndex}';
  }

  bool _isTranslationEnabled = true;
  bool _showLiveBtnOutside = false;
  bool _showSaveBtnOutside = false;
  bool _showSimilarBtnOutside = false;
  bool _showHideBtnOutside = false;
  final Set<String> _translatingTitles = <String>{};
  final Set<String> _translatingIntros = <String>{};
  bool _showSubtitles = true;
  bool _isTtsActive = false;
  TtsAudioScheduler? _ttsScheduler;
  LiveStreamTranslator? _liveTranslator;
  bool _waitingLiveWarmupResume = false;
  Timer? _liveWarmupTimeoutTimer;

  // Trạng thái dịch trực tiếp của tập hiện tại
  bool _isTranslatingCurrent = false;
  bool _translatingWithTts = false;
  double _translationProgress = 0.0;
  String _translationStatus = '';

  // Quản lý Tự động chuyển tập và Dịch trước ngầm (Pre-translation Queue)
  bool _isAutoNextEpisode = false;
  int _preTranslateCount = 2;
  String _preTranslateMode = 'sub_and_tts'; // 'sub_and_tts' | 'sub_only'
  bool _isPreTranslating = false;
  int _preTranslateToken = 0;
  StreamSubscription<bool>? _completedSub;
  int? _pendingInitialSeekMs;
  Timer? _pageActivateDebounce;
  bool _isPageScrolling = false;
  int? _pendingScrollSettleIndex;
  bool _wasPlayingBeforeBackground = false;
  DateTime _lastHistoryPositionSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastHistorySavedPositionMs = -1;
  String? _lastMarkedWatchedDocKey;
  static const Duration _historyPositionSaveInterval = Duration(seconds: 4);

  /// Reset trạng thái nút Tự đổi tập về tắt hẳn khi rời chế độ xem trọn bộ về trang lướt bình thường.
  void _resetAutoNextState({bool syncPlaylistLoop = true}) {
    _isAutoNextEpisode = false;
    _isPreTranslating = false;
    _preTranslateToken++;
    _settings?.hongguoAutoNextEpisode = false;
    if (syncPlaylistLoop) {
      unawaited(_activeController?.player.setPlaylistMode(PlaylistMode.loop));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pendingInitialSeekMs =
        (widget.initialPositionMs != null && widget.initialPositionMs! > 0)
        ? widget.initialPositionMs
        : null;
    _initFeedData();
    _pageController = PageController(initialPage: _currentIndex);
    if (_effectiveEnablePlayer) {
      _activeController = AppPlayerController(bufferSizeMb: 32);
      _listenToPlayerStreams();
      _startStallWatchdog();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _bootstrapFeed();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _cancelCascadingPreload();
      _flushCurrentFeedPlaybackPosition();
      final isPlayingNow = _activeController?.value.isPlaying ?? false;
      if (!_wasPlayingBeforeBackground && !_isManuallyPaused && isPlayingNow) {
        _wasPlayingBeforeBackground = true;
        unawaited(_activeController?.player.pause());
        _ttsScheduler?.pause();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_wasPlayingBeforeBackground &&
          !_isManuallyPaused &&
          _activeController != null &&
          !_activeController!.isDisposed) {
        _wasPlayingBeforeBackground = false;
        unawaited(_activeController!.player.play());
        _ttsScheduler?.resume();
        _scheduleCascadingPreloadIfNeeded();
      }
    }
  }

  String _mediaKey(FeedDramaPageItem item) =>
      '${item.detail.seriesId}:${item.episodeIndex}';

  bool _isCurrentMedia(int index, String mediaKey) {
    return mounted &&
        index == _currentIndex &&
        index >= 0 &&
        index < _feedItems.length &&
        _mediaKey(_feedItems[index]) == mediaKey;
  }

  bool _isActivationCurrent({
    required int requestId,
    required int feedGeneration,
    required String mediaKey,
  }) {
    return mounted &&
        requestId == _activationRequestId &&
        feedGeneration == _feedGeneration &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length &&
        _mediaKey(_feedItems[_currentIndex]) == mediaKey;
  }

  AppPlayerController? _standbyControllerForMediaKey(String? mediaKey) {
    if (mediaKey == null || mediaKey.isEmpty) return null;
    for (final entry in _standbyEntries) {
      if (entry.ready &&
          entry.mediaKey == mediaKey &&
          !entry.controller.isDisposed &&
          !identical(entry.controller, _activeController)) {
        return entry.controller;
      }
    }
    return null;
  }

  void _disposeStandbyPlayers() {
    for (final entry in _standbyEntries) {
      entry.requestId++;
      entry.mediaKey = null;
      entry.ready = false;
      entry.switchTail = Future<void>.value();
      if (!identical(entry.controller, _activeController) &&
          !entry.controller.isDisposed) {
        entry.controller.dispose();
      }
    }
    _standbyEntries.clear();
  }

  void _cancelPendingStandbyForMediaKey(String mediaKey) {
    for (final entry in _standbyEntries) {
      if (entry.mediaKey == mediaKey && !entry.ready) {
        entry.requestId++;
        entry.mediaKey = null;
        entry.ready = false;
        unawaited(entry.controller.muteAndPause());
      }
    }
  }

  void _replacePageController(int initialPage) {
    final oldController = _pageController;
    _pageController = PageController(initialPage: initialPage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController.dispose();
    });
  }

  bool get _isExploreSessionCacheable =>
      widget.initialDrama == null &&
      (widget.discoverDramas == null || widget.discoverDramas!.isEmpty);

  bool _hydrateExploreSessionCache() {
    if (!_isExploreSessionCacheable) return false;
    final cache = HongguoFeedSessionCache.instance;
    if (!cache.isCacheValidForCurrentAccount()) {
      cache.invalidateCache();
      return false;
    }
    if (!cache.hasAnyDiscoverItems) return false;

    _currentFeedTab = _normalizeFeedTab(cache.currentTab);
    _followFeedItems
      ..clear()
      ..addAll(cache.tabItems[HongguoFeedSessionCache.tabFollow] ?? const []);
    _comicFeedItems
      ..clear()
      ..addAll(cache.tabItems[HongguoFeedSessionCache.tabComic] ?? const []);
    _realFeedItems
      ..clear()
      ..addAll(cache.tabItems[HongguoFeedSessionCache.tabReal] ?? const []);
    _discoverFeedItems
      ..clear()
      ..addAll(
        cache.tabItems[HongguoFeedSessionCache.tabDiscover] ?? const [],
      );

    for (final entry in cache.tabIndices.entries) {
      _tabCurrentIndices[entry.key] = entry.value;
    }

    _comicCursor = cache.comicCursor;
    _realCursor = cache.realCursor;
    _comicSelectionOverride = cache.comicSelectionOverride;
    _realSelectionOverride = cache.realSelectionOverride;
    _followSeedOffset = cache.followSeedOffset;

    var activeList = _cacheListForTab(_currentFeedTab);
    if (activeList.isEmpty) {
      for (final tabKey in const [
        _tabDiscover,
        _tabReal,
        _tabComic,
        _tabFollow,
      ]) {
        final candidate = _cacheListForTab(tabKey);
        if (candidate.isNotEmpty) {
          _currentFeedTab = tabKey;
          activeList = candidate;
          break;
        }
      }
    }

    if (activeList.isEmpty) return false;

    _feedItems
      ..clear()
      ..addAll(activeList);
    _currentIndex = (_tabCurrentIndices[_currentFeedTab] ?? 0).clamp(
      0,
      _feedItems.length - 1,
    );
    _tabCurrentIndices[_currentFeedTab] = _currentIndex;

    for (final entry in cache.preparedSources.entries) {
      if (entry.value.isFresh) {
        _preloadedSources[entry.key] = entry.value;
      }
    }

    if (_pendingInitialSeekMs == null && _feedItems.isNotEmpty) {
      final restoredPosMs =
          cache.lastPositionMsByMediaKey[_mediaKey(_feedItems[_currentIndex])];
      if (restoredPosMs != null && restoredPosMs > 1500) {
        _pendingInitialSeekMs = restoredPosMs;
      }
    }
    return true;
  }

  void _saveSessionToCache() {
    if (!_isExploreSessionCacheable) return;
    final activeList = !_isDramaEpisodeMode
        ? _feedItems
        : _savedDiscoverItems;
    final activeIndex = !_isDramaEpisodeMode
        ? _currentIndex
        : _savedDiscoverIndex;

    if (!_isDramaEpisodeMode) {
      _tabCurrentIndices[_currentFeedTab] = _currentIndex;
      _cacheListForTab(_currentFeedTab)
        ..clear()
        ..addAll(_feedItems);
    } else if (_savedDiscoverItems.isNotEmpty) {
      _tabCurrentIndices[_currentFeedTab] = _savedDiscoverIndex.clamp(
        0,
        _savedDiscoverItems.length - 1,
      );
      _cacheListForTab(_currentFeedTab)
        ..clear()
        ..addAll(_savedDiscoverItems);
    }

    String? activeMediaKey;
    int? activePosMs;
    if (!_isDramaEpisodeMode &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length) {
      activeMediaKey = _mediaKey(_feedItems[_currentIndex]);
      activePosMs =
          _activeController?.value.position.inMilliseconds ??
          _currentPos.inMilliseconds;
    }

    HongguoFeedSessionCache.instance.saveSessionState(
      activeTab: _currentFeedTab,
      activeIndex: activeIndex,
      activeFeedItems: activeList,
      followItems: _followFeedItems,
      comicItems: _comicFeedItems,
      realItems: _realFeedItems,
      discoverItems: _discoverFeedItems,
      indices: _tabCurrentIndices,
      comicCursor: _comicCursor,
      realCursor: _realCursor,
      comicSelectionOverride: _comicSelectionOverride,
      realSelectionOverride: _realSelectionOverride,
      followSeedOffset: _followSeedOffset,
      sources: _preloadedSources,
      activeMediaKey: activeMediaKey,
      activePositionMs: activePosMs,
    );
  }

  Future<void> _bootstrapFeed() async {
    if (_isExploreSessionCacheable && _feedItems.isEmpty && mounted) {
      setState(() {
        _isInitialFeedLoading = true;
        _feedLoadError = null;
      });
    }

    await HongguoCloudAccountService.instance.initialize();
    final settings = await SettingsRepository.getInstance();
    if (!mounted) return;

    if (_isExploreSessionCacheable &&
        !HongguoFeedSessionCache.instance.isCacheValidForCurrentAccount()) {
      HongguoFeedSessionCache.instance.invalidateCache();
      _followFeedItems.clear();
      _comicFeedItems.clear();
      _realFeedItems.clear();
      _discoverFeedItems.clear();
      _feedItems.clear();
      _preloadedSources.clear();
      _currentIndex = 0;
    }

    setState(() {
      _settings = settings;
      _isTranslationEnabled = settings.hongguoTranslateEnabled;
      _showLiveBtnOutside = settings.hongguoFeedShowLiveButton;
      _showSaveBtnOutside = settings.hongguoFeedShowSaveButton;
      _showSimilarBtnOutside = settings.hongguoFeedShowSimilarButton;
      _showHideBtnOutside = settings.hongguoFeedShowHideButton;
      _preferredQuality = settings.hongguoPreferredQuality;
      _resolverEngine = settings.hongguoVideoResolverEngine;
      _playbackSpeed = settings.hongguoPlaybackSpeed;
      _liveTranslator?.dispose();
      _liveTranslator = _createLiveTranslator(settings);
      _isAutoNextEpisode = resolveHongguoFeedAutoNextOnBootstrap(
        isDramaEpisodeMode: _isDramaEpisodeMode,
        persistedSetting: settings.hongguoAutoNextEpisode,
      );
      if (!_isDramaEpisodeMode && settings.hongguoAutoNextEpisode) {
        settings.hongguoAutoNextEpisode = false;
      }
      _preTranslateCount = settings.hongguoPreTranslateCount;
      _preTranslateMode = settings.hongguoPreTranslateMode;
    });

    if (_isExploreSessionCacheable && _feedItems.isEmpty) {
      if (HongguoFeedSessionCache.instance.isWarmupInFlight) {
        await HongguoFeedSessionCache.instance.waitForWarmupIfRunning();
        if (!mounted) return;
      }
      if (_hydrateExploreSessionCache()) {
        _dramaEpisodeSessionKey++;
        _replacePageController(_currentIndex);
        setState(() {
          _isInitialFeedLoading = false;
          _feedLoadError = null;
        });
      }
    }

    final targetFeedTab = (_isExploreSessionCacheable && _feedItems.isNotEmpty)
        ? _currentFeedTab
        : _normalizeFeedTab(settings.hongguoFeedTab);
    final shouldReload =
        _feedItems.isEmpty || targetFeedTab != _currentFeedTab;

    if (!_isDramaEpisodeMode && shouldReload) {
      await _switchFeedTab(targetFeedTab, forceReload: true);
      if (mounted && _feedItems.isEmpty) {
        setState(() {
          _isInitialFeedLoading = false;
          _feedLoadError =
              'Chưa tải được nguồn phim đề xuất. Chạm Thử lại để kết nối lại.';
        });
      }
      return;
    }

    if (mounted && (_isInitialFeedLoading || _feedLoadError != null)) {
      setState(() {
        _isInitialFeedLoading = false;
        _feedLoadError = null;
      });
    }
    _prefetchAdjacentTranslations(_currentIndex);
    await _activatePage(_currentIndex);
    if (_effectiveEnablePlayer &&
        mounted &&
        widget.initialTranslationAction != HongguoFeedInitialAction.none &&
        _feedItems.isNotEmpty &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length) {
      final wantDubbing =
          widget.initialTranslationAction == HongguoFeedInitialAction.dubbing;
      unawaited(
        _translateCurrentEpisode(
          enableTts: wantDubbing,
          forceEnableSubtitles: !wantDubbing,
        ),
      );
    }
  }

  String _displayTitleFor(HongguoDramaDetail detail) {
    if (!_isTranslationEnabled) return detail.title;
    return OfflineMlKitTranslator.getCachedTitle(detail.title) ?? detail.title;
  }

  String _displayIntroFor(HongguoDramaDetail detail) {
    if (detail.intro.isEmpty) return '';
    if (!_isTranslationEnabled) return detail.intro;
    return OfflineMlKitTranslator.getCachedIntro(detail.intro) ?? detail.intro;
  }

  void _ensureMetadataTranslated(FeedDramaPageItem item) {
    if (!_isTranslationEnabled || !mounted) return;
    final rawTitle = item.detail.title.trim();
    if (rawTitle.isNotEmpty &&
        OfflineMlKitTranslator.getCachedTitle(rawTitle) == null &&
        _translatingTitles.add(rawTitle)) {
      OfflineMlKitTranslator.translateHongguoTitle(rawTitle)
          .then((_) {
            _translatingTitles.remove(rawTitle);
            if (mounted && _isTranslationEnabled) {
              setState(() {});
            }
          })
          .catchError((_) {
            _translatingTitles.remove(rawTitle);
          });
    }

    final rawIntro = item.detail.intro.trim();
    if (rawIntro.isNotEmpty &&
        OfflineMlKitTranslator.getCachedIntro(rawIntro) == null &&
        _translatingIntros.add(rawIntro)) {
      OfflineMlKitTranslator.translateHongguoIntro(rawIntro)
          .then((_) {
            _translatingIntros.remove(rawIntro);
            if (mounted && _isTranslationEnabled) {
              setState(() {});
            }
          })
          .catchError((_) {
            _translatingIntros.remove(rawIntro);
          });
    }
  }

  void _prefetchAdjacentTranslations(int centerIndex) {
    if (!_isTranslationEnabled || !mounted) return;
    for (var offset = 0; offset <= 1; offset++) {
      final idx = centerIndex + offset;
      if (idx >= 0 && idx < _feedItems.length) {
        _ensureMetadataTranslated(_feedItems[idx]);
      }
    }
  }

  void _toggleFeedTranslation({bool showSnackBar = true}) {
    HapticFeedback.lightImpact();
    final nextVal = !_isTranslationEnabled;
    setState(() {
      _isTranslationEnabled = nextVal;
    });
    _settings?.hongguoTranslateEnabled = nextVal;
    if (nextVal) {
      _prefetchAdjacentTranslations(_currentIndex);
    }
    if (!showSnackBar) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              nextVal ? Icons.translate_rounded : Icons.translate_outlined,
              color: nextVal ? AppColors.primaryEmerald : Colors.white70,
              size: 16,
            ),
            const SizedBox(width: 8),
            Text(
              nextVal
                  ? 'Đã bật tự động dịch tiêu đề & mô tả'
                  : 'Đã tắt dịch — hiển thị nguyên văn tiếng Trung',
              style: const TextStyle(fontSize: 12.5),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF22242A),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 1600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  /// Tạo item lướt ngẫu nhiên từ tập 1-10 theo yêu cầu người dùng
  FeedDramaPageItem _createFeedDramaItem(HongguoDramaItem drama) {
    return HongguoFeedSessionCache.instance.createFeedDramaItem(drama);
  }

  /// Ưu tiên hiển thị các phim chưa xem lên đầu, loại bỏ các phim đã xem để tránh lặp lại
  List<HongguoDramaItem> _prioritizeUnwatchedDramas(
    List<HongguoDramaItem> dramas, {
    bool strictFilter = false,
  }) {
    final seen = _settings?.hongguoSeenSeriesIds.toSet() ?? <String>{};
    return HongguoFeedSessionCache.instance.prioritizeUnwatchedDramas(
      dramas,
      seenSeriesIds: seen,
      strictFilter: strictFilter,
    );
  }

  void _initFeedData() {
    if (widget.initialDrama != null) {
      _isDramaEpisodeMode = true;
      _currentDramaDetail = widget.initialDrama;
      _populateDramaEpisodes(
        _currentDramaDetail!,
        initialEpisode: widget.initialEpisodeIndex,
      );
    } else if (widget.discoverDramas != null &&
        widget.discoverDramas!.isNotEmpty) {
      _isDramaEpisodeMode = false;
      final sorted = _prioritizeUnwatchedDramas(
        List<HongguoDramaItem>.from(widget.discoverDramas!),
      );
      for (final drama in sorted) {
        final item = _createFeedDramaItem(drama);
        _feedItems.add(item);
        _discoverFeedItems.add(item);
      }
      _currentIndex = 0;
    } else {
      _isDramaEpisodeMode = false;
      if (!_hydrateExploreSessionCache()) {
        _currentFeedTab = _normalizeFeedTab(
          HongguoFeedSessionCache.instance.currentTab,
        );
        _currentIndex = 0;
        _isInitialFeedLoading = true;
      }
    }
  }

  HongguoDramaDetail _dramaItemToDetail(HongguoDramaItem drama) =>
      HongguoFeedSessionCache.dramaItemToDetail(drama);

  void _populateDramaEpisodes(
    HongguoDramaDetail detail, {
    int initialEpisode = 1,
  }) {
    _disposeStandbyPlayers();
    _feedGeneration++;
    _activationRequestId++;
    _feedItems.clear();
    _preloadedSources.clear();
    _preloadingMediaKeys.clear();

    final episodes = detail.episodes;
    final total = episodes.isNotEmpty
        ? episodes.length
        : (detail.totalEpisodes > 0 ? detail.totalEpisodes : 1);

    for (var i = 1; i <= total; i++) {
      final vid = (episodes.isNotEmpty && i <= episodes.length)
          ? episodes[i - 1].vid
          : '';
      _feedItems.add(
        FeedDramaPageItem(detail: detail, episodeIndex: i, vid: vid),
      );
    }

    _currentIndex = (initialEpisode - 1).clamp(
      0,
      math.max(0, _feedItems.length - 1),
    );
  }

  void _listenToPlayerStreams() {
    _posSub?.cancel();
    _bufferingSub?.cancel();
    _completedSub?.cancel();
    _errorSub?.cancel();

    _errorSub = _activeController?.player.stream.error.listen((errMsg) {
      if (!mounted || errMsg.trim().isEmpty || _isRecoveringDowngrade) return;
      debugPrint('[HongguoFeedScreen] ⚠️ Player stream error: $errMsg');
      unawaited(_attemptFeedAutoDowngrade(_currentIndex, reason: errMsg));
    });

    _posSub = _activeController?.player.stream.position.listen((pos) {
      if (!mounted) return;
      final dur = _activeController?.player.state.duration ?? Duration.zero;
      if (!_isScrubbing) {
        _currentPos = pos;
        _currentDur = dur;
        _playbackRevision.value++;

        if (_pendingInitialSeekMs == null &&
            pos.inMilliseconds >= 1500 &&
            _currentIndex >= 0 &&
            _currentIndex < _feedItems.length) {
          final currentItem = _feedItems[_currentIndex];
          unawaited(
            _persistFeedPlaybackPosition(
              currentItem,
              positionMs: pos.inMilliseconds,
              durationMs: dur.inMilliseconds,
              allowCreateForTrackedSeries: true,
            ),
          );
        }

        if (_isTtsActive &&
            _ttsScheduler != null &&
            _activeController != null) {
          _ttsScheduler!.onVideoStateUpdate(
            positionMs: pos.inMilliseconds,
            isPlaying: _activeController!.value.isPlaying && !_isManuallyPaused,
            isBuffering: _isPlayerBuffering,
            isScrubbing: _isScrubbing,
            playbackSpeed: _playbackSpeed,
          );
        }
        if (_liveTranslator != null &&
            _liveTranslator!.isEnabled &&
            _activeController != null) {
          final isPlaying =
              _activeController!.value.isPlaying && !_isManuallyPaused;
          if (_waitingLiveWarmupResume && isPlaying) {
            _cancelLiveWarmupPause(finishTranslatorWarmup: true);
          }
          _liveTranslator!.onVideoStateUpdate(
            positionMs: pos.inMilliseconds,
            isPlaying: _waitingLiveWarmupResume ? true : isPlaying,
            isBuffering: _isPlayerBuffering,
            isScrubbing: _isScrubbing,
            playbackSpeed: _playbackSpeed,
          );
        }
      }
    });

    _bufferingSub = _activeController?.player.stream.buffering.listen((
      buffering,
    ) {
      if (!mounted) return;
      _isPlayerBuffering = buffering;
      if (buffering) {
        _stallTickCount = 0;
        _cancelCascadingPreload(); // 🛑 BẢO VỆ BĂNG THÔNG: Dừng ngay preload khi video chính bị khựng!
      } else {
        _scheduleCascadingPreloadIfNeeded();
      }
      if (_isTtsActive && _ttsScheduler != null && _activeController != null) {
        _ttsScheduler!.onVideoStateUpdate(
          positionMs: _currentPos.inMilliseconds,
          isPlaying: _activeController!.value.isPlaying && !_isManuallyPaused,
          isBuffering: buffering,
          isScrubbing: _isScrubbing,
          playbackSpeed: _playbackSpeed,
        );
      }
      if (_liveTranslator != null &&
          _liveTranslator!.isEnabled &&
          _activeController != null) {
        _liveTranslator!.onVideoStateUpdate(
          positionMs: _currentPos.inMilliseconds,
          isPlaying: _waitingLiveWarmupResume
              ? true
              : (_activeController!.value.isPlaying && !_isManuallyPaused),
          isBuffering: buffering,
          isScrubbing: _isScrubbing,
          playbackSpeed: _playbackSpeed,
        );
      }
    });

    _completedSub = _activeController?.player.stream.completed.listen((
      completed,
    ) {
      if (completed && _isAutoNextEpisode && !_isScrubbing && mounted) {
        _handleAutoNextEpisode();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageActivateDebounce?.cancel();
    _flushCurrentFeedPlaybackPosition();
    _saveSessionToCache();
    _cancelCascadingPreload();
    _activationRequestId++;
    _feedGeneration++;
    _completedSub?.cancel();
    _errorSub?.cancel();
    _stallWatchdog?.cancel();
    unawaited(HongguoCloudAccountService.instance.flushPendingProgress());
    _loadingIndicatorTimer?.cancel();
    _liveWarmupTimeoutTimer?.cancel();
    _posSub?.cancel();
    _bufferingSub?.cancel();
    _pageController.dispose();
    _ttsScheduler?.dispose();
    _ttsScheduler = null;
    _liveTranslator?.dispose();
    _liveTranslator = null;
    _disposeStandbyPlayers();
    _activeController?.dispose();
    _activeController = null;
    _preloadedSources.clear();
    _preloadingMediaKeys.clear();
    _playbackRevision.dispose();
    // Khôi phục hướng màn hình dọc nếu đang xoay ngang
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    super.dispose();
  }

  void _startStallWatchdog() {
    _stallWatchdog?.cancel();
    _stallWatchdog = Timer.periodic(const Duration(milliseconds: 350), (_) {
      if (!mounted ||
          _activeController == null ||
          _isManuallyPaused ||
          _isLoadingVideo) {
        return;
      }
      final player = _activeController!.player;
      final isPlaying = _activeController!.value.isPlaying;
      final currentPos = player.state.position;

      if (_isPlayerBuffering) {
        _stallTickCount = 0;
        _lastObservedPos = currentPos;
        return;
      }

      if (isPlaying &&
          currentPos > Duration.zero &&
          currentPos == _lastObservedPos) {
        _stallTickCount++;
        if (_stallTickCount == 4) {
          debugPrint(
            '[HongguoFeedScreen] ⚡ Phục hồi phát video tại $currentPos',
          );
          player.play();
        } else if (_stallTickCount == 12) {
          debugPrint(
            '[HongguoFeedScreen] 🔁 Kích lại nhịp phát (pause->play) tại $currentPos',
          );
          unawaited(() async {
            await player.pause();
            if (!mounted ||
                _isManuallyPaused ||
                _activeController?.player != player) {
              return;
            }
            await player.play();
          }());
        } else if (_stallTickCount >= 55 && !_isRecoveringDowngrade) {
          _stallTickCount = 0;
          unawaited(
            _attemptFeedAutoDowngrade(_currentIndex, reason: 'stall_20s'),
          );
        }
      } else {
        _stallTickCount = 0;
        _lastObservedPos = currentPos;
      }
    });
  }

  /// Thử hạ cấp chất lượng / chuyển từ HEVC sang H.264 tối đa 2 lần khi gặp lỗi codec hoặc đơ mạng.
  Future<void> _attemptFeedAutoDowngrade(
    int index, {
    String reason = '',
  }) async {
    if (!mounted ||
        _isRecoveringDowngrade ||
        _downgradeAttempts >= 2 ||
        index < 0 ||
        index >= _feedItems.length) {
      return;
    }
    final info = _activeVideoInfo;
    final curRendition = info?.selectedRendition;
    if (info == null || curRendition == null || info.ladder == null) return;

    _isRecoveringDowngrade = true;
    try {
      HongguoPlaybackRoutes.instance.markFailed(info.realMainUrl);
      await HongguoCodecCapabilities.instance.learnFailure(curRendition);
      _excludedRenditionKeys.add(curRendition.uniqueKey);

      final support = await HongguoCodecCapabilities.instance
          .getHardwareSupport();
      final next = info.ladder!.selectDowngrade(
        curRendition,
        hardwareSupport: support,
        lessons: HongguoCodecCapabilities.instance.lessons,
        excludedKeys: _excludedRenditionKeys,
      );
      if (next == null) return;

      _downgradeAttempts++;
      final resumePos = _activeController?.value.position ?? Duration.zero;
      final downgradedInfo = info.downgradeWith(
        next,
        preferredQuality: _preferredQuality,
      );
      if (downgradedInfo == null) return;

      final item = _feedItems[index];
      final mediaKey = _mediaKey(item);
      if (_liveTranslator?.isEnabled == true && downgradedInfo.isDrmProtected) {
        HongguoStreamProxyServer.instance.registerVideoInfo(
          vid: item.vid,
          seriesId: item.detail.seriesId,
          episodeIndex: item.episodeIndex,
          info: downgradedInfo,
        );
      }
      _activeVideoInfo = downgradedInfo;
      _preloadedSources[mediaKey] = HongguoFeedPreparedSource(
        url:
            (_liveTranslator?.isEnabled == true &&
                downgradedInfo.isDrmProtected)
            ? HongguoStreamProxyServer.instance.getStreamUrl(
                vid: item.vid,
                seriesId: item.detail.seriesId,
                episodeIndex: item.episodeIndex,
              )
            : downgradedInfo.realMainUrl,
        decryptionKey: (_liveTranslator?.isEnabled == true)
            ? null
            : (downgradedInfo.isDrmProtected
                  ? downgradedInfo.contentKeyHex
                  : null),
        videoInfo: downgradedInfo,
        vid: item.vid,
        seriesId: item.detail.seriesId,
        episodeIndex: item.episodeIndex,
      );
      _pendingInitialSeekMs = resumePos.inMilliseconds;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Tự động chuyển luồng ${next.normalizedCodec.toUpperCase()} ${next.qualityLabel} để phát mượt hơn',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      await _activatePage(index);
    } catch (e) {
      debugPrint('[HongguoFeedScreen] Auto-downgrade lỗi: $e');
    } finally {
      _isRecoveringDowngrade = false;
    }
  }

  Future<void> _selectFeedQuality(String qualityKey) async {
    if (_preferredQuality == qualityKey) return;
    setState(() {
      _preferredQuality = qualityKey;
    });
    _settings?.hongguoPreferredQuality = qualityKey;
    _excludedRenditionKeys.clear();
    _downgradeAttempts = 0;
    _disposeStandbyPlayers();
    _preloadedSources.clear();
    if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
      _pendingInitialSeekMs =
          _activeController?.value.position.inMilliseconds ?? 0;
      await _activatePage(_currentIndex, forceReload: true);
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Đã chuyển chất lượng: ${qualityKey == "auto" ? "Tự động theo thiết bị" : "${qualityKey}P"}',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  /// Mở bộ chọn chất lượng stream ngay trên màn hình Feed.
  Future<void> _showFeedQualitySheet() async {
    final availableTiers =
        _activeVideoInfo?.ladder?.availableQualityTiers ??
        const <String>['1080', '720', '480', '360'];
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final options = <({String key, String title})>[
          for (final t in availableTiers)
            (key: t, title: '${t}P${t == "1080" ? " (Sắc nét)" : ""}'),
          const (key: 'auto', title: 'Tự động theo thiết bị'),
        ];
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Chọn chất lượng phát Hồng Quả',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                ...options.map((opt) {
                  final selected = _preferredQuality == opt.key;
                  return ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    leading: Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: selected
                          ? AppColors.primaryEmerald
                          : Colors.white54,
                    ),
                    title: Text(
                      opt.title,
                      style: TextStyle(
                        color: selected
                            ? AppColors.primaryEmerald
                            : Colors.white,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.normal,
                      ),
                    ),
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      await _selectFeedQuality(opt.key);
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Kích hoạt và phát video cho trang được chọn
  void _afterSuccessfulActivation(int index) {
    unawaited(_checkHistoryForEpisode(index));
    _downgradeAttempts = 0;

    if (index >= 0 && index < _feedItems.length) {
      final item = _feedItems[index];
      final info = _preloadedSources[_mediaKey(item)]?.videoInfo;
      if (info != null) {
        _activeVideoInfo = info;
      }
      final posMs = _activeController?.value.position.inMilliseconds ?? 0;
      final durMs =
          _activeController?.value.duration.inMilliseconds ??
          info?.durationMs ??
          0;
      HongguoCloudAccountService.instance.scheduleProgressUpload(
        HongguoCloudProgress(
          seriesId: item.detail.seriesId,
          title: item.detail.title,
          cover: item.detail.cover,
          episodeId: item.vid,
          episodeIndex: item.episodeIndex,
          positionMs: posMs,
          durationMs: durMs,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
        episodeCount: math.max(
          item.detail.totalEpisodes,
          item.detail.episodes.length,
        ),
      );
      if (_isDramaEpisodeMode) {
        unawaited(
          _persistFeedPlaybackPosition(
            item,
            positionMs: posMs,
            durationMs: durMs,
            force: true,
            allowCreateForTrackedSeries: true,
          ),
        );
      }
      if (!_isDramaEpisodeMode &&
          item.detail.totalEpisodes <= 1 &&
          item.detail.episodes.length <= 1) {
        unawaited(_refreshMissingEpisodeCount(index));
      }
    }

    if (!_isDramaEpisodeMode && index >= 0 && index < _feedItems.length) {
      _settings?.addHongguoSeenSeriesId(_feedItems[index].detail.seriesId);
    }

    if (_liveTranslator?.isEnabled == true) {
      final startMs = _pendingInitialSeekMs ?? _currentPos.inMilliseconds;
      unawaited(_syncLiveTranslatorForIndex(index, startPosMs: startMs));
      unawaited(
        _activeController?.setVolume(_settings?.originalVideoVolume ?? 0.25),
      );
    }

    _maintainFeedWindow(index);
    if (_isAutoNextEpisode) {
      _triggerPreTranslationQueue();
    }
  }

  Future<void> _restoreActivePlaybackAfterStandbyOpen(
    AppPlayerController standbyController,
  ) async {
    // Kiểm tra ngay và kiểm tra lại sau một nhịp vì media_kit cập nhật trạng thái
    // playing bất đồng bộ sau lệnh pause/audio-focus trên một số máy Android.
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }

      final activeController = _activeController;
      if (!mounted ||
          activeController == null ||
          identical(activeController, standbyController) ||
          _isManuallyPaused ||
          _isLoadingVideo ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          _activePageIndex != _currentIndex ||
          _currentIndex < 0 ||
          _currentIndex >= _feedItems.length ||
          _activeMediaKey != _mediaKey(_feedItems[_currentIndex])) {
        return;
      }

      if (!activeController.player.state.playing) {
        debugPrint(
          '[HongguoFeedScreen] Khôi phục active player sau khi mở standby',
        );
        await activeController.player.play();
      }
    }
  }

  Future<bool> _activatePreparedStandby({
    required int index,
    required int requestId,
    required int feedGeneration,
    required String mediaKey,
  }) async {
    final standbyIdx = _standbyEntries.indexWhere(
      (e) =>
          e.ready &&
          e.mediaKey == mediaKey &&
          !e.controller.isDisposed &&
          !identical(e.controller, _activeController),
    );
    if (standbyIdx < 0) {
      return false;
    }

    final preparedEntry = _standbyEntries.removeAt(standbyIdx);
    preparedEntry.requestId++;
    preparedEntry.mediaKey = null;
    preparedEntry.ready = false;
    final preparedController = preparedEntry.controller;

    final previousController = _activeController;
    final previousMediaKey = _activeMediaKey;
    _activeController = preparedController;
    _activeMediaKey = mediaKey;
    _playerSwitchTail = Future<void>.value();
    _listenToPlayerStreams();

    // Giữ lại player vừa phát (N-1) trong pool để nếu lướt ngược lại không phải tải lại.
    if (previousController != null &&
        !previousController.isDisposed &&
        !identical(previousController, preparedController)) {
      final preservedEntry = _FeedStandbyEntry(previousController)
        ..mediaKey = previousMediaKey
        ..ready = previousMediaKey != null && previousMediaKey.isNotEmpty;
      _standbyEntries.insert(0, preservedEntry);
      while (_standbyEntries.length > _maxStandbyPlayers) {
        final evicted = _evictLeastUsefulStandbyEntry();
        if (evicted == null) break;
        if (!identical(evicted.controller, _activeController) &&
            !evicted.controller.isDisposed) {
          evicted.controller.dispose();
        }
      }
    }

    _loadingIndicatorTimer?.cancel();
    final needsUiReset =
        _showLoadingIndicator ||
        _errorMessage != null ||
        _isManuallyPaused ||
        _isDescriptionExpanded;
    _isLoadingVideo = false;
    _showLoadingIndicator = false;
    _errorMessage = null;
    _isManuallyPaused = false;
    _isDescriptionExpanded = false;
    if (needsUiReset) {
      setState(() {});
    }

    try {
      // Dừng nhẹ player cũ trước khi unmute player mới (~2ms) để hai decoder
      // không tranh chấp audio focus hay lock native ngay lúc chuyển khung hình.
      await previousController?.muteAndPause();
      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return true;
      }

      await preparedController.unmuteAndPlay(
        rate: _playbackSpeed,
        playlistMode: _isAutoNextEpisode
            ? PlaylistMode.none
            : PlaylistMode.loop,
      );

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return true;
      }

      if (_pendingInitialSeekMs != null) {
        final seekMs = _pendingInitialSeekMs!;
        _pendingInitialSeekMs = null;
        final curMs = preparedController.value.position.inMilliseconds;
        // Nếu player trong pool đang dừng đúng gần vị trí cũ (lướt ngược N-1), không cần seek lại.
        if (seekMs > 0 && (curMs - seekMs).abs() > 1500) {
          unawaited(
            preparedController.player.seek(Duration(milliseconds: seekMs)),
          );
        }
      }

      // Nhường 140ms cho những khung hình đầu tiên xuất hiện mượt mà trước khi
      // chạy kiểm tra lịch sử & nạp trước tập kế tiếp.
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 140), () {
          if (!_isActivationCurrent(
            requestId: requestId,
            feedGeneration: feedGeneration,
            mediaKey: mediaKey,
          )) {
            return;
          }
          _afterSuccessfulActivation(index);
          unawaited(_preloadAheadEpisodes(index));
        }),
      );
      return true;
    } catch (e) {
      debugPrint('[HongguoFeedScreen] Lỗi đổi sang player đã nạp sẵn: $e');
      return false;
    }
  }

  Future<void> _activatePage(int index, {bool forceReload = false}) async {
    if (!mounted || index < 0 || index >= _feedItems.length) return;

    final requestedMediaKey = _mediaKey(_feedItems[index]);
    if (!_effectiveEnablePlayer) {
      _activePageIndex = index;
      _activeMediaKey = requestedMediaKey;
      _isLoadingVideo = false;
      _showLoadingIndicator = false;
      return;
    }

    if (!forceReload &&
        _activePageIndex == index &&
        _activeMediaKey == requestedMediaKey &&
        _activeController != null &&
        _activeController!.value.isPlaying) {
      return;
    }

    final requestId = ++_activationRequestId;
    final feedGeneration = _feedGeneration;
    final mediaKey = requestedMediaKey;
    _activePageIndex = index;
    _prefetchAdjacentTranslations(index);
    _cancelCascadingPreload();
    _loadingIndicatorTimer?.cancel();
    _currentPos = Duration.zero;
    _currentDur = Duration.zero;
    _isPlayerBuffering = false;
    _playbackRevision.value++;

    if (await _activatePreparedStandby(
      index: index,
      requestId: requestId,
      feedGeneration: feedGeneration,
      mediaKey: mediaKey,
    )) {
      return;
    }

    // Nếu người dùng đến trang khi player dự phòng vẫn đang mở, hủy bản mở
    // dở để active player không phải cạnh tranh decoder/network cho cùng video.
    _cancelPendingStandbyForMediaKey(mediaKey);

    final needsLoadingReset =
        _showLoadingIndicator ||
        _errorMessage != null ||
        _isManuallyPaused ||
        _isDescriptionExpanded;
    _isLoadingVideo = true;
    _showLoadingIndicator = false;
    _errorMessage = null;
    _isManuallyPaused = false;
    _isDescriptionExpanded = false;
    if (needsLoadingReset) {
      setState(() {});
    }
    _loadingIndicatorTimer = Timer(const Duration(milliseconds: 400), () {
      if (_isActivationCurrent(
            requestId: requestId,
            feedGeneration: feedGeneration,
            mediaKey: mediaKey,
          ) &&
          _isLoadingVideo) {
        setState(() => _showLoadingIndicator = true);
      }
    });

    var item = _feedItems[index];

    try {
      // 1. Đảm bảo item có đầy đủ danh sách tập và vid thật của ByteDance trước khi nạp
      if (item.vid.isEmpty ||
          item.vid == item.detail.seriesId ||
          item.detail.episodes.isEmpty ||
          item.detail.episodes.length < item.episodeIndex) {
        try {
          final fullDetail = await _resolver.getDramaDetail(
            item.detail.seriesId,
          );
          if (fullDetail.episodes.isNotEmpty) {
            final epIdx = item.episodeIndex.clamp(
              1,
              fullDetail.episodes.length,
            );
            final realVid = fullDetail.episodes[epIdx - 1].vid;
            item = FeedDramaPageItem(
              detail: fullDetail,
              episodeIndex: epIdx,
              vid: realVid,
            );
            if (index < _feedItems.length &&
                _feedItems[index].detail.seriesId == fullDetail.seriesId) {
              _feedItems[index] = item;
            }
            _ensureMetadataTranslated(item);
            if (_isActivationCurrent(
              requestId: requestId,
              feedGeneration: feedGeneration,
              mediaKey: mediaKey,
            )) {
              setState(() {});
            }
          }
        } catch (e) {
          debugPrint(
            '[HongguoFeedScreen] Phân giải chi tiết phim thất bại: $e',
          );
        }
      }

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return;
      }

      // 2. Lấy nguồn phát trực tiếp (ưu tiên từ bộ đệm RAM đã nạp sẵn)
      HongguoFeedPreparedSource? source = forceReload
          ? null
          : _preloadedSources[mediaKey];
      if (source != null && !source.isFresh) {
        source = null;
      }
      if (source != null &&
          source.videoInfo != null &&
          source.videoInfo!.isDrmProtected) {
        final info = source.videoInfo!;
        if (_liveTranslator?.isEnabled == true) {
          HongguoStreamProxyServer.instance.registerVideoInfo(
            vid: item.vid,
            info: info,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
          );
          await HongguoStreamProxyServer.instance.ensureStarted();
          source = HongguoFeedPreparedSource(
            url: HongguoStreamProxyServer.instance.getStreamUrl(
              vid: item.vid,
              seriesId: item.detail.seriesId,
              episodeIndex: item.episodeIndex,
            ),
            videoInfo: info,
            vid: item.vid,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
            resolvedAt: source.resolvedAt,
          );
          _preloadedSources[mediaKey] = source;
        } else if (source.url.startsWith('http://127.0.0.1:') &&
            info.realMainUrl.isNotEmpty) {
          source = HongguoFeedPreparedSource(
            url: info.realMainUrl,
            decryptionKey: info.contentKeyHex,
            videoInfo: info,
            vid: item.vid,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
            headers: HongguoFeedSessionCache.defaultStreamHeaders,
            resolvedAt: source.resolvedAt,
          );
          _preloadedSources[mediaKey] = source;
        }
      }
      if (source == null || source.url.isEmpty) {
        source = await _resolveEpisodeStreamSource(
          item,
          bypassCache: forceReload,
        );
        if (_isActivationCurrent(
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        )) {
          _preloadedSources[mediaKey] = source;
        }
      }

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return;
      }

      if (_activeController == null || _activeController!.isDisposed) {
        _activeController = AppPlayerController(bufferSizeMb: 32);
        _listenToPlayerStreams();
      }

      // Gắn texture vào trang mới ngay trước khi mở media. Trạng thái loading
      // không che surface nên frame đầu hiện ngay khi player giải mã xong.
      _activeMediaKey = mediaKey;
      _activeVideoInfo = source.videoInfo;
      setState(() {});

      // 3. Tuần tự hóa thao tác open trên player. Request cũ đang open sẽ kết
      // thúc trước, nhưng chỉ request mới nhất được phép open/phát tiếp theo.
      final switchFuture = _playerSwitchTail.then<bool>((_) async {
        if (!_isActivationCurrent(
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        )) {
          return false;
        }
        final resolvedSource = source!;
        if (resolvedSource.url.startsWith('http://') ||
            resolvedSource.url.startsWith('https://')) {
          final playUrl = await _toCachedFeedStreamUrl(resolvedSource);
          final isLocalCache = playUrl.startsWith('http://127.0.0.1:');
          await _activeController!.switchMedia(
            networkUrl: playUrl,
            decryptionKey: resolvedSource.decryptionKey,
            headers: isLocalCache
                ? const {}
                : (resolvedSource.headers.isNotEmpty
                      ? resolvedSource.headers
                      : HongguoFeedSessionCache.defaultStreamHeaders),
            play: false,
          );
        } else {
          await _activeController!.switchMedia(
            file: File(resolvedSource.url),
            play: false,
          );
        }
        return _isActivationCurrent(
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        );
      });
      _playerSwitchTail = switchFuture.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      final switched = await switchFuture;
      if (!switched) return;

      if (_isAutoNextEpisode) {
        await _activeController!.player.setPlaylistMode(PlaylistMode.none);
      } else {
        await _activeController!.player.setPlaylistMode(PlaylistMode.loop);
      }
      await _activeController!.player.setRate(_playbackSpeed);
      await _activeController!.player.play();
      _scheduleAutoDeleteWatchedEpisodes(item);

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return;
      }

      if (_pendingInitialSeekMs != null && _pendingInitialSeekMs! > 0) {
        final seekMs = _pendingInitialSeekMs!;
        _pendingInitialSeekMs = null;
        Future.delayed(const Duration(milliseconds: 120), () async {
          if (_activeController == null ||
              !_isActivationCurrent(
                requestId: requestId,
                feedGeneration: feedGeneration,
                mediaKey: mediaKey,
              )) {
            return;
          }
          try {
            await _activeController!.player.seek(
              Duration(milliseconds: seekMs),
            );
            _ttsScheduler?.onSeek(seekMs);
            if (_liveTranslator?.isEnabled == true) {
              unawaited(_liveTranslator!.onSeek(seekMs));
            }
          } catch (e) {
            debugPrint('[HongguoFeedScreen] initial seek error: $e');
          }
        });
      } else {
        _pendingInitialSeekMs = null;
      }

      // Kiểm tra tập hiện tại đã có phụ đề trong RAM hoặc Lịch sử chưa
      if (_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        _loadingIndicatorTimer?.cancel();
        final wasShowingIndicator = _showLoadingIndicator;
        _isLoadingVideo = false;
        _showLoadingIndicator = false;
        if (wasShowingIndicator) {
          setState(() {});
        }
      }

      // Mở sẵn N+1 trên player dự phòng và chuẩn bị metadata N+2.
      _afterSuccessfulActivation(index);
      unawaited(_preloadAheadEpisodes(index));
    } catch (e) {
      debugPrint('[HongguoFeedScreen] Lỗi kích hoạt tập $index: $e');
      if (_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        _loadingIndicatorTimer?.cancel();
        setState(() {
          _isLoadingVideo = false;
          _showLoadingIndicator = false;
          _errorMessage = 'Lỗi phát video: $e';
        });
      }
    }
  }

  Future<void> _onResolverEngineChanged(String newMode) async {
    final normalized = SettingsRepository.normalizeHongguoResolverEngine(
      newMode,
    );
    final prevMode = _resolverEngine;
    if (mounted) {
      setState(() {
        _resolverEngine = normalized;
      });
    } else {
      _resolverEngine = normalized;
    }
    final settings = _settings ?? await SettingsRepository.getInstance();
    _settings = settings;
    settings.hongguoVideoResolverEngine = normalized;
    if (normalized == prevMode) return;

    _preloadedSources.clear();
    if (mounted && _currentIndex >= 0 && _currentIndex < _feedItems.length) {
      await _activatePage(_currentIndex, forceReload: true);
    }
  }

  Future<HongguoVideoInfo> _resolveVideoInfoByEngine(
    String vid, {
    String? preferredQuality,
    bool preferLowest = false,
    Set<String> excludedRenditionKeys = const <String>{},
  }) {
    if (_resolverEngine == 'hf_local') {
      return _resolver.resolveVideoInfoFromHfApi(
        vid,
        preferredQuality: preferredQuality,
        preferLowest: preferLowest,
        excludedRenditionKeys: excludedRenditionKeys,
      );
    }
    return HongguoLocalEngine.resolveVideoInfo(
      vid,
      preferredQuality: preferredQuality,
      preferLowest: preferLowest,
      excludedRenditionKeys: excludedRenditionKeys,
    );
  }

  void _scheduleAutoDeleteWatchedEpisodes(FeedDramaPageItem item) {
    if (!_isDramaEpisodeMode) return;
    if (_settings?.hongguoAutoDeleteWatched != true) return;
    final seriesId = item.detail.seriesId.trim();
    if (seriesId.isEmpty || item.episodeIndex <= 3) return;
    final maxEpToDelete = item.episodeIndex - 3;
    unawaited(
      HistoryRepository.getInstance()
          .then(
            (historyRepo) => historyRepo.autoDeleteWatchedHongguoEpisodes(
              seriesId: seriesId,
              maxEpisodeIndex: maxEpToDelete,
              seriesTitle: item.detail.title,
              onEpisodeDeleted: (ep) {
                _preloadedSources.removeWhere(
                  (_, src) =>
                      src.seriesId == seriesId && src.episodeIndex == ep,
                );
                _episodeDocuments.remove('${seriesId}_ep$ep');
              },
            ),
          )
          .catchError((Object e) {
            debugPrint('[HongguoFeed] Lỗi autoDeleteWatched: $e');
            return 0;
          }),
    );
  }

  /// Phân giải nguồn phát trực tiếp:
  /// - `Local`: lấy link CDN + key trên máy -> stream/giải mã trực tiếp
  /// - `HF+Local`: lấy link CDN + key từ HF /api/play_info -> stream/giải mã trên máy
  /// - `HF`: HF tải & giải mã sẵn MP4 -> lưu cache offline trên máy rồi phát
  Future<HongguoFeedPreparedSource> _resolveEpisodeStreamSource(
    FeedDramaPageItem item, {
    bool bypassCache = false,
  }) async {
    // 0. Đảm bảo item có vid thật trước khi gọi API
    if (item.vid.isEmpty ||
        item.vid == item.detail.seriesId ||
        item.detail.episodes.isEmpty ||
        item.detail.episodes.length < item.episodeIndex) {
      try {
        final fullDetail = await _resolver.getDramaDetail(item.detail.seriesId);
        if (fullDetail.episodes.isNotEmpty) {
          final epIdx = item.episodeIndex.clamp(1, fullDetail.episodes.length);
          final realVid = fullDetail.episodes[epIdx - 1].vid;
          item = FeedDramaPageItem(
            detail: fullDetail,
            episodeIndex: epIdx,
            vid: realVid,
          );
          final idx = _feedItems.indexWhere(
            (it) =>
                it.detail.seriesId == fullDetail.seriesId &&
                it.episodeIndex == epIdx,
          );
          if (idx != -1) {
            _feedItems[idx] = item;
          }
        }
      } catch (e) {
        debugPrint(
          '[HongguoFeedScreen] _resolveEpisodeStreamSource getDramaDetail failed: $e',
        );
      }
    }

    // 1. Kiểm tra cache offline hoàn chỉnh trên máy nếu có
    if (!bypassCache || _resolverEngine == 'hf') {
      try {
        final cached = await VideoCacheManager.findCachedFile(
          url: '',
          seriesId: item.detail.seriesId,
          episodeIndex: item.episodeIndex,
        );
        if (cached != null &&
            cached.existsSync() &&
            cached.lengthSync() > 1024 * 50) {
          return HongguoFeedPreparedSource(
            url: cached.path,
            vid: item.vid,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
            isLocalFile: true,
          );
        }
      } catch (_) {}
    }

    // 2a. Chế độ HF (Tải Offline): Server HF tải & giải mã sẵn file MP4 sạch về cache máy.
    if (_resolverEngine == 'hf') {
      final localPath = await _resolver.downloadFromHfToCache(
        seriesId: item.detail.seriesId,
        vid: item.vid,
        episodeIndex: item.episodeIndex,
      );
      return HongguoFeedPreparedSource(
        url: localPath,
        vid: item.vid,
        seriesId: item.detail.seriesId,
        episodeIndex: item.episodeIndex,
        isLocalFile: true,
      );
    }

    // 2b. Chế độ Local hoặc HF+Local: phân giải link CDN + contentKey -> stream CENC trên máy.
    Object? resolveError;
    try {
      final info = await _resolveVideoInfoByEngine(
        item.vid,
        preferredQuality: _preferredQuality,
        excludedRenditionKeys: _excludedRenditionKeys,
      );
      if (info.realMainUrl.isNotEmpty) {
        if (info.isDrmProtected) {
          HongguoStreamProxyServer.instance.registerVideoInfo(
            vid: item.vid,
            info: info,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
          );
          if (_liveTranslator?.isEnabled == true) {
            await HongguoStreamProxyServer.instance.ensureStarted();
            final proxyUrl = HongguoStreamProxyServer.instance.getStreamUrl(
              vid: item.vid,
              seriesId: item.detail.seriesId,
              episodeIndex: item.episodeIndex,
            );
            return HongguoFeedPreparedSource(
              url: proxyUrl,
              videoInfo: info,
              vid: item.vid,
              seriesId: item.detail.seriesId,
              episodeIndex: item.episodeIndex,
            );
          }
        }
        return HongguoFeedPreparedSource(
          url: info.realMainUrl,
          decryptionKey: info.isDrmProtected ? info.contentKeyHex : null,
          videoInfo: info,
          vid: item.vid,
          seriesId: item.detail.seriesId,
          episodeIndex: item.episodeIndex,
          headers: HongguoFeedSessionCache.defaultStreamHeaders,
        );
      }
    } catch (e) {
      resolveError = e;
      debugPrint(
        '[HongguoFeedScreen] resolveVideoInfo ($_resolverEngine) lỗi: $e',
      );
    }

    // 3. Dự phòng web công khai cho tập 1 nếu đang ở chế độ Local
    if (_resolverEngine == 'local' && item.episodeIndex == 1) {
      try {
        final publicUrl = await _resolver.getPublicWebPlayUrl(
          item.detail.seriesId,
          item.vid,
          episodeIndex: item.episodeIndex,
        );
        if (publicUrl != null && publicUrl.isNotEmpty) {
          return HongguoFeedPreparedSource(
            url: publicUrl,
            vid: item.vid,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
          );
        }
      } catch (_) {}
    }

    throw StateError(
      'Không thể lấy link phát cho video ${item.vid}'
      '${resolveError != null ? ' ($resolveError)' : ''}',
    );
  }

  Future<String> _toCachedFeedStreamUrl(
    HongguoFeedPreparedSource source,
  ) async {
    if (source.isLocalFile || !FeedByteCacheServer.isCacheableUrl(source.url)) {
      return source.url;
    }
    try {
      await FeedByteCacheServer.instance.ensureStarted();
      final headers = source.headers.isNotEmpty
          ? source.headers
          : HongguoFeedSessionCache.defaultStreamHeaders;
      return FeedByteCacheServer.instance.registerStream(
        url: source.url,
        headers: headers,
        cacheKeyHint: '${source.seriesId}_${source.episodeIndex}_${source.vid}',
      );
    } catch (_) {
      return source.url;
    }
  }

  Future<void> _warmStreamBytes(
    HongguoFeedPreparedSource source, {
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) return;
    if (source.isLocalFile || !FeedByteCacheServer.isCacheableUrl(source.url)) {
      return;
    }
    final headers = source.headers.isNotEmpty
        ? source.headers
        : HongguoFeedSessionCache.defaultStreamHeaders;
    await FeedByteCacheServer.instance.preloadFirstBytes(
      url: source.url,
      headers: headers,
      cacheKeyHint: '${source.seriesId}_${source.episodeIndex}_${source.vid}',
      cancelToken: cancelToken,
    );
  }

  /// Nạp trước metadata & tải sẵn 1.5MB byte đầu vào FeedByteCacheServer; hỗ trợ CancelToken.
  Future<void> _preloadNextPage(
    int nextIndex, {
    required bool warmStream,
    CancelToken? cancelToken,
  }) async {
    if (!_effectiveEnablePlayer ||
        !mounted ||
        nextIndex < 0 ||
        nextIndex >= _feedItems.length) {
      return;
    }
    if (cancelToken?.isCancelled == true) return;
    final feedGeneration = _feedGeneration;
    final initialMediaKey = _mediaKey(_feedItems[nextIndex]);
    if (_preloadingMediaKeys.contains(initialMediaKey)) {
      return;
    }

    final cachedSource = _preloadedSources[initialMediaKey];
    if (cachedSource != null && cachedSource.url.isNotEmpty) {
      if (warmStream) {
        await _warmStreamBytes(cachedSource, cancelToken: cancelToken);
      }
      return;
    }

    _preloadingMediaKeys.add(initialMediaKey);
    var nextItem = _feedItems[nextIndex];

    try {
      if (nextItem.vid.isEmpty ||
          nextItem.vid == nextItem.detail.seriesId ||
          nextItem.detail.episodes.isEmpty) {
        try {
          final fullDetail = await _resolver.getDramaDetail(
            nextItem.detail.seriesId,
          );
          if (fullDetail.episodes.isNotEmpty) {
            final epIdx = nextItem.episodeIndex.clamp(
              1,
              fullDetail.episodes.length,
            );
            nextItem = FeedDramaPageItem(
              detail: fullDetail,
              episodeIndex: epIdx,
              vid: fullDetail.episodes[epIdx - 1].vid,
            );
            if (nextIndex < _feedItems.length &&
                _feedItems[nextIndex].detail.seriesId == fullDetail.seriesId) {
              _feedItems[nextIndex] = nextItem;
            }
          }
        } catch (_) {}
      }

      if (cancelToken?.isCancelled == true) return;

      final source = await _resolveEpisodeStreamSource(nextItem);
      if (!mounted ||
          feedGeneration != _feedGeneration ||
          nextIndex >= _feedItems.length ||
          _mediaKey(_feedItems[nextIndex]) != initialMediaKey ||
          cancelToken?.isCancelled == true) {
        return;
      }
      _preloadedSources[initialMediaKey] = source;

      if (warmStream) {
        await _warmStreamBytes(source, cancelToken: cancelToken);
      }
    } catch (_) {
    } finally {
      _preloadingMediaKeys.remove(initialMediaKey);
    }
  }

  bool _isStandbyRequestCurrent({
    required _FeedStandbyEntry entry,
    required int requestId,
    required int feedGeneration,
    required int index,
    required String mediaKey,
  }) {
    return mounted &&
        requestId == entry.requestId &&
        feedGeneration == _feedGeneration &&
        index >= 0 &&
        index < _feedItems.length &&
        _mediaKey(_feedItems[index]) == mediaKey &&
        entry.mediaKey == mediaKey &&
        _standbyEntries.contains(entry) &&
        !identical(_activeController, entry.controller);
  }

  _FeedStandbyEntry? _evictLeastUsefulStandbyEntry() {
    if (_standbyEntries.isEmpty) return null;
    final currentIdx = _currentIndex;
    final keyToIndex = <String, int>{};
    for (
      var i = math.max(0, currentIdx - 6);
      i < math.min(_feedItems.length, currentIdx + 7);
      i++
    ) {
      keyToIndex[_mediaKey(_feedItems[i])] = i;
    }

    var worstListIdx = 0;
    var worstScore = -1;
    for (var i = 0; i < _standbyEntries.length; i++) {
      final entry = _standbyEntries[i];
      final key = entry.mediaKey;
      if (key == null || key.isEmpty) {
        worstListIdx = i;
        break;
      }
      final itemIdx = keyToIndex[key];
      if (itemIdx == null) {
        worstListIdx = i;
        break;
      }
      final delta = itemIdx - currentIdx;
      // Ưu tiên giữ: N+1 (0ms lướt tiến) và N-1 (0ms lướt ngược); N+2..N+4 & N-2..N-4
      // đã có FeedByteCacheServer nạp sẵn 1.5MB đầu trong RAM/Disk nên không cần tốn thêm decoder.
      final int score;
      if (delta == 1) {
        score = 0;
      } else if (delta == -1) {
        score = 10;
      } else if (delta == 2) {
        score = 25;
      } else {
        score = 100 + delta.abs() * 10 + (delta < 0 ? 5 : 0);
      }
      if (score > worstScore) {
        worstScore = score;
        worstListIdx = i;
      }
    }
    return _standbyEntries.removeAt(worstListIdx);
  }

  _FeedStandbyEntry _acquireStandbyEntryFor(String mediaKey) {
    _standbyEntries.removeWhere(
      (e) => e.controller.isDisposed || identical(e.controller, _activeController),
    );
    if (_standbyEntries.length < _maxStandbyPlayers) {
      final entry = _FeedStandbyEntry(
        AppPlayerController(bufferSizeMb: 16, silent: true),
      );
      _standbyEntries.add(entry);
      return entry;
    }
    final reused = _evictLeastUsefulStandbyEntry()!;
    reused.requestId++;
    reused.ready = false;
    reused.mediaKey = mediaKey;
    _standbyEntries.add(reused);
    return reused;
  }

  Future<void> _prepareStandbyPlayer(
    int index, {
    CancelToken? cancelToken,
  }) async {
    if (!_effectiveEnablePlayer ||
        !mounted ||
        index < 0 ||
        index >= _feedItems.length) {
      return;
    }
    if (cancelToken?.isCancelled == true) return;

    final feedGeneration = _feedGeneration;
    final mediaKey = _mediaKey(_feedItems[index]);
    if (_activeMediaKey == mediaKey) return;
    final existingIndex = _standbyEntries.indexWhere(
      (e) =>
          e.mediaKey == mediaKey &&
          !e.controller.isDisposed &&
          !identical(e.controller, _activeController),
    );
    if (existingIndex >= 0) return;

    final entry = _acquireStandbyEntryFor(mediaKey);
    final controller = entry.controller;
    final requestId = ++entry.requestId;
    entry.mediaKey = mediaKey;
    entry.ready = false;

    try {
      await _preloadNextPage(index, warmStream: true, cancelToken: cancelToken);
      if (!_isStandbyRequestCurrent(
            entry: entry,
            requestId: requestId,
            feedGeneration: feedGeneration,
            index: index,
            mediaKey: mediaKey,
          ) ||
          (cancelToken?.isCancelled == true)) {
        return;
      }

      final item = _feedItems[index];
      var source = _preloadedSources[mediaKey];
      if (source == null || source.url.isEmpty) {
        source = await _resolveEpisodeStreamSource(item);
        if (!_isStandbyRequestCurrent(
              entry: entry,
              requestId: requestId,
              feedGeneration: feedGeneration,
              index: index,
              mediaKey: mediaKey,
            ) ||
            (cancelToken?.isCancelled == true)) {
          return;
        }
        _preloadedSources[mediaKey] = source;
      }

      final switchFuture = entry.switchTail.then<bool>((_) async {
        if (!_isStandbyRequestCurrent(
          entry: entry,
          requestId: requestId,
          feedGeneration: feedGeneration,
          index: index,
          mediaKey: mediaKey,
        )) {
          return false;
        }
        final resolvedSource = source!;
        if (resolvedSource.url.startsWith('http://') ||
            resolvedSource.url.startsWith('https://')) {
          final playUrl = await _toCachedFeedStreamUrl(resolvedSource);
          final isLocalCache = playUrl.startsWith('http://127.0.0.1:');
          await controller.switchMedia(
            networkUrl: playUrl,
            decryptionKey: resolvedSource.decryptionKey,
            headers: isLocalCache
                ? const {}
                : (resolvedSource.headers.isNotEmpty
                      ? resolvedSource.headers
                      : HongguoFeedSessionCache.defaultStreamHeaders),
            play: false,
            silentStandby: true,
          );
        } else {
          await controller.switchMedia(
            file: File(resolvedSource.url),
            play: false,
            silentStandby: true,
          );
        }
        await controller.player.setRate(_playbackSpeed);
        return _isStandbyRequestCurrent(
          entry: entry,
          requestId: requestId,
          feedGeneration: feedGeneration,
          index: index,
          mediaKey: mediaKey,
        );
      });
      entry.switchTail = switchFuture.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      final switched = await switchFuture;
      if (!switched) return;

      entry.ready = true;
      await _restoreActivePlaybackAfterStandbyOpen(controller);
    } catch (e) {
      if (_isStandbyRequestCurrent(
        entry: entry,
        requestId: requestId,
        feedGeneration: feedGeneration,
        index: index,
        mediaKey: mediaKey,
      )) {
        debugPrint('[HongguoFeedScreen] Không thể nạp player kế tiếp: $e');
        entry.ready = false;
      }
    }
  }

  /// Cơ chế nạp trước bậc thang chuẩn TikTok/MDL:
  /// - N+1: Mở sẵn trên standby player + tải sẵn 1.5MB đầu vào FeedByteCacheServer (0ms).
  /// - N+2, N+3, N+4: Tải sẵn 1.5MB đầu (6-10s đầu) vào RAM/Disk cache mà không tốn thêm decoder.
  /// - N+5: Phân giải trước URL nguồn phát.
  /// Có cơ chế Bảo Vệ Băng Thông (Bandwidth Gatekeeper) tự động nhường mạng cho video đang xem.
  Future<void> _preloadAheadEpisodes(int currentIndex) async {
    final feedGeneration = _feedGeneration;
    final currentMediaKey = _mediaKey(_feedItems[currentIndex]);
    bool isStillCurrent() {
      return mounted &&
          feedGeneration == _feedGeneration &&
          _activePageIndex == currentIndex &&
          currentIndex >= 0 &&
          currentIndex < _feedItems.length &&
          _mediaKey(_feedItems[currentIndex]) == currentMediaKey;
    }

    _cancelCascadingPreload();
    final cancelToken = CancelToken();
    _cascadingPreloadCancelToken = cancelToken;

    // Đợi 400ms để video hiện tại bắt đầu phát và ổn định nhịp render/audio
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (!isStillCurrent() || cancelToken.isCancelled || _isPlayerBuffering) {
      return;
    }

    // 1. N+1: Mở sẵn trên standby player (qua FeedByteCacheServer nên đồng thời cache 1.5MB đầu)
    final nextIndex = currentIndex + 1;
    if (nextIndex < _feedItems.length) {
      await _prepareStandbyPlayer(nextIndex, cancelToken: cancelToken);
    }
    if (!isStillCurrent() || cancelToken.isCancelled || _isPlayerBuffering) {
      return;
    }

    // 2. N+2, N+3, N+4: Nạp trước 1.5MB đầu vào FeedByteCacheServer (không tốn decoder)
    for (final offset in const [2, 3, 4]) {
      final targetIdx = currentIndex + offset;
      if (targetIdx >= _feedItems.length) break;
      await Future<void>.delayed(const Duration(milliseconds: 140));
      if (!isStillCurrent() || cancelToken.isCancelled || _isPlayerBuffering) {
        return;
      }
      await _preloadNextPage(
        targetIdx,
        warmStream: true,
        cancelToken: cancelToken,
      );
    }
    if (!isStillCurrent() || cancelToken.isCancelled || _isPlayerBuffering) {
      return;
    }

    // 3. N+5: Nạp trước URL nguồn phát
    final fifthNextIndex = currentIndex + 5;
    if (fifthNextIndex < _feedItems.length) {
      await _preloadNextPage(
        fifthNextIndex,
        warmStream: false,
        cancelToken: cancelToken,
      );
    }
  }

  /// Duy trì [-3 .. +5] xung quanh vị trí xem trong RAM (khớp cửa sổ pre-cache byte).
  void _maintainFeedWindow(int currentIndex) {
    if (currentIndex < 0 || currentIndex >= _feedItems.length) return;
    final retainedMediaKeys = <String>{};
    for (var offset = -3; offset <= 5; offset++) {
      final idx = currentIndex + offset;
      if (idx >= 0 && idx < _feedItems.length) {
        retainedMediaKeys.add(_mediaKey(_feedItems[idx]));
      }
    }
    _preloadedSources.removeWhere((key, _) => !retainedMediaKeys.contains(key));
  }

  void _onPageChanged(int index) {
    HapticFeedback.selectionClick();
    _flushCurrentFeedPlaybackPosition();
    _pageActivateDebounce?.cancel();
    if (!_isDramaEpisodeMode &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length) {
      final prevPosMs =
          _activeController?.value.position.inMilliseconds ??
          _currentPos.inMilliseconds;
      HongguoFeedSessionCache.instance.savePositionMs(
        _mediaKey(_feedItems[_currentIndex]),
        prevPosMs,
      );
    }
    _currentIndex = index;
    _tabCurrentIndices[_currentFeedTab] = index;
    if (!_isDramaEpisodeMode) {
      HongguoFeedSessionCache.instance.tabIndices[_currentFeedTab] = index;
    }

    // Dừng ngay âm thanh lồng tiếng và tạm dừng nhẹ player cũ (không vặn volume lên 100% trước khi pause).
    _ttsScheduler?.stop();
    _ttsScheduler?.setDocument(null);
    unawaited(_activeController?.player.pause());

    _maintainFeedWindow(index);
    if (!_isDramaEpisodeMode &&
        index >= 0 &&
        index < _feedItems.length &&
        _pendingInitialSeekMs == null) {
      final savedMs = HongguoFeedSessionCache
          .instance
          .lastPositionMsByMediaKey[_mediaKey(_feedItems[index])];
      if (savedMs != null && savedMs > 1500) {
        _pendingInitialSeekMs = savedMs;
      }
    }

    final nextMediaKey = (index >= 0 && index < _feedItems.length)
        ? _mediaKey(_feedItems[index])
        : null;
    final hasStandbyReady = _standbyControllerForMediaKey(nextMediaKey) != null;

    if (!hasStandbyReady) {
      // Bắt đầu nạp trước URL ngầm trong khi PageView đang trôi, chưa chạm player/UI.
      unawaited(_preloadNextPage(index, warmStream: true));
    }

    if (!_isPageScrolling) {
      _pendingScrollSettleIndex = null;
      unawaited(_activatePage(index));
    } else {
      // Đợi hoạt ảnh lật trang dừng hẳn (ScrollEndNotification) mới kích hoạt
      // phát/swap player để khung hình chuyển trang luôn mượt, không giật lúc đáp.
      _pendingScrollSettleIndex = index;
      _pageActivateDebounce = Timer(const Duration(milliseconds: 260), () {
        if (!mounted || _currentIndex != index) return;
        if (_pendingScrollSettleIndex == index) {
          _pendingScrollSettleIndex = null;
          _isPageScrolling = false;
          unawaited(_activatePage(index));
        }
      });
    }

    // Tự động nạp thêm khi ở chế độ khám phá
    if (!_isDramaEpisodeMode &&
        index >= _feedItems.length - 3 &&
        !_isLoadingMore) {
      _loadMoreDiscoverDramas();
    }
  }

  String _normalizeFeedTab(String key) {
    return switch (key) {
      _tabFollow || _tabComic || _tabReal || _tabDiscover => key,
      _ => _tabDiscover,
    };
  }

  String _feedTabLabel(String key) {
    return switch (key) {
      _tabFollow => 'Quan tâm',
      _tabComic => 'Mạn kịch',
      _tabReal => 'Người thật',
      _ => 'Đề xuất',
    };
  }

  List<FeedDramaPageItem> _cacheListForTab(String tabKey) {
    return switch (tabKey) {
      _tabFollow => _followFeedItems,
      _tabComic => _comicFeedItems,
      _tabReal => _realFeedItems,
      _ => _discoverFeedItems,
    };
  }

  Future<({List<HongguoDramaItem> items, HongguoDiscoveryCursor? nextCursor})>
  _fetchChannelBatch(
    HongguoGenreKind kind, {
    HongguoDiscoveryCursor? cursor,
    HongguoDiscoverySelection? overrideSelection,
    Set<String> excludedIds = const <String>{},
  }) async {
    final selection =
        overrideSelection ?? HongguoDiscoverySelection(genreKind: kind);
    final useDefaultSort = overrideSelection == null;
    final seenAll = <String>{
      ...excludedIds,
      ...?_settings?.hongguoSeenSeriesIds,
    };
    var page = await HongguoDiscoveryService.instance.fetchDiscovery(
      selection,
      cursor: cursor,
      seenIds: seenAll,
      useDefaultFeedSort: useDefaultSort,
    );
    if (page.items.isEmpty && cursor != null) {
      page = await HongguoDiscoveryService.instance.fetchDiscovery(
        selection,
        seenIds: excludedIds,
        useDefaultFeedSort: useDefaultSort,
      );
    }
    return (items: page.items, nextCursor: page.nextCursor);
  }

  Future<void> _loadMoreDiscoverDramas() async {
    if (_isLoadingMore) return;
    _isLoadingMore = true;
    final feedGeneration = _feedGeneration;
    final feedTab = _currentFeedTab;
    try {
      final existingSids = _feedItems.map((e) => e.detail.seriesId).toSet();
      List<HongguoDramaItem> dramas = [];

      if (feedTab == _tabFollow) {
        final res = await HongguoSimilarEngine.instance.getFollowFeedList(
          excludedSeriesIds: existingSids,
          seedOffset: ++_followSeedOffset,
        );
        dramas = res.items;
      } else if (feedTab == _tabComic) {
        final batch = await _fetchChannelBatch(
          HongguoGenreKind.comicSeries,
          cursor: _comicCursor,
          overrideSelection: _comicSelectionOverride,
          excludedIds: existingSids,
        );
        _comicCursor = batch.nextCursor;
        dramas = batch.items;
      } else if (feedTab == _tabReal) {
        final batch = await _fetchChannelBatch(
          HongguoGenreKind.realPlay,
          cursor: _realCursor,
          overrideSelection: _realSelectionOverride,
          excludedIds: existingSids,
        );
        _realCursor = batch.nextCursor;
        dramas = batch.items;
      } else {
        dramas = await HongguoSimilarEngine.instance
            .getPersonalizedDiscoverList(excludedSeriesIds: existingSids);
      }

      if (!mounted ||
          feedGeneration != _feedGeneration ||
          feedTab != _currentFeedTab) {
        _isLoadingMore = false;
        return;
      }

      final seenIds = _settings?.hongguoSeenSeriesIds.toSet() ?? <String>{};
      final newItems = <FeedDramaPageItem>[];
      final dedupSids = _feedItems.map((e) => e.detail.seriesId).toSet();

      // Ưu tiên nạp các phim chưa xem
      for (final drama in dramas) {
        if (!dedupSids.contains(drama.seriesId) &&
            !seenIds.contains(drama.seriesId)) {
          newItems.add(_createFeedDramaItem(drama));
          dedupSids.add(drama.seriesId);
        }
      }

      // Fallback nếu toàn bộ phim vừa lấy về đều đã xem:
      if (newItems.isEmpty) {
        for (final drama in dramas) {
          if (!dedupSids.contains(drama.seriesId)) {
            newItems.add(_createFeedDramaItem(drama));
            dedupSids.add(drama.seriesId);
          }
        }
      }

      if (mounted) {
        setState(() {
          _feedItems.addAll(newItems);
          _cacheListForTab(_currentFeedTab).addAll(newItems);
          _isLoadingMore = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  /// Chuyển đổi giữa 4 tab trên Top Bar: 'follow' | 'comic' | 'real' | 'discover'
  Future<void> _switchFeedTab(
    String rawTabKey, {
    bool forceReload = false,
  }) async {
    final tabKey = _normalizeFeedTab(rawTabKey);
    if (_currentFeedTab == tabKey && !forceReload && _feedItems.isNotEmpty) {
      return;
    }
    _flushCurrentFeedPlaybackPosition();
    _disposeStandbyPlayers();
    final switchGeneration = ++_feedGeneration;
    _activationRequestId++;
    _isLoadingMore = false;

    // 1. Lưu lại vị trí và danh sách của tab hiện tại trước khi chuyển
    final prevTargetIds = _cacheListForTab(tabKey)
        .map((e) => e.detail.seriesId)
        .toSet();
    if (_currentFeedTab == tabKey) {
      prevTargetIds.addAll(_feedItems.map((e) => e.detail.seriesId));
    }
    _tabCurrentIndices[_currentFeedTab] = _currentIndex;
    final activeCache = _cacheListForTab(_currentFeedTab);
    activeCache
      ..clear()
      ..addAll(_feedItems);

    // Tạm dừng video và TTS ở tab cũ ngay lập tức
    unawaited(_activeController?.muteAndPause());
    _ttsScheduler?.stop();
    _ttsScheduler?.setDocument(null);

    if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
      final posMs =
          _activeController?.value.position.inMilliseconds ??
          _currentPos.inMilliseconds;
      HongguoFeedSessionCache.instance.savePositionMs(
        _mediaKey(_feedItems[_currentIndex]),
        posMs,
      );
    }

    setState(() {
      _currentFeedTab = tabKey;
      _isLoadingVideo = true;
      _feedLoadError = null;
      if (_feedItems.isEmpty) {
        _isInitialFeedLoading = true;
      }
      if (forceReload) {
        _showLoadingIndicator = true;
      }
    });
    _saveFeedPreferences();

    List<FeedDramaPageItem> targetItems = [];
    final cachedForTarget = _cacheListForTab(tabKey);
    bool emptyDirectFollowNotice = false;

    if (cachedForTarget.isNotEmpty && !forceReload) {
      targetItems = cachedForTarget;
    } else {
      _tabCurrentIndices[tabKey] = 0;
      try {
        if (tabKey == _tabFollow) {
          _followSeedOffset = forceReload ? _followSeedOffset + 1 : 0;
          var res = await HongguoSimilarEngine.instance.getFollowFeedList(
            excludedSeriesIds: forceReload ? prevTargetIds : null,
            seedOffset: _followSeedOffset,
          );
          if (res.items.isEmpty && forceReload) {
            res = await HongguoSimilarEngine.instance.getFollowFeedList(
              seedOffset: _followSeedOffset,
            );
          }
          emptyDirectFollowNotice =
              res.directFollowCount == 0 && res.items.isNotEmpty;
          targetItems = res.items.map(_createFeedDramaItem).toList();
        } else if (tabKey == _tabComic || tabKey == _tabReal) {
          final isComic = tabKey == _tabComic;
          final kind = isComic
              ? HongguoGenreKind.comicSeries
              : HongguoGenreKind.realPlay;
          final overrideSel = isComic
              ? _comicSelectionOverride
              : _realSelectionOverride;
          final currentCursor = isComic ? _comicCursor : _realCursor;

          final batch = await _fetchChannelBatch(
            kind,
            cursor: forceReload ? currentCursor : null,
            overrideSelection: overrideSel,
            excludedIds: forceReload ? prevTargetIds : const <String>{},
          );
          if (isComic) {
            _comicCursor = batch.nextCursor;
          } else {
            _realCursor = batch.nextCursor;
          }
          final sorted = _prioritizeUnwatchedDramas(batch.items);
          targetItems = sorted.map(_createFeedDramaItem).toList();
        } else {
          var list = await HongguoSimilarEngine.instance
              .getPersonalizedDiscoverList(
                excludedSeriesIds: forceReload ? prevTargetIds : null,
                resetCursor: false,
              );
          if (list.isEmpty && forceReload) {
            list = await HongguoSimilarEngine.instance
                .getPersonalizedDiscoverList(resetCursor: true);
          }
          final sorted = _prioritizeUnwatchedDramas(list);
          targetItems = sorted.map(_createFeedDramaItem).toList();
        }
        cachedForTarget
          ..clear()
          ..addAll(targetItems);
      } catch (e) {
        debugPrint('[HongguoFeedScreen] Lỗi nạp tab $tabKey: $e');
      }
    }

    if (!mounted ||
        switchGeneration != _feedGeneration ||
        _currentFeedTab != tabKey) {
      return;
    }

    if (emptyDirectFollowNotice) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Chưa có phim Yêu thích/Xem sau — đang đề xuất phim nổi bật cùng gu',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
          backgroundColor: const Color(0xFF22242A),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
    }

    if (targetItems.isNotEmpty) {
      _feedItems.clear();
      _feedItems.addAll(targetItems);
      final restoredIndex = forceReload
          ? 0
          : (_tabCurrentIndices[tabKey] ?? 0).clamp(0, targetItems.length - 1);
      _currentIndex = restoredIndex;
      _tabCurrentIndices[tabKey] = restoredIndex;
      _isInitialFeedLoading = false;
      _feedLoadError = null;
      _preloadingMediaKeys.clear();
      if (!forceReload) {
        for (final entry in HongguoFeedSessionCache.instance.preparedSources.entries) {
          if (entry.value.isFresh) {
            _preloadedSources[entry.key] = entry.value;
          }
        }
        final savedMs = HongguoFeedSessionCache.instance.lastPositionMsByMediaKey[
          _mediaKey(targetItems[restoredIndex])
        ];
        if (savedMs != null && savedMs > 1500) {
          _pendingInitialSeekMs = savedMs;
        }
      } else {
        _preloadedSources.clear();
      }
      _maintainFeedWindow(restoredIndex);
      _dramaEpisodeSessionKey++;
      _replacePageController(restoredIndex);
      _activePageIndex = -1;
      _saveSessionToCache();
      await _activatePage(restoredIndex);
    } else {
      setState(() {
        _isLoadingVideo = false;
        _showLoadingIndicator = false;
        _isInitialFeedLoading = false;
        if (_feedItems.isEmpty) {
          _feedLoadError =
              'Chưa tải được nguồn phim. Vui lòng kiểm tra mạng rồi thử lại.';
        }
      });
    }
  }

  /// Lọc nhanh theo thể loại khi người dùng chạm vào thẻ tag trên video hoặc bảng chi tiết.
  /// Khóa chặt hệ sinh thái đang xem (Hoạt hình -> Mạn kịch, Người thật -> Người thật).
  void _filterByTag(String tag, {HongguoDramaDetail? detail}) {
    HapticFeedback.mediumImpact();
    final activeDetail =
        detail ??
        (_currentIndex >= 0 && _currentIndex < _feedItems.length
            ? _feedItems[_currentIndex].detail
            : null);

    var fallbackSource = activeDetail?.sourceCategory ?? '';
    if (fallbackSource.isEmpty) {
      if (_currentFeedTab == _tabComic) {
        fallbackSource = HongguoGenreKind.comicSeries.categorySlug;
      } else if (_currentFeedTab == _tabReal) {
        fallbackSource = HongguoGenreKind.realPlay.categorySlug;
      }
    }

    final cleanZh = tag.replaceAll(RegExp(r'[\[\]#\s]'), '').trim();
    final selection = HongguoDiscoveryService.instance.resolveSelectionForTag(
      cleanZh,
      preferredSourceCategory: fallbackSource,
      categoryIds: activeDetail?.categoryIds ?? const <String>[],
      allDramaTags: activeDetail?.tags ?? const <String>[],
    );
    final groups = HongguoDiscoveryService.instance.getSelectorGroups(
      selection.genreKind,
    );
    final summaryLabel = selection.buildSummaryLabel(groups);
    final targetTab = selection.genreKind == HongguoGenreKind.comicSeries
        ? _tabComic
        : _tabReal;

    setState(() {
      if (targetTab == _tabComic) {
        _comicSelectionOverride = selection;
        _comicCursor = null;
        _comicFeedItems.clear();
      } else {
        _realSelectionOverride = selection;
        _realCursor = null;
        _realFeedItems.clear();
      }
      _tabCurrentIndices[targetTab] = 0;
    });

    HongguoSimilarEngine.instance.recordInterest([cleanZh], 2.0);

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.label_rounded, color: Color(0xFFFF6A00), size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Đang lọc: $summaryLabel',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF22242A),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );

    _switchFeedTab(targetTab, forceReload: true);
  }

  /// Mở Bottom Sheet "Đề xuất tương tự (相关推荐)" chuẩn API ByteDance
  void _openSimilarDramasSheet(FeedDramaPageItem item) {
    HongguoSimilarEngine.instance.recordInterest(item.detail.tags, 3.0);
    HongguoRelatedDramaSheet.show(
      context,
      currentDetail: item.detail,
      isTranslationEnabled: _isTranslationEnabled,
      onSelectDrama: (selectedDrama) {
        Navigator.pop(context);
        final detail = _dramaItemToDetail(selectedDrama);
        _switchToDramaEpisodeMode(detail);
      },
      onPlaySimilarFeed: (similarDramas) {
        Navigator.pop(context);
        _loadSimilarDramasIntoFeed(similarDramas);
      },
    );
  }

  /// Nạp chuỗi các phim tương tự vào Feed và bắt đầu lướt
  Future<void> _loadSimilarDramasIntoFeed(
    List<HongguoDramaItem> similarDramas,
  ) async {
    HapticFeedback.mediumImpact();
    final items = <FeedDramaPageItem>[];
    for (final drama in similarDramas) {
      items.add(_createFeedDramaItem(drama));
    }
    if (items.isEmpty) return;

    _flushCurrentFeedPlaybackPosition();
    _disposeStandbyPlayers();
    setState(() {
      _feedGeneration++;
      _activationRequestId++;
      _isDramaEpisodeMode = false;
      _resetAutoNextState();
      _feedItems.clear();
      _feedItems.addAll(items);
      _currentIndex = 0;
      _preloadedSources.clear();
      _preloadingMediaKeys.clear();
      _dramaEpisodeSessionKey++;
    });
    _replacePageController(0);
    _activePageIndex = -1;
    await _activatePage(0);

    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.auto_awesome_motion_rounded,
              color: Color(0xFF2DE1FC),
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Đang lướt chuỗi ${items.length} phim tương tự theo Zone',
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF1E2024),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  void _togglePlayPause() {
    HapticFeedback.lightImpact();
    if (_activeController == null) return;
    if (_activeController!.value.isPlaying) {
      _flushCurrentFeedPlaybackPosition();
      _cancelLiveWarmupPause(finishTranslatorWarmup: false);
      _activeController!.player.pause();
      _ttsScheduler?.pause();
      _liveTranslator?.onVideoStateUpdate(
        positionMs: _currentPos.inMilliseconds,
        isPlaying: false,
        isBuffering: _isPlayerBuffering,
        isScrubbing: _isScrubbing,
        playbackSpeed: _playbackSpeed,
      );
      setState(() {
        _isManuallyPaused = true;
        _showPlayPauseAnim = true;
      });
    } else {
      _cancelLiveWarmupPause(finishTranslatorWarmup: true);
      _activeController!.player.play();
      _ttsScheduler?.resume();
      _liveTranslator?.onVideoStateUpdate(
        positionMs: _currentPos.inMilliseconds,
        isPlaying: true,
        isBuffering: _isPlayerBuffering,
        isScrubbing: _isScrubbing,
        playbackSpeed: _playbackSpeed,
      );
      setState(() {
        _isManuallyPaused = false;
        _showPlayPauseAnim = true;
      });
    }
    Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _showPlayPauseAnim = false);
    });
  }

  void _onDoubleTapAt(Offset globalPos) {
    HapticFeedback.mediumImpact();
    setState(() {
      _heartAnimPos = globalPos;
      _showHeartAnim = true;
    });
    if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
      final curItem = _feedItems[_currentIndex];
      HongguoSimilarEngine.instance.recordInterest(curItem.detail.tags, 5.0);
    }
    Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _showHeartAnim = false);
    });
  }

  static const List<double> _feedPlaybackSpeeds = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
  ];

  String _formatPlaybackSpeed(double speed) {
    return speed == speed.truncateToDouble()
        ? '${speed.toStringAsFixed(1)}x'
        : '${speed}x';
  }

  Future<void> _setTransientPlaybackSpeed(double speed) async {
    setState(() {
      _playbackSpeed = speed;
    });
    await _activeController?.player.setRate(speed);
    if (_isTtsActive && _ttsScheduler != null && _activeController != null) {
      _ttsScheduler!.onVideoStateUpdate(
        positionMs: _currentPos.inMilliseconds,
        isPlaying: _activeController!.value.isPlaying && !_isManuallyPaused,
        isBuffering: _isPlayerBuffering,
        isScrubbing: _isScrubbing,
        playbackSpeed: speed,
      );
    }
    _liveTranslator?.onVideoStateUpdate(
      positionMs: _currentPos.inMilliseconds,
      isPlaying: _waitingLiveWarmupResume
          ? true
          : ((_activeController?.value.isPlaying ?? false) &&
                !_isManuallyPaused),
      isBuffering: _isPlayerBuffering,
      isScrubbing: _isScrubbing,
      playbackSpeed: speed,
    );
  }

  Future<void> _applyPlaybackSpeed(double speed) async {
    HapticFeedback.lightImpact();
    _isTemp2xActive = false;
    _isHoldingSide2x = false;
    _temp2xWillLock = false;
    if ((speed - 2.0).abs() >= 0.01) {
      _is2xLocked = false;
    }
    _settings?.hongguoPlaybackSpeed = speed;
    await _setTransientPlaybackSpeed(speed);
  }

  void _onFeedLongPressStart(LongPressStartDetails details) {
    final screenWidth = MediaQuery.of(context).size.width;
    final dx = details.globalPosition.dx;
    final isSideZone = dx <= screenWidth * 0.28 || dx >= screenWidth * 0.72;
    if (!isSideZone) {
      _isHoldingSide2x = false;
      _showFeedQuickSettingsSheet();
      return;
    }

    HapticFeedback.selectionClick();
    _isHoldingSide2x = true;
    _temp2xWillLock = false;
    if (!_is2xLocked) {
      _speedBeforeTemp2x = _playbackSpeed;
      setState(() {
        _isTemp2xActive = true;
      });
      unawaited(_setTransientPlaybackSpeed(2.0));
    } else {
      setState(() {
        _isTemp2xActive = true;
      });
    }
  }

  void _onFeedLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    if (!_isHoldingSide2x) return;
    final dy = details.offsetFromOrigin.dy;
    final shouldLock = dy >= 48.0;
    if (shouldLock != _temp2xWillLock) {
      if (shouldLock) {
        HapticFeedback.mediumImpact();
      }
      setState(() {
        _temp2xWillLock = shouldLock;
      });
    }
  }

  void _onFeedLongPressEnd(LongPressEndDetails details) {
    if (!_isHoldingSide2x) return;
    _finishSide2xHold(allowLock: true);
  }

  void _onFeedLongPressCancel() {
    if (!_isHoldingSide2x) return;
    _finishSide2xHold(allowLock: false);
  }

  void _finishSide2xHold({required bool allowLock}) {
    final shouldLock = allowLock && _temp2xWillLock;
    final wasAlreadyLocked = _is2xLocked;
    _isHoldingSide2x = false;

    if (shouldLock) {
      if (wasAlreadyLocked) {
        // Đã khóa 2x trước đó và người dùng giữ + vuốt xuống lần nữa -> mở khóa về tốc độ cũ
        final restore = (_speedBeforeLock2x - 2.0).abs() < 0.01
            ? 1.0
            : _speedBeforeLock2x;
        setState(() {
          _isTemp2xActive = false;
          _temp2xWillLock = false;
          _is2xLocked = false;
        });
        unawaited(_setTransientPlaybackSpeed(restore));
      } else {
        _speedBeforeLock2x = _speedBeforeTemp2x;
        setState(() {
          _isTemp2xActive = false;
          _temp2xWillLock = false;
          _is2xLocked = true;
        });
        unawaited(_setTransientPlaybackSpeed(2.0));
      }
      return;
    }

    setState(() {
      _isTemp2xActive = false;
      _temp2xWillLock = false;
    });
    if (!wasAlreadyLocked) {
      unawaited(_setTransientPlaybackSpeed(_speedBeforeTemp2x));
    }
  }

  void _unlock2xSpeed() {
    HapticFeedback.lightImpact();
    final restore = (_speedBeforeLock2x - 2.0).abs() < 0.01
        ? 1.0
        : _speedBeforeLock2x;
    setState(() {
      _is2xLocked = false;
      _isTemp2xActive = false;
      _temp2xWillLock = false;
    });
    unawaited(_setTransientPlaybackSpeed(restore));
  }

  /// Mở bộ chọn tốc độ phát video dạng Bottom Sheet
  Future<void> _showFeedSpeedSheet() async {
    HapticFeedback.lightImpact();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Chọn tốc độ phát',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                ..._feedPlaybackSpeeds.map((speed) {
                  final selected = (_playbackSpeed - speed).abs() < 0.01;
                  final label = _formatPlaybackSpeed(speed);
                  return ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    leading: Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: selected
                          ? AppColors.primaryEmerald
                          : Colors.white54,
                    ),
                    title: Text(
                      speed == 1.0 ? '$label (Mặc định)' : label,
                      style: TextStyle(
                        color: selected
                            ? AppColors.primaryEmerald
                            : Colors.white,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.normal,
                      ),
                    ),
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      if (selected) return;
                      await _applyPlaybackSpeed(speed);
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _refreshMissingEpisodeCount(int index) async {
    if (index < 0 || index >= _feedItems.length) return;
    final item = _feedItems[index];
    final seriesId = item.detail.seriesId;
    if (seriesId.isEmpty) return;
    try {
      final fullDetail = await _resolver.getDramaDetail(seriesId);
      if (!mounted) return;
      final resolvedTotal = math.max(
        fullDetail.episodes.length,
        fullDetail.totalEpisodes,
      );
      if (resolvedTotal <= 1) return;
      final idx = _feedItems.indexWhere(
        (it) =>
            it.detail.seriesId == seriesId &&
            it.episodeIndex == item.episodeIndex,
      );
      if (idx == -1) return;
      final epIdx = item.episodeIndex.clamp(1, fullDetail.episodes.length);
      final realVid = fullDetail.episodes.isNotEmpty
          ? fullDetail.episodes[epIdx - 1].vid
          : item.vid;
      setState(() {
        _feedItems[idx] = FeedDramaPageItem(
          detail: fullDetail,
          episodeIndex: item.episodeIndex,
          vid: realVid.isNotEmpty ? realVid : item.vid,
        );
      });
    } catch (_) {}
  }

  Future<void> _toggleWatchLater(FeedDramaPageItem item, bool isSaved) async {
    HapticFeedback.lightImpact();
    final repo = await WatchLaterRepository.getInstance();
    if (isSaved) {
      await repo.removeItem(item.detail.seriesId);
    } else {
      await repo.addItem(
        WatchLaterItem(
          id: item.detail.seriesId,
          title: item.detail.title,
          coverUrl: item.detail.cover,
          source: 'hongguo',
          targetUrl: 'https://hongguoduanju.com/player/${item.detail.seriesId}',
          seriesId: item.detail.seriesId,
          totalEpisodes: item.detail.totalEpisodes,
          addedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      HongguoSimilarEngine.instance.recordInterest(item.detail.tags, 4.0);
    }
  }

  void _enableCleanMode() {
    HapticFeedback.mediumImpact();
    setState(() {
      _isCleanMode = true;
    });
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Row(
          children: [
            Icon(Icons.touch_app_rounded, color: Colors.white, size: 16),
            SizedBox(width: 8),
            Expanded(
              child: Text('Đã ẩn giao diện. Chạm vào màn hình để hiện lại.'),
            ),
          ],
        ),
        backgroundColor: Colors.black87,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Widget _buildQuickActionTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    Color iconColor = Colors.white,
    Color? highlightColor,
    bool isActive = false,
  }) {
    final activeColor = highlightColor ?? iconColor;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            color: isActive
                ? activeColor.withValues(alpha: 0.16)
                : const Color(0xFF15171E),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isActive
                  ? activeColor.withValues(alpha: 0.65)
                  : Colors.white10,
              width: 0.8,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: isActive ? activeColor : iconColor, size: 20),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isActive ? activeColor : Colors.white70,
                  fontSize: 10.5,
                  fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Mở bảng cài đặt nhanh khi nhấn giữ vào video (gồm 4 tác vụ nhanh + Tốc độ, Chất lượng & Dịch ML Kit).
  Future<void> _showFeedQuickSettingsSheet() async {
    HapticFeedback.mediumImpact();
    final currentItem =
        (_currentIndex >= 0 && _currentIndex < _feedItems.length)
        ? _feedItems[_currentIndex]
        : null;
    final rawTiers =
        _activeVideoInfo?.ladder?.availableQualityTiers ??
        const <String>['1080', '720', '480', '360'];
    final ascTiers = List<String>.from(rawTiers)
      ..sort((a, b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
    final qualityOptions = <({String key, String label})>[
      for (final t in ascTiers) (key: t, label: '${t}P'),
      const (key: 'auto', label: 'Tự động'),
    ];

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(sheetCtx).size.height * 0.82,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 10),
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF21242D),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white10),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 0. Hàng 4 tác vụ nhanh gọn: Dịch Live · Lưu lại · Tương tự · Ẩn nút
                            if (currentItem != null) ...[
                              Row(
                                children: [
                                  Builder(
                                    builder: (_) {
                                      final translator = _liveTranslator;
                                      if (translator == null) {
                                        return _buildQuickActionTile(
                                          icon: Icons.spatial_audio_rounded,
                                          label: 'Dịch Live',
                                          highlightColor: const Color(
                                            0xFF64B5F6,
                                          ),
                                          onTap: () {
                                            Navigator.of(ctx).pop();
                                            _openLiveTranslateSheet();
                                          },
                                          onLongPress: () {
                                            HapticFeedback.mediumImpact();
                                            _toggleLiveTranslate(true);
                                            if (sheetCtx.mounted) {
                                              setSheetState(() {});
                                            }
                                          },
                                        );
                                      }
                                      return Expanded(
                                        child: AnimatedBuilder(
                                          animation: translator,
                                          builder: (_, _) {
                                            final isActive =
                                                translator.isEnabled;
                                            return Row(
                                              children: [
                                                _buildQuickActionTile(
                                                  icon: Icons
                                                      .spatial_audio_rounded,
                                                  label: isActive
                                                      ? '+${translator.leadSeconds.toStringAsFixed(1)}s'
                                                      : 'Dịch Live',
                                                  highlightColor: const Color(
                                                    0xFF64B5F6,
                                                  ),
                                                  isActive: isActive,
                                                  onTap: () {
                                                    Navigator.of(ctx).pop();
                                                    _openLiveTranslateSheet();
                                                  },
                                                  onLongPress: () {
                                                    HapticFeedback.mediumImpact();
                                                    _toggleLiveTranslate(
                                                      !isActive,
                                                    );
                                                    if (sheetCtx.mounted) {
                                                      setSheetState(() {});
                                                    }
                                                  },
                                                ),
                                              ],
                                            );
                                          },
                                        ),
                                      );
                                    },
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child:
                                        ValueListenableBuilder<
                                          List<WatchLaterItem>
                                        >(
                                          valueListenable: WatchLaterRepository
                                              .watchLaterNotifier,
                                          builder: (_, wlList, _) {
                                            final isSaved = wlList.any(
                                              (w) =>
                                                  w.seriesId ==
                                                  currentItem.detail.seriesId,
                                            );
                                            return Row(
                                              children: [
                                                _buildQuickActionTile(
                                                  icon: isSaved
                                                      ? Icons.star_rounded
                                                      : Icons
                                                            .star_outline_rounded,
                                                  iconColor: isSaved
                                                      ? const Color(0xFFFFB800)
                                                      : Colors.white,
                                                  highlightColor: const Color(
                                                    0xFFFFB800,
                                                  ),
                                                  isActive: isSaved,
                                                  label: isSaved
                                                      ? 'Đã lưu'
                                                      : 'Lưu lại',
                                                  onTap: () =>
                                                      _toggleWatchLater(
                                                        currentItem,
                                                        isSaved,
                                                      ),
                                                ),
                                              ],
                                            );
                                          },
                                        ),
                                  ),
                                  const SizedBox(width: 8),
                                  _buildQuickActionTile(
                                    icon: Icons.auto_awesome_motion_rounded,
                                    iconColor: const Color(0xFF2DE1FC),
                                    label: 'Tương tự',
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _openSimilarDramasSheet(currentItem);
                                    },
                                  ),
                                  const SizedBox(width: 8),
                                  _buildQuickActionTile(
                                    icon: Icons.visibility_off_outlined,
                                    label: 'Ẩn nút',
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _enableCleanMode();
                                    },
                                  ),
                                ],
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 10),
                                child: Divider(
                                  height: 1,
                                  color: Colors.white10,
                                ),
                              ),
                            ],

                            // 1. Tốc độ phát
                            Row(
                              children: [
                                const Icon(
                                  Icons.speed_rounded,
                                  color: Colors.white,
                                  size: 17,
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  'Tốc độ phát',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  _formatPlaybackSpeed(_playbackSpeed),
                                  style: const TextStyle(
                                    color: AppColors.primaryEmerald,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                color: const Color(0xFF15171E),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: _feedPlaybackSpeeds
                                    .map((speed) {
                                      final selected =
                                          (_playbackSpeed - speed).abs() < 0.01;
                                      return Expanded(
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () async {
                                            if (selected) return;
                                            await _applyPlaybackSpeed(speed);
                                            if (sheetCtx.mounted) {
                                              setSheetState(() {});
                                            }
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 7,
                                            ),
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: selected
                                                  ? AppColors.primaryEmerald
                                                        .withValues(alpha: 0.22)
                                                  : Colors.transparent,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: selected
                                                  ? Border.all(
                                                      color: AppColors
                                                          .primaryEmerald
                                                          .withValues(
                                                            alpha: 0.7,
                                                          ),
                                                      width: 0.8,
                                                    )
                                                  : null,
                                            ),
                                            child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              child: Text(
                                                _formatPlaybackSpeed(speed),
                                                maxLines: 1,
                                                style: TextStyle(
                                                  color: selected
                                                      ? AppColors.primaryEmerald
                                                      : Colors.white70,
                                                  fontSize: 11.5,
                                                  fontWeight: selected
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    })
                                    .toList(growable: false),
                              ),
                            ),

                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: Divider(height: 1, color: Colors.white10),
                            ),

                            // 2. Chất lượng phát
                            Row(
                              children: [
                                const Icon(
                                  Icons.high_quality_rounded,
                                  color: Colors.white,
                                  size: 17,
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  'Chất lượng phát',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  _preferredQuality == 'auto'
                                      ? (_activeVideoInfo
                                                ?.selectedRendition
                                                ?.qualityLabel ??
                                            'Tự động')
                                      : '${_preferredQuality}P',
                                  style: const TextStyle(
                                    color: AppColors.primaryEmerald,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                color: const Color(0xFF15171E),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: qualityOptions
                                    .map((opt) {
                                      final selected =
                                          _preferredQuality == opt.key;
                                      return Expanded(
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () async {
                                            Navigator.of(ctx).pop();
                                            await _selectFeedQuality(opt.key);
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 7,
                                            ),
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: selected
                                                  ? AppColors.primaryEmerald
                                                        .withValues(alpha: 0.22)
                                                  : Colors.transparent,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: selected
                                                  ? Border.all(
                                                      color: AppColors
                                                          .primaryEmerald
                                                          .withValues(
                                                            alpha: 0.7,
                                                          ),
                                                      width: 0.8,
                                                    )
                                                  : null,
                                            ),
                                            child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              child: Text(
                                                opt.label,
                                                maxLines: 1,
                                                style: TextStyle(
                                                  color: selected
                                                      ? AppColors.primaryEmerald
                                                      : Colors.white70,
                                                  fontSize: 11.5,
                                                  fontWeight: selected
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    })
                                    .toList(growable: false),
                              ),
                            ),

                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: Divider(height: 1, color: Colors.white10),
                            ),

                            // 2b. Chế độ giải mã & phát (Local | HF+Local | HF + nút ? giải thích)
                            HongguoResolverModeSelector(
                              value: _resolverEngine,
                              compactDark: true,
                              title: 'Nguồn giải mã',
                              onChanged: (mode) {
                                unawaited(_onResolverEngineChanged(mode));
                                if (sheetCtx.mounted) {
                                  setSheetState(() {});
                                }
                              },
                            ),

                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: Divider(height: 1, color: Colors.white10),
                            ),

                            // 3. Hàng đáy gọn: nút Dịch ML Kit thu gọn + nút Cài đặt nút ngoài màn hình
                            Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      _toggleFeedTranslation(
                                        showSnackBar: false,
                                      );
                                      if (sheetCtx.mounted) {
                                        setSheetState(() {});
                                      }
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: _isTranslationEnabled
                                            ? AppColors.primaryEmerald
                                                  .withValues(alpha: 0.16)
                                            : const Color(0xFF15171E),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: _isTranslationEnabled
                                              ? AppColors.primaryEmerald
                                                    .withValues(alpha: 0.65)
                                              : Colors.white10,
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.translate_rounded,
                                            color: _isTranslationEnabled
                                                ? AppColors.primaryEmerald
                                                : Colors.white60,
                                            size: 16,
                                          ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              _isTranslationEnabled
                                                  ? 'Dịch ML Kit: Bật'
                                                  : 'Dịch ML Kit: Tắt',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: _isTranslationEnabled
                                                    ? AppColors.primaryEmerald
                                                    : Colors.white70,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _showFeedOutsideButtonsSettingsSheet();
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF15171E),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: _outsideButtonCount > 0
                                              ? const Color(0xFFFF6A00)
                                                    .withValues(alpha: 0.65)
                                              : Colors.white10,
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.tune_rounded,
                                            color: _outsideButtonCount > 0
                                                ? const Color(0xFFFF6A00)
                                                : Colors.white70,
                                            size: 16,
                                          ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              _outsideButtonCount > 0
                                                  ? 'Cài đặt ($_outsideButtonCount/4)'
                                                  : 'Cài đặt',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: _outsideButtonCount > 0
                                                    ? const Color(0xFFFF6A00)
                                                    : Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                Navigator.of(ctx).pop();
                                _openDualVolumeSheet();
                              },
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF15171E),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: AppColors.primaryEmerald.withValues(
                                      alpha: 0.45,
                                    ),
                                    width: 0.8,
                                  ),
                                ),
                                child: const Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.graphic_eq_rounded,
                                      color: AppColors.primaryEmerald,
                                      size: 16,
                                    ),
                                    SizedBox(width: 6),
                                    Text(
                                      'Âm lượng & Tinh chỉnh Giọng AI',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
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
            );
          },
        );
      },
    );
  }

  int get _outsideButtonCount =>
      (_showLiveBtnOutside ? 1 : 0) +
      (_showSaveBtnOutside ? 1 : 0) +
      (_showSimilarBtnOutside ? 1 : 0) +
      (_showHideBtnOutside ? 1 : 0);

  void _setAllOutsideButtons(bool visible) {
    HapticFeedback.lightImpact();
    setState(() {
      _showLiveBtnOutside = visible;
      _showSaveBtnOutside = visible;
      _showSimilarBtnOutside = visible;
      _showHideBtnOutside = visible;
    });
    _settings?.hongguoFeedShowLiveButton = visible;
    _settings?.hongguoFeedShowSaveButton = visible;
    _settings?.hongguoFeedShowSimilarButton = visible;
    _settings?.hongguoFeedShowHideButton = visible;
  }

  /// Bảng cài đặt chọn nút phụ nào được đưa ra ngoài cột phải màn hình video.
  Future<void> _showFeedOutsideButtonsSettingsSheet() async {
    HapticFeedback.lightImpact();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            Widget buildButtonSwitch({
              required IconData icon,
              required Color iconColor,
              required String title,
              required String subtitle,
              required bool value,
              required ValueChanged<bool> onChanged,
            }) {
              return ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: iconColor, size: 18),
                ),
                title: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                ),
                trailing: Switch.adaptive(
                  value: value,
                  activeTrackColor: AppColors.primaryEmerald.withValues(
                    alpha: 0.45,
                  ),
                  activeThumbColor: AppColors.primaryEmerald,
                  onChanged: (v) {
                    onChanged(v);
                    if (sheetCtx.mounted) setSheetState(() {});
                  },
                ),
                onTap: () {
                  onChanged(!value);
                  if (sheetCtx.mounted) setSheetState(() {});
                },
              );
            }

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(sheetCtx).size.height * 0.82,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Hiển thị nút ngoài màn hình',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Chọn nút muốn đưa ra cột phải (mặc định chỉ giữ 3 nút chính)',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              _setAllOutsideButtons(_outsideButtonCount < 4);
                              if (sheetCtx.mounted) setSheetState(() {});
                            },
                            child: Text(
                              _outsideButtonCount < 4 ? 'Hiện cả 4' : 'Thu gọn',
                              style: const TextStyle(
                                color: AppColors.primaryEmerald,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF21242D),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white10),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            buildButtonSwitch(
                              icon: Icons.spatial_audio_rounded,
                              iconColor: const Color(0xFF64B5F6),
                              title: 'Dịch Live',
                              subtitle: 'Nút nghe dịch trực tiếp Gemini Live',
                              value: _showLiveBtnOutside,
                              onChanged: (v) {
                                setState(() => _showLiveBtnOutside = v);
                                _settings?.hongguoFeedShowLiveButton = v;
                              },
                            ),
                            const Divider(height: 1, color: Colors.white10),
                            buildButtonSwitch(
                              icon: Icons.star_rounded,
                              iconColor: const Color(0xFFFFB800),
                              title: 'Lưu lại',
                              subtitle: 'Nút lưu nhanh vào danh sách Xem sau',
                              value: _showSaveBtnOutside,
                              onChanged: (v) {
                                setState(() => _showSaveBtnOutside = v);
                                _settings?.hongguoFeedShowSaveButton = v;
                              },
                            ),
                            const Divider(height: 1, color: Colors.white10),
                            buildButtonSwitch(
                              icon: Icons.auto_awesome_motion_rounded,
                              iconColor: const Color(0xFF2DE1FC),
                              title: 'Tương tự',
                              subtitle: 'Nút tìm các phim cùng gu nhanh',
                              value: _showSimilarBtnOutside,
                              onChanged: (v) {
                                setState(() => _showSimilarBtnOutside = v);
                                _settings?.hongguoFeedShowSimilarButton = v;
                              },
                            ),
                            const Divider(height: 1, color: Colors.white10),
                            buildButtonSwitch(
                              icon: Icons.visibility_off_outlined,
                              iconColor: Colors.white70,
                              title: 'Ẩn nút',
                              subtitle: 'Nút chuyển chế độ xem sạch màn hình',
                              value: _showHideBtnOutside,
                              onChanged: (v) {
                                setState(() => _showHideBtnOutside = v);
                                _settings?.hongguoFeedShowHideButton = v;
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Xoay toàn màn hình ngang (Landscape Fullscreen)
  void _toggleLandscapeFullscreen() {
    HapticFeedback.mediumImpact();
    setState(() {
      _isLandscapeFullscreen = !_isLandscapeFullscreen;
    });
    if (_isLandscapeFullscreen) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  /// Chuyển từ chế độ Khám phá sang Chế độ Xem trọn bộ của phim được chọn
  Future<void> _switchToDramaEpisodeMode(
    HongguoDramaDetail detail, {
    int targetEpisode = 1,
  }) async {
    HapticFeedback.mediumImpact();
    _flushCurrentFeedPlaybackPosition();

    // Lưu lại danh sách khám phá nếu chưa lưu
    if (!_isDramaEpisodeMode) {
      _savedDiscoverItems = List.from(_feedItems);
      _savedDiscoverIndex = _currentIndex;
    }

    // Nếu detail chưa có danh sách tập đầy đủ, nạp chi tiết từ resolver
    HongguoDramaDetail fullDetail = detail;
    if (detail.episodes.isEmpty ||
        (detail.episodes.length <= 1 && detail.totalEpisodes > 1)) {
      try {
        final fetched = await _resolver.getDramaDetail(detail.seriesId);
        if (fetched.episodes.isNotEmpty) {
          fullDetail = fetched;
        }
      } catch (_) {}
      if (!mounted) return;
    }

    final totalCount = fullDetail.episodes.isNotEmpty
        ? fullDetail.episodes.length
        : fullDetail.totalEpisodes;
    final maxIdx = totalCount > 0 ? totalCount - 1 : 0;
    final int targetIdx = (targetEpisode - 1).clamp(0, maxIdx).toInt();

    _replacePageController(targetIdx);
    _activePageIndex = -1;

    setState(() {
      _isDramaEpisodeMode = true;
      _currentDramaDetail = fullDetail;
      _dramaEpisodeSessionKey++;
      _populateDramaEpisodes(fullDetail, initialEpisode: targetEpisode);
    });

    await _activatePage(targetIdx);
  }

  /// Quay lại chế độ Khám phá (Discover Feed)
  void _handleBackNavigation() {
    HapticFeedback.lightImpact();
    if (_isCleanMode) {
      setState(() => _isCleanMode = false);
      return;
    }
    if (_isLandscapeFullscreen) {
      _toggleLandscapeFullscreen();
      return;
    }

    if (_isDramaEpisodeMode && _savedDiscoverItems.isNotEmpty) {
      // Quay lại Discover Feed
      _flushCurrentFeedPlaybackPosition();
      _disposeStandbyPlayers();
      setState(() {
        _feedGeneration++;
        _activationRequestId++;
        _isDramaEpisodeMode = false;
        _currentDramaDetail = null;
        _resetAutoNextState();
        _feedItems.clear();
        _feedItems.addAll(_savedDiscoverItems);
        _currentIndex = _savedDiscoverIndex.clamp(0, _feedItems.length - 1);
        _preloadedSources.clear();
        _preloadingMediaKeys.clear();
        _dramaEpisodeSessionKey++;
      });
      _replacePageController(_currentIndex);
      _activePageIndex = -1;
      _activatePage(_currentIndex);
    } else {
      _flushCurrentFeedPlaybackPosition();
      if (_isDramaEpisodeMode) {
        _resetAutoNextState(syncPlaylistLoop: false);
      }
      Navigator.pop(context);
    }
  }

  /// Mở Bottom Sheet chọn tập chuẩn ByteDance (Frame 15 Style)
  void _showEpisodePickerSheet(HongguoDramaDetail detail) {
    HapticFeedback.lightImpact();
    final currentEpisodeNum =
        (_currentIndex >= 0 && _currentIndex < _feedItems.length)
        ? _feedItems[_currentIndex].episodeIndex
        : 1;

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => _ByteDanceEpisodePickerSheet(
        detail: detail,
        currentEpisode: currentEpisodeNum,
        isTranslationEnabled: _isTranslationEnabled,
        onSelectEpisode: (epIndex, fullDetail) async {
          Navigator.pop(ctx);
          if (_isDramaEpisodeMode) {
            final targetPage = (epIndex - 1).clamp(0, _feedItems.length - 1);
            if (targetPage != _currentIndex) {
              _currentIndex = targetPage;
              _pageController.jumpToPage(targetPage);
            }
          } else {
            // Đang ở Discover Feed -> chuyển sang Drama Episode Mode của phim này với toàn bộ tập
            await _switchToDramaEpisodeMode(fullDetail, targetEpisode: epIndex);
          }
        },
        onSelectTag: (tag) => _filterByTag(tag, detail: detail),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: buildDarkCinemaTheme(),
      child: PopScope(
        canPop: !_isDramaEpisodeMode && !_isLandscapeFullscreen && !_isCleanMode,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleBackNavigation();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
        body: Stack(
          children: [
            // 1. Vertical PageView lướt video dạng TikTok/Shorts
            NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.depth != 0 ||
                    notification.metrics.axis != Axis.vertical) {
                  return false;
                }
                if (notification is ScrollStartNotification) {
                  _isPageScrolling = true;
                } else if (notification is ScrollEndNotification) {
                  _isPageScrolling = false;
                  final targetIndex = _pendingScrollSettleIndex;
                  if (targetIndex != null && targetIndex == _currentIndex) {
                    _pendingScrollSettleIndex = null;
                    _pageActivateDebounce?.cancel();
                    unawaited(_activatePage(targetIndex));
                  }
                }
                return false;
              },
              child: PageView.builder(
                key: ValueKey(
                  'hongguo_page_view_${_isDramaEpisodeMode ? _currentDramaDetail?.seriesId : _currentFeedTab}_$_dramaEpisodeSessionKey',
                ),
                controller: _pageController,
                scrollDirection: Axis.vertical,
                physics: _isLandscapeFullscreen
                    ? const NeverScrollableScrollPhysics()
                    : const ClampingScrollPhysics(parent: PageScrollPhysics()),
                itemCount: _feedItems.length,
                onPageChanged: _onPageChanged,
                itemBuilder: (context, index) {
                  final item = _feedItems[index];
                  final isCurrent = index == _currentIndex;

                  return _buildFeedPageItem(item, isCurrent);
                },
              ),
            ),

            // 1b. Hiệu ứng xoay tròn khi danh sách đang nạp trên nền đen
            if (_feedItems.isEmpty)
              Positioned.fill(
                child: Center(
                  child: (_feedLoadError == null || _isInitialFeedLoading)
                      ? const SizedBox(
                          width: 30,
                          height: 30,
                          child: CircularProgressIndicator(
                            color: Color(0xFFFF6A00),
                            strokeWidth: 2.6,
                          ),
                        )
                      : FilledButton.icon(
                          onPressed: () {
                            _switchFeedTab(_currentFeedTab, forceReload: true);
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFFF6A00),
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Thử lại'),
                        ),
                ),
              ),

            // 2. Double Tap Heart Animation
            if (_showHeartAnim)
              Positioned(
                left: _heartAnimPos.dx - 45,
                top: _heartAnimPos.dy - 45,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.6, end: 1.3),
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.elasticOut,
                  builder: (_, scale, child) =>
                      Transform.scale(scale: scale, child: child),
                  child: const Icon(
                    Icons.favorite_rounded,
                    color: Color(0xFFFF2B54),
                    size: 90,
                    shadows: [Shadow(color: Colors.black54, blurRadius: 16)],
                  ),
                ),
              ),

            // 3. Play / Pause Center Icon Animation
            if (_showPlayPauseAnim)
              Center(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _isManuallyPaused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    color: Colors.white,
                    size: 48,
                  ),
                ),
              ),

            // 4. Thanh điều hướng trên cùng (Top Bar chuẩn Frame 3 / Frame 8)
            _buildTopBar(),

            // 4b. Pill hiển thị trạng thái 2.0x (giữ cạnh để tua nhanh / vuốt xuống để khóa)
            if ((_isTemp2xActive ||
                    (_is2xLocked && (_playbackSpeed - 2.0).abs() < 0.01)) &&
                !_isTranslatingCurrent)
              Positioned(
                top: MediaQuery.of(context).padding.top + 54,
                left: 20,
                right: 20,
                child: Center(child: _build2xSpeedPill()),
              ),

            // 5. Banner tiến trình Dịch AI / Lồng tiếng trực tiếp
            if (_isTranslatingCurrent)
              Positioned(
                top: MediaQuery.of(context).padding.top + 52,
                left: 20,
                right: 20,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: const Color(0xFFFF6A00),
                        width: 0.8,
                      ),
                      boxShadow: const [
                        BoxShadow(color: Colors.black54, blurRadius: 10),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation(
                              Color(0xFFFF6A00),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _translationStatus,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${(_translationProgress * 100).toInt()}%',
                          style: const TextStyle(
                            color: Color(0xFFFF6A00),
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // 5b. Phụ đề Live Translate tạm thời trên Feed
            if (_liveTranslator != null && !_isCleanMode)
              Positioned(
                left: 14,
                right: 76,
                bottom: MediaQuery.of(context).padding.bottom + 148,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: LiveTranslateCaptionBanner(
                    translator: _liveTranslator!,
                    onTap: _openLiveTranslateSheet,
                  ),
                ),
              ),

            // 6. Thanh tua tiến trình dạng Scrubber (Hongguo Style)
            if (!_isCleanMode)
              Positioned(
                left: 0,
                right: 0,
                bottom: MediaQuery.of(context).padding.bottom + 4,
                child: ValueListenableBuilder<int>(
                  valueListenable: _playbackRevision,
                  builder: (_, _, _) => _buildProgressScrubber(),
                ),
              ),

            // 7. Cử chỉ vuốt mép trái sang phải để Back (khi xem trọn bộ hoặc clean mode)
            if ((_isDramaEpisodeMode || _isCleanMode) &&
                !_isLandscapeFullscreen)
              Positioned(
                left: 0,
                top: 0,
                bottom: 60,
                width: 36,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: (_) {
                    _edgeSwipeDistance = 0.0;
                  },
                  onHorizontalDragUpdate: (details) {
                    _edgeSwipeDistance += details.primaryDelta ?? 0.0;
                  },
                  onHorizontalDragEnd: (details) {
                    final velocity = details.primaryVelocity ?? 0.0;
                    if (velocity > 200 || _edgeSwipeDistance > 60) {
                      _handleBackNavigation();
                    }
                    _edgeSwipeDistance = 0.0;
                  },
                ),
              ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _build2xSpeedPill() {
    if (_isTemp2xActive) {
      final lockReady = _temp2xWillLock;
      final hintText = _is2xLocked
          ? (lockReady ? 'Thả tay để tắt 2.0x' : 'Vuốt xuống để tắt khóa 2.0x')
          : (lockReady ? 'Thả tay để khóa 2.0x' : 'Vuốt xuống để khóa 2.0x');
      return IgnorePointer(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: lockReady
                ? const Color(0xCCFF6A00)
                : Colors.black.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: lockReady
                  ? Colors.white.withValues(alpha: 0.7)
                  : const Color(0xFFFF6A00),
              width: 1.0,
            ),
            boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 10)],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                lockReady ? Icons.lock_rounded : Icons.fast_forward_rounded,
                color: Colors.white,
                size: 16,
              ),
              const SizedBox(width: 6),
              Text(
                '2.0x  •  $hintText',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _unlock2xSpeed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xFFFF6A00), width: 1.0),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 10)],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_rounded, color: Color(0xFFFF6A00), size: 14),
            SizedBox(width: 5),
            Text(
              'Đang khóa 2.0x',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(width: 6),
            Icon(Icons.close_rounded, color: Colors.white70, size: 14),
          ],
        ),
      ),
    );
  }

  /// Giao diện cho từng trang video trong PageView
  Widget _buildFeedPageItem(FeedDramaPageItem item, bool isCurrent) {
    final itemMediaKey = _mediaKey(item);
    final pageController = _activeMediaKey == itemMediaKey
        ? _activeController
        : _standbyControllerForMediaKey(itemMediaKey);

    return RepaintBoundary(
      child: Stack(
      fit: StackFit.expand,
      children: [
        // Lớp poster nền + bề mặt Video (không nháy đen, không rebuild cả màn hình khi đổi tỉ lệ)
        _FeedVideoSurface(
          controller: pageController,
          mediaKey: itemMediaKey,
          coverUrl: item.detail.cover,
          showVideo: pageController != null && (!isCurrent || _errorMessage == null),
        ),

        // Vòng xoay nạp video chỉ hiện khi độ trễ vượt quá 400 ms.
        if (isCurrent && _showLoadingIndicator)
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      color: Color(0xFFFF6A00),
                      strokeWidth: 2.2,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Đang kết nối tập ${item.episodeIndex}...',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Báo lỗi nếu phát sinh lỗi luồng
        if (isCurrent && _errorMessage != null)
          Center(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 32),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF1E2024),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.wifi_off_rounded,
                    color: Colors.orangeAccent,
                    size: 40,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _errorMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Thử lại'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF6A00),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    onPressed: () => _activatePage(_currentIndex),
                  ),
                ],
              ),
            ),
          ),

        // Vùng nhận cử chỉ Chạm dừng / Nhấp đúp thả tim / Giữ 2 cạnh để bật 2x (vuốt xuống khóa)
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              if (_isCleanMode) {
                HapticFeedback.lightImpact();
                setState(() => _isCleanMode = false);
              } else {
                _togglePlayPause();
              }
            },
            onDoubleTapDown: (details) =>
                _onDoubleTapAt(details.globalPosition),
            onLongPressStart: _onFeedLongPressStart,
            onLongPressMoveUpdate: _onFeedLongPressMoveUpdate,
            onLongPressEnd: _onFeedLongPressEnd,
            onLongPressCancel: _onFeedLongPressCancel,
          ),
        ),

        // Nút xoay xem toàn màn hình cho video ngang (Nằm trên Positioned.fill để nhận tap nhạy bén)
        if (isCurrent &&
            pageController != null &&
            !_isLandscapeFullscreen &&
            !_isCleanMode)
          ValueListenableBuilder<double?>(
            valueListenable: pageController.videoAspectNotifier,
            builder: (context, notifiedRatio, _) {
              final ratio =
                  notifiedRatio ??
                  (pageController.value.isInitialized
                      ? pageController.value.aspectRatio
                      : (9 / 16));
              if (ratio <= 1.05) {
                return const SizedBox.shrink();
              }
              return Positioned(
                left: 0,
                right: 0,
                top: MediaQuery.of(context).size.height * 0.5 + 130,
                child: Center(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggleLandscapeFullscreen,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.white30, width: 0.8),
                        boxShadow: const [
                          BoxShadow(color: Colors.black45, blurRadius: 8),
                        ],
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.fullscreen_rounded,
                            color: Colors.white,
                            size: 16,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Xem toàn màn hình',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),

        // Nút phục hồi giao diện nổi nhỏ khi đang ở Chế độ ẩn nút (Clean Mode)
        if (isCurrent && _isCleanMode)
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            right: 14,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                HapticFeedback.lightImpact();
                setState(() => _isCleanMode = false);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white24, width: 0.8),
                  boxShadow: const [
                    BoxShadow(color: Colors.black45, blurRadius: 6),
                  ],
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.visibility_rounded,
                      color: Colors.white,
                      size: 14,
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Hiện giao diện',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Phụ đề Vietsub trực tiếp (hỗ trợ kéo vuốt tay điều chỉnh độ cao lên/xuống)
        if (isCurrent &&
            _showSubtitles &&
            _settings != null &&
            _episodeDocuments.containsKey(_getVideoDocKey(item)))
          ValueListenableBuilder<int>(
            valueListenable: _playbackRevision,
            builder: (_, _, _) => SubtitleOverlay(
              document: _episodeDocuments[_getVideoDocKey(item)]!,
              currentPositionMs: _currentPos.inMilliseconds,
              settings: _settings!,
              onDragPosition: (newPos, isLandscape) {
                setState(() {
                  _settings!.setSubtitlePosition(
                    newPos,
                    isLandscape: isLandscape,
                  );
                });
              },
            ),
          ),

        // Lớp Overlay thông tin phim và tác vụ (TikTok / Shorts Layout)
        _buildOverlayUI(item),
      ],
    ),
    );
  }

  /// Top Bar chuẩn 4 mục giống app Hồng Quả gốc: Quan tâm | Mạn kịch | Người thật | Đề xuất
  void _onTopFeedTabTap(String tabKey) {
    final alreadyActive = _currentFeedTab == tabKey;
    if (alreadyActive) {
      HapticFeedback.mediumImpact();
      if (tabKey == _tabComic && _comicSelectionOverride != null) {
        _comicSelectionOverride = null;
        _comicCursor = null;
      } else if (tabKey == _tabReal && _realSelectionOverride != null) {
        _realSelectionOverride = null;
        _realCursor = null;
      }
      final label = _feedTabLabel(tabKey);
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(
                Icons.autorenew_rounded,
                color: Color(0xFFFF6A00),
                size: 16,
              ),
              const SizedBox(width: 8),
              Text(
                'Đang làm mới $label...',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          backgroundColor: const Color(0xFF22242A),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 900),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
    }
    _switchFeedTab(tabKey, forceReload: alreadyActive);
  }

  Widget _buildTopBar() {
    if (_isCleanMode) {
      return const SizedBox.shrink();
    }

    final topPadding = MediaQuery.of(context).padding.top;

    // Top Bar khi xoay ngang toàn màn hình (Landscape Fullscreen Mode)
    if (_isLandscapeFullscreen) {
      final currentEpNum =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex].episodeIndex
          : 1;
      final currentItem =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex]
          : null;
      final dramaTitle = currentItem != null
          ? _displayTitleFor(currentItem.detail)
          : '';

      return Positioned(
        top: 10,
        left: 16,
        right: 16,
        child: Row(
          children: [
            // Nút Back / Thoát toàn màn hình
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleLandscapeFullscreen,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white24, width: 0.8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.fullscreen_exit_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '$dramaTitle - Tập $currentEpNum',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Spacer(),
            // Nút điều chỉnh tốc độ phát
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showFeedSpeedSheet,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white24, width: 0.8),
                ),
                child: Text(
                  _formatPlaybackSpeed(_playbackSpeed),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (_isDramaEpisodeMode) {
      // Top Bar khi đang xem một phim cụ thể (Frame 8 Style)
      final currentEpNum =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex].episodeIndex
          : 1;

      return Positioned(
        top: topPadding + 6,
        left: 12,
        right: 12,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Nút Back + Tiêu đề tập: `< Tập N`
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _handleBackNavigation,
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Tập $currentEpNum',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const Spacer(),

            // Nút Tốc độ phát: `⏱ 1.0x` (Mở bảng chọn tốc độ)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showFeedSpeedSheet,
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white24, width: 0.6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.speed_rounded,
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _formatPlaybackSpeed(_playbackSpeed),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(width: 8),

            // Nút chọn Chất lượng (1080P / 720P / 480P / 360P / Tự động)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showFeedQualitySheet,
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white24, width: 0.6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.high_quality_rounded,
                      color: AppColors.primaryEmerald,
                      size: 15,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _activeVideoInfo?.selectedRendition?.qualityLabel ??
                          (_preferredQuality == 'auto'
                              ? 'AUTO'
                              : '${_preferredQuality}P'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Top Bar khi ở chế độ Lướt Khám Phá (Frame 3 Style)
    return Positioned(
      top: topPadding + 6,
      left: 12,
      right: 12,
      child: Row(
        children: [
          // Nút Back thoát chế độ lướt
          GestureDetector(
            onTap: () => Navigator.pop(context),
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.35),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.arrow_back_ios_new_rounded,
                color: Colors.white,
                size: 18,
              ),
            ),
          ),

          // Thanh Tab trung tâm dạng thanh trượt cuộn ngang (Scrollable Tabs)
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildTopTabItem(
                      label: 'Quan tâm',
                      isSelected: _currentFeedTab == _tabFollow,
                      onTap: () => _onTopFeedTabTap(_tabFollow),
                    ),
                    const SizedBox(width: 14),
                    _buildTopTabItem(
                      label: 'Mạn kịch',
                      isSelected: _currentFeedTab == _tabComic,
                      onTap: () => _onTopFeedTabTap(_tabComic),
                    ),
                    const SizedBox(width: 14),
                    _buildTopTabItem(
                      label: 'Người thật',
                      isSelected: _currentFeedTab == _tabReal,
                      onTap: () => _onTopFeedTabTap(_tabReal),
                    ),
                    const SizedBox(width: 14),
                    _buildTopTabItem(
                      label: 'Đề xuất',
                      isSelected: _currentFeedTab == _tabDiscover,
                      onTap: () => _onTopFeedTabTap(_tabDiscover),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Khoảng cân đối bên phải (bỏ nút tìm kiếm & làm mới kiểu TikTok)
          const SizedBox(width: 34),
        ],
      ),
    );
  }

  Widget _buildTopTabItem({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
    bool showDropdownIcon = false,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.65),
                  fontSize: isSelected ? 16 : 14.5,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  shadows: const [Shadow(color: Colors.black54, blurRadius: 4)],
                ),
              ),
              if (showDropdownIcon) ...[
                const SizedBox(width: 2),
                Icon(
                  Icons.arrow_drop_down_rounded,
                  color: isSelected ? const Color(0xFFFF6A00) : Colors.white60,
                  size: 18,
                ),
              ],
            ],
          ),
          const SizedBox(height: 3),
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: isSelected ? 22 : 0,
            height: 2.5,
            decoration: BoxDecoration(
              color: isSelected ? const Color(0xFFFF6A00) : Colors.transparent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }

  /// Lớp Overlay chứa thông tin phim (Bottom Left) và cột tác vụ (Right Action Column)
  Widget _buildOverlayUI(FeedDramaPageItem item) {
    if (_isLandscapeFullscreen || _isCleanMode) {
      return const SizedBox.shrink();
    }

    final title = _displayTitleFor(item.detail);
    final intro = _displayIntroFor(item.detail);
    final total = math.max(
      1,
      math.max(item.detail.episodes.length, item.detail.totalEpisodes),
    );

    final bottomPadding = MediaQuery.of(context).padding.bottom + 26;

    return Positioned(
      left: 12,
      right: 12,
      bottom: bottomPadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // Cột thông tin phim bên trái
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Tiêu đề phim có dấu mũi tên `>` (nhấn vào mở xem trọn bộ, nhấn giữ để sao chép tiêu đề)
                    GestureDetector(
                      onTap: () => _showEpisodePickerSheet(item.detail),
                      onLongPress: () {
                        HapticFeedback.lightImpact();
                        Clipboard.setData(
                          ClipboardData(text: item.detail.title),
                        );
                        ScaffoldMessenger.of(context).hideCurrentSnackBar();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Row(
                              children: [
                                const Icon(
                                  Icons.copy_rounded,
                                  color: Color(0xFFFF6A00),
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Đã sao chép tiêu đề: ${item.detail.title}',
                                  ),
                                ),
                              ],
                            ),
                            backgroundColor: const Color(0xFF22242A),
                            behavior: SnackBarBehavior.floating,
                            duration: const Duration(seconds: 2),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        );
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                shadows: [
                                  Shadow(color: Colors.black87, blurRadius: 4),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.arrow_forward_ios_rounded,
                            color: Colors.white70,
                            size: 13,
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 6),

                    // Hàng thẻ Tags được Việt hoá (chạm vào để lọc phim theo tag đó ngay)
                    if (item.detail.tags.isNotEmpty)
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: item.detail.tags.take(4).map((tag) {
                          final viLabel = HongguoSimilarEngine.getTagLabel(tag);
                          return GestureDetector(
                            onTap: () => _filterByTag(tag, detail: item.detail),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.38),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.16),
                                  width: 0.6,
                                ),
                              ),
                              child: Text(
                                '#$viLabel',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),

                    const SizedBox(height: 6),

                    // Tóm tắt tập và mô tả có nút `Xem thêm` / `Thu gọn` (Frame 3 Style)
                    GestureDetector(
                      onTap: () => setState(
                        () => _isDescriptionExpanded = !_isDescriptionExpanded,
                      ),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'Tập ${item.episodeIndex} | ',
                              style: const TextStyle(
                                color: Color(0xFFFF9E40),
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                            TextSpan(
                              text: intro.isNotEmpty
                                  ? intro
                                  : 'Diễn biến gay cấn trọn bộ...',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                            TextSpan(
                              text: _isDescriptionExpanded
                                  ? '  Thu gọn'
                                  : '...  Xem thêm',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        maxLines: _isDescriptionExpanded ? 8 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          shadows: [
                            Shadow(color: Colors.black87, blurRadius: 4),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 6),

                    // Dòng bản quyền tác giả: `ⓘ Tác giả: Nội dung tạo bởi AI`
                    const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: Colors.white38,
                          size: 11,
                        ),
                        SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            'Tuyên bố: Nội dung hỗ trợ dịch bởi AI',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white38,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 14),

              // Cột nút tác vụ bên phải (3 nút cốt lõi + các nút phụ nếu người dùng bật hiện ra ngoài)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 1. Nút Vietsub Trực Tiếp
                  _buildVietsubButton(item),

                  const SizedBox(height: 14),

                  // 2. Nút Lồng Tiếng AI Trực Tiếp
                  _buildDubbingButton(item),

                  if (_showLiveBtnOutside) ...[
                    const SizedBox(height: 14),
                    _buildOutsideLiveTranslateButton(),
                  ],

                  const SizedBox(height: 14),

                  // 3. Nút Tự động chuyển tập (kèm Dịch & Lồng tiếng trước trong nền)
                  _buildAutoNextEpisodeButton(item),

                  if (_showSaveBtnOutside) ...[
                    const SizedBox(height: 14),
                    ValueListenableBuilder<List<WatchLaterItem>>(
                      valueListenable: WatchLaterRepository.watchLaterNotifier,
                      builder: (_, wlList, _) {
                        final isSaved = wlList.any(
                          (w) => w.seriesId == item.detail.seriesId,
                        );
                        return _buildOutsideActionButton(
                          icon: isSaved
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                          iconColor: isSaved
                              ? const Color(0xFFFFB800)
                              : Colors.white,
                          label: isSaved ? 'Đã lưu' : 'Lưu lại',
                          onTap: () => _toggleWatchLater(item, isSaved),
                        );
                      },
                    ),
                  ],

                  if (_showSimilarBtnOutside) ...[
                    const SizedBox(height: 14),
                    _buildOutsideActionButton(
                      icon: Icons.auto_awesome_motion_rounded,
                      iconColor: const Color(0xFF2DE1FC),
                      label: 'Tương tự',
                      onTap: () => _openSimilarDramasSheet(item),
                    ),
                  ],

                  if (_showHideBtnOutside) ...[
                    const SizedBox(height: 14),
                    _buildOutsideActionButton(
                      icon: Icons.visibility_off_outlined,
                      iconColor: Colors.white,
                      label: 'Ẩn nút',
                      onTap: _enableCleanMode,
                    ),
                  ],
                ],
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Thanh Pill Bar chuẩn ByteDance (Frame 3 vs Frame 8)
          GestureDetector(
            onTap: () => _showEpisodePickerSheet(item.detail),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12, width: 0.6),
              ),
              child: Row(
                children: [
                  Icon(
                    _isDramaEpisodeMode
                        ? Icons.format_list_bulleted_rounded
                        : Icons.play_circle_fill_rounded,
                    color: const Color(0xFFFF6A00),
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _isDramaEpisodeMode
                          ? 'Chọn tập · Trọn bộ $total tập · Miễn phí'
                          : 'Xem trọn bộ · Toàn bộ $total tập',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    _isDramaEpisodeMode
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.arrow_forward_ios_rounded,
                    color: Colors.white70,
                    size: 14,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOutsideActionButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    Color iconColor = Colors.white,
    bool isActive = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isActive
                  ? iconColor.withValues(alpha: 0.2)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isActive ? iconColor : Colors.white24,
                width: isActive ? 1.5 : 0.6,
              ),
              boxShadow: isActive
                  ? [
                      BoxShadow(
                        color: iconColor.withValues(alpha: 0.4),
                        blurRadius: 8,
                      ),
                    ]
                  : null,
            ),
            child: Icon(icon, color: iconColor, size: 24),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              color: isActive ? iconColor : Colors.white,
              fontSize: 10,
              fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOutsideLiveTranslateButton() {
    final translator = _liveTranslator;
    if (translator == null) {
      return _buildOutsideActionButton(
        icon: Icons.spatial_audio_rounded,
        label: 'Dịch Live',
        onTap: () {
          HapticFeedback.lightImpact();
          _openLiveTranslateSheet();
        },
        onLongPress: () {
          HapticFeedback.mediumImpact();
          _toggleLiveTranslate(true);
        },
      );
    }
    return AnimatedBuilder(
      animation: translator,
      builder: (_, _) {
        final isActive = translator.isEnabled;
        return _buildOutsideActionButton(
          icon: Icons.spatial_audio_rounded,
          iconColor: isActive ? const Color(0xFF64B5F6) : Colors.white,
          label: isActive
              ? '+${translator.leadSeconds.toStringAsFixed(1)}s'
              : 'Dịch Live',
          isActive: isActive,
          onTap: () {
            HapticFeedback.lightImpact();
            _openLiveTranslateSheet();
          },
          onLongPress: () {
            HapticFeedback.mediumImpact();
            _toggleLiveTranslate(!isActive);
          },
        );
      },
    );
  }

  /// Thanh tua tiến trình dạng Scrubber với thanh trượt mượt mà (Hongguo Style)
  Widget _buildProgressScrubber() {
    final durMs = _currentDur.inMilliseconds;
    final posMs = _currentPos.inMilliseconds;
    final progress = (durMs > 0) ? (posMs / durMs).clamp(0.0, 1.0) : 0.0;
    final displayProgress = _isScrubbing ? _scrubValue : progress;

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (details) {
            _ttsScheduler?.pause();
            _liveTranslator?.onVideoStateUpdate(
              positionMs: _currentPos.inMilliseconds,
              isPlaying: false,
              isBuffering: _isPlayerBuffering,
              isScrubbing: true,
              playbackSpeed: _playbackSpeed,
            );
            setState(() {
              _isScrubbing = true;
              _scrubValue = (details.localPosition.dx / totalWidth).clamp(
                0.0,
                1.0,
              );
            });
          },
          onHorizontalDragUpdate: (details) {
            setState(() {
              _scrubValue = (details.localPosition.dx / totalWidth).clamp(
                0.0,
                1.0,
              );
            });
          },
          onHorizontalDragEnd: (details) {
            if (_activeController != null && durMs > 0) {
              final targetPos = Duration(
                milliseconds: (_scrubValue * durMs).toInt(),
              );
              final wasPlaying =
                  (_activeController!.value.isPlaying && !_isManuallyPaused) ||
                  _waitingLiveWarmupResume;
              _activeController!.player.seek(targetPos);
              _ttsScheduler?.onSeek(targetPos.inMilliseconds);
              if (_liveTranslator?.isEnabled == true) {
                if (wasPlaying &&
                    (_liveTranslator?.pauseVideoOnWarmup ?? false)) {
                  unawaited(_beginLiveWarmupPauseIfNeeded());
                }
                unawaited(_liveTranslator!.onSeek(targetPos.inMilliseconds));
              }
            }
            setState(() {
              _isScrubbing = false;
            });
          },
          child: Container(
            height: 18,
            alignment: Alignment.center,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                // Track nền màu xám
                Container(
                  height: 2.2,
                  width: totalWidth,
                  color: Colors.white.withValues(alpha: 0.22),
                ),

                // Track đã phát màu Cam ByteDance `#FF6A00`
                Container(
                  height: 2.5,
                  width: totalWidth * displayProgress,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFF6A00),
                    boxShadow: [
                      BoxShadow(color: Color(0x66FF6A00), blurRadius: 4),
                    ],
                  ),
                ),

                // Nút tròn Thumb
                Positioned(
                  left: (totalWidth * displayProgress - 4.5).clamp(
                    0.0,
                    totalWidth - 9,
                  ),
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(color: Colors.black45, blurRadius: 3),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // =========================================================================
  // PHẦN TÍCH HỢP VIETSUB & LỒNG TIẾNG TRỰC TIẾP TRÊN SHORTS FEED
  // =========================================================================

  /// Nút Vietsub trực tiếp: Bật/tắt sub hoặc dịch siêu tốc nếu chưa có
  Widget _buildVietsubButton(FeedDramaPageItem item) {
    final docKey = _getVideoDocKey(item);
    final hasDoc = _episodeDocuments.containsKey(docKey);
    final isSubActive = hasDoc && _showSubtitles;
    final isCurrentTranslating = _isTranslatingCurrent && !_translatingWithTts;

    return GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        if (hasDoc) {
          final nextShowSubtitles = !_showSubtitles;
          setState(() {
            _showSubtitles = nextShowSubtitles;
          });
          if (nextShowSubtitles) {
            final doc = _episodeDocuments[docKey];
            if (doc != null) {
              unawaited(
                _saveFeedEpisodeToHistory(
                  item,
                  doc,
                  positionMs: _currentPos.inMilliseconds,
                  isPrefetch: false,
                ),
              );
            }
          }
        } else {
          _translateCurrentEpisode(enableTts: false);
        }
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        if (_settings != null) {
          showModalBottomSheet(
            context: context,
            backgroundColor: Colors.transparent,
            isScrollControlled: true,
            builder: (ctx) => SubtitleControlSheet(
              settings: _settings!,
              onChanged: () => setState(() {}),
            ),
          );
        }
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isSubActive
                  ? const Color(0x338B5CF6)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isSubActive
                    ? const Color(0xFF8B5CF6)
                    : (isCurrentTranslating
                          ? const Color(0xFFFF6A00)
                          : Colors.white24),
                width: isSubActive ? 1.5 : 0.6,
              ),
              boxShadow: isSubActive
                  ? const [BoxShadow(color: Color(0x668B5CF6), blurRadius: 8)]
                  : null,
            ),
            child: isCurrentTranslating
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      valueColor: AlwaysStoppedAnimation(Color(0xFFFF6A00)),
                    ),
                  )
                : Icon(
                    Icons.subtitles_rounded,
                    color: isSubActive ? const Color(0xFF8B5CF6) : Colors.white,
                    size: 24,
                  ),
          ),
          const SizedBox(height: 4),
          Text(
            isSubActive ? 'Vietsub' : (hasDoc ? 'Tắt Sub' : 'Vietsub'),
            style: TextStyle(
              color: isSubActive ? const Color(0xFF8B5CF6) : Colors.white,
              fontSize: 10,
              fontWeight: isSubActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }

  /// Nút Lồng tiếng AI trực tiếp: Bật/tắt thuyết minh hoặc dịch + tạo giọng AI
  Widget _buildDubbingButton(FeedDramaPageItem item) {
    final docKey = _getVideoDocKey(item);
    final doc = _episodeDocuments[docKey];
    final hasTts =
        doc != null &&
        doc.items.any(
          (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
        );
    final isDubbingActive = _isTtsActive && hasTts;
    final isCurrentTranslating = _isTranslatingCurrent && _translatingWithTts;

    return GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        _toggleTts();
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        _openDualVolumeSheet();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isDubbingActive
                  ? const Color(0x3310B981)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isDubbingActive
                    ? AppColors.primaryEmerald
                    : (isCurrentTranslating
                          ? const Color(0xFFFF6A00)
                          : Colors.white24),
                width: isDubbingActive ? 1.5 : 0.6,
              ),
              boxShadow: isDubbingActive
                  ? const [BoxShadow(color: Color(0x6610B981), blurRadius: 8)]
                  : null,
            ),
            child: isCurrentTranslating
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      valueColor: AlwaysStoppedAnimation(Color(0xFFFF6A00)),
                    ),
                  )
                : Icon(
                    Icons.record_voice_over_rounded,
                    color: isDubbingActive
                        ? AppColors.primaryEmerald
                        : Colors.white,
                    size: 24,
                  ),
          ),
          const SizedBox(height: 4),
          Text(
            isDubbingActive
                ? 'Lồng tiếng'
                : (hasTts ? 'Tắt tiếng' : 'Lồng tiếng'),
            style: TextStyle(
              color: isDubbingActive ? AppColors.primaryEmerald : Colors.white,
              fontSize: 10,
              fontWeight: isDubbingActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }

  LiveStreamTranslator _createLiveTranslator(SettingsRepository settings) {
    final translator = LiveStreamTranslator(settings: settings);
    translator.onFirstOutputArrived = _handleLiveTranslatorFirstOutput;
    return translator;
  }

  void _cancelLiveWarmupPause({bool finishTranslatorWarmup = false}) {
    _liveWarmupTimeoutTimer?.cancel();
    _liveWarmupTimeoutTimer = null;
    _waitingLiveWarmupResume = false;
    if (finishTranslatorWarmup) {
      _liveTranslator?.finishWarmup();
    }
  }

  void _handleLiveTranslatorFirstOutput() {
    if (!mounted) return;
    _liveWarmupTimeoutTimer?.cancel();
    _liveWarmupTimeoutTimer = null;
    if (!_waitingLiveWarmupResume) return;
    _waitingLiveWarmupResume = false;
    _liveTranslator?.finishWarmup();
    if (!_isManuallyPaused &&
        _activeController != null &&
        !_activeController!.value.isPlaying) {
      unawaited(_activeController!.player.play());
    }
    setState(() {});
  }

  Future<bool> _beginLiveWarmupPauseIfNeeded() async {
    final controller = _activeController;
    final translator = _liveTranslator;
    if (!mounted ||
        controller == null ||
        _isManuallyPaused ||
        !controller.value.isPlaying ||
        translator == null ||
        !translator.pauseVideoOnWarmup) {
      return false;
    }
    _waitingLiveWarmupResume = true;
    _liveWarmupTimeoutTimer?.cancel();
    _liveWarmupTimeoutTimer = Timer(
      const Duration(milliseconds: 2800),
      _handleLiveTranslatorFirstOutput,
    );
    await controller.player.pause();
    return true;
  }

  Future<LiveAudioSource?> _resolveLiveAudioSourceForIndex(int index) async {
    if (index < 0 || index >= _feedItems.length) return null;
    final item = _feedItems[index];
    final label = '${item.detail.title} - Tập ${item.episodeIndex}';

    try {
      final cached = await VideoCacheManager.findCachedFile(
        url: '',
        seriesId: item.detail.seriesId,
        episodeIndex: item.episodeIndex,
      );
      if (cached != null &&
          cached.existsSync() &&
          cached.lengthSync() > 1024 * 50) {
        return LiveAudioSource(mediaPath: cached.path, sourceLabel: label);
      }
    } catch (_) {}

    final mediaKey = _mediaKey(item);
    var source = _preloadedSources[mediaKey];
    if (source == null || source.url.isEmpty) {
      try {
        source = await _resolveEpisodeStreamSource(item);
        _preloadedSources[mediaKey] = source;
      } catch (e) {
        debugPrint('[HongguoFeed] Không phân giải được luồng live audio: $e');
        return null;
      }
    }

    // Video Hồng Quả có CENC DRM -> đẩy qua HongguoStreamProxyServer (giải mã sạch trên RAM + dùng chung cache)
    if (source.decryptionKey != null && source.decryptionKey!.isNotEmpty) {
      await HongguoStreamProxyServer.instance.ensureStarted();
      final resolvedVid = source.vid.isNotEmpty ? source.vid : item.vid;
      if (source.videoInfo != null) {
        HongguoStreamProxyServer.instance.registerVideoInfo(
          vid: resolvedVid,
          info: source.videoInfo!,
          seriesId: item.detail.seriesId,
          episodeIndex: item.episodeIndex,
        );
      }
      final proxyUrl = HongguoStreamProxyServer.instance.getStreamUrl(
        vid: resolvedVid,
        seriesId: item.detail.seriesId,
        episodeIndex: item.episodeIndex,
      );
      return LiveAudioSource(mediaPath: proxyUrl, sourceLabel: label);
    }

    return LiveAudioSource(
      mediaPath: source.url,
      headers: source.headers,
      sourceLabel: label,
    );
  }

  Future<void> _syncLiveTranslatorForIndex(
    int index, {
    int startPosMs = 0,
  }) async {
    final translator = _liveTranslator;
    final settings = _settings;
    if (translator == null || !translator.isEnabled || settings == null) {
      return;
    }
    _cancelLiveWarmupPause(finishTranslatorWarmup: false);
    final liveSourceFuture = _resolveLiveAudioSourceForIndex(index);
    await translator.prepareForSourceSwitch();
    final liveSource = await liveSourceFuture;
    if (!mounted ||
        index != _currentIndex ||
        !translator.isEnabled ||
        liveSource == null ||
        !liveSource.isValid) {
      return;
    }
    await translator.updateSource(
      source: liveSource,
      positionMs: startPosMs,
      apiKeys: settings.geminiApiKeys,
      playbackSpeed: _playbackSpeed,
    );
  }

  Future<void> _toggleLiveTranslate(bool enabled) async {
    final settings = _settings ?? await SettingsRepository.getInstance();
    _settings = settings;
    final translator = _liveTranslator ?? _createLiveTranslator(settings);
    _liveTranslator = translator;

    if (!enabled) {
      _cancelLiveWarmupPause(finishTranslatorWarmup: true);
      await translator.stop();
      if (!_isTtsActive) {
        await _activeController?.setVolume(1.0);
      }
      if (mounted) setState(() {});
      return;
    }

    if (settings.geminiApiKeys.isEmpty) {
      await translator.start(
        source: const LiveAudioSource(mediaPath: ''),
        apiKeys: const [],
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Chưa có Gemini API Key. Hãy thêm key trong Cài đặt để bật Nghe Dịch Live.',
            ),
            backgroundColor: Colors.orangeAccent.shade700,
          ),
        );
        setState(() {});
      }
      return;
    }

    final liveSource = await _resolveLiveAudioSourceForIndex(_currentIndex);
    if (liveSource == null || !liveSource.isValid) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Chưa sẵn sàng luồng âm thanh để nghe dịch live.'),
            backgroundColor: Colors.orangeAccent,
          ),
        );
      }
      return;
    }

    if (_isTtsActive) {
      await _stopTtsPlayback();
    }

    final wasPlaying =
        (_activeController?.value.isPlaying ?? false) && !_isManuallyPaused;
    final posMs = _currentPos.inMilliseconds;
    if (wasPlaying) {
      await _beginLiveWarmupPauseIfNeeded();
    }

    await translator.start(
      source: liveSource,
      apiKeys: settings.geminiApiKeys,
      initialPositionMs: posMs,
      playbackSpeed: _playbackSpeed,
      isPlaying: wasPlaying,
    );
    await _activeController?.setVolume(settings.originalVideoVolume);
    if (mounted) setState(() {});
  }

  Future<void> _openLiveTranslateSheet() async {
    final settings = _settings ?? await SettingsRepository.getInstance();
    _settings = settings;
    final translator = _liveTranslator ?? _createLiveTranslator(settings);
    _liveTranslator = translator;
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => LiveTranslateSheet(
        translator: translator,
        settings: settings,
        originalVideoVolume: settings.originalVideoVolume,
        hasGeminiKeys: settings.geminiApiKeys.isNotEmpty,
        onOriginalVideoVolumeChanged: (val) {
          settings.originalVideoVolume = val;
          if (_isTtsActive || translator.isEnabled) {
            _activeController?.setVolume(val);
          }
          if (mounted) setState(() {});
        },
        onToggleEnabled: _toggleLiveTranslate,
        onOpenGeminiSettings: () async {
          await Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// Nút Tự động chuyển tập (Auto Next) & Dịch trước ngầm
  Widget _buildAutoNextEpisodeButton(FeedDramaPageItem item) {
    return HongguoFeedAutoNextButton(
      isActive: _isAutoNextEpisode,
      isPreTranslating: _isPreTranslating,
      onTap: () async {
        HapticFeedback.lightImpact();
        if (!_isDramaEpisodeMode) {
          // Khi đang ở Discover Feed: Chuyển sang xem trọn bộ phim này & bật tự chuyển tập
          setState(() {
            _isAutoNextEpisode = true;
          });
          _settings?.hongguoAutoNextEpisode = true;
          await _switchToDramaEpisodeMode(
            item.detail,
            targetEpisode: item.episodeIndex,
          );
          if (!mounted || !_isDramaEpisodeMode || !_isAutoNextEpisode) return;
          await _activeController?.player.setPlaylistMode(PlaylistMode.none);
          _triggerPreTranslationQueue();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Row(
                  children: [
                    const Icon(
                      Icons.playlist_play_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Đã bật Tự chuyển tập · Đang chuẩn bị trước $_preTranslateCount tập kế tiếp...',
                      ),
                    ),
                  ],
                ),
                backgroundColor: const Color(0xFFFF6A00),
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            );
          }
        } else {
          // Khi đang ở chế độ Xem trọn bộ: Đảo trạng thái Bật / Tắt
          setState(() {
            _isAutoNextEpisode = !_isAutoNextEpisode;
            if (!_isAutoNextEpisode) {
              _isPreTranslating = false;
              _preTranslateToken++;
            }
          });
          _settings?.hongguoAutoNextEpisode = _isAutoNextEpisode;
          if (_isAutoNextEpisode) {
            await _activeController?.player.setPlaylistMode(PlaylistMode.none);
            _triggerPreTranslationQueue();
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Đã bật Tự chuyển tập (${_preTranslateMode == 'sub_and_tts' ? 'Vietsub + Lồng tiếng' : 'Chỉ Vietsub'}, dịch trước $_preTranslateCount tập)',
                  ),
                  backgroundColor: const Color(0xFFFF6A00),
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              );
            }
          } else {
            await _activeController?.player.setPlaylistMode(PlaylistMode.loop);
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: const Text('Đã tắt Tự chuyển tập'),
                  backgroundColor: Colors.black87,
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              );
            }
          }
        }
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        _showAutoNextSettingsSheet();
      },
    );
  }

  /// Bottom Sheet cài đặt Tự động chuyển tập & Dịch trước trong nền
  void _showAutoNextSettingsSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Container(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).padding.bottom + 16,
                top: 16,
                left: 20,
                right: 20,
              ),
              decoration: const BoxDecoration(
                color: Color(0xFF1E2024),
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Icon(
                        Icons.tune_rounded,
                        color: Color(0xFFFF6A00),
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      const Text(
                        'Cài đặt Tự chuyển tập & Dịch trước',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white54,
                          size: 20,
                        ),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const Divider(color: Colors.white12, height: 20),

                  // 1. Switch Tự động chuyển tập
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeThumbColor: const Color(0xFFFF6A00),
                    title: const Text(
                      'Tự động chuyển tập khi xem hết',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: const Text(
                      'Khi video kết thúc, tự động phát tập kế tiếp thay vì lặp lại.',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                    value: _isAutoNextEpisode,
                    onChanged: (val) {
                      setSheetState(() => _isAutoNextEpisode = val);
                      setState(() {
                        _isAutoNextEpisode = val;
                        if (!val) {
                          _isPreTranslating = false;
                          _preTranslateToken++;
                        }
                      });
                      _settings?.hongguoAutoNextEpisode = val;
                      if (val) {
                        _activeController?.player.setPlaylistMode(
                          PlaylistMode.none,
                        );
                        _triggerPreTranslationQueue();
                      } else {
                        _activeController?.player.setPlaylistMode(
                          PlaylistMode.loop,
                        );
                      }
                    },
                  ),

                  const SizedBox(height: 14),

                  // 2. Chế độ xử lý trước
                  const Text(
                    'Chế độ chuẩn bị trước cho các tập kế tiếp',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: RadioGroup<String>(
                      groupValue: _preTranslateMode,
                      onChanged: (val) {
                        if (val == null) return;
                        setSheetState(() => _preTranslateMode = val);
                        setState(() => _preTranslateMode = val);
                        _settings?.hongguoPreTranslateMode = val;
                        if (_isAutoNextEpisode) _triggerPreTranslationQueue();
                      },
                      child: const Column(
                        children: [
                          RadioListTile<String>(
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            activeColor: Color(0xFFFF6A00),
                            title: Text(
                              'Vietsub & Lồng tiếng AI (Khuyên dùng)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              'Tạo cả phụ đề tiếng Việt và giọng đọc AI trước để xem liền mạch.',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 11,
                              ),
                            ),
                            value: 'sub_and_tts',
                          ),
                          Divider(color: Colors.white10, height: 1),
                          RadioListTile<String>(
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            activeColor: Color(0xFFFF6A00),
                            title: Text(
                              'Chỉ tạo Phụ đề Vietsub',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              'Chỉ dịch phụ đề trước, không tạo trước file giọng đọc.',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 11,
                              ),
                            ),
                            value: 'sub_only',
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // 3. Số tập dịch trước
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Số tập dịch trước trong nền',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        '$_preTranslateCount tập',
                        style: const TextStyle(
                          color: Color(0xFFFF6A00),
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [1, 2, 3, 5].map((count) {
                      final isSelected = _preTranslateCount == count;
                      return Expanded(
                        child: GestureDetector(
                          onTap: () {
                            setSheetState(() => _preTranslateCount = count);
                            setState(() => _preTranslateCount = count);
                            _settings?.hongguoPreTranslateCount = count;
                            if (_isAutoNextEpisode) {
                              _triggerPreTranslationQueue();
                            }
                          },
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFFFF6A00)
                                  : Colors.white10,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFFFF6A00)
                                    : Colors.white12,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                '$count tập',
                                style: TextStyle(
                                  color: isSelected
                                      ? Colors.white
                                      : Colors.white70,
                                  fontSize: 12,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '💡 Hệ thống tải luồng 360p siêu nhẹ (1.28MB) và xử lý ngầm, khi hết tập hiện tại thì tập sau đã có sẵn để xem ngay 0ms không phải chờ.',
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),

                  const SizedBox(height: 20),

                  // Nút Xong
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF6A00),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        if (_isAutoNextEpisode) _triggerPreTranslationQueue();
                      },
                      child: const Text(
                        'Xong & Áp dụng',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Tự động chuyển sang tập tiếp theo khi video hiện tại kết thúc
  Future<void> _handleAutoNextEpisode() async {
    if (!_isAutoNextEpisode || _isScrubbing || !mounted) return;

    // Nếu đang ở Discover Feed, chuyển sang chế độ Xem trọn bộ của phim này
    if (!_isDramaEpisodeMode) {
      if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
        final currentItem = _feedItems[_currentIndex];
        HongguoSimilarEngine.instance.recordInterest(
          currentItem.detail.tags,
          2.5,
        );
        await _switchToDramaEpisodeMode(
          currentItem.detail,
          targetEpisode: currentItem.episodeIndex + 1,
        );
        _triggerPreTranslationQueue();
        return;
      }
    }

    if (_currentIndex < _feedItems.length - 1) {
      if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
        final currentItem = _feedItems[_currentIndex];
        HongguoSimilarEngine.instance.recordInterest(
          currentItem.detail.tags,
          2.5,
        );
      }
      final nextIndex = _currentIndex + 1;
      HapticFeedback.mediumImpact();
      _pageController.animateToPage(
        nextIndex,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
      );
      _triggerPreTranslationQueue();
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Đã xem đến tập cuối cùng của bộ phim này!'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  /// Kích hoạt hàng đợi dịch trước các tập tiếp theo trong nền
  Future<void> _triggerPreTranslationQueue() async {
    if (!_effectiveEnablePlayer ||
        !_isAutoNextEpisode ||
        _isPreTranslating ||
        !mounted) {
      return;
    }
    if (_feedItems.isEmpty || _currentIndex < 0) return;

    final runToken = _preTranslateToken;
    final startIdx = _currentIndex + 1;
    final endIdx = math.min(
      _feedItems.length - 1,
      _currentIndex + _preTranslateCount,
    );
    if (startIdx > endIdx) return;

    for (var i = startIdx; i <= endIdx; i++) {
      if (!_isAutoNextEpisode || runToken != _preTranslateToken || !mounted) {
        break;
      }
      if (i >= _feedItems.length) break;

      final targetItem = _feedItems[i];
      final targetKey = _getVideoDocKey(targetItem);

      // 1. Đã có trong RAM
      if (_episodeDocuments.containsKey(targetKey)) {
        final existingDoc = _episodeDocuments[targetKey]!;
        if (_preTranslateMode == 'sub_and_tts') {
          final hasTts = existingDoc.items.any(
            (it) => it.audioFilePath != null && it.audioFilePath!.isNotEmpty,
          );
          if (!hasTts) {
            await _preGenerateTtsForDoc(existingDoc, targetItem);
          }
        }
        continue;
      }

      // 2. Đã có trong Lịch sử
      final loadedFromHistory = await _checkHistoryForDoc(targetItem);
      if (!_isAutoNextEpisode || runToken != _preTranslateToken || !mounted) {
        break;
      }
      if (loadedFromHistory != null) {
        _episodeDocuments[targetKey] = loadedFromHistory;
        if (_preTranslateMode == 'sub_and_tts') {
          final hasTts = loadedFromHistory.items.any(
            (it) => it.audioFilePath != null && it.audioFilePath!.isNotEmpty,
          );
          if (!hasTts) {
            await _preGenerateTtsForDoc(loadedFromHistory, targetItem);
          }
        }
        continue;
      }

      // 3. Chưa có -> Dịch trước tập này
      await _preTranslateSingleEpisode(targetItem, runToken: runToken);
    }
  }

  Future<SubtitleDocument?> _checkHistoryForDoc(FeedDramaPageItem item) async {
    try {
      final historyRepo = await HistoryRepository.getInstance();
      final items = historyRepo.getHistory();
      for (final h in items) {
        if (h.seriesId == item.detail.seriesId &&
            h.episodeIndex == item.episodeIndex) {
          final doc = await historyRepo.loadSubtitleDocument(h);
          if (doc != null && doc.isNotEmpty) {
            final voiceType =
                _settings?.hongguoSelectedTtsVoice ??
                VoicePresets.defaultVoice.voiceType;
            await TtsCacheHelper.linkAudioFiles(doc, voiceType);
            await _calibratePlaybackSpeeds(doc);
            return doc;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _preGenerateTtsForDoc(
    SubtitleDocument doc,
    FeedDramaPageItem item,
  ) async {
    try {
      final settings = _settings ?? await SettingsRepository.getInstance();
      final voiceType = settings.hongguoSelectedTtsVoice;
      final voice = VoicePresets.vietnameseVoices.firstWhere(
        (v) => v.voiceType == voiceType,
        orElse: () => VoicePresets.defaultVoice,
      );
      await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
      final unlinked = doc.items
          .where(
            (i) =>
                (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
                TtsGenerationManager.isPronounceable(i.translatedText),
          )
          .toList();

      if (unlinked.isNotEmpty) {
        await TtsGenerationManager().generateAll(
          document: doc,
          voice: voice,
          threadCount: settings.ttsThreadCount,
        );
        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
      }
      await _calibratePlaybackSpeeds(doc);
    } catch (_) {}
  }

  Future<void> _preTranslateSingleEpisode(
    FeedDramaPageItem targetItem, {
    required int runToken,
  }) async {
    bool shouldContinue() =>
        mounted &&
        _effectiveEnablePlayer &&
        _isAutoNextEpisode &&
        runToken == _preTranslateToken;

    if (!shouldContinue() || _isPreTranslating) return;
    final targetKey = _getVideoDocKey(targetItem);
    if (_episodeDocuments.containsKey(targetKey)) return;

    _isPreTranslating = true;
    if (mounted) setState(() {});

    File? tempMp4;
    File? tempAudio;

    try {
      debugPrint(
        '[HongguoFeed] 🚀 Dịch trước ngầm: ${targetItem.detail.title} - Tập ${targetItem.episodeIndex}',
      );

      var itemToProcess = targetItem;
      if (itemToProcess.vid.isEmpty ||
          itemToProcess.vid == itemToProcess.detail.seriesId) {
        try {
          final fullDetail = await _resolver.getDramaDetail(
            itemToProcess.detail.seriesId,
          );
          if (fullDetail.episodes.isNotEmpty) {
            final epIdx = itemToProcess.episodeIndex.clamp(
              1,
              fullDetail.episodes.length,
            );
            itemToProcess = FeedDramaPageItem(
              detail: fullDetail,
              episodeIndex: epIdx,
              vid: fullDetail.episodes[epIdx - 1].vid,
            );
          }
        } catch (_) {}
      }

      if (!shouldContinue() || itemToProcess.vid.isEmpty) return;

      final videoInfo = await HongguoLocalEngine.resolveVideoInfo(
        itemToProcess.vid,
        preferLowest: true,
      );
      if (!shouldContinue()) return;
      final streamUrl = videoInfo.realMainUrl;
      if (streamUrl.isEmpty) return;

      final tempDir = await getTemporaryDirectory();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      tempMp4 = File(
        '${tempDir.path}/pre_${itemToProcess.detail.seriesId}_${itemToProcess.episodeIndex}_$timestamp.mp4',
      );
      tempAudio = File(
        '${tempDir.path}/pre_audio_${itemToProcess.detail.seriesId}_${itemToProcess.episodeIndex}_$timestamp.m4a',
      );

      if (videoInfo.isDrmProtected) {
        final keyBytes = Uint8List.fromList(
          hex.decode(videoInfo.contentKeyHex),
        );
        final remote = HongguoRemoteVideo(url: streamUrl, contentKey: keyBytes);
        try {
          await remote.streamDecryptedToFile(tempMp4);
        } finally {
          remote.close();
        }
      } else {
        final headers = NetworkHeaderHelper.getHeadersForUrl(streamUrl);
        await MultiThreadDownloader.downloadFile(
          url: streamUrl,
          outputFile: tempMp4,
          headers: headers,
          concurrency: 4,
        );
      }

      if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) return;

      await AudioExtractor.extractAudio(
        videoPath: tempMp4.path,
        outputPath: tempAudio.path,
      );

      final preRealDurationMs =
          await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: tempAudio.path,
            vid: itemToProcess.vid,
            videoInfo: videoInfo,
          );

      try {
        if (tempMp4.existsSync()) await tempMp4.delete();
      } catch (_) {}

      if (!tempAudio.existsSync() || tempAudio.lengthSync() < 1024) return;

      final settings = _settings ?? await SettingsRepository.getInstance();
      final isCapcut = settings.hongguoTranslationMode == 'capcut';
      String engine = 'capcut';
      if (!isCapcut) {
        if (settings.geminiApiKeys.isNotEmpty) {
          engine = settings.selectedGeminiModel.isNotEmpty
              ? settings.selectedGeminiModel
              : 'gemini-3.1-flash-lite';
        } else if (settings.groqApiKeys.isNotEmpty) {
          engine = settings.selectedGroqModel.isNotEmpty
              ? settings.selectedGroqModel
              : 'openai/gpt-oss-120b';
        }
      }

      final pipeline = SubtitlingPipeline(
        apiKeys: settings.geminiApiKeys,
        groqApiKeys: settings.groqApiKeys,
        translationEngine: engine,
        stylePreset: 'Zhihu',
        customPrompt: settings.hongguoCustomPrompt,
        targetLanguage: 'vi-VN',
        geminiThreadCount: settings.geminiThreadCount,
        geminiBatchSize: settings.geminiBatchSize,
        groqThreadCount: settings.groqThreadCount,
        groqBatchSize: settings.groqBatchSize,
      );

      final doc = await pipeline.execute(
        videoPath: tempAudio.path,
        totalDurationMs: preRealDurationMs,
        sourceLanguage: 'zh-CN',
        seriesId: itemToProcess.detail.seriesId,
        episodeIndex: itemToProcess.episodeIndex,
      );

      try {
        if (tempAudio.existsSync()) await tempAudio.delete();
      } catch (_) {}

      if (doc.isEmpty || !shouldContinue()) return;

      String? appliedVoice;
      if (_preTranslateMode == 'sub_and_tts') {
        final voiceType = settings.hongguoSelectedTtsVoice;
        final voice = VoicePresets.vietnameseVoices.firstWhere(
          (v) => v.voiceType == voiceType,
          orElse: () => VoicePresets.defaultVoice,
        );
        appliedVoice = voice.displayName;
        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);

        final unlinked = doc.items
            .where(
              (i) =>
                  (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
                  TtsGenerationManager.isPronounceable(i.translatedText),
            )
            .toList();

        if (unlinked.isNotEmpty) {
          await TtsGenerationManager().generateAll(
            document: doc,
            voice: voice,
            threadCount: settings.ttsThreadCount,
          );
          await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        }
        await _calibratePlaybackSpeeds(doc);
      }

      _episodeDocuments[targetKey] = doc;

      final currentItem =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex]
          : null;
      final isCurrentlyWatching =
          currentItem != null && _getVideoDocKey(currentItem) == targetKey;
      final isSameActiveDrama =
          _isDramaEpisodeMode &&
          currentItem != null &&
          currentItem.detail.seriesId == itemToProcess.detail.seriesId;

      // Chỉ lưu vào Lịch sử nếu đang xem trọn bộ của chính bộ phim đó (với isPrefetch: true)
      // hoặc người dùng đã chuyển sang đúng tập này trong lúc đang dịch ngầm.
      // Ở tab Khám phá (!isDramaEpisodeMode), không lưu các phim kế tiếp chưa từng xem vào Lịch sử.
      if (isCurrentlyWatching || isSameActiveDrama) {
        try {
          await _saveFeedEpisodeToHistory(
            itemToProcess,
            doc,
            durationMs: preRealDurationMs,
            ttsVoice: appliedVoice,
            positionMs: isCurrentlyWatching ? _currentPos.inMilliseconds : null,
            isPrefetch: !isCurrentlyWatching,
          );
        } catch (_) {}
      }

      debugPrint(
        '[HongguoFeed] ✅ Đã dịch trước ngầm thành công tập ${itemToProcess.episodeIndex}!',
      );
    } catch (e) {
      debugPrint(
        '[HongguoFeed] Lỗi dịch trước tập ${targetItem.episodeIndex}: $e',
      );
    } finally {
      try {
        if (tempMp4 != null && tempMp4.existsSync()) await tempMp4.delete();
        if (tempAudio != null && tempAudio.existsSync()) {
          await tempAudio.delete();
        }
      } catch (_) {}
      if (runToken == _preTranslateToken) {
        _isPreTranslating = false;
        if (mounted) setState(() {});
      }
    }
  }

  Future<void> _saveFeedEpisodeToHistory(
    FeedDramaPageItem item,
    SubtitleDocument doc, {
    int durationMs = 0,
    String? ttsVoice,
    int? positionMs,
    bool isPrefetch = false,
  }) async {
    final seriesId = item.detail.seriesId.trim();
    if (seriesId.isEmpty || item.episodeIndex <= 0 || doc.isEmpty) return;
    final mediaKey = _mediaKey(item);
    final effectiveDurationMs = durationMs > 0
        ? durationMs
        : (_preloadedSources[mediaKey]?.videoInfo?.durationMs ??
              (_currentIndex >= 0 &&
                      _currentIndex < _feedItems.length &&
                      _mediaKey(_feedItems[_currentIndex]) == mediaKey
                  ? _currentDur.inMilliseconds
                  : 0));
    final historyRepo = await HistoryRepository.getInstance();
    await historyRepo.saveHistory(
      videoPath: _preloadedSources[mediaKey]?.url ?? item.vid,
      title: '${item.detail.title} - Tập ${item.episodeIndex}',
      document: doc,
      durationMs: effectiveDurationMs,
      lastPositionMs: (positionMs != null && positionMs > 0)
          ? positionMs
          : null,
      ttsVoice: ttsVoice,
      seriesId: seriesId,
      seriesCover: item.detail.cover,
      episodeIndex: item.episodeIndex,
      totalEpisodes: item.detail.totalEpisodes > 0
          ? item.detail.totalEpisodes
          : item.detail.episodes.length,
      isPrefetch: isPrefetch,
      isOnlineStream: true,
    );
    if (!isPrefetch) {
      _lastMarkedWatchedDocKey = _getVideoDocKey(item);
    }
  }

  Future<void> _persistFeedPlaybackPosition(
    FeedDramaPageItem item, {
    required int positionMs,
    int durationMs = 0,
    bool force = false,
    bool allowCreateForTrackedSeries = false,
  }) async {
    final seriesId = item.detail.seriesId.trim();
    if (seriesId.isEmpty || item.episodeIndex <= 0) return;
    final docKey = _getVideoDocKey(item);
    final now = DateTime.now();
    if (!force &&
        _lastMarkedWatchedDocKey == docKey &&
        (now.difference(_lastHistoryPositionSaveAt) <
                _historyPositionSaveInterval ||
            positionMs == _lastHistorySavedPositionMs)) {
      return;
    }

    _lastHistoryPositionSaveAt = now;
    _lastHistorySavedPositionMs = positionMs;
    _lastMarkedWatchedDocKey = docKey;

    try {
      final historyRepo = await HistoryRepository.getInstance();
      final updated = positionMs > 0
          ? await historyRepo.updateSeriesPlaybackPosition(
              seriesId: seriesId,
              episodeIndex: item.episodeIndex,
              positionMs: positionMs,
              durationMs: durationMs > 0 ? durationMs : null,
              seriesTitle: item.detail.title,
            )
          : await historyRepo.markSeriesEpisodeWatched(
              seriesId: seriesId,
              episodeIndex: item.episodeIndex,
              seriesTitle: item.detail.title,
            );
      _scheduleAutoDeleteWatchedEpisodes(item);

      if (!updated) {
        final memDoc = _episodeDocuments[docKey];
        // Chỉ lưu lịch sử khi tập đã có Vietsub; không lưu tập xem thử chưa sub.
        if (memDoc != null && memDoc.isNotEmpty) {
          await _saveFeedEpisodeToHistory(
            item,
            memDoc,
            durationMs: durationMs,
            positionMs: positionMs,
            isPrefetch: false,
          );
        }
      }
    } catch (e) {
      debugPrint('[HongguoFeed] Lỗi cập nhật tiến độ lịch sử: $e');
    }
  }

  void _flushCurrentFeedPlaybackPosition({bool force = true}) {
    if (_pendingInitialSeekMs != null && _pendingInitialSeekMs! > 0) return;
    if (_currentIndex < 0 || _currentIndex >= _feedItems.length) return;
    final item = _feedItems[_currentIndex];
    final posMs =
        _activeController?.value.position.inMilliseconds ??
        _currentPos.inMilliseconds;
    final durMs =
        _activeController?.value.duration.inMilliseconds ??
        _currentDur.inMilliseconds;
    final docKey = _getVideoDocKey(item);
    HongguoCloudAccountService.instance.scheduleProgressUpload(
      HongguoCloudProgress(
        seriesId: item.detail.seriesId,
        title: item.detail.title,
        cover: item.detail.cover,
        episodeId: item.vid,
        episodeIndex: item.episodeIndex,
        positionMs: posMs,
        durationMs: durMs,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
      episodeCount: math.max(
        item.detail.totalEpisodes,
        item.detail.episodes.length,
      ),
    );
    if (posMs >= 1000 ||
        _lastMarkedWatchedDocKey == docKey ||
        _episodeDocuments.containsKey(docKey) ||
        _isDramaEpisodeMode) {
      unawaited(
        _persistFeedPlaybackPosition(
          item,
          positionMs: posMs,
          durationMs: durMs,
          force: force,
          allowCreateForTrackedSeries: true,
        ),
      );
    }
  }

  /// Tự động nạp phụ đề từ Lịch sử nếu tập này đã từng được dịch trước đó
  Future<void> _checkHistoryForEpisode(int index) async {
    if (index < 0 || index >= _feedItems.length) return;
    final item = _feedItems[index];
    final epIdx = item.episodeIndex;
    final seriesId = item.detail.seriesId;
    final docKey = _getVideoDocKey(item);
    final mediaKey = _mediaKey(item);

    if (_episodeDocuments.containsKey(docKey)) {
      final doc = _episodeDocuments[docKey]!;
      final hasTts = doc.items.any(
        (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
      );
      if (_isCurrentMedia(index, mediaKey)) {
        if (_isTtsActive && hasTts) {
          _ttsScheduler?.setDocument(doc);
          _activeController?.setVolume(_settings?.originalVideoVolume ?? 0.25);
          _ttsScheduler?.warmUp(_currentPos.inMilliseconds);
        } else {
          _ttsScheduler?.stop();
          _ttsScheduler?.setDocument(null);
          _activeController?.setVolume(1.0);
        }
        if (mounted) setState(() {});
      }
      return;
    }

    try {
      final historyRepo = await HistoryRepository.getInstance();
      final items = historyRepo.getHistory();
      HistoryItem? matchItem;
      for (final h in items) {
        if (h.seriesId == seriesId && h.episodeIndex == epIdx) {
          matchItem = h;
          break;
        }
      }

      if (matchItem != null) {
        final doc = await historyRepo.loadSubtitleDocument(matchItem);
        if (doc != null && doc.isNotEmpty && mounted) {
          _episodeDocuments[docKey] = doc;
          final voiceType =
              _settings?.hongguoSelectedTtsVoice ??
              VoicePresets.defaultVoice.voiceType;
          await TtsCacheHelper.linkAudioFiles(doc, voiceType);
          await _calibratePlaybackSpeeds(doc);

          if (_isCurrentMedia(index, mediaKey)) {
            final hasTts = doc.items.any(
              (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
            );
            if (_isTtsActive && hasTts) {
              _ttsScheduler?.setDocument(doc);
              _activeController?.setVolume(
                _settings?.originalVideoVolume ?? 0.25,
              );
              _ttsScheduler?.warmUp(_currentPos.inMilliseconds);
            } else {
              _ttsScheduler?.stop();
              _ttsScheduler?.setDocument(null);
              _activeController?.setVolume(1.0);
            }
            if (mounted) setState(() {});
          }
        }
      } else {
        // Tập này chưa hề dịch -> Đảm bảo tắt hẳn TTS và volume 100% (không setState thừa)
        if (_isCurrentMedia(index, mediaKey)) {
          _ttsScheduler?.stop();
          _ttsScheduler?.setDocument(null);
          _activeController?.setVolume(1.0);
        }
      }
    } catch (e) {
      debugPrint('[HongguoFeedScreen] _checkHistoryForEpisode lỗi: $e');
    }
  }

  /// Khớp tốc độ nói của từng câu âm thanh TTS vào khoảng thời gian phụ đề
  Future<void> _calibratePlaybackSpeeds(SubtitleDocument doc) async {
    for (final item in doc.items) {
      if (item.audioFilePath != null && item.audioFilePath!.isNotEmpty) {
        final file = File(item.audioFilePath!);
        if (file.existsSync()) {
          if (item.audioDurationMs <= 0) {
            final val = await AudioFileValidator.validate(file);
            if (val.isValid && val.durationMs > 0) {
              item.audioDurationMs = val.durationMs;
            }
          }
          item.playbackSpeed = TtsAudioScheduler.calculatePlaybackSpeed(
            audioDurationMs: item.audioDurationMs,
            subtitleDurationMs: item.endMs - item.startMs,
          );
        }
      }
    }
  }

  Future<void> _openDualVolumeSheet() async {
    final settings = _settings ?? await SettingsRepository.getInstance();
    _settings = settings;
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => DualVolumeSheet(
        originalVolume: settings.originalVideoVolume,
        aiVolume: settings.ttsVolume,
        voicePitch: settings.ttsVoicePitch,
        voiceWarmth: settings.ttsVoiceWarmth,
        voiceBrightness: settings.ttsVoiceBrightness,
        onOriginalVolumeChanged: (val) {
          settings.originalVideoVolume = val;
          if (_isTtsActive) {
            _activeController?.setVolume(val);
          }
          setState(() {});
        },
        onAiVolumeChanged: (val) {
          settings.ttsVolume = val;
          _ttsScheduler?.setVolume(val);
          setState(() {});
        },
        onVoiceToneChanged:
            ({required pitch, required warmth, required brightness}) {
              settings.ttsVoicePitch = pitch;
              settings.ttsVoiceWarmth = warmth;
              settings.ttsVoiceBrightness = brightness;
              unawaited(
                _ttsScheduler?.setVoiceTone(
                  pitch: pitch,
                  warmth: warmth,
                  brightness: brightness,
                ),
              );
            },
      ),
    );
  }

  /// Bắt đầu phát âm thanh lồng tiếng AI đồng bộ với video
  Future<void> _startTtsPlayback(SubtitleDocument doc) async {
    if (_liveTranslator?.isEnabled == true) {
      _cancelLiveWarmupPause(finishTranslatorWarmup: true);
      await _liveTranslator!.stop();
    }
    final pitch = _settings?.ttsVoicePitch ?? 1.0;
    final warmth = _settings?.ttsVoiceWarmth ?? 0.0;
    final brightness = _settings?.ttsVoiceBrightness ?? 0.0;
    _ttsScheduler ??= TtsAudioScheduler.withTone(
      doc,
      pitch: pitch,
      warmth: warmth,
      brightness: brightness,
    );
    _ttsScheduler!.setDocument(doc);
    await _ttsScheduler!.setVoiceTone(
      pitch: pitch,
      warmth: warmth,
      brightness: brightness,
    );
    await _ttsScheduler!.setVolume(_settings?.ttsVolume ?? 1.0);
    await _ttsScheduler!.setEnabled(true);
    _isTtsActive = true;
    // Tự động giảm âm lượng video gốc khi có giọng đọc tiếng Việt
    await _activeController?.setVolume(_settings?.originalVideoVolume ?? 0.25);
    await _ttsScheduler!.warmUp(_currentPos.inMilliseconds);
    if (mounted) setState(() {});
  }

  /// Dừng phát âm thanh lồng tiếng AI và phục hồi âm lượng video gốc
  Future<void> _stopTtsPlayback() async {
    if (_ttsScheduler != null) {
      await _ttsScheduler!.stop();
      await _ttsScheduler!.setEnabled(false);
    }
    _isTtsActive = false;
    if (!(_liveTranslator?.isEnabled ?? false)) {
      await _activeController?.setVolume(1.0);
    }
    if (mounted) setState(() {});
  }

  /// Chuyển đổi trạng thái Lồng tiếng AI
  Future<void> _toggleTts() async {
    if (_currentIndex < 0 || _currentIndex >= _feedItems.length) return;
    final currentItem = _feedItems[_currentIndex];
    final docKey = _getVideoDocKey(currentItem);
    final doc = _episodeDocuments[docKey];
    final hasTts =
        doc != null &&
        doc.items.any(
          (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
        );

    if (_isTtsActive && hasTts) {
      await _stopTtsPlayback();
    } else {
      if (doc != null) {
        await _ensureTtsAndPlay(doc, currentItem);
      } else {
        await _translateCurrentEpisode(enableTts: true);
      }
    }
  }

  /// Đảm bảo tất cả câu đã được tạo giọng đọc AI trước khi phát
  Future<void> _ensureTtsAndPlay(
    SubtitleDocument doc,
    FeedDramaPageItem item,
  ) async {
    final settings = _settings ?? await SettingsRepository.getInstance();
    final voiceType = settings.hongguoSelectedTtsVoice;
    final voice = VoicePresets.vietnameseVoices.firstWhere(
      (v) => v.voiceType == voiceType,
      orElse: () => VoicePresets.defaultVoice,
    );

    await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
    final unlinked = doc.items
        .where(
          (i) =>
              (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
              TtsGenerationManager.isPronounceable(i.translatedText),
        )
        .toList();

    if (unlinked.isNotEmpty) {
      setState(() {
        _isTranslatingCurrent = true;
        _translatingWithTts = true;
        _translationProgress = 0.85;
        _translationStatus = 'Đang lồng tiếng AI (${voice.displayName})...';
      });
      try {
        await TtsGenerationManager().generateAll(
          document: doc,
          voice: voice,
          threadCount: settings.ttsThreadCount,
        );
        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        await _calibratePlaybackSpeeds(doc);
      } finally {
        if (mounted) {
          setState(() {
            _isTranslatingCurrent = false;
            _translatingWithTts = false;
          });
        }
      }
    } else {
      await _calibratePlaybackSpeeds(doc);
    }

    final docKey = _getVideoDocKey(item);
    if (_currentIndex >= 0 &&
        _currentIndex < _feedItems.length &&
        _getVideoDocKey(_feedItems[_currentIndex]) == docKey) {
      await _startTtsPlayback(doc);
      _showSubtitles = true;
      unawaited(
        _saveFeedEpisodeToHistory(
          item,
          doc,
          ttsVoice: voice.displayName,
          positionMs: _currentPos.inMilliseconds,
          isPrefetch: false,
        ),
      );
      if (mounted) setState(() {});
    }
  }

  /// Thực thi toàn bộ quy trình Vietsub / Lồng tiếng siêu tốc cho tập hiện tại:
  /// - Sử dụng luồng 360p siêu nhẹ (1.28MB) tải trong 0.09s
  /// - Bóc tách audio 300KB và xóa ngay lập tức file video MP4 (tồn tại < 0.1s)
  /// - Chạy CapCut STT -> Gemini/Groq/CapCut dịch song ngữ
  /// - Tạo TTS nếu người dùng chọn Lồng tiếng
  /// - Lưu vào Lịch sử với tag `isOnlineStream: true` (chỉ lưu khi người dùng bấm dịch)
  Future<void> _translateCurrentEpisode({
    required bool enableTts,
    bool forceEnableSubtitles = false,
  }) async {
    if (_currentIndex < 0 || _currentIndex >= _feedItems.length) return;
    final item = _feedItems[_currentIndex];
    final epIdx = item.episodeIndex;
    final seriesId = item.detail.seriesId;
    final docKey = _getVideoDocKey(item);

    // 1. Kiểm tra trong bộ nhớ RAM
    if (_episodeDocuments.containsKey(docKey)) {
      final doc = _episodeDocuments[docKey]!;
      if (enableTts) {
        await _ensureTtsAndPlay(doc, item);
      } else {
        final nextShow = forceEnableSubtitles ? true : !_showSubtitles;
        setState(() {
          _showSubtitles = nextShow;
        });
        if (nextShow) {
          unawaited(
            _saveFeedEpisodeToHistory(
              item,
              doc,
              positionMs: _currentPos.inMilliseconds,
              isPrefetch: false,
            ),
          );
        }
      }
      return;
    }

    // 2. Kiểm tra trong Lịch sử (HistoryRepository)
    try {
      final historyRepo = await HistoryRepository.getInstance();
      final items = historyRepo.getHistory();
      HistoryItem? matchItem;
      for (final h in items) {
        if (h.seriesId == seriesId && h.extractedEpisodeIndex == epIdx) {
          matchItem = h;
          break;
        }
      }

      if (matchItem != null) {
        final loadedDoc = await historyRepo.loadSubtitleDocument(matchItem);
        if (loadedDoc != null && loadedDoc.isNotEmpty) {
          _episodeDocuments[docKey] = loadedDoc;
          final voiceType =
              _settings?.hongguoSelectedTtsVoice ??
              VoicePresets.defaultVoice.voiceType;
          await TtsCacheHelper.linkAudioFiles(loadedDoc, voiceType);
          await _calibratePlaybackSpeeds(loadedDoc);
          if (enableTts) {
            await _ensureTtsAndPlay(loadedDoc, item);
          } else {
            setState(() {
              _showSubtitles = true;
            });
            unawaited(
              _persistFeedPlaybackPosition(
                item,
                positionMs: _currentPos.inMilliseconds,
                durationMs: _currentDur.inMilliseconds,
                force: true,
              ),
            );
          }
          return;
        }
      }
    } catch (e) {
      debugPrint('[HongguoFeed] Lỗi kiểm tra lịch sử: $e');
    }

    // 3. Nếu chưa có phụ đề: Tiến hành tải luồng 360p siêu nhẹ (1.28MB)
    if (_isTranslatingCurrent) return;

    setState(() {
      _isTranslatingCurrent = true;
      _translatingWithTts = enableTts;
      _translationProgress = 0.05;
      _translationStatus = _resolverEngine == 'hf'
          ? 'Đang chuẩn bị file MP4 từ HF...'
          : 'Đang phân giải luồng 360p...';
    });

    File? tempMp4;
    File? tempAudio;
    bool deleteTempMp4AfterExtract = true;
    HongguoVideoInfo? videoInfo;

    try {
      final tempDir = await getTemporaryDirectory();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      tempAudio = File(
        '${tempDir.path}/feed_audio_${seriesId}_${epIdx}_$timestamp.m4a',
      );

      if (_resolverEngine == 'hf') {
        deleteTempMp4AfterExtract = false;
        final cached = await VideoCacheManager.findCachedFile(
          url: '',
          seriesId: seriesId,
          episodeIndex: epIdx,
        );
        if (cached != null &&
            cached.existsSync() &&
            cached.lengthSync() > 1024 * 50) {
          tempMp4 = cached;
        } else {
          final downloadedPath = await _resolver.downloadFromHfToCache(
            seriesId: seriesId,
            vid: item.vid,
            episodeIndex: epIdx,
            onProgress: (p, msg) {
              if (!mounted) return;
              setState(() {
                _translationProgress = (0.05 + p * 0.20).clamp(0.05, 0.25);
                _translationStatus = msg;
              });
            },
          );
          tempMp4 = File(downloadedPath);
        }
      } else {
        // Bước A: Lấy URL luồng 360p theo đúng chế độ Local / HF+Local
        videoInfo = await _resolveVideoInfoByEngine(
          item.vid,
          preferLowest: true,
        );
        final streamUrl = videoInfo.realMainUrl;
        if (streamUrl.isEmpty) {
          throw StateError('Không thể lấy URL luồng 360p');
        }

        if (!mounted) return;
        setState(() {
          _translationProgress = 0.10;
          _translationStatus = 'Đang tải nhanh 1.28MB...';
        });

        // Bước B: Tải 1.28MB vào file tạm
        tempMp4 = File(
          '${tempDir.path}/feed_360p_${seriesId}_${epIdx}_$timestamp.mp4',
        );

        if (videoInfo.isDrmProtected) {
          final keyBytes = Uint8List.fromList(
            hex.decode(videoInfo.contentKeyHex),
          );
          final remote = HongguoRemoteVideo(url: streamUrl, contentKey: keyBytes);
          try {
            await remote.streamDecryptedToFile(
              tempMp4,
              onProgress: (p) {
                if (!mounted) return;
                setState(() {
                  _translationProgress = (0.10 + p * 0.15).clamp(0.10, 0.25);
                  _translationStatus =
                      'Đang tải & giải mã stream: ${(p * 100).toInt()}%';
                });
              },
            );
          } finally {
            remote.close();
          }
        } else {
          final headers = NetworkHeaderHelper.getHeadersForUrl(streamUrl);
          await MultiThreadDownloader.downloadFile(
            url: streamUrl,
            outputFile: tempMp4,
            headers: headers,
            concurrency: 4,
            progressCallback: (p, msg) {
              if (!mounted) return;
              setState(() {
                _translationProgress = (0.10 + p * 0.15).clamp(0.10, 0.25);
                _translationStatus = 'Đang tải luồng: ${(p * 100).toInt()}%';
              });
            },
          );
        }
      }

      if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) {
        throw StateError('Tải tệp video tạm không thành công');
      }

      if (!mounted) return;
      setState(() {
        _translationProgress = 0.28;
        _translationStatus = 'Đang trích xuất audio ~0.1s...';
      });

      // Bước C: Bóc tách audio
      await AudioExtractor.extractAudio(
        videoPath: tempMp4.path,
        outputPath: tempAudio.path,
      );

      // Chỉ xóa file MP4 tạm (giữ nguyên file cache offline nếu tải từ HF)
      try {
        if (deleteTempMp4AfterExtract && tempMp4.existsSync()) {
          await tempMp4.delete();
          tempMp4 = null;
        }
      } catch (_) {}

      final audioPath =
          (tempAudio.existsSync() && tempAudio.lengthSync() > 1024)
          ? tempAudio.path
          : '';
      if (audioPath.isEmpty) {
        throw StateError('Bóc tách âm thanh thất bại');
      }

      if (!mounted) return;
      setState(() {
        _translationProgress = 0.32;
        _translationStatus = 'CapCut đang nhận diện giọng nói...';
      });

      // Bước D: Chạy SubtitlingPipeline
      final settings = _settings ?? await SettingsRepository.getInstance();
      final isCapcut = settings.hongguoTranslationMode == 'capcut';
      String engine = 'capcut';
      if (!isCapcut) {
        if (settings.geminiApiKeys.isNotEmpty) {
          engine = settings.selectedGeminiModel.isNotEmpty
              ? settings.selectedGeminiModel
              : 'gemini-3.1-flash-lite';
        } else if (settings.groqApiKeys.isNotEmpty) {
          engine = settings.selectedGroqModel.isNotEmpty
              ? settings.selectedGroqModel
              : 'openai/gpt-oss-120b';
        } else {
          engine = 'capcut';
        }
      }

      final pipeline = SubtitlingPipeline(
        apiKeys: settings.geminiApiKeys,
        groqApiKeys: settings.groqApiKeys,
        translationEngine: engine,
        stylePreset: 'Zhihu',
        customPrompt: settings.hongguoCustomPrompt,
        targetLanguage: 'vi-VN',
        geminiThreadCount: settings.geminiThreadCount,
        geminiBatchSize: settings.geminiBatchSize,
        groqThreadCount: settings.groqThreadCount,
        groqBatchSize: settings.groqBatchSize,
      );

      final sub = pipeline.progressStream.listen((prog) {
        if (!mounted) return;
        setState(() {
          _translationProgress = (0.32 + prog.progress * 0.50).clamp(
            0.32,
            0.82,
          );
          _translationStatus = prog.message.isNotEmpty
              ? prog.message
              : 'Đang xử lý phụ đề...';
        });
      });

      final manualRealDurationMs =
          await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: audioPath,
            vid: item.vid,
            videoInfo: videoInfo,
            playerDurationMs: _currentDur.inMilliseconds,
          );

      final doc = await pipeline.execute(
        videoPath: audioPath,
        totalDurationMs: manualRealDurationMs,
        sourceLanguage: 'zh-CN',
        seriesId: seriesId,
        episodeIndex: epIdx,
      );
      await sub.cancel();

      // XÓA FILE AUDIO TẠM SAU KHI DỊCH XONG
      try {
        if (tempAudio.existsSync()) {
          await tempAudio.delete();
          tempAudio = null;
        }
      } catch (_) {}

      if (doc.isEmpty) {
        throw StateError('Không tìm thấy phụ đề');
      }

      // Bước E: Nếu người dùng yêu cầu Lồng tiếng
      String? appliedVoice;
      if (enableTts) {
        final voiceType = settings.hongguoSelectedTtsVoice;
        final voice = VoicePresets.vietnameseVoices.firstWhere(
          (v) => v.voiceType == voiceType,
          orElse: () => VoicePresets.defaultVoice,
        );
        appliedVoice = voice.displayName;

        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        final unlinked = doc.items
            .where(
              (i) =>
                  (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
                  TtsGenerationManager.isPronounceable(i.translatedText),
            )
            .toList();

        if (unlinked.isNotEmpty) {
          if (mounted) {
            setState(() {
              _translationProgress = 0.85;
              _translationStatus =
                  'Đang lồng tiếng AI (${voice.displayName})...';
            });
          }
          await TtsGenerationManager().generateAll(
            document: doc,
            voice: voice,
            threadCount: settings.ttsThreadCount,
          );
          await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        }
        await _calibratePlaybackSpeeds(doc);
      }

      _episodeDocuments[docKey] = doc;

      // Bước F: LƯU LỊCH SỬ XEM (Có cờ isOnlineStream: true)
      // Chỉ khi bấm Vietsub / Lồng tiếng mới lưu vào lịch sử, tag rõ ràng [Lướt Online]
      try {
        final currentItem =
            (_currentIndex >= 0 && _currentIndex < _feedItems.length)
            ? _feedItems[_currentIndex]
            : null;
        final isStillCurrent =
            currentItem != null && _getVideoDocKey(currentItem) == docKey;
        await _saveFeedEpisodeToHistory(
          item,
          doc,
          durationMs: manualRealDurationMs,
          ttsVoice: appliedVoice,
          positionMs: isStillCurrent ? _currentPos.inMilliseconds : null,
          isPrefetch: !isStillCurrent,
        );
      } catch (e) {
        debugPrint('[HongguoFeed] Lỗi lưu lịch sử: $e');
      }

      if (!mounted) return;

      // Chỉ kích hoạt phát nếu người dùng VẪN ĐANG Ở ĐÚNG TẬP NÀY
      if (_currentIndex >= 0 &&
          _currentIndex < _feedItems.length &&
          _getVideoDocKey(_feedItems[_currentIndex]) == docKey) {
        if (enableTts) {
          await _startTtsPlayback(doc);
          _showSubtitles = true;
        } else {
          _showSubtitles = true;
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                enableTts
                    ? 'Đã tạo lồng tiếng & Vietsub tập $epIdx!'
                    : 'Đã tạo Vietsub tập $epIdx!',
              ),
              backgroundColor: AppTheme.primaryEmerald,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('[HongguoFeed] Lỗi dịch tập: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Lỗi tạo phụ đề: $e'),
            backgroundColor: Colors.redAccent,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } finally {
      // Đảm bảo dọn dẹp file tạm nếu có lỗi (không xóa file cache offline HF)
      try {
        if (deleteTempMp4AfterExtract &&
            tempMp4 != null &&
            tempMp4.existsSync()) {
          await tempMp4.delete();
        }
        if (tempAudio != null && tempAudio.existsSync()) {
          await tempAudio.delete();
        }
      } catch (_) {}

      if (mounted) {
        setState(() {
          _isTranslatingCurrent = false;
          _translatingWithTts = false;
        });
      }
    }
  }
}

/// Callback khi chọn tập phim từ Bottom Sheet, kèm theo chi tiết đầy đủ của phim
typedef OnEpisodeSelectedCallback = void Function(
  int episodeIndex,
  HongguoDramaDetail fullDetail,
);
typedef OnTagSelectedCallback = void Function(String tag);

/// Bottom Sheet chọn tập chuẩn ByteDance (Frame 15 Style)
class _ByteDanceEpisodePickerSheet extends StatefulWidget {
  final HongguoDramaDetail detail;
  final int currentEpisode;
  final bool isTranslationEnabled;
  final OnEpisodeSelectedCallback onSelectEpisode;
  final OnTagSelectedCallback? onSelectTag;

  const _ByteDanceEpisodePickerSheet({
    required this.detail,
    required this.currentEpisode,
    this.isTranslationEnabled = true,
    required this.onSelectEpisode,
    this.onSelectTag,
  });

  @override
  State<_ByteDanceEpisodePickerSheet> createState() =>
      _ByteDanceEpisodePickerSheetState();
}

class _ByteDanceEpisodePickerSheetState
    extends State<_ByteDanceEpisodePickerSheet> {
  int _selectedTabIndex = 1; // 0: Giới thiệu (简介), 1: Chọn tập (选集)
  int _selectedRangeIndex =
      0; // Index của dải tập (ví dụ 0 tương ứng 1-30, 1 tương ứng 31-60)
  late HongguoDramaDetail _currentDetail;
  bool _isLoadingDetail = false;
  bool _isCopiedTitle = false;
  Timer? _copyTimer;

  static const int _episodesPerRange = 30;

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  void _copyDramaTitle(String textToCopy) {
    HapticFeedback.lightImpact();
    Clipboard.setData(ClipboardData(text: textToCopy));
    _copyTimer?.cancel();
    setState(() => _isCopiedTitle = true);
    _copyTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _isCopiedTitle = false);
    });
  }

  @override
  void initState() {
    super.initState();
    _currentDetail = widget.detail;
    _selectedRangeIndex = (widget.currentEpisode - 1) ~/ _episodesPerRange;
    _translateSheetMetadata();

    // Tự động tải toàn bộ danh sách tập nếu chi tiết chưa có danh sách tập
    if (_currentDetail.episodes.length <= 1) {
      _loadFullDetail();
    }
  }

  void _translateSheetMetadata() {
    if (!widget.isTranslationEnabled) return;
    final rawTitle = _currentDetail.title.trim();
    if (rawTitle.isNotEmpty &&
        OfflineMlKitTranslator.getCachedTitle(rawTitle) == null) {
      OfflineMlKitTranslator.translateHongguoTitle(rawTitle)
          .then((_) {
            if (mounted) setState(() {});
          })
          .catchError((_) {});
    }
    final rawIntro = _currentDetail.intro.trim();
    if (rawIntro.isNotEmpty &&
        OfflineMlKitTranslator.getCachedIntro(rawIntro) == null) {
      OfflineMlKitTranslator.translateHongguoIntro(rawIntro)
          .then((_) {
            if (mounted) setState(() {});
          })
          .catchError((_) {});
    }
  }

  Future<void> _loadFullDetail() async {
    setState(() => _isLoadingDetail = true);
    try {
      final full = await HongguoResolver().getDramaDetail(
        _currentDetail.seriesId,
      );
      if (mounted && full.episodes.isNotEmpty) {
        setState(() {
          _currentDetail = full;
          _isLoadingDetail = false;
          _selectedRangeIndex =
              (widget.currentEpisode - 1).clamp(0, full.episodes.length - 1) ~/
              _episodesPerRange;
        });
        _translateSheetMetadata();
      } else if (mounted) {
        setState(() => _isLoadingDetail = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingDetail = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = math.max(
      1,
      math.max(_currentDetail.episodes.length, _currentDetail.totalEpisodes),
    );

    final rangeCount = (total / _episodesPerRange).ceil();
    final title = widget.isTranslationEnabled
        ? (OfflineMlKitTranslator.getCachedTitle(_currentDetail.title) ??
              _currentDetail.title)
        : _currentDetail.title;

    return Container(
      height: MediaQuery.of(context).size.height * 0.65,
      decoration: const BoxDecoration(
        color: Color(0xFF16181D),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        boxShadow: [
          BoxShadow(
            color: Colors.black87,
            blurRadius: 16,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: Column(
        children: [
          // Drag handle ở giữa
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 8),
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),

          // Header: Bìa phim + Tiêu đề + Trọn bộ N tập + Nút đóng (Frame 15 Style)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                // Ảnh bìa nhỏ bo góc
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(
                    _currentDetail.cover,
                    width: 46,
                    height: 62,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      width: 46,
                      height: 62,
                      color: const Color(0xFF26282E),
                    ),
                  ),
                ),
                const SizedBox(width: 12),

                // Tiêu đề và tổng số tập (nhấn để sao chép tiêu đề)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _copyDramaTitle(
                          _currentDetail.title.isNotEmpty
                              ? _currentDetail.title
                              : title,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                physics: const BouncingScrollPhysics(),
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 200),
                              child: _isCopiedTitle
                                  ? Container(
                                      key: const ValueKey('copied_badge'),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFF6A00),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.check_rounded,
                                            color: Colors.white,
                                            size: 10,
                                          ),
                                          SizedBox(width: 2),
                                          Text(
                                            'Đã chép',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 9,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  : const Icon(
                                      Icons.copy_rounded,
                                      key: ValueKey('copy_icon'),
                                      color: Colors.white38,
                                      size: 13,
                                    ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _isLoadingDetail
                            ? 'Đang tải danh sách tập...'
                            : 'Trọn bộ $total tập · Miễn phí xem',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),

                // Nút Đóng
                IconButton(
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white70,
                    size: 20,
                  ),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),

          // Tab Bar chọn: `简介 (Giới thiệu)` | `选集 (Chọn tập)`
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                _buildSheetTab('Giới thiệu', 0),
                const SizedBox(width: 24),
                _buildSheetTab('Chọn tập', 1),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),

          // Nội dung theo Tab
          Expanded(
            child: _selectedTabIndex == 0
                ? _buildSynopsisView(total)
                : _buildEpisodeGridView(total, rangeCount),
          ),
        ],
      ),
    );
  }

  Widget _buildSheetTab(String label, int index) {
    final isSelected = _selectedTabIndex == index;
    return GestureDetector(
      onTap: () => setState(() => _selectedTabIndex = index),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : Colors.white54,
                fontSize: 14,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
          Container(
            height: 2.5,
            width: 28,
            decoration: BoxDecoration(
              color: isSelected ? const Color(0xFFFF6A00) : Colors.transparent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }

  /// Tab Giới thiệu phim
  Widget _buildSynopsisView(int total) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.detail.tags.isNotEmpty) ...[
            const Row(
              children: [
                Icon(
                  Icons.label_outline_rounded,
                  color: Color(0xFFFF6A00),
                  size: 14,
                ),
                SizedBox(width: 6),
                Text(
                  'Thể loại (chạm để xem thêm phim cùng chủ đề)',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: widget.detail.tags.map((t) {
                final viLabel = HongguoSimilarEngine.getTagLabel(t);
                return ActionChip(
                  avatar: const Icon(
                    Icons.tag_rounded,
                    size: 13,
                    color: Color(0xFFFF6A00),
                  ),
                  label: Text(
                    viLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  backgroundColor: const Color(0xFF26282E),
                  side: const BorderSide(color: Colors.white12, width: 0.8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  onPressed: () {
                    Navigator.pop(context);
                    widget.onSelectTag?.call(t);
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
          ],
          const Text(
            'Tóm tắt nội dung',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _currentDetail.intro.isNotEmpty
                ? (widget.isTranslationEnabled
                      ? (OfflineMlKitTranslator.getCachedIntro(
                              _currentDetail.intro,
                            ) ??
                            _currentDetail.intro)
                      : _currentDetail.intro)
                : 'Hiện chưa có phần giới thiệu chi tiết cho bộ phim này.',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  /// Tab Danh sách tập dạng Lưới 6 cột với dải phân trang (Frame 15 Style)
  Widget _buildEpisodeGridView(int total, int rangeCount) {
    if (_isLoadingDetail && total <= 1) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                color: Color(0xFFFF6A00),
                strokeWidth: 2.2,
              ),
            ),
            SizedBox(height: 12),
            Text(
              'Đang kết nối danh sách tập...',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      );
    }

    // Tính toán dải tập hiện tại
    final startEp = _selectedRangeIndex * _episodesPerRange + 1;
    final endEp = math.min(startEp + _episodesPerRange - 1, total);
    final countInRange = endEp - startEp + 1;

    return Column(
      children: [
        // Thanh chọn dải tập nằm ngang: `1-30` | `31-60` | `61-90`...
        if (rangeCount > 1)
          Container(
            height: 42,
            margin: const EdgeInsets.symmetric(vertical: 6),
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: rangeCount,
              itemBuilder: (ctx, i) {
                final rStart = i * _episodesPerRange + 1;
                final rEnd = math.min(rStart + _episodesPerRange - 1, total);
                final isSelected = i == _selectedRangeIndex;

                return GestureDetector(
                  onTap: () => setState(() => _selectedRangeIndex = i),
                  child: Container(
                    margin: const EdgeInsets.only(right: 12),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0x33FF6A00)
                          : const Color(0xFF22242A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isSelected
                            ? const Color(0xFFFF6A00)
                            : Colors.transparent,
                        width: 1,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '$rStart-$rEnd',
                      style: TextStyle(
                        color: isSelected
                            ? const Color(0xFFFF6A00)
                            : Colors.white70,
                        fontSize: 12,
                        fontWeight: isSelected
                            ? FontWeight.bold
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

        // Lưới 6 cột các ô tập phim (Frame 15 Style)
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 6,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.0,
            ),
            itemCount: countInRange,
            itemBuilder: (ctx, idx) {
              final epNum = startEp + idx;
              final isPlaying = epNum == widget.currentEpisode;

              return InkWell(
                onTap: () async {
                  var detailToUse = _currentDetail;
                  if (detailToUse.episodes.length <= 1) {
                    try {
                      final fetched = await HongguoResolver().getDramaDetail(
                        detailToUse.seriesId,
                      );
                      if (fetched.episodes.isNotEmpty) {
                        detailToUse = fetched;
                      }
                    } catch (_) {}
                  }
                  widget.onSelectEpisode(epNum, detailToUse);
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  decoration: BoxDecoration(
                    color: isPlaying
                        ? const Color(0x26FF6A00)
                        : const Color(0xFF22242A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isPlaying
                          ? const Color(0xFFFF6A00)
                          : const Color(0xFF2C2F36),
                      width: isPlaying ? 1.2 : 0.8,
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // Số tập
                      Text(
                        '$epNum',
                        style: TextStyle(
                          color: isPlaying
                              ? const Color(0xFFFF6A00)
                              : Colors.white,
                          fontWeight: isPlaying
                              ? FontWeight.bold
                              : FontWeight.w500,
                          fontSize: 14,
                        ),
                      ),

                      // Icon sóng nhạc 'ıll' ở góc trên bên phải khi đang phát (Frame 15 Style)
                      if (isPlaying)
                        const Positioned(
                          top: 4,
                          right: 4,
                          child: _EqualizerIcon(),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Icon sóng nhạc Equalizer 'ıll' biểu thị tập đang phát (Frame 15 Style)
class _EqualizerIcon extends StatelessWidget {
  const _EqualizerIcon();

  @override
  Widget build(BuildContext context) {
    return const Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        _EqualizerBar(height: 6),
        SizedBox(width: 1.5),
        _EqualizerBar(height: 10),
        SizedBox(width: 1.5),
        _EqualizerBar(height: 7),
      ],
    );
  }
}

class _EqualizerBar extends StatelessWidget {
  final double height;
  const _EqualizerBar({required this.height});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 2,
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFFFF6A00),
        borderRadius: BorderRadius.circular(1),
      ),
    );
  }
}

/// Hiển thị ảnh bìa phim làm lớp lót tức thì theo kiểu TikTok khi chưa có frame đầu
/// và chỉ cập nhật cục bộ bề mặt `Video` khi có tỉ lệ khung hình thực, tránh nháy đen & rebuild trang.
class _FeedVideoSurface extends StatelessWidget {
  final AppPlayerController? controller;
  final String mediaKey;
  final String coverUrl;
  final bool showVideo;

  const _FeedVideoSurface({
    required this.controller,
    required this.mediaKey,
    required this.coverUrl,
    required this.showVideo,
  });

  Widget _buildCoverBackdrop({required bool visible}) {
    if (coverUrl.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    return Positioned.fill(
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        child: Image.network(
          coverUrl,
          fit: BoxFit.cover,
          cacheWidth: 540,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeCtrl = controller;
    if (!showVideo || activeCtrl == null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Colors.black),
          _buildCoverBackdrop(visible: true),
        ],
      );
    }

    return ValueListenableBuilder<double?>(
      valueListenable: activeCtrl.videoAspectNotifier,
      builder: (context, notifiedRatio, child) {
        final hasReadyAspect = notifiedRatio != null && notifiedRatio > 0;
        final videoAspect = hasReadyAspect ? notifiedRatio : (9 / 16);

        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            _buildCoverBackdrop(visible: !hasReadyAspect),
            Center(
              child: AspectRatio(
                aspectRatio: videoAspect,
                child: child!,
              ),
            ),
          ],
        );
      },
      child: Video(
        key: ValueKey('feed_player_${activeCtrl.hashCode}_$mediaKey'),
        controller: activeCtrl.videoController,
        controls: NoVideoControls,
        fill: Colors.transparent,
      ),
    );
  }
}

class _FeedStandbyEntry {
  final AppPlayerController controller;
  String? mediaKey;
  bool ready = false;
  int requestId = 0;
  Future<void> switchTail = Future<void>.value();

  _FeedStandbyEntry(this.controller);
}

/// Nút "Tự đổi tập" ở cột tác vụ bên phải màn hình Lướt Hồng Quả.
/// Chỉ hiển thị trạng thái sáng/cam & chấm dịch trước khi `isActive == true`.
class HongguoFeedAutoNextButton extends StatelessWidget {
  final bool isActive;
  final bool isPreTranslating;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const HongguoFeedAutoNextButton({
    super.key,
    required this.isActive,
    required this.isPreTranslating,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final activeOrange = const Color(0xFFFF6A00);
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isActive
                  ? const Color(0x33FF6A00)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isActive ? activeOrange : Colors.white24,
                width: isActive ? 1.5 : 0.6,
              ),
              boxShadow: isActive
                  ? const [BoxShadow(color: Color(0x66FF6A00), blurRadius: 8)]
                  : null,
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  isActive
                      ? Icons.playlist_play_rounded
                      : Icons.skip_next_rounded,
                  color: isActive ? activeOrange : Colors.white,
                  size: 24,
                ),
                if (isActive && isPreTranslating)
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: activeOrange,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Tự đổi tập',
            style: TextStyle(
              color: isActive ? activeOrange : Colors.white,
              fontSize: 10,
              fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }
}
