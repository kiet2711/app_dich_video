import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/repository/settings_repository.dart';
import '../theme/app_theme.dart';

class HongguoResolverModeOption {
  final String key;
  final String label;
  final String detailTitle;
  final String description;

  const HongguoResolverModeOption({
    required this.key,
    required this.label,
    required this.detailTitle,
    required this.description,
  });
}

const List<HongguoResolverModeOption> hongguoResolverModeOptions =
    <HongguoResolverModeOption>[
  HongguoResolverModeOption(
    key: 'local',
    label: 'Local',
    detailTitle: 'Local',
    description:
        'Tự lấy link và giải mã trực tiếp trên máy. Nhanh nhất, không qua trung gian.',
  ),
  HongguoResolverModeOption(
    key: 'hf_local',
    label: 'HF+Local',
    detailTitle: 'HF+Local',
    description:
        'Server HF lấy link kèm key nhanh (không tải video), máy tự stream và giải mã trực tiếp.',
  ),
  HongguoResolverModeOption(
    key: 'hf',
    label: 'HF',
    detailTitle: 'HF (Tải Offline)',
    description:
        'Server HF tải & giải mã sẵn file MP4 sạch rồi tải về máy để xem offline (hữu ích khi máy không tự giải mã được).',
  ),
];

/// Bộ chọn 3 chế độ nguồn phát Hồng Quả (`Local` | `HF+Local` | `HF`) kèm nút `?` bật/ẩn giải thích.
class HongguoResolverModeSelector extends StatefulWidget {
  final String value;
  final ValueChanged<String> onChanged;
  final bool compactDark;
  final String title;

  const HongguoResolverModeSelector({
    super.key,
    required this.value,
    required this.onChanged,
    this.compactDark = false,
    this.title = 'Nguồn giải mã',
  });

  @override
  State<HongguoResolverModeSelector> createState() =>
      _HongguoResolverModeSelectorState();
}

class _HongguoResolverModeSelectorState
    extends State<HongguoResolverModeSelector> {
  bool _showHelp = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final selectedKey = SettingsRepository.normalizeHongguoResolverEngine(
      widget.value,
    );
    final isDarkCard = widget.compactDark;
    final titleColor = isDarkCard ? Colors.white : palette.textPrimary;
    final subtleColor = isDarkCard ? Colors.white54 : palette.textSecondary;
    final containerBg = isDarkCard
        ? const Color(0xFF15171E)
        : (palette.isDark
              ? const Color(0xFF0F172A)
              : const Color(0xFFE2E8F0));
    final activeColor = isDarkCard
        ? AppColors.primaryEmerald
        : palette.accentFor(AppTabId.hongguo);
    final helpBg = isDarkCard
        ? Colors.white.withValues(alpha: 0.06)
        : (palette.isDark
              ? Colors.white.withValues(alpha: 0.05)
              : const Color(0xFFF8FAFC));
    final helpBorder = isDarkCard ? Colors.white12 : palette.border;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Icon(
                    Icons.dns_rounded,
                    color: subtleColor,
                    size: isDarkCard ? 15 : 16,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: titleColor,
                        fontSize: isDarkCard ? 12.5 : 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Giải thích chế độ',
                    child: InkWell(
                      key: const Key('hongguo_resolver_mode_help_btn'),
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _showHelp = !_showHelp);
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          _showHelp
                              ? Icons.help_rounded
                              : Icons.help_outline_rounded,
                          size: 16,
                          color: _showHelp ? activeColor : subtleColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              hongguoResolverModeOptions
                  .firstWhere((e) => e.key == selectedKey)
                  .label,
              style: TextStyle(
                color: activeColor,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: containerBg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: hongguoResolverModeOptions
                .map((opt) {
                  final selected = selectedKey == opt.key;
                  return Expanded(
                    child: GestureDetector(
                      key: Key('hongguo_resolver_mode_${opt.key}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        widget.onChanged(opt.key);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          vertical: 7,
                          horizontal: 4,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected
                              ? activeColor.withValues(alpha: 0.20)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                          border: selected
                              ? Border.all(
                                  color: activeColor.withValues(alpha: 0.72),
                                  width: 0.9,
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
                                  ? activeColor
                                  : (isDarkCard
                                        ? Colors.white70
                                        : palette.textSecondary),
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
        AnimatedCrossFade(
          duration: const Duration(milliseconds: 180),
          crossFadeState:
              _showHelp ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          firstChild: const SizedBox.shrink(),
          secondChild: Container(
            key: const Key('hongguo_resolver_mode_help_panel'),
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: helpBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: helpBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < hongguoResolverModeOptions.length; i++) ...[
                  if (i > 0) const SizedBox(height: 5),
                  RichText(
                    text: TextSpan(
                      style: TextStyle(
                        color: subtleColor,
                        fontSize: 11.5,
                        height: 1.35,
                      ),
                      children: [
                        TextSpan(
                          text: '${hongguoResolverModeOptions[i].detailTitle}: ',
                          style: TextStyle(
                            color: titleColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        TextSpan(text: hongguoResolverModeOptions[i].description),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
