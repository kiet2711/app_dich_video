import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:convert/convert.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../data/repository/settings_repository.dart';
import '../audio_extractor.dart';
import '../hongguo_cenc_decryptor.dart';
import '../video_cache_manager.dart';
import 'hongguo_cloud_account_service.dart';
import 'hongguo_codec_capabilities.dart';
import 'hongguo_device_service.dart';
import 'hongguo_playback_routes.dart';
import 'hongguo_remote_video.dart';
import 'hongguo_sixgod_signer.dart';
import 'hongguo_v5_constants.dart';
import 'hongguo_v5_signer.dart';

/// Danh sách tập và metadata gốc lấy từ API `/reading/bookapi/directory/all_items/v/`.
class HongguoSeriesDirectory {
  final String seriesId;
  final String title;
  final String cover;
  final String intro;
  final List<String> tags;
  final int totalEpisodes;
  final List<({int index, String vid, String title})> episodes;

  const HongguoSeriesDirectory({
    required this.seriesId,
    this.title = '',
    this.cover = '',
    this.intro = '',
    this.tags = const <String>[],
    this.totalEpisodes = 0,
    this.episodes = const <({int index, String vid, String title})>[],
  });
}

/// Thông tin nguồn phát video đã giải mã từ Hongguo Local Engine.
class HongguoVideoInfo {
  final String vid;
  final String realMainUrl;
  final String realBackupUrl;
  final String contentKeyHex;
  final String spadeA;
  final int durationMs;
  final String preferredQuality;
  final HongguoStreamLadder? ladder;
  final HongguoRendition? selectedRendition;
  final List<String> candidateUrls;

  bool get isDrmProtected => contentKeyHex.isNotEmpty;
  int get duration => durationMs > 0 ? durationMs ~/ 1000 : 0;
  String get quality => selectedRendition?.qualityLabel ?? 'HD';

  const HongguoVideoInfo({
    required this.vid,
    required this.realMainUrl,
    required this.realBackupUrl,
    required this.contentKeyHex,
    this.spadeA = '',
    this.durationMs = 0,
    this.preferredQuality = '1080',
    this.ladder,
    this.selectedRendition,
    List<String>? candidateUrls,
  }) : candidateUrls = candidateUrls ??
            const <String>[];

  /// Danh sách URL ứng viên đã sắp xếp theo tình trạng đường truyền (`HongguoPlaybackRoutes`).
  List<String> get orderedUrls {
    final base = candidateUrls.isNotEmpty
        ? candidateUrls
        : <String>[
            if (realMainUrl.isNotEmpty) realMainUrl,
            if (realBackupUrl.isNotEmpty && realBackupUrl != realMainUrl)
              realBackupUrl,
          ];
    return HongguoPlaybackRoutes.instance.orderUrls(base);
  }

  /// Chọn bản hạ cấp tiếp theo (HEVC -> H.264 hoặc 1080p -> 720p -> 480p).
  HongguoVideoInfo? downgradeWith(
    HongguoRendition nextRendition, {
    required String preferredQuality,
  }) {
    final ordered = HongguoPlaybackRoutes.instance.orderUrls(
      nextRendition.candidateUrls,
    );
    if (ordered.isEmpty) return null;
    return HongguoVideoInfo(
      vid: vid,
      realMainUrl: ordered.first,
      realBackupUrl: ordered.length > 1 ? ordered[1] : ordered.first,
      contentKeyHex: nextRendition.contentKeyHex,
      spadeA: nextRendition.spadeA,
      durationMs: durationMs,
      preferredQuality: preferredQuality,
      ladder: ladder,
      selectedRendition: nextRendition,
      candidateUrls: ordered,
    );
  }
}

/// Engine phân giải và giải mã video Hongguo thuần Dart (Mobile v5 + fallback v3 + StreamLadder + CENC Streaming).
class HongguoLocalEngine {
  HongguoLocalEngine._();

