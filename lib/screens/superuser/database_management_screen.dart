import 'package:flutter/foundation.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/approval_request_model.dart';
import 'package:compact_sales_monitoring/models/customer_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/geo_hierarchy_model.dart';
import 'package:compact_sales_monitoring/models/item_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/archive_service.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/customer_masterdata_service.dart';
import 'package:compact_sales_monitoring/services/file_picker_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/geo_hierarchy_service.dart';
import 'package:compact_sales_monitoring/services/item_masterdata_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';
import 'package:compact_sales_monitoring/widgets/approval_requests_dialog.dart';
import 'package:compact_sales_monitoring/widgets/transaction_validation_card.dart';

class DatabaseManagementScreen extends StatefulWidget {
  const DatabaseManagementScreen({super.key});

  @override
  State<DatabaseManagementScreen> createState() =>
      _DatabaseManagementScreenState();
}

class _DatabaseManagementScreenState extends State<DatabaseManagementScreen> {
  static final DateFormat _displayDateFormat = DateFormat('MMM d, yyyy');
  static final DateFormat _dateTimeFormat = DateFormat('MMM d, yyyy h:mm a');

  final ArchiveService _archiveService = ArchiveService();
  final FirestoreService _firestoreService = FirestoreService();
  final ItemMasterdataService _itemMasterdataService = ItemMasterdataService();
  final CustomerMasterdataService _customerMasterdataService =
      CustomerMasterdataService();
  final GeoHierarchyService _geoHierarchyService = GeoHierarchyService();

  DateTime _startDate = _normalizeDate(DateTime.now());
  DateTime _endDate = _normalizeDate(DateTime.now());
  bool _isSingleDate = true;

  ImageRangePreview? _preview;
  bool _isLoadingPreview = false;
  bool _isArchiving = false;
  bool _isDeleting = false;
  String? _previewError;

  ItemMasterdata? _itemMasterdata;
  bool _isLoadingMasterdata = false;
  bool _isUploadingMasterdata = false;
  String? _masterdataError;

  CustomerMasterdata? _customerMasterdata;
  bool _isLoadingCustomerData = false;
  bool _isUploadingCustomerData = false;
  String? _customerDataError;

  GeoHierarchyData? _geoHierarchyData;
  bool _isLoadingGeoData = false;
  bool _isUploadingGeoData = false;
  String? _geoDataError;

  static DateTime _normalizeDate(DateTime d) => DateTime(d.year, d.month, d.day);

  @override
  void initState() {
    super.initState();
    _loadPreview();
    _loadItemMasterdata();
    _loadCustomerMasterdata();
    _loadGeoHierarchy();
  }

  Future<void> _loadItemMasterdata() async {
    final companyId = context.read<AuthProvider>().currentUser?.companyId?.trim();
    if (companyId == null || companyId.isEmpty) return;

    setState(() {
      _isLoadingMasterdata = true;
      _masterdataError = null;
    });
    try {
      final data = await _itemMasterdataService.getRemoteMasterdata(companyId);
      if (!mounted) return;
      setState(() {
        _itemMasterdata = data;
        _isLoadingMasterdata = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _masterdataError = 'Failed to load Item Masterdata: $e';
        _isLoadingMasterdata = false;
      });
    }
  }

