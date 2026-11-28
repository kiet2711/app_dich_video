import 'dart:convert';

import 'package:dio/dio.dart';

import '../model/voice_model.dart';

/// Client gọi API công khai của CapCut để lấy danh sách giọng đọc tiếng Việt mới nhất.
class CapCutVoiceCatalogClient {
  static const String panelEndpoint =
      'https://edit-api-sg.capcut.com/artist/v1/panel/get_panel_info';
  static const String vietnameseCategoryId = '23648';
  static const int maleCategoryId = 33074;
  static const int femaleCategoryId = 33087;

  final Dio dio;

  static final Dio _sharedDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 20),
    ),
  );

  CapCutVoiceCatalogClient({Dio? dio}) : dio = dio ?? _sharedDio;

  /// Tải danh sách giọng tiếng Việt nhóm Sami (loại trừ 11labs và microsoft).
  Future<List<VoiceItem>> fetchVietnameseVoices() async {
    final resp = await dio.post<dynamic>(
      panelEndpoint,
      queryParameters: const {
        'aid': '359289',
        'version_name': '8.7.0',
        'version_code': '8.7.0',
        'device_platform': 'mac',
        'region': 'VN',
        'language': 'vi-VN',
        'lan': 'vi-VN',
        'device_type': 'MacBookPro17,4',
        'channel': 'capcutpc_google',
      },
      data: jsonEncode(const {
        'panel': 'tone',
        'panel_source': 'heycan',
        'get_all_resource': true,
      }),
      options: Options(
        headers: const {
          'Content-Type': 'application/json',
          'appid': '359289',
        },
        responseType: ResponseType.plain,
      ),
    );

    final raw = resp.data is String
        ? jsonDecode(resp.data as String)
        : resp.data;
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Phản hồi panel giọng đọc không hợp lệ');
    }

    final ret = raw['ret']?.toString();
    if (ret != null && ret.isNotEmpty && ret != '0') {
      final msg = raw['errmsg']?.toString() ?? 'Lỗi không xác định';
      throw StateError('CapCut panel API lỗi ret=$ret: $msg');
    }

    return parseVoicesFromPanelResponse(raw);
  }

  /// Trích xuất danh sách `VoiceItem` tương thích Sami từ JSON của `get_panel_info`.
  static List<VoiceItem> parseVoicesFromPanelResponse(
    Map<String, dynamic> raw,
  ) {
    final data = raw['data'];
    if (data is! Map<String, dynamic>) return const [];

    final categoryResources = data['category_resources'];
    if (categoryResources is! Map) return const [];

    final extractedByType = <String, VoiceItem>{};

    for (final entry in categoryResources.entries) {
      final cid = entry.key.toString();
      final block = entry.value;
      if (block is! Map) continue;
      final items = block['effect_item_list'];
      if (items is! List) continue;

      for (final rawItem in items) {
        if (rawItem is! Map) continue;
        final commonAttr = rawItem['common_attr'];
        if (commonAttr is! Map) continue;

        final effectType = commonAttr['effect_type'];
        if (effectType is num && effectType.toInt() != 11) {
          continue;
        }

        final extra = _asMap(commonAttr['extra']) ?? _asMap(rawItem['extra']);
        final bizExtra =
            _asMap(commonAttr['biz_extra']) ?? _asMap(rawItem['biz_extra']);
        final toneType =
            _asMap(extra?['tonetype']) ?? _asMap(bizExtra?['tonetype']);

        final voiceType = _firstNonEmpty([
          toneType?['voice_type'],
          toneType?['tts_voice'],
          extra?['ttp_voice_type'],
          bizExtra?['ttp_voice_type'],
        ]);
        if (voiceType == null) continue;

        final platform = (_firstNonEmpty([
                  toneType?['platform'],
                  extra?['tone_platform'],
                  bizExtra?['tone_platform'],
                ]) ??
                'sami')
            .toLowerCase();
        // Hiện luồng TTS của app chỉ hỗ trợ nhóm Sami/ByteDance,
        // các engine 11labs và microsoft trả status=failed trên endpoint này.
        if (platform == '11labs' || platform == 'microsoft') {
          continue;
        }

        final resourceId = _firstNonEmpty([
          commonAttr['third_resource_id_str'],
          commonAttr['third_resource_id'],
          commonAttr['effect_id'],
          commonAttr['id'],
        ]);
        final title = _firstNonEmpty([commonAttr['title']]);
        if (resourceId == null || title == null) continue;

        final categoryIds = _parseIntSet(commonAttr['category_ids']);
        final inVietnameseCategory =
            cid == vietnameseCategoryId || categoryIds.contains(23648);
        final lowerType = voiceType.toLowerCase();
        final isPureVietnameseType =
            lowerType.contains('_vi_') ||
            lowerType.startsWith('vi_') ||
            lowerType.contains('vivn');

        if (!inVietnameseCategory && !isPureVietnameseType) {
          continue;
        }

        if (extractedByType.containsKey(voiceType)) continue;

        final gender = categoryIds.contains(maleCategoryId)
            ? 'male'
            : (categoryIds.contains(femaleCategoryId) ? 'female' : '');
        final rawDesc = _firstNonEmpty([commonAttr['description']]) ?? '';
        final defaultDesc = isPureVietnameseType || voiceType.startsWith('BV')
            ? 'Giọng CapCut tiếng Việt'
            : (voiceType.startsWith('multi_')
                  ? 'Giọng CapCut đa ngôn ngữ'
                  : 'Giọng CapCut quốc tế nói tiếng Việt');

        extractedByType[voiceType] = VoiceItem(
          voiceType: voiceType,
          displayName: title,
          resourceId: resourceId,
          description: rawDesc.isNotEmpty ? rawDesc : defaultDesc,
          gender: gender,
          isDynamic: true,
        );
      }
    }

    final list = extractedByType.values.toList();
    list.sort((a, b) {
      final tierCmp = _tierOf(a).compareTo(_tierOf(b));
      if (tierCmp != 0) return tierCmp;
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return list;
  }

  static int _tierOf(VoiceItem v) {
    if (v.isPureVietnamese) return 0;
    if (v.voiceType.startsWith('multi_')) return 1;
    return 2;
  }

  static Map<String, dynamic>? _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String && value.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  static String? _firstNonEmpty(List<dynamic> candidates) {
    for (final c in candidates) {
      if (c == null) continue;
      final s = c.toString().trim();
      if (s.isNotEmpty) return s;
    }
    return null;
  }

  static Set<int> _parseIntSet(dynamic raw) {
    if (raw is! List) return const {};
    final out = <int>{};
    for (final item in raw) {
      if (item is int) {
        out.add(item);
      } else if (item is num) {
        out.add(item.toInt());
      } else {
        final parsed = int.tryParse(item.toString());
        if (parsed != null) out.add(parsed);
      }
    }
    return out;
  }
}
