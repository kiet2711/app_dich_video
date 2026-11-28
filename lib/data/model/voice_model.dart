import 'package:flutter/foundation.dart';

class VoiceItem {
  final String voiceType;
  final String displayName;
  final String resourceId;
  final String lang;
  final String description;
  final String gender;
  final bool isDynamic;

  const VoiceItem({
    required this.voiceType,
    required this.displayName,
    required this.resourceId,
    this.lang = 'vi-VN',
    this.description = '',
    this.gender = '',
    this.isDynamic = false,
  });

  bool get isPureVietnamese {
    final lower = voiceType.toLowerCase();
    return lower.contains('_vi_') ||
        lower.startsWith('vi_') ||
        lower.contains('vivn') ||
        lower.startsWith('bv');
  }

  VoiceItem copyWith({
    String? voiceType,
    String? displayName,
    String? resourceId,
    String? lang,
    String? description,
    String? gender,
    bool? isDynamic,
  }) {
    return VoiceItem(
      voiceType: voiceType ?? this.voiceType,
      displayName: displayName ?? this.displayName,
      resourceId: resourceId ?? this.resourceId,
      lang: lang ?? this.lang,
      description: description ?? this.description,
      gender: gender ?? this.gender,
      isDynamic: isDynamic ?? this.isDynamic,
    );
  }

  Map<String, dynamic> toJson() => {
    'voiceType': voiceType,
    'displayName': displayName,
    'resourceId': resourceId,
    'lang': lang,
    'description': description,
    'gender': gender,
    'isDynamic': isDynamic,
  };

  factory VoiceItem.fromJson(Map<String, dynamic> json) => VoiceItem(
    voiceType: json['voiceType'] as String? ?? '',
    displayName: json['displayName'] as String? ?? '',
    resourceId: json['resourceId'] as String? ?? '',
    lang: json['lang'] as String? ?? 'vi-VN',
    description: json['description'] as String? ?? '',
    gender: json['gender'] as String? ?? '',
    isDynamic: json['isDynamic'] as bool? ?? false,
  );
}

class VoicePresets {
  static final ValueNotifier<int> voicesRevision = ValueNotifier<int>(0);
  static List<VoiceItem> _dynamicVoices = const [];
  static List<VoiceItem>? _cachedMerged;

  static int get dynamicVoicesCount => _dynamicVoices.length;

  static int get newlyDiscoveredCount {
    final staticTypes = staticVietnameseVoices.map((v) => v.voiceType).toSet();
    return _dynamicVoices.where((v) => !staticTypes.contains(v.voiceType)).length;
  }

  static List<VoiceItem> get vietnameseVoices {
    return _cachedMerged ??= _buildMergedVoices();
  }

  static void updateDynamicVoices(List<VoiceItem> voices) {
    final seen = <String>{};
    final cleaned = <VoiceItem>[];
    for (final v in voices) {
      final vt = v.voiceType.trim();
      final rid = v.resourceId.trim();
      final name = v.displayName.trim();
      if (vt.isEmpty || rid.isEmpty || name.isEmpty) continue;
      if (!seen.add(vt)) continue;
      cleaned.add(v.copyWith(voiceType: vt, resourceId: rid, displayName: name));
    }
    _dynamicVoices = List<VoiceItem>.unmodifiable(cleaned);
    _cachedMerged = null;
    voicesRevision.value++;
  }

  static void clearDynamicVoicesForTest() {
    _dynamicVoices = const [];
    _cachedMerged = null;
    voicesRevision.value++;
  }

  static List<VoiceItem> _buildMergedVoices() {
    if (_dynamicVoices.isEmpty) {
      return staticVietnameseVoices;
    }

    final dynamicByType = <String, VoiceItem>{
      for (final v in _dynamicVoices) v.voiceType: v,
    };
    final staticTypes = <String>{};
    final mergedStatic = <VoiceItem>[];

    for (final s in staticVietnameseVoices) {
      staticTypes.add(s.voiceType);
      final dyn = dynamicByType[s.voiceType];
      if (dyn == null) {
        mergedStatic.add(s);
      } else {
        mergedStatic.add(
          s.copyWith(
            resourceId: dyn.resourceId.isNotEmpty ? dyn.resourceId : s.resourceId,
            gender: s.gender.isNotEmpty ? s.gender : dyn.gender,
          ),
        );
      }
    }

    final brandNew = _dynamicVoices
        .where((v) => !staticTypes.contains(v.voiceType))
        .map((v) => v.copyWith(isDynamic: true))
        .toList();

    return List<VoiceItem>.unmodifiable([...brandNew, ...mergedStatic]);
  }

  static VoiceItem findByVoiceType(String voiceType, {VoiceItem? fallback}) {
    final target = voiceType.trim();
    for (final v in vietnameseVoices) {
      if (v.voiceType == target) return v;
    }
    return fallback ?? defaultVoice;
  }

