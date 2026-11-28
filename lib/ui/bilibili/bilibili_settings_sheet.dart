import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/model/voice_model.dart';
import '../../data/repository/settings_repository.dart';
import '../../domain/media/bilibili_resolver.dart';
import '../theme/app_theme.dart';
import '../tts/voice_selector_sheet.dart';

class BilibiliSettingsSheet extends StatefulWidget {
  final VoidCallback? onRecreateSubtitles;

  const BilibiliSettingsSheet({super.key, this.onRecreateSubtitles});

  static Future<void> show(
    BuildContext context, {
    VoidCallback? onRecreateSubtitles,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) =>
          BilibiliSettingsSheet(onRecreateSubtitles: onRecreateSubtitles),
    );
  }

  @override
  State<BilibiliSettingsSheet> createState() => _BilibiliSettingsSheetState();
}

class _BilibiliSettingsSheetState extends State<BilibiliSettingsSheet> {
  SettingsRepository? _settings;

  String _translationMode = 'api_online';
  String _subtitleSource = 'bilibili_first';
  String _cdnService = 'auto';
  bool _hardwareDecode = true;
  String _qualityKey = '80';
  VoiceItem _selectedVoice = VoicePresets.defaultVoice;
  bool _downloadOffline = false;
  int _bufferSizeMb = 128;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    final settings = await SettingsRepository.getInstance();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _translationMode = settings.bilibiliTranslationMode;
      _subtitleSource = settings.bilibiliSubtitleSource;
      _cdnService = BilibiliCdnService.fromCode(settings.bilibiliCdnService).code;
      _hardwareDecode = settings.bilibiliHardwareDecode;
      _qualityKey = BilibiliResolver.normalizeQualityCode(
        settings.bilibiliPreferredQuality.isNotEmpty
            ? settings.bilibiliPreferredQuality
            : settings.preferredVideoQuality,
      );
      _selectedVoice = VoicePresets.vietnameseVoices.firstWhere(
        (v) => v.voiceType == settings.bilibiliSelectedTtsVoice,
        orElse: () => VoicePresets.defaultVoice,
      );
      _downloadOffline = settings.downloadBilibiliVideo;
      _bufferSizeMb = settings.playerBufferSizeMb;
    });
  }

  Future<void> _pickVoice({bool autofocusSearch = false}) async {
    HapticFeedback.selectionClick();
    final palette = AppThemePalette.of(context);
    final accent = palette.accentFor(AppTabId.bilibili);
    final picked = await VoiceSelectorSheet.show(
      context,
      currentVoiceType: _selectedVoice.voiceType,
      accentColor: accent,
      title: 'Chọn Giọng Đọc Bilibili',
      autofocusSearch: autofocusSearch,
    );

    if (picked != null && mounted) {
      setState(() {
        _selectedVoice = picked;
      });
      _persistSettings();
    }
  }

  void _persistSettings() {
    final settings = _settings;
    if (settings == null) return;
    settings.bilibiliTranslationMode = _translationMode;
    settings.bilibiliSubtitleSource = _subtitleSource;
    settings.bilibiliStreamMode = 'dash';
    settings.bilibiliCdnService = _cdnService;
    settings.bilibiliHardwareDecode = _hardwareDecode;
    settings.bilibiliPreferredQuality = _qualityKey;
    settings.preferredVideoQuality = _qualityKey;
    settings.bilibiliSelectedTtsVoice = _selectedVoice.voiceType;
    settings.downloadBilibiliVideo = _downloadOffline;
    settings.playerBufferSizeMb = _bufferSizeMb;
  }

  @override
  void dispose() {
    _persistSettings();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent = palette.accentFor(AppTabId.bilibili);
    final secondary = palette.secondaryFor(AppTabId.bilibili);
    final hasGradient =
        palette.backgroundGradientFor(AppTabId.bilibili) != null;
    final cardBg = hasGradient ? palette.surface : palette.surfaceAlt;
    final cardShadows =
        hasGradient ? palette.cardShadows : const <BoxShadow>[];
    final readableAccent = palette.readableAccent(accent);
    final readableSecondary = palette.readableAccent(secondary);
    final readableAmber = palette.readableAccent(const Color(0xFFD97706));
    final settings = _settings;
    final bottomPadding = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.90,
      ),
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottomPadding),
      decoration: palette.sheetDecorationFor(AppTabId.bilibili),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                margin: const EdgeInsets.only(bottom: 12),
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.textMuted.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: hasGradient
                        ? palette.surface
                        : secondary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: secondary.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Icon(
                    Icons.settings_rounded,
                    color: readableSecondary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Cài đặt Bilibili',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: palette.textPrimary),
                  tooltip: 'Đóng',
                ),
              ],
            ),

            const SizedBox(height: 10),

            Flexible(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'CHẾ ĐỘ DỊCH PHỤ ĐỀ (BILIBILI):',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tùy chọn phương thức bóc tách & dịch thuật khi xem video Bilibili.',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 10),

                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildModeOption(
                              palette: palette,
                              cardBg: cardBg,
                              cardShadows: cardShadows,
                              activeColor: secondary,
                              mode: 'capcut',
                              title: 'CapCut Free',
                              badge: 'MIỄN PHÍ',
                              badgeColor: const Color(0xFFD97706),
                              icon: Icons.bolt_rounded,
                              iconColor: const Color(0xFFD97706),
                              description: 'Không cần API Key\nBóc tách âm & dịch nhanh',
                              isSelected: _translationMode == 'capcut',
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _translationMode = 'capcut');
                                _persistSettings();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildModeOption(
                              palette: palette,
                              cardBg: cardBg,
                              cardShadows: cardShadows,
                              activeColor: secondary,
                              mode: 'api_online',
                              title: 'AI Online',
                              badge: 'GEMINI/GROQ',
                              badgeColor: secondary,
                              icon: Icons.auto_awesome_rounded,
                              iconColor: secondary,
                              description: 'Dịch AI ngữ cảnh\nChuẩn xác & mượt mà',
                              isSelected: _translationMode == 'api_online',
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _translationMode = 'api_online');
                                _persistSettings();
                              },
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 18),

                    Text(
                      'CÁCH LẤY FILE PHỤ ĐỀ (SRT):',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tùy chọn ưu tiên lấy phụ đề Bilibili có sẵn hoặc nhảy qua CapCut nhận diện trực tiếp.',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 10),

                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildModeOption(
                              palette: palette,
                              cardBg: cardBg,
                              cardShadows: cardShadows,
                              activeColor: secondary,
                              mode: 'bilibili_first',
                              title: 'Ưu tiên Bilibili',
                              badge: 'MẶC ĐỊNH',
                              badgeColor: secondary,
                              icon: Icons.subtitles_rounded,
                              iconColor: secondary,
                              description: 'Lấy phụ đề có sẵn\nKhông có mới qua CapCut',
                              isSelected: _subtitleSource == 'bilibili_first',
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _subtitleSource = 'bilibili_first');
                                _persistSettings();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildModeOption(
                              palette: palette,
                              cardBg: cardBg,
                              cardShadows: cardShadows,
                              activeColor: secondary,
                              mode: 'capcut_always',
                              title: 'Chuyển sang CapCut',
                              badge: 'BỎ QUA GỐC',
                              badgeColor: const Color(0xFFD97706),
                              icon: Icons.graphic_eq_rounded,
                              iconColor: const Color(0xFFD97706),
                              description: 'Bỏ qua phụ đề Bilibili (tránh sai)\nNhận diện thẳng âm thanh qua CapCut',
                              isSelected: _subtitleSource == 'capcut_always',
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _subtitleSource = 'capcut_always');
                                _persistSettings();
                              },
                            ),
                          ),
                        ],
                      ),
                    ),

                    if (widget.onRecreateSubtitles != null) ...[
                      const SizedBox(height: 10),
                      InkWell(
                        onTap: () async {
                          HapticFeedback.mediumImpact();
                          _persistSettings();
                          Navigator.of(context).pop();
                          widget.onRecreateSubtitles!();
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFFD97706).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: const Color(0xFFD97706).withValues(alpha: 0.4),
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.refresh_rounded,
                                color: readableAmber,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'Tạo lại phụ đề cho video này theo thiết lập mới',
                                  style: TextStyle(
                                    color: readableAmber,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],

                    const SizedBox(height: 18),

                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'GIỌNG LỒNG TIẾNG AI (BILIBILI):',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => _pickVoice(autofocusSearch: true),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: palette.surfaceAlt,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: palette.border),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.search_rounded,
                                  size: 14,
                                  color: readableAccent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Tìm kiếm',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Giọng đọc AI tự động phát khi bật chế độ "Lồng tiếng AI" cho video.',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 8),

                    InkWell(
                      onTap: _pickVoice,
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.45),
                            width: 1.2,
                          ),
                          boxShadow: cardShadows,
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.record_voice_over_rounded,
                                color: accent,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          _selectedVoice.displayName,
                                          style: TextStyle(
                                            color: palette.textPrimary,
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: accent.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          'Đang dùng',
                                          style: TextStyle(
                                            color: readableAccent,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    _selectedVoice.description.isNotEmpty
                                        ? _selectedVoice.description
                                        : 'Giọng đọc chuẩn tiếng Việt',
                                    style: TextStyle(
                                      color: palette.textSecondary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Đổi giọng',
                                    style: TextStyle(
                                      color: readableAccent,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 16,
                                    color: readableAccent,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 18),

                    Text(
                      'TỐI ƯU PHÁT VIDEO & TẢI VỀ (DASH THỐNG NHẤT):',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Gộp hình & tiếng DASH trực tiếp trong một demuxer giúp tua nhanh, không mất tiếng hoặc đứng hình.',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 8),

                    if (settings != null)
                      Container(
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: palette.border,
                            width: 1.1,
                          ),
                          boxShadow: cardShadows,
                        ),
                        child: Material(
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(16),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            children: [
                              ListTile(
                                leading: Icon(
                                  Icons.high_quality_rounded,
                                  color: readableSecondary,
                                ),
                                title: Text(
                                  'Độ phân giải ưu tiên',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  _getQualityLabel(_qualityKey),
                                  style: TextStyle(
                                    color: palette.textSecondary,
                                    fontSize: 12,
                                    height: 1.3,
                                  ),
                                ),
                                trailing: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    value: _qualityKey,
                                    dropdownColor: palette.surface,
                                    icon: Icon(
                                      Icons.arrow_drop_down,
                                      color: palette.textPrimary,
                                    ),
                                    style: TextStyle(
                                      color: palette.textPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    items: [
                                      DropdownMenuItem(value: '80', child: Text('1080p FHD', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                      DropdownMenuItem(value: '64', child: Text('720p HD', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                      DropdownMenuItem(value: '32', child: Text('480p SD', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                      DropdownMenuItem(value: '16', child: Text('360p Nhẹ', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                    ],
                                    onChanged: (val) {
                                      if (val != null) {
                                        HapticFeedback.selectionClick();
                                        setState(() {
                                          _qualityKey = val;
                                        });
                                        _persistSettings();
                                      }
                                    },
                                  ),
                                ),
                              ),
                              Divider(color: palette.border, height: 1),
                              ListTile(
                                leading: Icon(
                                  Icons.dns_rounded,
                                  color: readableSecondary,
                                ),
                                title: Text(
                                  'Máy chủ CDN phát video',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  BilibiliCdnService.fromCode(_cdnService).label,
                                  style: TextStyle(
                                    color: palette.textSecondary,
                                    fontSize: 12,
                                    height: 1.3,
                                  ),
                                ),
                                trailing: SizedBox(
                                  width: 140,
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      isExpanded: true,
                                      value: _cdnService,
                                      dropdownColor: palette.surface,
                                      icon: Icon(
                                        Icons.arrow_drop_down,
                                        color: palette.textPrimary,
                                      ),
                                      items: BilibiliCdnService.values
                                          .map(
                                            (cdn) => DropdownMenuItem<String>(
                                              value: cdn.code,
                                              child: Text(
                                                cdn.label,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: palette.textPrimary,
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                      onChanged: (val) {
                                        if (val != null) {
                                          HapticFeedback.selectionClick();
                                          setState(() => _cdnService = val);
                                          _persistSettings();
                                        }
                                      },
                                    ),
                                  ),
                                ),
                              ),
                              Divider(color: palette.border, height: 1),
                              SwitchListTile(
                                dense: true,
                                activeThumbColor: Colors.white,
                                activeTrackColor: secondary,
                                inactiveThumbColor: palette.isDark
                                    ? const Color(0xFFCBD5E1)
                                    : Colors.white,
                                inactiveTrackColor: palette.isDark
                                    ? const Color(0xFF334155)
                                    : const Color(0xFFCBD5E1),
                                secondary: Icon(
                                  Icons.developer_board_rounded,
                                  color: readableSecondary,
                                ),
                                title: Text(
                                  'Giải mã phần cứng (Hardware)',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  'Tăng tốc GPU giảm giật lag khi tua; tắt nếu máy bị đen hình còn tiếng',
                                  style: TextStyle(
                                    color: palette.textSecondary,
                                    fontSize: 12,
                                    height: 1.3,
                                  ),
                                ),
                                value: _hardwareDecode,
                                onChanged: (val) {
                                  HapticFeedback.selectionClick();
                                  setState(() => _hardwareDecode = val);
                                  _persistSettings();
                                },
                              ),
                              Divider(color: palette.border, height: 1),
                              ListTile(
                                leading: Icon(
                                  Icons.memory_rounded,
                                  color: readableSecondary,
                                ),
                                title: Text(
                                  'Bộ nhớ đệm RAM phát video',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  _getBufferLabel(_bufferSizeMb),
                                  style: TextStyle(
                                    color: palette.textSecondary,
                                    fontSize: 12,
                                    height: 1.3,
                                  ),
                                ),
                                trailing: DropdownButtonHideUnderline(
                                  child: DropdownButton<int>(
                                    value: _bufferSizeMb,
                                    dropdownColor: palette.surface,
                                    icon: Icon(
                                      Icons.arrow_drop_down,
                                      color: palette.textPrimary,
                                    ),
                                    items: [
                                      DropdownMenuItem(value: 32, child: Text('32 MB (Tiết kiệm)', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                      DropdownMenuItem(value: 64, child: Text('64 MB (Cân bằng)', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                      DropdownMenuItem(value: 128, child: Text('128 MB (Khuyên dùng)', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                      DropdownMenuItem(value: 256, child: Text('256 MB (Cực đại)', style: TextStyle(color: palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600))),
                                    ],
                                    onChanged: (val) {
                                      if (val != null) {
                                        HapticFeedback.selectionClick();
                                        setState(() {
                                          _bufferSizeMb = val;
                                        });
                                        _persistSettings();
                                      }
                                    },
                                  ),
                                ),
                              ),
                              Divider(color: palette.border, height: 1),
                              SwitchListTile(
                                dense: true,
                                activeThumbColor: Colors.white,
                                activeTrackColor: secondary,
                                inactiveThumbColor: palette.isDark
                                    ? const Color(0xFFCBD5E1)
                                    : Colors.white,
                                inactiveTrackColor: palette.isDark
                                    ? const Color(0xFF334155)
                                    : const Color(0xFFCBD5E1),
                                secondary: Icon(
                                  Icons.download_rounded,
                                  color: readableSecondary,
                                ),
                                title: Text(
                                  'Tự động tải video về máy',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  'Tải trước MP4 để phát offline 100% mượt mà không giật lag',
                                  style: TextStyle(
                                    color: palette.textSecondary,
                                    fontSize: 12,
                                    height: 1.3,
                                  ),
                                ),
                                value: _downloadOffline,
                                onChanged: (val) {
                                  HapticFeedback.selectionClick();
                                  setState(() => _downloadOffline = val);
                                  _persistSettings();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),

                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeOption({
    required AppThemePalette palette,
    required Color cardBg,
    required List<BoxShadow> cardShadows,
    required Color activeColor,
    required String mode,
    required String title,
    required String badge,
    required Color badgeColor,
    required IconData icon,
    required Color iconColor,
    required String description,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final readableActive = palette.readableAccent(activeColor);
    final readableBadge = palette.readableAccent(badgeColor);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? Color.alphaBlend(
                  activeColor.withValues(alpha: palette.isDark ? 0.18 : 0.11),
                  cardBg,
                )
              : cardBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? activeColor : palette.border,
            width: isSelected ? 1.8 : 1.1,
          ),
          boxShadow: cardShadows,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, color: iconColor, size: 18),
                ),
                Icon(
                  isSelected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 18,
                  color: isSelected ? activeColor : palette.textSecondary,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isSelected ? readableActive : palette.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: badgeColor.withValues(alpha: 0.4),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: readableBadge,
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _getBufferLabel(int mb) {
    switch (mb) {
      case 32:
        return '32 MB - Tiết kiệm RAM cho máy cấu hình yếu';
      case 64:
        return '64 MB - Cân bằng, mượt mà (Mặc định)';
      case 128:
        return '128 MB - Tối ưu phát video dài 1-5 tiếng';
      case 256:
        return '256 MB - Cực đại cho video 5-10 tiếng';
      default:
        return '$mb MB';
    }
  }

  String _getQualityLabel(String quality) {
    switch (BilibiliResolver.normalizeQualityCode(quality)) {
      case '80':
        return 'Full HD (1080p) - Sắc nét nhất';
      case '64':
        return 'HD (720p) - Nhanh & ổn định';
      case '32':
        return 'Tiêu chuẩn (480p)';
      case '16':
        return 'Tiết kiệm pin/dữ liệu (360p)';
      default:
        return 'HD (720p)';
    }
  }
}
