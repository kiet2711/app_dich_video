import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/model/voice_model.dart';
import '../../domain/tts/voice_catalog_service.dart';
import '../../domain/tts/voice_preview_helper.dart';
import '../theme/app_theme.dart';

class VoiceSelectorSheet extends StatefulWidget {
  final String currentVoiceType;
  final Color? accentColor;
  final String title;
  final bool allowPreview;
  final String? initialPreviewText;
  final bool autofocusSearch;

  const VoiceSelectorSheet({
    super.key,
    required this.currentVoiceType,
    this.accentColor,
    this.title = 'Chọn Giọng Lồng Tiếng AI',
    this.allowPreview = false,
    this.initialPreviewText,
    this.autofocusSearch = false,
  });

  static Future<VoiceItem?> show(
    BuildContext context, {
    required String currentVoiceType,
    Color? accentColor,
    String title = 'Chọn Giọng Lồng Tiếng AI',
    bool allowPreview = false,
    String? initialPreviewText,
    bool autofocusSearch = false,
  }) {
    return showModalBottomSheet<VoiceItem>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => VoiceSelectorSheet(
        currentVoiceType: currentVoiceType,
        accentColor: accentColor,
        title: title,
        allowPreview: allowPreview,
        initialPreviewText: initialPreviewText,
        autofocusSearch: autofocusSearch,
      ),
    );
  }

  @override
  State<VoiceSelectorSheet> createState() => _VoiceSelectorSheetState();
}

class _VoiceSelectorSheetState extends State<VoiceSelectorSheet> {
  late String _selectedVoiceType;
  String _searchQuery = '';
  String _selectedCategory = 'all';
  bool _isRefreshing = false;
  String? _refreshStatusMessage;
  bool _refreshStatusError = false;

  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;
  VoicePreviewHelper? _previewHelper;
  late final TextEditingController _previewController;

