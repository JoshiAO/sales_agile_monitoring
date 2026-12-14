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
import 'package:compact_sales_monitoring/services/si_line_config_service.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';

/// Opens the Manual Transaction creation / edit dialog for Superusers & Encoders.
/// Returns `true` when a manual transaction was saved cleanly.
Future<bool> showManualTransactionDialog(
  BuildContext context, {
  required AppUser salesman,
  required AppUser actor,
  required List<SalesRoute> salesmanRoutes,
  required List<RouteTransaction> allSalesmanTransactions,
  required DateTime initialDate,
  required DateTime minDate,
  required DateTime maxDate,
  RouteTransaction? existingTransaction,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ManualTransactionDialog(
      salesman: salesman,
      actor: actor,
      salesmanRoutes: salesmanRoutes,
      allSalesmanTransactions: allSalesmanTransactions,
      initialDate: initialDate,
      minDate: minDate,
      maxDate: maxDate,
      existingTransaction: existingTransaction,
    ),
  );
  return saved == true;
}

class _ManualLineDraft {
  final String code;
  final String description;
  final String uom;
  final int qty;
  final double unitPrice;

  const _ManualLineDraft({
    required this.code,
    required this.description,
    required this.uom,
    required this.qty,
    required this.unitPrice,
  });

  double get lineTotal => InvoicePaginator.round2(qty * unitPrice);

  _ManualLineDraft copyWith({int? qty}) {
    return _ManualLineDraft(
      code: code,
      description: description,
      uom: uom,
      qty: qty ?? this.qty,
      unitPrice: unitPrice,
    );
  }
}

class _ManualTransactionDialog extends StatefulWidget {
  final AppUser salesman;
  final AppUser actor;
  final List<SalesRoute> salesmanRoutes;
  final List<RouteTransaction> allSalesmanTransactions;
  final DateTime initialDate;
  final DateTime minDate;
  final DateTime maxDate;
  final RouteTransaction? existingTransaction;

  const _ManualTransactionDialog({
    required this.salesman,
    required this.actor,
    required this.salesmanRoutes,
    required this.allSalesmanTransactions,
    required this.initialDate,
    required this.minDate,
    required this.maxDate,
    this.existingTransaction,
  });

  @override
  State<_ManualTransactionDialog> createState() =>
      _ManualTransactionDialogState();
}

class _ManualTransactionDialogState extends State<_ManualTransactionDialog> {
  static final NumberFormat _moneyFormat = NumberFormat('#,##0.00', 'en_US');
  static final DateFormat _dateFormat = DateFormat('yyyy-MM-dd');
  static final DateFormat _displayDateFormat = DateFormat('MMM d, yyyy');

  final FirestoreService _firestore = FirestoreService();
  final ItemMasterdataService _masterdataService = ItemMasterdataService();

  late final TextEditingController _registeredNameCtrl;
  late final TextEditingController _addressCtrl;
  late final TextEditingController _tinCtrl;
  late final TextEditingController _customerCodeCtrl;
  final TextEditingController _itemSearchCtrl = TextEditingController();
  final TextEditingController _qtyCtrl = TextEditingController(text: '1');

  late DateTime _selectedDate;
  late String _invoiceCode;
  bool _isLoading = true;
  bool _isSaving = false;
  String? _loadError;
  String? _saveError;

  ItemMasterdata _masterdata = ItemMasterdata.empty('');
  SalesmanSiBookletState? _bookletState;
  List<AvailableSiOption> _availableSiOptions = const [];
  int _linesPerPage = InvoicePaginator.maxLinesPerPage;

  String _searchQuery = '';
  ItemMasterEntry? _selectedMasterItem;
  String? _selectedUom;
  String? _itemHint;

  final List<_ManualLineDraft> _lines = [];
  bool _assignSi = true;
  List<String?> _selectedPageSi = [null];

  bool get _isEdit => widget.existingTransaction != null;

  String get _companyId =>
      (widget.salesman.companyId?.trim().isNotEmpty == true)
          ? widget.salesman.companyId!.trim()
          : (widget.actor.companyId?.trim() ?? '');

