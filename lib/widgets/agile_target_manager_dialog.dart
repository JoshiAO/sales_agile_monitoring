import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/agile_export_service.dart';
import 'package:compact_sales_monitoring/services/agile_target_template_service.dart';
import 'package:compact_sales_monitoring/services/file_picker_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';

class AgileTargetManagerDialog extends StatefulWidget {
  final AppUser supervisor;
  final List<AppUser> team;
  final DateTime initialSelectedDate;
  final String scopeLabel;
  final VoidCallback onTargetsImported;
  final void Function(AgileExportResult result)? onExportCompleted;

  /// When `true` (Manager, Admin, or Superuser view), loads existing targets
  /// across all scoped teams rather than a single supervisor UID, and exports
  /// per-supervisor ZIP bundles in the Export Agile Report column.
  final bool multiTeamMode;
  final Set<String>? allowedSupervisorIds;

  const AgileTargetManagerDialog({
    super.key,
    required this.supervisor,
    required this.team,
    required this.initialSelectedDate,
    required this.scopeLabel,
    required this.onTargetsImported,
    this.onExportCompleted,
    this.multiTeamMode = false,
    this.allowedSupervisorIds,
  });

  @override
  State<AgileTargetManagerDialog> createState() =>
      _AgileTargetManagerDialogState();
}

class _AgileTargetManagerDialogState extends State<AgileTargetManagerDialog> {
  late final FirestoreService _firestoreService = FirestoreService();
  final AgileTargetTemplateService _templateService =
      AgileTargetTemplateService();
  late final AgileExportService _exportService = AgileExportService();

  // Left column (75%): Target Setting state
  AgileTargetTemplateType _templateType = AgileTargetTemplateType.monthlyMatrix;
  late DateTime _templateMonth; // normalized to day 1
  late DateTime _templateSingleDate;
  bool _isDownloadingTemplate = false;
  bool _isParsingImport = false;
  bool _isCommittingImport = false;
  String? _downloadSuccessNote;
  String? _importError;
  String? _importSuccessNote;
  AgileTargetImportPreview? _importPreview;

  // Right column (25%): Export Agile Report state
  late DateTime _exportSingleDate;
  late DateTime _exportMonth; // normalized to day 1
  bool _isExportingSingle = false;
  bool _isExportingMonth = false;
  bool _isExportingRange = false;
  String? _exportStatusNote;
  bool _exportStatusIsError = false;

  bool get _isAnyExporting =>
      _isExportingSingle || _isExportingMonth || _isExportingRange;

