import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_storage_service.dart';
import 'package:compact_sales_monitoring/services/offline_rescue_sync_service.dart';

/// Prominent banner shown on `SalesmanHomeScreen` whenever any offline First
/// Call, Checkpoints, Transactions, or Last Call are waiting to upload.
class PendingOfflineBanner extends StatelessWidget {
  final OfflineRescueSummary summary;
  final bool isRescuing;
  final VoidCallback onOpenRescue;

  const PendingOfflineBanner({
    super.key,
    required this.summary,
    required this.isRescuing,
    required this.onOpenRescue,
  });

  @override
  Widget build(BuildContext context) {
    if (!summary.hasAnythingPending) return const SizedBox.shrink();

    final parts = <String>[];
    if (summary.totalPendingFirstCalls > 0) {
      parts.add(
        '${summary.totalPendingFirstCalls} First Call${summary.totalPendingFirstCalls > 1 ? 's' : ''}',
      );
    }
    if (summary.totalPendingCheckpoints > 0) {
      parts.add(
        '${summary.totalPendingCheckpoints} Checkpoint${summary.totalPendingCheckpoints > 1 ? 's' : ''}',
      );
    }
    if (summary.totalPendingTransactions > 0) {
      parts.add(
        '${summary.totalPendingTransactions} Transaction${summary.totalPendingTransactions > 1 ? 's' : ''}',
      );
    }
    if (summary.totalPendingLastCalls > 0) {
      parts.add(
        '${summary.totalPendingLastCalls} Last Call${summary.totalPendingLastCalls > 1 ? 's' : ''}',
      );
    }

    final subtitle = parts.join(' • ');

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onOpenRescue,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: Colors.amber.shade50,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.amber.shade400, width: 1.2),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.amber.shade100,
                  shape: BoxShape.circle,
                ),
                child: isRescuing
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.amber.shade900,
                        ),
                      )
                    : Icon(
                        Icons.cloud_upload_outlined,
                        color: Colors.amber.shade900,
                        size: 20,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isRescuing
                          ? 'Uploading Offline Data...'
                          : 'Pending Offline Data (${summary.totalPendingItems})',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.amber.shade900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.amber.shade900.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.amber.shade800,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Text(
                  'Rescue',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Modal bottom sheet giving salesmen live visibility and one-tap chunked
/// upload rescue for all offline captures (today and prior days).
class OfflineRescueSheet extends StatefulWidget {
  final VoidCallback? onRescueCompleted;

  const OfflineRescueSheet({super.key, this.onRescueCompleted});

  static Future<void> show(
    BuildContext context, {
    VoidCallback? onRescueCompleted,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => OfflineRescueSheet(onRescueCompleted: onRescueCompleted),
    );
  }

  @override
  State<OfflineRescueSheet> createState() => _OfflineRescueSheetState();
}

class _OfflineRescueSheetState extends State<OfflineRescueSheet> {
  final OfflineRescueStorageService _storage = OfflineRescueStorageService();
  final OfflineRescueSyncService _sync = OfflineRescueSyncService();

  OfflineRescueSummary? _summary;
  OfflineRescueProgress? _progress;
  OfflineRescueResult? _lastResult;
  bool _isLoading = true;
  bool _isRunning = false;
  StreamSubscription<OfflineRescueProgress>? _progressSub;

  @override
  void initState() {
    super.initState();
    _progressSub = OfflineRescueSyncService.progressStream.listen((p) {
      if (!mounted) return;
      setState(() {
        _progress = p;
        _isRunning = p.isRunning;
      });
    });
    _loadSummary();
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    super.dispose();
  }

  Future<void> _loadSummary() async {
    final summary = await _storage.getPendingSummary();
    if (!mounted) return;
    setState(() {
      _summary = summary;
      _isLoading = false;
    });
  }

  Future<void> _runRescueNow() async {
    if (_isRunning) return;
    setState(() {
      _isRunning = true;
      _lastResult = null;
    });
    try {
      final result = await _sync.runRescue(forceReleaseLock: true);
      if (!mounted) return;
      final refreshed = await _storage.getPendingSummary();
      if (!mounted) return;
      setState(() {
        _lastResult = result;
        _summary = refreshed;
        _isRunning = false;
      });
      widget.onRescueCompleted?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isRunning = false;
        _lastResult = OfflineRescueResult(
          online: true,
          errors: [e.toString()],
        );
      });
    }
  }

  String _formatDateLabel(String date) {
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    if (date == today) return 'Today ($date)';
    final parsed = DateTime.tryParse(date);
    if (parsed == null) return date;
    return '${DateFormat('EEE, MMM d').format(parsed)} ($date)';
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final summary = _summary;

    return Padding(
      padding: EdgeInsets.only(
        left: 18,
        right: 18,
        top: 12,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.82,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: const Color(0xFF6750A4).withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.health_and_safety_outlined,
                    color: Color(0xFF6750A4),
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Offline Data Rescue',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Safely uploads calls, checkpoints & transactions in order.',
                        style: TextStyle(fontSize: 12.5, color: Colors.black54),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _isRunning ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              if (_progress != null && _isRunning) ...[
                _buildLiveProgressCard(_progress!),
                const SizedBox(height: 12),
              ],
              if (_lastResult != null && !_isRunning) ...[
                _buildResultBanner(_lastResult!),
                const SizedBox(height: 12),
              ],
              if (summary == null || !summary.hasAnythingPending)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.green.shade200),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.cloud_done_rounded,
                        color: Colors.green.shade700,
                        size: 28,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'All offline captures are safely uploaded! Nothing is waiting on this device.',
                          style: TextStyle(
                            color: Colors.green.shade900,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: summary.days.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, index) {
                      return _buildDayCard(summary.days[index], colorScheme);
                    },
                  ),
                ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.45,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.shield_outlined, size: 16, color: Colors.black54),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Do not clear app data/cache. Your offline captures stay safely saved and upload in small chunks whenever signal returns.',
                        style: TextStyle(fontSize: 11.5, color: Colors.black87),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: _isRunning ||
                          (summary != null && !summary.hasAnythingPending)
                      ? null
                      : _runRescueNow,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF6750A4),
                    foregroundColor: Colors.white,
                  ),
                  icon: _isRunning
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.cloud_upload_rounded),
                  label: Text(
                    _isRunning
                        ? 'Rescuing Offline Data...'
                        : 'Rescue & Upload Now',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLiveProgressCard(OfflineRescueProgress progress) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.indigo.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.indigo.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.indigo.shade700,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  progress.message,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Colors.indigo.shade900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const LinearProgressIndicator(minHeight: 5),
        ],
      ),
    );
  }

  Widget _buildResultBanner(OfflineRescueResult result) {
    if (!result.online) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.orange.shade50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.orange.shade300),
        ),
        child: Row(
          children: [
            Icon(Icons.wifi_off_rounded, color: Colors.orange.shade800),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Still offline — no working internet data detected. Your offline captures remain safely queued.',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.orange.shade900,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final uploadedParts = <String>[];
    if (result.uploadedFirstCalls > 0) {
      uploadedParts.add('${result.uploadedFirstCalls} First Call');
    }
    if (result.uploadedCheckpoints > 0) {
      final totalCleared =
          result.uploadedCheckpoints + result.compactedCheckpointsRemoved;
      uploadedParts.add('$totalCleared Checkpoints');
    }
    if (result.uploadedTransactions > 0) {
      uploadedParts.add('${result.uploadedTransactions} Transactions');
    }
    if (result.uploadedLastCalls > 0) {
      uploadedParts.add('${result.uploadedLastCalls} Last Call');
    }

    final isSuccess = result.allSynced;
    final bg = isSuccess ? Colors.green.shade50 : Colors.orange.shade50;
    final border = isSuccess ? Colors.green.shade300 : Colors.orange.shade300;
    final fg = isSuccess ? Colors.green.shade900 : Colors.orange.shade900;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isSuccess ? Icons.check_circle_rounded : Icons.info_outline,
                color: fg,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isSuccess
                      ? 'Rescue Complete!'
                      : 'Partial Sync (${result.totalRemaining} item(s) still queued)',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
          if (uploadedParts.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Uploaded: ${uploadedParts.join(', ')}',
              style: TextStyle(fontSize: 12, color: fg),
            ),
          ],
          if (result.errors.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              result.errors.first,
              style: TextStyle(fontSize: 11.5, color: Colors.red.shade900),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDayCard(
    OfflineDayPendingSummary day,
    ColorScheme colorScheme,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _formatDateLabel(day.date),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          _buildStepRow(
            icon: Icons.camera_alt_outlined,
            label: '1. First Call',
            pending: day.hasPendingFirstCall,
            detail: day.hasPendingFirstCall ? 'Pending upload' : 'Synced / ready',
          ),
          _buildStepRow(
            icon: Icons.location_on_outlined,
            label: '2. GPS Checkpoints',
            pending: day.pendingCheckpointsCount > 0,
            detail: day.pendingCheckpointsCount > 0
                ? '${day.pendingCheckpointsCount} queued (chunked upload)'
                : 'Up to date',
          ),
          _buildStepRow(
            icon: Icons.receipt_long_outlined,
            label: '3. Transactions',
            pending: day.pendingTransactionsCount > 0,
            detail: day.pendingTransactionsCount > 0
                ? '${day.pendingTransactionsCount} pending'
                : 'Up to date',
          ),
          _buildStepRow(
            icon: Icons.flag_outlined,
            label: '4. Last Call',
            pending: day.hasPendingLastCall,
            detail: day.hasPendingLastCall ? 'Pending upload' : 'Not pending',
          ),
          if (day.lastError != null && day.lastError!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Last note: ${day.lastError}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: Colors.red.shade700),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStepRow({
    required IconData icon,
    required String label,
    required bool pending,
    required String detail,
  }) {
    final color = pending ? Colors.orange.shade800 : Colors.green.shade700;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
          Text(
            detail,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

