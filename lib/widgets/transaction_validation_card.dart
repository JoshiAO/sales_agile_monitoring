import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/transaction_export_service.dart';
import 'package:compact_sales_monitoring/widgets/branch_filter_bar.dart';
import 'package:compact_sales_monitoring/widgets/bulk_transaction_import_dialog.dart';
import 'package:compact_sales_monitoring/widgets/transaction_import_dialog.dart';

/// Self-contained Card 6 in Database Management:
/// Export single or range date transactions for all or selected salesmen
/// (with Salesman Ref Code & Branch for DMS comparison) and import missing
/// transactions by choosing target date & salesman.
class TransactionValidationCard extends StatefulWidget {
  const TransactionValidationCard({super.key});

  @override
  State<TransactionValidationCard> createState() =>
      _TransactionValidationCardState();
}

class _TransactionValidationCardState extends State<TransactionValidationCard> {
  static final DateFormat _isoDateFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _displayDateFmt = DateFormat('MMM d, yyyy');
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00', 'en_US');

  final FirestoreService _firestoreService = FirestoreService();
  final TransactionExportService _exportService = TransactionExportService();

  bool _isSingleDate = true;
  DateTime _startDate = _normalizeDate(DateTime.now());
  DateTime _endDate = _normalizeDate(DateTime.now());

  List<CompanyBranch> _branches = const [];
  Map<String, String> _branchNamesById = const {};
  List<AppUser> _allScopedSalesmen = const [];

  String _selectedBranchFilter = BranchFilterValue.all;
  bool _includeBooking = false;
  bool _selectAllSalesmen = true;
  final Set<String> _selectedSalesmanIds = {};

  bool _isLoadingSalesmen = true;
  bool _isScanning = false;
  bool _isExporting = false;
  String? _errorText;

  List<SalesmanTransactionExportRecord> _cachedRecords = const [];
  double _cachedTotalAmount = 0.0;

  static DateTime _normalizeDate(DateTime d) => DateTime(d.year, d.month, d.day);

  @override
  void initState() {
    super.initState();
    _loadSalesmenAndScan();
  }

  List<AppUser> get _filteredPool {
    return _allScopedSalesmen.where((s) {
      if (!_includeBooking && !s.isVanExTruck) return false;
      if (!BranchScopeHelper.matchesBranchFilter(s, _selectedBranchFilter)) {
        return false;
      }
      return true;
    }).toList();
  }

  List<AppUser> get _activeTargetSalesmen {
    final pool = _filteredPool;
    if (_selectAllSalesmen) return pool;
    return pool.where((s) => _selectedSalesmanIds.contains(s.uid)).toList();
  }

  String _salesmanName(AppUser u) {
    final n = u.name?.trim();
    return (n != null && n.isNotEmpty) ? n : u.displaySalesmanCode;
  }

  String _rangeLabel() {
    if (_isSingleDate || _startDate == _endDate) {
      return _displayDateFmt.format(_startDate);
    }
    return '${_displayDateFmt.format(_startDate)} – ${_displayDateFmt.format(_endDate)}';
  }

  Future<void> _loadSalesmenAndScan() async {
    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null) return;

