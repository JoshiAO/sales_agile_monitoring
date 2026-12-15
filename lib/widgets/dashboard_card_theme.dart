import 'package:flutter/material.dart';

/// Unified responsive layout & modern SaaS card design system shared across
/// Home, Agile, Team Preview, and Calls View (Desktop + Mobile, native & web).
class DashboardCardTheme {
  const DashboardCardTheme._();

  /// Pure viewport-width responsive breakpoints (works identically on Desktop
  /// Web, Mobile Web, and Android/iOS without squishing mobile web cards).
  static int responsiveColumns(
    double maxWidth, {
    int maxColumns = 4,
    double minCardWidth = 310,
  }) {
    if (maxWidth < 640) return 1;
    if (maxWidth < 1020) return maxColumns < 2 ? maxColumns : 2;
    if (maxWidth < 1400) return maxColumns < 3 ? maxColumns : 3;
    final calculated = ((maxWidth + 14) / (minCardWidth + 14)).floor();
    return calculated.clamp(1, maxColumns);
  }

  static double cardWidthFor(
    double maxWidth, {
    required int columns,
    double spacing = 14,
  }) {
    if (columns <= 1) return maxWidth;
    return ((maxWidth - ((columns - 1) * spacing)) / columns)
        .floorToDouble()
        .clamp(220.0, maxWidth);
  }

  static BoxDecoration elevatedCardDecoration({
    Color? borderColor,
    Color backgroundColor = Colors.white,
    double radius = 16,
  }) {
    return BoxDecoration(
      color: backgroundColor,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderColor ?? const Color(0xFFE5E7EB)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x0D0F172A),
          blurRadius: 12,
          offset: Offset(0, 4),
        ),
        BoxShadow(
          color: Color(0x050F172A),
          blurRadius: 3,
          offset: Offset(0, 1),
        ),
      ],
    );
  }

  static Color progressColorForPercent(double percent) {
    if (percent >= 90) return const Color(0xFF059669); // Emerald
    if (percent >= 50) return const Color(0xFFD97706); // Amber
    if (percent > 0) return const Color(0xFF4F46E5); // Indigo
    return const Color(0xFF94A3B8); // Slate
  }
}

/// Crisp status / metadata pill with optional leading dot or icon.
class DashboardPill extends StatelessWidget {
  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final IconData? icon;
  final bool showDot;

  const DashboardPill({
    super.key,
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.icon,
    this.showDot = false,
  });

  factory DashboardPill.status({required bool active, String? customLabel}) {
    return DashboardPill(
      label: customLabel ?? (active ? 'Active' : 'Inactive'),
      backgroundColor:
          active ? const Color(0xFFECFDF5) : const Color(0xFFFFF7ED),
      foregroundColor:
          active ? const Color(0xFF047857) : const Color(0xFFC2410C),
      showDot: true,
    );
  }

  factory DashboardPill.code(String code) {
    return DashboardPill(
      label: code,
      backgroundColor: const Color(0xFFEEF2FF),
      foregroundColor: const Color(0xFF3730A3),
      icon: Icons.qr_code_2_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: foregroundColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
          ] else if (icon != null) ...[
            Icon(icon, size: 12.5, color: foregroundColor),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: foregroundColor,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact inner KPI metric tile used inside redesigned dashboard cards.
class DashboardMetricTile extends StatelessWidget {
  final String label;
  final String value;
  final String? subtitle;
  final IconData? icon;
  final Color accentColor;
  final double? progressPercent;
  final Widget? trailingAction;

  const DashboardMetricTile({
    super.key,
    required this.label,
    required this.value,
    this.subtitle,
    this.icon,
    this.accentColor = const Color(0xFF4F46E5),
    this.progressPercent,
    this.trailingAction,
  });

  @override
  Widget build(BuildContext context) {
    final barColor = progressPercent != null
        ? DashboardCardTheme.progressColorForPercent(progressPercent!)
        : accentColor;
    final clampedProgress =
        progressPercent != null ? (progressPercent! / 100.0).clamp(0.0, 1.0) : null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13.5, color: accentColor),
                const SizedBox(width: 5),
              ],
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF64748B),
                  ),
                ),
              ),
              if (trailingAction != null) ...[
                const SizedBox(width: 4),
                trailingAction!,
              ],
            ],
          ),
          const SizedBox(height: 5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Color(0xFF0F172A),
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          if (clampedProgress != null) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: clampedProgress,
                minHeight: 5,
                backgroundColor: const Color(0xFFE2E8F0),
                valueColor: AlwaysStoppedAnimation<Color>(barColor),
              ),
            ),
          ],
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: progressPercent != null
                    ? barColor
                    : const Color(0xFF64748B),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Top hero KPI summary card (e.g., Overall Productive Calls, Overall Actual Sale).
class DashboardHeroKpiCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final String? subtitle;
  final Color accentColor;

  const DashboardHeroKpiCard({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.subtitle,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Colors.white,
            accentColor.withValues(alpha: 0.05),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accentColor.withValues(alpha: 0.22)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A0F172A),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: accentColor, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF64748B),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: accentColor,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

