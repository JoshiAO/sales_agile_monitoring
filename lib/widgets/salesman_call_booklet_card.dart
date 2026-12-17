import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/services/si_booklet_storage_service.dart';

/// Quality-of-life SI Booklet status & preview card placed at the bottom of the
/// salesman's Call page (`SalesmanHomeScreen`):
/// - Clearly shows whether the salesman's SI booklets are synced for today
/// - Previews all currently available (active/unused) booklets with range,
///   Next SI, remaining pages, skipped gaps, and progress bar
/// - Offers 1-tap **Sync Now** and **Booklet Settings** quick actions.
class SalesmanCallBookletCard extends StatelessWidget {
  final SalesmanSiBookletState? bookletState;
  final DateTime? lastSyncedAt;
  final bool isLoading;
  final bool isSyncing;
  final VoidCallback onSyncNow;
  final VoidCallback onOpenSettings;

  const SalesmanCallBookletCard({
    super.key,
    required this.bookletState,
    required this.lastSyncedAt,
    required this.isLoading,
    required this.isSyncing,
    required this.onSyncNow,
    required this.onOpenSettings,
  });

  static final DateFormat _timeFmt = DateFormat('h:mm a');
  static final DateFormat _shortDateFmt = DateFormat('MMM d');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = bookletState;
    final syncedToday = SiBookletStorageService.isSyncedOnSameDay(lastSyncedAt);
    final hasPending = state?.hasPendingSync == true;

    final availableBooklets = (state?.sortedBooklets ?? const <SiBooklet>[])
        .where((b) => !b.isExhausted && !b.isRetrieved)
        .toList(growable: false);
    final totalRemaining = availableBooklets.fold<int>(
      0,
      (sum, b) => sum + b.remainingPages,
    );

    final Color pillBg;
    final Color pillBorder;
    final Color pillFg;
    final IconData pillIcon;
    final String pillText;

    if (hasPending) {
      pillBg = Colors.amber.shade50;
      pillBorder = Colors.amber.shade300;
      pillFg = Colors.amber.shade900;
      pillIcon = Icons.cloud_upload_outlined;
      pillText = 'Pending Sync';
    } else if (syncedToday && lastSyncedAt != null) {
      pillBg = Colors.teal.shade50;
      pillBorder = Colors.teal.shade300;
      pillFg = Colors.teal.shade900;
      pillIcon = Icons.check_circle_outline_rounded;
      pillText = 'Synced Today • ${_timeFmt.format(lastSyncedAt!.toLocal())}';
    } else {
      pillBg = Colors.orange.shade50;
      pillBorder = Colors.orange.shade300;
      pillFg = Colors.orange.shade900;
      pillIcon = Icons.sync_problem_rounded;
      pillText = lastSyncedAt != null
          ? 'Not Synced Today (Last ${_shortDateFmt.format(lastSyncedAt!.toLocal())})'
          : 'Not Synced Today';
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: syncedToday && !hasPending
              ? Colors.teal.shade200
              : Colors.indigo.shade100,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1F1A4B).withValues(alpha: 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top Header + Today's Sync Indicator
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 14, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: const Color(0xFF4A3FB5).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.menu_book_rounded,
                    color: Color(0xFF4A3FB5),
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
                          Text(
                            'SI Booklets',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: const Color(0xFF1F1A4B),
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: pillBg,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: pillBorder),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(pillIcon, size: 13, color: pillFg),
                                const SizedBox(width: 4),
                                Text(
                                  pillText,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    color: pillFg,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        isLoading
                            ? 'Checking synced SI booklets...'
                            : availableBooklets.isEmpty
                                ? 'No active SI booklets available'
                                : '${availableBooklets.length} available booklet${availableBooklets.length == 1 ? '' : 's'}  •  $totalRemaining page${totalRemaining == 1 ? '' : 's'} left',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Divider
          Divider(height: 1, color: Colors.grey.shade200),

          // Available Booklets Preview Body
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: isLoading
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : availableBooklets.isEmpty
                    ? Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.amber.shade200),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: Colors.amber.shade900,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                (state?.hasBooklets == true)
                                    ? 'All assigned booklets are exhausted or retrieved. Tap Sync Now once your Encoder issues a new booklet.'
                                    : 'No SI booklet synced yet. Tap Sync Now after your Encoder assigns your booklet.',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.amber.shade900,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : Column(
                        children: [
                          for (var i = 0;
                              i < availableBooklets.length && i < 3;
                              i++) ...[
                            if (i > 0) const SizedBox(height: 8),
                            _AvailableBookletPreviewRow(
                              booklet: availableBooklets[i],
                              isPrimary: i == 0,
                            ),
                          ],
                          if (availableBooklets.length > 3) ...[
                            const SizedBox(height: 6),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Text(
                                '+${availableBooklets.length - 3} more in Booklet Settings',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.indigo.shade700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
          ),

          // Action Strip: Sync Now + Booklet Settings
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(18),
              ),
              border: Border(top: BorderSide(color: Colors.grey.shade200)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: syncedToday && !hasPending
                          ? Colors.teal.shade50
                          : const Color(0xFF4A3FB5).withValues(alpha: 0.12),
                      foregroundColor: syncedToday && !hasPending
                          ? Colors.teal.shade900
                          : const Color(0xFF3E349A),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    onPressed: isSyncing ? null : onSyncNow,
                    icon: isSyncing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync_rounded, size: 16),
                    label: Text(
                      isSyncing
                          ? 'Syncing...'
                          : (syncedToday && !hasPending
                              ? 'Re-Sync'
                              : 'Sync Booklets'),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF1F1A4B),
                      side: BorderSide(color: Colors.grey.shade300),
                      backgroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    onPressed: onOpenSettings,
                    icon: const Icon(Icons.tune_rounded, size: 16),
                    label: const Text(
                      'Booklet Settings',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AvailableBookletPreviewRow extends StatelessWidget {
  final SiBooklet booklet;
  final bool isPrimary;

  const _AvailableBookletPreviewRow({
    required this.booklet,
    required this.isPrimary,
  });

  @override
  Widget build(BuildContext context) {
    final progress = booklet.totalPages > 0
        ? (booklet.usedPages / booklet.totalPages).clamp(0.0, 1.0)
        : 0.0;
    final skippedCount = booklet.releasedNumbers.length;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: isPrimary
            ? const Color(0xFFF6F5FC)
            : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: isPrimary
              ? const Color(0xFFD6D1F5)
              : Colors.grey.shade200,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  booklet.rangeLabel,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1F1A4B),
                  ),
                ),
              ),
              if (skippedCount > 0) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade100,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '$skippedCount skipped',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Colors.amber.shade900,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: booklet.isUnused
                      ? Colors.indigo.shade50
                      : Colors.teal.shade50,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  booklet.isUnused ? 'Unused' : 'Active',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: booklet.isUnused
                        ? Colors.indigo.shade800
                        : Colors.teal.shade800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Text(
                'Next SI: ${booklet.formatValue(booklet.nextNumber)}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.teal.shade800,
                ),
              ),
              const Spacer(),
              Text(
                '${booklet.remainingPages} / ${booklet.totalPages} left',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.grey.shade700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 5,
              backgroundColor: Colors.grey.shade200,
              valueColor: const AlwaysStoppedAnimation<Color>(
                Color(0xFF4A3FB5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

