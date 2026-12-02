import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/si_booklet_export_service.dart';

/// Opens a modal dialog for Encoders and Superusers to select a Date Range and
/// one or more Salesmen, then export a 3-sheet Excel workbook (`Sub-Ranges`,
/// `Booklet Summary`, `Voided SIs`).
Future<SiBookletExportResult?> showSiBookletExportDialog(
  BuildContext context, {
  required List<AppUser> salesmen,
  String? initialSelectedSalesmanId,
  DateTime? initialStartDate,
  DateTime? initialEndDate,
  String? fallbackCompanyId,
}) {
  return showDialog<SiBookletExportResult?>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SiBookletExportDialog(
      salesmen: salesmen,
      initialSelectedSalesmanId: initialSelectedSalesmanId,
      initialStartDate: initialStartDate,
      initialEndDate: initialEndDate,
      fallbackCompanyId: fallbackCompanyId,
    ),
  );
}

class _SiBookletExportDialog extends StatefulWidget {
  final List<AppUser> salesmen;
  final String? initialSelectedSalesmanId;
  final DateTime? initialStartDate;
  final DateTime? initialEndDate;
  final String? fallbackCompanyId;

  const _SiBookletExportDialog({
    required this.salesmen,
    this.initialSelectedSalesmanId,
    this.initialStartDate,
    this.initialEndDate,
    this.fallbackCompanyId,
  });

  @override
  State<_SiBookletExportDialog> createState() => _SiBookletExportDialogState();
}

class _SiBookletExportDialogState extends State<_SiBookletExportDialog> {
  static final DateFormat _displayDateFmt = DateFormat('MMM d, yyyy');

  final FirestoreService _firestore = FirestoreService();
  final SiBookletExportService _exportService = SiBookletExportService();

  late List<AppUser> _sortedSalesmen;
  late Set<String> _selectedIds;
  late DateTime _startDate;
  late DateTime _endDate;
  String _search = '';
  bool _isExporting = false;
  String? _error;

  static DateTime _dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  static String _displayName(AppUser u) {
    final name = u.name?.trim();
    if (name != null && name.isNotEmpty) return name;
    return u.email;
  }

  @override
  void initState() {
    super.initState();
    _sortedSalesmen = List<AppUser>.from(widget.salesmen)
      ..sort(
        (a, b) => _displayName(a).toLowerCase().compareTo(
          _displayName(b).toLowerCase(),
        ),
      );

    final today = _dayOnly(DateTime.now());
    _startDate = widget.initialStartDate != null
        ? _dayOnly(widget.initialStartDate!)
        : DateTime(today.year, today.month, 1);
    _endDate = widget.initialEndDate != null
        ? _dayOnly(widget.initialEndDate!)
        : today;
    if (_endDate.isBefore(_startDate)) {
      _endDate = _startDate;
    }

    if (widget.initialSelectedSalesmanId != null &&
        _sortedSalesmen.any((s) => s.uid == widget.initialSelectedSalesmanId)) {
      _selectedIds = {widget.initialSelectedSalesmanId!};
    } else {
      _selectedIds = _sortedSalesmen.map((s) => s.uid).toSet();
    }
  }

