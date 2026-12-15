import 'dart:convert';
import 'package:excel/excel.dart' as xl;
import 'package:compact_sales_monitoring/services/excel_sheet_styler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/file_picker_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

/// Searchable, branch-filterable Salesmen Reference Code Management modal with
/// live uniqueness validation, batch save, and optional Excel/CSV bulk fill.
Future<bool> showSalesmanRefCodeDialog({
  required BuildContext context,
  required AppUser actor,
  required List<AppUser> salesmen,
  required List<CompanyBranch> allBranches,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SalesmanRefCodeDialog(
      actor: actor,
      salesmen: salesmen,
      allBranches: allBranches,
    ),
  );
  return saved == true;
}

class _SalesmanRefCodeDialog extends StatefulWidget {
  final AppUser actor;
  final List<AppUser> salesmen;
  final List<CompanyBranch> allBranches;

  const _SalesmanRefCodeDialog({
    required this.actor,
    required this.salesmen,
    required this.allBranches,
  });

  @override
  State<_SalesmanRefCodeDialog> createState() => _SalesmanRefCodeDialogState();
}

class _SalesmanRefCodeDialogState extends State<_SalesmanRefCodeDialog> {
  final FirestoreService _firestoreService = FirestoreService();
  final TextEditingController _searchController = TextEditingController();

  late final List<AppUser> _visibleSalesmen;
  late final Map<String, CompanyBranch> _branchesById;
  final Map<String, TextEditingController> _codeControllers = {};
  final Set<String> _dirtyUids = {};

  String _selectedBranchFilter = BranchFilterValue.all;
  bool _showMissingOnly = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _branchesById = {for (final b in widget.allBranches) b.id: b};
    _visibleSalesmen = BranchScopeHelper.filterUsersForViewer(
      widget.salesmen,
      viewer: widget.actor,
      forUserManagement: true,
    )..sort(
        (a, b) => (a.name ?? a.email)
            .toLowerCase()
            .compareTo((b.name ?? b.email).toLowerCase()),
      );

    for (final s in _visibleSalesmen) {
      _codeControllers[s.uid] = TextEditingController(
        text: s.salesmanRefCode ?? '',
      );
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    for (final c in _codeControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, List<String>> _findDuplicateCodes() {
    final uidsByCode = <String, List<String>>{};
    for (final s in _visibleSalesmen) {
      final code =
          (_codeControllers[s.uid]?.text ?? '').trim().toUpperCase();
      if (code.isEmpty) continue;
      uidsByCode.putIfAbsent(code, () => []).add(s.uid);
    }
    uidsByCode.removeWhere((_, list) => list.length < 2);
    return uidsByCode;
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
    final excel = xl.Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    const sheetName = 'Salesmen Ref Codes';
    if (defaultSheet != null && defaultSheet != sheetName) {
      excel.rename(defaultSheet, sheetName);
    }
    final sheet = excel[sheetName];
    sheet.appendRow([
      xl.TextCellValue('Email'),
      xl.TextCellValue('Salesman Name'),
      xl.TextCellValue('Salesman Code'),
    ]);
    for (final s in _visibleSalesmen) {
      sheet.appendRow([
        xl.TextCellValue(s.email),
        xl.TextCellValue(s.name ?? ''),
        xl.TextCellValue(_codeControllers[s.uid]?.text.trim().toUpperCase() ?? ''),
      ]);
    }
    ExcelSheetStyler.styleTableSheet(
      sheet: sheet,
      columnCount: 3,
      headerRowIndex: 0,
      theme: ExcelSheetTheme.indigo,
      centerAlignCols: const {2},
      boldCols: const {1, 2},
      customColWidths: const {0: 30, 1: 26, 2: 18},
    );
    final bytes = excel.encode();
    if (bytes != null) {
      downloadFile('salesmen_reference_codes.xlsx', bytes);
    }
  }

  Future<void> _handleBulkImportFile() async {
    try {
      final picked = await pickSpreadsheetFile();
      if (picked == null || !mounted) return;

      final rows = <List<String>>[];
      if (picked.name.toLowerCase().endsWith('.csv')) {
        final content = utf8.decode(picked.bytes, allowMalformed: true);
        for (final line in const LineSplitter().convert(content)) {
          if (line.trim().isEmpty) continue;
          rows.add(line.split(',').map((c) => c.trim().replaceAll('"', '')).toList());
        }
      } else {
        final workbook = xl.Excel.decodeBytes(picked.bytes);
        if (workbook.tables.isNotEmpty) {
          final sheet = workbook.tables.values.first;
          for (final row in sheet.rows) {
            rows.add(
              row.map((cell) => cell?.value?.toString().trim() ?? '').toList(),
            );
          }
        }
      }

      if (rows.isEmpty) return;

      final byEmail = {
        for (final s in _visibleSalesmen) s.email.trim().toLowerCase(): s.uid,
      };
      final byName = {
        for (final s in _visibleSalesmen)
          if ((s.name?.trim().isNotEmpty ?? false))
            s.name!.trim().toLowerCase(): s.uid,
      };

      var matched = 0;
      for (var i = 0; i < rows.length; i++) {
        final cols = rows[i];
        if (cols.length < 2) continue;
        final c0 = cols[0].trim().toLowerCase();
        if (i == 0 && (c0.contains('email') || c0.contains('salesman'))) {
          continue;
        }
        String? uid;
        String rawCode = '';
        if (cols.length >= 3) {
          uid = byEmail[cols[0].trim().toLowerCase()] ??
              byName[cols[1].trim().toLowerCase()];
          rawCode = cols[2].trim().toUpperCase();
        } else {
          uid = byEmail[cols[0].trim().toLowerCase()] ??
              byName[cols[0].trim().toLowerCase()];
          rawCode = cols[1].trim().toUpperCase();
        }
        if (uid != null && _codeControllers.containsKey(uid)) {
          final ctrl = _codeControllers[uid]!;
          if (ctrl.text.trim().toUpperCase() != rawCode) {
            ctrl.text = rawCode;
            _dirtyUids.add(uid);
            matched++;
          }
        }
      }

      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Loaded $matched salesman reference code update(s). Review and click Save Changes.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Import failed: $e')),
      );
    }
  }

  Future<void> _handleSave() async {
    final duplicates = _findDuplicateCodes();
    if (duplicates.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red.shade700,
          content: Text(
            'Duplicate codes found: ${duplicates.keys.join(', ')}. Each salesman code must be unique.',
          ),
        ),
      );
      return;
    }

