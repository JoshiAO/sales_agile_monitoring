import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:compact_sales_monitoring/constants/app_constants.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/customer_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/geo_hierarchy_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/customer_masterdata_service.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/geo_hierarchy_service.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_export_service.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_pdf_service.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_service.dart';
import 'package:compact_sales_monitoring/services/web_downloader.dart';
import 'package:compact_sales_monitoring/widgets/analytics_hierarchy_explorer_dialog.dart';
import 'package:compact_sales_monitoring/widgets/analytics_scope_selector_dialog.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

enum _MapHighlightMode { sales, prodCalls }
enum _ExportFormat { png, pdf, excel }
enum _AnalyticsPeriodMode { daily, weekly }

class _WeekCacheEntry {
  final Set<String> loadedSalesmanIds = <String>{};
  final List<SalesRoute> routes = <SalesRoute>[];
  final List<AgileTarget> targets = <AgileTarget>[];
}

/// Full-width Weekly BI Analytics Dashboard embedded inside `WebTransactionsPage`
/// when the header toggle is switched to **Analytics**.
class TransactionsAnalyticsView extends StatefulWidget {
  final AppUser currentUser;
  final List<AppUser> coveredSalesmen;
  final String? initialSalesmanId;
  final DateTime initialDate;
  final int refreshNonce;
  final ValueChanged<String?>? onSelectedSalesmanChanged;

  const TransactionsAnalyticsView({
    super.key,
    required this.currentUser,
    required this.coveredSalesmen,
    this.initialSalesmanId,
    required this.initialDate,
    this.refreshNonce = 0,
    this.onSelectedSalesmanChanged,
  });

  @override
  State<TransactionsAnalyticsView> createState() =>
      _TransactionsAnalyticsViewState();
}

class _TransactionsAnalyticsViewState extends State<TransactionsAnalyticsView> {
  static const String _allSalesmenSentinel = '__ALL_SALESMEN__';
  static const String _allTeamsSentinel = '__ALL_TEAMS__';

  static final DateFormat _dateKeyFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _monthFmt = DateFormat('MMM yyyy');
  static final DateFormat _dayHeaderFmt = DateFormat('EEE');
  static final DateFormat _dayNumFmt = DateFormat('MMM d');
  static final DateFormat _timeFmt = DateFormat('h:mm a');
  static final DateFormat _generatedFmt = DateFormat('MMM d, yyyy h:mm a');
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00');
  static final NumberFormat _compactMoneyFmt = NumberFormat('#,##0');

  final FirestoreService _firestore = FirestoreService();
  final CustomerMasterdataService _customerMasterdataService =
      CustomerMasterdataService();
  final GeoHierarchyService _geoHierarchyService = GeoHierarchyService();
  final MapController _mapController = MapController();
  final GlobalKey _dashboardCaptureKey = GlobalKey();
  final GlobalKey _mapCaptureKey = GlobalKey();

  // In-memory per-week cache to avoid redundant Firestore reads on salesman/team switching
  final Map<String, _WeekCacheEntry> _weekCache = {};
  CompanySiRegistry? _bookletRegistry;
  bool _registryLoaded = false;

  // Company-level reference caches (1 read each per session)
  CustomerMasterdata? _customerMasterdata;
  GeoHierarchyData? _geoHierarchy;
  bool _referencesLoaded = false;

  // Supervisors map (full AppUser so we have supervisor profilePic avatars)
  Map<String, AppUser> _supervisorsById = const {};
  bool _supervisorsLoaded = false;

  _AnalyticsPeriodMode _periodMode = _AnalyticsPeriodMode.daily;
  late DateTime _selectedDate;
  late DateTime _selectedMonth;
  late int _selectedWeek;
  late String _selectedSalesmanKey; // salesman uid OR _allSalesmenSentinel
  String _selectedTeamSupervisorId = _allTeamsSentinel;
  AnalyticsSalesmanFilter _salesmanFilter = AnalyticsSalesmanFilter.all;
  AnalyticsSalesmanSort _salesmanSort = AnalyticsSalesmanSort.salesDesc;

  _MapHighlightMode _mapMode = _MapHighlightMode.sales;
  AnalyticsBarangayHotspot? _selectedHotspot;
  AnalyticsTransactionPin? _selectedPin;

  bool _isLoading = false;
  bool _isExporting = false;
  bool _isCapturingPng = false;
  String? _error;
  TransactionsAnalyticsSnapshot? _snapshot;

  bool get _canFilterByTeam =>
      widget.currentUser.role == UserRole.superuser ||
      widget.currentUser.role == UserRole.admin ||
      widget.currentUser.role == UserRole.manager;

  String get _effectiveCompanyId {
    final c = widget.currentUser.companyId?.trim() ?? '';
    if (c.isNotEmpty) return c;
    for (final s in widget.coveredSalesmen) {
      final sc = s.companyId?.trim() ?? '';
      if (sc.isNotEmpty) return sc;
    }
    return '';
  }

  String _userLabel(AppUser u) {
    final n = u.name?.trim();
    return (n != null && n.isNotEmpty) ? n : u.email;
  }

  List<AppUser> get _sortedSalesmen {
    final list = List<AppUser>.from(widget.coveredSalesmen)
      ..sort(
        (a, b) =>
            _userLabel(a).toLowerCase().compareTo(_userLabel(b).toLowerCase()),
      );
    return list;
  }

  List<AppUser> get _baseTeamScopeSalesmen {
    if (_selectedSalesmanKey != _allSalesmenSentinel) {
      return _sortedSalesmen
          .where((s) => s.uid == _selectedSalesmanKey)
          .toList();
    }
    if (_canFilterByTeam && _selectedTeamSupervisorId != _allTeamsSentinel) {
      return _sortedSalesmen
          .where((s) => (s.supervisorId ?? '').trim() == _selectedTeamSupervisorId)
          .toList();
    }
    return _sortedSalesmen;
  }

  /// Resolves the avatar user to show beside the active scope title:
  /// - Single salesman -> that salesman's avatar
  /// - Team (Supervisor) -> that supervisor's avatar (or logged-in supervisor's own avatar)
  /// - All Salesmen -> null (no avatar)
  AppUser? get _activeHeaderAvatarUser {
    if (_selectedSalesmanKey != _allSalesmenSentinel) {
      return _sortedSalesmen
          .where((s) => s.uid == _selectedSalesmanKey)
          .firstOrNull;
    }
    if (_canFilterByTeam && _selectedTeamSupervisorId != _allTeamsSentinel) {
      return _supervisorsById[_selectedTeamSupervisorId];
    }
    if (widget.currentUser.role == UserRole.supervisor) {
      return widget.currentUser;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _selectedDate = DateTime(
      widget.initialDate.year,
      widget.initialDate.month,
      widget.initialDate.day,
    );
    _selectedMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
    _selectedWeek = TransactionsAnalyticsService.weekIndexForDate(
      _selectedDate,
      _selectedMonth,
    );
    final initId = widget.initialSalesmanId;
    if (initId != null &&
        widget.coveredSalesmen.any((s) => s.uid == initId)) {
      _selectedSalesmanKey = initId;
    } else if (widget.coveredSalesmen.isNotEmpty) {
      _selectedSalesmanKey = _allSalesmenSentinel;
    } else {
      _selectedSalesmanKey = _allSalesmenSentinel;
    }
    _loadCurrentScope();
  }

  List<DateTime> get _activePeriodDays {
    if (_periodMode == _AnalyticsPeriodMode.daily) {
      return [_selectedDate];
    }
    return TransactionsAnalyticsService.daysInSelectedWeek(
      _selectedMonth,
      _selectedWeek,
    );
  }

  String get _activePeriodLabel {
    if (_periodMode == _AnalyticsPeriodMode.daily) {
      return TransactionsAnalyticsService.formatSingleDayLabel(_selectedDate);
    }
    return TransactionsAnalyticsService.formatWeekLabel(
      _selectedMonth,
      _selectedWeek,
    );
  }

  bool get _isSelectedDateToday {
    final now = DateTime.now();
    return _selectedDate.year == now.year &&
        _selectedDate.month == now.month &&
        _selectedDate.day == now.day;
  }

  void _selectSingleDate(DateTime date) {
    final normalized = DateTime(date.year, date.month, date.day);
    final month = DateTime(normalized.year, normalized.month, 1);
    final week = TransactionsAnalyticsService.weekIndexForDate(
      normalized,
      month,
    );
    setState(() {
      _periodMode = _AnalyticsPeriodMode.daily;
      _selectedDate = normalized;
      _selectedMonth = month;
      _selectedWeek = week;
    });
    _loadCurrentScope();
  }

  void _setPeriodMode(_AnalyticsPeriodMode mode) {
    if (_periodMode == mode) return;
    setState(() {
      _periodMode = mode;
      if (mode == _AnalyticsPeriodMode.weekly) {
        _selectedMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
        _selectedWeek = TransactionsAnalyticsService.weekIndexForDate(
          _selectedDate,
          _selectedMonth,
        );
      }
    });
    _loadCurrentScope();
  }

  Future<void> _pickSingleDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(now.year - 5, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
    );
    if (picked != null && mounted) {
      _selectSingleDate(picked);
    }
  }

