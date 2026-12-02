import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';

/// Resolves the owning [SalesRoute.routeId] for [transaction] from [salesmanRoutes].
String? _findRouteIdForTransaction(
  List<SalesRoute> salesmanRoutes,
  RouteTransaction transaction,
) {
  for (final r in salesmanRoutes) {
    if (r.transactions.any((t) => t.transactionId == transaction.transactionId)) {
      return r.routeId;
    }
  }
  final sameDate = salesmanRoutes.where((r) => r.date == transaction.routeDate);
  if (sameDate.isNotEmpty) return sameDate.first.routeId;
  return transaction.uploadedRouteId;
}

/// Opens a confirmation dialog for an Encoder/Superuser to **Remove SI Number(s)**
/// from [targetTransaction] without cascading to other transactions, releasing
/// the SI number(s) back to the salesman's booklet(s).
Future<RouteTransaction?> showEncoderRemoveSiDialog(
  BuildContext context, {
  required AppUser salesman,
  required AppUser actor,
  required List<SalesRoute> salesmanRoutes,
  required RouteTransaction targetTransaction,
}) {
  return showDialog<RouteTransaction?>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _RemoveSiDialog(
      salesman: salesman,
      actor: actor,
      salesmanRoutes: salesmanRoutes,
      targetTransaction: targetTransaction,
    ),
  );
}

/// Opens a manual SI assignment/adjustment dialog for an Encoder/Superuser to
/// pick a starting SI (auto-filling consecutive pages) or override each page
/// individually based on the salesman's available booklets.
Future<RouteTransaction?> showEncoderAdjustSiDialog(
  BuildContext context, {
  required AppUser salesman,
  required AppUser actor,
  required List<SalesRoute> salesmanRoutes,
  required RouteTransaction targetTransaction,
}) {
  return showDialog<RouteTransaction?>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ManualAdjustSiDialog(
      salesman: salesman,
      actor: actor,
      salesmanRoutes: salesmanRoutes,
      targetTransaction: targetTransaction,
    ),
  );
}

class _RemoveSiDialog extends StatefulWidget {
  final AppUser salesman;
  final AppUser actor;
  final List<SalesRoute> salesmanRoutes;
  final RouteTransaction targetTransaction;

  const _RemoveSiDialog({
    required this.salesman,
    required this.actor,
    required this.salesmanRoutes,
    required this.targetTransaction,
  });

  @override
  State<_RemoveSiDialog> createState() => _RemoveSiDialogState();
}

class _RemoveSiDialogState extends State<_RemoveSiDialog> {
  final FirestoreService _firestore = FirestoreService();

  bool _isLoading = true;
  bool _isApplying = false;
  String? _error;
  EncoderSiOverwriteResult? _preview;

  String get _salesmanLabel {
    final name = widget.salesman.name?.trim();
    if (name != null && name.isNotEmpty) return name;
    return widget.salesman.email;
  }

  String? get _companyId =>
      widget.salesman.companyId ?? widget.actor.companyId;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final state = await _firestore.getSalesmanSiBooklets(
        widget.salesman.uid,
        fallbackCompanyId: _companyId,
      );
      final preview = SiSeriesEngine.removeSiFromTransaction(
        state: state,
        transaction: widget.targetTransaction,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Bad state: ', '');
        _isLoading = false;
      });
    }
  }

  Future<void> _confirmRemove() async {
    final preview = _preview;
    if (_isApplying || preview == null) return;
    final routeId = _findRouteIdForTransaction(
      widget.salesmanRoutes,
      widget.targetTransaction,
    );
    if (routeId == null || routeId.isEmpty) {
      setState(() {
        _error = 'Unable to locate the route document for this transaction.';
      });
      return;
    }

    setState(() {
      _isApplying = true;
      _error = null;
    });

    try {
      await _firestore.applyEncoderSiOverwrite(
        salesmanId: widget.salesman.uid,
        salesmanName: _salesmanLabel,
        companyId: _companyId,
        routeId: routeId,
        result: preview,
      );
      if (!mounted) return;
      Navigator.pop(context, preview.updatedTransaction);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to remove SI number: $e';
        _isApplying = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final currentSummary =
        widget.targetTransaction.formattedSiSeriesSummary.isEmpty
            ? 'None'
            : widget.targetTransaction.formattedSiSeriesSummary;

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.link_off_rounded, color: Colors.orange.shade800),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Remove SI Number?',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: _isLoading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator()),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${widget.targetTransaction.customerName}  •  ${widget.targetTransaction.invoiceCode}',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_error != null)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.red.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (preview != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Current SI Series: $currentSummary',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: Colors.orange.shade900,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '• All assigned SI numbers (${preview.releasedSiNumbers.join(', ')}) will be removed from this transaction and released back to the booklet.\n'
                            '• Other transactions will NOT be shifted.\n'
                            '• Existing voided SI audit entries (if any) will remain intact.',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: Colors.grey.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.teal.shade50,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'After removal — Next auto SI: '
                        '${preview.updatedState.nextAvailableFormatted ?? 'None / Retrieved'}'
                        '${preview.updatedState.totalReleasedNumbers > 0 ? '  •  Released gaps: ${preview.updatedState.totalReleasedNumbers}' : ''}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.teal.shade900,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: _isApplying ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.orange.shade800,
            foregroundColor: Colors.white,
          ),
          onPressed: (_isLoading || _isApplying || preview == null)
              ? null
              : _confirmRemove,
          icon: _isApplying
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.link_off_rounded, size: 18),
          label: Text(_isApplying ? 'Removing...' : 'Remove SI Number'),
        ),
      ],
    );
  }
}

