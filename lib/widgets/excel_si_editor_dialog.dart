import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/excel_si_editor_service.dart';
import 'package:compact_sales_monitoring/services/file_picker_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';

/// Opens the **Edit SI via Excel** dialog for Admin, Superuser, and Encoder
/// users on single-date or ranged-date transactions:
/// 1. Download a pre-filled `.xlsx` worksheet containing every transaction in
///    the active salesman's selected date or date range.
/// 2. Edit the `New SI No.` column in Excel (blank = unchanged, `CLEAR` = remove).
/// 3. Upload back for swap-safe validation, live diff preview, and atomic save.
///
/// Returns `true` if changes were applied to Firestore.
Future<bool> showExcelSiEditorDialog(
  BuildContext context, {
  required AppUser salesman,
  required List<RouteTransaction> scopedTransactions,
  required String dateRangeLabel,
  String? companyId,
}) async {
  final res = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ExcelSiEditorDialog(
      salesman: salesman,
      scopedTransactions: scopedTransactions,
      dateRangeLabel: dateRangeLabel,
      companyId: companyId,
    ),
  );
  return res == true;
}

class _ExcelSiEditorDialog extends StatefulWidget {
  final AppUser salesman;
  final List<RouteTransaction> scopedTransactions;
  final String dateRangeLabel;
  final String? companyId;

  const _ExcelSiEditorDialog({
    required this.salesman,
    required this.scopedTransactions,
    required this.dateRangeLabel,
    this.companyId,
  });

  @override
  State<_ExcelSiEditorDialog> createState() => _ExcelSiEditorDialogState();
}

class _ExcelSiEditorDialogState extends State<_ExcelSiEditorDialog> {
  final FirestoreService _firestore = FirestoreService();

  bool _isBootstrapping = true;
  bool _isParsing = false;
  bool _isSaving = false;
  String? _statusError;

  SalesmanSiBookletState? _bookletState;
  List<RouteTransaction> _allSalesmanTxs = const [];
  String? _selectedFileName;
  ExcelSiEditParseResult? _parseResult;

  String get _effectiveCompanyId {
    final c = widget.companyId?.trim() ?? '';
    if (c.isNotEmpty) return c;
    return widget.salesman.companyId?.trim() ?? '';
  }