  /// Chuẩn hóa chuỗi tiếng Việt về không dấu chữ thường để tìm kiếm dễ dàng.
  static String normalizeSearchText(String input) {
    final lower = input.toLowerCase().trim();
    if (lower.isEmpty) return '';
    const groups = <String, String>{
      'àáạảãâầấậẩẫăằắặẳẵ': 'a',
      'èéẹẻẽêềếệểễ': 'e',
      'ìíịỉĩ': 'i',
      'òóọỏõôồốộổỗơờớợởỡ': 'o',
      'ùúụủũưừứựửữ': 'u',
      'ỳýỵỷỹ': 'y',
      'đ': 'd',
    };
    final buf = StringBuffer();
    for (final codeUnit in lower.runes) {
      final ch = String.fromCharCode(codeUnit);
      var replaced = ch;
      for (final entry in groups.entries) {
        if (entry.key.contains(ch)) {
          replaced = entry.value;
          break;
        }
      }
      buf.write(replaced);
    }
    return buf.toString();
  }

  static const List<VoiceItem> staticVietnameseVoices = [
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_yuenan1',
      displayName: 'Chị Dịu Dàng',
      resourceId: '7675984617253375253',
      description: 'Dịu dàng, truyền cảm',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_yuenan4',
      displayName: 'Nàng Điềm Tĩnh',
      resourceId: '7675974812837219592',
      description: 'Điềm đạm, rõ ràng',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_yuenan3',
      displayName: 'Em Gái Ngọt Ngào',
      resourceId: '7675982579366956308',
      description: 'Ngọt ngào, đáng yêu',
    ),
    VoiceItem(
      voiceType: 'multi_female_partner_uranus_bigtts',
      displayName: 'Quản Lý Vững Vàng',
      resourceId: '7654501692376993040',
      description: 'Chuyên nghiệp, quyền lực',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_xinluyin',
      displayName: 'Người Kể Điềm Tĩnh',
      resourceId: '7668606732947574036',
      description: 'Trầm ấm, sâu lắng',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_qcns',
      displayName: 'Nàng Tươi Tắn',
      resourceId: '7673047160434330900',
      description: 'Vui tươi, trẻ trung',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_housangnvsheng',
      displayName: 'Thiếu Nữ Dịu Dàng',
      resourceId: '7659674297782258965',
      description: 'Nhẹ nhàng, tình cảm',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_xfns',
      displayName: 'Cô Gái Năng Động',
      resourceId: '7673039258290081045',
      description: 'Năng động, cuốn hút',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_cfzc',
      displayName: 'Chàng Trai Ấm Áp',
      resourceId: '7673075012848405761',
      description: 'Ấm áp, thân thiện',
    ),
    VoiceItem(
      voiceType: 'multi_male_felipe_uranus_bigtts',
      displayName: 'Giọng Nam Trầm',
      resourceId: '7637456729696996628',
      description: 'Nam tính, điện ảnh',
    ),
    VoiceItem(
      voiceType: 'multi_female_richgirl_uranus_bigtts',
      displayName: 'Review Phim New',
      resourceId: '7637460351541447956',
      description: 'Chuyên tóm tắt review phim',
    ),
    VoiceItem(
      voiceType: 'multi_female_stokie_uranus_bigtts',
      displayName: 'Review Phim 4',
      resourceId: '7637456729696996628',
      description: 'Kịch tính, nhanh gọn',
    ),
    VoiceItem(
      voiceType: 'multi_female_daqi_uranus_bigtts',
      displayName: 'Review Phim 3',
      resourceId: '7637451983389019409',
      description: 'Cuốn hút, hồi hộp',
    ),
    VoiceItem(
      voiceType: 'multi_female_xyf04auto_uranus_bigtts',
      displayName: 'Review Phim 2',
      resourceId: '7637458743197732117',
      description: 'Truyền cảm, nhấn nhá',
    ),
    VoiceItem(
      voiceType: 'multi_female_quanweinv_uranus_bigtts',
      displayName: 'Bản Tin 1',
      resourceId: '7637458743197732117',
      description: 'Thời sự, dứt khoát',
    ),
    VoiceItem(
      voiceType: 'multi_female_sisi_uranus_bigtts',
      displayName: 'Bản Tin Nữ',
      resourceId: '7637455857285860629',
      description: 'Phát thanh viên nữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_xinwenjieshuo_uranus_bigtts',
      displayName: 'Nam Bản Tin',
      resourceId: '7637455039719640327',
      description: 'Phát thanh viên nam',
    ),
    VoiceItem(
      voiceType: 'multi_female_yangguangnv_uranus_bigtts',
      displayName: 'Ban Mai',
      resourceId: '7637456432522218773',
      description: 'Trong trẻo, tươi sáng',
    ),
    VoiceItem(
      voiceType: 'multi_female_peiqi_uranus_bigtts',
      displayName: 'Giọng Gái Mới Lớn',
      resourceId: '7637458789033151751',
      description: 'Hồn nhiên, tinh nghịch',
    ),
    VoiceItem(
      voiceType: 'BV075_streaming',
      displayName: 'Thanh Niên Tự Tin',
      resourceId: '7102355803792740865',
      description: 'Trẻ trung, hiện đại',
    ),
    VoiceItem(
      voiceType: 'BV074_streaming',
      displayName: 'Cô Gái Hoạt Ngôn',
      resourceId: '7102355709945188865',
      description: 'Nhanh nhẹn, lôi cuốn',
    ),
    VoiceItem(
      voiceType: 'vi_female_huong',
      displayName: 'Giọng Nữ Phổ Thông',
      resourceId: '7264854897953083905',
      description: 'Giọng chuẩn miền Bắc',
    ),
    VoiceItem(
      voiceType: 'BV421_vivn_streaming',
      displayName: 'Nhỏ Ngọt Ngào',
      resourceId: '7252594014782755330',
      description: 'Dễ thương',
    ),
    VoiceItem(
      voiceType: 'BV074_streaming_dsp',
      displayName: 'Giọng Bé',
      resourceId: '7550087831092251920',
      description: 'Trẻ em ngộ nghĩnh',
    ),
    VoiceItem(
      voiceType: 'BV562_streaming',
      displayName: 'Mai',
      resourceId: '7483736254694035984',
      description: 'Nhẹ nhàng',
    ),
    VoiceItem(
      voiceType: 'BV560_streaming',
      displayName: 'Alex Đại Đế',
      resourceId: '7483736167565758992',
      description: 'Uy nghiêm, mạnh mẽ',
    ),

    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_wunai',
      displayName: 'Anh Bao Dung',
      resourceId: '7702033089630915846',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_nengliang',
      displayName: 'Anh Chàng Hoạt Bát',
      resourceId: '7702036936638385428',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_daku',
      displayName: 'Anh Chàng U Uất',
      resourceId: '7703857407067262229',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_ku',
      displayName: 'Anh Hùng Hào Sảng',
      resourceId: '7703850731509386504',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_wen',
      displayName: 'Anh Ân Cần',
      resourceId: '7702035476135431445',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_yuenan8',
      displayName: 'Anh Điềm Đạm',
      resourceId: '7675941550794247442',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_qisheng',
      displayName: 'Bà Ngoại Hiền Hậu',
      resourceId: '7703849502758751540',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_kang',
      displayName: 'Chàng Trai Hăng Hái',
      resourceId: '7702045321110605063',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_guguai',
      displayName: 'Chàng Trai Khàn Giọng',
      resourceId: '7703858428816510229',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_lizhi',
      displayName: 'Chàng Trai Lạc Quan',
      resourceId: '7703849962987130119',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_qiu',
      displayName: 'Chàng Trai Máu Lửa',
      resourceId: '7703854277676059922',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_bian',
      displayName: 'Chàng Trai Mộc Mạc',
      resourceId: '7702042749188476181',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_qianglie',
      displayName: 'Chàng Trai Nhiệt Huyết',
      resourceId: '7703849483750165768',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_huoli',
      displayName: 'Chàng Trai Năng Động',
      resourceId: '7702047178260221204',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_zhengzhi',
      displayName: 'Chàng Trai Quyết Liệt',
      resourceId: '7702037892733881618',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_yuenan9',
      displayName: 'Chàng Trai Sôi Nổi',
      resourceId: '7675963775794564373',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_kbpb',
      displayName: 'Chàng Trai Trầm Lắng',
      resourceId: '7673045014242430215',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_bo',
      displayName: 'Chàng Trai Tích Cực',
      resourceId: '7702037797925965076',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_ziran',
      displayName: 'Chàng Trai Tự Tin',
      resourceId: '7702036179415338261',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_byns',
      displayName: 'Chàng Trai U Sầu',
      resourceId: '7673064079883259156',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_pingjing',
      displayName: 'Chàng Trai Ôn Hòa',
      resourceId: '7702027226702679297',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_jtcf',
      displayName: 'Chàng Trai Điềm Đạm',
      resourceId: '7673036731419036948',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_nuyin',
      displayName: 'Chú Hóm Hỉnh',
      resourceId: '7687477670296227092',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_gaoguai',
      displayName: 'Chú Hề Tinh Nghịch',
      resourceId: '7702047820525669638',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_wen',
      displayName: 'Chị Dịu Hiền',
      resourceId: '7702049077688667412',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_yuenan2',
      displayName: 'Chị Trưởng Thành',
      resourceId: '7675924436867927312',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_wenxin',
      displayName: 'Chị Ân Cần',
      resourceId: '7702042690233322773',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_yuenan7',
      displayName: 'Chị Điềm Đạm',
      resourceId: '7675973655645506823',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_qin',
      displayName: 'Chị Ấm Áp',
      resourceId: '7702047270207786260',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_gushi',
      displayName: 'Cô Gái Bí Ẩn',
      resourceId: '7703852975025933574',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_wnns',
      displayName: 'Cô Gái Dịu Dàng',
      resourceId: '7673002097943629077',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_tianmeng',
      displayName: 'Cô Gái Ngọt Ngào',
      resourceId: '7703851768140123410',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_daihuo',
      displayName: 'Cô Gái Nhiệt Huyết',
      resourceId: '7703861596413529396',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_xushu',
      displayName: 'Cô Gái Sâu Lắng',
      resourceId: '7703857779659803910',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_kangfen',
      displayName: 'Cô Gái Sôi Nổi',
      resourceId: '7702032841583922440',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_huanle',
      displayName: 'Cô Nàng Hóm Hỉnh',
      resourceId: '7703852977735339316',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_jianli',
      displayName: 'Cô Nàng Lanh Lảnh',
      resourceId: '7702041118547905812',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_tiaopi',
      displayName: 'Cô Nàng Lém Lỉnh',
      resourceId: '7702018892973051188',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_sajiao',
      displayName: 'Cô Nàng Nũng Nịu',
      resourceId: '7702028299068919041',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_genderless_yaoguai',
      displayName: 'Cô Nàng Tinh Quái',
      resourceId: '7703857108743179540',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_daolan',
      displayName: 'Cô Thanh Lịch',
      resourceId: '7703860010727574785',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_katong',
      displayName: 'Cậu Bé Tinh Nghịch',
      resourceId: '7703857108835470613',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_eryu',
      displayName: 'Giọng Nam Thì Thầm',
      resourceId: '7703850800254127378',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_game',
      displayName: 'Hiệp Sĩ Oai Phong',
      resourceId: '7703852241135947026',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_edujiyi',
      displayName: 'Mẹ Kế Khó Tính',
      resourceId: '7668610635436969237',
      description: 'Giọng CapCut tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_lizhipangbai',
      displayName: 'Người Kể Trầm Ấm',
      resourceId: '7668606416185265428',
      description: 'Giọng CapCut tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_shayazhiyu',
      displayName: 'Nhám Thơ',
      resourceId: '7652257219190263056',
      description: 'Giọng CapCut tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_cmns',
      displayName: 'Nàng Cá Tính',
      resourceId: '7673043182887718165',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_xin',
      displayName: 'Quý Ông Đĩnh Đạc',
      resourceId: '7702042068532710674',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'BV075_streaming_demon_dsp',
      displayName: 'Quỷ Việt',
      resourceId: '7569442422665661712',
      description: 'Giọng CapCut tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'BV075_streaming_robot_dsp',
      displayName: 'Robot VN',
      resourceId: '7569440437006650641',
      description: 'Giọng CapCut tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_male_shenchendiyu',
      displayName: 'Thánh nhân nhân hậu',
      resourceId: '7660409721450417428',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_gushinv',
      displayName: 'Thẳm Ẩn Nữ',
      resourceId: '7652255965168897298',
      description: 'Giọng CapCut tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_youxichuangzuozhe',
      displayName: 'Thủ Lĩnh Sáng Suốt',
      resourceId: '7668610590360866069',
      description: 'Giọng CapCut tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_vi_female_sapo',
      displayName: 'Tiểu Thư Đỏng Đảnh',
      resourceId: '7702040782294895892',
      description: 'Giọng CapCut tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_excited-male-voice_uranus_bigtts',
      displayName: 'Anh bạn cuồng nhiệt',
      resourceId: '7654488822570355989',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_youssef_uranus_bigtts',
      displayName: 'Anh bạn rạng rỡ',
      resourceId: '7654485286457511184',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_jamie_uranus_bigtts',
      displayName: 'Anh bạn thân thiện',
      resourceId: '7654494184786644245',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_m03_uranus_bigtts',
      displayName: 'Anh bạn thư thái',
      resourceId: '7654502302455319828',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_alberto_uranus_bigtts',
      displayName: 'Anh chàng alpha',
      resourceId: '7654484612453780753',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_bruce_uranus_bigtts',
      displayName: 'Anh chàng dịu dàng',
      resourceId: '7654491679646321941',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_bv545_uranus_bigtts',
      displayName: 'Anh chàng robot',
      resourceId: '7654500788936379668',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_rael_uranus_bigtts',
      displayName: 'Anh chàng thông minh',
      resourceId: '7654505098399206657',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_hades_uranus_bigtts',
      displayName: 'Anh chàng thư thái',
      resourceId: '7654492528267267349',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_bv531_uranus_bigtts',
      displayName: 'Anh chàng điềm nhiên',
      resourceId: '7654504396000201985',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_wumg_uranus_bigtts',
      displayName: 'Anh hiền lành',
      resourceId: '7654506044130888981',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_fr_m29_uranus_bigtts',
      displayName: 'Anh hùng trang nghiêm',
      resourceId: '7654496825554095377',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_vlad_uranus_bigtts',
      displayName: 'Bóng ma rùng rợn',
      resourceId: '7654500983220882689',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_evil-guy-oxley_uranus_bigtts',
      displayName: 'Bóng tối hiểm ác',
      resourceId: '7654490473981021461',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_ruan_uranus_bigtts',
      displayName: 'Bạn Vui',
      resourceId: '7654500156078968065',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_shane_uranus_bigtts',
      displayName: 'Bản tin nhanh',
      resourceId: '7637456937948302613',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_ed_uranus_bigtts',
      displayName: 'Bậc hiền triết',
      resourceId: '7654498687384702224',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_bv172_uranus_bigtts',
      displayName: 'Bậc thầy thông thái',
      resourceId: '7654500998991449360',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_parky_uranus_bigtts',
      displayName: 'Ca sĩ trầm lắng',
      resourceId: '7637459907905719572',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_authoritative-informative_uranus_bigtts',
      displayName: 'Chuyên gia hướng dẫn',
      resourceId: '7654484676853222673',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_seven_uranus_bigtts',
      displayName: 'Chuyên gia phân tích sắc bén',
      resourceId: '7637456089407278357',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_dani_uranus_bigtts',
      displayName: 'Chàng trai dịu dàng',
      resourceId: '7654493979806813460',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_ham_uranus_bigtts',
      displayName: 'Chàng trai quyết đoán',
      resourceId: '7654499409786457365',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_yangguangjieshuonan_uranus_bigtts',
      displayName: 'Chàng trai rạng rỡ',
      resourceId: '7654497405202681105',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_bv160_uranus_bigtts',
      displayName: 'Chàng trai tinh quái',
      resourceId: '7654498586306120968',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_naim_uranus_bigtts',
      displayName: 'Chàng trai tinh tế',
      resourceId: '7654503404030627092',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv164_uranus_bigtts',
      displayName: 'Chàng trai truyền cảm hứng',
      resourceId: '7654497854668524820',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_ht_mx_m012_uranus_bigtts',
      displayName: 'Chàng trai tươi sáng',
      resourceId: '7654502811970850049',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_diyuwenrounan_uranus_bigtts',
      displayName: 'Chàng trai vui tươi',
      resourceId: '7654486229165100308',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_michael_kevin_uranus_bigtts',
      displayName: 'Chàng trai đáng mến',
      resourceId: '7654496450386119956',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_skye_uranus_bigtts',
      displayName: 'Chị gái ấm áp',
      resourceId: '7654495838084795649',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_russell_uranus_bigtts',
      displayName: 'Cáo ranh mãnh',
      resourceId: '7654497198154992913',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_wu_uranus_bigtts',
      displayName: 'Cô bạn khô cứng',
      resourceId: '7654504114906238228',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_ling_uranus_bigtts',
      displayName: 'Cô bạn quốc dân',
      resourceId: '7654506093162351888',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_f20_uranus_bigtts',
      displayName: 'Cô gái sôi nổi',
      resourceId: '7654496037054303509',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_jenny_uranus_bigtts',
      displayName: 'Cô nàng chu đáo',
      resourceId: '7654495092660604180',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_phulia_uranus_bigtts',
      displayName: 'Cô nàng kịch tính',
      resourceId: '7654501288922615047',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_annika_uranus_bigtts',
      displayName: 'Cô nàng lớn tiếng',
      resourceId: '7654501893695147265',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv521_uranus_bigtts',
      displayName: 'Cô nàng ngọt dịu',
      resourceId: '7654499507559795986',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv520_uranus_bigtts',
      displayName: 'Cô nàng ngọt ngào',
      resourceId: '7654497400865770773',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_mel_uranus_bigtts',
      displayName: 'Cô nàng thanh lịch',
      resourceId: '7654493765251550485',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_allison_uranus_bigtts',
      displayName: 'Cô nàng thông minh',
      resourceId: '7654488002315472144',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_shirou_uranus_bigtts',
      displayName: 'Cô nàng đỏng đảnh',
      resourceId: '7654499113869872405',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv523_uranus_bigtts',
      displayName: 'Cậu bé ngây thơ',
      resourceId: '7654498932663405844',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_dacey_uranus_bigtts',
      displayName: 'Diva rực rỡ',
      resourceId: '7654486831475543312',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_motivational-coach_uranus_bigtts',
      displayName: 'Diễn giả truyền lửa',
      resourceId: '7654495627698621716',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_han_uranus_bigtts',
      displayName: 'DJ chuyên nghiệp',
      resourceId: '7637449296350153985',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv084_uranus_bigtts',
      displayName: 'Dì ấm áp',
      resourceId: '7654495639492922645',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_chandler_uranus_bigtts',
      displayName: 'Giọng khàn nhanh nhảu',
      resourceId: '7637462330770754837',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_knightley_uranus_bigtts',
      displayName: 'Gã bất kham bí ẩn',
      resourceId: '7654494015961779477',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_pavel_uranus_bigtts',
      displayName: 'Gã hung bạo độc ác',
      resourceId: '7654504667161857281',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_marcus_uranus_bigtts',
      displayName: 'Gã ranh mãnh',
      resourceId: '7654492398659128596',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_bv524_uranus_bigtts',
      displayName: 'Hoàng tử quyến rũ',
      resourceId: '7654501784848813333',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_m08_uranus_bigtts',
      displayName: 'Hoàng tử rạng rỡ',
      resourceId: '7654499951686241554',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_enzo_uranus_bigtts',
      displayName: 'Huấn luyện viên tận tâm',
      resourceId: '7637452790356413716',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv546_uranus_bigtts',
      displayName: 'Học sinh ưu tú',
      resourceId: '7654503046310792469',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_nadia_uranus_bigtts',
      displayName: 'It-girl mộng mơ',
      resourceId: '7654495157244398849',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv173_uranus_bigtts',
      displayName: 'Karen đanh đá',
      resourceId: '7654501365728759041',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_hiddleston_uranus_bigtts',
      displayName: 'Lãng khách nửa đêm',
      resourceId: '7637461460427214101',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_brad_uranus_bigtts',
      displayName: 'Lãng tử dịu dàng',
      resourceId: '7637455921991535893',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_stokie_v2_uranus_bigtts',
      displayName: 'Lạc đà kịch tính',
      resourceId: '7654494775495757076',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_zendaya_uranus_bigtts',
      displayName: 'MC tự tin',
      resourceId: '7637459056524889362',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_alex_uranus_bigtts',
      displayName: 'Ngôi sao biểu tượng',
      resourceId: '7654489616908651797',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_martins_uranus_bigtts',
      displayName: 'Người bạn rạng rỡ',
      resourceId: '7637455195869351175',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_guillem_uranus_bigtts',
      displayName: 'Người bạn ấm áp',
      resourceId: '7654499125408419093',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_pleasant-female_uranus_bigtts',
      displayName: 'Người cố vấn tận tâm',
      resourceId: '7654496070294129940',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_wenrouzhishijieshuonv_uranus_bigtts',
      displayName: 'Người hướng dẫn dịu dàng',
      resourceId: '7654495335049432321',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_kevin_uranus_bigtts',
      displayName: 'Người livestream',
      resourceId: '7654493998907804949',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv530_uranus_bigtts',
      displayName: 'Người phụ nữ hiểu biết',
      resourceId: '7654502794224749840',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_sven_uranus_bigtts',
      displayName: 'Người suy tư điềm tĩnh',
      resourceId: '7654488345359207700',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_sharron_uranus_bigtts',
      displayName: 'Người thì thầm',
      resourceId: '7654498127713471764',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_fatma_uranus_bigtts',
      displayName: 'Người thì thầm ấm áp',
      resourceId: '7654483058560716048',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_af07_uranus_bigtts',
      displayName: 'Người điềm tĩnh',
      resourceId: '7654503887868562704',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_jidongchuanjiaoshi_uranus_bigtts',
      displayName: 'Người đàn ông hung hăng',
      resourceId: '7654492890919472405',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_fernando-mmultitinez_uranus_bigtts',
      displayName: 'Người đàn ông điềm tĩnh',
      resourceId: '7654491966251552016',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_sophie_uranus_bigtts',
      displayName: 'Nhung cuốn hút',
      resourceId: '7654504297584921872',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_joanne_uranus_bigtts',
      displayName: 'Nhà lãnh đạo vững vàng',
      resourceId: '7654491945720417557',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_mari_uranus_bigtts',
      displayName: 'Nhà phê bình gay gắt',
      resourceId: '7654502718190439681',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_sofia_uranus_bigtts',
      displayName: 'Nhà tiên tri thông thái',
      resourceId: '7654503646696197393',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_michael-mouse_uranus_bigtts',
      displayName: 'Nhân vật hoạt hình kỳ quặc',
      resourceId: '7654492361212349717',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_female_fr_bv078_uranus_bigtts',
      displayName: 'Nàng thơ lạnh lùng',
      resourceId: '7654496170399567121',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_linh_uranus_bigtts',
      displayName: 'Nàng tinh ranh',
      resourceId: '7654503888757771536',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_irinae_uranus_bigtts',
      displayName: 'Nàng tiên an nhiên',
      resourceId: '7654502718190537985',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv065_uranus_bigtts',
      displayName: 'Nàng tiên điềm tĩnh',
      resourceId: '7654502404443901200',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_jane_uranus_bigtts',
      displayName: 'Nàng đẹp dịu dàng',
      resourceId: '7654494437845830933',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_hayley_uranus_bigtts',
      displayName: 'Nữ hoàng buôn chuyện',
      resourceId: '7654491043634760981',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv522_uranus_bigtts',
      displayName: 'Nữ hoàng của lòng dân',
      resourceId: '7654500274391846164',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_authoritative-british_uranus_bigtts',
      displayName: 'Nữ hoàng sang chảnh',
      resourceId: '7654490478435405073',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_dina_uranus_bigtts',
      displayName: 'Nữ y sư dịu dàng',
      resourceId: '7654483806392569096',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_hong_uranus_bigtts',
      displayName: 'Quan tòa minh mẫn',
      resourceId: '7654504622752632081',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_fr_f47_uranus_bigtts',
      displayName: 'Quý bà điềm đạm',
      resourceId: '7654496914821647637',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv161_uranus_bigtts',
      displayName: 'Quý cô cá tính',
      resourceId: '7654499654008130824',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_hervie_uranus_bigtts',
      displayName: 'Quý cô dịu êm',
      resourceId: '7654506370468777217',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_leslie_uranus_bigtts',
      displayName: 'Quý cô trong trẻo',
      resourceId: '7654501629105835280',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv081_uranus_bigtts',
      displayName: 'Quý cô điềm tĩnh',
      resourceId: '7654484892947942676',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_male_luis_uranus_bigtts',
      displayName: 'Quý ông cao quý',
      resourceId: '7654501825822870800',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_female_bv024_uranus_bigtts',
      displayName: 'Sang trọng thầm lặng',
      resourceId: '7654498603309747474',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_female_tutor_ms-jmultiny_uranus_bigtts',
      displayName: 'Sếp nữ',
      resourceId: '7654486274237123860',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_ht_mx_f6_uranus_bigtts',
      displayName: 'Sếp nữ nghiêm khắc',
      resourceId: '7654495196549352705',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'multi_female_thai_chengshunv_uranus_bigtts',
      displayName: 'Thiên thần chữa lành',
      resourceId: '7654501893695130881',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_ronald_uranus_bigtts',
      displayName: 'Thuyền trưởng trung thành',
      resourceId: '7654495503022886165',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_marcelo_uranus_bigtts',
      displayName: 'Tín đồ cuồng nhiệt',
      resourceId: '7654501615617019153',
      description: 'Giọng CapCut đa ngôn ngữ',
    ),
    VoiceItem(
      voiceType: 'multi_male_gollum_uranus_bigtts',
      displayName: 'Yêu tinh rùng rợn',
      resourceId: '7654489910979742997',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_father-christmas_uranus_bigtts',
      displayName: 'Ông già Noel vui vẻ',
      resourceId: '7654491789591661844',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_godfather_uranus_bigtts',
      displayName: 'Ông lão thông thái',
      resourceId: '7654493928766360848',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'multi_male_david_uranus_bigtts',
      displayName: 'Ông sếp nghiêm nghị',
      resourceId: '7654492264353287444',
      description: 'Giọng CapCut đa ngôn ngữ',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ko_male_gaokang',
      displayName: 'Anh chàng nhiệt huyết',
      resourceId: '7699382388350029077',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_asmrnv',
      displayName: 'ASMR giọng khàn',
      resourceId: '7699340137066417460',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_female_yuanqibozhu',
      displayName: 'Blogger vui tươi',
      resourceId: '7705945339936787719',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_xiaoguaishou',
      displayName: 'Bà tiên đỡ đầu',
      resourceId: '7668609482011806996',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_mengwa',
      displayName: 'Bé dễ thương',
      resourceId: '7707196224608177428',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_es_male_xiaocao',
      displayName: 'Chàng họa sĩ lạnh lùng',
      resourceId: '7652255135279631637',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_male_gqfy',
      displayName: 'Chàng trai hàng xóm',
      resourceId: '7672598865618423061',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_male_qinhe',
      displayName: 'Chàng trai ngọt ngào',
      resourceId: '7705938257103670549',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_meme',
      displayName: 'Chàng trai ngố',
      resourceId: '7669697566639951105',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_wr',
      displayName: 'Chàng trai nhẹ nhàng',
      resourceId: '7707122482133601556',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_hl',
      displayName: 'Chàng trai năng động',
      resourceId: '7707188070176558356',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_male_fbpc',
      displayName: 'Chàng trai sáng sủa',
      resourceId: '7672596485128637716',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_qiaopi',
      displayName: 'Chàng trai tinh nghịch',
      resourceId: '7707081291757325588',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_xiao',
      displayName: 'Chàng trai tinh nghịch',
      resourceId: '7706445739647356181',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_male_sgns',
      displayName: 'Chàng trai u sầu',
      resourceId: '7672604458609577237',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_male_yansu',
      displayName: 'Chàng trai điềm tĩnh',
      resourceId: '7706053479759891730',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_dtxj',
      displayName: 'Chị gái ân cần',
      resourceId: '7672589977439489298',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_qienuochongwu',
      displayName: 'Cô bé giật mình',
      resourceId: '7668606177923861780',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_xiaonvhai',
      displayName: 'Cô bé sôi động',
      resourceId: '7668605239146171668',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_xiaoshengbagua',
      displayName: 'Cô bạn buôn chuyện',
      resourceId: '7668606703251901703',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_jiaolv',
      displayName: 'Cô bạn lo âu',
      resourceId: '7707176153420795156',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_zhongcaobozhu',
      displayName: 'Cô bạn vui vẻ',
      resourceId: '7669696332990336277',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_female_xuanchuan',
      displayName: 'Cô gái ngộ nghĩnh',
      resourceId: '7705988946886413569',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_yuanqixi',
      displayName: 'Cô gái năng động',
      resourceId: '7671194304148278549',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_daqimingmei',
      displayName: 'Cô gái rạng rỡ',
      resourceId: '7668607455093345544',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_tmlmy',
      displayName: 'Cô gái rạng rỡ',
      resourceId: '7672602282940239111',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_female_zhongcao',
      displayName: 'Cô gái thân thiện',
      resourceId: '7705989742722125063',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_jiakumeihua',
      displayName: 'Cô gái thất thường',
      resourceId: '7707155947931667720',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_female_guang',
      displayName: 'Cô gái tươi vui',
      resourceId: '7705997548779080981',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_ceping',
      displayName: 'Cô gái tự tin',
      resourceId: '7707015213677120774',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_wannianjuhui',
      displayName: 'Cô gái u sầu',
      resourceId: '7668607109038165269',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_female_huoli',
      displayName: 'Cô gái vui vẻ',
      resourceId: '7705993738501278997',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_zhiyuxi',
      displayName: 'Cô nàng dịu êm',
      resourceId: '7671193770318204181',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_yuanqi2',
      displayName: 'Cô nàng hay cười',
      resourceId: '7699368800583568660',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_yuanqi1',
      displayName: 'Cô nàng lanh lợi',
      resourceId: '7699370875765689620',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_xisangxiaoniao',
      displayName: 'Cô nàng líu lo nhút nhát',
      resourceId: '7668603867269057800',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_shaonv',
      displayName: 'Cô nàng sôi nổi',
      resourceId: '7706460047714471175',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_fuchou',
      displayName: 'Cô nàng ánh dương',
      resourceId: '7707142311536381192',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_xiaohai',
      displayName: 'Cô nàng độc lập',
      resourceId: '7706461297486859528',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_yingshiju',
      displayName: 'Diva opera',
      resourceId: '7668607466535488788',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_zixin',
      displayName: 'Diva quyến rũ',
      resourceId: '7706445877338033429',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_male_mianbaochaoren',
      displayName: 'Diễn viên hoạt náo',
      resourceId: '7652250262450621717',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_baguanv',
      displayName: 'Dì nhiều chuyện',
      resourceId: '7707147513572232466',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_female_sajiaonv',
      displayName: 'Em gái',
      resourceId: '7705942128282619137',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_yingyu',
      displayName: 'Giọng em bé',
      resourceId: '7668602542779141396',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_qingsheng',
      displayName: 'Giọng thì thầm ngọt ngào',
      resourceId: '7699343726098844929',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_nvjiaolian',
      displayName: 'Huấn luyện viên nổi giận',
      resourceId: '7668607290047548689',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_it_male_zhengpaidashu',
      displayName: 'Hộ vệ chính trực',
      resourceId: '7652250956712643860',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_wenroumama',
      displayName: 'Mẹ dịu dàng',
      resourceId: '7668606000165162260',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_polalaoma',
      displayName: 'Mẹ nghiêm khắc',
      resourceId: '7668607798766243079',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_nuanxin',
      displayName: 'Người bạn ân cần',
      resourceId: '7707175009084509461',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_caichangdashen',
      displayName: 'Người hàng xóm hoạt ngôn',
      resourceId: '7669694266943409428',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_guaiwu',
      displayName: 'Người khổng lồ bí ẩn',
      resourceId: '7707164354919157044',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_shaya',
      displayName: 'Người phụ nữ bản lĩnh',
      resourceId: '7706459672160554258',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_yuanpeifanjinv',
      displayName: 'Người phụ nữ mạnh mẽ',
      resourceId: '7669697362809359633',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ko_female_bobao',
      displayName: 'Người phụ nữ điềm tĩnh',
      resourceId: '7699365473900645684',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_en_female_vi',
      displayName: 'Nàng siren huyền bí',
      resourceId: '7672624248745102600',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_th_female_guangbo',
      displayName: 'Nữ hoàng cao quý',
      resourceId: '7705892955847937288',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_kongbuguihun',
      displayName: 'Nữ quỷ rùng rợn',
      resourceId: '7668607457928695060',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_fengkuangdaihuojie',
      displayName: 'Nữ thủ lĩnh sôi động',
      resourceId: '7669694348761517333',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_shaya',
      displayName: 'Phù thủy bóng tối',
      resourceId: '7707153126679252225',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_shenmi',
      displayName: 'Phù thủy huyền bí',
      resourceId: '7706460832095292724',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_xieenvwu',
      displayName: 'Phù thủy tinh quái',
      resourceId: '7669693234754391303',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_en_male_silco',
      displayName: 'Phản diện xảo quyệt',
      resourceId: '7672571700407504146',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_hujiaomanchan',
      displayName: 'Quý cô hống hách',
      resourceId: '7668606079890197767',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_es_female_siyu',
      displayName: 'Thiên thần dịu dàng',
      resourceId: '7652253692757888276',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_jiaohan',
      displayName: 'Thiên thần nhỏ',
      resourceId: '7699369155467758869',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_liluoyouhao',
      displayName: 'Thiên thần tỏa nắng',
      resourceId: '7668607287589735700',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_chaomeng',
      displayName: 'Tiên nhỏ',
      resourceId: '7707170585020730644',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_female_gadxj',
      displayName: 'Tiểu thư kiêu hãnh',
      resourceId: '7672602517422820626',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'female',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_female_jiayi',
      displayName: 'Tomboy giả',
      resourceId: '7668607582201777428',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_ja_male_gmm',
      displayName: 'Tân binh sáng giá',
      resourceId: '7672589334176042261',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_dashu',
      displayName: 'Ông chú dễ tính',
      resourceId: '7707189871210777908',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_id_male_yangguangdashu',
      displayName: 'Ông lão vui tính',
      resourceId: '7669695284389137681',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
    ),
    VoiceItem(
      voiceType: 'ICL_uranus_en_male_phoenix',
      displayName: 'Đấu sĩ dữ dằn',
      resourceId: '7672577890453556488',
      description: 'Giọng CapCut quốc tế nói tiếng Việt',
      gender: 'male',
    ),
  ];

  static final VoiceItem defaultVoice = staticVietnameseVoices.firstWhere(
    (v) => v.voiceType == 'BV074_streaming_dsp',
    orElse: () => staticVietnameseVoices[0],
  );
}
