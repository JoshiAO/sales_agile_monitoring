import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/file_picker_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/item_masterdata_service.dart';
import 'package:compact_sales_monitoring/services/si_line_config_service.dart';
import 'package:compact_sales_monitoring/services/transaction_import_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';

/// Opens the Web Excel/CSV Transaction Import dialog for [salesman].
/// Returns the number of imported invoices if committed, or `null` if cancelled.
Future<int?> showTransactionImportDialog({
  required BuildContext context,
  required AppUser salesman,
  required String defaultRouteDate,
  String? companyId,
  String? actorUid,
  String? actorName,
}) {
  return showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _TransactionImportDialog(
      salesman: salesman,
      defaultRouteDate: defaultRouteDate,
      companyId: companyId,
      actorUid: actorUid,
      actorName: actorName,
    ),
  );
}

class _TransactionImportDialog extends StatefulWidget {
  final AppUser salesman;
  final String defaultRouteDate;
  final String? companyId;
  final String? actorUid;
  final String? actorName;

  const _TransactionImportDialog({
    required this.salesman,
    required this.defaultRouteDate,
    this.companyId,
    this.actorUid,
    this.actorName,
  });

  @override
  State<_TransactionImportDialog> createState() =>
      _TransactionImportDialogState();
}

class _TransactionImportDialogState extends State<_TransactionImportDialog> {
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00');

  final FirestoreService _firestore = FirestoreService();
  final ItemMasterdataService _masterdataService = ItemMasterdataService();

  bool _isBootstrapping = true;
  bool _isParsingFile = false;
  bool _isCommitting = false;
  String? _statusError;

  ItemMasterdata? _itemMasterdata;
  SalesmanSiBookletState? _bookletState;
  int _linesPerPage = 9;

  String? _selectedFileName;
  Uint8List? _selectedFileBytes;
  List<RouteTransaction> _cachedExistingTxs = const [];
  bool _overrideExistingSi = false;
  TransactionImportParseResult? _parseResult;

  String get _effectiveCompanyId {
    final c = widget.companyId?.trim() ?? '';
    if (c.isNotEmpty) return c;
    return widget.salesman.companyId?.trim() ?? '';
  }

  String get _salesmanLabel {
    final n = widget.salesman.name?.trim();
    return (n != null && n.isNotEmpty) ? n : widget.salesman.email;
  }

