import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/providers/route_provider.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/widgets/branch_filter_bar.dart';
import 'package:compact_sales_monitoring/widgets/date_selector_widget.dart';
import 'package:compact_sales_monitoring/widgets/route_detail_modal.dart';
import 'package:compact_sales_monitoring/widgets/loading_skeletons.dart';
import 'package:compact_sales_monitoring/constants/app_constants.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/widgets/transaction_map_marker.dart';
import 'package:compact_sales_monitoring/widgets/web_transaction_detail_modal.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';

class SuperUserDashboard extends StatefulWidget {
  const SuperUserDashboard({super.key});

  @override
  State<SuperUserDashboard> createState() => _SuperUserDashboardState();
}

class _SuperUserDashboardState extends State<SuperUserDashboard> {
  static const double _checkpointZoomThreshold = 13.5;
  static const double _checkpointEndpointOverlapMeters = 85;
  late DateTime _selectedDate;
  final FirestoreService _firestoreService = FirestoreService();
  late MapController _mapController;
  final Map<String, AppUser> _salesmenCache = {};
  final Map<String, Future<AppUser?>> _salesmenFutureCache = {};
  List<CompanyBranch> _branches = const [];
  String _selectedBranchFilter = BranchFilterValue.all;
  bool _showLegend = false;
  bool _showRouteStatusPanel = true;
  bool _showRouteLabels = true;
  bool _showFirstCallMarkers = true;
  bool _showLastCallMarkers = true;
  bool _showTransactionMarkers = true;
  double _flagPinScale = 1.0;
  double _currentZoom = 12;
  String? _selectedCheckpointId;
  String? _selectedTransactionId;
  String? _selectedCurrentLocationRouteId;
  String? _focusedRouteId;
  final ScrollController _timelineScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _selectedDate = DateTime.now();
    _mapController = MapController();
    _loadRoutes();
  }

  Future<void> _loadRoutes({bool silent = false}) async {
    final currentUser = context.read<AuthProvider>().currentUser;
    final companyId = currentUser?.companyId;
    final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);

    Set<String>? allowedSalesmanIds;
    if (currentUser != null) {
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
      if (mounted) {
        setState(() => _branches = branches);
      }

      final scopedSalesmen = BranchScopeHelper.filterUsersForViewer(
        rawSalesmen,
        viewer: currentUser,
        selectedBranchFilter: _selectedBranchFilter,
        activeOnly: true,
      );
      for (final s in scopedSalesmen) {
        _salesmenCache[s.uid] = s;
      }
      allowedSalesmanIds = scopedSalesmen.map((s) => s.uid).toSet();
    }

    if (!mounted) return;
    if (companyId != null && companyId.isNotEmpty) {
      context.read<RouteProvider>().fetchAllRoutesByDateAndCompany(
            companyId,
            dateStr,
            silent: silent,
            allowedSalesmanIds: allowedSalesmanIds,
          );
    } else {
      context.read<RouteProvider>().fetchAllRoutesByDate(
            dateStr,
            silent: silent,
            allowedSalesmanIds: allowedSalesmanIds,
          );
    }
  }

  Future<AppUser?> _getSalesmanDetails(String salesmanId) {
    if (_salesmenCache.containsKey(salesmanId)) {
      return Future.value(_salesmenCache[salesmanId]);
    }
    return _salesmenFutureCache.putIfAbsent(salesmanId, () async {
      final user = await _firestoreService.getUser(salesmanId);
      if (user != null) {
        _salesmenCache[salesmanId] = user;
      }
      return user;
    });
  }

  void _onDateChanged(DateTime newDate) {
    setState(() => _selectedDate = newDate);
    _loadRoutes();
  }

  Future<void> _realignRoutesToRoads() async {
    final routeProvider = context.read<RouteProvider>();
    try {
      final result = await routeProvider.realignRoutesToRoads(
        routeId: _focusedRouteId,
      );
      if (!mounted) return;

      final message = result.isSingleRoute
          ? (result.fallbackRoutes == 0
                ? 'Focused route is now road-aligned.'
                : 'Focused route fell back to approximate path.')
          : (result.fallbackRoutes == 0
                ? 'All ${result.totalRoutes} routes are now road-aligned.'
                : '${result.roadAlignedRoutes}/${result.totalRoutes} road-aligned. ${result.fallbackRoutes} still fallback.');

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Route realignment failed: $error')),
      );
    }
  }

  Widget _buildSalesmanMarker(
    SalesRoute route,
    RoutePoint callPoint, {
    required bool isFirstCall,
  }) {
    return FutureBuilder<AppUser?>(
      future: _getSalesmanDetails(route.salesmanId),
      builder: (context, snapshot) {
        final salesman = snapshot.data;
        final trimmedName = salesman?.name?.trim() ?? '';
        final displayName = trimmedName.isNotEmpty
            ? trimmedName
            : (salesman != null
                  ? salesman.displaySalesmanCode
                  : route.salesmanId);
        final flagSize = (34 * _flagPinScale).clamp(18.0, 52.0);
        final flagPadding = (6 * _flagPinScale).clamp(4.0, 10.0);

        return GestureDetector(
          onTap: () async {
            final salesmanDetails = await _getSalesmanDetails(route.salesmanId);
            if (!mounted || salesmanDetails == null) return;
            await showDialog(
              context: this.context,
              builder: (dialogContext) => RouteDetailModal(
                route: route,
                salesman: salesmanDetails,
                onRouteChanged: () => _loadRoutes(silent: true),
              ),
            );
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showRouteLabels)
                SizedBox(
                  width: 170,
                  child: Center(
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 165),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        displayName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
              SizedBox(height: _showRouteLabels ? 6 : 2),
              Container(
                padding: EdgeInsets.all(flagPadding),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      blurRadius: 6,
                      color: Colors.black.withValues(alpha: 0.25),
                    ),
                  ],
                ),
                child: Icon(
                  Icons.flag,
                  size: flagSize,
                  color: isFirstCall
                      ? Colors.green.shade700
                      : Colors.red.shade700,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCheckpointMarker(
    BuildContext context,
    SalesRoute route,
    RouteCheckpoint checkpoint,
    bool isSelected,
  ) {
    final checkpointTime = DateFormat('hh:mm a').format(checkpoint.timestamp);
    final routeColor = context.read<RouteProvider>().routeColorForSalesman(
      route.salesmanId,
    );

    return GestureDetector(
      onTap: () {
        final cpId = _checkpointId(route, checkpoint);
        setState(() {
          _selectedCheckpointId = cpId;
        });
        _scrollToCheckpointInTimeline(cpId, route);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSelected)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                checkpointTime,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (isSelected) const SizedBox(height: 4),
          Container(
            width: isSelected ? 22 : 18,
            height: isSelected ? 22 : 18,
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(
                color: routeColor,
                width: isSelected ? 3.5 : 2,
              ),
              boxShadow: [
                if (isSelected)
                  BoxShadow(
                    blurRadius: 10,
                    spreadRadius: 2,
                    color: routeColor.withValues(alpha: 0.5),
                  ),
                BoxShadow(
                  blurRadius: 4,
                  color: Colors.black.withValues(alpha: 0.25),
                ),
              ],
            ),
            child: Icon(
              Icons.place,
              size: isSelected ? 13 : 10,
              color: routeColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCachedPolylineMarker(BuildContext context, SalesRoute route) {
    final routeColor = context.read<RouteProvider>().routeColorForSalesman(
      route.salesmanId,
    );

    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(color: routeColor, shape: BoxShape.circle),
    );
  }

  String _checkpointId(SalesRoute route, RouteCheckpoint checkpoint) {
    return '${route.routeId}_${checkpoint.timestamp.millisecondsSinceEpoch}_${checkpoint.lat}_${checkpoint.lon}';
  }

  bool _shouldShowOngoingArrow(SalesRoute route) {
    return _currentZoom >= _checkpointZoomThreshold &&
        route.hasFirstCall &&
        !route.hasLastCall;
  }

  RouteCheckpoint? _latestCheckpoint(SalesRoute route) {
    final checkpoints = route.sortedCheckpoints;
    if (checkpoints.isEmpty) {
      return null;
    }
    return checkpoints.last;
  }

  LatLng _ongoingArrowPoint(SalesRoute route) {
    final latestCheckpoint = _latestCheckpoint(route);
    if (latestCheckpoint != null) {
      return LatLng(latestCheckpoint.lat, latestCheckpoint.lon);
    }

    return LatLng(route.first.lat, route.first.lon);
  }

  bool _isArrowCheckpoint(SalesRoute route, RouteCheckpoint checkpoint) {
    if (!_shouldShowOngoingArrow(route)) {
      return false;
    }

    final latestCheckpoint = _latestCheckpoint(route);
    if (latestCheckpoint == null) {
      return false;
    }

    return identical(latestCheckpoint, checkpoint);
  }

  DateTime _currentLocationTimestamp(SalesRoute route) {
    final latestCheckpoint = _latestCheckpoint(route);
    if (latestCheckpoint != null) {
      return latestCheckpoint.timestamp;
    }
    return route.first.timestamp;
  }

  bool _shouldShowCheckpoint(SalesRoute route, RouteCheckpoint checkpoint) {
    if (_currentZoom < _checkpointZoomThreshold) {
      return false;
    }

    if (_isArrowCheckpoint(route, checkpoint)) {
      return false;
    }

    final distance = const Distance();
    final checkpointPoint = LatLng(checkpoint.lat, checkpoint.lon);
    final firstPoint = LatLng(route.first.lat, route.first.lon);
    final firstDistanceMeters = distance.as(
      LengthUnit.Meter,
      checkpointPoint,
      firstPoint,
    );

    if (firstDistanceMeters <= _checkpointEndpointOverlapMeters) {
      return false;
    }

    if (!route.hasLastCall) {
      return true;
    }

    final lastPoint = LatLng(route.last.lat, route.last.lon);
    final lastDistanceMeters = distance.as(
      LengthUnit.Meter,
      checkpointPoint,
      lastPoint,
    );
    return lastDistanceMeters > _checkpointEndpointOverlapMeters;
  }

  List<RouteCheckpoint> _cachedPolylineAsCheckpoints(
    SalesRoute route, {
    List<RouteSegment>? renderedPolyline,
  }) {
    return const [];
  }

  Widget _buildRouteStatusChip(SalesRoute route, RouteProvider routeProvider) {
    return FutureBuilder<AppUser?>(
      future: _getSalesmanDetails(route.salesmanId),
      builder: (context, snapshot) {
        final salesman = snapshot.data;
        final trimmedName = salesman?.name?.trim() ?? '';
        final salesmanLabel = trimmedName.isNotEmpty
            ? trimmedName
            : (salesman != null
                  ? salesman.displaySalesmanCode
                  : route.salesmanId);

        final isFallback = routeProvider.isApproximate(route.routeId);
        final lineColor = routeProvider.routeColorForSalesman(route.salesmanId);

        return _RouteStatusChip(
          salesmanLabel: salesmanLabel,
          routeColor: lineColor,
          isFallback: isFallback,
          isSelected: _focusedRouteId == route.routeId,
          onTap: () => _focusRoute(route, routeProvider),
        );
      },
    );
  }

  List<LatLng> _routeViewportPoints(
    SalesRoute route,
    RouteProvider routeProvider,
  ) {
    final cachedSegments = routeProvider.routePolylines[route.routeId];
    if (cachedSegments != null && cachedSegments.isNotEmpty) {
      return cachedSegments.expand((s) => s.points).toList();
    }

    return [
      LatLng(route.first.lat, route.first.lon),
      ...route.sortedCheckpoints.map((c) => LatLng(c.lat, c.lon)),
      ...route.sortedTransactions
          .where((tx) => tx.hasValidLocation)
          .map((tx) => LatLng(tx.lat, tx.lon)),
      if (route.hasLastCall) LatLng(route.last.lat, route.last.lon),
    ];
  }

  Future<void> _openTransactionModal(
    SalesRoute route,
    List<RouteTransaction> transactions, {
    int initialIndex = 0,
  }) async {
    final salesman = await _getSalesmanDetails(route.salesmanId);
    if (!mounted) return;
    final salesmanLabel = (salesman?.name?.trim().isNotEmpty == true)
        ? salesman!.name!.trim()
        : salesman?.displaySalesmanCode;

    await showDialog<void>(
      context: context,
      builder: (_) => WebTransactionDetailModal(
        transactions: transactions,
        salesmanLabel: salesmanLabel,
        initialIndex: initialIndex,
      ),
    );
  }

  void _focusRoute(SalesRoute route, RouteProvider routeProvider) {
    final points = _routeViewportPoints(route, routeProvider);
    if (points.isEmpty) return;

    setState(() {
      _focusedRouteId = route.routeId;
    });

    if (points.length == 1) {
      _mapController.move(points.first, 15);
      return;
    }

    _mapController.fitCamera(
      CameraFit.coordinates(
        coordinates: points,
        padding: const EdgeInsets.all(44),
      ),
    );
  }

  double _flagMarkerWidth() => _showRouteLabels ? 180 : 92;
  double _flagMarkerHeight() => _showRouteLabels ? 110 : 84;

  Widget _buildOngoingArrowMarker(SalesRoute route, bool isSelected) {
    final timestamp = DateFormat('hh:mm a').format(
      _currentLocationTimestamp(route),
    );
    final routeColor = context.read<RouteProvider>().routeColorForSalesman(
      route.salesmanId,
    );

    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedCurrentLocationRouteId = route.routeId;
          _selectedCheckpointId = null;
        });
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSelected)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                timestamp,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (isSelected) const SizedBox(height: 4),
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(color: routeColor, width: 2.5),
              boxShadow: [
                BoxShadow(
                  blurRadius: 8,
                  color: Colors.black.withValues(alpha: 0.24),
                ),
              ],
            ),
            child: Icon(Icons.navigation, color: routeColor, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildRouteStatusPanel(RouteProvider routeProvider) {
    final panel = Container(
      width: 260,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(10),
          bottomRight: Radius.circular(10),
        ),
        boxShadow: [
          BoxShadow(
            blurRadius: 6,
            color: Colors.black.withValues(alpha: 0.2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Route Status',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: routeProvider.routes
                    .map((route) => _buildRouteStatusChip(route, routeProvider))
                    .toList(),
              ),
            ),
          ),
          if (_focusedRouteId != null) ...[
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => setState(() => _focusedRouteId = null),
                icon: const Icon(Icons.layers, size: 14),
                label: const Text('Show All'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  textStyle: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    return Positioned(
      top: 12,
      left: 0,
      bottom: _focusedRouteId != null ? 92 : 12,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (_showRouteStatusPanel) panel,
          Container(
            width: 32,
            height: 116,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.96),
              borderRadius: const BorderRadius.only(
                topRight: Radius.circular(10),
                bottomRight: Radius.circular(10),
              ),
              boxShadow: [
                BoxShadow(
                  blurRadius: 6,
                  color: Colors.black.withValues(alpha: 0.2),
                ),
              ],
            ),
            child: IconButton(
              tooltip: _showRouteStatusPanel
                  ? 'Hide route status'
                  : 'Show route status',
              icon: Icon(
                _showRouteStatusPanel
                    ? Icons.keyboard_double_arrow_left
                    : Icons.keyboard_double_arrow_right,
                size: 18,
              ),
              onPressed: () {
                setState(() {
                  _showRouteStatusPanel = !_showRouteStatusPanel;
                });
              },
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _timelineScrollController.dispose();
    _mapController.dispose();
    super.dispose();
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

    return Scaffold(
      appBar: AppBar(
        title: const Text('Map'),
        elevation: 0,
        actions: [
          if (currentUser != null &&
              BranchScopeHelper.shouldShowBranchFilter(
                visibleBranches,
                currentUser,
              ))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
              child: BranchFilterDropdown(
                visibleBranches: visibleBranches,
                viewer: currentUser,
                selectedBranchFilter: _selectedBranchFilter,
                compact: MediaQuery.sizeOf(context).width < 680,
                onChanged: (val) {
                  setState(() => _selectedBranchFilter = val);
                  _loadRoutes();
                },
              ),
            ),
          Consumer<RouteProvider>(
            builder: (context, routeProvider, _) => IconButton(
              onPressed:
                  (routeProvider.isLoading || routeProvider.isAligningRoads)
                  ? null
                  : _realignRoutesToRoads,
              tooltip: _focusedRouteId != null
                  ? 'Re-align focused route to roads'
                  : 'Re-align all routes to roads',
              icon: const Icon(Icons.alt_route),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          const DeviceActivationBanner(),
          // Date Selector
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: DateSelectorWidget(
              initialDate: _selectedDate,
              onDateChanged: _onDateChanged,
            ),
          ),

          // Map and Routes
          Expanded(
            child: Consumer<RouteProvider>(
              builder: (context, routeProvider, _) {
                if (routeProvider.isLoading) {
                  return const MapLoadingSkeleton();
                }

                if (routeProvider.routes.isEmpty) {
                  return const Center(child: Text('No routes for this date'));
                }

                // Calculate initial map bounds
                double minLat = 90, maxLat = -90;
                double minLon = 180, maxLon = -180;

                for (final route in routeProvider.routes) {
                  minLat = minLat > route.first.lat ? route.first.lat : minLat;
                  maxLat = maxLat < route.first.lat ? route.first.lat : maxLat;
                  minLon = minLon > route.first.lon ? route.first.lon : minLon;
                  maxLon = maxLon < route.first.lon ? route.first.lon : maxLon;

                  for (final checkpoint in route.sortedCheckpoints) {
                    minLat = minLat > checkpoint.lat ? checkpoint.lat : minLat;
                    maxLat = maxLat < checkpoint.lat ? checkpoint.lat : maxLat;
                    minLon = minLon > checkpoint.lon ? checkpoint.lon : minLon;
                    maxLon = maxLon < checkpoint.lon ? checkpoint.lon : maxLon;
                  }

                  if (route.hasLastCall) {
                    minLat = minLat > route.last.lat ? route.last.lat : minLat;
                    maxLat = maxLat < route.last.lat ? route.last.lat : maxLat;
                    minLon = minLon > route.last.lon ? route.last.lon : minLon;
                    maxLon = maxLon < route.last.lon ? route.last.lon : maxLon;
                  }
                }

                return Stack(
                  children: [
                    FlutterMap(
                      mapController: _mapController,
                      options: MapOptions(
                        initialCenter: LatLng(
                          (minLat + maxLat) / 2,
                          (minLon + maxLon) / 2,
                        ),
                        initialZoom: 12,
                        onTap: (tapPosition, point) {
                          if (_selectedCheckpointId != null ||
                              _selectedCurrentLocationRouteId != null) {
                            setState(() {
                              _selectedCheckpointId = null;
                              _selectedCurrentLocationRouteId = null;
                            });
                          }
                        },
                        onPositionChanged: (position, hasGesture) {
                          final zoom = position.zoom;
                          if (zoom != null && zoom != _currentZoom && mounted) {
                            final wasAbove =
                                _currentZoom >= _checkpointZoomThreshold;
                            final isAbove = zoom >= _checkpointZoomThreshold;
                            _currentZoom = zoom;
                            if (wasAbove != isAbove) {
                              setState(() {
                                if (!isAbove) {
                                  _selectedCheckpointId = null;
                                  _selectedCurrentLocationRouteId = null;
                                }
                              });
                            }
                          }
                        },
                      ),
                      children: [
                        // Tile Layer
                        ColorFiltered(
                          colorFilter: const ColorFilter.matrix([
                            0.65, 0.25, 0.10, 0, -15,
                            0.65, 0.25, 0.10, 0, -15,
                            0.65, 0.25, 0.10, 0, -15,
                            0,    0,    0,    1, 0,
                          ]),
                          child: TileLayer(
                            urlTemplate: AppConstants.useOfflineTiles
                                ? AppConstants.offlineTileUrl
                                : AppConstants.osmTileUrl,
                            tileProvider: AppConstants.useOfflineTiles
                                ? AssetTileProvider()
                                : null,
                            userAgentPackageName:
                                AppConstants.osmUserAgentPackage,
                          ),
                        ),
                        RichAttributionWidget(
                          attributions: [
                            TextSourceAttribution(
                              AppConstants.useOfflineTiles
                                  ? AppConstants.offlineAttribution
                                  : AppConstants.osmAttribution,
                            ),
                          ],
                        ),

                        // Polylines — mixed segments (solid for online, dotted for offline)
                        PolylineLayer(
                          polylines: routeProvider.routes
                              .where(
                                (r) => _focusedRouteId == null || r.routeId == _focusedRouteId,
                              )
                              .expand((route) {
                                final segments = routeProvider.routePolylines[route.routeId];
                                final routeColor = routeProvider.routeColorForSalesman(route.salesmanId);
                                
                                if (segments == null || segments.isEmpty) {
                                  return [
                                    Polyline(
                                      points: [LatLng(route.first.lat, route.first.lon)],
                                      color: routeColor.withValues(alpha: 0.78),
                                      strokeWidth: 4,
                                    )
                                  ];
                                }
                                
                                return segments.map((segment) {
                                  if (segment.isApproximate) {
                                    return Polyline(
                                      points: segment.points,
                                      color: routeColor.withValues(alpha: 0.62),
                                      strokeWidth: 3,
                                      isDotted: true,
                                    );
                                  } else {
                                    return Polyline(
                                      points: segment.points,
                                      color: routeColor.withValues(alpha: 0.78),
                                      strokeWidth: 4,
                                    );
                                  }
                                });
                              })
                              .toList(),
                        ),

                        // Cached polyline fallback points are visual-only.
                        MarkerLayer(
                            markers: routeProvider.routes
                              .where(
                              (r) =>
                                _focusedRouteId == null ||
                                r.routeId == _focusedRouteId,
                              )
                              .expand(
                                (route) => _cachedPolylineAsCheckpoints(
                                      route,
                                      renderedPolyline: routeProvider
                                          .routePolylines[route.routeId],
                                    )
                                    .where(
                                      (checkpoint) => _shouldShowCheckpoint(
                                        route,
                                        checkpoint,
                                      ),
                                    )
                                    .map(
                                      (checkpoint) => Marker(
                                        point: LatLng(
                                          checkpoint.lat,
                                          checkpoint.lon,
                                        ),
                                        width: 12,
                                        height: 12,
                                        rotate: true,
                                        child: _buildCachedPolylineMarker(
                                          context,
                                          route,
                                        ),
                                      ),
                                    ),
                              )
                              .toList(),
                        ),

                        // Real checkpoints are interactive.
                        MarkerLayer(
                            markers: routeProvider.routes
                              .where(
                              (r) =>
                                _focusedRouteId == null ||
                                r.routeId == _focusedRouteId,
                              )
                              .expand(
                                (route) => route.downsampledMapCheckpoints
                                    .where(
                                      (checkpoint) => _shouldShowCheckpoint(
                                        route,
                                        checkpoint,
                                      ),
                                    )
                                    .map((checkpoint) {
                                      final checkpointId = _checkpointId(
                                        route,
                                        checkpoint,
                                      );
                                      final isSelected =
                                          checkpointId == _selectedCheckpointId;
                                      return Marker(
                                        point: LatLng(
                                          checkpoint.lat,
                                          checkpoint.lon,
                                        ),
                                        width: isSelected ? 90 : 24,
                                        height: isSelected ? 48 : 24,
                                        rotate: true,
                                        child: _buildCheckpointMarker(
                                          context,
                                          route,
                                          checkpoint,
                                          isSelected,
                                        ),
                                      );
                                    }),
                              )
                              .toList(),
                        ),

                        // Captured invoice transactions are always visible and never downsampled.
                        if (_showTransactionMarkers)
                          MarkerLayer(
                            markers: routeProvider.routes
                                .where(
                                  (r) =>
                                      _focusedRouteId == null ||
                                      r.routeId == _focusedRouteId,
                                )
                                .expand((route) {
                                  final routeColor = routeProvider
                                      .routeColorForSalesman(route.salesmanId);
                                  final clusters = clusterRouteTransactions(
                                    route.sortedTransactions,
                                  );
                                  return clusters.map((cluster) {
                                    final isSelected = cluster.transactions.any(
                                      (tx) =>
                                          tx.transactionId ==
                                          _selectedTransactionId,
                                    );
                                    return Marker(
                                      point: LatLng(cluster.lat, cluster.lon),
                                      width: 44,
                                      height: 44,
                                      rotate: true,
                                      child: TransactionMapMarker(
                                        cluster: cluster,
                                        routeColor: routeColor,
                                        isSelected: isSelected,
                                        onTap: () {
                                          setState(() {
                                            _selectedTransactionId = cluster
                                                .transactions
                                                .first
                                                .transactionId;
                                            _selectedCheckpointId = null;
                                          });
                                          _openTransactionModal(
                                            route,
                                            cluster.transactions,
                                          );
                                        },
                                      ),
                                    );
                                  });
                                })
                                .toList(),
                          ),

                        // First/last flags are rendered above checkpoints.
                        MarkerLayer(
                            markers: routeProvider.routes
                              .where(
                              (r) =>
                                _focusedRouteId == null ||
                                r.routeId == _focusedRouteId,
                              )
                              .expand(
                                (route) => [
                                  if (_shouldShowOngoingArrow(route))
                                    Marker(
                                      point: _ongoingArrowPoint(route),
                                      width: 94,
                                      height: 60,
                                      rotate: true,
                                      child: _buildOngoingArrowMarker(
                                        route,
                                        _selectedCurrentLocationRouteId ==
                                            route.routeId,
                                      ),
                                    ),
                                  if (_showFirstCallMarkers &&
                                      route.hasFirstCall)
                                    Marker(
                                      point: LatLng(
                                        route.first.lat,
                                        route.first.lon,
                                      ),
                                      width: _flagMarkerWidth(),
                                      height: _flagMarkerHeight(),
                                      rotate: true,
                                      child: _buildSalesmanMarker(
                                        route,
                                        route.first,
                                        isFirstCall: true,
                                      ),
                                    ),
                                  if (_showLastCallMarkers &&
                                      route.hasLastCall)
                                    Marker(
                                      point: LatLng(
                                        route.last.lat,
                                        route.last.lon,
                                      ),
                                      width: _flagMarkerWidth(),
                                      height: _flagMarkerHeight(),
                                      rotate: true,
                                      child: _buildSalesmanMarker(
                                        route,
                                        route.last,
                                        isFirstCall: false,
                                      ),
                                    ),
                                ],
                              )
                              .toList(),
                        ),
                      ],
                    ),
                    _buildRouteStatusPanel(routeProvider),
                    if (routeProvider.isAligningRoads)
                      Positioned(
                        top: 12,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    'Aligning routes to roads...',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_showLegend) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.9),
                                borderRadius: BorderRadius.circular(10),
                                boxShadow: [
                                  BoxShadow(
                                    blurRadius: 6,
                                    color: Colors.black.withValues(alpha: 0.2),
                                  ),
                                ],
                              ),
                              child: const Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _LegendItem(
                                    color: Colors.green,
                                    label: 'First Call',
                                  ),
                                  SizedBox(height: 6),
                                  _LegendItem(
                                    color: Colors.red,
                                    label: 'Last Call',
                                  ),
                                  SizedBox(height: 6),
                                  _LegendItem(
                                    color: Colors.orange,
                                    label: 'Checkpoint',
                                    style: _LegendItemStyle.checkpoint,
                                  ),
                                  SizedBox(height: 6),
                                  _LegendItem(
                                    color: Color(0xFF0F766E),
                                    label: 'Captured Transaction',
                                    style: _LegendItemStyle.transaction,
                                  ),
                                  SizedBox(height: 6),
                                  _LegendItem(
                                    color: Colors.pink,
                                    label: 'Current Location',
                                    style: _LegendItemStyle.currentLocation,
                                  ),
                                  SizedBox(height: 6),
                                  _LegendItem(
                                    color: Colors.orange,
                                    label:
                                        'Offline Location Capture (cachedPolyline)',
                                    style: _LegendItemStyle.cachedPolyline,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.92),
                              borderRadius: BorderRadius.circular(12),
                              boxShadow: [
                                BoxShadow(
                                  blurRadius: 6,
                                  color: Colors.black.withValues(alpha: 0.2),
                                ),
                              ],
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                IconButton(
                                  tooltip: _showLegend
                                      ? 'Hide legend'
                                      : 'Show legend',
                                  icon: const Icon(Icons.info_outline),
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 30,
                                    height: 30,
                                  ),
                                  onPressed: () {
                                    setState(() => _showLegend = !_showLegend);
                                  },
                                ),
                                const SizedBox(height: 2),
                                IconButton(
                                  tooltip: _showRouteLabels
                                      ? 'Hide labels'
                                      : 'Show labels',
                                  icon: Icon(
                                    _showRouteLabels
                                        ? Icons.label
                                        : Icons.label_off,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 30,
                                    height: 30,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _showRouteLabels = !_showRouteLabels;
                                    });
                                  },
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Pin Size',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                SizedBox(
                                  height: 140,
                                  width: 36,
                                  child: RotatedBox(
                                    quarterTurns: 3,
                                    child: Slider(
                                      value: _flagPinScale,
                                      min: 0.1,
                                      max: 1.4,
                                      divisions: 26,
                                      label: '${(_flagPinScale * 100).round()}%',
                                      onChanged: (value) {
                                        setState(() {
                                          _flagPinScale = value;
                                        });
                                      },
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 2),
                                IconButton(
                                  tooltip: _showFirstCallMarkers
                                      ? 'Hide first call markers'
                                      : 'Show first call markers',
                                  icon: Icon(
                                    Icons.outlined_flag,
                                    color: _showFirstCallMarkers
                                        ? Colors.green
                                        : Colors.grey,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 30,
                                    height: 30,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _showFirstCallMarkers =
                                          !_showFirstCallMarkers;
                                    });
                                  },
                                ),
                                IconButton(
                                  tooltip: _showLastCallMarkers
                                      ? 'Hide last call markers'
                                      : 'Show last call markers',
                                  icon: Icon(
                                    _showLastCallMarkers
                                        ? Icons.flag
                                        : Icons.flag_outlined,
                                    color: _showLastCallMarkers
                                        ? Colors.red
                                        : Colors.grey,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 30,
                                    height: 30,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _showLastCallMarkers =
                                          !_showLastCallMarkers;
                                    });
                                  },
                                ),
                                IconButton(
                                  tooltip: _showTransactionMarkers
                                      ? 'Hide transaction checkpoints'
                                      : 'Show transaction checkpoints',
                                  icon: Icon(
                                    _showTransactionMarkers
                                        ? Icons.receipt_long
                                        : Icons.receipt_long_outlined,
                                    color: _showTransactionMarkers
                                        ? const Color(0xFF0F766E)
                                        : Colors.grey,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 30,
                                    height: 30,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _showTransactionMarkers =
                                          !_showTransactionMarkers;
                                    });
                                  },
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_selectedCheckpointId != null)
                      Positioned(
                        bottom: _focusedRouteId != null ? 100 : 40,
                        right: 60,
                        child: _buildCheckpointDataOverlay(routeProvider),
                      ),
                    if (_focusedRouteId != null)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: _buildTimelineScroller(routeProvider),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _scrollToCheckpointInTimeline(String cpId, SalesRoute route) {
    if (!_timelineScrollController.hasClients) return;

    final allPoints = <Map<String, dynamic>>[];
    if (route.hasFirstCall) {
      allPoints.add({'id': 'first', 'timestamp': route.first.timestamp});
    }

    for (var i = 0; i < route.sortedCheckpoints.length; i++) {
      final cp = route.sortedCheckpoints[i];
      allPoints.add({
        'id': _checkpointId(route, cp),
        'timestamp': cp.timestamp,
      });
    }

    for (final tx in route.sortedTransactions) {
      allPoints.add({
        'id': 'tx_${tx.transactionId}',
        'timestamp': tx.capturedAt,
      });
    }

    allPoints.sort(
      (a, b) => (a['timestamp'] as DateTime).compareTo(b['timestamp'] as DateTime),
    );

    if (route.hasLastCall) {
      allPoints.add({'id': 'last', 'timestamp': route.last.timestamp});
    }

    final index = allPoints.indexWhere((p) => p['id'] == cpId);
    if (index != -1) {
      const itemWidth = 140.0;
      final targetOffset = (index * itemWidth) - 120.0;
      _timelineScrollController.animateTo(
        targetOffset.clamp(
          0.0,
          _timelineScrollController.position.maxScrollExtent,
        ),
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
      );
    }
  }

  Widget _buildTimelineScroller(RouteProvider routeProvider) {
    if (_focusedRouteId == null) return const SizedBox.shrink();
    
    final route = routeProvider.routes.firstWhere(
      (r) => r.routeId == _focusedRouteId,
      orElse: () => routeProvider.routes.first, // Should not happen
    );

    final routeColor = routeProvider.routeColorForSalesman(route.salesmanId);

    // Collect all points
    final allPoints = <Map<String, dynamic>>[];
    
    if (route.hasFirstCall) {
      allPoints.add({
        'type': 'first',
        'lat': route.first.lat,
        'lon': route.first.lon,
        'timestamp': route.first.timestamp,
        'label': 'First Call',
      });
    }

    final middlePoints = <Map<String, dynamic>>[];

    for (var i = 0; i < route.sortedCheckpoints.length; i++) {
      final cp = route.sortedCheckpoints[i];
      middlePoints.add({
        'type': 'checkpoint',
        'checkpoint': cp,
        'lat': cp.lat,
        'lon': cp.lon,
        'timestamp': cp.timestamp,
        'label': 'Checkpoint ${i + 1}',
        'id': _checkpointId(route, cp),
      });
    }

    for (var i = 0; i < route.sortedTransactions.length; i++) {
      final tx = route.sortedTransactions[i];
      middlePoints.add({
        'type': 'transaction',
        'transaction': tx,
        'lat': tx.lat,
        'lon': tx.lon,
        'timestamp': tx.capturedAt,
        'label': tx.customerName.isNotEmpty ? tx.customerName : tx.invoiceCode,
        'id': tx.transactionId,
      });
    }

    middlePoints.sort(
      (a, b) => (a['timestamp'] as DateTime).compareTo(b['timestamp'] as DateTime),
    );
    allPoints.addAll(middlePoints);

    if (route.hasLastCall) {
      allPoints.add({
        'type': 'last',
        'lat': route.last.lat,
        'lon': route.last.lon,
        'timestamp': route.last.timestamp,
        'label': 'Last Call',
      });
    }

    return Container(
      height: 80,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.95),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          dragDevices: {PointerDeviceKind.touch, PointerDeviceKind.mouse},
        ),
        child: ListView.builder(
          controller: _timelineScrollController,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          itemCount: allPoints.length,
          itemBuilder: (context, index) {
          final item = allPoints[index];
          final type = item['type'] as String;
          final time = DateFormat('hh:mm a').format(item['timestamp'] as DateTime);
          final label = item['label'] as String;
          
          final isSelected =
              (type == 'checkpoint' && _selectedCheckpointId == item['id']) ||
              (type == 'transaction' && _selectedTransactionId == item['id']);

          Color iconColor = routeColor;
          IconData icon = Icons.place;
          
          if (type == 'first') {
            iconColor = Colors.green;
            icon = Icons.outlined_flag;
          } else if (type == 'last') {
            iconColor = Colors.red;
            icon = Icons.flag;
          } else if (type == 'transaction') {
            iconColor = const Color(0xFF0F766E);
            icon = Icons.receipt_long;
          }

          return GestureDetector(
            onTap: () {
              final lat = item['lat'] as double;
              final lon = item['lon'] as double;
              if (lat != 0.0 || lon != 0.0) {
                _mapController.move(LatLng(lat, lon), 16);
              }

              if (type == 'checkpoint') {
                setState(() {
                  _selectedCheckpointId = item['id'] as String;
                  _selectedTransactionId = null;
                });
              } else if (type == 'transaction') {
                final tx = item['transaction'] as RouteTransaction;
                setState(() {
                  _selectedTransactionId = tx.transactionId;
                  _selectedCheckpointId = null;
                });
                _openTransactionModal(route, [tx]);
              } else {
                setState(() {
                  _selectedCheckpointId = null;
                  _selectedTransactionId = null;
                });
              }
            },
            child: Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: isSelected ? routeColor.withValues(alpha: 0.1) : Colors.transparent,
                border: Border.all(
                  color: isSelected ? routeColor : Colors.grey.withValues(alpha: 0.3),
                  width: isSelected ? 2 : 1,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Icon(icon, color: iconColor, size: 16),
                      const SizedBox(width: 4),
                      Text(
                        label,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    time,
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.grey[700],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      ),
    );
  }

  Widget _buildCheckpointDataOverlay(RouteProvider routeProvider) {
    if (_selectedCheckpointId == null) return const SizedBox.shrink();
    
    // Find the matching checkpoint
    RouteCheckpoint? targetCheckpoint;
    for (final route in routeProvider.routes) {
      for (final cp in route.sortedCheckpoints) {
        if (_checkpointId(route, cp) == _selectedCheckpointId) {
          targetCheckpoint = cp;
          break;
        }
      }
      if (targetCheckpoint != null) break;
    }

    if (targetCheckpoint == null) return const SizedBox.shrink();

    final time = DateFormat('hh:mm a').format(targetCheckpoint.timestamp);
    final isDataOn = targetCheckpoint.isMobileDataOn == true ? 'On' : 'Off';
    final isWifiOn = targetCheckpoint.isWifiOn == true ? 'On' : 'Off';
    final battery = targetCheckpoint.batteryLevel != null ? '${targetCheckpoint.batteryLevel}%' : 'N/A';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Checkpoint Data',
            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            'Time: $time',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            'Battery: $battery',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            'Data: $isDataOn',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            'Wifi: $isWifiOn',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  final Color color;
  final String label;
  final _LegendItemStyle style;

  const _LegendItem({
    required this.color,
    required this.label,
    this.style = _LegendItemStyle.flag,
  });

  Widget _buildIcon() {
    switch (style) {
      case _LegendItemStyle.flag:
        return Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                blurRadius: 3,
                color: Colors.black.withValues(alpha: 0.22),
              ),
            ],
          ),
          child: Icon(Icons.flag, size: 12, color: color),
        );
      case _LegendItemStyle.checkpoint:
        return Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 2),
          ),
          child: Icon(Icons.place, size: 10, color: color),
        );
      case _LegendItemStyle.cachedPolyline:
        return Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        );
      case _LegendItemStyle.currentLocation:
        return Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 2),
          ),
          child: Icon(Icons.navigation, size: 12, color: color),
        );
      case _LegendItemStyle.transaction:
        return Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 1.5),
          ),
          child: const Icon(Icons.receipt_long, size: 12, color: Colors.white),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildIcon(),
        const SizedBox(width: 8),
        Text(
          label,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

enum _LegendItemStyle {
  flag,
  checkpoint,
  cachedPolyline,
  currentLocation,
  transaction,
}

class _RouteStatusChip extends StatelessWidget {
  final String salesmanLabel;
  final Color routeColor;
  final bool isFallback;
  final bool isSelected;
  final VoidCallback? onTap;

  const _RouteStatusChip({
    required this.salesmanLabel,
    required this.routeColor,
    required this.isFallback,
    required this.isSelected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final statusColor = isFallback
        ? Colors.orange.shade700
        : Colors.green.shade700;
    final bgColor = isFallback ? Colors.orange.shade50 : Colors.green.shade50;

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isSelected ? routeColor : Colors.transparent,
                width: 1.2,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: routeColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    salesmanLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  isFallback ? 'Fallback' : 'Road',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