  String get _salesmanLabel {
    final n = widget.salesman.name?.trim();
    return (n != null && n.isNotEmpty) ? n : widget.salesman.email;
  }

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    setState(() {
      _isBootstrapping = true;
      _statusError = null;
    });
    try {
      final results = await Future.wait<dynamic>([
        _firestore.getSalesmanSiBooklets(
          widget.salesman.uid,
          fallbackCompanyId: _effectiveCompanyId,
        ),
        _firestore.loadAllTransactionsByRouteForSalesman(widget.salesman.uid),
      ]);
      if (!mounted) return;
      final booklets = results[0] as SalesmanSiBookletState;
      final txByRoute = results[1] as Map<String, List<RouteTransaction>>;
      setState(() {
        _bookletState = booklets;
        _allSalesmanTxs = txByRoute.values.expand((l) => l).toList();
        _isBootstrapping = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusError = 'Failed to load salesman booklets / transactions: $e';
        _isBootstrapping = false;
      });
    }
  }

  void _handleDownloadWorksheet() {
    if (!kIsWeb) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Excel download is available on the Web portal.'),
        ),
      );
      return;
    }
    try {
      final bytes = ExcelSiEditorService.buildSiEditorWorkbookBytes(
        salesmanLabel: _salesmanLabel,
        salesmanCode: widget.salesman.displaySalesmanCode,
        dateRangeLabel: widget.dateRangeLabel,
        transactions: widget.scopedTransactions,
        bookletState: _bookletState,
      );
      final safeCode = widget.salesman.displaySalesmanCode
          .replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
      downloadFile('si_editor_$safeCode.xlsx', bytes);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to generate worksheet: $e')),
      );
    }
  }

  Future<void> _handlePickAndParse() async {
    if (_isParsing || _isSaving) return;
    PickedFileData? picked;
    try {
      picked = await pickSpreadsheetFile();
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusError = 'Unable to pick file: $e');
      return;
    }
    if (picked == null || !mounted) return;

    setState(() {
      _isParsing = true;
      _statusError = null;
      _selectedFileName = picked!.name;
      _parseResult = null;
    });

    try {
      final parsed = ExcelSiEditorService.parseSiEditorBytes(
        bytes: picked.bytes,
        fileName: picked.name,
        scopedTransactions: widget.scopedTransactions,
        allSalesmanTransactions: _allSalesmanTxs,
        bookletState: _bookletState,
      );
      if (!mounted) return;
      setState(() {
        _parseResult = parsed;
        _isParsing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusError = 'Failed to parse "${picked!.name}": $e';
        _isParsing = false;
      });
    }
  }

  Future<void> _handleApplyChanges() async {
    final res = _parseResult;
    if (res == null || !res.hasChanges || _isSaving) return;

    setState(() {
      _isSaving = true;
      _statusError = null;
    });

    try {
      await _firestore.importTransactionsAtomic(
        salesman: widget.salesman,
        transactions: const [],
        siOverrideTransactions:
            res.changes.map((c) => c.updatedTransaction).toList(),
        updatedBookletState: res.updatedBookletState,
        companyId: _effectiveCompanyId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusError = 'Failed to apply SI updates: $e';
        _isSaving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final res = _parseResult;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860, maxHeight: 740),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
              decoration: BoxDecoration(
                color: Colors.deepPurple.shade50,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(16)),
                border: Border(
                  bottom: BorderSide(color: Colors.deepPurple.shade100),
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 20,
                    backgroundColor: Colors.deepPurple.shade700,
                    child: const Icon(
                      Icons.grid_on_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Edit SI Numbers via Excel',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$_salesmanLabel (${widget.salesman.displaySalesmanCode})  •  ${widget.dateRangeLabel}  •  ${widget.scopedTransactions.length} invoice(s)',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.grey.shade700,
                            fontWeight: FontWeight.w500,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed:
                        _isSaving ? null : () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),

            // Action strip
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: (_isBootstrapping || _isSaving)
                        ? null
                        : _handleDownloadWorksheet,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('1. Download SI Worksheet (.xlsx)'),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.deepPurple.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (_isBootstrapping || _isParsing || _isSaving)
                        ? null
                        : _handlePickAndParse,
                    icon: _isParsing
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.upload_file_rounded, size: 18),
                    label: Text(
                      _selectedFileName == null
                          ? '2. Upload Edited Excel / CSV'
                          : 'Choose Another File',
                    ),
                  ),
                  if (_selectedFileName != null)
                    Chip(
                      avatar: const Icon(Icons.description_outlined, size: 16),
                      label: Text(
                        _selectedFileName!,
                        style: const TextStyle(fontSize: 12),
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ),

            // Body
            Expanded(
              child: _isBootstrapping
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_statusError != null) ...[
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.red.shade50,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.red.shade200),
                              ),
                              child: Text(
                                _statusError!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.red.shade900,
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          if (res == null)
                            _buildInstructions()
                          else
                            _buildPreview(res),
                        ],
                      ),
                    ),
            ),

            // Footer
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                borderRadius:
                    const BorderRadius.vertical(bottom: Radius.circular(16)),
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      res == null
                          ? 'Leave "New SI No." blank to keep unchanged, or type CLEAR to remove an SI.'
                          : res.hasChanges
                              ? '${res.changes.length} SI change(s) ready to apply (${res.updatedCount} updated, ${res.clearedCount} cleared).'
                              : 'No SI changes detected in uploaded file.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _isSaving
                        ? null
                        : () => Navigator.of(context).pop(false),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.teal.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (res != null &&
                            res.hasChanges &&
                            !_isSaving &&
                            !_isParsing)
                        ? _handleApplyChanges
                        : null,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_circle_outline, size: 18),
                    label: Text(
                      _isSaving
                          ? 'Applying...'
                          : (res != null && res.hasChanges
                              ? 'Apply ${res.changes.length} SI Change(s)'
                              : 'Apply Changes'),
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

  Widget _buildInstructions() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.blueGrey.shade50.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.blueGrey.shade100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline,
                  color: Colors.deepPurple.shade700, size: 20),
              const SizedBox(width: 8),
              const Text(
                'How Excel SI Editing Works (Single or Ranged Dates)',
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            '1. Click "Download SI Worksheet (.xlsx)" to export every invoice in the current date or date range along with its page count and current SI.\n'
            '2. Fill the "New SI No." column only on rows you want to update (leave blank to keep unchanged, or type CLEAR to remove SI).\n'
            '3. For multi-page invoices, enter comma-separated numbers or a range (e.g. 168886,168887 or 168886-887).\n'
            '4. Upload the edited sheet to review every Old SI → New SI diff (swapping/shifting SIs across rows is supported cleanly) and apply atomically.',
            style: TextStyle(fontSize: 12.5, height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview(ExcelSiEditParseResult res) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _Pill(
              label: 'Updated',
              value: '${res.updatedCount}',
              color: Colors.deepPurple.shade700,
              filled: true,
            ),
            if (res.clearedCount > 0)
              _Pill(
                label: 'Cleared',
                value: '${res.clearedCount}',
                color: Colors.orange.shade800,
              ),
            _Pill(
              label: 'Unchanged',
              value: '${res.unchangedCount}',
              color: Colors.blueGrey.shade700,
            ),
            if (res.errors.isNotEmpty)
              _Pill(
                label: 'Issues',
                value: '${res.errors.length}',
                color: Colors.red.shade700,
              ),
          ],
        ),
        if (res.errors.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.red.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.red.shade200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${res.errors.length} Validation Issue(s) (excluded from save)',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: Colors.red.shade900,
                  ),
                ),
                const SizedBox(height: 6),
                for (final err in res.errors.take(25))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      '• Row ${err.rowNumber}${err.invoiceCode != null ? ' (${err.invoiceCode})' : ''}: ${err.message}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.red.shade900,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (res.changes.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'SI Changes Preview (${res.changes.length})',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.grey.shade300),
            ),
            child: Column(
              children: [
                for (var i = 0; i < res.changes.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  ListTile(
                    dense: true,
                    leading: Icon(
                      res.changes[i].isRemoval
                          ? Icons.remove_circle_outline
                          : Icons.swap_horiz_rounded,
                      color: res.changes[i].isRemoval
                          ? Colors.orange.shade800
                          : Colors.deepPurple.shade700,
                      size: 19,
                    ),
                    title: Text(
                      '${res.changes[i].originalTransaction.invoiceCode} — ${res.changes[i].originalTransaction.customerName}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: Text(
                      'Date: ${res.changes[i].originalTransaction.routeDate}  •  ${res.changes[i].originalTransaction.pageCount} page(s)',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing: Text(
                      '${res.changes[i].previousSiSummary.isEmpty ? 'UNASSIGNED' : res.changes[i].previousSiSummary}  →  ${res.changes[i].newSiSummary}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: res.changes[i].isRemoval
                            ? Colors.orange.shade900
                            : Colors.deepPurple.shade800,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final bool filled;

  const _Pill({
    required this.label,
    required this.value,
    required this.color,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: filled ? Colors.white : color,
        ),
      ),
    );
  }
}

