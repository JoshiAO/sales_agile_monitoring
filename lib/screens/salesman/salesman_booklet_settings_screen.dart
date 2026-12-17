import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/si_booklet_storage_service.dart';
import 'package:compact_sales_monitoring/services/transaction_sync_service.dart';

/// Dedicated mobile **SI Booklet Settings** screen for salesmen:
/// - Displays live sync status (whether booklets are synced today + pending sync badge)
/// - Provides manual bidirectional **Sync Booklets** (push local progress + pull Encoder booklets)
/// - Lists every assigned booklet with Used / Remaining / Skipped / Voided metrics
///   and expandable Skipped & Voided SI details.
class SalesmanBookletSettingsScreen extends StatefulWidget {
  final SalesmanSiBookletState? initialBookletState;
  final DateTime? initialLastSyncedAt;

  const SalesmanBookletSettingsScreen({
    super.key,
    this.initialBookletState,
    this.initialLastSyncedAt,
  });

  @override
  State<SalesmanBookletSettingsScreen> createState() =>
      _SalesmanBookletSettingsScreenState();
}

class _SalesmanBookletSettingsScreenState
    extends State<SalesmanBookletSettingsScreen> {
  static final DateFormat _timeFmt = DateFormat('h:mm a');
  static final DateFormat _dateTimeFmt = DateFormat('MMM d, h:mm a');

  final SiBookletStorageService _bookletStorage = SiBookletStorageService();
  final TransactionSyncService _syncService = TransactionSyncService();

  SalesmanSiBookletState? _bookletState;
  DateTime? _lastSyncedAt;
  bool _isLoading = true;
  bool _isSyncing = false;
  bool _didSyncOrChange = false;

  @override
  void initState() {
    super.initState();
    _bookletState = widget.initialBookletState;
    _lastSyncedAt = widget.initialLastSyncedAt;
    _loadLocal();
  }

  Future<void> _loadLocal() async {
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    final state = await _bookletStorage.getBookletState(user.uid);
    final lastSynced = await _bookletStorage.getLastSyncedAt(user.uid);
    if (!mounted) return;
    setState(() {
      _bookletState = state;
      _lastSyncedAt = lastSynced;
      _isLoading = false;
    });
  }

  Future<void> _handleSyncNow() async {
    if (_isSyncing) return;
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;

    setState(() => _isSyncing = true);
    try {
      final res = await _syncService.syncBookletsBidirectional(
        user.uid,
        companyId: user.companyId,
      );
      if (!mounted) return;
      setState(() {
        _bookletState = res.state;
        _lastSyncedAt = res.lastSyncedAt;
        _isSyncing = false;
        if (res.online) _didSyncOrChange = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.online
                ? 'SI booklets synced (${res.state.booklets.length} booklet${res.state.booklets.length == 1 ? '' : 's'}, ${res.state.totalRemainingPages} page${res.state.totalRemainingPages == 1 ? '' : 's'} remaining).'
                : 'You are currently offline. Local booklets remain available and will sync once online.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSyncing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to sync booklets: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _bookletState;
    final syncedToday = SiBookletStorageService.isSyncedOnSameDay(_lastSyncedAt);
    final hasPending = state?.hasPendingSync == true;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_didSyncOrChange);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('SI Booklet Settings'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).pop(_didSyncOrChange),
          ),
          actions: [
            IconButton(
              tooltip: 'Sync Booklets',
              onPressed: _isSyncing ? null : _handleSyncNow,
              icon: _isSyncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync),
            ),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _handleSyncNow,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _buildSyncHeaderCard(
                      state: state,
                      syncedToday: syncedToday,
                      hasPending: hasPending,
                    ),
                    const SizedBox(height: 16),
                    if (state == null || !state.hasBooklets)
                      _buildEmptyState()
                    else ...[
                      Row(
                        children: [
                          Text(
                            'Assigned SI Booklets (${state.booklets.length})',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '${state.totalRemainingPages} page${state.totalRemainingPages == 1 ? '' : 's'} left',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.teal.shade800,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (final b in state.sortedBooklets) ...[
                        _BookletDetailCard(
                          booklet: b,
                          voids: state.recentVoids
                              .where(
                                (v) =>
                                    v.bookletId == b.id ||
                                    b.containsNumber(v.numericValue),
                              )
                              .toList(growable: false),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildSyncHeaderCard({
    required SalesmanSiBookletState? state,
    required bool syncedToday,
    required bool hasPending,
  }) {
    final Color statusBg;
    final Color statusFg;
    final IconData statusIcon;
    final String statusLabel;

    if (hasPending) {
      statusBg = Colors.amber.shade50;
      statusFg = Colors.amber.shade900;
      statusIcon = Icons.cloud_upload_outlined;
      statusLabel = 'Pending Sync — Tap Sync to push SI updates';
    } else if (syncedToday) {
      statusBg = Colors.teal.shade50;
      statusFg = Colors.teal.shade900;
      statusIcon = Icons.verified_outlined;
      statusLabel =
          'Synced Today • ${_timeFmt.format(_lastSyncedAt!.toLocal())}';
    } else {
      statusBg = Colors.orange.shade50;
      statusFg = Colors.orange.shade900;
      statusIcon = Icons.sync_problem_outlined;
      statusLabel = _lastSyncedAt != null
          ? 'Not Synced Today (Last: ${_dateTimeFmt.format(_lastSyncedAt!.toLocal())})'
          : 'Not Synced Yet — Tap Sync Booklets';
    }

    final nextSi = state?.nextAvailableFormatted;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF3E349A), Color(0xFF5A4FCF)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF3E349A).withValues(alpha: 0.22),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.menu_book_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'My Sales Invoice Booklets',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      nextSi != null
                          ? 'Next Available SI: $nextSi'
                          : (state?.hasBooklets == true
                              ? 'All active booklets exhausted'
                              : 'Issued by your Encoder on Web'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: statusBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(statusIcon, size: 17, color: statusFg),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    statusLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: statusFg,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF3E349A),
              padding: const EdgeInsets.symmetric(vertical: 11),
            ),
            onPressed: _isSyncing ? null : _handleSyncNow,
            icon: _isSyncing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync_rounded, size: 18),
            label: Text(
              _isSyncing ? 'Syncing Booklets...' : 'Sync Booklets Now',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        children: [
          Icon(
            Icons.menu_book_outlined,
            size: 48,
            color: Colors.grey.shade400,
          ),
          const SizedBox(height: 10),
          const Text(
            'No SI Booklets Assigned Yet',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            'Your Encoder adds SI booklets from the Web portal. Once added, tap "Sync Booklets Now" above to download them onto your device.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: Colors.grey.shade700,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _BookletDetailCard extends StatelessWidget {
  final SiBooklet booklet;
  final List<SiVoidEntry> voids;

  const _BookletDetailCard({
    required this.booklet,
    required this.voids,
  });

  @override
  Widget build(BuildContext context) {
    final voidedNumerics = voids.map((v) => v.numericValue).toSet();
    final skipped = booklet.releasedNumbers
        .where((n) => !voidedNumerics.contains(n) && booklet.containsNumber(n))
        .toList()
      ..sort();
    final progress = booklet.totalPages > 0
        ? (booklet.usedPages / booklet.totalPages).clamp(0.0, 1.0)
        : 0.0;

    final Color badgeBg;
    final Color badgeFg;
    final String badgeText;
    switch (booklet.status) {
      case SiBookletStatus.active:
        badgeBg = Colors.teal.shade50;
        badgeFg = Colors.teal.shade800;
        badgeText = 'Active';
        break;
      case SiBookletStatus.unused:
        badgeBg = Colors.indigo.shade50;
        badgeFg = Colors.indigo.shade800;
        badgeText = 'Unused';
        break;
      case SiBookletStatus.retrieved:
        badgeBg = Colors.blueGrey.shade100;
        badgeFg = Colors.blueGrey.shade800;
        badgeText = 'Retrieved';
        break;
      case SiBookletStatus.exhausted:
        badgeBg = Colors.grey.shade200;
        badgeFg = Colors.grey.shade700;
        badgeText = 'Exhausted';
        break;
    }

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    booklet.rangeLabel,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1F1A4B),
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badgeText,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: badgeFg,
                    ),
                  ),
                ),
              ],
            ),
            if (booklet.canAutoAllocate) ...[
              const SizedBox(height: 4),
              Text(
                'Next Sequential SI: ${booklet.formatValue(booklet.nextNumber)}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.teal.shade800,
                ),
              ),
            ],
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 7,
                backgroundColor: Colors.grey.shade200,
                valueColor: AlwaysStoppedAnimation<Color>(
                  booklet.isExhausted
                      ? Colors.grey.shade500
                      : const Color(0xFF4A3FB5),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _StatCell(
                  label: 'Used',
                  value: '${booklet.usedPages}',
                  color: Colors.indigo.shade800,
                ),
                _StatCell(
                  label: 'Remaining',
                  value: '${booklet.remainingPages}',
                  color: Colors.teal.shade800,
                ),
                _StatCell(
                  label: 'Skipped',
                  value: '${skipped.length}',
                  color: skipped.isNotEmpty
                      ? Colors.amber.shade900
                      : Colors.grey.shade600,
                ),
                _StatCell(
                  label: 'Voided',
                  value: '${voids.length}',
                  color: voids.isNotEmpty
                      ? Colors.red.shade700
                      : Colors.grey.shade600,
                ),
              ],
            ),
            if (skipped.isNotEmpty) ...[
              const SizedBox(height: 10),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 4),
                dense: true,
                title: Text(
                  'Skipped / Available Gaps (${skipped.length})',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.amber.shade900,
                  ),
                ),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final n in skipped)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.amber.shade50,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.amber.shade300),
                            ),
                            child: Text(
                              booklet.formatValue(n),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.amber.shade900,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            if (voids.isNotEmpty) ...[
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 4),
                dense: true,
                title: Text(
                  'Voided SI Numbers (${voids.length})',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.red.shade800,
                  ),
                ),
                children: [
                  for (final v in voids)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          Icon(
                            Icons.block,
                            size: 14,
                            color: Colors.red.shade700,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            v.siNumber,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: Colors.red.shade900,
                            ),
                          ),
                          if (v.reason != null && v.reason!.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '— ${v.reason}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.grey.shade700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatCell extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatCell({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade600,
            ),
          ),
        ],
      ),
    );
  }
}