  @override
  void didUpdateWidget(covariant TransactionsAnalyticsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshNonce != widget.refreshNonce) {
      _weekCache.clear();
      _registryLoaded = false;
      _loadCurrentScope(forceRefresh: true);
    }
  }

  Future<void> _ensureSupervisorsLoaded() async {
    if (!_canFilterByTeam || _supervisorsLoaded) return;
    _supervisorsLoaded = true;
    try {
      final rawSups = _effectiveCompanyId.isNotEmpty
          ? await _firestore.getUsersByRoleAndCompany(
              UserRole.supervisor,
              _effectiveCompanyId,
            )
          : await _firestore.getUsersByRole(UserRole.supervisor);
      final sups = BranchScopeHelper.filterUsersForViewer(
        rawSups,
        viewer: widget.currentUser,
        activeOnly: true,
      );
      if (!mounted) return;
      _supervisorsById = {
        for (final u in sups) u.uid: u,
      };
    } catch (_) {
      // Non-blocking fallback
    }
  }

  Future<void> _ensureRegistryLoaded({bool forceRefresh = false}) async {
    if (_registryLoaded && !forceRefresh) return;
    _registryLoaded = true;
    if (_effectiveCompanyId.isEmpty) return;
    try {
      _bookletRegistry =
          await _firestore.getCompanySiRegistry(_effectiveCompanyId);
    } catch (_) {
      _bookletRegistry = null;
    }
  }

  Future<void> _ensureReferencesLoaded({bool forceRefresh = false}) async {
    if (_referencesLoaded && !forceRefresh) return;
    _referencesLoaded = true;
    final cid = _effectiveCompanyId;
    if (cid.isEmpty) return;
    await Future.wait([
      () async {
        try {
          _customerMasterdata =
              await _customerMasterdataService.getRemoteMasterdata(cid);
        } catch (_) {
          _customerMasterdata = null;
        }
      }(),
      () async {
        try {
          _geoHierarchy = await _geoHierarchyService.getRemoteGeoHierarchy(cid);
        } catch (_) {
          _geoHierarchy = null;
        }
      }(),
    ]);
  }

  /// Resolves an existing cache entry covering [periodDays], reusing an already
  /// loaded 7-day week cache when switching into Daily mode for a day within
  /// that week (0 extra Firestore reads).
  _WeekCacheEntry? _findCoveringCache(List<DateTime> periodDays) {
    final startStr = _dateKeyFmt.format(periodDays.first);
    final endStr = _dateKeyFmt.format(periodDays.last);
    final exactKey = '${startStr}_$endStr';
    final exact = _weekCache[exactKey];
    if (exact != null) return exact;

    if (periodDays.length == 1) {
      final d = periodDays.first;
      final m = DateTime(d.year, d.month, 1);
      final w = TransactionsAnalyticsService.weekIndexForDate(d, m);
      final wDays = TransactionsAnalyticsService.daysInSelectedWeek(m, w);
      final wKey =
          '${_dateKeyFmt.format(wDays.first)}_${_dateKeyFmt.format(wDays.last)}';
      return _weekCache[wKey];
    }
    return null;
  }

  Future<void> _loadCurrentScope({bool forceRefresh = false}) async {
    final periodDays = _activePeriodDays;
    final startStr = _dateKeyFmt.format(periodDays.first);
    final endStr = _dateKeyFmt.format(periodDays.last);
    final cacheKey = '${startStr}_$endStr';

    setState(() {
      _isLoading = true;
      _error = null;
      _selectedHotspot = null;
      _selectedPin = null;
    });

    try {
      await Future.wait([
        _ensureRegistryLoaded(forceRefresh: forceRefresh),
        _ensureReferencesLoaded(forceRefresh: forceRefresh),
        _ensureSupervisorsLoaded(),
      ]);

      final cache = forceRefresh
          ? (_weekCache[cacheKey] = _WeekCacheEntry())
          : (_findCoveringCache(periodDays) ??
                _weekCache.putIfAbsent(cacheKey, () => _WeekCacheEntry()));

      // Preload all covered salesmen for this period ONCE into _weekCache so
      // opening the Salesman & Team Selector Modal and slicing/sorting costs 0 extra reads.
      final missingIds = _sortedSalesmen
          .map((s) => s.uid)
          .where((id) => !cache.loadedSalesmanIds.contains(id))
          .toList();

      if (missingIds.isNotEmpty) {
        final routesFuture = _firestore.getRoutesBySalesmenAndDateRange(
          salesmanIds: missingIds,
          startDate: startStr,
          endDate: endStr,
        );
        final targetsFuture = _firestore
            .getAgileTargetsForSalesmenRange(
              salesmanIds: missingIds,
              startDate: startStr,
              endDate: endStr,
            )
            .catchError((_) => const <AgileTarget>[]);

        final fetched = await Future.wait<Object>([
          routesFuture,
          targetsFuture,
        ]);
        final fetchedRoutes = fetched[0] as List<SalesRoute>;
        final fetchedTargets = fetched[1] as List<AgileTarget>;

        cache.routes.addAll(fetchedRoutes);
        cache.targets.addAll(fetchedTargets);
        cache.loadedSalesmanIds.addAll(missingIds);
      }

      if (!mounted) return;
      _recomputeSnapshot(cache: cache, weekDays: periodDays);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to load analytics: $e';
        _isLoading = false;
      });
    }
  }

  List<AnalyticsSalesmanQuickStat> _buildQuickStatsForWeek(
    _WeekCacheEntry cache,
    List<DateTime> weekDays,
  ) {
    final full = TransactionsAnalyticsService.compute(
      salesmen: _sortedSalesmen,
      weekDays: weekDays,
      routes: cache.routes,
      targets: cache.targets,
      scopeTitle: '',
      scopeSubtitle: '',
    );
    return full.salesmanRows
        .map(
          (row) => AnalyticsSalesmanQuickStat(
            salesman: row.salesman,
            weeklySales: row.totalActualStt,
            weeklyTargetStt: row.totalTargetStt,
            weeklyProdCalls: row.totalActualProdCalls,
            invoiceCount: row.totalInvoices,
          ),
        )
        .toList();
  }

  void _recomputeSnapshot({
    required _WeekCacheEntry cache,
    required List<DateTime> weekDays,
  }) {
    final baseSalesmen = _baseTeamScopeSalesmen;
    final weekLabel = _activePeriodLabel;

    List<AppUser> effectiveSalesmen = baseSalesmen;
    bool preserveOrder = false;

    if (_selectedSalesmanKey == _allSalesmenSentinel) {
      final quickByUid = {
        for (final st in _buildQuickStatsForWeek(cache, weekDays))
          st.salesman.uid: st,
      };
      final scopedStats = baseSalesmen
          .map(
            (s) =>
                quickByUid[s.uid] ??
                AnalyticsSalesmanQuickStat(
                  salesman: s,
                  weeklySales: 0,
                  weeklyTargetStt: 0,
                  weeklyProdCalls: 0,
                  invoiceCount: 0,
                ),
          )
          .where((st) => st.matchesFilter(_salesmanFilter))
          .toList()
        ..sort((a, b) => AnalyticsSalesmanQuickStat.compare(a, b, _salesmanSort));
      effectiveSalesmen = scopedStats.map((st) => st.salesman).toList();
      preserveOrder = true;
    }

    String title;
    String subtitle;
    final filterTag = (_selectedSalesmanKey == _allSalesmenSentinel &&
            _salesmanFilter != AnalyticsSalesmanFilter.all)
        ? '  •  ${analyticsFilterLabel(_salesmanFilter)}'
        : '';

    if (_selectedSalesmanKey != _allSalesmenSentinel &&
        effectiveSalesmen.length == 1) {
      final s = effectiveSalesmen.first;
      title = _userLabel(s);
      subtitle = '${s.email}  •  $weekLabel';
    } else if (_canFilterByTeam &&
        _selectedTeamSupervisorId != _allTeamsSentinel) {
      final sup = _supervisorsById[_selectedTeamSupervisorId];
      final teamName = sup != null ? _userLabel(sup) : 'Selected Team';
      title = '$teamName Team';
      subtitle =
          '${effectiveSalesmen.length} salesman(s)$filterTag  •  $weekLabel';
    } else if (widget.currentUser.role == UserRole.supervisor) {
      title = '${_userLabel(widget.currentUser)} Team';
      subtitle =
          '${effectiveSalesmen.length} salesman(s)$filterTag  •  $weekLabel';
    } else {
      title = 'All Salesmen (${effectiveSalesmen.length})';
      subtitle = 'All Covered Teams$filterTag  •  $weekLabel';
    }

    final snapshot = TransactionsAnalyticsService.compute(
      salesmen: effectiveSalesmen,
      weekDays: weekDays,
      routes: cache.routes,
      targets: cache.targets,
      bookletRegistry: _bookletRegistry,
      customerMasterdata: _customerMasterdata,
      geoHierarchy: _geoHierarchy,
      preserveSalesmenOrder: preserveOrder,
      scopeTitle: title,
      scopeSubtitle: subtitle,
    );

    setState(() {
      _snapshot = snapshot;
      _isLoading = false;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fitMapToPins(snapshot);
    });
  }

  Future<void> _openScopeSelectorModal() async {
    final periodDays = _activePeriodDays;
    final cache = _findCoveringCache(periodDays);
    if (cache == null) return;

    final periodLabel = _activePeriodLabel;
    final quickStats = _buildQuickStatsForWeek(cache, periodDays);

    final picked = await showAnalyticsScopeSelectorDialog(
      context,
      weekLabel: periodLabel,
      salesmanStats: quickStats,
      supervisorsById: _supervisorsById,
      canFilterByTeam: _canFilterByTeam,
      initialSalesmanId: _selectedSalesmanKey == _allSalesmenSentinel
          ? null
          : _selectedSalesmanKey,
      initialTeamSupervisorId: _selectedTeamSupervisorId == _allTeamsSentinel
          ? null
          : _selectedTeamSupervisorId,
      initialFilter: _salesmanFilter,
      initialSort: _salesmanSort,
    );
    if (picked == null || !mounted) return;

    setState(() {
      _selectedSalesmanKey = picked.selectedSalesmanId ?? _allSalesmenSentinel;
      _selectedTeamSupervisorId =
          picked.selectedTeamSupervisorId ?? _allTeamsSentinel;
      _salesmanFilter = picked.filter;
      _salesmanSort = picked.sort;
    });
    widget.onSelectedSalesmanChanged?.call(picked.selectedSalesmanId);
    _recomputeSnapshot(cache: cache, weekDays: periodDays);
  }

  void _fitMapToPins(TransactionsAnalyticsSnapshot snap) {
    if (snap.geoPins.isEmpty) return;
    double minLat = snap.geoPins.first.lat;
    double maxLat = snap.geoPins.first.lat;
    double minLon = snap.geoPins.first.lon;
    double maxLon = snap.geoPins.first.lon;
    for (final p in snap.geoPins) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLon) minLon = p.lon;
      if (p.lon > maxLon) maxLon = p.lon;
    }
    try {
      if ((maxLat - minLat).abs() < 0.0005 &&
          (maxLon - minLon).abs() < 0.0005) {
        _mapController.move(LatLng(minLat, minLon), 14.2);
      } else {
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: LatLngBounds(
              LatLng(minLat, minLon),
              LatLng(maxLat, maxLon),
            ),
            padding: const EdgeInsets.all(42),
            maxZoom: 15.0,
          ),
        );
      }
    } catch (_) {
      // Map not mounted yet on initial frame
    }
  }

  String _sanitizeSegment(String input) {
    final cleaned = input
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned.isEmpty ? 'analytics' : cleaned;
  }

  Future<Uint8List?> _captureBoundaryPng(
    GlobalKey key, {
    double preferredPixelRatio = 2.0,
    double maxCanvasDim = 10000.0,
  }) async {
    final boundary =
        key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;

    final size = boundary.size;
    var ratio = preferredPixelRatio;
    final maxSide = math.max(size.width, size.height);
    if (maxSide > 0 && maxSide * ratio > maxCanvasDim) {
      ratio = (maxCanvasDim / maxSide).clamp(0.75, preferredPixelRatio);
    }

    final ui.Image image = await boundary.toImage(pixelRatio: ratio);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  Future<void> _handleExportSelection(_ExportFormat format) async {
    switch (format) {
      case _ExportFormat.png:
        await _handleExportPng();
        break;
      case _ExportFormat.pdf:
        await _handleExportPdf();
        break;
      case _ExportFormat.excel:
        _handleExportExcel();
        break;
    }
  }

  Future<void> _handleExportPng() async {
    final snap = _snapshot;
    if (snap == null || _isExporting) return;

    setState(() {
      _isExporting = true;
      _isCapturingPng = true;
      _selectedHotspot = null;
      _selectedPin = null;
    });

    try {
      // Wait for branded header & footer banner to paint cleanly before capture
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;

      final pngBytes = await _captureBoundaryPng(
        _dashboardCaptureKey,
        preferredPixelRatio: 2.0,
      );
      if (pngBytes == null || pngBytes.isEmpty) {
        throw StateError('Unable to capture analytics dashboard image.');
      }

      final periodLabel = _activePeriodLabel;
      final fileName =
          '${_sanitizeSegment(snap.scopeTitle)}_${_sanitizeSegment(periodLabel)}_analytics.png';
      if (kIsWeb) {
        downloadFile(fileName, pngBytes);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported PNG image: $fileName')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to export PNG image: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isCapturingPng = false;
          _isExporting = false;
        });
      }
    }
  }

  Future<void> _handleExportPdf() async {
    final snap = _snapshot;
    if (snap == null || _isExporting) return;

    setState(() {
      _isExporting = true;
      _selectedHotspot = null;
      _selectedPin = null;
    });

    try {
      await WidgetsBinding.instance.endOfFrame;

      Uint8List? mapPngBytes;
      try {
        mapPngBytes = await _captureBoundaryPng(
          _mapCaptureKey,
          preferredPixelRatio: 2.0,
        );
      } catch (_) {
        // Fallback gracefully to Top Barangays summary in PDF if map capture fails
        mapPngBytes = null;
      }

      final periodLabel = _activePeriodLabel;
      final fileName =
          await TransactionsAnalyticsPdfService.downloadAnalyticsPdf(
        snapshot: snap,
        weekLabel: periodLabel,
        companyTag: _effectiveCompanyId.isNotEmpty ? _effectiveCompanyId : null,
        mapImageBytes: mapPngBytes,
        mapBySales: _mapMode == _MapHighlightMode.sales,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported PDF report: $fileName')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to export PDF report: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  void _handleExportExcel() {
    final snap = _snapshot;
    if (snap == null) return;
    try {
      final periodLabel = _activePeriodLabel;
      final fileName = TransactionsAnalyticsExportService.downloadAnalyticsExcel(
        snapshot: snap,
        weekLabel: periodLabel,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Exported BI Analytics: $fileName')),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to export analytics: $e')),
      );
    }
  }

  void _openHierarchyExplorer({
    AnalyticsExplorerTab initialTab = AnalyticsExplorerTab.cities,
    String? initialCity,
    String? initialBarangayKey,
  }) {
    final snap = _snapshot;
    if (snap == null) return;
    final periodLabel = _activePeriodLabel;
    showAnalyticsHierarchyExplorerDialog(
      context,
      snapshot: snap,
      weekLabel: periodLabel,
      initialTab: initialTab,
      initialCity: initialCity,
      initialBarangayKey: initialBarangayKey,
    );
  }

  @override
  Widget build(BuildContext context) {
    final months = TransactionsAnalyticsService.monthOptions(_selectedMonth);
    final totalWeeks = TransactionsAnalyticsService.weeksInMonth(_selectedMonth);
    final snap = _snapshot;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top BI Control Bar (Salesman + Team selector on left; Month + Week + Export Excel on right)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Left: Active Scope Avatar + Title + Salesman/Team Modal Selector Button
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_activeHeaderAvatarUser != null) ...[
                        UserAvatar(
                          profilePicUrl: _activeHeaderAvatarUser!.profilePic,
                          displayName: _userLabel(_activeHeaderAvatarUser!),
                          radius: 21,
                        ),
                        const SizedBox(width: 11),
                      ],
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            snap?.scopeTitle ?? 'Transactions Analytics',
                            style: const TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            snap?.scopeSubtitle ?? _activePeriodLabel,
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      side: BorderSide(color: Colors.teal.shade300),
                      foregroundColor: Colors.teal.shade900,
                      backgroundColor: Colors.teal.shade50.withValues(
                        alpha: 0.45,
                      ),
                    ),
                    onPressed: _isLoading ? null : _openScopeSelectorModal,
                    icon: const Icon(Icons.tune_rounded, size: 17),
                    label: Text(
                      _canFilterByTeam
                          ? 'Select Salesman / Team'
                          : 'Select Salesman',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (_selectedSalesmanKey == _allSalesmenSentinel &&
                      _salesmanFilter != AnalyticsSalesmanFilter.all)
                    InputChip(
                      label: Text(
                        analyticsFilterLabel(_salesmanFilter),
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      backgroundColor: Colors.indigo.shade50,
                      deleteIcon: const Icon(Icons.close, size: 15),
                      visualDensity: VisualDensity.compact,
                      onDeleted: () {
                        setState(
                          () => _salesmanFilter = AnalyticsSalesmanFilter.all,
                        );
                        final periodDays = _activePeriodDays;
                        final cache = _findCoveringCache(periodDays);
                        if (cache != null) {
                          _recomputeSnapshot(
                            cache: cache,
                            weekDays: periodDays,
                          );
                        }
                      },
                    ),
                ],
              ),

              // Right: [Daily | Weekly] mode toggle + Date or Month/Week + Export
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _PeriodModePill(
                          label: 'Daily',
                          icon: Icons.today_rounded,
                          selected: _periodMode == _AnalyticsPeriodMode.daily,
                          onTap: () =>
                              _setPeriodMode(_AnalyticsPeriodMode.daily),
                        ),
                        const SizedBox(width: 2),
                        _PeriodModePill(
                          label: 'Weekly',
                          icon: Icons.date_range_rounded,
                          selected: _periodMode == _AnalyticsPeriodMode.weekly,
                          onTap: () =>
                              _setPeriodMode(_AnalyticsPeriodMode.weekly),
                        ),
                      ],
                    ),
                  ),
                  if (_periodMode == _AnalyticsPeriodMode.daily) ...[
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.grey.shade400),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Previous day',
                            visualDensity: VisualDensity.compact,
                            onPressed: _isLoading
                                ? null
                                : () => _selectSingleDate(
                                      _selectedDate.subtract(
                                        const Duration(days: 1),
                                      ),
                                    ),
                            icon: const Icon(
                              Icons.chevron_left_rounded,
                              size: 19,
                            ),
                          ),
                          InkWell(
                            onTap: _isLoading ? null : _pickSingleDate,
                            borderRadius: BorderRadius.circular(6),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.calendar_today_rounded,
                                    size: 14.5,
                                    color: Colors.teal.shade700,
                                  ),
                                  const SizedBox(width: 7),
                                  Text(
                                    TransactionsAnalyticsService
                                        .formatSingleDayLabel(_selectedDate),
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF0F172A),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Next day',
                            visualDensity: VisualDensity.compact,
                            onPressed: _isLoading
                                ? null
                                : () => _selectSingleDate(
                                      _selectedDate.add(
                                        const Duration(days: 1),
                                      ),
                                    ),
                            icon: const Icon(
                              Icons.chevron_right_rounded,
                              size: 19,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!_isSelectedDateToday)
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          foregroundColor: Colors.teal.shade800,
                          backgroundColor: Colors.teal.shade50,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: _isLoading
                            ? null
                            : () => _selectSingleDate(DateTime.now()),
                        icon: const Icon(Icons.my_location_rounded, size: 14),
                        label: const Text(
                          'Today',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ] else ...[
                    SizedBox(
                      width: 138,
                      child: DropdownButtonFormField<DateTime>(
                        initialValue: _selectedMonth,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Month',
                          border: OutlineInputBorder(),
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 9,
                          ),
                        ),
                        items: months
                            .map(
                              (m) => DropdownMenuItem<DateTime>(
                                value: m,
                                child: Text(_monthFmt.format(m)),
                              ),
                            )
                            .toList(),
                        onChanged: (m) {
                          if (m == null) return;
                          setState(() {
                            _selectedMonth = m;
                            _selectedWeek = 1;
                          });
                          _loadCurrentScope();
                        },
                      ),
                    ),
                    SizedBox(
                      width: 225,
                      child: DropdownButtonFormField<int>(
                        initialValue: _selectedWeek.clamp(1, totalWeeks),
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Week',
                          border: OutlineInputBorder(),
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 9,
                          ),
                        ),
                        items: List.generate(
                          totalWeeks,
                          (i) => DropdownMenuItem<int>(
                            value: i + 1,
                            child: Text(
                              TransactionsAnalyticsService.formatWeekLabel(
                                _selectedMonth,
                                i + 1,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        onChanged: (w) {
                          if (w == null || w == _selectedWeek) return;
                          setState(() => _selectedWeek = w);
                          _loadCurrentScope();
                        },
                      ),
                    ),
                  ],
                  PopupMenuButton<_ExportFormat>(
                    enabled: snap != null && !_isLoading && !_isExporting,
                    tooltip: 'Export Analytics (PNG, PDF, Excel)',
                    onSelected: _handleExportSelection,
                    itemBuilder: (context) => [
                      PopupMenuItem<_ExportFormat>(
                        value: _ExportFormat.png,
                        child: Row(
                          children: [
                            Icon(
                              Icons.image_outlined,
                              size: 18,
                              color: Colors.teal.shade700,
                            ),
                            const SizedBox(width: 10),
                            const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Export Image (PNG)',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  'GC-ready visual snapshot',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      PopupMenuItem<_ExportFormat>(
                        value: _ExportFormat.pdf,
                        child: Row(
                          children: [
                            Icon(
                              Icons.picture_as_pdf_outlined,
                              size: 18,
                              color: Colors.red.shade700,
                            ),
                            const SizedBox(width: 10),
                            const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Export PDF',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  'Landscape A4 printable report',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const PopupMenuDivider(),
                      PopupMenuItem<_ExportFormat>(
                        value: _ExportFormat.excel,
                        child: Row(
                          children: [
                            Icon(
                              Icons.table_view_outlined,
                              size: 18,
                              color: Colors.green.shade700,
                            ),
                            const SizedBox(width: 10),
                            const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Export Excel (.xlsx)',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  '3-sheet BI workbook',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                    child: IgnorePointer(
                      child: FilledButton.tonalIcon(
                        onPressed: (snap == null || _isLoading || _isExporting)
                            ? null
                            : () {},
                        icon: _isExporting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.download_rounded, size: 18),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_isExporting ? 'Exporting...' : 'Export'),
                            if (!_isExporting) ...[
                              const SizedBox(width: 2),
                              const Icon(Icons.arrow_drop_down, size: 18),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Main Scrollable BI Body
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _error!,
                            style: const TextStyle(color: Colors.red),
                          ),
                          const SizedBox(height: 10),
                          FilledButton(
                            onPressed: () =>
                                _loadCurrentScope(forceRefresh: true),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    )
                  : snap == null
                      ? const Center(child: Text('No analytics data available.'))
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: RepaintBoundary(
                            key: _dashboardCaptureKey,
                            child: Container(
                              color: _isCapturingPng
                                  ? const Color(0xFFF8FAFC)
                                  : Colors.transparent,
                              padding: _isCapturingPng
                                  ? const EdgeInsets.all(16)
                                  : EdgeInsets.zero,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (_isCapturingPng) ...[
                                    _buildExportBrandedHeader(snap),
                                    const SizedBox(height: 14),
                                  ],
                                  _buildTopThreeColumnBand(snap),
                                  const SizedBox(height: 18),
                                  if (snap.isSingleDay)
                                    _buildDailySalesmanTable(snap)
                                  else ...[
                                    _buildFirstLastCallGrid(snap),
                                    const SizedBox(height: 16),
                                    _buildSttWeeklyGrid(snap),
                                    const SizedBox(height: 16),
                                    _buildProdCallsWeeklyGrid(snap),
                                  ],
                                  if (_isCapturingPng) ...[
                                    const SizedBox(height: 14),
                                    _buildExportBrandedFooter(snap),
                                  ] else
                                    const SizedBox(height: 12),
                                ],
                              ),
                            ),
                          ),
                        ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // GC-Ready Branded Header & Footer (shown only during PNG image capture)
  // ---------------------------------------------------------------------------
  Widget _buildExportBrandedHeader(TransactionsAnalyticsSnapshot snap) {
    final periodLabel = _activePeriodLabel;
    final companyTag = _effectiveCompanyId;
    final scopeMeta = snap.salesmenCount > 1
        ? '${snap.salesmenCount} salesmen covered'
        : 'Individual Salesman Performance Report';
    final reportTitlePrefix = snap.isSingleDay
        ? 'Daily Transactions BI Analytics'
        : 'Weekly Transactions BI Analytics';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [Colors.teal.shade800, Colors.teal.shade600],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (_activeHeaderAvatarUser != null) ...[
            UserAvatar(
              profilePicUrl: _activeHeaderAvatarUser!.profilePic,
              displayName: _userLabel(_activeHeaderAvatarUser!),
              radius: 26,
            ),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      'SALES AGILE MONITORING',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                        color: Color(0xFFCCFBF1),
                      ),
                    ),
                    if (companyTag.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          companyTag,
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  snap.scopeTitle,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$reportTitlePrefix  •  $scopeMeta',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFFE6FFFA),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  snap.isSingleDay ? 'REPORTING DATE' : 'REPORTING PERIOD',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: Colors.grey.shade600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  periodLabel,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.teal.shade900,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExportBrandedFooter(TransactionsAnalyticsSnapshot snap) {
    final generated = _generatedFmt.format(DateTime.now());
    return Container(
      padding: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Colors.grey.shade300)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            'Sales Agile Monitoring  •  Generated $generated',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade600,
            ),
          ),
          Text(
            snap.isSingleDay
                ? 'Daily Snapshot • Single-Day Analysis'
                : 'Working days capped at ${TransactionsAnalyticsService.maxWorkingDaysPerWeek} / week',
            style: TextStyle(
              fontSize: 10.5,
              color: Colors.grey.shade500,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Top 3-Column BI Band (Left 2x3 KPIs | Center Map Analysis | Right 2x3 Highs)
  // ---------------------------------------------------------------------------
  Widget _buildTopThreeColumnBand(TransactionsAnalyticsSnapshot snap) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 1080;
        final leftGrid = _buildLeftKpiGrid(snap);
        final mapPanel = _buildMapAnalysisPanel(snap, height: isWide ? 360 : 320);
        final rightGrid = _buildRightHighlightGrid(snap);

        if (isWide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 30, child: leftGrid),
              const SizedBox(width: 14),
              Expanded(flex: 40, child: mapPanel),
              const SizedBox(width: 14),
              Expanded(flex: 30, child: rightGrid),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            leftGrid,
            const SizedBox(height: 12),
            mapPanel,
            const SizedBox(height: 12),
            rightGrid,
          ],
        );
      },
    );
  }

  Widget _buildLeftKpiGrid(TransactionsAnalyticsSnapshot snap) {
    const maxDays = TransactionsAnalyticsService.maxWorkingDaysPerWeek;
    final activeDaysNote = snap.effectiveWorkingDays > 0
        ? '${snap.effectiveWorkingDays} working day(s) (max $maxDays)'
        : 'No selling days';
    final siPageSub = snap.voidedSiPages > 0
        ? '${snap.assignedSiPages} used + ${snap.voidedSiPages} voided'
        : '${snap.totalInvoices} invoice(s)';

    final bool isDaily = snap.isSingleDay;
    final activeSmCount = snap.activeSalesmenWithActivity > 0
        ? snap.activeSalesmenWithActivity
        : snap.salesmenCount;

    final String secondSalesTitle;
    final String secondSalesValue;
    final String secondSalesSub;
    if (isDaily) {
      if (snap.grandTargetStt > 0 && snap.grandSttPct != null) {
        secondSalesTitle = 'Daily Sales vs Target';
        secondSalesValue = '${snap.grandSttPct!.toStringAsFixed(1)}%';
        secondSalesSub = 'Target ₱${_moneyFmt.format(snap.grandTargetStt)}';
      } else {
        secondSalesTitle = 'Avg. Sales / Salesman';
        secondSalesValue = '₱${_moneyFmt.format(snap.averageSalesPerSalesman)}';
        secondSalesSub =
            'Across $activeSmCount active salesm${activeSmCount == 1 ? 'an' : 'en'}';
      }
    } else {
      secondSalesTitle = 'Average Daily Sales';
      secondSalesValue = '₱${_moneyFmt.format(snap.averageDailySales)}';
      secondSalesSub = activeDaysNote;
    }

    final String secondCallsTitle;
    final String secondCallsValue;
    final String secondCallsSub;
    if (isDaily) {
      if (snap.grandTargetProdCalls > 0 && snap.grandProdCallsPct != null) {
        secondCallsTitle = 'Daily Calls vs Target';
        secondCallsValue = '${snap.grandProdCallsPct!.toStringAsFixed(1)}%';
        secondCallsSub = 'Target ${snap.grandTargetProdCalls} calls';
      } else {
        secondCallsTitle = 'Avg. Calls / Salesman';
        secondCallsValue = snap.averageCallsPerSalesman.toStringAsFixed(1);
        secondCallsSub =
            'Across $activeSmCount active salesm${activeSmCount == 1 ? 'an' : 'en'}';
      }
    } else {
      secondCallsTitle = 'Average Daily Customers';
      secondCallsValue = snap.averageDailyCustomers.toStringAsFixed(1);
      secondCallsSub = activeDaysNote;
    }

    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _BiKpiCard(
                title: isDaily ? 'Daily Sales' : 'Total Weekly Sales',
                value: '₱${_moneyFmt.format(snap.totalWeeklySales)}',
                subtitle: '${snap.totalInvoices} invoice(s)',
                icon: Icons.payments_outlined,
                accent: Colors.teal.shade700,
                highlight: true,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _BiKpiCard(
                title: secondSalesTitle,
                value: secondSalesValue,
                subtitle: secondSalesSub,
                icon: isDaily && snap.grandTargetStt > 0
                    ? Icons.track_changes_rounded
                    : Icons.show_chart_rounded,
                accent: Colors.teal.shade800,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _BiKpiCard(
                title: isDaily ? 'Daily Prod. Calls' : 'Total Weekly Customers',
                value: '${snap.totalWeeklyCustomers}',
                subtitle: isDaily ? 'Daily Prod. Calls' : 'Weekly Prod. Calls',
                icon: Icons.storefront_outlined,
                accent: Colors.indigo.shade700,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _BiKpiCard(
                title: secondCallsTitle,
                value: secondCallsValue,
                subtitle: secondCallsSub,
                icon: isDaily && snap.grandTargetProdCalls > 0
                    ? Icons.flag_outlined
                    : Icons.groups_outlined,
                accent: Colors.indigo.shade800,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _BiKpiCard(
                title: 'Total SI Booklet Used',
                value: '${snap.totalSiBookletsUsed}',
                subtitle: 'Distinct booklets',
                icon: Icons.menu_book_outlined,
                accent: Colors.deepPurple.shade700,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _BiKpiCard(
                title: 'Total Numbers of SI Page Used',
                value: '${snap.totalSiPagesUsed}',
                subtitle: siPageSub,
                icon: Icons.receipt_long_outlined,
                accent: Colors.red.shade700,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildRightHighlightGrid(TransactionsAnalyticsSnapshot snap) {
    final topCity = snap.highestCity;
    final topBrgy = snap.highestBarangay;
    final topCust = snap.highestCustomer;

    void openCityRankings() => _openHierarchyExplorer(
          initialTab: AnalyticsExplorerTab.cities,
          initialCity: topCity?.city,
        );

    void openBrgyRankings() => _openHierarchyExplorer(
          initialTab: AnalyticsExplorerTab.barangays,
          initialBarangayKey: topBrgy?.barangayKey,
        );

    void openCustomerRankings() => _openHierarchyExplorer(
          initialTab: AnalyticsExplorerTab.customers,
        );

    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _BiKpiCard(
                title: 'HIGHEST CITY',
                value: topCity?.city ?? '—',
                subtitle: topCity != null
                    ? '${topCity.productiveCalls} prod. call(s)'
                    : 'No data',
                icon: Icons.location_city_outlined,
                accent: Colors.blue.shade800,
                compactValue: true,
                onTap: openCityRankings,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _BiKpiCard(
                title: 'HIGHEST CITY SALE',
                value: topCity != null
                    ? '₱${_moneyFmt.format(topCity.totalSales)}'
                    : '₱0.00',
                subtitle: 'Tap to rank cities',
                icon: Icons.trending_up_rounded,
                accent: Colors.blue.shade700,
                onTap: openCityRankings,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _BiKpiCard(
                title: 'HIGHEST BARANGAY',
                value: topBrgy?.barangay ?? '—',
                subtitle: topBrgy != null
                    ? '${topBrgy.city}  •  ${topBrgy.productiveCalls} calls'
                    : 'No data',
                icon: Icons.place_outlined,
                accent: Colors.deepOrange.shade700,
                compactValue: true,
                onTap: openBrgyRankings,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _BiKpiCard(
                title: 'HIGHEST BRGY SALE',
                value: topBrgy != null
                    ? '₱${_moneyFmt.format(topBrgy.totalSales)}'
                    : '₱0.00',
                subtitle: 'Tap to rank barangays',
                icon: Icons.local_fire_department_outlined,
                accent: Colors.deepOrange.shade800,
                onTap: openBrgyRankings,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _BiKpiCard(
                title: 'HIGHEST CUSTOMER',
                value: topCust?.customerName ?? '—',
                subtitle: topCust != null
                    ? '${topCust.invoiceCount} invoice(s) • ${topCust.barangay}'
                    : 'No data',
                icon: Icons.emoji_events_outlined,
                accent: Colors.amber.shade900,
                compactValue: true,
                onTap: openCustomerRankings,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _BiKpiCard(
                title: 'HIGHEST CUSTOMER SALE',
                value: topCust != null
                    ? '₱${_moneyFmt.format(topCust.totalSales)}'
                    : '₱0.00',
                subtitle: 'Tap to rank customers',
                icon: Icons.star_outline_rounded,
                accent: Colors.amber.shade800,
                onTap: openCustomerRankings,
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Center Interactive Map Analysis (Geo Pins + Barangay Hotspots)
  // ---------------------------------------------------------------------------
  Widget _buildMapAnalysisPanel(
    TransactionsAnalyticsSnapshot snap, {
    required double height,
  }) {
    final hotspotsWithGeo =
        snap.barangayHotspots.where((h) => h.hasCentroid).toList();
    final maxSales = hotspotsWithGeo.isEmpty
        ? 1.0
        : hotspotsWithGeo.map((h) => h.totalSales).reduce(math.max);
    final maxProd = hotspotsWithGeo.isEmpty
        ? 1
        : hotspotsWithGeo.map((h) => h.productiveCalls).reduce(math.max);

    final sortedTop3 = List<AnalyticsBarangayHotspot>.from(hotspotsWithGeo)
      ..sort((a, b) => _mapMode == _MapHighlightMode.sales
          ? a.salesRank.compareTo(b.salesRank)
          : a.prodCallsRank.compareTo(b.prodCallsRank));

    // Default map center: Cabanatuan City, Nueva Ecija
    final initialCenter = snap.geoPins.isNotEmpty
        ? LatLng(snap.geoPins.first.lat, snap.geoPins.first.lon)
        : const LatLng(15.4865, 120.9679);

    return Container(
      height: height,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          RepaintBoundary(
            key: _mapCaptureKey,
            child: FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: initialCenter,
              initialZoom: 11.5,
              onTap: (_, _) {
                if (_selectedHotspot != null || _selectedPin != null) {
                  setState(() {
                    _selectedHotspot = null;
                    _selectedPin = null;
                  });
                }
              },
            ),
            children: [
              TileLayer(
                urlTemplate: AppConstants.osmTileUrl,
                userAgentPackageName: AppConstants.osmUserAgentPackage,
              ),
              // Glowing proportional Barangay Hotspot Circles
              if (hotspotsWithGeo.isNotEmpty)
                CircleLayer(
                  circles: [
                    for (final h in hotspotsWithGeo) ...[
                      () {
                        final ratio = _mapMode == _MapHighlightMode.sales
                            ? (maxSales > 0 ? h.totalSales / maxSales : 0.0)
                            : (maxProd > 0 ? h.productiveCalls / maxProd : 0.0);
                        final rank = _mapMode == _MapHighlightMode.sales
                            ? h.salesRank
                            : h.prodCallsRank;
                        final baseColor = rank == 1
                            ? Colors.deepOrange.shade600
                            : (rank <= 3
                                ? Colors.amber.shade700
                                : Colors.teal.shade600);
                        final radiusPx = 18.0 + (ratio.clamp(0.0, 1.0) * 32.0);
                        return CircleMarker(
                          point: LatLng(h.centroidLat!, h.centroidLon!),
                          radius: radiusPx,
                          useRadiusInMeter: false,
                          color: baseColor.withValues(alpha: 0.22 + ratio * 0.22),
                          borderColor: baseColor.withValues(alpha: 0.85),
                          borderStrokeWidth: rank == 1 ? 2.4 : 1.5,
                        );
                      }(),
                    ],
                  ],
                ),
              // Individual Transaction Geo-Pins
              if (snap.geoPins.isNotEmpty)
                MarkerLayer(
                  markers: [
                    for (final pin in snap.geoPins)
                      Marker(
                        point: LatLng(pin.lat, pin.lon),
                        width: 18,
                        height: 18,
                        child: GestureDetector(
                          onTap: () {
                            setState(() {
                              _selectedPin = pin;
                              _selectedHotspot = null;
                            });
                          },
                          child: Tooltip(
                            message:
                                '${pin.transaction.customerName} • ₱${_moneyFmt.format(pin.transaction.totalAmount)}',
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.teal.shade700,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.25),
                                    blurRadius: 3,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              // Barangay Rank Badges (clickable to inspect Barangay breakdown)
              if (hotspotsWithGeo.isNotEmpty)
                MarkerLayer(
                  markers: [
                    for (final h in hotspotsWithGeo.take(12))
                      () {
                        final rank = _mapMode == _MapHighlightMode.sales
                            ? h.salesRank
                            : h.prodCallsRank;
                        final badgeColor = rank == 1
                            ? Colors.deepOrange.shade700
                            : (rank <= 3
                                ? Colors.amber.shade900
                                : Colors.teal.shade800);
                        return Marker(
                          point: LatLng(h.centroidLat!, h.centroidLon!),
                          width: 34,
                          height: 22,
                          child: GestureDetector(
                            onTap: () {
                              setState(() {
                                _selectedHotspot = h;
                                _selectedPin = null;
                              });
                            },
                            child: Container(
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: badgeColor,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: Colors.white, width: 1.5),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.25),
                                    blurRadius: 4,
                                  ),
                                ],
                              ),
                              child: Text(
                                '#$rank',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        );
                      }(),
                  ],
                ),
            ],
          ),
          ),

          // Top Floating Overlay Bar
          Positioned(
            top: 10,
            left: 10,
            right: 10,
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.map_outlined,
                        size: 16,
                        color: Colors.teal.shade800,
                      ),
                      const SizedBox(width: 6),
                      const Text(
                        'MAP ANALYSIS',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${snap.geoPins.length} pin(s)',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey.shade700,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _MapModePill(
                        label: 'By Sales',
                        selected: _mapMode == _MapHighlightMode.sales,
                        onTap: () =>
                            setState(() => _mapMode = _MapHighlightMode.sales),
                      ),
                      _MapModePill(
                        label: 'By Prod. Calls',
                        selected: _mapMode == _MapHighlightMode.prodCalls,
                        onTap: () => setState(
                          () => _mapMode = _MapHighlightMode.prodCalls,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Material(
                  color: Colors.white.withValues(alpha: 0.94),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(color: Colors.grey.shade300),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _fitMapToPins(snap),
                    child: const Padding(
                      padding: EdgeInsets.all(6),
                      child: Tooltip(
                        message: 'Fit All Pins',
                        child: Icon(Icons.my_location_rounded, size: 16),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Empty geo-pins overlay notice
          if (snap.geoPins.isEmpty)
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Text(
                  snap.totalInvoices == 0
                      ? 'No transactions recorded in this week.'
                      : 'Transactions in this week have no GPS coordinates (manual/imported).',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade800,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),

          // Interactive Popup Card for Selected Barangay Hotspot or Transaction Pin
          if (_selectedHotspot != null)
            Positioned(
              left: 10,
              right: 10,
              bottom: 44,
              child: _buildHotspotPopup(_selectedHotspot!),
            )
          else if (_selectedPin != null)
            Positioned(
              left: 10,
              right: 10,
              bottom: 44,
              child: _buildPinPopup(_selectedPin!),
            ),

          // Bottom Floating Top-3 Barangay Legend Strip
          if (sortedTop3.isNotEmpty)
            Positioned(
              left: 10,
              right: 10,
              bottom: 8,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final h in sortedTop3.take(3)) ...[
                      GestureDetector(
                        onTap: () {
                          setState(() {
                            _selectedHotspot = h;
                            _selectedPin = null;
                          });
                          if (h.hasCentroid) {
                            _mapController.move(
                              LatLng(h.centroidLat!, h.centroidLon!),
                              14.0,
                            );
                          }
                        },
                        child: Container(
                          margin: const EdgeInsets.only(right: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.95),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: (_mapMode == _MapHighlightMode.sales
                                          ? h.salesRank
                                          : h.prodCallsRank) ==
                                      1
                                  ? Colors.deepOrange.shade400
                                  : Colors.teal.shade300,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '#${_mapMode == _MapHighlightMode.sales ? h.salesRank : h.prodCallsRank} ${h.barangay}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _mapMode == _MapHighlightMode.sales
                                    ? '₱${_compactMoneyFmt.format(h.totalSales)}'
                                    : '${h.productiveCalls} calls',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.teal.shade800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHotspotPopup(AnalyticsBarangayHotspot h) {
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(10),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  Icons.local_fire_department_rounded,
                  size: 16,
                  color: Colors.deepOrange.shade700,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${h.barangay} (${h.city})',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  'Sales #${h.salesRank} • Calls #${h.prodCallsRank}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.deepOrange.shade800,
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () => setState(() => _selectedHotspot = null),
                  child: const Icon(Icons.close, size: 16),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Sales: ₱${_moneyFmt.format(h.totalSales)}  •  Prod. Calls: ${h.productiveCalls}  •  Invoices: ${h.invoiceCount}',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Colors.teal.shade800,
              ),
            ),
            if (h.topCustomers.isNotEmpty) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Top: ${h.topCustomers.take(3).map((c) => '${c.customerName} (₱${_compactMoneyFmt.format(c.totalSales)})').join(' · ')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                    ),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => _openHierarchyExplorer(
                      initialTab: AnalyticsExplorerTab.barangays,
                      initialCity: h.city,
                      initialBarangayKey: h.barangayKey,
                    ),
                    child: Text(
                      'View all ${h.customers.length} →',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPinPopup(AnalyticsTransactionPin pin) {
    final tx = pin.transaction;
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(10),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            Icon(Icons.storefront_rounded, size: 18, color: Colors.teal.shade700),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    tx.customerName,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    '${tx.routeDate} • ${tx.invoiceCode} • ${pin.barangay}, ${pin.city}',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '₱${_moneyFmt.format(tx.totalAmount)}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: Colors.teal.shade800,
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: () => setState(() => _selectedPin = null),
              child: const Icon(Icons.close, size: 16),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Daily Mode: Unified Single-Day Salesman Performance Table
  // ---------------------------------------------------------------------------
  Widget _buildDailySalesmanTable(TransactionsAnalyticsSnapshot snap) {
    final dayLabel = _activePeriodLabel;
    final totalInvoices = snap.totalInvoices;
    final grandProdPct = snap.grandProdCallsPct;
    final grandSttPct = snap.grandSttPct;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.teal.shade700.withValues(alpha: 0.08),
              border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.fact_check_outlined,
                  size: 17,
                  color: Colors.teal.shade700,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Daily Salesman Performance  •  $dayLabel',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.teal.shade800,
                    ),
                  ),
                ),
                Text(
                  '${snap.salesmanRows.length} salesm${snap.salesmanRows.length == 1 ? 'an' : 'en'}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.grey.shade600,
                  ),
                ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              const minTableWidth = 780.0;
              final tableWidth = math.max(constraints.maxWidth, minTableWidth);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: tableWidth,
                  child: Table(
                    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                    border: TableBorder(
                      horizontalInside: BorderSide(color: Colors.grey.shade200),
                      verticalInside: BorderSide(color: Colors.grey.shade200),
                    ),
                    columnWidths: const {
                      0: FlexColumnWidth(2.0), // Salesman
                      1: FlexColumnWidth(1.5), // First / Last Call
                      2: FlexColumnWidth(1.5), // Prod. Calls (Actual / Target)
                      3: FlexColumnWidth(1.8), // STT (Actual / Target)
                      4: FlexColumnWidth(0.9), // Invoices
                    },
                    children: [
                      TableRow(
                        decoration: BoxDecoration(color: Colors.grey.shade50),
                        children: const [
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            child: Text(
                              'Salesman',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 9,
                            ),
                            child: Text(
                              'First Call / Last Call',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 9,
                            ),
                            child: Text(
                              'Prod. Calls (Actual / Target)',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 9,
                            ),
                            child: Text(
                              'STT (Actual / Target)',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 9,
                            ),
                            child: Text(
                              'Invoices',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      for (final row in snap.salesmanRows)
                        TableRow(
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              child: Text(
                                row.salesmanLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            row.days.isNotEmpty
                                ? _buildCallStatusCell(row.days.first)
                                : const SizedBox.shrink(),
                            _buildProdSummaryCell(
                              actual: row.totalActualProdCalls,
                              target: row.totalTargetProdCalls,
                              pct: row.weeklyProdCallsPct,
                            ),
                            _buildSttSummaryCell(
                              actual: row.totalActualStt,
                              target: row.totalTargetStt,
                              pct: row.weeklySttPct,
                            ),
                            Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 8,
                              ),
                              child: Text(
                                '${row.totalInvoices}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                  color: row.totalInvoices > 0
                                      ? const Color(0xFF0F172A)
                                      : Colors.grey.shade500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      if (snap.salesmanRows.length > 1)
                        TableRow(
                          decoration: BoxDecoration(
                            color: Colors.teal.shade50.withValues(alpha: 0.45),
                          ),
                          children: [
                            const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Text(
                                'TOTAL',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                            ),
                            Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 8,
                              ),
                              child: Text(
                                '${snap.salesmanRows.where((r) => r.days.isNotEmpty && r.days.first.hasFirstCall && r.days.first.hasLastCall).length} / ${snap.salesmanRows.length} Completed',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.teal.shade900,
                                ),
                              ),
                            ),
                            _buildProdSummaryCell(
                              actual: snap.grandActualProdCalls,
                              target: snap.grandTargetProdCalls,
                              pct: grandProdPct,
                              bold: true,
                            ),
                            _buildSttSummaryCell(
                              actual: snap.grandActualStt,
                              target: snap.grandTargetStt,
                              pct: grandSttPct,
                              bold: true,
                            ),
                            Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 8,
                              ),
                              child: Text(
                                '$totalInvoices',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.teal.shade900,
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Bottom 3 Weekly Grids (First/Last Call, STT, Productive Calls)
  // ---------------------------------------------------------------------------
  Widget _buildFirstLastCallGrid(TransactionsAnalyticsSnapshot snap) {
    return _BiWeeklyGridCard(
      title: 'First Call and Last Call',
      icon: Icons.access_time_filled_rounded,
      accent: Colors.teal.shade700,
      weekDays: snap.weekDays,
      summaryHeader: 'Completed',
      dayHeaderFmt: _dayHeaderFmt,
      dayNumFmt: _dayNumFmt,
      onDayHeaderTap: _selectSingleDate,
      rows: [
        for (final row in snap.salesmanRows)
          _BiWeeklyGridRowData(
            label: row.salesmanLabel,
            dayCells: [
              for (final cell in row.days) _buildCallStatusCell(cell),
            ],
            summaryCell: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              color: row.completedCallDays >=
                      TransactionsAnalyticsService.maxWorkingDaysPerWeek
                  ? const Color(0xFFE6F4EA)
                  : null,
              child: Text(
                '${row.completedCallDays} / ${TransactionsAnalyticsService.maxWorkingDaysPerWeek}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: row.completedCallDays >=
                          TransactionsAnalyticsService.maxWorkingDaysPerWeek
                      ? const Color(0xFF137333)
                      : Colors.teal.shade800,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCallStatusCell(AnalyticsDayCell cell) {
    Color bg;
    Color fg;
    String line1;
    String line2;

    if (cell.isFuture) {
      bg = Colors.grey.shade100;
      fg = Colors.grey.shade500;
      line1 = '—';
      line2 = '';
    } else if (cell.hasFirstCall && cell.hasLastCall) {
      bg = const Color(0xFFE6F4EA);
      fg = const Color(0xFF137333);
      line1 = cell.firstCallTime != null
          ? 'FC ${_timeFmt.format(cell.firstCallTime!.toLocal())}'
          : 'FC ✓';
      line2 = cell.lastCallTime != null
          ? 'LC ${_timeFmt.format(cell.lastCallTime!.toLocal())}'
          : 'LC ✓';
    } else if (cell.hasFirstCall) {
      bg = const Color(0xFFFEF7E0);
      fg = const Color(0xFFB06000);
      line1 = cell.firstCallTime != null
          ? 'FC ${_timeFmt.format(cell.firstCallTime!.toLocal())}'
          : 'FC ✓';
      line2 = 'LC Pending';
    } else {
      bg = const Color(0xFFFCE8E6);
      fg = const Color(0xFFC5221F);
      line1 = 'No Calls';
      line2 = cell.invoiceCount > 0 ? '${cell.invoiceCount} inv' : '';
    }

    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            line1,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
          if (line2.isNotEmpty)
            Text(
              line2,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: fg.withValues(alpha: 0.9),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSttWeeklyGrid(TransactionsAnalyticsSnapshot snap) {
    final rows = <_BiWeeklyGridRowData>[
      for (final row in snap.salesmanRows)
        _BiWeeklyGridRowData(
          label: row.salesmanLabel,
          dayCells: [
            for (final cell in row.days) _buildSttDayCell(cell),
          ],
          summaryCell: _buildSttSummaryCell(
            actual: row.totalActualStt,
            target: row.totalTargetStt,
            pct: row.weeklySttPct,
          ),
        ),
    ];

    if (snap.salesmanRows.length > 1) {
      final grandPct = snap.grandTargetStt > 0
          ? (snap.grandActualStt / snap.grandTargetStt) * 100.0
          : null;
      rows.add(
        _BiWeeklyGridRowData(
          label: 'TOTAL',
          isTotalRow: true,
          dayCells: [
            for (final cell in snap.dailyTotals) _buildSttDayCell(cell, bold: true),
          ],
          summaryCell: _buildSttSummaryCell(
            actual: snap.grandActualStt,
            target: snap.grandTargetStt,
            pct: grandPct,
            bold: true,
          ),
        ),
      );
    }

    return _BiWeeklyGridCard(
      title: 'STT (Actual vs Target)',
      icon: Icons.monetization_on_outlined,
      accent: Colors.indigo.shade700,
      weekDays: snap.weekDays,
      summaryHeader: 'Weekly Total',
      dayHeaderFmt: _dayHeaderFmt,
      dayNumFmt: _dayNumFmt,
      onDayHeaderTap: _selectSingleDate,
      rows: rows,
    );
  }

  Widget _buildSttDayCell(AnalyticsDayCell cell, {bool bold = false}) {
    if (cell.isFuture) {
      return Container(
        color: Colors.grey.shade100,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        alignment: Alignment.center,
        child: Text('—', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
      );
    }
    final pct = cell.sttAchievementPct;
    final bg = _achievementBg(pct, hasActivity: cell.actualStt > 0);
    final fg = _achievementFg(pct, hasActivity: cell.actualStt > 0);

    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            cell.actualStt > 0 ? '₱${_compactMoneyFmt.format(cell.actualStt)}' : '₱0',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w700,
              color: fg,
            ),
          ),
          if (cell.targetStt > 0)
            Text(
              'Tgt ₱${_compactMoneyFmt.format(cell.targetStt)} (${pct!.toStringAsFixed(0)}%)',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                color: fg.withValues(alpha: 0.85),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSttSummaryCell({
    required double actual,
    required double target,
    required double? pct,
    bool bold = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '₱${_moneyFmt.format(actual)}',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              color: bold ? Colors.indigo.shade900 : Colors.teal.shade800,
            ),
          ),
          if (target > 0)
            Text(
              'Tgt ₱${_compactMoneyFmt.format(target)} • ${pct!.toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                color: _achievementFg(pct, hasActivity: actual > 0),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildProdCallsWeeklyGrid(TransactionsAnalyticsSnapshot snap) {
    final rows = <_BiWeeklyGridRowData>[
      for (final row in snap.salesmanRows)
        _BiWeeklyGridRowData(
          label: row.salesmanLabel,
          dayCells: [
            for (final cell in row.days) _buildProdDayCell(cell),
          ],
          summaryCell: _buildProdSummaryCell(
            actual: row.totalActualProdCalls,
            target: row.totalTargetProdCalls,
            pct: row.weeklyProdCallsPct,
          ),
        ),
    ];

    if (snap.salesmanRows.length > 1) {
      final grandPct = snap.grandTargetProdCalls > 0
          ? (snap.grandActualProdCalls / snap.grandTargetProdCalls) * 100.0
          : null;
      rows.add(
        _BiWeeklyGridRowData(
          label: 'TOTAL',
          isTotalRow: true,
          dayCells: [
            for (final cell in snap.dailyTotals)
              _buildProdDayCell(cell, bold: true),
          ],
          summaryCell: _buildProdSummaryCell(
            actual: snap.grandActualProdCalls,
            target: snap.grandTargetProdCalls,
            pct: grandPct,
            bold: true,
          ),
        ),
      );
    }

    return _BiWeeklyGridCard(
      title: 'PRODUCTIVE CALLS (Actual vs Target)',
      icon: Icons.storefront_rounded,
      accent: Colors.deepOrange.shade700,
      weekDays: snap.weekDays,
      summaryHeader: 'Weekly Total',
      dayHeaderFmt: _dayHeaderFmt,
      dayNumFmt: _dayNumFmt,
      onDayHeaderTap: _selectSingleDate,
      rows: rows,
    );
  }

  Widget _buildProdDayCell(AnalyticsDayCell cell, {bool bold = false}) {
    if (cell.isFuture) {
      return Container(
        color: Colors.grey.shade100,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        alignment: Alignment.center,
        child: Text('—', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
      );
    }
    final pct = cell.prodCallsAchievementPct;
    final bg = _achievementBg(pct, hasActivity: cell.actualProdCalls > 0);
    final fg = _achievementFg(pct, hasActivity: cell.actualProdCalls > 0);

    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '${cell.actualProdCalls}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w700,
              color: fg,
            ),
          ),
          if (cell.targetProdCalls > 0)
            Text(
              'Tgt ${cell.targetProdCalls} (${pct!.toStringAsFixed(0)}%)',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                color: fg.withValues(alpha: 0.85),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildProdSummaryCell({
    required int actual,
    required int target,
    required double? pct,
    bool bold = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$actual',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: bold ? Colors.deepOrange.shade900 : Colors.teal.shade800,
            ),
          ),
          if (target > 0)
            Text(
              'Tgt $target • ${pct!.toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                color: _achievementFg(pct, hasActivity: actual > 0),
              ),
            ),
        ],
      ),
    );
  }

  Color _achievementBg(double? pct, {required bool hasActivity}) {
    if (pct != null) {
      if (pct >= 100) return const Color(0xFFE6F4EA);
      if (pct >= 75) return const Color(0xFFFEF7E0);
      return const Color(0xFFFCE8E6);
    }
    return hasActivity ? Colors.teal.shade50.withValues(alpha: 0.5) : Colors.white;
  }

  Color _achievementFg(double? pct, {required bool hasActivity}) {
    if (pct != null) {
      if (pct >= 100) return const Color(0xFF137333);
      if (pct >= 75) return const Color(0xFFB06000);
      return const Color(0xFFC5221F);
    }
    return hasActivity ? Colors.teal.shade900 : Colors.grey.shade500;
  }
}

class _BiKpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final bool highlight;
  final bool compactValue;
  final VoidCallback? onTap;

  const _BiKpiCard({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.accent,
    this.highlight = false,
    this.compactValue = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bg = highlight ? accent : Colors.white;
    final titleColor = highlight ? Colors.white70 : Colors.grey.shade700;
    final valueColor = highlight ? Colors.white : Colors.grey.shade900;
    final subColor = highlight ? Colors.white70 : Colors.grey.shade600;

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          height: 112,
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: highlight ? accent : Colors.grey.shade300,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: titleColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    icon,
                    size: 16,
                    color: highlight ? Colors.white70 : accent,
                  ),
                ],
              ),
              Text(
                value,
                maxLines: compactValue ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compactValue ? 15 : 19,
                  fontWeight: FontWeight.w900,
                  color: valueColor,
                  height: 1.15,
                ),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: subColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PeriodModePill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _PeriodModePill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? Colors.teal.shade700 : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14.5,
              color: selected ? Colors.white : const Color(0xFF475569),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: selected ? Colors.white : const Color(0xFF334155),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MapModePill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _MapModePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? Colors.teal.shade700 : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : Colors.grey.shade800,
          ),
        ),
      ),
    );
  }
}

class _BiWeeklyGridRowData {
  final String label;
  final List<Widget> dayCells;
  final Widget summaryCell;
  final bool isTotalRow;

  const _BiWeeklyGridRowData({
    required this.label,
    required this.dayCells,
    required this.summaryCell,
    this.isTotalRow = false,
  });
}

class _BiWeeklyGridCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color accent;
  final List<DateTime> weekDays;
  final String summaryHeader;
  final DateFormat dayHeaderFmt;
  final DateFormat dayNumFmt;
  final List<_BiWeeklyGridRowData> rows;
  final ValueChanged<DateTime>? onDayHeaderTap;

  const _BiWeeklyGridCard({
    required this.title,
    required this.icon,
    required this.accent,
    required this.weekDays,
    required this.summaryHeader,
    required this.dayHeaderFmt,
    required this.dayNumFmt,
    required this.rows,
    this.onDayHeaderTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.08),
              border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
            ),
            child: Row(
              children: [
                Icon(icon, size: 17, color: accent),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              const minTableWidth = 920.0;
              final tableWidth = math.max(constraints.maxWidth, minTableWidth);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: tableWidth,
                  child: Table(
                    border: TableBorder(
                      horizontalInside: BorderSide(color: Colors.grey.shade200),
                      verticalInside: BorderSide(color: Colors.grey.shade200),
                    ),
                    columnWidths: const {
                      0: FlexColumnWidth(1.7),
                      1: FlexColumnWidth(1.0),
                      2: FlexColumnWidth(1.0),
                      3: FlexColumnWidth(1.0),
                      4: FlexColumnWidth(1.0),
                      5: FlexColumnWidth(1.0),
                      6: FlexColumnWidth(1.0),
                      7: FlexColumnWidth(1.0),
                      8: FlexColumnWidth(1.25),
                    },
                    children: [
                      TableRow(
                        decoration: BoxDecoration(color: Colors.grey.shade50),
                        children: [
                          const Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Text(
                              'Salesman',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          for (final d in weekDays)
                            Tooltip(
                              message: onDayHeaderTap != null
                                  ? 'View ${dayNumFmt.format(d)} in Daily mode'
                                  : '',
                              child: InkWell(
                                onTap: onDayHeaderTap != null
                                    ? () => onDayHeaderTap!(d)
                                    : null,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 6,
                                  ),
                                  child: Column(
                                    children: [
                                      Text(
                                        dayHeaderFmt.format(d),
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                          color: onDayHeaderTap != null
                                              ? Colors.teal.shade900
                                              : null,
                                        ),
                                      ),
                                      Text(
                                        dayNumFmt.format(d),
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey.shade600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                            child: Text(
                              summaryHeader,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      for (final r in rows)
                        TableRow(
                          decoration: r.isTotalRow
                              ? BoxDecoration(color: Colors.indigo.shade50.withValues(alpha: 0.45))
                              : null,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Text(
                                r.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: r.isTotalRow
                                      ? FontWeight.w900
                                      : FontWeight.w700,
                                ),
                              ),
                            ),
                            ...r.dayCells,
                            r.summaryCell,
                          ],
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
