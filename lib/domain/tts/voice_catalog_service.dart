import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/api/capcut_voice_catalog_client.dart';
import '../../data/model/voice_model.dart';
import '../../data/repository/settings_repository.dart';

class VoiceCatalogRefreshResult {
  final bool success;
  final int totalCount;
  final int newlyAddedCount;
  final String? errorMessage;

  const VoiceCatalogRefreshResult({
    required this.success,
    required this.totalCount,
    required this.newlyAddedCount,
    this.errorMessage,
  });
}

/// Quản lý đồng bộ danh sách giọng CapCut: kết hợp cache local và tải động từ API.
class VoiceCatalogService {
  static final VoiceCatalogService instance = VoiceCatalogService();

  static const Duration autoRefreshInterval = Duration(hours: 6);

  final CapCutVoiceCatalogClient _client;
  Future<VoiceCatalogRefreshResult>? _inFlightRefresh;

  VoiceCatalogService({CapCutVoiceCatalogClient? client})
    : _client = client ?? CapCutVoiceCatalogClient();

  /// Khôi phục danh sách giọng đã cache trước đó từ SharedPreferences (nếu có).
  Future<void> loadCachedVoices(SettingsRepository settings) async {
    final raw = settings.cachedCapcutVoicesJson;
    if (raw.trim().isEmpty) return;

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final items = decoded
          .whereType<Map>()
          .map((e) => VoiceItem.fromJson(Map<String, dynamic>.from(e)))
          .where((v) => v.voiceType.isNotEmpty && v.resourceId.isNotEmpty)
          .toList();
      VoicePresets.updateDynamicVoices(items);
    } catch (e) {
      debugPrint('[VoiceCatalog] Lỗi đọc cache giọng: $e');
    }
  }

  /// Đồng bộ giọng mới nhất từ CapCut (có throttle theo chu kỳ 6 giờ trừ khi `force = true`).
  Future<VoiceCatalogRefreshResult> refreshVoices({
    SettingsRepository? settings,
    bool force = false,
  }) async {
    if (_inFlightRefresh != null) {
      return _inFlightRefresh!;
    }

    final future = _executeRefresh(settings: settings, force: force);
    _inFlightRefresh = future;
    try {
      return await future;
    } finally {
      _inFlightRefresh = null;
    }
  }

  Future<VoiceCatalogRefreshResult> _executeRefresh({
    SettingsRepository? settings,
    required bool force,
  }) async {
    final repo = settings ?? await SettingsRepository.getInstance();
    if (!force) {
      final lastMs = repo.cachedCapcutVoicesUpdatedAtMs;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (lastMs > 0 &&
          nowMs - lastMs < autoRefreshInterval.inMilliseconds &&
          VoicePresets.dynamicVoicesCount > 0) {
        return VoiceCatalogRefreshResult(
          success: true,
          totalCount: VoicePresets.vietnameseVoices.length,
          newlyAddedCount: VoicePresets.newlyDiscoveredCount,
        );
      }
    }

    try {
      final fetched = await _client.fetchVietnameseVoices();
      if (fetched.isEmpty) {
        return VoiceCatalogRefreshResult(
          success: false,
          totalCount: VoicePresets.vietnameseVoices.length,
          newlyAddedCount: 0,
          errorMessage: 'CapCut không trả về danh sách giọng hợp lệ.',
        );
      }

      VoicePresets.updateDynamicVoices(fetched);
      repo.cachedCapcutVoicesJson = jsonEncode(
        fetched.map((v) => v.toJson()).toList(),
      );
      repo.cachedCapcutVoicesUpdatedAtMs =
          DateTime.now().millisecondsSinceEpoch;

      return VoiceCatalogRefreshResult(
        success: true,
        totalCount: VoicePresets.vietnameseVoices.length,
        newlyAddedCount: VoicePresets.newlyDiscoveredCount,
      );
    } catch (e) {
      debugPrint('[VoiceCatalog] Lỗi đồng bộ giọng CapCut: $e');
      return VoiceCatalogRefreshResult(
        success: false,
        totalCount: VoicePresets.vietnameseVoices.length,
        newlyAddedCount: 0,
        errorMessage: e.toString(),
      );
    }
  }
}