  void _handleDownloadMasterdataTemplate() {
    if (!kIsWeb) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Template download is available on the Web portal.'),
        ),
      );
      return;
    }
    try {
      final bytes = ItemMasterdata.buildTemplateWorkbookBytes();
      downloadFile('item_masterdata_template.xlsx', bytes);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to generate template: $e')),
      );
    }
  }

  Future<void> _handleUploadItemMasterdata() async {
    if (_isUploadingMasterdata) return;
    final currentUser = context.read<AuthProvider>().currentUser;
    final companyId = currentUser?.companyId?.trim() ?? '';
    if (companyId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Your Superuser account has no company ID assigned.'),
        ),
      );
      return;
    }

    PickedFileData? picked;
    try {
      picked = await pickSpreadsheetFile();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to select file: $e')),
      );
      return;
    }
    if (picked == null || !mounted) return;

    ItemMasterParseResult parsed;
    try {
      parsed = ItemMasterdata.parseFileBytes(
        bytes: picked.bytes,
        fileName: picked.name,
      );
    } catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.error_outline, color: Colors.red),
              SizedBox(width: 8),
              Expanded(child: Text('Invalid Item Masterdata File')),
            ],
          ),
          content: Text(
            e.toString().replaceFirst('FormatException: ', ''),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => _ItemMasterdataPreviewDialog(
        fileName: picked!.name,
        parseResult: parsed,
        existingCount: _itemMasterdata?.itemCount ?? 0,
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isUploadingMasterdata = true;
      _masterdataError = null;
    });
    try {
      final saved = await _itemMasterdataService.replaceMasterdata(
        companyId: companyId,
        items: parsed.items,
        updatedBy: currentUser?.uid,
        updatedByName: currentUser?.name ?? currentUser?.email,
        sourceFileName: picked.name,
      );
      if (!mounted) return;
      setState(() {
        _itemMasterdata = saved;
        _isUploadingMasterdata = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Item Masterdata updated (v${saved.version}): ${saved.itemCount} item(s) saved.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _masterdataError = 'Upload failed: $e';
        _isUploadingMasterdata = false;
      });
    }
  }

  Future<void> _handleViewMasterdataItems() async {
    final data = _itemMasterdata;
    if (data == null || data.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _ItemMasterdataViewerDialog(masterdata: data),
    );
  }

  // ---------------------------------------------------------------------------
  // Customer Reference Data (Card 4)
  // ---------------------------------------------------------------------------
  Future<void> _loadCustomerMasterdata() async {
    final companyId = context.read<AuthProvider>().currentUser?.companyId?.trim();
    if (companyId == null || companyId.isEmpty) return;

    setState(() {
      _isLoadingCustomerData = true;
      _customerDataError = null;
    });
    try {
      final data =
          await _customerMasterdataService.getRemoteMasterdata(companyId);
      if (!mounted) return;
      setState(() {
        _customerMasterdata = data;
        _isLoadingCustomerData = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _customerDataError = 'Failed to load Customer Reference Data: $e';
        _isLoadingCustomerData = false;
      });
    }
  }

  void _handleDownloadCustomerTemplate() {
    if (!kIsWeb) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Template download is available on the Web portal.'),
        ),
      );
      return;
    }
    try {
      final bytes = CustomerMasterdata.buildTemplateWorkbookBytes();
      downloadFile('customer_masterdata_template.xlsx', bytes);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to generate template: $e')),
      );
    }
  }

  Future<void> _handleUploadCustomerMasterdata() async {
    if (_isUploadingCustomerData) return;
    final currentUser = context.read<AuthProvider>().currentUser;
    final companyId = currentUser?.companyId?.trim() ?? '';
    if (companyId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Your Superuser account has no company ID assigned.'),
        ),
      );
      return;
    }

    PickedFileData? picked;
    try {
      picked = await pickSpreadsheetFile();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to select file: $e')),
      );
      return;
    }
    if (picked == null || !mounted) return;

    CustomerMasterParseResult parsed;
    try {
      parsed = CustomerMasterdata.parseFileBytes(
        bytes: picked.bytes,
        fileName: picked.name,
      );
    } catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.error_outline, color: Colors.red),
              SizedBox(width: 8),
              Expanded(child: Text('Invalid Customer Reference File')),
            ],
          ),
          content: Text(
            e.toString().replaceFirst('FormatException: ', ''),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CustomerMasterdataPreviewDialog(
        fileName: picked!.name,
        parseResult: parsed,
        existingCount: _customerMasterdata?.customerCount ?? 0,
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isUploadingCustomerData = true;
      _customerDataError = null;
    });
    try {
      final saved = await _customerMasterdataService.replaceMasterdata(
        companyId: companyId,
        entries: parsed.entries,
        updatedBy: currentUser?.uid,
        updatedByName: currentUser?.name ?? currentUser?.email,
        sourceFileName: picked.name,
      );
      if (!mounted) return;
      setState(() {
        _customerMasterdata = saved;
        _isUploadingCustomerData = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Customer Reference updated (v${saved.version}): ${saved.customerCount} customer(s) saved.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _customerDataError = 'Upload failed: $e';
        _isUploadingCustomerData = false;
      });
    }
  }

  Future<void> _handleViewCustomerMasterdata() async {
    final data = _customerMasterdata;
    if (data == null || data.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _CustomerMasterdataViewerDialog(masterdata: data),
    );
  }

  // ---------------------------------------------------------------------------
  // Geo Hierarchy Data (Card 5)
  // ---------------------------------------------------------------------------
  Future<void> _loadGeoHierarchy() async {
    final companyId = context.read<AuthProvider>().currentUser?.companyId?.trim();
    if (companyId == null || companyId.isEmpty) return;

    setState(() {
      _isLoadingGeoData = true;
      _geoDataError = null;
    });
    try {
      final data = await _geoHierarchyService.getRemoteGeoHierarchy(companyId);
      if (!mounted) return;
      setState(() {
        _geoHierarchyData = data;
        _isLoadingGeoData = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _geoDataError = 'Failed to load Geo Hierarchy Data: $e';
        _isLoadingGeoData = false;
      });
    }
  }

  void _handleDownloadGeoTemplate() {
    if (!kIsWeb) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Template download is available on the Web portal.'),
        ),
      );
      return;
    }
    try {
      final bytes = GeoHierarchyData.buildTemplateWorkbookBytes();
      downloadFile('geo_hierarchy_template.xlsx', bytes);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to generate template: $e')),
      );
    }
  }

  Future<void> _handleUploadGeoHierarchy() async {
    if (_isUploadingGeoData) return;
    final currentUser = context.read<AuthProvider>().currentUser;
    final companyId = currentUser?.companyId?.trim() ?? '';
    if (companyId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Your Superuser account has no company ID assigned.'),
        ),
      );
      return;
    }

    PickedFileData? picked;
    try {
      picked = await pickSpreadsheetFile();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to select file: $e')),
      );
      return;
    }
    if (picked == null || !mounted) return;

    GeoHierarchyParseResult parsed;
    try {
      parsed = GeoHierarchyData.parseFileBytes(
        bytes: picked.bytes,
        fileName: picked.name,
      );
    } catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.error_outline, color: Colors.red),
              SizedBox(width: 8),
              Expanded(child: Text('Invalid Geo Hierarchy File')),
            ],
          ),
          content: Text(
            e.toString().replaceFirst('FormatException: ', ''),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _GeoHierarchyPreviewDialog(
        fileName: picked!.name,
        parseResult: parsed,
        existingCount: _geoHierarchyData?.entryCount ?? 0,
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isUploadingGeoData = true;
      _geoDataError = null;
    });
    try {
      final saved = await _geoHierarchyService.replaceGeoHierarchy(
        companyId: companyId,
        entries: parsed.entries,
        updatedBy: currentUser?.uid,
        updatedByName: currentUser?.name ?? currentUser?.email,
        sourceFileName: picked.name,
      );
      if (!mounted) return;
      setState(() {
        _geoHierarchyData = saved;
        _isUploadingGeoData = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Geo Hierarchy updated (v${saved.version}): ${saved.entryCount} barangay(s) saved.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _geoDataError = 'Upload failed: $e';
        _isUploadingGeoData = false;
      });
    }
  }

  Future<void> _handleViewGeoHierarchy() async {
    final data = _geoHierarchyData;
    if (data == null || data.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _GeoHierarchyViewerDialog(geoData: data),
    );
  }

  String _rangeLabel() {
    if (_startDate == _endDate) {
      return _displayDateFormat.format(_startDate);
    }
    return '${_displayDateFormat.format(_startDate)} – ${_displayDateFormat.format(_endDate)}';
  }

  Future<Set<String>?> _resolveAllowedSalesmanIdsForViewer() async {
    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null || currentUser.role == UserRole.superuser) {
      return null;
    }
    final companyId = currentUser.companyId?.trim();
    final rawSalesmen = (companyId != null && companyId.isNotEmpty)
        ? await _firestoreService.getUsersByRoleAndCompany(
            UserRole.salesman,
            companyId,
          )
        : await _firestoreService.getUsersByRole(UserRole.salesman);
    final scoped = BranchScopeHelper.filterUsersForViewer(
      rawSalesmen,
      viewer: currentUser,
    );
    return scoped.map((u) => u.uid).toSet();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _isLoadingPreview = true;
      _previewError = null;
    });

    try {
      final companyId = context.read<AuthProvider>().currentUser?.companyId;
      final allowedSalesmanIds = await _resolveAllowedSalesmanIdsForViewer();
      final preview = await _archiveService.previewSavedImages(
        startDate: _startDate,
        endDate: _endDate,
        companyId: companyId,
        allowedSalesmanIds: allowedSalesmanIds,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _isLoadingPreview = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _previewError = 'Failed to scan saved images: $e';
        _isLoadingPreview = false;
      });
    }
  }

  Future<void> _pickSingleDate() async {
    final today = _normalizeDate(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate.isAfter(today) ? today : _startDate,
      firstDate: DateTime(2024),
      lastDate: today,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startDate = _normalizeDate(picked);
      _endDate = _startDate;
    });
    await _loadPreview();
  }

  Future<void> _pickDateRange() async {
    final today = _normalizeDate(DateTime.now());
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: today,
      initialDateRange: DateTimeRange(start: _startDate, end: _endDate),
      helpText: 'Select date range for database management',
      saveText: 'Apply',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startDate = _normalizeDate(picked.start);
      _endDate = _normalizeDate(picked.end);
    });
    await _loadPreview();
  }

  Future<void> _handleArchive() async {
    if (_isArchiving || _isDeleting) return;
    setState(() => _isArchiving = true);
    try {
      final companyId = context.read<AuthProvider>().currentUser?.companyId;
      final allowedSalesmanIds = await _resolveAllowedSalesmanIdsForViewer();
      final result = await _archiveService.archiveRoutes(
        startDate: _startDate,
        endDate: _endDate,
        deleteAfterArchive: false,
        companyId: companyId,
        allowedSalesmanIds: allowedSalesmanIds,
      );
      if (!mounted) return;
      await _showArchiveCompleteDialog(result);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Archive failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isArchiving = false);
      }
    }
  }

  Future<void> _handleDeleteSavedImages() async {
    if (_isArchiving || _isDeleting) return;
    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null) return;
    final isAdmin = currentUser.role == UserRole.admin;
    final imageCount = _preview?.imageCount ?? 0;
    final routeCount = _preview?.routeCount ?? 0;

    if (imageCount == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No saved images found for the selected date/range.'),
        ),
      );
      return;
    }

    if (isAdmin) {
      final confirmRequest = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.approval_outlined, color: Colors.deepOrange),
              SizedBox(width: 8),
              Expanded(child: Text('Request Image Deletion Approval?')),
            ],
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Date Range: ${_rangeLabel()}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(
                  'This will submit an approval request to Superuser to permanently delete $imageCount saved call image(s) across $routeCount route(s) within your assigned branch(es).',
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
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Submit Approval Request'),
            ),
          ],
        ),
      );
      if (confirmRequest != true || !mounted) return;

      setState(() => _isDeleting = true);
      try {
        final isoFmt = DateFormat('yyyy-MM-dd');
        await _firestoreService.createApprovalRequest(
          companyId: currentUser.companyId?.trim() ?? '',
          type: ApprovalRequestType.deleteSavedImages,
          requester: currentUser,
          payload: {
            'startDate': isoFmt.format(_startDate),
            'endDate': isoFmt.format(_endDate),
            'routeCount': routeCount,
            'imageCount': imageCount,
            'branchIds': currentUser.effectiveBranchIds.toList(),
          },
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Delete Saved Images request submitted for Superuser approval.',
            ),
          ),
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to submit request: $e')),
        );
      } finally {
        if (mounted) setState(() => _isDeleting = false);
      }
      return;
    }

    final confirmController = TextEditingController();
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final matchesDelete =
                confirmController.text.trim().toUpperCase() == 'DELETE';
            return AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Colors.red),
                  SizedBox(width: 8),
                  Expanded(child: Text('Delete Saved Images?')),
                ],
              ),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Date Range: ${_rangeLabel()}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'This will permanently delete $imageCount saved call image(s) across $routeCount route(s) from Firebase Storage.',
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.green.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.green.shade200),
                      ),
                      child: const Text(
                        'Route GPS checkpoints, call timestamps, and captured sales transactions in Firestore will be preserved.',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Tip: Run "Archive Saved Images" first if you need an offline backup.',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: confirmController,
                      onChanged: (_) => setDialogState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Type DELETE to confirm',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.red.shade700,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: matchesDelete
                      ? () => Navigator.pop(dialogContext, true)
                      : null,
                  child: const Text('Delete Saved Images'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      confirmController.dispose();
    }

    if (confirmed != true || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      final companyId = context.read<AuthProvider>().currentUser?.companyId;
      final result = await _archiveService.deleteSavedImages(
        startDate: _startDate,
        endDate: _endDate,
        companyId: companyId,
      );
      if (!mounted) return;
      await _loadPreview();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Deleted ${result.deletedImageCount} image(s) across ${result.affectedRouteCount} route(s).'
            '${result.failedImageCount > 0 ? ' (${result.failedImageCount} already missing or skipped)' : ''}',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Delete failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isDeleting = false);
      }
    }
  }

  Future<void> _showArchiveCompleteDialog(ArchiveResult result) async {
    final dateFolderLabel = result.dateFolders.length <= 3
        ? result.dateFolders.join(', ')
        : '${result.dateFolders.first}, ${result.dateFolders[1]}, +${result.dateFolders.length - 2} more';

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Archive Complete'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Date range: ${result.startDate} to ${result.endDate}'),
              const SizedBox(height: 8),
              Text('Routes included: ${result.routeCount}'),
              Text('Images exported: ${result.imageCount}'),
              const SizedBox(height: 8),
              const Text(
                'No images or route records were deleted. Use "Delete Saved Images" separately when you are ready to free storage.',
                style: TextStyle(fontSize: 12.5, color: Colors.black87),
              ),
              const SizedBox(height: 12),
              const Text(
                'Saved ZIP',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              SelectableText('${result.zipFileName} (${result.zipPath})'),
              const SizedBox(height: 12),
              const Text(
                'ZIP structure',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text('- ${result.workbookFileName}'),
              Text('- Date folders: $dateFolderLabel'),
              const Text(
                '- Inside each date: salesman folders with first/last call images',
              ),
            ],
          ),
        ),
        actions: [
          if (!kIsWeb)
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: result.zipPath));
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Archive path copied')),
                );
              },
              child: const Text('Copy Path'),
            ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = _isArchiving || _isDeleting;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Database Management'),
        actions: [
          IconButton(
            tooltip: 'Refresh Storage Scan',
            onPressed: (_isLoadingPreview || busy) ? null : _loadPreview,
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: DeviceActivationBannerWrapper(
        child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              // Date Selection & Preview Card
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: Colors.grey.shade300),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Select Target Date or Date Range',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Choose a single day or range to archive or clean up saved call images in Firebase Storage.',
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.grey.shade600,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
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
                            onSelectionChanged: busy
                                ? null
                                : (sel) {
                                    setState(() {
                                      _isSingleDate = sel.first;
                                      if (_isSingleDate) {
                                        _endDate = _startDate;
                                      }
                                    });
                                    _loadPreview();
                                  },
                          ),
                          OutlinedButton.icon(
                            onPressed: busy
                                ? null
                                : (_isSingleDate
                                    ? _pickSingleDate
                                    : _pickDateRange),
                            icon: const Icon(Icons.calendar_month, size: 18),
                            label: Text(_rangeLabel()),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      const Divider(height: 1),
                      const SizedBox(height: 14),
                      if (_isLoadingPreview)
                        const Row(
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 10),
                            Text('Scanning routes and saved images...'),
                          ],
                        )
                      else if (_previewError != null)
                        Text(
                          _previewError!,
                          style: const TextStyle(color: Colors.red),
                        )
                      else
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          children: [
                            _StatChip(
                              icon: Icons.route_outlined,
                              label: 'Matching Routes',
                              value: '${_preview?.routeCount ?? 0}',
                              color: Colors.indigo,
                            ),
                            _StatChip(
                              icon: Icons.photo_library_outlined,
                              label: 'Saved Call Images',
                              value: '${_preview?.imageCount ?? 0}',
                              color: Colors.teal.shade700,
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Card 1: Archive Saved Images (Download Only)
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: Colors.teal.shade200),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: Colors.teal.shade50,
                            child: Icon(
                              Icons.archive_outlined,
                              color: Colors.teal.shade800,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '1. Archive Saved Images (Download ZIP)',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Downloads a ZIP organized by Date / Salesman with all saved First & Last Call images plus the Routes Excel workbook. Does not delete anything.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          onPressed: (busy ||
                                  _isLoadingPreview ||
                                  (_preview?.routeCount ?? 0) == 0)
                              ? null
                              : _handleArchive,
                          icon: _isArchiving
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.download_rounded),
                          label: Text(
                            _isArchiving
                                ? 'Building Archive...'
                                : 'Archive Saved Images',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Card 2: Delete Saved Images (Separate Process, Images Only)
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: Colors.red.shade200),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: Colors.red.shade50,
                            child: Icon(
                              Icons.delete_sweep_outlined,
                              color: Colors.red.shade700,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '2. Delete Saved Images (Free Storage Space)',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Permanently removes saved call photos from Firebase Storage for the selected date/range while preserving all route GPS checkpoints, call timestamps, and sales transactions.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (context.watch<AuthProvider>().currentUser != null)
                        StreamBuilder<List<ApprovalRequest>>(
                          stream: _firestoreService.watchApprovalRequests(
                            companyId: context
                                .read<AuthProvider>()
                                .currentUser
                                ?.companyId,
                            requesterUid: context
                                        .read<AuthProvider>()
                                        .currentUser
                                        ?.role ==
                                    UserRole.superuser
                                ? null
                                : context.read<AuthProvider>().currentUser?.uid,
                          ),
                          builder: (context, snap) {
                            final pendingImgReqs = (snap.data ?? const [])
                                .where(
                                  (r) =>
                                      r.isPending &&
                                      r.type ==
                                          ApprovalRequestType.deleteSavedImages,
                                )
                                .toList();
                            if (pendingImgReqs.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            final isSu = context
                                    .read<AuthProvider>()
                                    .currentUser
                                    ?.role ==
                                UserRole.superuser;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.amber.shade50,
                                borderRadius: BorderRadius.circular(10),
                                border:
                                    Border.all(color: Colors.amber.shade200),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.approval_outlined,
                                    size: 18,
                                    color: Colors.amber.shade900,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      isSu
                                          ? '${pendingImgReqs.length} pending Admin image deletion request(s) awaiting approval.'
                                          : 'You have ${pendingImgReqs.length} pending image deletion request(s) awaiting Superuser approval.',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.amber.shade900,
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => showApprovalRequestsDialog(
                                      context,
                                      onResolved: _loadPreview,
                                    ),
                                    child: const Text('Review'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.red.shade700,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: (busy ||
                                  _isLoadingPreview ||
                                  (_preview?.imageCount ?? 0) == 0)
                              ? null
                              : _handleDeleteSavedImages,
                          icon: _isDeleting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Icon(
                                  context
                                              .watch<AuthProvider>()
                                              .currentUser
                                              ?.role ==
                                          UserRole.admin
                                      ? Icons.approval_outlined
                                      : Icons.delete_forever_outlined,
                                ),
                          label: Text(
                            _isDeleting
                                ? (context
                                            .read<AuthProvider>()
                                            .currentUser
                                            ?.role ==
                                        UserRole.admin
                                    ? 'Submitting Request...'
                                    : 'Deleting Images...')
                                : (context
                                            .watch<AuthProvider>()
                                            .currentUser
                                            ?.role ==
                                        UserRole.admin
                                    ? 'Request Image Deletion Approval'
                                    : 'Delete Saved Images'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Card 3: Item Masterdata (Invoice Description Lookup)
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: Colors.indigo.shade200),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: Colors.indigo.shade50,
                            child: Icon(
                              Icons.inventory_2_outlined,
                              color: Colors.indigo.shade700,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '3. Item Masterdata (Invoice Description Lookup)',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Upload a 5-column Excel (.xlsx) or CSV file (Item Code, Item Description, CS, SC, PC) for your company. Descriptions resolve SFA invoices cleanly and CS/SC/PC prices serve as the read-only price reference for manual transactions.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Refresh Masterdata',
                            onPressed: (_isLoadingMasterdata ||
                                    _isUploadingMasterdata)
                                ? null
                                : _loadItemMasterdata,
                            icon: const Icon(Icons.refresh),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (_isLoadingMasterdata)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: LinearProgressIndicator(),
                        )
                      else if (_masterdataError != null)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: Text(
                            _masterdataError!,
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
                            _StatChip(
                              icon: Icons.list_alt_outlined,
                              label: 'Items',
                              value: '${_itemMasterdata?.itemCount ?? 0}',
                              color: Colors.indigo,
                            ),
                            _StatChip(
                              icon: Icons.tag_outlined,
                              label: 'Version',
                              value: (_itemMasterdata?.version ?? 0) > 0
                                  ? 'v${_itemMasterdata!.version}'
                                  : 'Not uploaded',
                              color: Colors.teal.shade700,
                            ),
                            if (_itemMasterdata != null &&
                                _itemMasterdata!.isNotEmpty)
                              _StatChip(
                                icon: Icons.schedule_outlined,
                                label: 'Updated',
                                value: _dateTimeFormat.format(
                                  _itemMasterdata!.updatedAt.toLocal(),
                                ),
                                color: Colors.blueGrey.shade700,
                              ),
                          ],
                        ),
                      if (_itemMasterdata != null &&
                          _itemMasterdata!.isNotEmpty &&
                          (_itemMasterdata!.sourceFileName != null ||
                              _itemMasterdata!.updatedByName != null)) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Source: ${_itemMasterdata!.sourceFileName ?? '-'}'
                          '${_itemMasterdata!.updatedByName != null ? '  •  Uploaded by ${_itemMasterdata!.updatedByName}' : ''}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.end,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _isUploadingMasterdata
                                ? null
                                : _handleDownloadMasterdataTemplate,
                            icon: const Icon(Icons.download_outlined, size: 18),
                            label: const Text('Download Template (.xlsx)'),
                          ),
                          if (_itemMasterdata != null &&
                              _itemMasterdata!.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: _isUploadingMasterdata
                                  ? null
                                  : _handleViewMasterdataItems,
                              icon: const Icon(Icons.search, size: 18),
                              label: Text(
                                'View Items (${_itemMasterdata!.itemCount})',
                              ),
                            ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.indigo.shade700,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: (_isUploadingMasterdata ||
                                    _isLoadingMasterdata)
                                ? null
                                : _handleUploadItemMasterdata,
                            icon: _isUploadingMasterdata
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.upload_file_outlined),
                            label: Text(
                              _isUploadingMasterdata
                                  ? 'Uploading...'
                                  : 'Upload Excel / CSV',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Card 4: Customer Reference Data
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: Colors.teal.shade200),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: Colors.teal.shade50,
                            child: Icon(
                              Icons.storefront_outlined,
                              color: Colors.teal.shade800,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '4. Customer Reference Data (Analytics Lookup)',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Upload a 7-column Excel (.xlsx) or CSV file (Customer Code, Customer Name, Address, Barangay, City, Province, TIN). Existing SFA customers resolve directly to their exact Barangay, City, Province, and TIN in Transactions Analytics.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Refresh Customer Data',
                            onPressed: (_isLoadingCustomerData ||
                                    _isUploadingCustomerData)
                                ? null
                                : _loadCustomerMasterdata,
                            icon: const Icon(Icons.refresh),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (_isLoadingCustomerData)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: LinearProgressIndicator(),
                        )
                      else if (_customerDataError != null)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: Text(
                            _customerDataError!,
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
                            _StatChip(
                              icon: Icons.people_outline,
                              label: 'Customers',
                              value: '${_customerMasterdata?.customerCount ?? 0}',
                              color: Colors.teal.shade700,
                            ),
                            _StatChip(
                              icon: Icons.tag_outlined,
                              label: 'Version',
                              value: (_customerMasterdata?.version ?? 0) > 0
                                  ? 'v${_customerMasterdata!.version}'
                                  : 'Not uploaded',
                              color: Colors.indigo,
                            ),
                            if (_customerMasterdata != null &&
                                _customerMasterdata!.isNotEmpty)
                              _StatChip(
                                icon: Icons.schedule_outlined,
                                label: 'Updated',
                                value: _dateTimeFormat.format(
                                  _customerMasterdata!.updatedAt.toLocal(),
                                ),
                                color: Colors.blueGrey.shade700,
                              ),
                          ],
                        ),
                      if (_customerMasterdata != null &&
                          _customerMasterdata!.isNotEmpty &&
                          (_customerMasterdata!.sourceFileName != null ||
                              _customerMasterdata!.updatedByName != null)) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Source: ${_customerMasterdata!.sourceFileName ?? '-'}'
                          '${_customerMasterdata!.updatedByName != null ? '  •  Uploaded by ${_customerMasterdata!.updatedByName}' : ''}'
                          '${_customerMasterdata!.chunkCount > 1 ? '  •  ${_customerMasterdata!.chunkCount} buckets' : ''}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.end,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _isUploadingCustomerData
                                ? null
                                : _handleDownloadCustomerTemplate,
                            icon: const Icon(Icons.download_outlined, size: 18),
                            label: const Text('Download Template (.xlsx)'),
                          ),
                          if (_customerMasterdata != null &&
                              _customerMasterdata!.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: _isUploadingCustomerData
                                  ? null
                                  : _handleViewCustomerMasterdata,
                              icon: const Icon(Icons.search, size: 18),
                              label: Text(
                                'View Customers (${_customerMasterdata!.customerCount})',
                              ),
                            ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.teal.shade700,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: (_isUploadingCustomerData ||
                                    _isLoadingCustomerData)
                                ? null
                                : _handleUploadCustomerMasterdata,
                            icon: _isUploadingCustomerData
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.upload_file_outlined),
                            label: Text(
                              _isUploadingCustomerData
                                  ? 'Uploading...'
                                  : 'Upload Excel / CSV',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Card 5: Geo Hierarchy Data
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: Colors.deepOrange.shade200),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: Colors.deepOrange.shade50,
                            child: Icon(
                              Icons.public_outlined,
                              color: Colors.deepOrange.shade700,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '5. Geo Hierarchy Data (Official Locations)',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Upload a 4-column Excel (.xlsx) or CSV file (Province, City, Barangay, ZIP Code). Standardizes City & Barangay names across Analytics and parses manual/unlisted customer addresses accurately.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Refresh Geo Hierarchy',
                            onPressed:
                                (_isLoadingGeoData || _isUploadingGeoData)
                                    ? null
                                    : _loadGeoHierarchy,
                            icon: const Icon(Icons.refresh),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (_isLoadingGeoData)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: LinearProgressIndicator(),
                        )
                      else if (_geoDataError != null)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: Text(
                            _geoDataError!,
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
                            _StatChip(
                              icon: Icons.location_city_outlined,
                              label: 'Cities',
                              value:
                                  '${_geoHierarchyData?.distinctCityCount ?? 0}',
                              color: Colors.deepOrange.shade700,
                            ),
                            _StatChip(
                              icon: Icons.pin_drop_outlined,
                              label: 'Barangays',
                              value: '${_geoHierarchyData?.entryCount ?? 0}',
                              color: Colors.amber.shade900,
                            ),
                            _StatChip(
                              icon: Icons.tag_outlined,
                              label: 'Version',
                              value: (_geoHierarchyData?.version ?? 0) > 0
                                  ? 'v${_geoHierarchyData!.version}'
                                  : 'Not uploaded',
                              color: Colors.teal.shade700,
                            ),
                            if (_geoHierarchyData != null &&
                                _geoHierarchyData!.isNotEmpty)
                              _StatChip(
                                icon: Icons.schedule_outlined,
                                label: 'Updated',
                                value: _dateTimeFormat.format(
                                  _geoHierarchyData!.updatedAt.toLocal(),
                                ),
                                color: Colors.blueGrey.shade700,
                              ),
                          ],
                        ),
                      if (_geoHierarchyData != null &&
                          _geoHierarchyData!.isNotEmpty &&
                          (_geoHierarchyData!.sourceFileName != null ||
                              _geoHierarchyData!.updatedByName != null)) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Source: ${_geoHierarchyData!.sourceFileName ?? '-'}'
                          '${_geoHierarchyData!.updatedByName != null ? '  •  Uploaded by ${_geoHierarchyData!.updatedByName}' : ''}'
                          '${_geoHierarchyData!.chunkCount > 1 ? '  •  ${_geoHierarchyData!.chunkCount} buckets' : ''}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.end,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _isUploadingGeoData
                                ? null
                                : _handleDownloadGeoTemplate,
                            icon: const Icon(Icons.download_outlined, size: 18),
                            label: const Text('Download Template (.xlsx)'),
                          ),
                          if (_geoHierarchyData != null &&
                              _geoHierarchyData!.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: _isUploadingGeoData
                                  ? null
                                  : _handleViewGeoHierarchy,
                              icon: const Icon(Icons.search, size: 18),
                              label: Text(
                                'View Locations (${_geoHierarchyData!.entryCount})',
                              ),
                            ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.deepOrange.shade700,
                              foregroundColor: Colors.white,
                            ),
                            onPressed:
                                (_isUploadingGeoData || _isLoadingGeoData)
                                    ? null
                                    : _handleUploadGeoHierarchy,
                            icon: _isUploadingGeoData
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.upload_file_outlined),
                            label: Text(
                              _isUploadingGeoData
                                  ? 'Uploading...'
                                  : 'Upload Excel / CSV',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Card 6: Transaction Validation (DMS Reconciliation)
              const TransactionValidationCard(),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
      ),
    );
  }
}