  String get _salesmanLabel {
    final n = widget.salesman.name?.trim();
    if (n != null && n.isNotEmpty) return n;
    return widget.salesman.email;
  }

  int get _pageCount => _lines.isEmpty
      ? 1
      : (((_lines.length - 1) ~/ _linesPerPage) + 1);

  @override
  void initState() {
    super.initState();
    final existing = widget.existingTransaction;
    final now = DateTime.now();

    if (existing != null) {
      _selectedDate =
          DateTime.tryParse(existing.routeDate) ?? widget.initialDate;
      _invoiceCode = existing.invoiceCode;
      _registeredNameCtrl = TextEditingController(text: existing.customerName);
      _addressCtrl = TextEditingController(text: existing.address);
      _tinCtrl = TextEditingController(text: existing.tin ?? '');
      _customerCodeCtrl = TextEditingController(
        text: existing.customerCode.isEmpty ? 'NEW' : existing.customerCode,
      );
      for (final item in existing.items) {
        _lines.add(
          _ManualLineDraft(
            code: item.code,
            description: item.description,
            uom: normalizeUom(item.uom),
            qty: item.qty.round().clamp(1, 999999),
            unitPrice: item.unitPrice,
          ),
        );
      }
      _assignSi = existing.hasAnySiAssigned;
      _selectedPageSi = List<String?>.generate(
        _pageCount,
        (i) => i < existing.pageSiNumbers.length
            ? existing.pageSiNumbers[i]
            : null,
      );
    } else {
      _selectedDate = widget.initialDate;
      _invoiceCode =
          'MANUAL-${DateFormat('yyyyMMdd-HHmmss').format(now)}';
      _registeredNameCtrl = TextEditingController();
      _addressCtrl = TextEditingController();
      _tinCtrl = TextEditingController();
      _customerCodeCtrl = TextEditingController(text: 'NEW');
      _assignSi = true;
      _selectedPageSi = [null];
    }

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
    _registeredNameCtrl.dispose();
    _addressCtrl.dispose();
    _tinCtrl.dispose();
    _customerCodeCtrl.dispose();
    _itemSearchCtrl.dispose();
    _qtyCtrl.dispose();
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
        SiLineConfigService().getConfig(),
      ]);
      final masterdata = results[0] as ItemMasterdata;
      final booklets = results[1] as SalesmanSiBookletState;
      final siLineConfig = results[2] as SiLineConfig;
      final resolvedLinesPerPage = widget.existingTransaction?.linesPerPage ??
          siLineConfig.linesPerPageForBranch(widget.salesman.branchId);
      final initialPages = _lines.isEmpty
          ? 1
          : (((_lines.length - 1) ~/ resolvedLinesPerPage) + 1);

      // Build dummy/existing transaction to query available SI options cleanly.
      final probeTx = widget.existingTransaction ??
          RouteTransaction(
            transactionId: 'manual_probe',
            routeDate: _dateFormat.format(_selectedDate),
            salesRepName: _salesmanLabel,
            salesRepCode: widget.salesman.fsName ?? '',
            customerName: '',
            customerCode: 'NEW',
            address: '',
            invoiceCode: _invoiceCode,
            invoiceDate: '',
            items: const [],
            csQty: 0,
            scQty: 0,
            pcQty: 0,
            totalAmount: 0,
            pageCount: initialPages,
            linesPerPage: resolvedLinesPerPage,
            lat: 0,
            lon: 0,
            capturedAt: DateTime.now(),
          );

      final options = SiSeriesEngine.getAvailableSiOptions(
        state: booklets,
        targetTransaction: probeTx,
        allSalesmanTransactions: widget.allSalesmanTransactions,
      );

      if (!mounted) return;
      setState(() {
        _linesPerPage = resolvedLinesPerPage;
        _masterdata = masterdata;
        _bookletState = booklets;
        _availableSiOptions = options;
        if (_selectedPageSi.length != _pageCount) {
          final nextSlots = List<String?>.filled(_pageCount, null);
          for (var i = 0; i < nextSlots.length && i < _selectedPageSi.length; i++) {
            nextSlots[i] = _selectedPageSi[i];
          }
          _selectedPageSi = nextSlots;
        }
        if (!_isEdit && options.isEmpty) {
          _assignSi = false;
          _selectedPageSi = List<String?>.filled(_pageCount, null);
        } else if (!_isEdit && options.isNotEmpty) {
          // Default to first available SI number (consecutive auto-fill)
          _autoFillConsecutiveSi(options.first.formatted);
        }
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Failed to load Item Masterdata or SI Booklets: $e';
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

    if (_selectedPageSi.isNotEmpty &&
        _selectedPageSi.first != null &&
        _selectedPageSi.first!.isNotEmpty) {
      _autoFillConsecutiveSi(_selectedPageSi.first!);
    } else {
      _selectedPageSi = List<String?>.generate(
        targetLen,
        (i) => i < _selectedPageSi.length ? _selectedPageSi[i] : null,
      );
    }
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

  void _selectMasterItem(ItemMasterEntry entry) {
    final uoms = entry.availableUoms;
    setState(() {
      _selectedMasterItem = entry;
      _selectedUom = uoms.isNotEmpty ? uoms.first : null;
      _qtyCtrl.text = '1';
      _itemHint = null;
    });
  }

  void _addSelectedLineItem() {
    final item = _selectedMasterItem;
    final uom = _selectedUom;
    if (item == null || uom == null) return;

    final price = item.priceForUom(uom);
    if (price == null || price <= 0) {
      setState(() {
        _itemHint = 'Selected UOM ($uom) has no price in Item Masterdata.';
      });
      return;
    }

    final qty = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
    if (qty < 1) {
      setState(() {
        _itemHint = 'Quantity must be a whole number >= 1.';
      });
      return;
    }

    final normCode = normalizeItemMasterCode(item.code);
    final existingIdx = _lines.indexWhere(
      (l) => normalizeItemMasterCode(l.code) == normCode && l.uom == uom,
    );

    setState(() {
      if (existingIdx >= 0) {
        final combinedQty = _lines[existingIdx].qty + qty;
        _lines[existingIdx] = _lines[existingIdx].copyWith(qty: combinedQty);
        _itemHint =
            'Combined with existing ${item.code} ($uom) — QTY is now $combinedQty.';
      } else {
        _lines.add(
          _ManualLineDraft(
            code: item.code,
            description: item.description,
            uom: uom,
            qty: qty,
            unitPrice: price,
          ),
        );
        _sortLinesGrouped();
        _itemHint = null;
      }
      _qtyCtrl.text = '1';
      _syncSiSlotLength();
      _saveError = null;
    });
  }

  /// Groups same-item UOMs together (`CS -> SC -> PC`) preserving first-seen
  /// product order so BIR 9-row previews merge Item Description cleanly.
  void _sortLinesGrouped() {
    final productOrder = <String>[];
    final byProduct = <String, List<_ManualLineDraft>>{};
    for (final line in _lines) {
      final key = normalizeItemMasterCode(line.code);
      if (!byProduct.containsKey(key)) {
        productOrder.add(key);
        byProduct[key] = <_ManualLineDraft>[];
      }
      byProduct[key]!.add(line);
    }
    _lines.clear();
    for (final key in productOrder) {
      final group = byProduct[key]!
        ..sort(
          (a, b) => InvoicePaginator.uomSortOrder(a.uom)
              .compareTo(InvoicePaginator.uomSortOrder(b.uom)),
        );
      _lines.addAll(group);
    }
  }

  void _updateLineQty(int index, int delta) {
    final nextQty = _lines[index].qty + delta;
    if (nextQty < 1) return;
    setState(() {
      _lines[index] = _lines[index].copyWith(qty: nextQty);
    });
  }

  void _removeLine(int index) {
    setState(() {
      _lines.removeAt(index);
      _syncSiSlotLength();
    });
  }

  Future<void> _pickDate() async {
    if (_isEdit) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2024, 1, 1),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = DateTime(picked.year, picked.month, picked.day));
    }
  }

  String? _findExistingRouteIdForDate(String dateStr) {
    if (widget.existingTransaction != null) {
      for (final r in widget.salesmanRoutes) {
        if (r.transactions.any(
          (t) => t.transactionId == widget.existingTransaction!.transactionId,
        )) {
          return r.routeId;
        }
      }
    }
    for (final r in widget.salesmanRoutes) {
      if (r.date == dateStr) return r.routeId;
    }
    return widget.existingTransaction?.uploadedRouteId;
  }

  Future<void> _handleSave() async {
    if (_isSaving) return;

    final regName = _registeredNameCtrl.text.trim();
    final address = _addressCtrl.text.trim();
    final tin = _tinCtrl.text.trim();
    final customerCode = _customerCodeCtrl.text.trim().isEmpty
        ? 'NEW'
        : _customerCodeCtrl.text.trim();

    if (regName.isEmpty) {
      setState(() => _saveError = 'Registered Name is required.');
      return;
    }
    if (address.isEmpty && widget.existingTransaction?.isImported != true) {
      setState(() => _saveError = 'Address is required.');
      return;
    }
    if (_lines.isEmpty) {
      setState(() => _saveError = 'Please add at least one line item.');
      return;
    }

    _sortLinesGrouped();
    final rawItems = _lines
        .asMap()
        .entries
        .map(
          (e) => InvoiceLineItem(
            sequence: e.key + 1,
            pageNo: 1,
            code: e.value.code,
            description: e.value.description,
            qty: e.value.qty.toDouble(),
            uom: e.value.uom,
            unitPrice: e.value.unitPrice,
            totalAmount: e.value.lineTotal,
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

    final routeDateStr = _dateFormat.format(_selectedDate);
    final now = DateTime.now();
    final capturedAt = widget.existingTransaction?.capturedAt ??
        DateTime(
          _selectedDate.year,
          _selectedDate.month,
          _selectedDate.day,
          now.hour,
          now.minute,
          now.second,
        );
    final invoiceDateStr = widget.existingTransaction?.invoiceDate ??
        DateFormat('dd-MMM-yyyy hh:mm:ss a', 'en_US').format(capturedAt);
    final txId = widget.existingTransaction?.transactionId ??
        '${routeDateStr}_$_invoiceCode';

    // Validate & apply SI selection against salesman booklets
    List<String?> finalPageSi = const [];
    SalesmanSiBookletState? updatedBookletState;

    final bookletState = _bookletState;
    final wantAssignedSi = _assignSi &&
        _selectedPageSi.any((s) => s != null && s.trim().isNotEmpty);

    // Base transaction (preserving previous pageSiNumbers on Edit so
    // SiSeriesEngine can release any replaced SI numbers cleanly!)
    final baseTx = RouteTransaction(
      transactionId: txId,
      routeDate: routeDateStr,
      salesRepName: _salesmanLabel,
      salesRepCode: widget.salesman.fsName?.trim() ?? '',
      customerName: regName,
      customerCode: customerCode,
      address: address,
      tin: tin.isEmpty ? null : tin,
      invoiceCode: _invoiceCode,
      invoiceDate: invoiceDateStr,
      items: paginatedItems,
      csQty: InvoicePaginator.round2(csQty),
      scQty: InvoicePaginator.round2(scQty),
      pcQty: InvoicePaginator.round2(pcQty),
      totalAmount: totalAmount,
      pageCount: pages.length,
      linesPerPage: _linesPerPage,
      lat: widget.existingTransaction?.lat ?? 0.0,
      lon: widget.existingTransaction?.lon ?? 0.0,
      capturedAt: capturedAt,
      pageSiNumbers: widget.existingTransaction?.pageSiNumbers ?? const [],
      voidedSiEntries: widget.existingTransaction?.voidedSiEntries ?? const [],
      siRevision: widget.existingTransaction?.siRevision ?? 0,
      isManual: widget.existingTransaction?.isImported == true ? false : true,
      isImported: widget.existingTransaction?.isImported ?? false,
      createdBy: widget.existingTransaction?.createdBy ?? widget.actor.uid,
      createdByName: widget.existingTransaction?.createdByName ??
          (widget.actor.name?.trim().isNotEmpty == true
              ? widget.actor.name!.trim()
              : widget.actor.email),
    );

    try {
      if (wantAssignedSi) {
        if (bookletState == null || !bookletState.hasBooklets) {
          throw StateError(
            'This salesman has no SI booklets configured. Uncheck "Assign SI Number" to save unassigned.',
          );
        }
        final pickedSlots = List<String?>.generate(
          pages.length,
          (i) => i < _selectedPageSi.length ? _selectedPageSi[i] : null,
        );
        if (pickedSlots.any((s) => s == null || s.trim().isEmpty)) {
          throw StateError(
            'Please pick an SI number for all ${pages.length} invoice page(s), or leave SI unassigned.',
          );
        }

        final overwrite = SiSeriesEngine.adjustTransactionSiManually(
          state: bookletState,
          transaction: baseTx,
          newPageSiNumbers: pickedSlots,
          allSalesmanTransactions: widget.allSalesmanTransactions,
          now: now,
        );
        finalPageSi = overwrite.updatedTransaction.pageSiNumbers;
        updatedBookletState = overwrite.updatedState;
      } else if (_isEdit &&
          widget.existingTransaction!.hasAnySiAssigned &&
          bookletState != null &&
          bookletState.hasBooklets) {
        // User unchecked Assign SI while editing -> release previously assigned SIs!
        final removed = SiSeriesEngine.removeSiFromTransaction(
          state: bookletState,
          transaction: baseTx,
          now: now,
        );
        finalPageSi = const [];
        updatedBookletState = removed.updatedState;
      }
    } catch (e) {
      setState(() {
        _saveError = e.toString().replaceFirst('Bad state: ', '');
      });
      return;
    }

    final finalTx = baseTx.copyWith(
      pageSiNumbers: finalPageSi,
      siRevision: updatedBookletState != null
          ? baseTx.siRevision + 1
          : baseTx.siRevision,
      siConflict: false,
    );

    setState(() {
      _isSaving = true;
      _saveError = null;
    });

    try {
      await _firestore.saveManualTransactionAtomic(
        salesman: widget.salesman,
        transaction: finalTx,
        isEdit: _isEdit,
        existingRouteId: _findExistingRouteIdForDate(routeDateStr),
        companyId: _companyId,
        updatedBookletState: updatedBookletState,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saveError = 'Failed to save manual transaction: $e';
        _isSaving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = (size.width - 32).clamp(340.0, 880.0);
    final dialogHeight = (size.height * 0.90).clamp(440.0, 820.0);

    final totalAmount = InvoicePaginator.round2(
      _lines.fold<double>(0.0, (sum, l) => sum + l.lineTotal),
    );
    final vatable = InvoicePaginator.round2(totalAmount / 1.12);
    final vat = InvoicePaginator.round2(totalAmount - vatable);
    final csTotal = _lines
        .where((l) => l.uom == 'CS')
        .fold<int>(0, (s, l) => s + l.qty);
    final scTotal = _lines
        .where((l) => l.uom == 'SC')
        .fold<int>(0, (s, l) => s + l.qty);
    final pcTotal = _lines
        .where((l) => l.uom == 'PC')
        .fold<int>(0, (s, l) => s + l.qty);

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
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
              color: const Color(0xFF0F766E),
              child: Row(
                children: [
                  Icon(
                    _isEdit ? Icons.edit_note_rounded : Icons.add_box_outlined,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isEdit
                              ? 'Edit Manual Transaction'
                              : 'Add Manual Transaction',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '$_salesmanLabel  •  $_invoiceCode',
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
                    onPressed: _isSaving ? null : () => Navigator.pop(context, false),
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
                                    border: Border.all(
                                      color: Colors.red.shade200,
                                    ),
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

                              // 1. Customer & Date Details
                              _buildCustomerSection(),
                              const SizedBox(height: 16),

                              // 2. Item Search & Line Entry (Masterdata Read-Only Pricing)
                              _buildItemSearchSection(),
                              const SizedBox(height: 16),

                              // 3. Encoded Items Table
                              _buildEncodedLinesSection(
                                totalAmount: totalAmount,
                                vatable: vatable,
                                vat: vat,
                                csTotal: csTotal,
                                scTotal: scTotal,
                                pcTotal: pcTotal,
                              ),
                              const SizedBox(height: 16),

                              // 4. Manual SI Number Picker
                              _buildSiPickerSection(),
                            ],
                          ),
                        ),
            ),

            // Footer actions
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Total: ₱${_moneyFormat.format(totalAmount)}  •  '
                      '${_lines.length} line(s)  •  $_pageCount page(s)',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: Colors.teal.shade900,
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
                      _isSaving
                          ? 'Saving...'
                          : (_isEdit ? 'Save Changes' : 'Save Transaction'),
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

  Widget _buildCustomerSection() {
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
              const Icon(Icons.storefront_outlined, size: 18, color: Color(0xFF0F766E)),
              const SizedBox(width: 6),
              const Text(
                'Customer & Invoice Details',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: _isEdit ? null : _pickDate,
                icon: const Icon(Icons.calendar_today, size: 14),
                label: Text(
                  _displayDateFormat.format(_selectedDate),
                  style: const TextStyle(fontSize: 12),
                ),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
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
                  controller: _registeredNameCtrl,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Registered Name *',
                    hintText: 'e.g., JUAN SARI-SARI STORE',
                    border: OutlineInputBorder(),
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
                    hintText: 'NEW',
                    border: OutlineInputBorder(),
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
                    labelText: 'Address *',
                    hintText: 'Barangay, City, Province',
                    border: OutlineInputBorder(),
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
                    labelText: 'TIN (Optional)',
                    hintText: '000-000-000',
                    border: OutlineInputBorder(),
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

  Widget _buildItemSearchSection() {
    final q = _searchQuery.toLowerCase();
    final matches = _masterdata.items.where((entry) {
      if (q.isEmpty) return true;
      return entry.code.toLowerCase().contains(q) ||
          entry.description.toLowerCase().contains(q);
    }).take(25).toList();

    final selected = _selectedMasterItem;
    final availableUoms = selected?.availableUoms ?? const <String>[];
    final activeUnitPrice = (selected != null && _selectedUom != null)
        ? selected.priceForUom(_selectedUom!)
        : null;
    final parsedQty = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
    final previewLineTotal = (activeUnitPrice != null && parsedQty > 0)
        ? InvoicePaginator.round2(activeUnitPrice * parsedQty)
        : 0.0;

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
              Icon(Icons.search_rounded, size: 18, color: Colors.indigo.shade700),
              const SizedBox(width: 6),
              const Text(
                'Add Item (From Item Masterdata)',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              Text(
                '${_masterdata.itemCount} item(s) loaded',
                style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_masterdata.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.amber.shade300),
              ),
              child: Text(
                'No Item Masterdata found for your company. Ask a Superuser to upload an Excel/CSV with Item Code, Item Description, CS, SC, and PC columns in Database Management.',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.amber.shade900,
                ),
              ),
            )
          else ...[
            TextField(
              controller: _itemSearchCtrl,
              decoration: InputDecoration(
                hintText: 'Search by Item Code or Item Description...',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () => _itemSearchCtrl.clear(),
                      )
                    : null,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 165),
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: matches.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            'No items match "$_searchQuery".',
                            style: TextStyle(color: Colors.grey.shade600),
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        itemCount: matches.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, idx) {
                          final entry = matches[idx];
                          final isSelected =
                              _selectedMasterItem?.normalizedCode ==
                                  entry.normalizedCode;
                          final hasPrice = entry.hasAnyPrice;
                          return ListTile(
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            selected: isSelected,
                            selectedTileColor: Colors.indigo.shade50,
                            enabled: hasPrice,
                            onTap: hasPrice ? () => _selectMasterItem(entry) : null,
                            leading: SizedBox(
                              width: 78,
                              child: Text(
                                entry.code,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12,
                                  color: hasPrice
                                      ? Colors.black87
                                      : Colors.grey.shade500,
                                ),
                              ),
                            ),
                            title: Text(
                              entry.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                            subtitle: hasPrice
                                ? Text(
                                    [
                                      if (entry.csPrice != null)
                                        'CS: ₱${_moneyFormat.format(entry.csPrice!)}',
                                      if (entry.scPrice != null)
                                        'SC: ₱${_moneyFormat.format(entry.scPrice!)}',
                                      if (entry.pcPrice != null)
                                        'PC: ₱${_moneyFormat.format(entry.pcPrice!)}',
                                    ].join('   •   '),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.teal.shade800,
                                    ),
                                  )
                                : Text(
                                    'No CS / SC / PC price set in Masterdata',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.red.shade400,
                                    ),
                                  ),
                            trailing: isSelected
                                ? Icon(
                                    Icons.check_circle,
                                    size: 18,
                                    color: Colors.indigo.shade700,
                                  )
                                : null,
                          );
                        },
                      ),
              ),
            ),
            if (selected != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.indigo.shade50.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.indigo.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${selected.code} — ${selected.description}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        // Strictly selectable UOMs with price > 0
                        Wrap(
                          spacing: 6,
                          children: ['CS', 'SC', 'PC'].map((uom) {
                            final price = selected.priceForUom(uom);
                            final enabled = price != null && price > 0;
                            final isChosen = _selectedUom == uom;
                            return ChoiceChip(
                              label: Text(
                                enabled
                                    ? '$uom (₱${_moneyFormat.format(price)})'
                                    : '$uom (N/A)',
                                style: const TextStyle(fontSize: 12),
                              ),
                              selected: isChosen,
                              onSelected: enabled
                                  ? (_) => setState(() => _selectedUom = uom)
                                  : null,
                            );
                          }).toList(),
                        ),
                        SizedBox(
                          width: 96,
                          child: TextField(
                            controller: _qtyCtrl,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: const InputDecoration(
                              labelText: 'QTY',
                              border: OutlineInputBorder(),
                              isDense: true,
                              filled: true,
                              fillColor: Colors.white,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: Text(
                            activeUnitPrice != null
                                ? 'Unit: ₱${_moneyFormat.format(activeUnitPrice)}  •  Line: ₱${_moneyFormat.format(previewLineTotal)}'
                                : 'Select UOM',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Colors.teal.shade900,
                            ),
                          ),
                        ),
                        FilledButton.icon(
                          onPressed:
                              (availableUoms.isEmpty || activeUnitPrice == null)
                                  ? null
                                  : _addSelectedLineItem,
                          icon: const Icon(Icons.add, size: 17),
                          label: const Text('Add Item'),
                        ),
                      ],
                    ),
                    if (_itemHint != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _itemHint!,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.indigo.shade800,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildEncodedLinesSection({
    required double totalAmount,
    required double vatable,
    required double vat,
    required int csTotal,
    required int scTotal,
    required int pcTotal,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.list_alt_outlined, size: 18, color: Color(0xFF0F766E)),
              const SizedBox(width: 6),
              Text(
                'Encoded Line Items (${_lines.length})',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              Text(
                '$_pageCount BIR page${_pageCount == 1 ? '' : 's'} (9 lines/page)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.teal.shade800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_lines.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Center(
                child: Text(
                  'No items added yet. Search and add items from Masterdata above.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
                ),
              ),
            )
          else ...[
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _lines.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, idx) {
                final line = _lines[idx];
                final pageNo = (idx ~/ _linesPerPage) + 1;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 44,
                        child: Text(
                          'P$pageNo.${(idx % _linesPerPage) + 1}',
                          style: TextStyle(
                            fontSize: 11,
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
                              '${line.code} - ${line.description}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '₱${_moneyFormat.format(line.unitPrice)} / ${line.uom}',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.remove_circle_outline, size: 18),
                            onPressed: line.qty > 1
                                ? () => _updateLineQty(idx, -1)
                                : null,
                          ),
                          Text(
                            '${line.qty} ${line.uom}',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.add_circle_outline, size: 18),
                            onPressed: () => _updateLineQty(idx, 1),
                          ),
                        ],
                      ),
                      SizedBox(
                        width: 92,
                        child: Text(
                          '₱${_moneyFormat.format(line.lineTotal)}',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: Colors.teal.shade900,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove item',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.delete_outline,
                          size: 18,
                          color: Colors.red.shade600,
                        ),
                        onPressed: () => _removeLine(idx),
                      ),
                    ],
                  ),
                );
              },
            ),
            const Divider(height: 16),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text(
                  'CS: $csTotal   SC: $scTotal   PC: $pcTotal',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.indigo.shade800,
                  ),
                ),
                Text(
                  'Vatable: ₱${_moneyFormat.format(vatable)}   •   '
                  'VAT (12%): ₱${_moneyFormat.format(vat)}   •   '
                  'Total: ₱${_moneyFormat.format(totalAmount)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSiPickerSection() {
    final hasOptions = _availableSiOptions.isNotEmpty;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.red.shade50.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.confirmation_number_outlined,
                  size: 18, color: Colors.red.shade800),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Sales Invoice (SI) Number Assignment',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                ),
              ),
              Switch(
                value: _assignSi,
                onChanged: hasOptions
                    ? (val) {
                        setState(() {
                          _assignSi = val;
                          if (val && _availableSiOptions.isNotEmpty) {
                            _autoFillConsecutiveSi(
                              _availableSiOptions.first.formatted,
                            );
                          } else {
                            _selectedPageSi =
                                List<String?>.filled(_pageCount, null);
                          }
                        });
                      }
                    : null,
              ),
              Text(
                _assignSi ? 'Assign SI' : 'Unassigned',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          if (!hasOptions)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'No available SI booklet pages found for $_salesmanLabel. You can still save this transaction with SI unassigned and assign it later.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            )
          else if (_assignSi) ...[
            const SizedBox(height: 8),
            // Starting SI quick-picker (auto-fills consecutive pages)
            DropdownButtonFormField<String>(
              initialValue: (_selectedPageSi.isNotEmpty &&
                      _availableSiOptions.any(
                        (o) => o.formatted == _selectedPageSi.first,
                      ))
                  ? _selectedPageSi.first
                  : null,
              decoration: InputDecoration(
                labelText: _pageCount > 1
                    ? 'Starting SI Number (Auto-fills $_pageCount pages)'
                    : 'Pick SI Number',
                border: const OutlineInputBorder(),
                isDense: true,
                filled: true,
                fillColor: Colors.white,
              ),
              items: _availableSiOptions.map((opt) {
                final tag = opt.isReleasedGap
                    ? ' [Released Gap]'
                    : (opt.isCurrentlyAssignedToTarget ? ' [Current]' : '');
                return DropdownMenuItem<String>(
                  value: opt.formatted,
                  child: Text(
                    'SI ${opt.formatted}$tag  (${opt.bookletRangeLabel})',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                );
              }).toList(),
              onChanged: (val) {
                if (val == null) return;
                setState(() => _autoFillConsecutiveSi(val));
              },
            ),
            if (_pageCount > 1) ...[
              const SizedBox(height: 10),
              Text(
                'Per-Page SI Overrides:',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.grey.shade800,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: List.generate(_pageCount, (pIdx) {
                  final currentVal = pIdx < _selectedPageSi.length
                      ? _selectedPageSi[pIdx]
                      : null;
                  return SizedBox(
                    width: 210,
                    child: DropdownButtonFormField<String>(
                      initialValue: _availableSiOptions.any(
                        (o) => o.formatted == currentVal,
                      )
                          ? currentVal
                          : null,
                      decoration: InputDecoration(
                        labelText: 'Page ${pIdx + 1} SI',
                        border: const OutlineInputBorder(),
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white,
                      ),
                      items: _availableSiOptions.map((opt) {
                        return DropdownMenuItem<String>(
                          value: opt.formatted,
                          child: Text(
                            opt.formatted,
                            style: const TextStyle(fontSize: 12),
                          ),
                        );
                      }).toList(),
                      onChanged: (val) {
                        setState(() {
                          while (_selectedPageSi.length < _pageCount) {
                            _selectedPageSi.add(null);
                          }
                          _selectedPageSi[pIdx] = val;
                        });
                      },
                    ),
                  );
                }),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

