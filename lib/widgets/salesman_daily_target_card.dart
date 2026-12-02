import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';

/// Displays a salesman's daily Productive Calls & STT targets set by their
/// supervisor, with optional live actual progress bars (for Van Ex-Truck).
class SalesmanDailyTargetCard extends StatelessWidget {
  static final NumberFormat _moneyFormat = NumberFormat('#,##0.00', 'en_US');

  final AgileTarget? target;
  final bool isLoading;
  final int? actualProductiveCalls;
  final double? actualStt;
  final bool compact;

  const SalesmanDailyTargetCard({
    super.key,
    required this.target,
    this.isLoading = false,
    this.actualProductiveCalls,
    this.actualStt,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasTarget = target != null &&
        (target!.productiveCallsTarget > 0 || target!.sttTarget > 0);
    final showActuals =
        actualProductiveCalls != null || actualStt != null;

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.7)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      padding: EdgeInsets.all(compact ? 12 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.indigo.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.track_changes_rounded,
                  size: 16,
                  color: Colors.indigo.shade700,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                "TODAY'S TARGET",
                style: theme.textTheme.labelMedium?.copyWith(
                  letterSpacing: 0.9,
                  fontWeight: FontWeight.w800,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              if (isLoading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (!hasTarget)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'Not Set',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey.shade700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (!isLoading && !hasTarget)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: Text(
                'No target set for today by your supervisor yet.',
                style: TextStyle(
                  fontSize: 12.5,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            )
          else
            Row(
              children: [
                Expanded(
                  child: _TargetMetricTile(
                    icon: Icons.check_circle_outline_rounded,
                    accent: Colors.teal.shade700,
                    bg: Colors.teal.shade50.withValues(alpha: 0.65),
                    label: 'Productive Calls',
                    targetText: target != null
                        ? '${target!.productiveCallsTarget}'
                        : '—',
                    actualText: showActuals && actualProductiveCalls != null
                        ? '$actualProductiveCalls'
                        : null,
                    progress: (showActuals &&
                            actualProductiveCalls != null &&
                            target != null &&
                            target!.productiveCallsTarget > 0)
                        ? (actualProductiveCalls! /
                                target!.productiveCallsTarget)
                            .clamp(0.0, 1.0)
                        : null,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _TargetMetricTile(
                    icon: Icons.payments_outlined,
                    accent: Colors.indigo.shade700,
                    bg: Colors.indigo.shade50.withValues(alpha: 0.65),
                    label: 'STT Target',
                    targetText: target != null
                        ? '₱${_moneyFormat.format(target!.sttTarget)}'
                        : '—',
                    actualText: showActuals && actualStt != null
                        ? '₱${_moneyFormat.format(actualStt!)}'
                        : null,
                    progress: (showActuals &&
                            actualStt != null &&
                            target != null &&
                            target!.sttTarget > 0)
                        ? (actualStt! / target!.sttTarget).clamp(0.0, 1.0)
                        : null,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _TargetMetricTile extends StatelessWidget {
  final IconData icon;
  final Color accent;
  final Color bg;
  final String label;
  final String targetText;
  final String? actualText;
  final double? progress;

  const _TargetMetricTile({
    required this.icon,
    required this.accent,
    required this.bg,
    required this.label,
    required this.targetText,
    this.actualText,
    this.progress,
  });

  @override
  Widget build(BuildContext context) {
    final pct = progress != null ? (progress! * 100).round() : null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: accent),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              if (pct != null)
                Text(
                  '$pct%',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: pct >= 100 ? Colors.green.shade800 : accent,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              actualText != null ? '$actualText / $targetText' : targetText,
              style: TextStyle(
                fontSize: actualText != null ? 14 : 16.5,
                fontWeight: FontWeight.w900,
                color: const Color(0xFF1A1A2E),
              ),
            ),
          ),
          if (progress != null) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: Colors.white.withValues(alpha: 0.75),
                color: progress! >= 1.0 ? Colors.green.shade600 : accent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

