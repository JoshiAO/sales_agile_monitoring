import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/item_masterdata_service.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';

/// Opens the Superuser-only Transaction Attribute Override dialog allowing full
/// editing of any transaction (SFA-captured, manual, or imported), including
/// Invoice Code, Route Date (with atomic move between route documents),
/// customer details, sales rep, line items, SI numbers, and GPS coordinates.
///
/// Returns `true` when changes were saved to Firestore.
Future<bool> showSuperuserTransactionOverrideDialog(
  BuildContext context, {
  required AppUser salesman,
  required AppUser actor,
  required List<SalesRoute> salesmanRoutes,
  required List<RouteTransaction> allSalesmanTransactions,
  required RouteTransaction transaction,
}) async {
  if (actor.role != UserRole.superuser) return false;
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SuperuserTransactionOverrideDialog(
      salesman: salesman,
      actor: actor,
      salesmanRoutes: salesmanRoutes,
      allSalesmanTransactions: allSalesmanTransactions,
      transaction: transaction,
    ),
  );
  return saved == true;
}

class _OverrideLineDraft {
  String code;
  String description;
  double qty;
  String uom;
  double unitPrice;
  double totalAmount;

  _OverrideLineDraft({
    required this.code,
    required this.description,
    required this.qty,
    required this.uom,
    required this.unitPrice,
    required this.totalAmount,
  });
}

class _SuperuserTransactionOverrideDialog extends StatefulWidget {
  final AppUser salesman;
  final AppUser actor;
  final List<SalesRoute> salesmanRoutes;
  final List<RouteTransaction> allSalesmanTransactions;
  final RouteTransaction transaction;

  const _SuperuserTransactionOverrideDialog({
    required this.salesman,
    required this.actor,
    required this.salesmanRoutes,
    required this.allSalesmanTransactions,
    required this.transaction,
  });

  @override
  State<_SuperuserTransactionOverrideDialog> createState() =>
      _SuperuserTransactionOverrideDialogState();
}