  Set<String> get _scopedSalesmanIds =>
      widget.team.map((salesman) => salesman.uid).toSet();

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _templateMonth = DateTime(now.year, now.month, 1);
    _templateSingleDate = widget.initialSelectedDate;
    _exportSingleDate = widget.initialSelectedDate;
    _exportMonth = DateTime(now.year, now.month, 1);
  }

  void _shiftTemplateMonth(int deltaMonths) {
    setState(() {
      _templateMonth = DateTime(
        _templateMonth.year,
        _templateMonth.month + deltaMonths,
        1,
      );
      _downloadSuccessNote = null;
    });
  }

  void _shiftExportMonth(int deltaMonths) {
    setState(() {
      _exportMonth = DateTime(
        _exportMonth.year,
        _exportMonth.month + deltaMonths,
        1,
      );
    });
  }

  Future<void> _pickTemplateSingleDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _templateSingleDate,
      firstDate: DateTime(now.year - 2, 1, 1),
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() {
        _templateSingleDate = picked;
        _downloadSuccessNote = null;
      });
    }
  }

  Future<void> _pickExportSingleDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _exportSingleDate,
      firstDate: DateTime(now.year - 5, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() {
        _exportSingleDate = picked;
      });
    }
  }

  Future<Map<String, AgileTarget>> _loadExistingTargetsByRange({
    required String startDate,
    required String endDate,
  }) async {
    if (widget.multiTeamMode) {
      final all = await _firestoreService.getAgileTargetsByDateRange(
        startDate: startDate,
        endDate: endDate,
      );
      final scopedIds = _scopedSalesmanIds;
      return Map<String, AgileTarget>.fromEntries(
        all.entries.where((e) => scopedIds.contains(e.value.salesmanId)),
      );
    }
    return _firestoreService.getAgileTargetsForSupervisorByDateRange(
      supervisorId: widget.supervisor.uid,
      startDate: startDate,
      endDate: endDate,
    );
  }

  Future<Map<String, AgileTarget>> _loadExistingTargetsByDate(
    String dateStr,
  ) async {
    if (widget.multiTeamMode) {
      final all = await _firestoreService.getAgileTargetsByDate(date: dateStr);
      final scopedIds = _scopedSalesmanIds;
      return Map<String, AgileTarget>.fromEntries(
        all.entries.where((e) => scopedIds.contains(e.key)),
      );
    }
    return _firestoreService.getAgileTargetsForSupervisorByDate(
      supervisorId: widget.supervisor.uid,
      date: dateStr,
    );
  }

  Future<void> _downloadTemplate() async {
    if (_isDownloadingTemplate) return;
    if (widget.team.isEmpty) {
      setState(() {
        _importError =
            'No active salesmen in the current branch scope to include in the template.';
      });
      return;
    }

    setState(() {
      _isDownloadingTemplate = true;
      _downloadSuccessNote = null;
      _importError = null;
    });

    try {
      if (_templateType == AgileTargetTemplateType.monthlyMatrix) {
        final year = _templateMonth.year;
        final month = _templateMonth.month;
        final lastDay = DateTime(year, month + 1, 0).day;
        final startDate =
            '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-01';
        final endDate =
            '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';

        final existing = await _loadExistingTargetsByRange(
          startDate: startDate,
          endDate: endDate,
        );

        final result = await _templateService.downloadMonthlyTemplate(
          supervisor: widget.supervisor,
          team: widget.team,
          year: year,
          month: month,
          existingTargetsByKey: existing,
        );

        if (!mounted) return;
        setState(() {
          _downloadSuccessNote =
              'Downloaded ${result.fileName} (${result.salesmanCount} salesmen × ${result.dayCount} days, pre-filled with saved targets).';
        });
      } else {
        final dateStr = DateFormat('yyyy-MM-dd').format(_templateSingleDate);
        final existing = await _loadExistingTargetsByDate(dateStr);

        final result = await _templateService.downloadSingleDayTemplate(
          supervisor: widget.supervisor,
          team: widget.team,
          date: _templateSingleDate,
          existingTargetsBySalesman: existing,
        );

        if (!mounted) return;
        setState(() {
          _downloadSuccessNote =
              'Downloaded ${result.fileName} (${result.salesmanCount} salesmen for $dateStr).';
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importError = 'Failed to generate template: $error';
      });
    } finally {
      if (mounted) {
        setState(() => _isDownloadingTemplate = false);
      }
    }
  }

  Future<void> _pickAndParseTemplate() async {
    if (_isParsingImport || _isCommittingImport) return;

    setState(() {
      _isParsingImport = true;
      _importError = null;
      _importSuccessNote = null;
    });

    try {
      final picked = await pickSpreadsheetFile();
      if (picked == null) {
        if (mounted) setState(() => _isParsingImport = false);
        return;
      }

      if (!picked.name.toLowerCase().endsWith('.xlsx')) {
        throw const FormatException(
          'Strict Template Check Failed: Only official .xlsx Target Templates are accepted.',
        );
      }

      // Inspect template period first so we can fetch existing targets to
      // preserve untouched metrics when only Prod Calls or only STT is filled.
      final meta = _templateService.inspectTemplatePeriod(picked.bytes);
      final existingTargets = await _loadExistingTargetsByRange(
        startDate: meta.startDate,
        endDate: meta.endDate,
      );

      final preview = _templateService.parseTemplateBytes(
        bytes: picked.bytes,
        fileName: picked.name,
        supervisor: widget.supervisor,
        team: widget.team,
        existingTargetsByKey: existingTargets,
      );

      if (!mounted) return;
      setState(() {
        _importPreview = preview;
        if (preview.totalTargetEntries == 0) {
          _importError =
              'No filled target cells were found in "${picked.name}". Blank cells are left unchanged—fill at least one target cell before importing.';
        }
      });
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _importPreview = null;
        _importError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importPreview = null;
        _importError = '$e';
      });
    } finally {
      if (mounted) {
        setState(() => _isParsingImport = false);
      }
    }
  }

  Future<void> _confirmImportTargets() async {
    final preview = _importPreview;
    if (preview == null || preview.targetsToSave.isEmpty || _isCommittingImport) {
      return;
    }

    setState(() {
      _isCommittingImport = true;
      _importError = null;
      _importSuccessNote = null;
    });

    try {
      await _firestoreService.batchUpsertAgileTargets(preview.targetsToSave);
      if (!mounted) return;
      widget.onTargetsImported();
      setState(() {
        _importSuccessNote =
            'Imported ${preview.totalTargetEntries} target entr${preview.totalTargetEntries == 1 ? 'y' : 'ies'} for ${preview.matchedSalesmanCount} salesm${preview.matchedSalesmanCount == 1 ? 'an' : 'en'} (${preview.period}).';
        _importPreview = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importError = 'Failed to save imported targets: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isCommittingImport = false);
      }
    }
  }

  Future<void> _runExport({
    required DateTime startDate,
    required DateTime endDate,
    required String kind,
  }) async {
    if (_isAnyExporting) return;

    setState(() {
      _isExportingSingle = kind == 'single';
      _isExportingMonth = kind == 'month';
      _isExportingRange = kind == 'range';
      _exportStatusNote = null;
      _exportStatusIsError = false;
    });

    try {
      final result = widget.multiTeamMode
          ? await _exportService.exportSuperuserAgileZip(
              startDate: startDate,
              endDate: endDate,
              allowedSupervisorIds: widget.allowedSupervisorIds,
              allowedSalesmanIds:
                  _scopedSalesmanIds.isEmpty ? null : _scopedSalesmanIds,
            )
          : await _exportService.exportSupervisorAgile(
              supervisor: widget.supervisor,
              startDate: startDate,
              endDate: endDate,
              allowedSalesmanIds:
                  _scopedSalesmanIds.isEmpty ? null : _scopedSalesmanIds,
            );
      if (!mounted) return;
      setState(() {
        _exportStatusNote =
            'Exported ${result.rowCount} row${result.rowCount == 1 ? '' : 's'} to ${result.fileName}';
        _exportStatusIsError = false;
      });
      widget.onExportCompleted?.call(result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _exportStatusNote = e.toString().replaceFirst('Bad state: ', '');
        _exportStatusIsError = true;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isExportingSingle = false;
          _isExportingMonth = false;
          _isExportingRange = false;
        });
      }
    }
  }

  Future<void> _exportCustomRange() async {
    if (_isAnyExporting) return;
    final now = DateTime.now();
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 5, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: DateTimeRange(
        start: _exportSingleDate,
        end: _exportSingleDate,
      ),
      saveText: 'Export',
    );
    if (range == null || !mounted) return;
    await _runExport(
      startDate: range.start,
      endDate: range.end,
      kind: 'range',
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final dialogWidth = (screenWidth * 0.92).clamp(320.0, 1080.0);
    final maxDialogHeight = (screenHeight * 0.88).clamp(480.0, 780.0);
    final useTwoColumns = dialogWidth >= 760;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: dialogWidth,
          maxHeight: maxDialogHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(context),
            const Divider(height: 1, color: Color(0xFFE2E8F0)),
            Flexible(
              child: useTwoColumns
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 1st Column — 75%: Target Setting
                        Expanded(
                          flex: 3,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(20),
                            child: _buildTargetSettingColumn(context),
                          ),
                        ),
                        const VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: Color(0xFFE2E8F0),
                        ),
                        // 2nd Column — 25%: Export Agile Report
                        Expanded(
                          flex: 1,
                          child: Container(
                            color: const Color(0xFFF8FAFC),
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(18),
                              child: _buildExportReportColumn(context),
                            ),
                          ),
                        ),
                      ],
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildTargetSettingColumn(context),
                          const SizedBox(height: 20),
                          const Divider(height: 1, color: Color(0xFFE2E8F0)),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: const Color(0xFFE2E8F0),
                              ),
                            ),
                            child: _buildExportReportColumn(context),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFFF8FAFC), Color(0xFFEEF2FF)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xFF4F46E5).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.tune_rounded,
              color: Color(0xFF4F46E5),
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Target Manager',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${widget.scopeLabel} • ${widget.team.length} active salesm${widget.team.length == 1 ? 'an' : 'en'}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded, color: Color(0xFF475569)),
          ),
        ],
      ),
    );
  }

  Widget _buildTargetSettingColumn(BuildContext context) {
    final monthFmt = DateFormat('MMMM yyyy');
    final dayFmt = DateFormat('MMM dd, yyyy (EEE)');
    final now = DateTime.now();
    final isCurrentMonth =
        _templateMonth.year == now.year && _templateMonth.month == now.month;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section Title
        Row(
          children: [
            const Icon(
              Icons.track_changes_rounded,
              size: 18,
              color: Color(0xFF4F46E5),
            ),
            const SizedBox(width: 8),
            const Text(
              'Target Setting',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A),
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFEEF2FF),
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Text(
                'Excel Template Workflow',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF4F46E5),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Strict Template Warning Banner
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFBEB),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFFDE68A)),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 18,
                color: Color(0xFFB45309),
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Strict Template Policy: Only spreadsheets downloaded from Target Manager can be imported. Do not rename sheets or delete the metadata tab. Leave cells blank to keep existing targets unchanged—enter 0 to explicitly set zero.',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.38,
                    color: Color(0xFF92400E),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Template Mode Cards
        const Text(
          '1. Choose Template Type & Period',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1E293B),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _TemplateModeCard(
                title: 'Monthly Daily Breakdown',
                subtitle:
                    '2-sheet matrix (Prod. Calls & STT) for every day of the month',
                icon: Icons.calendar_month_rounded,
                selected: _templateType == AgileTargetTemplateType.monthlyMatrix,
                onTap: () {
                  setState(() {
                    _templateType = AgileTargetTemplateType.monthlyMatrix;
                    _downloadSuccessNote = null;
                  });
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _TemplateModeCard(
                title: 'Single-Day Snapshot',
                subtitle: 'Single-sheet daily target form for a chosen date',
                icon: Icons.today_rounded,
                selected: _templateType == AgileTargetTemplateType.singleDay,
                onTap: () {
                  setState(() {
                    _templateType = AgileTargetTemplateType.singleDay;
                    _downloadSuccessNote = null;
                  });
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Period Picker + Download Action Bar
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              if (_templateType == AgileTargetTemplateType.monthlyMatrix)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton.outlined(
                      tooltip: 'Previous month',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _shiftTemplateMonth(-1),
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFCBD5E1)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.calendar_month_outlined,
                            size: 16,
                            color: Color(0xFF4F46E5),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            monthFmt.format(_templateMonth),
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      tooltip: 'Next month',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _shiftTemplateMonth(1),
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                    ),
                    if (!isCurrentMonth) ...[
                      const SizedBox(width: 6),
                      TextButton(
                        onPressed: () => setState(() {
                          _templateMonth = DateTime(now.year, now.month, 1);
                          _downloadSuccessNote = null;
                        }),
                        child: const Text('This Month'),
                      ),
                    ],
                  ],
                )
              else
                InkWell(
                  onTap: _pickTemplateSingleDate,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFCBD5E1)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.event_rounded,
                          size: 16,
                          color: Color(0xFF4F46E5),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          dayFmt.format(_templateSingleDate),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(
                          Icons.edit_calendar_outlined,
                          size: 15,
                          color: Color(0xFF64748B),
                        ),
                      ],
                    ),
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: _isDownloadingTemplate ? null : _downloadTemplate,
                icon: _isDownloadingTemplate
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_rounded, size: 18),
                label: Text(
                  _isDownloadingTemplate
                      ? 'Generating...'
                      : 'Download Target Template',
                ),
              ),
            ],
          ),
        ),

        if (_downloadSuccessNote != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFA7F3D0)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_outline_rounded,
                  size: 16,
                  color: Color(0xFF059669),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _downloadSuccessNote!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF065F46),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 18),

        // Step 2: Import Target Template
        const Text(
          '2. Import Completed Target Template',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1E293B),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D9488).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.upload_file_rounded,
                      color: Color(0xFF0D9488),
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Upload Filled Excel Template (.xlsx)',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Targets are strictly validated and previewed here before saving.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: (_isParsingImport || _isCommittingImport)
                        ? null
                        : _pickAndParseTemplate,
                    icon: _isParsingImport
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.folder_open_rounded, size: 17),
                    label: Text(
                      _isParsingImport ? 'Validating...' : 'Choose File',
                    ),
                  ),
                ],
              ),

              if (_importError != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 17,
                        color: Color(0xFFDC2626),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _importError!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF991B1B),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              if (_importSuccessNote != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFECFDF5),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFA7F3D0)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.check_circle_rounded,
                        size: 17,
                        color: Color(0xFF059669),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _importSuccessNote!,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFF065F46),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              if (_importPreview != null) ...[
                const SizedBox(height: 12),
                _buildImportPreviewCard(_importPreview!),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildImportPreviewCard(AgileTargetImportPreview preview) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFC7D2FE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.fact_check_outlined,
                size: 17,
                color: Color(0xFF4F46E5),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Import Preview • ${preview.fileName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _PreviewStatChip(
                label: '${preview.templateLabel} (${preview.period})',
                color: const Color(0xFF4F46E5),
              ),
              _PreviewStatChip(
                label: '${preview.matchedSalesmanCount} salesmen matched',
                color: const Color(0xFF0D9488),
              ),
              _PreviewStatChip(
                label:
                    '${preview.totalTargetEntries} target${preview.totalTargetEntries == 1 ? '' : 's'} across ${preview.affectedDateCount} day${preview.affectedDateCount == 1 ? '' : 's'}',
                color: const Color(0xFF2563EB),
              ),
              if (preview.skippedBlankCells > 0)
                _PreviewStatChip(
                  label: '${preview.skippedBlankCells} blank cells untouched',
                  color: const Color(0xFF64748B),
                ),
            ],
          ),
          if (preview.salesmanSummaries.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: preview.salesmanSummaries
                  .map(
                    (s) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Text(
                        '${s.salesmanCode} • ${s.salesmanName} (${s.updatedDays}d)',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF334155),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
          if (preview.warnings.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              constraints: const BoxConstraints(maxHeight: 110),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: preview.warnings.length,
                itemBuilder: (context, index) => Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(
                    '• ${preview.warnings[index]}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: Color(0xFF92400E),
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _isCommittingImport
                    ? null
                    : () => setState(() {
                          _importPreview = null;
                          _importError = null;
                        }),
                child: const Text('Clear'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed:
                    (_isCommittingImport || preview.totalTargetEntries == 0)
                        ? null
                        : _confirmImportTargets,
                icon: _isCommittingImport
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_rounded, size: 17),
                label: Text(
                  _isCommittingImport
                      ? 'Saving...'
                      : 'Confirm & Save Targets (${preview.totalTargetEntries})',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildExportReportColumn(BuildContext context) {
    final dayFmt = DateFormat('MMM dd, yyyy');
    final monthFmt = DateFormat('MMM yyyy');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Row(
          children: [
            Icon(
              Icons.file_download_outlined,
              size: 18,
              color: Color(0xFF0D9488),
            ),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                'Export Agile Report',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          widget.multiTeamMode
              ? 'Download per-supervisor reports (.zip).'
              : 'Download team performance reports in Excel.',
          style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
        ),
        const SizedBox(height: 14),

        // Card 1: Single-Day Snapshot
        _ExportOptionCard(
          title: 'Single-Day Snapshot',
          subtitle: 'Performance for one specific date',
          icon: Icons.today_outlined,
          accentColor: const Color(0xFF2563EB),
          pickerWidget: InkWell(
            onTap: _pickExportSingleDate,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFCBD5E1)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.event_outlined,
                    size: 15,
                    color: Color(0xFF2563EB),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      dayFmt.format(_exportSingleDate),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                  ),
                  const Icon(
                    Icons.arrow_drop_down_rounded,
                    size: 18,
                    color: Color(0xFF64748B),
                  ),
                ],
              ),
            ),
          ),
          buttonLabel: _isExportingSingle ? 'Exporting...' : 'Export Day',
          isLoading: _isExportingSingle,
          onPressed: _isAnyExporting
              ? null
              : () => _runExport(
                    startDate: _exportSingleDate,
                    endDate: _exportSingleDate,
                    kind: 'single',
                  ),
        ),
        const SizedBox(height: 12),

        // Card 2: Monthly Daily Breakdown
        _ExportOptionCard(
          title: 'Monthly Daily Breakdown',
          subtitle: 'All daily records for the chosen month',
          icon: Icons.calendar_month_outlined,
          accentColor: const Color(0xFF0D9488),
          pickerWidget: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFCBD5E1)),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Previous month',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  onPressed: () => _shiftExportMonth(-1),
                  icon: const Icon(Icons.chevron_left_rounded, size: 18),
                ),
                Expanded(
                  child: Text(
                    monthFmt.format(_exportMonth),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Next month',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  onPressed: () => _shiftExportMonth(1),
                  icon: const Icon(Icons.chevron_right_rounded, size: 18),
                ),
              ],
            ),
          ),
          buttonLabel: _isExportingMonth ? 'Exporting...' : 'Export Month',
          isLoading: _isExportingMonth,
          onPressed: _isAnyExporting
              ? null
              : () {
                  final start = DateTime(
                    _exportMonth.year,
                    _exportMonth.month,
                    1,
                  );
                  final end = DateTime(
                    _exportMonth.year,
                    _exportMonth.month + 1,
                    0,
                  );
                  _runExport(startDate: start, endDate: end, kind: 'month');
                },
        ),
        const SizedBox(height: 12),

        // Compact Card 3: Custom Date Range
        OutlinedButton.icon(
          onPressed: _isAnyExporting ? null : _exportCustomRange,
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: _isExportingRange
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.date_range_rounded, size: 17),
          label: Text(
            _isExportingRange ? 'Exporting...' : 'Custom Date Range',
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
        ),

        if (_exportStatusNote != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: _exportStatusIsError
                  ? const Color(0xFFFEF2F2)
                  : const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _exportStatusIsError
                    ? const Color(0xFFFECACA)
                    : const Color(0xFFA7F3D0),
              ),
            ),
            child: Text(
              _exportStatusNote!,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: _exportStatusIsError
                    ? const Color(0xFF991B1B)
                    : const Color(0xFF065F46),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _TemplateModeCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _TemplateModeCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFEEF2FF) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? const Color(0xFF4F46E5) : const Color(0xFFE2E8F0),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 19,
              color: selected
                  ? const Color(0xFF4F46E5)
                  : const Color(0xFF64748B),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: selected
                          ? const Color(0xFF312E81)
                          : const Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 11.5,
                      height: 1.3,
                      color: Color(0xFF64748B),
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

class _PreviewStatChip extends StatelessWidget {
  final String label;
  final Color color;

  const _PreviewStatChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _ExportOptionCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accentColor;
  final Widget pickerWidget;
  final String buttonLabel;
  final bool isLoading;
  final VoidCallback? onPressed;

  const _ExportOptionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accentColor,
    required this.pickerWidget,
    required this.buttonLabel,
    required this.isLoading,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: accentColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 10),
          pickerWidget,
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              backgroundColor: accentColor.withValues(alpha: 0.12),
              foregroundColor: accentColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: isLoading
                ? SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accentColor,
                    ),
                  )
                : const Icon(Icons.download_rounded, size: 16),
            label: Text(
              buttonLabel,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