class _ItemMasterdataPreviewDialog extends StatefulWidget {
  final String fileName;
  final ItemMasterParseResult parseResult;
  final int existingCount;

  const _ItemMasterdataPreviewDialog({
    required this.fileName,
    required this.parseResult,
    required this.existingCount,
  });

  @override
  State<_ItemMasterdataPreviewDialog> createState() =>
      _ItemMasterdataPreviewDialogState();
}

class _ItemMasterdataPreviewDialogState
    extends State<_ItemMasterdataPreviewDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final result = widget.parseResult;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? result.items
        : result.items
            .where(
              (e) =>
                  e.code.toLowerCase().contains(q) ||
                  e.description.toLowerCase().contains(q),
            )
            .toList();
    final previewItems = filtered.take(50).toList();

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.preview_outlined, color: Colors.indigo),
          SizedBox(width: 8),
          Expanded(child: Text('Preview Item Masterdata Upload')),
        ],
      ),
      content: SizedBox(
        width: 580,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'File: ${widget.fileName}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  label: Text('${result.items.length} valid item(s)'),
                  backgroundColor: Colors.indigo.shade50,
                  visualDensity: VisualDensity.compact,
                ),
                if (result.headerSkipped)
                  const Chip(
                    label: Text('Header row skipped'),
                    visualDensity: VisualDensity.compact,
                  ),
                if (result.duplicateCodesReplaced > 0)
                  Chip(
                    label: Text(
                      '${result.duplicateCodesReplaced} duplicate code(s) merged',
                    ),
                    backgroundColor: Colors.amber.shade50,
                    visualDensity: VisualDensity.compact,
                  ),
                if (result.skippedRows > 0)
                  Chip(
                    label: Text('${result.skippedRows} incomplete row(s) skipped'),
                    backgroundColor: Colors.orange.shade50,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            if (widget.existingCount > 0) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: Text(
                  'This will replace your company\'s existing ${widget.existingCount} Item Masterdata record(s) with these ${result.items.length} item(s).',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.amber.shade900,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              decoration: const InputDecoration(
                hintText: 'Filter preview by item code or description...',
                prefixIcon: Icon(Icons.search, size: 18),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: previewItems.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, idx) {
                    final item = previewItems[idx];
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: SizedBox(
                        width: 90,
                        child: Text(
                          item.code,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      title: Text(
                        item.description,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      subtitle: item.hasAnyPrice
                          ? Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: _MasterPriceRow(item: item),
                            )
                          : null,
                    );
                  },
                ),
              ),
            ),
            if (filtered.length > previewItems.length)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Showing first ${previewItems.length} of ${filtered.length} matching item(s).',
                  style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.indigo.shade700,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.cloud_upload_outlined, size: 18),
          label: Text('Replace & Save (${result.items.length})'),
        ),
      ],
    );
  }
}