class _ManualAdjustSiDialog extends StatefulWidget {
  final AppUser salesman;
  final AppUser actor;
  final List<SalesRoute> salesmanRoutes;
  final RouteTransaction targetTransaction;

  const _ManualAdjustSiDialog({
    required this.salesman,
    required this.actor,
    required this.salesmanRoutes,
    required this.targetTransaction,
  });

  @override
  State<_ManualAdjustSiDialog> createState() => _ManualAdjustSiDialogState();
}

class _ManualAdjustSiDialogState extends State<_ManualAdjustSiDialog> {
  final FirestoreService _firestore = FirestoreService();

  bool _isLoading = true;
  bool _isApplying = false;
  String? _error;

  SalesmanSiBookletState? _bookletState;
  List<AvailableSiOption> _options = const [];
  late List<String?> _selectedPages;
  String? _quickStartSi;

  int get _pageCount =>
      widget.targetTransaction.pageCount > 0 ? widget.targetTransaction.pageCount : 1;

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
    _selectedPages = List<String?>.generate(
      _pageCount,
      (i) => i < widget.targetTransaction.pageSiNumbers.length
          ? widget.targetTransaction.pageSiNumbers[i]
          : null,
    );
    _quickStartSi = _selectedPages.first;
    _loadState();
  }

  Future<void> _loadState() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final state = await _firestore.getSalesmanSiBooklets(
        widget.salesman.uid,
        fallbackCompanyId: _companyId,
      );
      final opts = SiSeriesEngine.getAvailableSiOptions(
        state: state,
        targetTransaction: widget.targetTransaction,
        allSalesmanTransactions: _allScopedTransactions,
      );
      if (!mounted) return;
      final availableSet = opts.map((o) => o.formatted).toSet();
      for (var i = 0; i < _selectedPages.length; i++) {
        final cur = _selectedPages[i]?.trim();
        if (cur != null && cur.isNotEmpty && !availableSet.contains(cur)) {
          _selectedPages[i] = null;
        }
      }
      setState(() {
        _bookletState = state;
        _options = opts;
        _quickStartSi = availableSet.contains(_quickStartSi) ? _quickStartSi : null;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to load booklet options: $e';
        _isLoading = false;
      });
    }
  }

  /// Auto-fills all pages starting from the picked [startFormatted] option using
  /// consecutive available options in [_options].
  void _applyQuickStart(String? startFormatted) {
    setState(() {
      _quickStartSi = startFormatted;
      _error = null;
      if (startFormatted == null || startFormatted.isEmpty) {
        return;
      }
      final startIdx = _options.indexWhere((o) => o.formatted == startFormatted);
      if (startIdx < 0) return;

      final nextPages = List<String?>.filled(_pageCount, null);
      for (var p = 0; p < _pageCount; p++) {
        final optIdx = startIdx + p;
        if (optIdx < _options.length) {
          nextPages[p] = _options[optIdx].formatted;
        }
      }
      _selectedPages = nextPages;
    });
  }

  EncoderSiOverwriteResult? _tryComputePreview() {
    final state = _bookletState;
    if (state == null) return null;
    try {
      return SiSeriesEngine.adjustTransactionSiManually(
        state: state,
        transaction: widget.targetTransaction,
        newPageSiNumbers: _selectedPages,
        allSalesmanTransactions: _allScopedTransactions,
      );
    } catch (_) {
      return null;
    }
  }

  String? _validateSelection() {
    final state = _bookletState;
    if (state == null) return 'Booklet state not loaded.';
    try {
      SiSeriesEngine.adjustTransactionSiManually(
        state: state,
        transaction: widget.targetTransaction,
        newPageSiNumbers: _selectedPages,
        allSalesmanTransactions: _allScopedTransactions,
      );
      return null;
    } catch (e) {
      return e
          .toString()
          .replaceFirst('Bad state: ', '')
          .replaceFirst('FormatException: ', '');
    }
  }

  Future<void> _applyAdjustment() async {
    if (_isApplying || _bookletState == null) return;
    final routeId = _findRouteIdForTransaction(
      widget.salesmanRoutes,
      widget.targetTransaction,
    );
    if (routeId == null || routeId.isEmpty) {
      setState(() {
        _error = 'Unable to locate the route document for this transaction.';
      });
      return;
    }

    EncoderSiOverwriteResult result;
    try {
      result = SiSeriesEngine.adjustTransactionSiManually(
        state: _bookletState!,
        transaction: widget.targetTransaction,
        newPageSiNumbers: _selectedPages,
        allSalesmanTransactions: _allScopedTransactions,
      );
    } catch (e) {
      setState(() {
        _error = e
            .toString()
            .replaceFirst('Bad state: ', '')
            .replaceFirst('FormatException: ', '');
      });
      return;
    }

    setState(() {
      _isApplying = true;
      _error = null;
    });

    try {
      await _firestore.applyEncoderSiOverwrite(
        salesmanId: widget.salesman.uid,
        salesmanName: _salesmanLabel,
        companyId: _companyId,
        routeId: routeId,
        result: result,
      );
      if (!mounted) return;
      Navigator.pop(context, result.updatedTransaction);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to save SI adjustment: $e';
        _isApplying = false;
      });
    }
  }

  String _optionLabel(AvailableSiOption opt) {
    final tags = <String>[];
    if (opt.isCurrentlyAssignedToTarget) tags.add('Current');
    if (opt.isReleasedGap) tags.add('Released');
    if (opt.isFromRetrievedBooklet) tags.add('Retrieved booklet');
    final suffix = tags.isEmpty ? '' : ' (${tags.join(', ')})';
    return '${opt.formatted}  [${opt.bookletRangeLabel}]$suffix';
  }

  @override
  Widget build(BuildContext context) {
    final validationError = _isLoading ? null : _validateSelection();
    final preview = _isLoading ? null : _tryComputePreview();
    final oldSummary =
        widget.targetTransaction.formattedSiSeriesSummary.isEmpty
            ? 'Unassigned'
            : widget.targetTransaction.formattedSiSeriesSummary;
    final newSummary = preview == null
        ? '—'
        : (preview.updatedTransaction.formattedSiSeriesSummary.isEmpty
            ? 'Unassigned'
            : preview.updatedTransaction.formattedSiSeriesSummary);

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.edit_note_rounded, color: Colors.teal.shade700),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Adjust SI Number Manually',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: _isLoading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${widget.targetTransaction.customerName}  •  ${widget.targetTransaction.invoiceCode}  ($_pageCount page${_pageCount == 1 ? '' : 's'})',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Salesman: $_salesmanLabel  •  Current SI: $oldSummary',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_options.isEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.amber.shade300),
                        ),
                        child: Text(
                          'No available SI numbers found in this salesman\'s booklets. '
                          'Add a new booklet in Manage SI Booklets first.',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      )
                    else ...[
                      if (_pageCount > 1) ...[
                        DropdownButtonFormField<String?>(
                          key: ValueKey('quick_$_quickStartSi'),
                          initialValue: _quickStartSi,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Quick Fill from Starting SI',
                            helperText:
                                'Auto-fills consecutive available SI numbers across all pages. You can override individual pages below.',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text('— Select starting SI to auto-fill —'),
                            ),
                            for (final opt in _options)
                              DropdownMenuItem<String?>(
                                value: opt.formatted,
                                child: Text(
                                  _optionLabel(opt),
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ),
                          ],
                          onChanged: _isApplying ? null : _applyQuickStart,
                        ),
                        const SizedBox(height: 14),
                      ],
                      Text(
                        _pageCount > 1
                            ? 'Per-Page SI Assignment:'
                            : 'Select SI Number:',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (var i = 0; i < _pageCount; i++) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 64,
                                child: Text(
                                  'Page ${i + 1}',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: DropdownButtonFormField<String?>(
                                  key: ValueKey('page_${i}_${_selectedPages[i]}'),
                                  initialValue: _selectedPages[i],
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 10,
                                    ),
                                  ),
                                  items: [
                                    const DropdownMenuItem<String?>(
                                      value: null,
                                      child: Text(
                                        'Unassigned (No SI)',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: Colors.black54,
                                        ),
                                      ),
                                    ),
                                    for (final opt in _options)
                                      DropdownMenuItem<String?>(
                                        value: opt.formatted,
                                        child: Text(
                                          _optionLabel(opt),
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12.5),
                                        ),
                                      ),
                                  ],
                                  onChanged: _isApplying
                                      ? null
                                      : (val) {
                                          setState(() {
                                            _selectedPages[i] = val;
                                            _error = null;
                                          });
                                        },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                    if (_error != null || validationError != null) ...[
                      const SizedBox(height: 4),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: Text(
                          _error ?? validationError!,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.red.shade900,
                          ),
                        ),
                      ),
                    ],
                    if (preview != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.teal.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.teal.shade200),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'SI Summary: $oldSummary  →  $newSummary',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.teal.shade900,
                              ),
                            ),
                            if (preview.releasedSiNumbers.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                'Released back to booklet: ${preview.releasedSiNumbers.join(', ')}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.teal.shade800,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _isApplying ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: (_isLoading ||
                  _isApplying ||
                  preview == null ||
                  validationError != null)
              ? null
              : _applyAdjustment,
          icon: _isApplying
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.check, size: 18),
          label: Text(_isApplying ? 'Saving...' : 'Save SI Assignment'),
        ),
      ],
    );
  }
}