  static final Dio _defaultDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 15),
      validateStatus: (status) => status != null && status < 500,
    ),
  );

  static Dio? _overrideDio;

  @visibleForTesting
  static void setDioForTesting(Dio? dio) {
    _overrideDio = dio;
  }

  static Dio get _dio => _overrideDio ?? _defaultDio;

  static const String v5PreloadPath =
      '/novel/player/multi_video_model/preload/v1';
  static const String v5VideoTabPath =
      '/reading/bookapi/video_tab/multi_video_model/v1/';
  static const String v5PlayerPath = '/novel/player/multi_video_model/player/v1';
  static const String v3PlayerPath = '/novel/player/multi_video_model/v1/';
  static const String directoryAllItemsPath =
      '/reading/bookapi/directory/all_items/v/';
  static const String videoModelUrlTemplate =
      'https://api5-normal-sinfonlineb.fqnovel.com/novel/player/multi_video_model/v1/'
      '?iid=3076883975280827&device_id=3076883975276731&ac=wifi&channel=update_64&aid=8662'
      '&app_name=novelread&version_code=71332&version_name=7.1.3.32'
      '&player_so_load=1&is_android_pad_screen=0';

  static const List<String> _apiHosts = <String>[
    'api5-normal-hl.fqnovel.com',
    'reading.snssdk.com',
    'is.snssdk.com',
    'api5-normal-sinfonlinea.fqnovel.com',
    'api5-normal-sinfonlineb.fqnovel.com',
    'api5-normal-sinfonlinec.fqnovel.com',
    'api5-normal-lf.fqnovel.com',
    'api5-normal-lq.fqnovel.com',
    'api3-normal-lf.fqnovel.com',
  ];

  static const List<String> _v5Hosts = <String>[
    'reading.snssdk.com',
    'api5-normal-sinfonlinea.fqnovel.com',
    'api5-normal-hl.fqnovel.com',
    'api5-normal-sinfonlineb.fqnovel.com',
  ];

  // Bộ nhớ tạm thời lượng thực tế (ms) theo `vid` (tối đa 128 mục gần nhất).
  static final Map<String, int> _durationCacheMs = <String, int>{};

  static void rememberDurationMs(String vid, int durationMs) {
    if (vid.isEmpty || durationMs <= 0) return;
    _durationCacheMs.remove(vid);
    _durationCacheMs[vid] = durationMs;
    while (_durationCacheMs.length > 128) {
      _durationCacheMs.remove(_durationCacheMs.keys.first);
    }
  }

  static int getCachedDurationMs(String vid) => _durationCacheMs[vid] ?? 0;

  /// Chuẩn hoá giá trị thời lượng từ API ByteDance sang milliseconds.
  ///
  /// API thường trả về đơn vị giây (`60` - `600`) hoặc đôi khi là milliseconds (`>= 10000`).
  static int normalizeDurationMs(dynamic rawDuration) {
    if (rawDuration == null) return 0;
    double? numVal;
    if (rawDuration is num) {
      numVal = rawDuration.toDouble();
    } else {
      numVal = double.tryParse(rawDuration.toString().trim());
    }
    if (numVal == null || numVal <= 0 || numVal.isNaN || numVal.isInfinite) {
      return 0;
    }
    if (numVal < 10000) {
      return (numVal * 1000).round();
    }
    return numVal.round();
  }

  /// Xác định thời lượng thực tế tốt nhất (ms) theo thứ tự độ tin cậy:
  /// 1. Native `AudioExtractor.probeDuration` (trên file cục bộ)
  /// 2. `HongguoCencDecryptor.probeMp4FileMetadata` (đọc hộp `moov`/`mdhd`/`stts`)
  /// 3. `HongguoStreamProxyServer.instance.getSessionDurationMs(vid)` (qua Stream Proxy)
  /// 4. `videoInfo.durationMs` / cache `getCachedDurationMs(vid)` / `apiDurationRaw`
  /// 5. `playerDurationMs` -> Fallback `120000` nếu mọi probe đều trả 0.
  static Future<int> resolveEffectiveDurationMs({
    String? localFilePath,
    String? vid,
    HongguoVideoInfo? videoInfo,
    dynamic apiDurationRaw,
    int? playerDurationMs,
    int proxySessionDurationMs = 0,
    Future<int> Function(String path)? probeAudioFn,
  }) async {
    if (localFilePath != null &&
        localFilePath.isNotEmpty &&
        !localFilePath.startsWith('http://') &&
        !localFilePath.startsWith('https://')) {
      final f = File(localFilePath);
      if (await f.exists()) {
        try {
          final probed = probeAudioFn != null
              ? await probeAudioFn(localFilePath)
              : await AudioExtractor.probeDuration(localFilePath);
          if (probed > 0) {
            if (vid != null && vid.isNotEmpty) rememberDurationMs(vid, probed);
            return probed;
          }
        } catch (_) {}
        final meta = await HongguoCencDecryptor.probeMp4FileMetadata(f);
        if (meta != null && meta.durationMs > 0) {
          if (vid != null && vid.isNotEmpty) {
            rememberDurationMs(vid, meta.durationMs);
          }
          return meta.durationMs;
        }
      }
    }

    if (proxySessionDurationMs > 0) {
      if (vid != null && vid.isNotEmpty) {
        rememberDurationMs(vid, proxySessionDurationMs);
      }
      return proxySessionDurationMs;
    }
    if (videoInfo != null && videoInfo.durationMs > 0) {
      return videoInfo.durationMs;
    }
    if (vid != null && vid.isNotEmpty) {
      final cached = getCachedDurationMs(vid);
      if (cached > 0) return cached;
    }
    final normalizedApi = normalizeDurationMs(apiDurationRaw);
    if (normalizedApi > 0) {
      if (vid != null && vid.isNotEmpty) {
        rememberDurationMs(vid, normalizedApi);
      }
      return normalizedApi;
    }
    if (playerDurationMs != null && playerDurationMs > 0) {
      return playerDurationMs;
    }
    return 120000;
  }

  /// Phân giải `videoId` sang đầy đủ `HongguoStreamLadder` + lựa chọn tối ưu theo thiết bị & chất lượng.
  static Future<HongguoVideoInfo> resolveVideoInfo(
    String videoId, {
    bool preferLowest = false,
    String? preferredQuality,
    bool forceH264 = false,
    Set<String> excludedRenditionKeys = const <String>{},
  }) async {
    final cleanVideoId = videoId.trim();
    if (cleanVideoId.isEmpty) {
      throw ArgumentError('video_id không được rỗng');
    }

    final quality = preferLowest
        ? '360'
        : (preferredQuality ?? await _readPreferredQuality());
    final hardwareSupport = await HongguoCodecCapabilities.instance
        .getHardwareSupport();
    final effectiveSupport = forceH264
        ? HongguoCodecSupport(
            avcSupported: hardwareSupport.avcSupported,
            hevcSupported: false,
          )
        : hardwareSupport;

    final videoModel = await _fetchVideoModelWithFallbacks(cleanVideoId);
    final durationMs = normalizeDurationMs(
      videoModel['video_duration'] ?? videoModel['duration'],
    );
    if (durationMs > 0) {
      rememberDurationMs(cleanVideoId, durationMs);
    }

    // 1. Parse video_list từ videoModel trước (hành vi ưu tiên của hongguoTV).
    final fallbackInfo = _extractFallbackApiInfo(videoModel);
    final renditions = <HongguoRendition>[
      ..._parseVideoListRenditions(
        cleanVideoId,
        videoModel['video_list'],
        keySeedB64: fallbackInfo.keySeedB64,
      ),
    ];

    // 2. Nếu chưa có luồng hợp lệ hoặc thiết bị/người dùng cần H.264 mà ladder chưa có H.264 -> gọi fallback_api.
    final hasH264 = renditions.any((r) => !r.isBytevc1);
    final needH264 = forceH264 || !effectiveSupport.hevcSupported;
    if ((renditions.isEmpty || (needH264 && !hasH264)) &&
        fallbackInfo.url.isNotEmpty) {
      final extra = await _fetchFallbackApiRenditions(
        cleanVideoId,
        fallbackInfo.url,
        fallbackKeySeedB64: fallbackInfo.keySeedB64,
        forceH264: needH264,
      );
      renditions.addAll(extra);
    }

    if (renditions.isEmpty) {
      throw StateError('Không tìm thấy luồng video khả dụng cho $cleanVideoId');
    }

    return _selectVideoInfoFromRenditions(
      cleanVideoId,
      renditions,
      durationMs: durationMs,
      preferredQuality: quality,
      support: effectiveSupport,
      excludedRenditionKeys: excludedRenditionKeys,
    );
  }

  /// Chuyển JSON phản hồi từ HF `GET /api/play_info` thành [HongguoVideoInfo] kèm ladder đầy đủ.
  static Future<HongguoVideoInfo> buildVideoInfoFromPlayInfoMap(
    String videoId,
    Map<String, dynamic> payload, {
    String? preferredQuality,
    bool preferLowest = false,
    bool forceH264 = false,
    Set<String> excludedRenditionKeys = const <String>{},
  }) async {
    final cleanVideoId = videoId.trim();
    if (cleanVideoId.isEmpty) {
      throw ArgumentError('video_id không được rỗng');
    }

    final quality = preferLowest
        ? '360'
        : (preferredQuality ?? await _readPreferredQuality());
    final hardwareSupport = await HongguoCodecCapabilities.instance
        .getHardwareSupport();
    final effectiveSupport = forceH264
        ? HongguoCodecSupport(
            avcSupported: hardwareSupport.avcSupported,
            hevcSupported: false,
          )
        : hardwareSupport;

    final durationMs = normalizeDurationMs(payload['duration']);
    if (durationMs > 0) {
      rememberDurationMs(cleanVideoId, durationMs);
    }

    final rawVariants = payload['variants'];
    final grouped = <String, _GroupedVariantBuilder>{};
    if (rawVariants is List) {
      for (final raw in rawVariants) {
        if (raw is! Map) continue;
        final mainUrl = (raw['real_main_url'] ?? '').toString().trim();
        final backupUrl = (raw['backup_url'] ?? '').toString().trim();
        if (mainUrl.isEmpty && backupUrl.isEmpty) continue;
        final contentKey = (raw['content_key'] ?? '').toString().trim();
        final codec = (raw['codec'] ?? 'h264').toString().trim();
        final def =
            (raw['definition'] ?? raw['quality'] ?? 'HD').toString().trim();
        final groupKey = '$def|$codec|$contentKey';
        final entry = grouped.putIfAbsent(
          groupKey,
          () => _GroupedVariantBuilder(
            definition: def,
            codec: codec,
            contentKeyHex: contentKey,
            spadeA: (raw['spade_a'] ?? '').toString().trim(),
            width: _parseIntField(raw['width']),
            height: _parseIntField(raw['height']),
            bitrate: _parseIntField(raw['bitrate']),
            fps: _parseIntField(raw['fps']),
            sizeBytes: _parseIntField(raw['size_bytes']),
          ),
        );
        if (mainUrl.isNotEmpty) entry.addUrl(mainUrl);
        if (backupUrl.isNotEmpty) entry.addUrl(backupUrl);
      }
    }

    final renditions = <HongguoRendition>[
      for (final g in grouped.values)
        if (g.urls.isNotEmpty)
          HongguoRendition(
            vid: cleanVideoId,
            definition: g.definition,
            codec: g.codec,
            mainUrl: g.urls.first,
            backupUrl: g.urls.length > 1 ? g.urls[1] : '',
            spadeA: g.spadeA,
            contentKeyHex: g.contentKeyHex,
            width: g.width,
            height: g.height,
            bitrate: g.bitrate,
            fps: g.fps,
            sizeBytes: g.sizeBytes,
            isDrmProtected: g.contentKeyHex.isNotEmpty,
          ),
    ];

    if (renditions.isEmpty) {
      final topMain = (payload['real_main_url'] ?? '').toString().trim();
      final topBackup = (payload['real_backup_url'] ?? '').toString().trim();
      final topKey = (payload['content_key'] ?? '').toString().trim();
      if (topMain.isNotEmpty) {
        renditions.add(
          HongguoRendition(
            vid: cleanVideoId,
            definition: (payload['quality'] ?? '1080p').toString().trim(),
            codec: (payload['codec'] ?? 'h264').toString().trim(),
            mainUrl: topMain,
            backupUrl: topBackup,
            contentKeyHex: topKey,
            isDrmProtected: topKey.isNotEmpty,
          ),
        );
      }
    }

    if (renditions.isEmpty) {
      throw StateError('HF play_info không có luồng hợp lệ cho $cleanVideoId');
    }

    return _selectVideoInfoFromRenditions(
      cleanVideoId,
      renditions,
      durationMs: durationMs,
      preferredQuality: quality,
      support: effectiveSupport,
      excludedRenditionKeys: excludedRenditionKeys,
    );
  }

  static HongguoVideoInfo _selectVideoInfoFromRenditions(
    String cleanVideoId,
    List<HongguoRendition> renditions, {
    required int durationMs,
    required String preferredQuality,
    required HongguoCodecSupport support,
    Set<String> excludedRenditionKeys = const <String>{},
  }) {
    final ladder = HongguoStreamLadder(
      renditions: renditions,
      durationMs: durationMs,
    );
    final selected = ladder.selectBest(
      preferredQuality: preferredQuality,
      hardwareSupport: support,
      lessons: HongguoCodecCapabilities.instance.lessons,
      excludedKeys: excludedRenditionKeys,
    );
    if (selected == null || selected.candidateUrls.isEmpty) {
      throw StateError('Không chọn được rendition phù hợp cho $cleanVideoId');
    }

    final orderedUrls = HongguoPlaybackRoutes.instance.orderUrls(
      selected.candidateUrls,
    );
    return HongguoVideoInfo(
      vid: cleanVideoId,
      realMainUrl: orderedUrls.first,
      realBackupUrl: orderedUrls.length > 1 ? orderedUrls[1] : orderedUrls.first,
      contentKeyHex: selected.contentKeyHex,
      spadeA: selected.spadeA,
      durationMs: durationMs,
      preferredQuality: preferredQuality,
      ladder: ladder,
      selectedRendition: selected,
      candidateUrls: orderedUrls,
    );
  }

  /// Tải/giải mã stream hoặc trả về URL phát trực tiếp cho `vid`.
  static Future<String> resolveAndGetPlayableUrl(
    String seriesId,
    String vid, {
    int episodeIndex = 1,
    Function(double)? onProgress,
    String? preferredQuality,
    bool forceH264 = false,
    bool forceRedownload = false,
  }) async {
    if (!forceRedownload) {
      final cached = await VideoCacheManager.findCachedFile(
        url: 'hongguo://$vid',
        seriesId: seriesId,
        episodeIndex: episodeIndex,
      );
      if (cached != null) {
        return cached.path;
      }
    }

    final info = await resolveVideoInfo(
      vid,
      preferredQuality: preferredQuality,
      forceH264: forceH264,
    );

    if (!info.isDrmProtected && onProgress == null && !forceRedownload) {
      return info.realMainUrl;
    }

    return downloadVideoInfoToCache(
      seriesId: seriesId,
      vid: vid,
      info: info,
      episodeIndex: episodeIndex,
      onProgress: onProgress,
    );
  }

  /// Tải & giải mã CDN stream từ [HongguoVideoInfo] (dùng chung cho Local và HF+Local).
  static Future<String> downloadVideoInfoToCache({
    required String seriesId,
    required String vid,
    required HongguoVideoInfo info,
    int episodeIndex = 1,
    Function(double)? onProgress,
  }) async {
    final targetFile = await VideoCacheManager.getCachedVideoFile(
      url: info.realMainUrl,
      seriesId: seriesId,
      episodeIndex: episodeIndex,
    );

    var currentInfo = info;
    final excludedKeys = <String>{};
    Object? lastError;

    for (var downgradeAttempt = 0; downgradeAttempt < 3; downgradeAttempt++) {
      final contentKey = currentInfo.isDrmProtected
          ? Uint8List.fromList(hex.decode(currentInfo.contentKeyHex))
          : null;

      for (final candidateUrl in currentInfo.orderedUrls) {
        final remote = HongguoRemoteVideo(
          url: candidateUrl,
          contentKey: contentKey,
        );
        try {
          final saved = await remote.streamDecryptedToFile(
            targetFile,
            onProgress: onProgress,
          );
          if (remote.durationMs > 0) {
            rememberDurationMs(vid, remote.durationMs);
          }
          if (await HongguoCencDecryptor.isCorruptedMp4File(saved)) {
            try {
              await saved.delete();
            } catch (_) {}
            throw const FormatException('MP4 sau giải mã không hợp lệ');
          }
          HongguoPlaybackRoutes.instance.markHealthy(candidateUrl);
          await VideoCacheManager.pruneCacheIfNeeded();
          return saved.path;
        } catch (e) {
          lastError = e;
          HongguoPlaybackRoutes.instance.markFailed(candidateUrl);
          debugPrint(
            '[HongguoLocalEngine] Route lỗi ($candidateUrl): $e',
          );
        } finally {
          remote.close();
        }
      }

      final curRendition = currentInfo.selectedRendition;
      if (curRendition == null || currentInfo.ladder == null) break;
      excludedKeys.add(curRendition.uniqueKey);
      final support = await HongguoCodecCapabilities.instance
          .getHardwareSupport();
      final next = currentInfo.ladder!.selectDowngrade(
        curRendition,
        hardwareSupport: support,
        lessons: HongguoCodecCapabilities.instance.lessons,
        excludedKeys: excludedKeys,
      );
      if (next == null) break;
      currentInfo =
          currentInfo.downgradeWith(
            next,
            preferredQuality: currentInfo.preferredQuality,
          ) ??
          currentInfo;
    }

    throw lastError ??
        StateError('Không thể tải/giải mã video Hongguo cho $vid');
  }

  static Future<String> _readPreferredQuality() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final q = prefs.getString('hongguo_preferred_quality') ?? '1080';
      return SettingsRepository.validHongguoQualities.contains(q) ? q : '1080';
    } catch (_) {
      return '1080';
    }
  }

  static ({HongguoDeviceInfo device, String cookieHeader, bool hasAccount})
      _resolvePlaybackContext(HongguoDeviceInfo baseDevice) {
    final creds = HongguoCloudAccountService.instance.state.value.credentials;
    if (creds != null && creds.isValid) {
      final effDid = (creds.deviceId.isNotEmpty && creds.deviceId != '0')
          ? creds.deviceId
          : baseDevice.deviceId;
      final effIid = (creds.installId.isNotEmpty && creds.installId != '0')
          ? creds.installId
          : baseDevice.installId;
      final aligned = (effDid == baseDevice.deviceId &&
              effIid == baseDevice.installId)
          ? baseDevice
          : baseDevice.copyWith(deviceId: effDid, installId: effIid);
      final acctCookie = creds.cookie.trim();
      return (
        device: aligned,
        cookieHeader:
            acctCookie.isNotEmpty ? acctCookie : baseDevice.cookieHeader,
        hasAccount: acctCookie.isNotEmpty,
      );
    }
    return (
      device: baseDevice,
      cookieHeader: baseDevice.cookieHeader,
      hasAccount: false,
    );
  }

  static String _previewResponseData(dynamic raw) {
    if (raw == null) return '<null>';
    final text = raw is String ? raw : jsonEncode(raw);
    if (text.isEmpty) return '<empty>';
    return text.length > 240 ? '${text.substring(0, 240)}...' : text;
  }

  static Future<Map<String, dynamic>> _fetchVideoModelWithFallbacks(
    String videoId,
  ) async {
    var device = await HongguoDeviceService.instance.getOrRegisterDevice();
    final ctx = _resolvePlaybackContext(device);
    debugPrint(
      '[HongguoLocalEngine] resolve vid=$videoId did=${device.deviceId} '
      'iid=${device.installId} hasAccount=${ctx.hasAccount}',
    );

    // 1. Mobile v5 playback (`preload/v1` 7.4.5.32 -> `video_tab` GET -> `player/v1`, không mang Cookie tài khoản).
    final v5Model = await _tryV5Hosts(videoId, device);
    if (v5Model != null) return v5Model;

    // 2. Fallback sang v3 (`/novel/player/multi_video_model/v1/`).
    final v3Model = await _tryV3Hosts(
      videoId,
      ctx.device,
      cookieHeader: ctx.cookieHeader,
    );
    if (v3Model != null) return v3Model;

    // 3. Nếu thiết bị ẩn danh bị từ chối/chưa đăng ký, thử xoay danh tính 1 lần (có cooldown 5 phút).
    final rotated = await HongguoDeviceService.instance.rotateDevice(
      expected: device,
    );
    if (rotated) {
      device = await HongguoDeviceService.instance.getOrRegisterDevice();
      final retryV5 = await _tryV5Hosts(videoId, device);
      if (retryV5 != null) return retryV5;
      final retryCtx = _resolvePlaybackContext(device);
      final retryV3 = await _tryV3Hosts(
        videoId,
        retryCtx.device,
        cookieHeader: retryCtx.cookieHeader,
      );
      if (retryV3 != null) return retryV3;
    }

    throw StateError('Không lấy được video_model cho videoId=$videoId');
  }

  static Future<Map<String, dynamic>?> _tryV5Hosts(
    String videoId,
    HongguoDeviceInfo device,
  ) async {
    // 1a. Endpoint chính theo App 7.4.5.32 (`/novel/player/multi_video_model/preload/v1`).
    final preloadModel = await _postV5Hosts(
      videoId,
      device,
      path: v5PreloadPath,
      hosts: _v5Hosts,
      deviceLevel: 4,
      drScene: 'preload',
      currentApp: true,
    );
    if (preloadModel != null) return preloadModel;

    // 1b. Fallback GET v5 chính thức (`/reading/bookapi/video_tab/multi_video_model/v1/`).
    final videoTabModel = await _tryV5VideoTabHosts(videoId, device);
    if (videoTabModel != null) return videoTabModel;

    // 1c. Fallback v5 `/novel/player/multi_video_model/player/v1` với hồ sơ 7.4.5.32 + playerUaV5 (`tt-ok`).
    return _postV5Hosts(
      videoId,
      device,
      path: v5PlayerPath,
      hosts: _v5Hosts,
      deviceLevel: 4,
      drScene: 'player',
      currentApp: true,
      userAgentOverride: HongguoV5Constants.playerUaV5,
    );
  }

  static Map<String, dynamic>? _acceptVideoModelResponse(
    Response<dynamic> res,
    String videoId,
    String endpoint, {
    required String label,
  }) {
    final extracted = _extractVideoModelFromResponse(res.data, videoId);
    if (extracted != null) {
      HongguoPlaybackRoutes.instance.markHealthy(endpoint, byEndpoint: true);
      return extracted;
    }
    debugPrint(
      '[HongguoLocalEngine] $label ($endpoint) không có video_model: '
      'status=${res.statusCode}, cl=${res.headers.value('content-length')}, '
      'body=${_previewResponseData(res.data)}',
    );
    HongguoPlaybackRoutes.instance.markFailed(
      endpoint,
      cooldown: const Duration(minutes: 2),
      byEndpoint: true,
    );
    return null;
  }

  static Future<Map<String, dynamic>?> _postV5Hosts(
    String videoId,
    HongguoDeviceInfo device, {
    required String path,
    required List<String> hosts,
    required int deviceLevel,
    required String drScene,
    required bool currentApp,
    String? userAgentOverride,
  }) async {
    final payload = <String, dynamic>{
      'biz_param': <String, dynamic>{
        'detail_page_version': 0,
        'device_level': deviceLevel,
        'disable_digg_stat': false,
        'disable_video_relate_book': false,
        'need_all_video_definition': true,
        'need_mp4_align': false,
        'use_os_player': false,
        'use_server_dns': false,
        'video_platform': 1024,
      },
      'mixed_video_id_map': <String, List<String>>{
        '1004': <String>[videoId],
      },
      'dr_scene': drScene,
    };
    final gzBytes = Uint8List.fromList(
      gzip.encode(utf8.encode(jsonEncode(payload))),
    );

    final orderedHosts = HongguoPlaybackRoutes.instance.orderUrls(
      hosts.map((h) => 'https://$h$path').toList(growable: false),
      byEndpoint: true,
    );

    for (final endpoint in orderedHosts) {
      try {
        final signed = HongguoV5Signer.signPlaybackV5(
          baseUrl: endpoint,
          device: device,
          bodyBytes: gzBytes,
          currentApp: currentApp,
          userAgentOverride: userAgentOverride,
        );
        final res = await _dio.post<dynamic>(
          signed.url,
          data: Stream<List<int>>.fromIterable(<List<int>>[gzBytes]),
          options: Options(
            headers: <String, dynamic>{
              ...signed.headers,
              Headers.contentLengthHeader: gzBytes.length,
            },
            responseType: ResponseType.json,
          ),
        );
        final accepted = _acceptVideoModelResponse(
          res,
          videoId,
          endpoint,
          label: 'v5',
        );
        if (accepted != null) return accepted;
      } catch (e) {
        HongguoPlaybackRoutes.instance.markFailed(endpoint, byEndpoint: true);
        debugPrint('[HongguoLocalEngine] v5 ($endpoint) lỗi: $e');
      }
    }
    return null;
  }

  static Future<Map<String, dynamic>?> _tryV5VideoTabHosts(
    String videoId,
    HongguoDeviceInfo device,
  ) async {
    final orderedHosts = HongguoPlaybackRoutes.instance.orderUrls(
      const <String>[
        'api5-normal-sinfonlinea.fqnovel.com',
        'reading.snssdk.com',
        'api5-normal-hl.fqnovel.com',
        'api5-normal-sinfonlineb.fqnovel.com',
      ].map((h) => 'https://$h$v5VideoTabPath').toList(growable: false),
      byEndpoint: true,
    );

    for (final endpoint in orderedHosts) {
      try {
        final signed = HongguoV5Signer.signPlaybackV5(
          baseUrl: endpoint,
          device: device,
          bodyBytes: Uint8List(0),
          currentApp: true,
          isGet: true,
          extraQuery: <String, String>{
            'video_id': videoId,
            'video_id_type': '0',
            'device_level': '1',
            'need_all_video_definition': '1',
            'need_mp4_align': '0',
            'use_os_player': '0',
            'video_platform': '1024',
            'source': '0',
            'from_video_id': '',
          },
        );
        final res = await _dio.get<dynamic>(
          signed.url,
          options: Options(
            headers: signed.headers,
            responseType: ResponseType.json,
          ),
        );
        final accepted = _acceptVideoModelResponse(
          res,
          videoId,
          endpoint,
          label: 'v5 video_tab',
        );
        if (accepted != null) return accepted;
      } catch (e) {
        HongguoPlaybackRoutes.instance.markFailed(endpoint, byEndpoint: true);
        debugPrint('[HongguoLocalEngine] v5 video_tab ($endpoint) lỗi: $e');
      }
    }
    return null;
  }

  static Future<Map<String, dynamic>?> _tryV3Hosts(
    String videoId,
    HongguoDeviceInfo device, {
    String? cookieHeader,
  }) async {
    final effectiveCookie = cookieHeader ?? device.cookieHeader;
    final payload = <String, dynamic>{
      'biz_param': const <String, dynamic>{
        'detail_page_version': 0,
        'device_level': 1,
        'disable_digg_stat': false,
        'disable_video_relate_book': false,
        'need_all_video_definition': true,
        'need_mp4_align': false,
        'use_os_player': false,
        'use_server_dns': false,
        'video_platform': 1024,
      },
      'mixed_video_id_map': <String, List<String>>{
        '1004': <String>[videoId],
      },
    };

    final orderedHosts = HongguoPlaybackRoutes.instance.orderUrls(
      _apiHosts.map((h) => 'https://$h$v3PlayerPath').toList(growable: false),
      byEndpoint: true,
    );

    for (final endpoint in orderedHosts) {
      try {
        final baseUri = Uri.parse(endpoint).replace(
          queryParameters: HongguoV5Constants.v3DeviceDefaults,
        );
        final signed = HongguoSixgodSigner.signRequest(
          url: baseUri.toString(),
          body: payload,
          deviceId: device.deviceId,
          installId: device.installId,
          deviceToken: device.deviceToken,
          includeHelios: true,
        );
        final res = await _dio.post<dynamic>(
          signed.signedUrl,
          data: Stream<List<int>>.fromIterable(<List<int>>[signed.bodyBytes]),
          options: Options(
            headers: <String, dynamic>{
              ...signed.headers,
              'Accept-Encoding': 'gzip',
              if (effectiveCookie.isNotEmpty) 'cookie': effectiveCookie,
              Headers.contentLengthHeader: signed.bodyBytes.length,
            },
            responseType: ResponseType.json,
          ),
        );
        final accepted = _acceptVideoModelResponse(
          res,
          videoId,
          endpoint,
          label: 'v3 host',
        );
        if (accepted != null) return accepted;
      } catch (e) {
        HongguoPlaybackRoutes.instance.markFailed(endpoint, byEndpoint: true);
        debugPrint('[HongguoLocalEngine] v3 host ($endpoint) lỗi: $e');
      }
    }
    return null;
  }

  /// Lấy danh sách toàn bộ tập (item_id số) qua API mobile `/reading/bookapi/directory/all_items/v/`.
  static Future<HongguoSeriesDirectory?> fetchSeriesDirectory(
    String seriesId, {
    Dio? dio,
  }) async {
    final cleanId = seriesId.trim();
    if (!RegExp(r'^\d+$').hasMatch(cleanId)) return null;

    final device = await HongguoDeviceService.instance.getOrRegisterDevice();
    final client = dio ?? _dio;
    final hosts = dio != null
        ? const <String>['api5-normal-sinfonlinea.fqnovel.com']
        : const <String>[
            'api5-normal-sinfonlinea.fqnovel.com',
            'api5-normal-hl.fqnovel.com',
            'reading.snssdk.com',
            'is.snssdk.com',
          ];

    for (final host in hosts) {
      try {
        final baseUri = Uri.parse('https://$host$directoryAllItemsPath')
            .replace(
              queryParameters: <String, String>{
                ...HongguoV5Constants.v3DeviceDefaults,
                'book_id': cleanId,
                'version_code': '73932',
                'manifest_version_code': '73932',
                'update_version_code': '73932',
                'pv_player': '73932',
                'version_name': '7.3.9.32',
              },
            );
        final signed = HongguoSixgodSigner.signRequest(
          url: baseUri.toString(),
          body: '',
          deviceId: device.deviceId,
          installId: device.installId,
          deviceToken: device.deviceToken,
          includeHelios: true,
          versionName: '7.3.9.32',
          userAgentOverride: HongguoV5Constants.appUa,
        );
        final res = await client.get<dynamic>(
          signed.signedUrl,
          options: Options(
            headers: <String, dynamic>{
              ...signed.headers,
              'Accept-Encoding': 'gzip',
              if (device.cookieHeader.isNotEmpty) 'cookie': device.cookieHeader,
            },
            responseType: ResponseType.plain,
            receiveTimeout: const Duration(seconds: 12),
            validateStatus: (status) => status != null && status < 500,
          ),
        );
        if (res.statusCode != 200) continue;
        final parsed = parseSeriesDirectoryResponse(cleanId, res.data);
        if (parsed != null && parsed.episodes.isNotEmpty) {
          return parsed;
        }
      } catch (e) {
        debugPrint('[HongguoLocalEngine] directory ($host) lỗi: $e');
      }
    }
    return null;
  }

  /// Parse JSON phản hồi từ `/reading/bookapi/directory/all_items/v/`.
  static HongguoSeriesDirectory? parseSeriesDirectoryResponse(
    String seriesId,
    dynamic raw,
  ) {
    dynamic root = raw;
    if (root is String) {
      final trimmed = root.trim();
      if (!trimmed.startsWith('{')) return null;
      try {
        root = jsonDecode(trimmed);
      } catch (_) {
        return null;
      }
    }
    if (root is! Map || (root['code'] ?? -1) != 0) return null;
    final data = root['data'];
    if (data is! Map) return null;

    final episodes = <({int index, String vid, String title})>[];
    final seen = <String>{};
    final rawItems = data['item_data_list'];
    if (rawItems is List) {
      for (final row in rawItems) {
        if (row is! Map) continue;
        final itemId = (row['item_id'] ?? '').toString().trim();
        if (itemId.isEmpty || !RegExp(r'^\d+$').hasMatch(itemId)) continue;
        if (!seen.add(itemId)) continue;
        final epNum = episodes.length + 1;
        episodes.add((index: epNum, vid: itemId, title: 'Tập $epNum'));
      }
    }
    if (episodes.isEmpty && data['item_list'] is List) {
      for (final rawId in (data['item_list'] as List)) {
        final itemId = rawId?.toString().trim() ?? '';
        if (itemId.isEmpty || !RegExp(r'^\d+$').hasMatch(itemId)) continue;
        if (!seen.add(itemId)) continue;
        final epNum = episodes.length + 1;
        episodes.add((index: epNum, vid: itemId, title: 'Tập $epNum'));
      }
    }
    if (episodes.isEmpty) return null;

    final bookInfo = data['book_info'] is Map
        ? Map<String, dynamic>.from(data['book_info'] as Map)
        : const <String, dynamic>{};
    final title = (bookInfo['original_book_name'] ??
            bookInfo['book_name'] ??
            bookInfo['series_name'] ??
            '')
        .toString()
        .trim();
    final cover = (bookInfo['expand_thumb_url'] ??
            bookInfo['thumb_url'] ??
            bookInfo['audio_thumb_url_hd'] ??
            '')
        .toString()
        .trim();
    final intro = (bookInfo['book_abstract_v2'] ??
            bookInfo['abstract'] ??
            bookInfo['series_intro'] ??
            '')
        .toString()
        .trim();
    final tagsRaw =
        (bookInfo['pure_category_tags'] ?? bookInfo['tags'] ?? '').toString();
    final tags = tagsRaw
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final chapterNum =
        int.tryParse((bookInfo['chapter_number'] ?? '').toString()) ?? 0;

    return HongguoSeriesDirectory(
      seriesId: seriesId,
      title: title,
      cover: cover,
      intro: intro,
      tags: tags,
      totalEpisodes: chapterNum > episodes.length ? chapterNum : episodes.length,
      episodes: episodes,
    );
  }

  static Map<String, dynamic>? _extractVideoModelFromResponse(
    dynamic raw,
    String videoId,
  ) {
    dynamic root = raw;
    if (root is String && root.trim().isNotEmpty) {
      try {
        root = jsonDecode(root);
      } catch (_) {
        return null;
      }
    }
    if (root is! Map) return null;
    final data = root['data'];
    if (data is! Map) return null;

    final entries = data['1004'] is Map
        ? data['1004'] as Map
        : (data['video_model_data'] is Map
            ? data['video_model_data'] as Map
            : data);
    final entry = entries[videoId];
    if (entry is! Map) return null;

    var vm = entry['video_model'];
    if (vm is String && vm.trim().isNotEmpty) {
      try {
        vm = jsonDecode(vm);
      } catch (_) {
        return null;
      }
    }
    if (vm is Map) {
      return Map<String, dynamic>.from(vm);
    }
    return null;
  }

  static ({String url, String keySeedB64}) _extractFallbackApiInfo(
    Map<String, dynamic> videoModel,
  ) {
    dynamic raw = videoModel['fallback_api'];
    if (raw is String && raw.trim().startsWith('{')) {
      try {
        raw = jsonDecode(raw);
      } catch (_) {}
    }
    if (raw is Map) {
      return (
        url: raw['fallback_api']?.toString() ?? '',
        keySeedB64: raw['key_seed']?.toString() ?? '',
      );
    }
    if (raw is String && raw.startsWith('http')) {
      return (url: raw, keySeedB64: '');
    }
    return (url: '', keySeedB64: '');
  }

  static List<HongguoRendition> _parseVideoListRenditions(
    String vid,
    dynamic rawVideoList, {
    String keySeedB64 = '',
  }) {
    final keySeed = keySeedB64.isNotEmpty
        ? HongguoCencDecryptor.b64DecodePadded(keySeedB64)
        : null;
    final entries = <Map<String, dynamic>>[];
    if (rawVideoList is Map) {
      for (final val in rawVideoList.values) {
        if (val is Map) entries.add(Map<String, dynamic>.from(val));
      }
    } else if (rawVideoList is List) {
      for (final val in rawVideoList) {
        if (val is Map) entries.add(Map<String, dynamic>.from(val));
      }
    }

    final renditions = <HongguoRendition>[];
    for (final item in entries) {
      final videoMeta = item['video_meta'] is Map
          ? item['video_meta'] as Map
          : null;
      final codecRaw = (item['codec_type'] ??
              videoMeta?['codec_type'] ??
              item['codec'] ??
              videoMeta?['codec'] ??
              item['video_codec'] ??
              videoMeta?['video_codec'] ??
              item['vtype'] ??
              videoMeta?['vtype'] ??
              'h264')
          .toString()
          .toLowerCase();
      if (codecRaw.contains('bytevc2') ||
          codecRaw.contains('bvc2') ||
          codecRaw.contains('vvc')) {
        continue;
      }

      final encryptInfo = item['encrypt_info'];
      final spadeA = (item['spade_a'] ??
              (encryptInfo is Map ? encryptInfo['spade_a'] : null) ??
              item['play_auth_token'] ??
              '')
          .toString()
          .trim();
      final mainUrl = _decodeStreamUrl(
        item['main_url']?.toString() ?? '',
        spadeA: spadeA,
        keySeed: keySeed,
      );
      if (mainUrl.isEmpty) continue;

      final backupList = item['backup_url_list'];
      final backupListFirst =
          (backupList is List && backupList.isNotEmpty)
              ? backupList.first?.toString() ?? ''
              : '';
      final backupUrl = _decodeStreamUrl(
        item['backup_url_1']?.toString() ??
            item['backup_url']?.toString() ??
            backupListFirst,
        spadeA: spadeA,
        keySeed: keySeed,
      );

      var contentKeyHex = '';
      if (spadeA.isNotEmpty) {
        try {
          contentKeyHex = HongguoCencDecryptor.deriveContentKeyHex(spadeA);
        } catch (e) {
          debugPrint('[HongguoLocalEngine] Bỏ qua stream có spade_a lỗi: $e');
          continue;
        }
      }

      final definition = (item['definition'] ??
              videoMeta?['definition'] ??
              item['quality_desc'] ??
              videoMeta?['quality_desc'] ??
              '')
          .toString()
          .trim();

      renditions.add(
        HongguoRendition(
          vid: vid,
          definition: definition,
          codec: codecRaw,
          mainUrl: mainUrl,
          backupUrl: backupUrl,
          spadeA: spadeA,
          contentKeyHex: contentKeyHex,
          width: _parseIntField(
            item['vwidth'] ??
                item['width'] ??
                videoMeta?['vwidth'] ??
                videoMeta?['width'],
          ),
          height: _parseIntField(
            item['vheight'] ??
                item['height'] ??
                videoMeta?['vheight'] ??
                videoMeta?['height'],
          ),
          bitrate: _parseIntField(
            item['bitrate'] ??
                item['real_bitrate'] ??
                videoMeta?['bitrate'] ??
                videoMeta?['real_bitrate'],
          ),
          fps: _parseIntField(
            item['fps'] ??
                item['float_fps'] ??
                videoMeta?['fps'] ??
                videoMeta?['float_fps'],
          ),
          sizeBytes: _parseIntField(item['size'] ?? videoMeta?['size']),
          isDrmProtected: contentKeyHex.isNotEmpty,
        ),
      );
    }
    return renditions;
  }

  static int _parseIntField(dynamic raw) {
    if (raw == null) return 0;
    if (raw is num) return raw.round();
    return double.tryParse(raw.toString().trim())?.round() ?? 0;
  }

  static Future<List<HongguoRendition>> _fetchFallbackApiRenditions(
    String vid,
    String fallbackUrl, {
    String fallbackKeySeedB64 = '',
    bool forceH264 = false,
  }) async {
    try {
      var target = fallbackUrl.trim();
      if (target.startsWith('/')) {
        target = 'https://is.snssdk.com$target';
      }
      if (forceH264) {
        final uri = Uri.parse(target);
        target = uri
            .replace(
              queryParameters: <String, String>{
                ...uri.queryParameters,
                'codec_type': '0',
                'force_codec': 'h264',
              },
            )
            .toString();
      }

      final res = await _dio.get<dynamic>(
        target,
        options: Options(
          headers: <String, dynamic>{
            'User-Agent': HongguoSixgodSigner.userAgent,
            'Accept-Encoding': 'gzip',
          },
          responseType: ResponseType.json,
        ),
      );
      dynamic body = res.data;
      if (body is String && body.trim().isNotEmpty) {
        body = jsonDecode(body);
      }
      if (body is! Map) return const <HongguoRendition>[];
      final data = body['data'] is Map ? body['data'] as Map : body;
      final effectiveSeed =
          data['key_seed']?.toString() ?? fallbackKeySeedB64;
      final videoList = data['video_list'];
      if (videoList != null) {
        return _parseVideoListRenditions(
          vid,
          videoList,
          keySeedB64: effectiveSeed,
        );
      }
    } catch (e) {
      debugPrint('[HongguoLocalEngine] fallback_api ($vid) lỗi: $e');
    }
    return const <HongguoRendition>[];
  }

  static String _decodeStreamUrl(
    String raw, {
    String spadeA = '',
    Uint8List? keySeed,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }

    // Thử giải mã plaintext base64 trước (multi_video_model hay trả URL base64 thuần).
    try {
      final b64Decoded = utf8.decode(
        HongguoCencDecryptor.b64DecodePadded(trimmed),
        allowMalformed: false,
      );
      if (b64Decoded.startsWith('http://') || b64Decoded.startsWith('https://')) {
        return b64Decoded;
      }
    } catch (_) {}

    // Giải mã URL mã hoá bởi key_seed / spade_a.
    if (keySeed != null && keySeed.isNotEmpty) {
      try {
        final dec = HongguoCencDecryptor.decryptSpadeUrl(trimmed, keySeed);
        if (dec.startsWith('http://') || dec.startsWith('https://')) {
          return dec;
        }
      } catch (_) {}
    }

    if (spadeA.isNotEmpty) {
      try {
        final spadeSeed = HongguoCencDecryptor.b64DecodePadded(spadeA);
        final dec = HongguoCencDecryptor.decryptSpadeUrl(trimmed, spadeSeed);
        if (dec.startsWith('http://') || dec.startsWith('https://')) {
          return dec;
        }
      } catch (_) {}
    }

    return '';
  }

  /// Tạo một rendition tương ứng bản dự phòng nếu player báo lỗi với stream hiện tại.
  static HongguoRendition? pickFallbackRendition(
    HongguoVideoInfo info, {
    required HongguoRendition current,
    required HongguoCodecSupport support,
    Set<String> excludedKeys = const <String>{},
  }) {
    return info.ladder?.selectDowngrade(
      current,
      hardwareSupport: support,
      lessons: HongguoCodecCapabilities.instance.lessons,
      excludedKeys: excludedKeys,
    );
  }
}

class _GroupedVariantBuilder {
  final String definition;
  final String codec;
  final String contentKeyHex;
  final String spadeA;
  final int width;
  final int height;
  final int bitrate;
  final int fps;
  final int sizeBytes;
  final List<String> urls = <String>[];

  _GroupedVariantBuilder({
    required this.definition,
    required this.codec,
    required this.contentKeyHex,
    this.spadeA = '',
    this.width = 0,
    this.height = 0,
    this.bitrate = 0,
    this.fps = 0,
    this.sizeBytes = 0,
  });

  void addUrl(String url) {
    if (url.isNotEmpty && !urls.contains(url)) {
      urls.add(url);
    }
  }
}