class _ItemMasterdataViewerDialog extends StatefulWidget {
  final ItemMasterdata masterdata;

  const _ItemMasterdataViewerDialog({required this.masterdata});

  @override
  State<_ItemMasterdataViewerDialog> createState() =>
      _ItemMasterdataViewerDialogState();
}

class _ItemMasterdataViewerDialogState
    extends State<_ItemMasterdataViewerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.masterdata.items
        : widget.masterdata.items
            .where(
              (e) =>
                  e.code.toLowerCase().contains(q) ||
                  e.description.toLowerCase().contains(q),
            )
            .toList();

    return AlertDialog(
      title: Text(
        'Item Masterdata v${widget.masterdata.version} (${widget.masterdata.itemCount})',
      ),
      content: SizedBox(
        width: 580,
        height: 440,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                hintText: 'Search by item code or description...',
                prefixIcon: Icon(Icons.search, size: 18),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        'No items match "$_query".',
                        style: TextStyle(color: Colors.grey.shade600),
                      ),
                    )
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, idx) {
                        final item = filtered[idx];
                        return ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          leading: SizedBox(
                            width: 94,
                            child: Text(
                              item.code,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          title: Text(
                            item.description,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          subtitle: item.hasAnyPrice
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: _MasterPriceRow(item: item),
                                )
                              : null,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _MasterPriceRow extends StatelessWidget {
  final ItemMasterEntry item;
  static final NumberFormat _fmt = NumberFormat('#,##0.00', 'en_US');

  const _MasterPriceRow({required this.item});

  @override
  Widget build(BuildContext context) {
    final chips = <Widget>[
      if (item.csPrice != null && item.csPrice! > 0)
        _priceTag('CS', _fmt.format(item.csPrice!), Colors.indigo),
      if (item.scPrice != null && item.scPrice! > 0)
        _priceTag('SC', _fmt.format(item.scPrice!), Colors.teal),
      if (item.pcPrice != null && item.pcPrice! > 0)
        _priceTag('PC', _fmt.format(item.pcPrice!), Colors.deepPurple),
    ];
    return Wrap(spacing: 6, runSpacing: 4, children: chips);
  }

  Widget _priceTag(String uom, String value, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.shade50,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.shade200),
      ),
      child: Text(
        '$uom: ₱$value',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color.shade900,
        ),
      ),
    );
  }
}