  @override
  void initState() {
    super.initState();
    _selectedVoiceType = widget.currentVoiceType;
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();
    if (widget.allowPreview) {
      _previewHelper = VoicePreviewHelper();
      _previewController = TextEditingController(
        text: widget.initialPreviewText?.trim().isNotEmpty == true
            ? widget.initialPreviewText!
            : VoicePreviewHelper.defaultPreviewText,
      );
    }
    if (widget.autofocusSearch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _previewHelper?.dispose();
    if (widget.allowPreview) {
      _previewController.dispose();
    }
    super.dispose();
  }

  Future<void> _refreshCatalog() async {
    if (_isRefreshing) return;
    HapticFeedback.selectionClick();
    setState(() {
      _isRefreshing = true;
      _refreshStatusMessage = null;
    });

    final result = await VoiceCatalogService.instance.refreshVoices(force: true);
    if (!mounted) return;
    setState(() {
      _isRefreshing = false;
      _refreshStatusError = !result.success;
      _refreshStatusMessage = result.success
          ? (result.newlyAddedCount > 0
              ? 'Đã cập nhật ${result.totalCount} giọng (+${result.newlyAddedCount} giọng mới)'
              : 'Đã đồng bộ ${result.totalCount} giọng mới nhất từ CapCut')
          : 'Không tải được từ mạng, đang dùng ${result.totalCount} giọng có sẵn';
    });
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
    });
    _searchFocusNode.requestFocus();
  }

  void _triggerSearchAction() {
    HapticFeedback.selectionClick();
    setState(() {
      _searchQuery = _searchController.text.trim();
    });
    if (_searchController.text.trim().isEmpty) {
      _searchFocusNode.requestFocus();
    } else {
      _searchFocusNode.unfocus();
    }
  }

  bool _isMaleVoice(VoiceItem v) {
    if (v.gender == 'male') return true;
    if (v.gender == 'female') return false;
    final t = v.voiceType.toLowerCase();
    final d = v.displayName.toLowerCase();
    return (t.contains('male') && !t.contains('female')) ||
        d.contains('nam') ||
        d.contains('chàng') ||
        d.contains('thanh niên') ||
        d.contains('người kể') ||
        d.contains('alex') ||
        d.contains('ông') ||
        d.contains('quý ông') ||
        d.contains('cậu') ||
        d.contains('hoàng tử') ||
        d.contains('vua') ||
        d.contains('oppa') ||
        d.contains('chú ') ||
        d.contains('gã ') ||
        d.startsWith('anh ');
  }

  bool _isReviewPhimVoice(VoiceItem v) {
    final d = v.displayName.toLowerCase();
    final desc = v.description.toLowerCase();
    return d.contains('review') ||
        desc.contains('review') ||
        d.contains('kể') ||
        d.contains('tường thuật') ||
        d.contains('bản tin');
  }

  List<VoiceItem> _getFilteredVoices(List<VoiceItem> allVoices) {
    final normalizedQuery = VoicePresets.normalizeSearchText(_searchQuery);
    return allVoices.where((v) {
      if (_selectedCategory == 'pure_vi') {
        if (!v.isPureVietnamese) return false;
      } else if (_selectedCategory == 'female') {
        if (_isMaleVoice(v)) return false;
      } else if (_selectedCategory == 'male') {
        if (!_isMaleVoice(v)) return false;
      } else if (_selectedCategory == 'review') {
        if (!_isReviewPhimVoice(v)) return false;
      }

      if (normalizedQuery.isNotEmpty) {
        final nameMatch =
            VoicePresets.normalizeSearchText(v.displayName).contains(normalizedQuery);
        final descMatch =
            VoicePresets.normalizeSearchText(v.description).contains(normalizedQuery);
        final idMatch = v.voiceType.toLowerCase().contains(normalizedQuery);
        if (!nameMatch && !descMatch && !idMatch) return false;
      }

      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent = widget.accentColor ?? palette.accentFor(AppTabId.studio);
    final reviewColor =
        palette.isDark ? Colors.amber : const Color(0xFFD97706);
    final maleColor =
        palette.isDark ? Colors.lightBlueAccent : const Color(0xFF0284C7);
    final femaleColor =
        palette.isDark ? Colors.pinkAccent : const Color(0xFFDB2777);
    final screenHeight = MediaQuery.of(context).size.height;

    return ValueListenableBuilder<int>(
      valueListenable: VoicePresets.voicesRevision,
      builder: (context, _, _) {
        final allVoices = VoicePresets.vietnameseVoices;
        final pureCount = allVoices.where((v) => v.isPureVietnamese).length;
        final filteredVoices = _getFilteredVoices(allVoices);

        return Container(
          constraints: BoxConstraints(
            maxHeight: screenHeight * 0.85,
          ),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Drag handle
                Center(
                  child: Container(
                    margin: const EdgeInsets.only(top: 12, bottom: 8),
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: palette.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),

                // Header
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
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
                            Text(
                              widget.title,
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              '${allVoices.length} giọng đọc CapCut tiếng Việt',
                              style: TextStyle(
                                color: palette.textMuted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: _isRefreshing ? null : _refreshCatalog,
                        tooltip: 'Cập nhật giọng mới từ CapCut',
                        icon: _isRefreshing
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: accent,
                                ),
                              )
                            : Icon(
                                Icons.refresh_rounded,
                                color: palette.textSecondary,
                              ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(Icons.close_rounded, color: palette.textSecondary),
                        tooltip: 'Đóng',
                      ),
                    ],
                  ),
                ),

                if (_refreshStatusMessage != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: (_refreshStatusError ? reviewColor : accent)
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: (_refreshStatusError ? reviewColor : accent)
                              .withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _refreshStatusError
                                ? Icons.cloud_off_rounded
                                : Icons.check_circle_outline_rounded,
                            size: 14,
                            color: _refreshStatusError ? reviewColor : accent,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _refreshStatusMessage!,
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                // Search bar + Nút tìm kiếm
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 40,
                          decoration: BoxDecoration(
                            color: palette.surfaceAlt,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: _searchQuery.isNotEmpty
                                  ? accent.withValues(alpha: 0.55)
                                  : palette.border,
                            ),
                          ),
                          child: Row(
                            children: [
                              const SizedBox(width: 10),
                              Icon(
                                Icons.search_rounded,
                                size: 18,
                                color: _searchQuery.isNotEmpty
                                    ? accent
                                    : palette.textMuted,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: _searchController,
                                  focusNode: _searchFocusNode,
                                  textInputAction: TextInputAction.search,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: palette.textPrimary,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: 'Tìm giọng (VD: on hoa, review, nu)...',
                                    hintStyle: TextStyle(
                                      fontSize: 12,
                                      color: palette.textMuted,
                                    ),
                                    border: InputBorder.none,
                                    isDense: true,
                                    contentPadding: EdgeInsets.zero,
                                  ),
                                  onChanged: (val) {
                                    setState(() {
                                      _searchQuery = val.trim();
                                    });
                                  },
                                  onSubmitted: (_) => _triggerSearchAction(),
                                ),
                              ),
                              if (_searchQuery.isNotEmpty)
                                IconButton(
                                  onPressed: _clearSearch,
                                  tooltip: 'Xóa tìm kiếm',
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 32,
                                  ),
                                  icon: Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                    color: palette.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: _triggerSearchAction,
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          height: 40,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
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
                              Icon(Icons.search_rounded, size: 16, color: accent),
                              const SizedBox(width: 4),
                              Text(
                                'Tìm',
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Ô nhập câu nghe thử giọng (Chỉ hiện khi allowPreview = true)
                if (widget.allowPreview) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: palette.surfaceAlt,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.35),
                          width: 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.record_voice_over_rounded,
                                size: 14,
                                color: accent,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Câu nghe thử (100% tiếng Việt):',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: accent,
                                ),
                              ),
                              const Spacer(),
                              if (_previewController.text !=
                                  VoicePreviewHelper.defaultPreviewText)
                                GestureDetector(
                                  onTap: () {
                                    setState(() {
                                      _previewController.text =
                                          VoicePreviewHelper.defaultPreviewText;
                                    });
                                  },
                                  child: Text(
                                    'Đặt lại câu mẫu',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: palette.textSecondary,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          TextField(
                            controller: _previewController,
                            style: TextStyle(fontSize: 12, color: palette.textPrimary),
                            decoration: InputDecoration(
                              border: InputBorder.none,
                              isDense: true,
                              contentPadding: EdgeInsets.zero,
                              hintText: 'Nhập câu tiếng Việt muốn nghe thử...',
                              hintStyle:
                                  TextStyle(fontSize: 12, color: palette.textMuted),
                            ),
                            maxLines: 2,
                            minLines: 1,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],

                // Filter Chips
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  child: Row(
                    children: [
                      _buildCategoryChip(
                        palette,
                        accent,
                        'all',
                        'Tất cả (${allVoices.length})',
                      ),
                      const SizedBox(width: 8),
                      _buildCategoryChip(
                        palette,
                        accent,
                        'pure_vi',
                        'Thuần Việt ($pureCount)',
                      ),
                      const SizedBox(width: 8),
                      _buildCategoryChip(palette, accent, 'female', 'Giọng Nữ'),
                      const SizedBox(width: 8),
                      _buildCategoryChip(palette, accent, 'male', 'Giọng Nam'),
                      const SizedBox(width: 8),
                      _buildCategoryChip(palette, accent, 'review', 'Review Phim'),
                    ],
                  ),
                ),

                Divider(color: palette.border, height: 1),

                // Voices List
                Flexible(
                  child: filteredVoices.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(32),
                          child: Center(
                            child: Text(
                              'Không tìm thấy giọng đọc phù hợp.',
                              style: TextStyle(
                                color: palette.textMuted,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          itemCount: filteredVoices.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, idx) {
                            final voice = filteredVoices[idx];
                            final isSelected =
                                voice.voiceType == _selectedVoiceType;
                            final isMale = _isMaleVoice(voice);
                            final isReview = _isReviewPhimVoice(voice);
                            final badgeColor = isSelected
                                ? accent
                                : (isReview
                                    ? reviewColor
                                    : (isMale ? maleColor : femaleColor));

                            return InkWell(
                              onTap: () {
                                _previewHelper?.stop();
                                HapticFeedback.selectionClick();
                                setState(() {
                                  _selectedVoiceType = voice.voiceType;
                                });
                                Navigator.pop(context, voice);
                              },
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? accent.withValues(alpha: 0.12)
                                      : palette.surfaceAlt,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: isSelected ? accent : palette.border,
                                    width: isSelected ? 1.5 : 1,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    // Icon with Badge
                                    Container(
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        color: badgeColor.withValues(alpha: 0.14),
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        isReview
                                            ? Icons.movie_filter_rounded
                                            : (isMale
                                                ? Icons.face_rounded
                                                : Icons.face_3_rounded),
                                        color: badgeColor,
                                        size: 20,
                                      ),
                                    ),
                                    const SizedBox(width: 12),

                                    // Name & Description
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  voice.displayName,
                                                  style: TextStyle(
                                                    color: isSelected
                                                        ? accent
                                                        : palette.textPrimary,
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                              if (voice.isDynamic) ...[
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 5,
                                                    vertical: 1,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: accent.withValues(
                                                      alpha: 0.16,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(4),
                                                    border: Border.all(
                                                      color: accent.withValues(
                                                        alpha: 0.4,
                                                      ),
                                                      width: 0.8,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    'Mới',
                                                    style: TextStyle(
                                                      color: accent,
                                                      fontSize: 9,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                              if (isReview) ...[
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 5,
                                                    vertical: 1,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: reviewColor.withValues(
                                                      alpha: 0.16,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(4),
                                                    border: Border.all(
                                                      color: reviewColor
                                                          .withValues(alpha: 0.4),
                                                      width: 0.8,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    'Phim',
                                                    style: TextStyle(
                                                      color: reviewColor,
                                                      fontSize: 9,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            voice.description.isNotEmpty
                                                ? voice.description
                                                : 'Giọng đọc CapCut tự nhiên',
                                            style: TextStyle(
                                              color: palette.textMuted,
                                              fontSize: 11,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),

                                    // Nút Nghe thử giọng (Chỉ hiện khi allowPreview = true)
                                    if (widget.allowPreview &&
                                        _previewHelper != null) ...[
                                      ValueListenableBuilder<VoicePreviewState>(
                                        valueListenable:
                                            _previewHelper!.stateNotifier,
                                        builder: (context, pState, _) {
                                          final isThisVoice =
                                              pState.activeVoiceType ==
                                                  voice.voiceType;
                                          final isLoading =
                                              isThisVoice && pState.isLoading;
                                          final isPlaying =
                                              isThisVoice && pState.isPlaying;

                                          return Padding(
                                            padding:
                                                const EdgeInsets.only(right: 8),
                                            child: InkWell(
                                              onTap: () {
                                                HapticFeedback.selectionClick();
                                                _previewHelper!.togglePreview(
                                                  voice: voice,
                                                  text: _previewController.text,
                                                );
                                              },
                                              borderRadius:
                                                  BorderRadius.circular(16),
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: isThisVoice
                                                      ? accent.withValues(
                                                          alpha: 0.18,
                                                        )
                                                      : palette.surface,
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                  border: Border.all(
                                                    color: isThisVoice
                                                        ? accent
                                                        : palette.border,
                                                    width: 1,
                                                  ),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    if (isLoading)
                                                      SizedBox(
                                                        width: 12,
                                                        height: 12,
                                                        child:
                                                            CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                          color: accent,
                                                        ),
                                                      )
                                                    else
                                                      Icon(
                                                        isPlaying
                                                            ? Icons.stop_rounded
                                                            : Icons
                                                                .volume_up_rounded,
                                                        size: 15,
                                                        color: isThisVoice
                                                            ? accent
                                                            : palette
                                                                .textSecondary,
                                                      ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      isPlaying
                                                          ? 'Dừng'
                                                          : 'Thử giọng',
                                                      style: TextStyle(
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: isThisVoice
                                                            ? accent
                                                            : palette
                                                                .textSecondary,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ],

                                    // Checkmark / Radio
                                    if (isSelected)
                                      Icon(
                                        Icons.check_circle_rounded,
                                        color: accent,
                                        size: 22,
                                      )
                                    else
                                      Icon(
                                        Icons.radio_button_unchecked_rounded,
                                        color: palette.textMuted
                                            .withValues(alpha: 0.45),
                                        size: 20,
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCategoryChip(
    AppThemePalette palette,
    Color accent,
    String catKey,
    String label,
  ) {
    final isSelected = _selectedCategory == catKey;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() {
          _selectedCategory = catKey;
        });
      },
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? accent.withValues(alpha: palette.isDark ? 0.2 : 0.14)
              : palette.surfaceAlt,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? accent : palette.border,
            width: isSelected ? 1.2 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? accent : palette.textSecondary,
            fontSize: 11.5,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}
