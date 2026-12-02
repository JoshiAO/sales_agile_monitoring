import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';

/// Opens a full-featured Bulk SI Re-Sequencing modal for Encoders & Superusers:
/// - Lists all [transactions] sorted from **oldest to newest**.
/// - Pick a Starting SI Number for the oldest transaction to auto-fill every
///   following transaction sequentially across the salesman's booklets.
/// - Add/remove per-page voids on any transaction (live cascading forward/back).
/// - Optionally exclude individual transactions (No SI).
///
/// Returns `true` if changes were saved to Firestore.
Future<bool> showEncoderBulkSiDialog(
  BuildContext context, {
  required AppUser salesman,
  required AppUser actor,
  required List<SalesRoute> salesmanRoutes,
  required List<RouteTransaction> transactions,
  required String dateRangeLabel,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _EncoderBulkSiDialog(
      salesman: salesman,
      actor: actor,
      salesmanRoutes: salesmanRoutes,
      transactions: transactions,
      dateRangeLabel: dateRangeLabel,
    ),
  );
  return result == true;
}

class _EncoderBulkSiDialog extends StatefulWidget {
  final AppUser salesman;
  final AppUser actor;
  final List<SalesRoute> salesmanRoutes;
  final List<RouteTransaction> transactions;
  final String dateRangeLabel;

  const _EncoderBulkSiDialog({
    required this.salesman,
    required this.actor,
    required this.salesmanRoutes,
    required this.transactions,
    required this.dateRangeLabel,
  });

  @override
  State<_EncoderBulkSiDialog> createState() => _EncoderBulkSiDialogState();
}

class _EncoderBulkSiDialogState extends State<_EncoderBulkSiDialog> {
  static final DateFormat _dateTimeFmt = DateFormat('MMM d, h:mm a');
  final FirestoreService _firestore = FirestoreService();

  late List<RouteTransaction> _orderedTxs;
  SalesmanSiBookletState? _bookletState;
  List<AvailableSiOption> _startOptions = const [];

  int? _startingSiNumeric;
  final Set<String> _skippedTxIds = <String>{};
  final Map<String, List<BulkVoidSpec>> _voidsByTxId = {};
  int _voidSpecCounter = 0;

  BulkSiPreviewResult? _preview;
  bool _isLoading = true;
  bool _isSaving = false;
  String? _error;

  String get _salesmanLabel {
    final name = widget.salesman.name?.trim();
    if (name != null && name.isNotEmpty) return name;
    return widget.salesman.email;
  }

  String? get _companyId =>
      widget.salesman.companyId ?? widget.actor.companyId;

  List<RouteTransaction> get _allScopedTransactions =>
      widget.salesmanRoutes.expand((r) => r.transactions).toList();

  @override
  void initState() {
    super.initState();
    _orderedTxs = SiSeriesEngine.sortTransactionsOldestFirst(widget.transactions);
    _seedInitialVoidsFromTransactions();
    _loadBookletState();
  }

  void _seedInitialVoidsFromTransactions() {
    _voidsByTxId.clear();
    _skippedTxIds.clear();
    for (final tx in _orderedTxs) {
      if (tx.voidedSiEntries.isNotEmpty) {
        final sortedVoids = List<SiVoidEntry>.from(tx.voidedSiEntries)
          ..sort((a, b) => a.numericValue.compareTo(b.numericValue));
        _voidsByTxId[tx.transactionId] = sortedVoids.map((v) {
          _voidSpecCounter++;
          return BulkVoidSpec(
            id: 'init_$_voidSpecCounter',
            pageNo: v.pageNo,
            reason: v.reason,
            voidedAt: v.voidedAt,
            voidedBy: v.voidedBy,
            voidedByRole: v.voidedByRole,
            voidedByName: v.voidedByName,
          );
        }).toList();
      }
    }
  }