  String get _salesmanCode => widget.salesman.displaySalesmanCode;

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
        if (_effectiveCompanyId.isNotEmpty)
          _masterdataService.getRemoteMasterdata(_effectiveCompanyId)
        else
          Future<ItemMasterdata?>.value(null),
        _firestore.getSalesmanSiBooklets(
          widget.salesman.uid,
          fallbackCompanyId: _effectiveCompanyId,
        ),
        SiLineConfigService().getConfig(),
      ]);
      if (!mounted) return;
      final siConfig = results[2] as SiLineConfig;
      setState(() {
        _itemMasterdata = results[0] as ItemMasterdata?;
        _bookletState = results[1] as SalesmanSiBookletState?;
        _linesPerPage = siConfig.linesPerPageForBranch(widget.salesman.branchId);
        _isBootstrapping = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusError = 'Failed loading Item Masterdata / SI booklets: $e';
        _isBootstrapping = false;
      });
    }
  }

  void _handleDownloadTemplate() {
    if (!kIsWeb) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Template download is available on the Web portal.'),
        ),
      );
      return;
    }
    try {
      final bytes = TransactionImportService.buildTemplateWorkbookBytes(
        sampleDate: widget.defaultRouteDate,
      );
      downloadFile(TransactionImportService.templateFileName, bytes);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to generate template: $e')),
      );
    }
  }

  Future<void> _handlePickAndParseFile() async {
    if (_isParsingFile || _isCommitting) return;

    PickedFileData? picked;
    try {
      picked = await pickSpreadsheetFile();
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusError = 'Unable to select file: $e');
      return;
    }
    if (picked == null || !mounted) return;

    setState(() {
      _isParsingFile = true;
      _statusError = null;
      _selectedFileName = picked!.name;
      _parseResult = null;
    });

    try {
      final affectedDates = TransactionImportService.extractAffectedDates(
        bytes: picked.bytes,
        fileName: picked.name,
        defaultRouteDate: widget.defaultRouteDate,
      );

      final existingRoutes = await _firestore.getRoutesForSalesmanDates(
        salesmanId: widget.salesman.uid,
        routeDates: affectedDates,
      );
      final existingTxs = existingRoutes
          .expand((r) => r.transactions)
          .toList(growable: false);

      final parsed = TransactionImportService.parseImportBytes(
        bytes: picked.bytes,
        fileName: picked.name,
        defaultRouteDate: widget.defaultRouteDate,
        salesRepName: _salesmanLabel.toUpperCase(),
        salesRepCode: _salesmanCode,
        actorUid: widget.actorUid,
        actorName: widget.actorName,
        itemMasterdata: _itemMasterdata,
        existingTransactions: existingTxs,
        bookletState: _bookletState,
        linesPerPage: _linesPerPage,
        overrideExistingSi: _overrideExistingSi,
      );

      if (!mounted) return;
      setState(() {
        _selectedFileBytes = picked!.bytes;
        _cachedExistingTxs = existingTxs;
        _parseResult = parsed;
        _isParsingFile = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusError = 'Failed to parse "${picked!.name}": $e';
        _isParsingFile = false;
      });
    }
  }

  void _toggleOverrideExistingSi(bool nextVal) {
    if (_overrideExistingSi == nextVal || _isParsingFile || _isCommitting) {
      return;
    }
    setState(() {
      _overrideExistingSi = nextVal;
      _statusError = null;
      if (_selectedFileBytes != null && _selectedFileName != null) {
        _parseResult = TransactionImportService.parseImportBytes(
          bytes: _selectedFileBytes!,
          fileName: _selectedFileName!,
          defaultRouteDate: widget.defaultRouteDate,
          salesRepName: _salesmanLabel.toUpperCase(),
          salesRepCode: _salesmanCode,
          actorUid: widget.actorUid,
          actorName: widget.actorName,
          itemMasterdata: _itemMasterdata,
          existingTransactions: _cachedExistingTxs,
          bookletState: _bookletState,
          linesPerPage: _linesPerPage,
          overrideExistingSi: _overrideExistingSi,
        );
      }
    });
  }

  Future<void> _handleCommitImport() async {
    final res = _parseResult;
    if (res == null || !res.hasActionableChanges || _isCommitting) return;

    setState(() {
      _isCommitting = true;
      _statusError = null;
    });

    try {
      final written = await _firestore.importTransactionsAtomic(
        salesman: widget.salesman,
        transactions: res.readyInvoices.map((e) => e.transaction).toList(),
        siOverrideTransactions:
            res.siOverrides.map((e) => e.updatedTransaction).toList(),
        updatedBookletState: res.updatedBookletState,
        companyId: _effectiveCompanyId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(written);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusError = 'Failed to import transactions: $e';
        _isCommitting = false;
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
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 760),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
              decoration: BoxDecoration(
                color: Colors.indigo.shade50,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(16)),
                border: Border(
                  bottom: BorderSide(color: Colors.indigo.shade100),
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 20,
                    backgroundColor: Colors.indigo.shade700,
                    child: const Icon(
                      Icons.upload_file_rounded,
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
                          'Import Transactions via Excel',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Target Salesman: $_salesmanLabel  •  Default Date: ${widget.defaultRouteDate}',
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
                    onPressed: _isCommitting
                        ? null
                        : () => Navigator.of(context).pop(null),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),

            // Action strip: Download Template + Choose File + Masterdata status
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
                    onPressed:
                        _isCommitting ? null : _handleDownloadTemplate,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('Download Template (.xlsx)'),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.indigo.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (_isBootstrapping ||
                            _isParsingFile ||
                            _isCommitting)
                        ? null
                        : _handlePickAndParseFile,
                    icon: _isParsingFile
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.folder_open_rounded, size: 18),
                    label: Text(
                      _selectedFileName == null
                          ? 'Choose Excel / CSV File'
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
                  if (!_isBootstrapping)
                    Text(
                      _itemMasterdata != null &&
                              _itemMasterdata!.items.isNotEmpty
                          ? 'Masterdata loaded (${_itemMasterdata!.items.length} items)'
                          : 'No Item Masterdata uploaded yet',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  Tooltip(
                    message:
                        'When enabled, existing invoices matched by Date + Invoice Code with a non-empty SI No. will update their SI numbering without changing items or GPS.',
                    child: FilterChip(
                      selected: _overrideExistingSi,
                      onSelected: (_isBootstrapping ||
                              _isParsingFile ||
                              _isCommitting)
                          ? null
                          : _toggleOverrideExistingSi,
                      avatar: Icon(
                        Icons.format_list_numbered_rounded,
                        size: 16,
                        color: _overrideExistingSi
                            ? Colors.deepPurple.shade800
                            : Colors.grey.shade700,
                      ),
                      selectedColor: Colors.deepPurple.shade50,
                      checkmarkColor: Colors.deepPurple.shade800,
                      side: BorderSide(
                        color: _overrideExistingSi
                            ? Colors.deepPurple.shade300
                            : Colors.grey.shade300,
                      ),
                      label: Text(
                        'Update SI No. on existing invoices',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: _overrideExistingSi
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: _overrideExistingSi
                              ? Colors.deepPurple.shade900
                              : Colors.grey.shade800,
                        ),
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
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
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.error_outline,
                                    color: Colors.red.shade700,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _statusError!,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: Colors.red.shade900,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 14),
                          ],
                          if (_isParsingFile)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 48),
                              child: Column(
                                children: [
                                  CircularProgressIndicator(),
                                  SizedBox(height: 12),
                                  Text(
                                    'Validating rows, checking duplicates & Item Masterdata...',
                                  ),
                                ],
                              ),
                            )
                          else if (res == null)
                            _buildEmptyInstructions()
                          else
                            _buildPreviewContent(res),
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
                          ? 'Tip: Leave "SI No." blank to assign later, or enable "Update SI No. on existing invoices" to renumber captured invoices.'
                          : res.hasActionableChanges
                              ? '${[
                                  if (res.hasReadyInvoices)
                                    '${res.totalReadyInvoices} new invoice(s)',
                                  if (res.hasSiOverrides)
                                    '${res.totalSiOverrides} SI override(s)',
                                ].join(' + ')} across ${res.affectedDates.length} date(s) ready.'
                              : 'No new valid invoices or SI overrides to apply.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton(
                    onPressed: _isCommitting
                        ? null
                        : () => Navigator.of(context).pop(null),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.teal.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (res != null &&
                            res.hasActionableChanges &&
                            !_isCommitting &&
                            !_isParsingFile)
                        ? _handleCommitImport
                        : null,
                    icon: _isCommitting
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
                      res == null || !res.hasActionableChanges
                          ? 'Import'
                          : (res.hasReadyInvoices && res.hasSiOverrides
                              ? 'Import ${res.totalReadyInvoices} & Update ${res.totalSiOverrides} SI'
                              : (res.hasSiOverrides
                                  ? 'Update ${res.totalSiOverrides} SI Override(s)'
                                  : 'Import ${res.totalReadyInvoices} Invoice(s)')),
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

  Widget _buildEmptyInstructions() {
    return Container(
      padding: const EdgeInsets.all(20),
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
              Icon(Icons.info_outline, color: Colors.indigo.shade700, size: 20),
              const SizedBox(width: 8),
              const Text(
                'How Excel Transaction Import Works',
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const _StepBullet(
            step: '1',
            text:
                'Click "Download Template (.xlsx)" to get the formatted workbook with sample multi-UOM rows and a column guide.',
          ),
          const _StepBullet(
            step: '2',
            text:
                'Paste raw SFA support ticket rows into the "Transactions Import" sheet (1 row per line item, grouped into invoices by Invoice Code).',
          ),
          const _StepBullet(
            step: '3',
            text:
                'Item Descriptions are auto-matched from Item Masterdata by Item Code. Exact SFA Unit Price / Line Amount are preserved if provided, or auto-filled from Item Masterdata (CS/SC/PC) if left blank.',
          ),
          const _StepBullet(
            step: '4',
            text:
                'Existing Invoice Codes already captured for this salesman on the same date are automatically skipped so GPS & SI data are never overwritten.',
          ),
          const _StepBullet(
            step: '5',
            text:
                'Leave "SI No." blank to assign later using Bulk Edit SI, or fill exact SI numbers from this salesman\'s booklets to validate and assign on import.',
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewContent(TransactionImportParseResult res) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Summary KPI strip
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _MetricChip(
              label: 'Ready Invoices',
              value: '${res.totalReadyInvoices}',
              color: Colors.teal.shade700,
              filled: true,
            ),
            _MetricChip(
              label: 'Line Items',
              value: '${res.totalReadyLineItems}',
              color: Colors.indigo.shade700,
            ),
            _MetricChip(
              label: 'Total Sales',
              value: '₱${_moneyFmt.format(res.totalReadySales)}',
              color: Colors.teal.shade800,
            ),
            if (res.hasSiOverrides)
              _MetricChip(
                label: 'SI Overrides',
                value: '${res.totalSiOverrides}',
                color: Colors.deepPurple.shade700,
                filled: true,
              ),
            if (res.skippedDuplicates.isNotEmpty)
              _MetricChip(
                label: 'Skipped Duplicates',
                value: '${res.skippedDuplicates.length}',
                color: Colors.orange.shade800,
              ),
            if (res.errors.isNotEmpty)
              _MetricChip(
                label: 'Issues',
                value: '${res.errors.length}',
                color: Colors.red.shade700,
              ),
          ],
        ),

        if (res.totalMasterdataDescriptionsUsed > 0 ||
            res.totalMasterdataPricesUsed > 0) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.indigo.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.indigo.shade100),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.auto_awesome_outlined,
                  size: 17,
                  color: Colors.indigo.shade700,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Item Masterdata resolved ${res.totalMasterdataDescriptionsUsed} description(s)'
                    '${res.totalMasterdataPricesUsed > 0 ? ' and auto-filled ${res.totalMasterdataPricesUsed} blank price(s)' : ''}.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.indigo.shade900,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        // Row / Invoice Errors
        if (res.errors.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: Colors.red.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.red.shade200),
            ),
            child: ExpansionTile(
              initiallyExpanded: true,
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              leading: Icon(Icons.error_outline, color: Colors.red.shade700),
              title: Text(
                '${res.errors.length} Row / Invoice Validation Issue(s) (excluded from import)',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.red.shade900,
                ),
              ),
              children: [
                for (final err in res.errors.take(30))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Row ${err.rowNumber}: ',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.red.shade900,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            err.message,
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.red.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (res.errors.length > 30)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '...and ${res.errors.length - 30} more issue(s).',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.red.shade800,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],

        // Existing Invoice SI Overrides
        if (res.siOverrides.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: Colors.deepPurple.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.deepPurple.shade200),
            ),
            child: ExpansionTile(
              initiallyExpanded: true,
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              leading: Icon(
                Icons.format_list_numbered_rounded,
                color: Colors.deepPurple.shade700,
              ),
              title: Text(
                '${res.siOverrides.length} Existing Invoice SI Override(s) (items & GPS preserved)',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.deepPurple.shade900,
                ),
              ),
              children: [
                for (final ov in res.siOverrides.take(40))
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${ov.originalTransaction.routeDate}  •  ${ov.originalTransaction.invoiceCode}  •  ${ov.originalTransaction.customerName}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.deepPurple.shade900,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${ov.previousSiSummary.isEmpty ? 'Unassigned' : ov.previousSiSummary} → ${ov.newSiSummary}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: Colors.deepPurple.shade800,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (res.siOverrides.length > 40)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '...and ${res.siOverrides.length - 40} more SI override(s).',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.deepPurple.shade800,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],

        // Skipped Duplicates
        if (res.skippedDuplicates.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: Colors.orange.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.orange.shade200),
            ),
            child: ExpansionTile(
              initiallyExpanded: res.readyInvoices.isEmpty,
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              leading: Icon(
                Icons.content_copy_outlined,
                color: Colors.orange.shade800,
              ),
              title: Text(
                '${res.skippedDuplicates.length} Existing Invoice(s) Skipped (already captured)',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.orange.shade900,
                ),
              ),
              children: [
                for (final dup in res.skippedDuplicates.take(25))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${dup.routeDate}  •  ${dup.invoiceCode}  •  ${dup.customerName} (${dup.lineItemCount} line(s))',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.orange.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (res.skippedDuplicates.length > 25)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '...and ${res.skippedDuplicates.length - 25} more skipped duplicate(s).',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.orange.shade800,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],

        // Ready Invoices list
        if (res.readyInvoices.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            'Invoices Ready to Import (${res.readyInvoices.length})',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < res.readyInvoices.length; i++)
            _buildReadyInvoiceCard(i + 1, res.readyInvoices[i]),
        ],
      ],
    );
  }

  Widget _buildReadyInvoiceCard(int index, ImportedTransactionPreview item) {
    final tx = item.transaction;
    final uomParts = <String>[
      if (tx.csQty > 0) 'CS: ${formatQuantity(tx.csQty)}',
      if (tx.scQty > 0) 'SC: ${formatQuantity(tx.scQty)}',
      if (tx.pcQty > 0) 'PC: ${formatQuantity(tx.pcQty)}',
    ];

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
        leading: CircleAvatar(
          radius: 14,
          backgroundColor: Colors.teal.shade50,
          child: Text(
            '#$index',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Colors.teal.shade800,
            ),
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                tx.customerName,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '₱${_moneyFmt.format(tx.totalAmount)}',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                color: Colors.teal.shade800,
              ),
            ),
          ],
        ),
        subtitle: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${tx.routeDate}  •  ${tx.invoiceCode}',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
            ),
            Text(
              '•  ${tx.items.length} line(s) (${tx.pageCount} pg)',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
            ),
            if (uomParts.isNotEmpty)
              Text(
                '•  ${uomParts.join(' ')}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.indigo.shade700,
                ),
              ),
            if (item.hasAssignedSi)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Text(
                  'SI: ${tx.formattedSiSeriesSummary}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.red.shade900,
                  ),
                ),
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Text(
                  'SI: Unassigned',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey.shade700,
                  ),
                ),
              ),
          ],
        ),
        children: [
          if (tx.address.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'Address: ${tx.address}',
                  style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
                ),
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Column(
              children: [
                for (var li = 0; li < tx.items.length; li++)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: li < tx.items.length - 1
                        ? BoxDecoration(
                            border: Border(
                              bottom: BorderSide(color: Colors.grey.shade200),
                            ),
                          )
                        : null,
                    child: Row(
                      children: [
                        SizedBox(
                          width: 24,
                          child: Text(
                            '${tx.items[li].sequence}.',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            tx.items[li].formattedDescription,
                            style: const TextStyle(fontSize: 11.5),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          tx.items[li].formattedQty,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 68,
                          child: Text(
                            '₱${_moneyFmt.format(tx.items[li].unitPrice)}',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 78,
                          child: Text(
                            '₱${_moneyFmt.format(tx.items[li].totalAmount)}',
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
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

class _StepBullet extends StatelessWidget {
  final String step;
  final String text;

  const _StepBullet({required this.step, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 10,
            backgroundColor: Colors.indigo.shade100,
            child: Text(
              step,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: Colors.indigo.shade900,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.grey.shade800,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricChip extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final bool filled;

  const _MetricChip({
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
        color: filled ? color : Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: filled ? null : Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: filled ? Colors.white70 : Colors.grey.shade700,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: filled ? Colors.white : color,
            ),
          ),
        ],
      ),
    );
  }
}

