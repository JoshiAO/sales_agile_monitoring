import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/file_picker_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/item_masterdata_service.dart';
import 'package:compact_sales_monitoring/services/si_line_config_service.dart';
import 'package:compact_sales_monitoring/services/transaction_import_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';

class BulkImportCommitOutcome {
  final int importedInvoices;
  final int affectedSalesmen;
  final bool switchedToSingleMode;

  const BulkImportCommitOutcome({
    required this.importedInvoices,
    required this.affectedSalesmen,
    this.switchedToSingleMode = false,
  });
}

/// Opens the Bulk Multi-Salesman Excel/CSV Import dialog where rows are routed
/// automatically to each salesman & date using the `Salesman Code` and
/// `Invoice Date` columns.
Future<BulkImportCommitOutcome?> showBulkTransactionImportDialog({
  required BuildContext context,
  required List<AppUser> salesmen,
  required DateTime initialFallbackDate,
  required Map<String, String> branchNamesById,
  String? companyId,
  String? actorUid,
  String? actorName,
  bool allowSwitchToSingleMode = true,
}) {
  return showDialog<BulkImportCommitOutcome>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _BulkTransactionImportDialog(
      salesmen: salesmen,
      initialFallbackDate: initialFallbackDate,
      branchNamesById: branchNamesById,
      companyId: companyId,
      actorUid: actorUid,
      actorName: actorName,
      allowSwitchToSingleMode: allowSwitchToSingleMode,
    ),
  );
}

class _BulkTransactionImportDialog extends StatefulWidget {
  final List<AppUser> salesmen;
  final DateTime initialFallbackDate;
  final Map<String, String> branchNamesById;
  final String? companyId;
  final String? actorUid;
  final String? actorName;
  final bool allowSwitchToSingleMode;

  const _BulkTransactionImportDialog({
    required this.salesmen,
    required this.initialFallbackDate,
    required this.branchNamesById,
    this.companyId,
    this.actorUid,
    this.actorName,
    this.allowSwitchToSingleMode = true,
  });

  @override
  State<_BulkTransactionImportDialog> createState() =>
      _BulkTransactionImportDialogState();
}