  int? _resolveDefaultStartingSi(
    SalesmanSiBookletState state,
    List<AvailableSiOption> options,
  ) {
    final optionNumerics = options.map((o) => o.numeric).toSet();

    // 1. Prefer the smallest SI currently assigned or voided on the oldest transaction.
    for (final tx in _orderedTxs) {
      final nums = <int>[];
      for (final raw in tx.pageSiNumbers) {
        final n = int.tryParse(raw?.trim() ?? '');
        if (n != null && optionNumerics.contains(n)) nums.add(n);
      }
      for (final v in tx.voidedSiEntries) {
        if (v.siNumber.trim().isNotEmpty && optionNumerics.contains(v.numericValue)) {
          nums.add(v.numericValue);
        }
      }
      if (nums.isNotEmpty) {
        nums.sort();
        return nums.first;
      }
    }

    // 2. Otherwise default to the salesman's next active SI number.
    final nextAuto = state.nextActiveBooklet?.nextNumber;
    if (nextAuto != null && optionNumerics.contains(nextAuto)) {
      return nextAuto;
    }

    // 3. Fallback to the first available option if any.
    return options.isNotEmpty ? options.first.numeric : null;
  }

  Future<void> _loadBookletState() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final state = await _firestore.getSalesmanSiBooklets(
        widget.salesman.uid,
        fallbackCompanyId: _companyId,
      );
      final options = SiSeriesEngine.getBulkStartingSiOptions(
        state: state,
        batchTransactions: _orderedTxs,
        allSalesmanTransactions: _allScopedTransactions,
      );
      if (!mounted) return;
      _bookletState = state;
      _startOptions = options;
      _startingSiNumeric = _resolveDefaultStartingSi(state, options);
      _recomputePreview();
      setState(() => _isLoading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to load booklet state: $e';
        _isLoading = false;
      });
    }
  }

  void _recomputePreview() {
    final state = _bookletState;
    if (state == null) return;
    try {
      final preview = SiSeriesEngine.previewBulkReSequence(
        state: state,
        batchTransactions: _orderedTxs,
        allSalesmanTransactions: _allScopedTransactions,
        startingSiNumeric: _startingSiNumeric,
        skippedTransactionIds: _skippedTxIds,
        voidsByTransactionId: _voidsByTxId,
        actorUid: widget.actor.uid,
        actorName: widget.actor.name ?? widget.actor.email,
        actorRole: roleToString(widget.actor.role),
      );
      setState(() {
        _preview = preview;
        _error = null;
      });
    } catch (e) {
      setState(() {
        _preview = null;
        _error = e
            .toString()
            .replaceFirst('Bad state: ', '')
            .replaceFirst('FormatException: ', '');
      });
    }
  }

  void _handleReset() {
    if (_bookletState == null) return;
    _seedInitialVoidsFromTransactions();
    _startingSiNumeric = _resolveDefaultStartingSi(_bookletState!, _startOptions);
    _recomputePreview();
  }

  Future<void> _promptAddVoid({
    required RouteTransaction tx,
    required int pageNo,
    String? currentPreviewSi,
  }) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.block_rounded, color: Colors.red.shade700, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                currentPreviewSi != null
                    ? 'Void SI $currentPreviewSi (Page $pageNo)?'
                    : 'Add Void on Page $pageNo?',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${tx.customerName}  •  ${tx.invoiceCode}',
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                'Marks this sheet as VOID and automatically shifts Page $pageNo and all following transactions forward by 1.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                maxLength: 80,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Void Reason (Optional)',
                  hintText: 'e.g., Torn sheet, pen error, misprint',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogCtx, true),
            icon: const Icon(Icons.block, size: 16),
            label: const Text('Add Void'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();

    if (confirmed != true || !mounted) return;
    _voidSpecCounter++;
    final list = _voidsByTxId.putIfAbsent(tx.transactionId, () => []);
    list.add(
      BulkVoidSpec(
        id: 'new_$_voidSpecCounter',
        pageNo: pageNo,
        reason: reason.isEmpty ? null : reason,
        voidedBy: widget.actor.uid,
        voidedByName: widget.actor.name ?? widget.actor.email,
        voidedByRole: roleToString(widget.actor.role),
      ),
    );
    list.sort((a, b) => a.pageNo.compareTo(b.pageNo));
    _recomputePreview();
  }

  void _removeVoidAt(String txId, int indexInList) {
    final list = _voidsByTxId[txId];
    if (list == null || indexInList < 0 || indexInList >= list.length) return;
    list.removeAt(indexInList);
    if (list.isEmpty) {
      _voidsByTxId.remove(txId);
    }
    _recomputePreview();
  }

  Future<void> _saveBulkChanges() async {
    final preview = _preview;
    if (_isSaving || preview == null) return;

    setState(() {
      _isSaving = true;
      _error = null;
    });

    try {
      await _firestore.applyEncoderBulkSiEdit(
        salesmanId: widget.salesman.uid,
        salesmanName: _salesmanLabel,
        companyId: _companyId,
        affectedRoutes: widget.salesmanRoutes,
        preview: preview,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to save bulk SI changes: $e';
        _isSaving = false;
      });
    }
  }

  String _optionLabel(AvailableSiOption opt) {
    final tags = <String>[];
    if (opt.isCurrentlyAssignedToTarget) tags.add('In Current Batch');
    if (opt.isReleasedGap) tags.add('Released Gap');
    if (opt.isFromRetrievedBooklet) tags.add('Retrieved Booklet');
    final suffix = tags.isEmpty ? '' : ' (${tags.join(', ')})';
    return '${opt.formatted}  [${opt.bookletRangeLabel}]$suffix';
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = (size.width - 32).clamp(340.0, 900.0);
    final dialogHeight = (size.height * 0.88).clamp(420.0, 820.0);
    final preview = _preview;

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              color: const Color(0xFF0F766E),
              child: Row(
                children: [
                  const Icon(Icons.format_list_numbered_rounded, color: Colors.white),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Bulk Edit SI Numbers (Oldest → Newest)',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '$_salesmanLabel  •  ${widget.dateRangeLabel}  •  ${_orderedTxs.length} transaction(s)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: (_isLoading || _isSaving) ? null : _handleReset,
                    icon: const Icon(Icons.restart_alt, color: Colors.white, size: 18),
                    label: const Text(
                      'Reset',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _isSaving ? null : () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close, color: Colors.white),
                  ),
                ],
              ),
            ),

            // Top starting SI selector + summary strip
            if (!_isLoading && _bookletState != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                decoration: BoxDecoration(
                  color: Colors.teal.shade50.withValues(alpha: 0.55),
                  border: Border(bottom: BorderSide(color: Colors.teal.shade100)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_startOptions.isEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.amber.shade300),
                        ),
                        child: Text(
                          'No available SI numbers in this salesman\'s booklets. '
                          'Add a booklet in Manage SI Booklets first.',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<int?>(
                              key: ValueKey('bulk_start_$_startingSiNumeric'),
                              initialValue: _startingSiNumeric,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: 'Starting SI Number (Transaction #1 — Oldest)',
                                helperText:
                                    'All following transactions auto-fill sequentially across booklets. Click any page pill below to mark a void.',
                                filled: true,
                                fillColor: Colors.white,
                                border: const OutlineInputBorder(),
                                isDense: true,
                              ),
                              items: [
                                const DropdownMenuItem<int?>(
                                  value: null,
                                  child: Text(
                                    'Clear All SI Numbers (Unassign Batch)',
                                    style: TextStyle(
                                      color: Colors.deepOrange,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                for (final opt in _startOptions)
                                  DropdownMenuItem<int?>(
                                    value: opt.numeric,
                                    child: Text(
                                      _optionLabel(opt),
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                              ],
                              onChanged: _isSaving
                                  ? null
                                  : (val) {
                                      setState(() => _startingSiNumeric = val);
                                      _recomputePreview();
                                    },
                            ),
                          ),
                        ],
                      ),
                    if (preview != null) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          _MiniStat(
                            label: 'Will Update',
                            value: '${preview.changedTransactionsCount} / ${_orderedTxs.length}',
                            highlight: preview.changedTransactionsCount > 0,
                          ),
                          _MiniStat(
                            label: 'Voids in Batch',
                            value: '${preview.totalVoidsCount}',
                          ),
                          _MiniStat(
                            label: 'Next Auto SI After',
                            value: preview.updatedState.nextAvailableFormatted ??
                                'None / Exhausted',
                          ),
                          if (preview.releasedSiNumbers.isNotEmpty)
                            _MiniStat(
                              label: 'Released Back',
                              value: '${preview.releasedSiNumbers.length} SI(s)',
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

            if (_error != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                color: Colors.red.shade50,
                child: Row(
                  children: [
                    Icon(Icons.error_outline, size: 18, color: Colors.red.shade700),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.red.shade900,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            if (preview != null && preview.unassignedSlotsCount > 0 && _startingSiNumeric != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: Colors.orange.shade50,
                child: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        size: 18, color: Colors.orange.shade800),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Warning: Booklet series runs out before the end — '
                        '${preview.unassignedSlotsCount} page slot(s) will remain unassigned.',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.orange.shade900,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            // Body: list of transactions oldest -> newest
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : preview == null
                      ? Center(
                          child: Text(
                            _error ?? 'Unable to compute preview.',
                            style: TextStyle(color: Colors.grey.shade700),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(14),
                          itemCount: preview.rows.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, idx) {
                            return _buildRowCard(idx, preview.rows[idx]);
                          },
                        ),
            ),

            // Footer
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                border: Border(top: BorderSide(color: Colors.grey.shade300)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      preview != null && preview.releasedSiNumbers.isNotEmpty
                          ? 'Released back to booklet: ${preview.releasedSiNumbers.take(8).join(', ')}'
                              '${preview.releasedSiNumbers.length > 8 ? ' (+${preview.releasedSiNumbers.length - 8} more)' : ''}'
                          : 'Changes apply atomically to all modified transactions and booklets.',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton(
                    onPressed:
                        _isSaving ? null : () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: (_isLoading ||
                            _isSaving ||
                            preview == null ||
                            preview.changedTransactionsCount == 0)
                        ? null
                        : _saveBulkChanges,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.save_outlined, size: 18),
                    label: Text(
                      _isSaving
                          ? 'Saving...'
                          : 'Save All (${preview?.changedTransactionsCount ?? 0})',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRowCard(int index, BulkSiTransactionRowPreview row) {
    final before = row.before;
    final after = row.after;
    final pageCount = before.pageCount > 0 ? before.pageCount : 1;
    final beforeSummary = before.formattedSiSeriesSummary.isEmpty
        ? 'Unassigned'
        : before.formattedSiSeriesSummary;
    final afterSummary = after.formattedSiSeriesSummary.isEmpty
        ? (row.isSkipped ? 'Skipped (No SI)' : 'Unassigned')
        : after.formattedSiSeriesSummary;
    final txVoidSpecs = _voidsByTxId[before.transactionId] ?? const [];

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: row.isSkipped
          ? Colors.grey.shade100
          : (row.hasChanged
              ? Colors.teal.shade50.withValues(alpha: 0.25)
              : Colors.white),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: row.hasChanged ? Colors.teal.shade300 : Colors.grey.shade300,
          width: row.hasChanged ? 1.3 : 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top metadata row
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: index == 0
                        ? Colors.teal.shade700
                        : Colors.grey.shade200,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    index == 0 ? '#1 Oldest' : '#${index + 1}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: index == 0 ? Colors.white : Colors.grey.shade800,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        before.customerName.isEmpty
                            ? 'Unknown Customer'
                            : before.customerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: row.isSkipped ? Colors.grey.shade600 : null,
                        ),
                      ),
                      Text(
                        '${before.invoiceCode}  •  ${_dateTimeFmt.format(before.capturedAt.toLocal())}  •  $pageCount pg',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
                // Before -> After SI summary badge
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: row.hasChanged
                        ? Colors.teal.shade50
                        : Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: row.hasChanged
                          ? Colors.teal.shade300
                          : Colors.grey.shade300,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (row.hasChanged) ...[
                        Text(
                          beforeSummary,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.grey.shade600,
                            decoration: TextDecoration.lineThrough,
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 5),
                          child: Icon(Icons.arrow_forward, size: 13),
                        ),
                      ],
                      Text(
                        afterSummary,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: row.isSkipped
                              ? Colors.grey.shade600
                              : Colors.teal.shade900,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Tooltip(
                  message: row.isSkipped
                      ? 'Include in SI numbering'
                      : 'Skip (leave without SI number)',
                  child: Checkbox(
                    value: !row.isSkipped,
                    visualDensity: VisualDensity.compact,
                    onChanged: _isSaving
                        ? null
                        : (included) {
                            setState(() {
                              if (included == true) {
                                _skippedTxIds.remove(before.transactionId);
                              } else {
                                _skippedTxIds.add(before.transactionId);
                              }
                            });
                            _recomputePreview();
                          },
                  ),
                ),
              ],
            ),

            // Per-page pills + Void controls
            if (!row.isSkipped && _startingSiNumeric != null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (var p = 1; p <= pageCount; p++)
                    Builder(
                      builder: (_) {
                        final pageSi = after.siNumberForPage(p);
                        return Container(
                          padding: const EdgeInsets.only(
                            left: 8,
                            right: 4,
                            top: 3,
                            bottom: 3,
                          ),
                          decoration: BoxDecoration(
                            color: pageSi != null
                                ? Colors.white
                                : Colors.orange.shade50,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: pageSi != null
                                  ? Colors.teal.shade200
                                  : Colors.orange.shade300,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'P$p: ${pageSi ?? 'Exhausted'}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: pageSi != null
                                      ? Colors.grey.shade900
                                      : Colors.orange.shade900,
                                ),
                              ),
                              const SizedBox(width: 4),
                              InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: _isSaving
                                    ? null
                                    : () => _promptAddVoid(
                                          tx: before,
                                          pageNo: p,
                                          currentPreviewSi: pageSi,
                                        ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.red.shade50,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '+ Void',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.red.shade700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),

                  // Existing/added voids on this transaction with 1-click Undo
                  for (var vi = 0; vi < txVoidSpecs.length; vi++)
                    Builder(
                      builder: (_) {
                        final spec = txVoidSpecs[vi];
                        final resolvedVoid = vi < after.voidedSiEntries.length
                            ? after.voidedSiEntries[vi]
                            : null;
                        final labelSi = resolvedVoid?.siNumber ?? 'Void';
                        return InputChip(
                          visualDensity: VisualDensity.compact,
                          backgroundColor: Colors.red.shade50,
                          side: BorderSide(color: Colors.red.shade200),
                          avatar: Icon(
                            Icons.block,
                            size: 14,
                            color: Colors.red.shade700,
                          ),
                          label: Text(
                            'Voided $labelSi (P${spec.pageNo})'
                            '${spec.reason != null && spec.reason!.isNotEmpty ? ' · ${spec.reason}' : ''}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Colors.red.shade900,
                            ),
                          ),
                          deleteIconColor: Colors.red.shade700,
                          deleteButtonTooltipMessage: 'Remove Void',
                          onDeleted: _isSaving
                              ? null
                              : () => _removeVoidAt(before.transactionId, vi),
                        );
                      },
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

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;
  final bool highlight;

  const _MiniStat({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: highlight ? Colors.teal.shade700 : Colors.white,
        borderRadius: BorderRadius.circular(7),
        border: highlight ? null : Border.all(color: Colors.teal.shade200),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: 11.5,
              color: highlight ? Colors.white70 : Colors.grey.shade700,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              color: highlight ? Colors.white : Colors.teal.shade900,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