class _SuperuserTransactionOverrideDialogState
    extends State<_SuperuserTransactionOverrideDialog> {
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00', 'en_US');
  static final DateFormat _isoDateFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _displayDateFmt = DateFormat('MMM d, yyyy');
  static final DateFormat _invoiceDateFmt =
      DateFormat('dd-MMM-yyyy hh:mm:ss a', 'en_US');

  final FirestoreService _firestore = FirestoreService();
  final ItemMasterdataService _masterdataService = ItemMasterdataService();

  late final TextEditingController _invoiceCodeCtrl;
  late final TextEditingController _invoiceDateCtrl;
  late final TextEditingController _customerNameCtrl;
  late final TextEditingController _customerCodeCtrl;
  late final TextEditingController _addressCtrl;
  late final TextEditingController _tinCtrl;
  late final TextEditingController _salesRepNameCtrl;
  late final TextEditingController _salesRepCodeCtrl;
  late final TextEditingController _printedGrandTotalCtrl;
  late final TextEditingController _latCtrl;
  late final TextEditingController _lonCtrl;
  final TextEditingController _itemSearchCtrl = TextEditingController();
  final TextEditingController _addQtyCtrl = TextEditingController(text: '1');

  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;
  late int _linesPerPage;
  bool _invoiceDateManuallyEdited = false;

  bool _isLoading = true;
  bool _isSaving = false;
  String? _loadError;
  String? _saveError;

  ItemMasterdata _masterdata = ItemMasterdata.empty('');
  SalesmanSiBookletState? _bookletState;
  List<AvailableSiOption> _availableSiOptions = const [];

  String _searchQuery = '';
  ItemMasterEntry? _selectedMasterItem;
  String? _selectedUom;
  String? _itemHint;

  final List<_OverrideLineDraft> _lines = [];
  bool _assignSi = false;
  List<String?> _selectedPageSi = [];

  RouteTransaction get _orig => widget.transaction;

  String get _companyId =>
      (widget.salesman.companyId?.trim().isNotEmpty == true)
          ? widget.salesman.companyId!.trim()
          : (widget.actor.companyId?.trim() ?? '');

  String get _salesmanLabel {
    final n = widget.salesman.name?.trim();
    return (n != null && n.isNotEmpty) ? n : widget.salesman.email;
  }

  int get _pageCount =>
      _lines.isEmpty ? 1 : (((_lines.length - 1) ~/ _linesPerPage) + 1);

  String get _selectedRouteDateStr => _isoDateFmt.format(_selectedDate);

  bool get _isDateChanged => _selectedRouteDateStr != _orig.routeDate.trim();

  String get _originBadgeLabel {
    if (_orig.isManual) return 'Manual';
    if (_orig.isImported) return 'Imported';
    return 'SFA Captured';
  }

  @override
  void initState() {
    super.initState();
    final tx = _orig;
    final parsedRouteDate =
        DateTime.tryParse(tx.routeDate) ?? tx.capturedAt.toLocal();
    _selectedDate = DateTime(
      parsedRouteDate.year,
      parsedRouteDate.month,
      parsedRouteDate.day,
    );
    final capLocal = tx.capturedAt.toLocal();
    _selectedTime = TimeOfDay(hour: capLocal.hour, minute: capLocal.minute);
    _linesPerPage = tx.effectiveLinesPerPage;

    _invoiceCodeCtrl = TextEditingController(text: tx.invoiceCode);
    _invoiceDateCtrl = TextEditingController(text: tx.invoiceDate);
    _customerNameCtrl = TextEditingController(text: tx.customerName);
    _customerCodeCtrl = TextEditingController(text: tx.customerCode);
    _addressCtrl = TextEditingController(text: tx.address);
    _tinCtrl = TextEditingController(text: tx.tin ?? '');
    _salesRepNameCtrl = TextEditingController(text: tx.salesRepName);
    _salesRepCodeCtrl = TextEditingController(text: tx.salesRepCode);
    _printedGrandTotalCtrl = TextEditingController(
      text: tx.printedGrandTotal != null
          ? tx.printedGrandTotal!.toStringAsFixed(2)
          : '',
    );
    _latCtrl = TextEditingController(text: tx.lat.toString());
    _lonCtrl = TextEditingController(text: tx.lon.toString());

    for (final item in tx.items) {
      _lines.add(
        _OverrideLineDraft(
          code: item.code,
          description: item.description,
          qty: item.qty,
          uom: normalizeUom(item.uom),
          unitPrice: item.unitPrice,
          totalAmount: item.totalAmount,
        ),
      );
    }

    _assignSi = tx.hasAnySiAssigned;
    _selectedPageSi = List<String?>.generate(
      _pageCount,
      (i) => i < tx.pageSiNumbers.length ? tx.pageSiNumbers[i] : null,
    );

    _itemSearchCtrl.addListener(() {
      final q = _itemSearchCtrl.text.trim();
      if (q != _searchQuery) {
        setState(() => _searchQuery = q);
      }
    });

    _loadInitialData();
  }

  @override
  void dispose() {
    _invoiceCodeCtrl.dispose();
    _invoiceDateCtrl.dispose();
    _customerNameCtrl.dispose();
    _customerCodeCtrl.dispose();
    _addressCtrl.dispose();
    _tinCtrl.dispose();
    _salesRepNameCtrl.dispose();
    _salesRepCodeCtrl.dispose();
    _printedGrandTotalCtrl.dispose();
    _latCtrl.dispose();
    _lonCtrl.dispose();
    _itemSearchCtrl.dispose();
    _addQtyCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final results = await Future.wait<dynamic>([
        _companyId.isEmpty
            ? Future.value(ItemMasterdata.empty(''))
            : _masterdataService.getRemoteMasterdata(_companyId),
        _firestore.getSalesmanSiBooklets(
          widget.salesman.uid,
          fallbackCompanyId: _companyId,
        ),
      ]);
      final masterdata = results[0] as ItemMasterdata;
      final booklets = results[1] as SalesmanSiBookletState;

      final options = SiSeriesEngine.getAvailableSiOptions(
        state: booklets,
        targetTransaction: _orig,
        allSalesmanTransactions: widget.allSalesmanTransactions,
      );

      if (!mounted) return;
      setState(() {
        _masterdata = masterdata;
        _bookletState = booklets;
        _availableSiOptions = options;
        _syncSiSlotLength();
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Failed to load Item Masterdata / SI Booklets: $e';
        _isLoading = false;
      });
    }
  }

  void _syncSiSlotLength() {
    final targetLen = _pageCount;
    if (_selectedPageSi.length == targetLen) return;
    if (!_assignSi) {
      _selectedPageSi = List<String?>.filled(targetLen, null);
      return;
    }
    _selectedPageSi = List<String?>.generate(
      targetLen,
      (i) => i < _selectedPageSi.length ? _selectedPageSi[i] : null,
    );
  }

  void _autoFillConsecutiveSi(String startingFormatted) {
    final startIdx = _availableSiOptions.indexWhere(
      (o) => o.formatted == startingFormatted,
    );
    final slots = List<String?>.filled(_pageCount, null);
    if (startIdx >= 0) {
      for (var p = 0; p < _pageCount; p++) {
        final optIdx = startIdx + p;
        if (optIdx < _availableSiOptions.length) {
          slots[p] = _availableSiOptions[optIdx].formatted;
        }
      }
    } else {
      slots[0] = startingFormatted;
    }
    _selectedPageSi = slots;
  }

  DateTime _buildCapturedAt() {
    return DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTime.hour,
      _selectedTime.minute,
      _orig.capturedAt.second,
    );
  }

  Future<void> _pickRouteDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2023, 1, 1),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedDate = DateTime(picked.year, picked.month, picked.day);
      if (!_invoiceDateManuallyEdited) {
        _invoiceDateCtrl.text = _invoiceDateFmt.format(_buildCapturedAt());
      }
    });
  }

  Future<void> _pickCapturedTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedTime = picked;
      if (!_invoiceDateManuallyEdited) {
        _invoiceDateCtrl.text = _invoiceDateFmt.format(_buildCapturedAt());
      }
    });
  }

  String? _locateOriginalRouteId() {
    for (final r in widget.salesmanRoutes) {
      if (r.transactions.any((t) => t.transactionId == _orig.transactionId)) {
        return r.routeId;
      }
    }
    return _orig.uploadedRouteId;
  }

  void _selectMasterItem(ItemMasterEntry entry) {
    final uoms = entry.availableUoms;
    setState(() {
      _selectedMasterItem = entry;
      _selectedUom = uoms.isNotEmpty ? uoms.first : 'PC';
      _addQtyCtrl.text = '1';
      _itemHint = null;
    });
  }

  void _addSelectedMasterItem() {
    final item = _selectedMasterItem;
    final uom = _selectedUom;
    if (item == null || uom == null) return;

    final price = item.priceForUom(uom) ?? 0.0;
    final qty = double.tryParse(_addQtyCtrl.text.trim()) ?? 0;
    if (qty <= 0) {
      setState(() => _itemHint = 'Quantity must be greater than 0.');
      return;
    }

    setState(() {
      _lines.add(
        _OverrideLineDraft(
          code: item.code,
          description: item.description,
          qty: qty,
          uom: uom,
          unitPrice: InvoicePaginator.round2(price),
          totalAmount: InvoicePaginator.round2(qty * price),
        ),
      );
      _addQtyCtrl.text = '1';
      _itemHint = null;
      _syncSiSlotLength();
      _saveError = null;
    });
  }

  Future<void> _openLineEditorDialog({int? editIndex}) async {
    final existing = editIndex != null ? _lines[editIndex] : null;
    final codeCtrl = TextEditingController(text: existing?.code ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');
    final qtyCtrl = TextEditingController(
      text: existing != null ? formatQuantity(existing.qty) : '1',
    );
    final priceCtrl = TextEditingController(
      text: existing != null ? existing.unitPrice.toStringAsFixed(2) : '0.00',
    );
    final totalCtrl = TextEditingController(
      text: existing != null ? existing.totalAmount.toStringAsFixed(2) : '0.00',
    );
    var uom = existing?.uom ?? 'PC';
    if (!const ['CS', 'SC', 'PC'].contains(uom)) {
      uom = 'PC';
    }
    var customTotalTouched = false;
    String? errorMsg;

    void recalcTotal() {
      if (customTotalTouched) return;
      final q = double.tryParse(qtyCtrl.text.trim());
      final p = double.tryParse(priceCtrl.text.trim());
      if (q != null && p != null) {
        totalCtrl.text = InvoicePaginator.round2(q * p).toStringAsFixed(2);
      }
    }

    final savedDraft = await showDialog<_OverrideLineDraft>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(
            existing == null ? 'Add Custom Line Item' : 'Edit Line Item',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (errorMsg != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Text(
                        errorMsg!,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.red.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: codeCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Item Code *',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 1,
                        child: DropdownButtonFormField<String>(
                          initialValue: uom,
                          decoration: const InputDecoration(
                            labelText: 'UOM',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: const [
                            DropdownMenuItem(value: 'CS', child: Text('CS')),
                            DropdownMenuItem(value: 'SC', child: Text('SC')),
                            DropdownMenuItem(value: 'PC', child: Text('PC')),
                          ],
                          onChanged: (v) {
                            if (v != null) setDialogState(() => uom = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: descCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Item Description *',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: qtyCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Qty *',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onChanged: (_) => setDialogState(recalcTotal),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Unit Price *',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onChanged: (_) => setDialogState(recalcTotal),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: totalCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Line Amount *',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onChanged: (_) => customTotalTouched = true,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Line Amount auto-updates from Qty × Unit Price, or type an exact SFA rounded amount.',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final code = codeCtrl.text.trim();
                final desc = descCtrl.text.trim();
                final qty = double.tryParse(qtyCtrl.text.trim());
                final price = double.tryParse(priceCtrl.text.trim());
                final total = double.tryParse(totalCtrl.text.trim());
                if (code.isEmpty || desc.isEmpty) {
                  setDialogState(
                    () => errorMsg = 'Item Code and Description are required.',
                  );
                  return;
                }
                if (qty == null || qty <= 0) {
                  setDialogState(() => errorMsg = 'Qty must be > 0.');
                  return;
                }
                if (price == null || price < 0) {
                  setDialogState(() => errorMsg = 'Invalid Unit Price.');
                  return;
                }
                if (total == null || total < 0) {
                  setDialogState(() => errorMsg = 'Invalid Line Amount.');
                  return;
                }
                Navigator.pop(
                  dialogCtx,
                  _OverrideLineDraft(
                    code: code,
                    description: desc,
                    qty: qty,
                    uom: uom,
                    unitPrice: InvoicePaginator.round2(price),
                    totalAmount: InvoicePaginator.round2(total),
                  ),
                );
              },
              child: Text(existing == null ? 'Add Line' : 'Apply'),
            ),
          ],
        ),
      ),
    );

    codeCtrl.dispose();
    descCtrl.dispose();
    qtyCtrl.dispose();
    priceCtrl.dispose();
    totalCtrl.dispose();

    if (savedDraft == null || !mounted) return;
    setState(() {
      if (editIndex != null) {
        _lines[editIndex] = savedDraft;
      } else {
        _lines.add(savedDraft);
      }
      _syncSiSlotLength();
      _saveError = null;
    });
  }

  bool _didSiAssignmentChange(List<String?> nextSlots) {
    final origCount = _orig.pageCount > 0 ? _orig.pageCount : 1;
    final origSlots = List<String?>.generate(
      origCount,
      (i) => i < _orig.pageSiNumbers.length
          ? _orig.pageSiNumbers[i]?.trim()
          : null,
    );
    if (origSlots.length != nextSlots.length) return true;
    for (var i = 0; i < origSlots.length; i++) {
      final a = origSlots[i] ?? '';
      final b = nextSlots[i]?.trim() ?? '';
      if (a != b) return true;
    }
    return false;
  }

  Future<void> _handleSave() async {
    if (_isSaving) return;

    final invoiceCode = _invoiceCodeCtrl.text.trim();
    final invoiceDateStr = _invoiceDateCtrl.text.trim();
    final customerName = _customerNameCtrl.text.trim();
    final customerCode = _customerCodeCtrl.text.trim();
    final address = _addressCtrl.text.trim();
    final tin = _tinCtrl.text.trim();
    final salesRepName = _salesRepNameCtrl.text.trim();
    final salesRepCode = _salesRepCodeCtrl.text.trim();

    if (invoiceCode.isEmpty) {
      setState(() => _saveError = 'Invoice Code is required.');
      return;
    }
    if (customerName.isEmpty) {
      setState(() => _saveError = 'Customer Name is required.');
      return;
    }
    if (_lines.isEmpty) {
      setState(() => _saveError = 'At least one line item is required.');
      return;
    }

    final lat = double.tryParse(_latCtrl.text.trim());
    final lon = double.tryParse(_lonCtrl.text.trim());
    if (lat == null || lon == null || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
      setState(() => _saveError = 'Enter valid Latitude (-90..90) and Longitude (-180..180).');
      return;
    }

    double? printedGrandTotal;
    if (_printedGrandTotalCtrl.text.trim().isNotEmpty) {
      printedGrandTotal = double.tryParse(_printedGrandTotalCtrl.text.trim());
      if (printedGrandTotal == null || printedGrandTotal < 0) {
        setState(() => _saveError = 'Invalid Printed Grand Total value.');
        return;
      }
      printedGrandTotal = InvoicePaginator.round2(printedGrandTotal);
    }

    final rawItems = _lines
        .asMap()
        .entries
        .map(
          (e) => InvoiceLineItem(
            sequence: e.key + 1,
            pageNo: 1,
            code: e.value.code,
            description: e.value.description,
            qty: e.value.qty,
            uom: normalizeUom(e.value.uom),
            unitPrice: InvoicePaginator.round2(e.value.unitPrice),
            totalAmount: InvoicePaginator.round2(e.value.totalAmount),
          ),
        )
        .toList();

    final pages = InvoicePaginator.paginate(
      rawItems,
      linesPerPage: _linesPerPage,
    );
    final paginatedItems = pages.expand((p) => p.items).toList();

    var csQty = 0.0;
    var scQty = 0.0;
    var pcQty = 0.0;
    var totalAmount = 0.0;
    for (final item in paginatedItems) {
      totalAmount += item.totalAmount;
      switch (item.uom) {
        case 'CS':
          csQty += item.qty;
          break;
        case 'SC':
          scQty += item.qty;
          break;
        case 'PC':
          pcQty += item.qty;
          break;
      }
    }
    totalAmount = InvoicePaginator.round2(totalAmount);

    final capturedAt = _buildCapturedAt();
    final effectiveInvoiceDate = invoiceDateStr.isEmpty
        ? _invoiceDateFmt.format(capturedAt)
        : invoiceDateStr;

    final wantAssignedSi = _assignSi &&
        _selectedPageSi.any((s) => s != null && s.trim().isNotEmpty);
    final pickedSlots = wantAssignedSi
        ? List<String?>.generate(
            pages.length,
            (i) => i < _selectedPageSi.length ? _selectedPageSi[i] : null,
          )
        : List<String?>.filled(pages.length, null);

    final siChanged = _didSiAssignmentChange(pickedSlots);

    List<String?> finalPageSi = _orig.pageSiNumbers;
    SalesmanSiBookletState? updatedBookletState;
    var nextSiRevision = _orig.siRevision;

    try {
      if (siChanged) {
        final bookletState = _bookletState;
        if (wantAssignedSi) {
          if (bookletState == null || !bookletState.hasBooklets) {
            throw StateError(
              'This salesman has no SI booklets configured. Uncheck "Assign SI Numbers" to save unassigned.',
            );
          }
          if (pickedSlots.any((s) => s == null || s.trim().isEmpty)) {
            throw StateError(
              'Please pick an SI number for all ${pages.length} page(s), or uncheck "Assign SI Numbers".',
            );
          }

          // Release all original SIs first (safe even if pageCount shrank!)
          var workingState = bookletState;
          if (_orig.hasAnySiAssigned) {
            final released = SiSeriesEngine.removeSiFromTransaction(
              state: workingState,
              transaction: _orig,
              now: DateTime.now(),
            );
            workingState = released.updatedState;
          }

          final clearedProbe = _orig.copyWith(
            pageCount: pages.length,
            linesPerPage: _linesPerPage,
            pageSiNumbers: List<String?>.filled(pages.length, null),
          );
          final overwrite = SiSeriesEngine.adjustTransactionSiManually(
            state: workingState,
            transaction: clearedProbe,
            newPageSiNumbers: pickedSlots,
            allSalesmanTransactions: widget.allSalesmanTransactions,
            now: DateTime.now(),
          );
          finalPageSi = overwrite.updatedTransaction.pageSiNumbers;
          updatedBookletState = overwrite.updatedState;
          nextSiRevision = _orig.siRevision + 1;
        } else {
          // User removed SI assignment
          if (_orig.hasAnySiAssigned &&
              bookletState != null &&
              bookletState.hasBooklets) {
            final removed = SiSeriesEngine.removeSiFromTransaction(
              state: bookletState,
              transaction: _orig,
              now: DateTime.now(),
            );
            updatedBookletState = removed.updatedState;
            nextSiRevision = _orig.siRevision + 1;
          }
          finalPageSi = const [];
        }
      }
    } catch (e) {
      setState(() {
        _saveError = e.toString().replaceFirst('Bad state: ', '');
      });
      return;
    }

    // Build full updated transaction while preserving original transactionId,
    // origin flags (isManual/isImported), telemetry, and void history.
    final updatedTx = RouteTransaction(
      transactionId: _orig.transactionId,
      routeDate: _selectedRouteDateStr,
      salesRepName: salesRepName,
      salesRepCode: salesRepCode,
      customerName: customerName,
      customerCode: customerCode,
      address: address,
      tin: tin.isEmpty ? null : tin,
      invoiceCode: invoiceCode,
      invoiceDate: effectiveInvoiceDate,
      items: List.unmodifiable(paginatedItems),
      csQty: InvoicePaginator.round2(csQty),
      scQty: InvoicePaginator.round2(scQty),
      pcQty: InvoicePaginator.round2(pcQty),
      totalAmount: totalAmount,
      printedGrandTotal: printedGrandTotal,
      pageCount: pages.length,
      linesPerPage: _linesPerPage,
      lat: lat,
      lon: lon,
      accuracyMeters: _orig.accuracyMeters,
      capturedAt: capturedAt,
      batteryLevel: _orig.batteryLevel,
      isMobileDataOn: _orig.isMobileDataOn,
      isWifiOn: _orig.isWifiOn,
      pageSiNumbers: finalPageSi,
      voidedSiEntries: _orig.voidedSiEntries,
      siConflict: siChanged ? false : _orig.siConflict,
      siRevision: nextSiRevision,
      isManual: _orig.isManual,
      isImported: _orig.isImported,
      createdBy: _orig.createdBy,
      createdByName: _orig.createdByName,
      uploadStatus: _orig.uploadStatus,
      uploadedRouteId: _orig.uploadedRouteId,
      needsRemoteUpdate: _orig.needsRemoteUpdate,
    );

    setState(() {
      _isSaving = true;
      _saveError = null;
    });

    try {
      await _firestore.overrideTransactionAtomic(
        salesman: widget.salesman,
        originalTransaction: _orig,
        updatedTransaction: updatedTx,
        originalRouteId: _locateOriginalRouteId(),
        companyId: _companyId,
        updatedBookletState: updatedBookletState,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saveError = e.toString().replaceFirst('Bad state: ', '');
        _isSaving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = (size.width - 32).clamp(360.0, 960.0);
    final dialogHeight = (size.height * 0.92).clamp(480.0, 860.0);

    final totalAmount = InvoicePaginator.round2(
      _lines.fold<double>(0.0, (s, l) => s + l.totalAmount),
    );
    final vatable = InvoicePaginator.round2(totalAmount / 1.12);
    final vat = InvoicePaginator.round2(totalAmount - vatable);
    final csTotal = _lines
        .where((l) => l.uom == 'CS')
        .fold<double>(0.0, (s, l) => s + l.qty);
    final scTotal = _lines
        .where((l) => l.uom == 'SC')
        .fold<double>(0.0, (s, l) => s + l.qty);
    final pcTotal = _lines
        .where((l) => l.uom == 'PC')
        .fold<double>(0.0, (s, l) => s + l.qty);

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
              color: Colors.deepPurple.shade800,
              child: Row(
                children: [
                  const Icon(
                    Icons.admin_panel_settings_outlined,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              'Superuser Transaction Override',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                _originBadgeLabel,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$_salesmanLabel  •  Original: ${_orig.invoiceCode} (${_orig.routeDate})',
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
                  IconButton(
                    tooltip: 'Close',
                    onPressed:
                        _isSaving ? null : () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close, color: Colors.white),
                  ),
                ],
              ),
            ),

            // Body
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _loadError != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _loadError!,
                                  style: const TextStyle(color: Colors.red),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 12),
                                FilledButton(
                                  onPressed: _loadInitialData,
                                  child: const Text('Retry'),
                                ),
                              ],
                            ),
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_saveError != null) ...[
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.red.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                    border:
                                        Border.all(color: Colors.red.shade200),
                                  ),
                                  child: Text(
                                    _saveError!,
                                    style: TextStyle(
                                      color: Colors.red.shade900,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],

                              _buildInvoiceIdentitySection(),
                              const SizedBox(height: 14),
                              _buildCustomerAndRepSection(),
                              const SizedBox(height: 14),
                              _buildLineItemsSection(
                                totalAmount: totalAmount,
                                vatable: vatable,
                                vat: vat,
                                csTotal: csTotal,
                                scTotal: scTotal,
                                pcTotal: pcTotal,
                              ),
                              const SizedBox(height: 14),
                              _buildSiSection(),
                              const SizedBox(height: 14),
                              _buildGpsSection(),
                            ],
                          ),
                        ),
            ),

            // Footer
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Total: ₱${_moneyFmt.format(totalAmount)}  •  '
                      '${_lines.length} line(s)  •  $_pageCount page(s)'
                      '${_isDateChanged ? '  •  Moving to $_selectedRouteDateStr' : ''}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: Colors.deepPurple.shade900,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed:
                        _isSaving ? null : () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.deepPurple.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (_isLoading || _isSaving || _loadError != null)
                        ? null
                        : _handleSave,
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
                      _isSaving ? 'Applying Override...' : 'Save Override',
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

  Widget _buildInvoiceIdentitySection() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.deepPurple.shade50.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.deepPurple.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.receipt_long_outlined,
                size: 18,
                color: Colors.deepPurple.shade800,
              ),
              const SizedBox(width: 6),
              const Text(
                'Invoice Identity & Schedule',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              if (_isDateChanged)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade100,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.amber.shade400),
                  ),
                  child: Text(
                    'Move route: ${_orig.routeDate} → $_selectedRouteDateStr',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Colors.amber.shade900,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _invoiceCodeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Invoice Code *',
                    hintText: 'e.g., CBINV2612150001',
                    prefixIcon: Icon(Icons.tag, size: 18),
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 14,
                    ),
                  ),
                  onPressed: _pickRouteDate,
                  icon: const Icon(Icons.calendar_today, size: 15),
                  label: Text(
                    'Route Date: ${_displayDateFmt.format(_selectedDate)}',
                    style: const TextStyle(fontSize: 12.5),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 14,
                  ),
                ),
                onPressed: _pickCapturedTime,
                icon: const Icon(Icons.access_time, size: 15),
                label: Text(
                  _selectedTime.format(context),
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _invoiceDateCtrl,
                  onChanged: (_) => _invoiceDateManuallyEdited = true,
                  decoration: const InputDecoration(
                    labelText: 'Invoiced Date Display',
                    hintText: 'dd-MMM-yyyy hh:mm:ss a',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 1,
                child: DropdownButtonFormField<int>(
                  initialValue: _linesPerPage.clamp(5, 25),
                  decoration: const InputDecoration(
                    labelText: 'Lines / Page',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                  items: [
                    for (var n = 5; n <= 25; n++)
                      DropdownMenuItem(value: n, child: Text('$n lines')),
                  ],
                  onChanged: (val) {
                    if (val == null) return;
                    setState(() {
                      _linesPerPage = val;
                      _syncSiSlotLength();
                    });
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _printedGrandTotalCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Printed Grand Total (Opt.)',
                    hintText: 'Leave blank for auto sum',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCustomerAndRepSection() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.storefront_outlined,
                size: 18,
                color: Color(0xFF0F766E),
              ),
              SizedBox(width: 6),
              Text(
                'Customer & Sales Rep Details',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _customerNameCtrl,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Registered Customer Name *',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 1,
                child: TextField(
                  controller: _customerCodeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Customer Code',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _addressCtrl,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Address',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 1,
                child: TextField(
                  controller: _tinCtrl,
                  decoration: const InputDecoration(
                    labelText: 'TIN',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _salesRepNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Sales Rep Name',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 1,
                child: TextField(
                  controller: _salesRepCodeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Sales Rep Code',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLineItemsSection({
    required double totalAmount,
    required double vatable,
    required double vat,
    required double csTotal,
    required double scTotal,
    required double pcTotal,
  }) {
    final q = _searchQuery.toLowerCase();
    final matches = _masterdata.items.where((entry) {
      if (q.isEmpty) return false;
      return entry.code.toLowerCase().contains(q) ||
          entry.description.toLowerCase().contains(q);
    }).take(12).toList();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.indigo.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.inventory_2_outlined,
                size: 18,
                color: Colors.indigo.shade700,
              ),
              const SizedBox(width: 6),
              Text(
                'Line Items (${_lines.length})',
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _openLineEditorDialog(),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add Custom Item'),
              ),
            ],
          ),
          if (_masterdata.items.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _itemSearchCtrl,
                    decoration: InputDecoration(
                      hintText:
                          'Search Item Masterdata (${_masterdata.itemCount} items) by code or description...',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              onPressed: () {
                                _itemSearchCtrl.clear();
                                setState(() => _selectedMasterItem = null);
                              },
                              icon: const Icon(Icons.clear, size: 16),
                            )
                          : null,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            if (matches.isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                constraints: const BoxConstraints(maxHeight: 140),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: matches.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final entry = matches[idx];
                    final isSel = _selectedMasterItem?.code == entry.code;
                    return ListTile(
                      dense: true,
                      selected: isSel,
                      selectedTileColor: Colors.indigo.shade50,
                      title: Text(
                        '${entry.code} — ${entry.description}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        entry.availableUoms
                            .map((u) =>
                                '$u: ₱${_moneyFmt.format(entry.priceForUom(u) ?? 0)}')
                            .join('  •  '),
                        style: const TextStyle(fontSize: 11),
                      ),
                      onTap: () => _selectMasterItem(entry),
                    );
                  },
                ),
              ),
            ],
            if (_selectedMasterItem != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.indigo.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.indigo.shade200),
                ),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${_selectedMasterItem!.code} — ${_selectedMasterItem!.description}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(
                      width: 80,
                      child: TextField(
                        controller: _addQtyCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Qty',
                          border: OutlineInputBorder(),
                          filled: true,
                          fillColor: Colors.white,
                          isDense: true,
                        ),
                      ),
                    ),
                    DropdownButton<String>(
                      value: _selectedUom,
                      items: _selectedMasterItem!.availableUoms
                          .map((u) =>
                              DropdownMenuItem(value: u, child: Text(u)))
                          .toList(),
                      onChanged: (v) => setState(() => _selectedUom = v),
                    ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _addSelectedMasterItem,
                      icon: const Icon(Icons.add_shopping_cart, size: 16),
                      label: const Text('Add'),
                    ),
                  ],
                ),
              ),
            ],
            if (_itemHint != null) ...[
              const SizedBox(height: 6),
              Text(
                _itemHint!,
                style: TextStyle(fontSize: 12, color: Colors.red.shade700),
              ),
            ],
          ],
          const SizedBox(height: 12),
          if (_lines.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'No line items. Search Item Masterdata or click "Add Custom Item".',
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 12.5),
                ),
              ),
            )
          else
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < _lines.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 28,
                            child: Text(
                              '${i + 1}.',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${_lines[i].code} — ${_lines[i].description}',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  '${formatQuantity(_lines[i].qty)} ${_lines[i].uom}  ×  ₱${_moneyFmt.format(_lines[i].unitPrice)}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            '₱${_moneyFmt.format(_lines[i].totalAmount)}',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: Colors.teal.shade800,
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'Edit Line Item',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              Icons.edit_outlined,
                              size: 18,
                              color: Colors.indigo.shade700,
                            ),
                            onPressed: () => _openLineEditorDialog(editIndex: i),
                          ),
                          IconButton(
                            tooltip: 'Remove Line Item',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: Colors.red.shade700,
                            ),
                            onPressed: () {
                              setState(() {
                                _lines.removeAt(i);
                                _syncSiSlotLength();
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              Text(
                'CS: ${formatQuantity(csTotal)}  •  SC: ${formatQuantity(scTotal)}  •  PC: ${formatQuantity(pcTotal)}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.indigo.shade800,
                ),
              ),
              Text(
                'Vatable: ₱${_moneyFmt.format(vatable)}  •  VAT (12%): ₱${_moneyFmt.format(vat)}  •  Total: ₱${_moneyFmt.format(totalAmount)}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.teal.shade800,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSiSection() {
    final hasBooklets = _bookletState?.hasBooklets == true;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.format_list_numbered_rounded,
                size: 18,
                color: Colors.red.shade700,
              ),
              const SizedBox(width: 6),
              Text(
                'Sales Invoice (SI) Numbering ($_pageCount page${_pageCount == 1 ? '' : 's'})',
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              Switch(
                value: _assignSi,
                onChanged: !hasBooklets
                    ? null
                    : (v) {
                        setState(() {
                          _assignSi = v;
                          if (v) {
                            _syncSiSlotLength();
                            if (_selectedPageSi.every((s) => s == null) &&
                                _availableSiOptions.isNotEmpty) {
                              _autoFillConsecutiveSi(
                                _availableSiOptions.first.formatted,
                              );
                            }
                          } else {
                            _selectedPageSi =
                                List<String?>.filled(_pageCount, null);
                          }
                        });
                      },
              ),
            ],
          ),
          if (!hasBooklets)
            Text(
              'No SI booklets configured for this salesman.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            )
          else if (_assignSi) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (var p = 0; p < _pageCount; p++)
                  SizedBox(
                    width: 230,
                    child: DropdownButtonFormField<String?>(
                      initialValue: _availableSiOptions.any(
                        (o) => o.formatted == _selectedPageSi[p],
                      )
                          ? _selectedPageSi[p]
                          : null,
                      decoration: InputDecoration(
                        labelText: 'Page ${p + 1} SI No.',
                        border: const OutlineInputBorder(),
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('— Select SI —'),
                        ),
                        for (final opt in _availableSiOptions)
                          DropdownMenuItem<String?>(
                            value: opt.formatted,
                            child: Text(
                              '${opt.formatted}${opt.isCurrentlyAssignedToTarget ? ' (current)' : (opt.isReleasedGap ? ' (released)' : '')}',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                      ],
                      onChanged: (val) {
                        setState(() {
                          _selectedPageSi[p] = val;
                          if (p == 0 && val != null && _pageCount > 1) {
                            _autoFillConsecutiveSi(val);
                          }
                        });
                      },
                    ),
                  ),
              ],
            ),
          ] else
            Text(
              'SI assignment disabled — saving will leave/clear SI numbers unassigned (releasing any previously assigned SI back to the booklet).',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
        ],
      ),
    );
  }

  Widget _buildGpsSection() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.location_on_outlined,
                size: 18,
                color: Colors.teal.shade700,
              ),
              const SizedBox(width: 6),
              const Text(
                'GPS Coordinates (Optional Override)',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _latCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[-0-9.]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Latitude',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _lonCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[-0-9.]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Longitude',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