    if (_dirtyUids.isEmpty || _isSaving) return;
    setState(() => _isSaving = true);
    try {
      final updates = <String, String?>{};
      for (final uid in _dirtyUids) {
        final raw = (_codeControllers[uid]?.text ?? '').trim().toUpperCase();
        updates[uid] = raw.isEmpty ? null : raw;
      }
      await _firestoreService.batchUpdateSalesmanRefCodes(updates);
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save codes: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = (screenSize.width - 32).clamp(320.0, 860.0);
    final dialogHeight = (screenSize.height - 64).clamp(460.0, 720.0);

    final duplicates = _findDuplicateCodes();
    final assignedCount = _visibleSalesmen
        .where((s) => (_codeControllers[s.uid]?.text ?? '').trim().isNotEmpty)
        .length;
    final missingCount = _visibleSalesmen.length - assignedCount;

    final query = _searchController.text.trim().toLowerCase();
    final visibleBranches = BranchScopeHelper.visibleBranchesForViewer(
      widget.allBranches,
      widget.actor,
      activeOnly: false,
    );

    final filtered = _visibleSalesmen.where((s) {
      if (!BranchScopeHelper.matchesBranchFilter(s, _selectedBranchFilter)) {
        return false;
      }
      final currentCode =
          (_codeControllers[s.uid]?.text ?? '').trim().toUpperCase();
      if (_showMissingOnly && currentCode.isNotEmpty) return false;
      if (query.isNotEmpty) {
        final hay =
            '${s.name ?? ''} ${s.email} $currentCode'.toLowerCase();
        if (!hay.contains(query)) return false;
      }
      return true;
    }).toList();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 12),
              decoration: BoxDecoration(
                color: Colors.teal.shade50,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(18),
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: Colors.teal.shade700,
                    foregroundColor: Colors.white,
                    child: const Icon(Icons.qr_code_2_outlined),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Salesmen Reference Code Management',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Map each salesman to their unique DMS reference code for validation & clean operational views.',
                          style: TextStyle(fontSize: 12.5, color: Colors.black54),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 220,
                    child: TextField(
                      controller: _searchController,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Search salesman or code...',
                        prefixIcon: Icon(Icons.search, size: 18),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  if (BranchScopeHelper.shouldShowBranchFilter(
                    visibleBranches,
                    widget.actor,
                  ))
                    DropdownButton<String>(
                      value: _selectedBranchFilter,
                      items: [
                        const DropdownMenuItem(
                          value: BranchFilterValue.all,
                          child: Text('All Branches'),
                        ),
                        ...visibleBranches.map(
                          (b) => DropdownMenuItem(
                            value: b.id,
                            child: Text(b.name),
                          ),
                        ),
                        if (widget.actor.role == UserRole.superuser)
                          const DropdownMenuItem(
                            value: BranchFilterValue.unassigned,
                            child: Text('Unassigned'),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setState(() => _selectedBranchFilter = v);
                        }
                      },
                    ),
                  FilterChip(
                    selected: _showMissingOnly,
                    label: Text('Missing Only ($missingCount)'),
                    onSelected: (v) => setState(() => _showMissingOnly = v),
                  ),
                  OutlinedButton.icon(
                    onPressed: _handleDownloadTemplate,
                    icon: const Icon(Icons.download_outlined, size: 16),
                    label: const Text('Template'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _handleBulkImportFile,
                    icon: const Icon(Icons.upload_file_outlined, size: 16),
                    label: const Text('Import Excel/CSV'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Text(
                    'Assigned: $assignedCount / ${_visibleSalesmen.length}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.teal.shade800,
                    ),
                  ),
                  if (duplicates.isNotEmpty) ...[
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        'Duplicate codes: ${duplicates.keys.join(', ')}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.red.shade700,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        'No matching salesmen.',
                        style: TextStyle(color: Colors.grey.shade600),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (_, idx) {
                        final s = filtered[idx];
                        final ctrl = _codeControllers[s.uid]!;
                        final currentVal = ctrl.text.trim().toUpperCase();
                        final isDup = currentVal.isNotEmpty &&
                            duplicates.containsKey(currentVal);
                        final branchLabel =
                            BranchScopeHelper.branchSummaryForUser(
                          s,
                          _branchesById,
                        );

                        return Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isDup
                                ? Colors.red.shade50
                                : (_dirtyUids.contains(s.uid)
                                    ? Colors.teal.shade50.withValues(alpha: 0.5)
                                    : Colors.white),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isDup
                                  ? Colors.red.shade300
                                  : Colors.grey.shade200,
                            ),
                          ),
                          child: LayoutBuilder(
                            builder: (ctx, c) {
                              final stack = c.maxWidth < 520;
                              final info = Row(
                                children: [
                                  UserAvatar(
                                    profilePicUrl: s.profilePic,
                                    displayName:
                                        (s.name?.trim().isNotEmpty == true)
                                            ? s.name!
                                            : s.email,
                                    radius: 18,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          (s.name?.trim().isNotEmpty == true)
                                              ? s.name!
                                              : s.email,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13.5,
                                          ),
                                        ),
                                        Text(
                                          '${s.email} • $branchLabel',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: Colors.grey.shade600,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              );

                              final input = SizedBox(
                                width: stack ? double.infinity : 220,
                                child: TextField(
                                  controller: ctrl,
                                  textCapitalization:
                                      TextCapitalization.characters,
                                  onChanged: (val) {
                                    setState(() {
                                      final orig =
                                          (s.salesmanRefCode ?? '').trim().toUpperCase();
                                      if (val.trim().toUpperCase() != orig) {
                                        _dirtyUids.add(s.uid);
                                      } else {
                                        _dirtyUids.remove(s.uid);
                                      }
                                    });
                                  },
                                  decoration: InputDecoration(
                                    labelText: 'Salesman Ref Code',
                                    hintText: 'Fallback: ${s.emailPrefix}',
                                    errorText: isDup ? 'Duplicate code' : null,
                                    filled: true,
                                    fillColor: Colors.white,
                                    isDense: true,
                                    border: const OutlineInputBorder(),
                                  ),
                                ),
                              );

                              if (stack) {
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    info,
                                    const SizedBox(height: 10),
                                    input,
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: info),
                                  const SizedBox(width: 14),
                                  input,
                                ],
                              );
                            },
                          ),
                        );
                      },
                    ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.teal.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (_isSaving ||
                            _dirtyUids.isEmpty ||
                            duplicates.isNotEmpty)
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
                          : 'Save Changes (${_dirtyUids.length})',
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