class _CustomerMasterdataPreviewDialog extends StatefulWidget {
  final String fileName;
  final CustomerMasterParseResult parseResult;
  final int existingCount;

  const _CustomerMasterdataPreviewDialog({
    required this.fileName,
    required this.parseResult,
    required this.existingCount,
  });

  @override
  State<_CustomerMasterdataPreviewDialog> createState() =>
      _CustomerMasterdataPreviewDialogState();
}

class _CustomerMasterdataPreviewDialogState
    extends State<_CustomerMasterdataPreviewDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final result = widget.parseResult;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? result.entries
        : result.entries
            .where(
              (e) =>
                  e.customerCode.toLowerCase().contains(q) ||
                  e.customerName.toLowerCase().contains(q) ||
                  e.barangay.toLowerCase().contains(q) ||
                  e.city.toLowerCase().contains(q) ||
                  e.province.toLowerCase().contains(q),
            )
            .toList();
    final previewItems = filtered.take(50).toList();

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.preview_outlined, color: Colors.teal.shade700),
          const SizedBox(width: 8),
          const Expanded(child: Text('Preview Customer Reference Upload')),
        ],
      ),
      content: SizedBox(
        width: 680,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'File: ${widget.fileName}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _StatChip(
                  icon: Icons.people_outline,
                  label: 'Valid Customers',
                  value: '${result.entries.length}',
                  color: Colors.teal.shade700,
                ),
                if (result.duplicateCodesReplaced > 0)
                  _StatChip(
                    icon: Icons.find_replace,
                    label: 'Duplicates Replaced',
                    value: '${result.duplicateCodesReplaced}',
                    color: Colors.orange.shade800,
                  ),
                if (result.skippedRows > 0)
                  _StatChip(
                    icon: Icons.skip_next_outlined,
                    label: 'Skipped Rows',
                    value: '${result.skippedRows}',
                    color: Colors.red.shade700,
                  ),
              ],
            ),
            if (widget.existingCount > 0) ...[
              const SizedBox(height: 8),
              Text(
                'Uploading will replace the existing ${widget.existingCount} customer record(s) for your company.',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.orange.shade900,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                hintText: 'Filter preview by code, name, barangay, or city...',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Text(
              'Showing ${previewItems.length} of ${filtered.length} matching customer(s)',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 290,
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.separated(
                  itemCount: previewItems.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final c = previewItems[idx];
                    final locParts = [
                      if (c.barangay.isNotEmpty) c.barangay,
                      if (c.city.isNotEmpty) c.city,
                      if (c.province.isNotEmpty) c.province,
                    ];
                    return ListTile(
                      dense: true,
                      title: Text(
                        c.customerName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                        ),
                      ),
                      subtitle: Text(
                        '${c.customerCode.isNotEmpty ? '${c.customerCode}  •  ' : ''}${locParts.isNotEmpty ? locParts.join(', ') : c.address}${c.tin.isNotEmpty ? '  •  TIN: ${c.tin}' : ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.teal.shade700,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.cloud_upload_outlined, size: 18),
          label: Text('Save ${result.entries.length} Customer(s)'),
        ),
      ],
    );
  }
}