    setState(() {
      _isLoadingSalesmen = true;
      _errorText = null;
    });
    try {
      final companyId = currentUser.companyId?.trim();
      final results = await Future.wait([
        _firestoreService.getBranchesByCompany(companyId),
        (companyId != null && companyId.isNotEmpty)
            ? _firestoreService.getUsersByRoleAndCompany(
                UserRole.salesman,
                companyId,
              )
            : _firestoreService.getUsersByRole(UserRole.salesman),
      ]);
      final branches = results[0] as List<CompanyBranch>;
      final rawSalesmen = results[1] as List<AppUser>;

      final scoped = BranchScopeHelper.filterUsersForViewer(
        rawSalesmen,
        viewer: currentUser,
      )..sort(
          (a, b) => a.displaySalesmanCode
              .toLowerCase()
              .compareTo(b.displaySalesmanCode.toLowerCase()),
        );

      if (!mounted) return;
      setState(() {
        _branches = branches;
        _branchNamesById = {for (final b in branches) b.id: b.name};
        _allScopedSalesmen = scoped;
        _isLoadingSalesmen = false;
      });
      await _scanTransactions();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = 'Failed to load salesmen: $e';
        _isLoadingSalesmen = false;
      });
    }
  }

  Future<void> _scanTransactions() async {
    final targets = _activeTargetSalesmen;
    if (targets.isEmpty) {
      setState(() {
        _cachedRecords = const [];
        _cachedTotalAmount = 0.0;
        _isScanning = false;
      });
      return;
    }

    setState(() {
      _isScanning = true;
      _errorText = null;
    });

    try {
      final startStr = _isoDateFmt.format(_startDate);
      final endStr = _isoDateFmt.format(_isSingleDate ? _startDate : _endDate);
      final ids = targets.map((s) => s.uid).toList();
      final byId = {for (final s in targets) s.uid: s};

      final List<SalesRoute> routes =
          await _firestoreService.getRoutesBySalesmenAndDateRange(
        salesmanIds: ids,
        startDate: startStr,
        endDate: endStr,
      );

      final txsBySalesman = <String, List<RouteTransaction>>{};
      for (final route in routes) {
        if (!byId.containsKey(route.salesmanId)) continue;
        txsBySalesman
            .putIfAbsent(route.salesmanId, () => <RouteTransaction>[])
            .addAll(route.transactions);
      }

      final records = <SalesmanTransactionExportRecord>[];
      var totalAmt = 0.0;
      for (final entry in txsBySalesman.entries) {
        final salesman = byId[entry.key]!;
        final deduped = RouteTransaction.deduplicate(entry.value);
        for (final tx in deduped) {
          records.add(
            SalesmanTransactionExportRecord(
              salesman: salesman,
              transaction: tx,
            ),
          );
          totalAmt += tx.totalAmount;
        }
      }

      if (!mounted) return;
      setState(() {
        _cachedRecords = records;
        _cachedTotalAmount = totalAmt;
        _isScanning = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = 'Failed to scan transactions: $e';
        _isScanning = false;
      });
    }
  }

  Future<void> _pickSingleDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2023),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startDate = _normalizeDate(picked);
      _endDate = _startDate;
    });
    await _scanTransactions();
  }

  Future<void> _pickDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: DateTimeRange(start: _startDate, end: _endDate),
      firstDate: DateTime(2023),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startDate = _normalizeDate(picked.start);
      _endDate = _normalizeDate(picked.end);
    });
    await _scanTransactions();
  }

  Future<void> _openSalesmanMultiSelectDialog() async {
    final pool = _filteredPool;
    final tempSelected = _selectAllSalesmen
        ? pool.map((s) => s.uid).toSet()
        : Set<String>.from(_selectedSalesmanIds);
    final searchCtrl = TextEditingController();

    try {
      final applied = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            final q = searchCtrl.text.trim().toLowerCase();
            final visible = q.isEmpty
                ? pool
                : pool.where((s) {
                    final hay =
                        '${s.name ?? ''} ${s.displaySalesmanCode} ${s.email}'
                            .toLowerCase();
                    return hay.contains(q);
                  }).toList();

            return AlertDialog(
              title: const Text('Select Salesmen for Validation'),
              content: SizedBox(
                width: 480,
                height: 440,
                child: Column(
                  children: [
                    TextField(
                      controller: searchCtrl,
                      onChanged: (_) => setDialogState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Search by name or salesman code...',
                        prefixIcon: Icon(Icons.search, size: 18),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        TextButton(
                          onPressed: () => setDialogState(() {
                            tempSelected.addAll(visible.map((s) => s.uid));
                          }),
                          child: const Text('Select Visible'),
                        ),
                        TextButton(
                          onPressed: () => setDialogState(() {
                            tempSelected.removeAll(visible.map((s) => s.uid));
                          }),
                          child: const Text('Clear Visible'),
                        ),
                        const Spacer(),
                        Text(
                          '${tempSelected.length} / ${pool.length} selected',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: visible.isEmpty
                          ? Center(
                              child: Text(
                                'No salesmen match your filter.',
                                style: TextStyle(color: Colors.grey.shade600),
                              ),
                            )
                          : ListView.builder(
                              itemCount: visible.length,
                              itemBuilder: (_, i) {
                                final s = visible[i];
                                final checked = tempSelected.contains(s.uid);
                                final bName = s.branchId != null
                                    ? _branchNamesById[s.branchId!]
                                    : null;
                                return CheckboxListTile(
                                  dense: true,
                                  value: checked,
                                  title: Text(
                                    _salesmanName(s),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  subtitle: Text(
                                    '${s.displaySalesmanCode}${bName != null ? ' • $bName' : ''} • ${classificationLabel(s.salesmanClassification)}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  onChanged: (v) {
                                    setDialogState(() {
                                      if (v == true) {
                                        tempSelected.add(s.uid);
                                      } else {
                                        tempSelected.remove(s.uid);
                                      }
                                    });
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Apply Selection'),
                ),
              ],
            );
          },
        ),
      );
      if (applied != true || !mounted) return;

      setState(() {
        _selectedSalesmanIds
          ..clear()
          ..addAll(tempSelected);
        _selectAllSalesmen = tempSelected.length == pool.length && pool.isNotEmpty;
      });
      await _scanTransactions();
    } finally {
      searchCtrl.dispose();
    }
  }

  Future<void> _handleExportValidation() async {
    if (_isExporting || _cachedRecords.isEmpty) return;
    setState(() => _isExporting = true);
    try {
      final targets = _activeTargetSalesmen;
      final prefix = _selectAllSalesmen
          ? 'dms_validation_all'
          : (targets.length == 1
              ? 'dms_validation_${targets.first.displaySalesmanCode}'
              : 'dms_validation_${targets.length}_salesmen');
      final res = await _exportService.exportTransactions(
        records: _cachedRecords,
        startDate: _startDate,
        endDate: _isSingleDate ? _startDate : _endDate,
        filePrefix: prefix,
        branchNamesById: _branchNamesById,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Exported ${res.invoiceCount} invoice(s) (${res.lineItemCount} items) to ${res.fileName}.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _handleImportMissingTransactions() async {
    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null) return;

    final pool = _filteredPool;
    if (pool.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No salesmen available in the current filter.'),
        ),
      );
      return;
    }

    // Default directly to Bulk Multi-Salesman Import (by Salesman Code & Date),
    // with a 1-click switch to Single Salesman mode inside the header.
    final bulkOutcome = await showBulkTransactionImportDialog(
      context: context,
      salesmen: pool,
      initialFallbackDate: _startDate,
      branchNamesById: _branchNamesById,
      companyId: currentUser.companyId,
      actorUid: currentUser.uid,
      actorName: currentUser.name?.trim().isNotEmpty == true
          ? currentUser.name!.trim()
          : currentUser.email,
      allowSwitchToSingleMode: true,
    );

    if (bulkOutcome == null || !mounted) return;
    if (bulkOutcome.switchedToSingleMode) {
      await _handleSingleSalesmanImport(currentUser, pool);
      return;
    }

    if (bulkOutcome.importedInvoices > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Bulk imported ${bulkOutcome.importedInvoices} missing invoice(s) across ${bulkOutcome.affectedSalesmen} salesman(s).',
          ),
        ),
      );
      await _scanTransactions();
    }
  }

  Future<void> _handleSingleSalesmanImport(
    AppUser currentUser,
    List<AppUser> pool,
  ) async {

    DateTime chosenDate = _startDate;
    String? chosenSalesmanId =
        (!_selectAllSalesmen && _activeTargetSalesmen.length == 1)
            ? _activeTargetSalesmen.first.uid
            : pool.first.uid;
    final searchCtrl = TextEditingController();

    AppUser? selectedSalesman;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            final q = searchCtrl.text.trim().toLowerCase();
            final matching = q.isEmpty
                ? pool
                : pool.where((s) {
                    final hay =
                        '${s.name ?? ''} ${s.displaySalesmanCode} ${s.email}'
                            .toLowerCase();
                    return hay.contains(q);
                  }).toList();
            if (matching.isNotEmpty &&
                !matching.any((s) => s.uid == chosenSalesmanId)) {
              chosenSalesmanId = matching.first.uid;
            }

            return AlertDialog(
              title: const Text('Import Missing Transactions'),
              content: SizedBox(
                width: 460,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Choose the default Route Date and Salesman for the missing DMS transactions you are about to upload.',
                      style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        const Text(
                          'Target Route Date:',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: ctx,
                              initialDate: chosenDate,
                              firstDate: DateTime(2023),
                              lastDate:
                                  DateTime.now().add(const Duration(days: 365)),
                            );
                            if (picked != null) {
                              setDialogState(
                                () => chosenDate = _normalizeDate(picked),
                              );
                            }
                          },
                          icon: const Icon(Icons.calendar_today, size: 16),
                          label: Text(_displayDateFmt.format(chosenDate)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: searchCtrl,
                      onChanged: (_) => setDialogState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Filter Salesman by Name or Ref Code',
                        prefixIcon: Icon(Icons.search, size: 18),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: matching.any((s) => s.uid == chosenSalesmanId)
                          ? chosenSalesmanId
                          : null,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Target Salesman',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: matching.map((s) {
                        final bName = s.branchId != null
                            ? _branchNamesById[s.branchId!]
                            : null;
                        return DropdownMenuItem<String>(
                          value: s.uid,
                          child: Text(
                            '${_salesmanName(s)} • ${s.displaySalesmanCode}${bName != null ? ' ($bName)' : ''}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: (val) =>
                          setDialogState(() => chosenSalesmanId = val),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  onPressed: chosenSalesmanId == null
                      ? null
                      : () => Navigator.pop(ctx, true),
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Continue to Import Excel / CSV'),
                ),
              ],
            );
          },
        ),
      );

      if (confirmed != true || chosenSalesmanId == null || !mounted) return;
      selectedSalesman =
          pool.where((s) => s.uid == chosenSalesmanId).firstOrNull;
    } finally {
      searchCtrl.dispose();
    }

    if (selectedSalesman == null || !mounted) return;

    final importedCount = await showTransactionImportDialog(
      context: context,
      salesman: selectedSalesman,
      defaultRouteDate: _isoDateFmt.format(chosenDate),
      companyId: currentUser.companyId,
      actorUid: currentUser.uid,
      actorName: currentUser.name?.trim().isNotEmpty == true
          ? currentUser.name!.trim()
          : currentUser.email,
    );

    if (importedCount != null && importedCount > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Imported $importedCount missing invoice(s) for ${_salesmanName(selectedSalesman)} (${selectedSalesman.displaySalesmanCode}).',
          ),
        ),
      );
      await _scanTransactions();
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = context.watch<AuthProvider>().currentUser;
    final visibleBranches = currentUser == null
        ? const <CompanyBranch>[]
        : BranchScopeHelper.visibleBranchesForViewer(
            _branches,
            currentUser,
            activeOnly: false,
          );
    final poolCount = _filteredPool.length;
    final targetCount = _activeTargetSalesmen.length;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.purple.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: Colors.purple.shade50,
                  child: Icon(
                    Icons.fact_check_outlined,
                    color: Colors.purple.shade700,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '6. Transaction Validation (DMS Reconciliation)',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Export existing Agile transactions by single date or date range for all/selected salesmen (with DMS Salesman Reference Codes), then upload missing transactions from Excel/CSV.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.black54,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh Transaction Validation Scan',
                  onPressed:
                      (_isLoadingSalesmen || _isScanning) ? null : _scanTransactions,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: true,
                      label: Text('Single Date'),
                      icon: Icon(Icons.today, size: 16),
                    ),
                    ButtonSegment(
                      value: false,
                      label: Text('Date Range'),
                      icon: Icon(Icons.date_range, size: 16),
                    ),
                  ],
                  selected: {_isSingleDate},
                  onSelectionChanged: (_isScanning || _isExporting)
                      ? null
                      : (sel) {
                          setState(() {
                            _isSingleDate = sel.first;
                            if (_isSingleDate) _endDate = _startDate;
                          });
                          _scanTransactions();
                        },
                ),
                OutlinedButton.icon(
                  onPressed: (_isScanning || _isExporting)
                      ? null
                      : (_isSingleDate ? _pickSingleDate : _pickDateRange),
                  icon: const Icon(Icons.calendar_month, size: 18),
                  label: Text(_rangeLabel()),
                ),
                if (currentUser != null &&
                    BranchScopeHelper.shouldShowBranchFilter(
                      visibleBranches,
                      currentUser,
                    ))
                  BranchFilterDropdown(
                    visibleBranches: visibleBranches,
                    viewer: currentUser,
                    selectedBranchFilter: _selectedBranchFilter,
                    compact: true,
                    onChanged: (val) {
                      setState(() {
                        _selectedBranchFilter = val;
                        _selectAllSalesmen = true;
                        _selectedSalesmanIds.clear();
                      });
                      _scanTransactions();
                    },
                  ),
                OutlinedButton.icon(
                  onPressed: _isLoadingSalesmen || _isScanning
                      ? null
                      : _openSalesmanMultiSelectDialog,
                  icon: const Icon(Icons.people_alt_outlined, size: 18),
                  label: Text(
                    _selectAllSalesmen
                        ? 'All Salesmen ($poolCount)'
                        : 'Selected Salesmen ($targetCount / $poolCount)',
                  ),
                ),
                FilterChip(
                  selected: _includeBooking,
                  label: const Text('Include Booking'),
                  onSelected: (_isLoadingSalesmen || _isScanning)
                      ? null
                      : (v) {
                          setState(() {
                            _includeBooking = v;
                            _selectAllSalesmen = true;
                            _selectedSalesmanIds.clear();
                          });
                          _scanTransactions();
                        },
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_isLoadingSalesmen || _isScanning)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: LinearProgressIndicator(),
              )
            else if (_errorText != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Text(
                  _errorText!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.red.shade900,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  _ValidationChip(
                    icon: Icons.badge_outlined,
                    label: 'Salesmen',
                    value: '$targetCount',
                    color: Colors.purple.shade700,
                  ),
                  _ValidationChip(
                    icon: Icons.receipt_long_outlined,
                    label: 'Existing Invoices',
                    value: '${_cachedRecords.length}',
                    color: Colors.indigo.shade700,
                  ),
                  _ValidationChip(
                    icon: Icons.payments_outlined,
                    label: 'Total Sales',
                    value: '₱${_moneyFmt.format(_cachedTotalAmount)}',
                    color: Colors.teal.shade700,
                  ),
                ],
              ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                OutlinedButton.icon(
                  onPressed: (_isLoadingSalesmen || _isScanning || _isExporting)
                      ? null
                      : _handleImportMissingTransactions,
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Import Missing Transactions'),
                ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.purple.shade700,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (_isLoadingSalesmen ||
                          _isScanning ||
                          _isExporting ||
                          _cachedRecords.isEmpty)
                      ? null
                      : _handleExportValidation,
                  icon: _isExporting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.download_outlined, size: 18),
                  label: Text(
                    _isExporting
                        ? 'Exporting...'
                        : 'Export Existing Transactions (.xlsx)',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ValidationChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _ValidationChip({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Text(
            '$label: ',
            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