  Future<void> _pickStartDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2024),
      lastDate: DateTime(2035),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startDate = _dayOnly(picked);
      if (_endDate.isBefore(_startDate)) {
        _endDate = _startDate;
      }
      _error = null;
    });
  }

  Future<void> _pickEndDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _endDate.isBefore(_startDate) ? _startDate : _endDate,
      firstDate: _startDate,
      lastDate: DateTime(2035),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _endDate = _dayOnly(picked);
      _error = null;
    });
  }

  void _applyQuickPreset(String preset) {
    final today = _dayOnly(DateTime.now());
    setState(() {
      switch (preset) {
        case 'today':
          _startDate = today;
          _endDate = today;
          break;
        case '7d':
          _startDate = today.subtract(const Duration(days: 6));
          _endDate = today;
          break;
        case 'month':
          _startDate = DateTime(today.year, today.month, 1);
          _endDate = today;
          break;
        case '90d':
          _startDate = today.subtract(const Duration(days: 89));
          _endDate = today;
          break;
      }
      _error = null;
    });
  }

  Future<void> _runExport() async {
    if (_isExporting || _selectedIds.isEmpty) return;
    setState(() {
      _isExporting = true;
      _error = null;
    });

    try {
      final chosenSalesmen = _sortedSalesmen
          .where((s) => _selectedIds.contains(s.uid))
          .toList();
      final statesById = await _firestore.getSalesmanSiBookletsBatch(
        chosenSalesmen.map((s) => s.uid).toList(),
        fallbackCompanyId: widget.fallbackCompanyId,
      );

      final records = chosenSalesmen
          .map(
            (s) => SalesmanSiBookletExportRecord(
              salesman: s,
              state: statesById[s.uid] ??
                  SalesmanSiBookletState.empty(
                    s.uid,
                    companyId: s.companyId ?? widget.fallbackCompanyId,
                  ),
            ),
          )
          .toList();

      final prefix = chosenSalesmen.length == 1
          ? _displayName(chosenSalesmen.first)
          : (chosenSalesmen.length == _sortedSalesmen.length
              ? 'all_salesmen'
              : '${chosenSalesmen.length}_salesmen');

      final result = await _exportService.exportToExcel(
        records: records,
        startDate: _startDate,
        endDate: _endDate,
        filePrefix: prefix,
      );

      if (!mounted) return;
      Navigator.pop(context, result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to export SI Booklets: $e';
        _isExporting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.trim().toLowerCase();
    final filteredSalesmen = q.isEmpty
        ? _sortedSalesmen
        : _sortedSalesmen
            .where(
              (s) =>
                  _displayName(s).toLowerCase().contains(q) ||
                  s.email.toLowerCase().contains(q),
            )
            .toList();

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.menu_book_outlined, color: Colors.teal.shade700),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Export SI Booklets to Excel',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Exports 3 sheets (Sub-Ranges, Booklet Summary, Voided SIs) for booklets released, retrieved, or active during the chosen date range.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ActionChip(
                    label: const Text('Today', style: TextStyle(fontSize: 11.5)),
                    visualDensity: VisualDensity.compact,
                    onPressed: _isExporting ? null : () => _applyQuickPreset('today'),
                  ),
                  ActionChip(
                    label: const Text('Last 7 Days', style: TextStyle(fontSize: 11.5)),
                    visualDensity: VisualDensity.compact,
                    onPressed: _isExporting ? null : () => _applyQuickPreset('7d'),
                  ),
                  ActionChip(
                    label: const Text('This Month', style: TextStyle(fontSize: 11.5)),
                    visualDensity: VisualDensity.compact,
                    onPressed: _isExporting ? null : () => _applyQuickPreset('month'),
                  ),
                  ActionChip(
                    label: const Text('Last 90 Days', style: TextStyle(fontSize: 11.5)),
                    visualDensity: VisualDensity.compact,
                    onPressed: _isExporting ? null : () => _applyQuickPreset('90d'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _isExporting ? null : _pickStartDate,
                      icon: const Icon(Icons.event, size: 16),
                      label: Text(
                        'From: ${_displayDateFmt.format(_startDate)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _isExporting ? null : _pickEndDate,
                      icon: const Icon(Icons.event_available, size: 16),
                      label: Text(
                        'To: ${_displayDateFmt.format(_endDate)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Salesmen (${_selectedIds.length} / ${_sortedSalesmen.length} selected)',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Wrap(
                    spacing: 4,
                    children: [
                      TextButton(
                        onPressed: _isExporting
                            ? null
                            : () => setState(() {
                                  _selectedIds = _sortedSalesmen
                                      .map((s) => s.uid)
                                      .toSet();
                                }),
                        child: const Text('Select All', style: TextStyle(fontSize: 12)),
                      ),
                      TextButton(
                        onPressed: _isExporting
                            ? null
                            : () => setState(() => _selectedIds.clear()),
                        child: const Text('Clear', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ],
              ),
              TextField(
                enabled: !_isExporting,
                decoration: const InputDecoration(
                  hintText: 'Search salesman...',
                  prefixIcon: Icon(Icons.search, size: 18),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _search = v),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey.shade300),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: filteredSalesmen.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              'No salesmen found.',
                              style: TextStyle(color: Colors.grey.shade600),
                            ),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: filteredSalesmen.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, idx) {
                            final s = filteredSalesmen[idx];
                            final checked = _selectedIds.contains(s.uid);
                            return CheckboxListTile(
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              value: checked,
                              onChanged: _isExporting
                                  ? null
                                  : (val) {
                                      setState(() {
                                        if (val == true) {
                                          _selectedIds.add(s.uid);
                                        } else {
                                          _selectedIds.remove(s.uid);
                                        }
                                      });
                                    },
                              title: Text(
                                _displayName(s),
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                s.email,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            );
                          },
                        ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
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
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.red.shade900,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isExporting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: (_isExporting || _selectedIds.isEmpty) ? null : _runExport,
          icon: _isExporting
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.file_download_outlined, size: 18),
          label: Text(_isExporting ? 'Exporting...' : 'Export Excel'),
        ),
      ],
    );
  }
}