class _BulkTransactionImportDialogState
    extends State<_BulkTransactionImportDialog> {
  static final DateFormat _isoDateFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _displayDateFmt = DateFormat('MMM d, yyyy');
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00', 'en_US');

  final FirestoreService _firestore = FirestoreService();
  final ItemMasterdataService _masterdataService = ItemMasterdataService();

  late DateTime _fallbackDate;
  bool _isBootstrapping = true;
  bool _isParsingFile = false;
  bool _isCommitting = false;
  int _commitCompletedSalesmen = 0;
  int _commitTotalSalesmen = 0;
  String? _statusError;

  ItemMasterdata? _itemMasterdata;
  SiLineConfig _siLineConfig = SiLineConfig.fallback;
  String? _selectedFileName;
  Uint8List? _selectedFileBytes;
  Map<String, List<RouteTransaction>> _cachedExistingTxBySalesman = const {};
  Map<String, SalesmanSiBookletState?> _cachedBookletsBySalesman = const {};
  bool _overrideExistingSi = false;
  BulkTransactionImportParseResult? _parseResult;

  String get _effectiveCompanyId {
    final c = widget.companyId?.trim() ?? '';
    if (c.isNotEmpty) return c;
    for (final s in widget.salesmen) {
      final sc = s.companyId?.trim() ?? '';
      if (sc.isNotEmpty) return sc;
    }
    return '';
  }

  @override
  void initState() {
    super.initState();
    _fallbackDate = DateTime(
      widget.initialFallbackDate.year,
      widget.initialFallbackDate.month,
      widget.initialFallbackDate.day,
    );
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    setState(() {
      _isBootstrapping = true;
      _statusError = null;
    });
    try {
      final results = await Future.wait<dynamic>([
        _effectiveCompanyId.isNotEmpty
            ? _masterdataService.getRemoteMasterdata(_effectiveCompanyId)
            : Future<ItemMasterdata?>.value(null),
        SiLineConfigService().getConfig(),
      ]);
      if (!mounted) return;
      setState(() {
        _itemMasterdata = results[0] as ItemMasterdata?;
        _siLineConfig = results[1] as SiLineConfig;
        _isBootstrapping = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusError = 'Failed to load Item Masterdata: $e';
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
      final sampleCodes = widget.salesmen
          .take(2)
          .map((s) => s.displaySalesmanCode)
          .toList();
      final bytes = TransactionImportService.buildBulkTemplateWorkbookBytes(
        sampleDate: _isoDateFmt.format(_fallbackDate),
        sampleSalesmanCodes: sampleCodes,
      );
      downloadFile(TransactionImportService.bulkTemplateFileName, bytes);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to generate template: $e')),
      );
    }
  }

  Future<void> _pickFallbackDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _fallbackDate,
      firstDate: DateTime(2023),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _fallbackDate = DateTime(picked.year, picked.month, picked.day);
    });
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
      final defaultDateStr = _isoDateFmt.format(_fallbackDate);
      final affectedBySalesman =
          TransactionImportService.extractBulkAffectedSalesmenAndDates(
        bytes: picked.bytes,
        fileName: picked.name,
        defaultRouteDate: defaultDateStr,
        salesmen: widget.salesmen,
      );

      final existingTxBySalesman = <String, List<RouteTransaction>>{};
      final bookletsBySalesman = <String, SalesmanSiBookletState?>{};

      if (affectedBySalesman.isNotEmpty) {
        final entries = affectedBySalesman.entries.toList();
        await Future.wait(
          entries.map((entry) async {
            final uid = entry.key;
            final dates = entry.value;
            final results = await Future.wait<dynamic>([
              _firestore.getRoutesForSalesmanDates(
                salesmanId: uid,
                routeDates: dates,
              ),
              _firestore.getSalesmanSiBooklets(
                uid,
                fallbackCompanyId: _effectiveCompanyId,
              ),
            ]);
            final routes = results[0] as List<SalesRoute>;
            existingTxBySalesman[uid] = routes
                .expand<RouteTransaction>((r) => r.transactions)
                .toList(growable: false);
            bookletsBySalesman[uid] = results[1] as SalesmanSiBookletState?;
          }),
        );
      }

      final linesPerPageBySalesman = <String, int>{
        for (final s in widget.salesmen)
          s.uid: _siLineConfig.linesPerPageForBranch(s.branchId),
      };

      final parsed = TransactionImportService.parseBulkImportBytes(
        bytes: picked.bytes,
        fileName: picked.name,
        defaultRouteDate: defaultDateStr,
        salesmen: widget.salesmen,
        existingTransactionsBySalesman: existingTxBySalesman,
        bookletStatesBySalesman: bookletsBySalesman,
        linesPerPageBySalesman: linesPerPageBySalesman,
        defaultLinesPerPage: _siLineConfig.defaultLinesPerPage,
        itemMasterdata: _itemMasterdata,
        actorUid: widget.actorUid,
        actorName: widget.actorName,
        overrideExistingSi: _overrideExistingSi,
      );

      if (!mounted) return;
      setState(() {
        _selectedFileBytes = picked!.bytes;
        _cachedExistingTxBySalesman = existingTxBySalesman;
        _cachedBookletsBySalesman = bookletsBySalesman;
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
        final linesPerPageBySalesman = <String, int>{
          for (final s in widget.salesmen)
            s.uid: _siLineConfig.linesPerPageForBranch(s.branchId),
        };
        _parseResult = TransactionImportService.parseBulkImportBytes(
          bytes: _selectedFileBytes!,
          fileName: _selectedFileName!,
          defaultRouteDate: _isoDateFmt.format(_fallbackDate),
          salesmen: widget.salesmen,
          existingTransactionsBySalesman: _cachedExistingTxBySalesman,
          bookletStatesBySalesman: _cachedBookletsBySalesman,
          linesPerPageBySalesman: linesPerPageBySalesman,
          defaultLinesPerPage: _siLineConfig.defaultLinesPerPage,
          itemMasterdata: _itemMasterdata,
          actorUid: widget.actorUid,
          actorName: widget.actorName,
          overrideExistingSi: _overrideExistingSi,
        );
      }
    });
  }

  Future<void> _handleCommitBulkImport() async {
    final res = _parseResult;
    if (res == null || !res.hasActionableChanges || _isCommitting) return;

    final readyBuckets =
        res.buckets.where((b) => b.result.hasActionableChanges).toList();
    setState(() {
      _isCommitting = true;
      _commitCompletedSalesmen = 0;
      _commitTotalSalesmen = readyBuckets.length;
      _statusError = null;
    });

    var totalWritten = 0;
    var succeededSalesmen = 0;
    final failedMessages = <String>[];

    for (final bucket in readyBuckets) {
      try {
        final written = await _firestore.importTransactionsAtomic(
          salesman: bucket.salesman,
          transactions:
              bucket.result.readyInvoices.map((e) => e.transaction).toList(),
          siOverrideTransactions: bucket.result.siOverrides
              .map((e) => e.updatedTransaction)
              .toList(),
          updatedBookletState: bucket.result.updatedBookletState,
          companyId: _effectiveCompanyId,
        );
        totalWritten += written;
        succeededSalesmen++;
      } catch (e) {
        failedMessages.add(
          '${bucket.salesman.displaySalesmanCode}: $e',
        );
      }
      if (!mounted) return;
      setState(() => _commitCompletedSalesmen++);
    }

    if (!mounted) return;
    if (failedMessages.isNotEmpty) {
      setState(() {
        _isCommitting = false;
        _statusError =
            'Imported $totalWritten invoice(s) across $succeededSalesmen salesman(s), but ${failedMessages.length} failed:\n${failedMessages.join('\n')}';
      });
      return;
    }

    Navigator.of(context).pop(
      BulkImportCommitOutcome(
        importedInvoices: totalWritten,
        affectedSalesmen: succeededSalesmen,
      ),
    );
  }

  String _salesmanName(AppUser u) {
    final n = u.name?.trim();
    return (n != null && n.isNotEmpty) ? n : u.displaySalesmanCode;
  }

  Widget _buildStatPill({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Text(
            '$label: ',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade800),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = (screenSize.width - 32).clamp(320.0, 920.0);
    final dialogHeight = (screenSize.height - 48).clamp(480.0, 760.0);
    final res = _parseResult;

    final allIssues = <(String?, ImportRowIssue)>[
      if (res != null) ...res.globalErrors.map((e) => (null, e)),
      if (res != null)
        for (final b in res.buckets)
          ...b.result.errors.map((e) => (b.salesman.displaySalesmanCode, e)),
    ];

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 12),
              decoration: BoxDecoration(
                color: Colors.purple.shade50,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(18),
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: Colors.purple.shade700,
                    foregroundColor: Colors.white,
                    child: const Icon(Icons.upload_file_outlined),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Bulk Import Missing Transactions',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Upload one Excel/CSV with Salesman Code & Invoice Date — invoices route automatically to each salesman & date.',
                          style: TextStyle(fontSize: 12.5, color: Colors.black54),
                        ),
                      ],
                    ),
                  ),
                  if (widget.allowSwitchToSingleMode)
                    TextButton.icon(
                      onPressed: _isCommitting
                          ? null
                          : () => Navigator.of(context).pop(
                                const BulkImportCommitOutcome(
                                  importedInvoices: 0,
                                  affectedSalesmen: 0,
                                  switchedToSingleMode: true,
                                ),
                              ),
                      icon: const Icon(Icons.person_outline, size: 16),
                      label: const Text('Single Salesman'),
                    ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed:
                        _isCommitting ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),

            // Action Bar
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed:
                        (_isBootstrapping || _isParsingFile || _isCommitting)
                            ? null
                            : _pickFallbackDate,
                    icon: const Icon(Icons.calendar_today, size: 16),
                    label: Text(
                      'Fallback Date: ${_displayDateFmt.format(_fallbackDate)}',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _isCommitting ? null : _handleDownloadTemplate,
                    icon: const Icon(Icons.download_outlined, size: 17),
                    label: const Text('Download Bulk Template (.xlsx)'),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.purple.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed:
                        (_isBootstrapping || _isParsingFile || _isCommitting)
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
                        : const Icon(Icons.folder_open_outlined, size: 18),
                    label: Text(
                      _isParsingFile
                          ? 'Parsing...'
                          : (_selectedFileName == null
                              ? 'Select Excel / CSV'
                              : 'Change File'),
                    ),
                  ),
                  if (_selectedFileName != null)
                    Text(
                      _selectedFileName!,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey.shade700,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  Tooltip(
                    message:
                        'When enabled, existing invoices matched by Salesman Code + Date + Invoice Code with a non-empty SI No. will update their SI numbers without modifying items or GPS.',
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

            if (_isBootstrapping || _isParsingFile || _isCommitting)
              LinearProgressIndicator(
                value: _isCommitting && _commitTotalSalesmen > 0
                    ? _commitCompletedSalesmen / _commitTotalSalesmen
                    : null,
              ),

            if (_statusError != null)
              Container(
                margin: const EdgeInsets.fromLTRB(18, 8, 18, 4),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Text(
                  _statusError!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.red.shade900,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),

            if (res != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _buildStatPill(
                      icon: Icons.people_alt_outlined,
                      label: 'Matched Salesmen',
                      value: '${res.actionableSalesmanCount} / ${res.matchedSalesmanCount}',
                      color: Colors.purple.shade700,
                    ),
                    _buildStatPill(
                      icon: Icons.receipt_long_outlined,
                      label: 'Ready Invoices',
                      value: '${res.totalReadyInvoices}',
                      color: Colors.green.shade700,
                    ),
                    if (res.hasSiOverrides)
                      _buildStatPill(
                        icon: Icons.format_list_numbered_rounded,
                        label: 'SI Overrides',
                        value: '${res.totalSiOverrides}',
                        color: Colors.deepPurple.shade700,
                      ),
                    _buildStatPill(
                      icon: Icons.payments_outlined,
                      label: 'Total Sales',
                      value: '₱${_moneyFmt.format(res.totalReadySales)}',
                      color: Colors.teal.shade700,
                    ),
                    if (res.totalSkippedDuplicates > 0)
                      _buildStatPill(
                        icon: Icons.skip_next_outlined,
                        label: 'Duplicates Skipped',
                        value: '${res.totalSkippedDuplicates}',
                        color: Colors.amber.shade900,
                      ),
                    if (res.totalErrors > 0)
                      _buildStatPill(
                        icon: Icons.error_outline,
                        label: 'Issues',
                        value: '${res.totalErrors}',
                        color: Colors.red.shade700,
                      ),
                  ],
                ),
              ),

            const Divider(height: 1),

            // Body Preview
            Expanded(
              child: res == null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.table_view_outlined,
                              size: 48,
                              color: Colors.purple.shade200,
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              'Select a multi-salesman Excel (.xlsx) or CSV file',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Include "Salesman Code" and "Invoice Date" columns.\nMatching works with DMS Reference Codes (e.g. KEA0004) or email prefixes.\nExisting invoices on the same salesman & date are skipped automatically.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (allIssues.isNotEmpty) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.red.shade50,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.red.shade200),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Row Issues (${allIssues.length})',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: Colors.red.shade900,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                ...allIssues.take(25).map(
                                  (entry) => Padding(
                                    padding: const EdgeInsets.only(bottom: 3),
                                    child: Text(
                                      '• Row ${entry.$2.rowNumber}${entry.$1 != null ? ' [${entry.$1}]' : ''}${entry.$2.invoiceCode != null ? ' (${entry.$2.invoiceCode})' : ''}: ${entry.$2.message}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.red.shade900,
                                      ),
                                    ),
                                  ),
                                ),
                                if (allIssues.length > 25)
                                  Text(
                                    '...and ${allIssues.length - 25} more issue(s).',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontStyle: FontStyle.italic,
                                      color: Colors.red.shade800,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        if (res.buckets.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: Text(
                                'No rows matched any salesman in the current scope.',
                                style: TextStyle(color: Colors.grey.shade700),
                              ),
                            ),
                          )
                        else
                          ...res.buckets.map((bucket) {
                            final s = bucket.salesman;
                            final r = bucket.result;
                            final branch = s.branchId != null
                                ? widget.branchNamesById[s.branchId!]
                                : null;
                            final datesList = r.affectedDates.toList()..sort();
                            return Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: r.hasActionableChanges
                                      ? Colors.purple.shade200
                                      : Colors.grey.shade300,
                                ),
                              ),
                              child: ExpansionTile(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                title: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.indigo.shade50,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        s.displaySalesmanCode,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                          color: Colors.indigo.shade800,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '${_salesmanName(s)}${branch != null ? ' • $branch' : ''}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '${r.totalReadyInvoices} ready invoice(s) • ₱${_moneyFmt.format(r.totalReadySales)}'
                                    '${r.hasSiOverrides ? ' • ${r.totalSiOverrides} SI override(s)' : ''}'
                                    '${r.skippedDuplicates.isNotEmpty ? ' • ${r.skippedDuplicates.length} duplicate(s) skipped' : ''}'
                                    ' • Dates: ${datesList.join(', ')}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade700,
                                    ),
                                  ),
                                ),
                                children: [
                                  const Divider(height: 1),
                                  for (final ov in r.siOverrides)
                                    ListTile(
                                      dense: true,
                                      leading: Icon(
                                        Icons.format_list_numbered_rounded,
                                        color: Colors.deepPurple.shade700,
                                        size: 18,
                                      ),
                                      title: Text(
                                        '${ov.originalTransaction.invoiceCode} — ${ov.originalTransaction.customerName} (SI Override)',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.deepPurple.shade900,
                                        ),
                                      ),
                                      subtitle: Text(
                                        'Date: ${ov.originalTransaction.routeDate} • Items & GPS preserved',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      trailing: Text(
                                        '${ov.previousSiSummary.isEmpty ? 'Unassigned' : ov.previousSiSummary} → ${ov.newSiSummary}',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 12.5,
                                          color: Colors.deepPurple.shade800,
                                        ),
                                      ),
                                    ),
                                  for (final inv in r.readyInvoices)
                                    ListTile(
                                      dense: true,
                                      leading: const Icon(
                                        Icons.check_circle_outline,
                                        color: Colors.green,
                                        size: 18,
                                      ),
                                      title: Text(
                                        '${inv.transaction.invoiceCode} — ${inv.transaction.customerName}',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      subtitle: Text(
                                        'Date: ${inv.transaction.routeDate} • ${inv.transaction.items.length} item(s)'
                                        '${inv.hasAssignedSi ? ' • SI: ${inv.transaction.formattedSiSeriesSummary}' : ''}',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      trailing: Text(
                                        '₱${_moneyFmt.format(inv.transaction.totalAmount)}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  for (final dup in r.skippedDuplicates)
                                    ListTile(
                                      dense: true,
                                      leading: Icon(
                                        Icons.skip_next_rounded,
                                        color: Colors.amber.shade800,
                                        size: 18,
                                      ),
                                      title: Text(
                                        '${dup.invoiceCode} — ${dup.customerName} (Duplicate skipped)',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: Colors.amber.shade900,
                                        ),
                                      ),
                                      subtitle: Text(
                                        'Already exists on ${dup.routeDate} (${dup.lineItemCount} lines)',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }),
                      ],
                    ),
            ),

            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: _isCommitting
                        ? Text(
                            'Saving salesman $_commitCompletedSalesmen of $_commitTotalSalesmen...',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: Colors.purple.shade800,
                            ),
                          )
                        : Text(
                            'Scope: ${widget.salesmen.length} salesman(s) eligible for code matching.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                  ),
                  TextButton(
                    onPressed:
                        _isCommitting ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.purple.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (res == null ||
                            !res.hasActionableChanges ||
                            _isCommitting)
                        ? null
                        : _handleCommitBulkImport,
                    icon: _isCommitting
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.cloud_upload_outlined, size: 18),
                    label: Text(
                      _isCommitting
                          ? 'Importing...'
                          : (res != null &&
                                  res.hasSiOverrides &&
                                  !res.hasReadyInvoices
                              ? 'Apply ${res.totalSiOverrides} SI Override(s) (${res.actionableSalesmanCount} Salesmen)'
                              : (res != null &&
                                      res.hasSiOverrides &&
                                      res.hasReadyInvoices
                                  ? 'Import ${res.totalReadyInvoices} & Update ${res.totalSiOverrides} SI (${res.actionableSalesmanCount} Salesmen)'
                                  : 'Import ${res?.totalReadyInvoices ?? 0} Invoice(s) (${res?.readySalesmanCount ?? 0} Salesmen)')),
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
}