class _CustomerMasterdataViewerDialog extends StatefulWidget {
  final CustomerMasterdata masterdata;

  const _CustomerMasterdataViewerDialog({required this.masterdata});

  @override
  State<_CustomerMasterdataViewerDialog> createState() =>
      _CustomerMasterdataViewerDialogState();
}

class _CustomerMasterdataViewerDialogState
    extends State<_CustomerMasterdataViewerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.masterdata.entries
        : widget.masterdata.entries
            .where(
              (e) =>
                  e.customerCode.toLowerCase().contains(q) ||
                  e.customerName.toLowerCase().contains(q) ||
                  e.barangay.toLowerCase().contains(q) ||
                  e.city.toLowerCase().contains(q) ||
                  e.province.toLowerCase().contains(q) ||
                  e.tin.toLowerCase().contains(q),
            )
            .toList();

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.storefront_outlined, color: Colors.teal.shade700),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Customer Reference (v${widget.masterdata.version} • ${widget.masterdata.customerCount})',
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 720,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                hintText: 'Search by code, name, barangay, city, province, or TIN...',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Text(
              '${filtered.length} matching customer(s)',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.separated(
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final c = filtered[idx];
                    final locParts = [
                      if (c.barangay.isNotEmpty) c.barangay,
                      if (c.city.isNotEmpty) c.city,
                      if (c.province.isNotEmpty) c.province,
                    ];
                    return ListTile(
                      dense: true,
                      title: Row(
                        children: [
                          if (c.customerCode.isNotEmpty)
                            Container(
                              margin: const EdgeInsets.only(right: 8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.teal.shade50,
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(color: Colors.teal.shade200),
                              ),
                              child: Text(
                                c.customerCode,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.teal.shade900,
                                ),
                              ),
                            ),
                          Expanded(
                            child: Text(
                              c.customerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                          if (c.tin.isNotEmpty)
                            Text(
                              'TIN: ${c.tin}',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade700,
                              ),
                            ),
                        ],
                      ),
                      subtitle: Text(
                        '${locParts.isNotEmpty ? locParts.join(', ') : 'No Barangay/City'}${c.address.isNotEmpty ? '  —  ${c.address}' : ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _GeoHierarchyPreviewDialog extends StatefulWidget {
  final String fileName;
  final GeoHierarchyParseResult parseResult;
  final int existingCount;

  const _GeoHierarchyPreviewDialog({
    required this.fileName,
    required this.parseResult,
    required this.existingCount,
  });

  @override
  State<_GeoHierarchyPreviewDialog> createState() =>
      _GeoHierarchyPreviewDialogState();
}

class _GeoHierarchyPreviewDialogState
    extends State<_GeoHierarchyPreviewDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final result = widget.parseResult;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? result.entries
        : result.entries
            .where(
              (e) =>
                  e.province.toLowerCase().contains(q) ||
                  e.city.toLowerCase().contains(q) ||
                  e.barangay.toLowerCase().contains(q) ||
                  e.zipCode.toLowerCase().contains(q),
            )
            .toList();
    final previewItems = filtered.take(50).toList();

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.preview_outlined, color: Colors.deepOrange.shade700),
          const SizedBox(width: 8),
          const Expanded(child: Text('Preview Geo Hierarchy Upload')),
        ],
      ),
      content: SizedBox(
        width: 640,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'File: ${widget.fileName}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _StatChip(
                  icon: Icons.pin_drop_outlined,
                  label: 'Valid Locations',
                  value: '${result.entries.length}',
                  color: Colors.deepOrange.shade700,
                ),
                if (result.duplicatesReplaced > 0)
                  _StatChip(
                    icon: Icons.find_replace,
                    label: 'Duplicates Replaced',
                    value: '${result.duplicatesReplaced}',
                    color: Colors.orange.shade800,
                  ),
                if (result.skippedRows > 0)
                  _StatChip(
                    icon: Icons.skip_next_outlined,
                    label: 'Skipped Rows',
                    value: '${result.skippedRows}',
                    color: Colors.red.shade700,
                  ),
              ],
            ),
            if (widget.existingCount > 0) ...[
              const SizedBox(height: 8),
              Text(
                'Uploading will replace the existing ${widget.existingCount} Geo Hierarchy record(s) for your company.',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.orange.shade900,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                hintText: 'Filter preview by province, city, barangay, or ZIP...',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Text(
              'Showing ${previewItems.length} of ${filtered.length} matching location(s)',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 280,
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.separated(
                  itemCount: previewItems.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final g = previewItems[idx];
                    return ListTile(
                      dense: true,
                      title: Text(
                        '${g.barangay} — ${g.city}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                        ),
                      ),
                      subtitle: Text(
                        '${g.province.isNotEmpty ? g.province : 'No Province'}${g.zipCode.isNotEmpty ? '  •  ZIP ${g.zipCode}' : ''}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.deepOrange.shade700,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.cloud_upload_outlined, size: 18),
          label: Text('Save ${result.entries.length} Location(s)'),
        ),
      ],
    );
  }
}

class _GeoHierarchyViewerDialog extends StatefulWidget {
  final GeoHierarchyData geoData;

  const _GeoHierarchyViewerDialog({required this.geoData});

  @override
  State<_GeoHierarchyViewerDialog> createState() =>
      _GeoHierarchyViewerDialogState();
}

class _GeoHierarchyViewerDialogState extends State<_GeoHierarchyViewerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.geoData.entries
        : widget.geoData.entries
            .where(
              (e) =>
                  e.province.toLowerCase().contains(q) ||
                  e.city.toLowerCase().contains(q) ||
                  e.barangay.toLowerCase().contains(q) ||
                  e.zipCode.toLowerCase().contains(q),
            )
            .toList();

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.public_outlined, color: Colors.deepOrange.shade700),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Geo Hierarchy (v${widget.geoData.version} • ${widget.geoData.entryCount} barangays)',
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 680,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                hintText: 'Search by province, city, barangay, or ZIP code...',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Text(
              '${filtered.length} matching location(s) across ${widget.geoData.distinctCityCount} city/cities',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.separated(
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final g = filtered[idx];
                    return ListTile(
                      dense: true,
                      title: Text(
                        g.barangay,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                        ),
                      ),
                      subtitle: Text(
                        '${g.city}${g.province.isNotEmpty ? ', ${g.province}' : ''}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: g.zipCode.isNotEmpty
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.deepOrange.shade50,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: Colors.deepOrange.shade200,
                                ),
                              ),
                              child: Text(
                                g.zipCode,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.deepOrange.shade900,
                                ),
                              ),
                            )
                          : null,
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _StatChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _StatChip({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade800,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

