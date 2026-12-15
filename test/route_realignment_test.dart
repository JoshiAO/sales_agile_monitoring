import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/providers/route_provider.dart';
import 'package:compact_sales_monitoring/services/routing_service.dart';

class _RecordedRequest {
  final Uri uri;
  _RecordedRequest(this.uri);
}

class _FakeHttpClientAdapter implements HttpClientAdapter {
  _FakeHttpClientAdapter(this._handler);

  final Map<String, dynamic>? Function(RequestOptions options) _handler;
  final List<_RecordedRequest> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(_RecordedRequest(options.uri));
    final payload = _handler(options);
    if (payload == null) {
      return ResponseBody.fromString('Service Unavailable', 503);
    }
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakeRoutingService extends RoutingService {
  _FakeRoutingService({
    this.batchHandler,
    this.pairHandler,
    this.fallbackHandler,
  }) : super.forTesting();

  final Future<List<RoadLegResult>> Function(List<LatLng> waypoints)?
      batchHandler;
  final Future<RoadLegResult> Function(LatLng start, LatLng end)? pairHandler;
  final Future<RoadLegResult?> Function(
    LatLng start,
    LatLng end, {
    double? maxAcceptableMeters,
  })? fallbackHandler;

  int clearCacheCalls = 0;
  int batchCalls = 0;
  int pairCalls = 0;
  int fallbackCalls = 0;

  @override
  void clearCache() {
    clearCacheCalls++;
    super.clearCache();
  }

  @override
  Future<List<RoadLegResult>> getRouteLegsForWaypoints(
    List<LatLng> waypoints,
  ) async {
    batchCalls++;
    if (batchHandler != null) return batchHandler!(waypoints);
    throw Exception('No batch handler configured');
  }

  @override
  Future<RoadLegResult> getShortestDrivingLeg(LatLng start, LatLng end) async {
    pairCalls++;
    if (pairHandler != null) return pairHandler!(start, end);
    throw Exception('No pair handler configured');
  }

  @override
  Future<RoadLegResult?> getShortestFallbackRoadLeg(
    LatLng start,
    LatLng end, {
    double? maxAcceptableMeters,
  }) async {
    fallbackCalls++;
    if (fallbackHandler != null) {
      return fallbackHandler!(
        start,
        end,
        maxAcceptableMeters: maxAcceptableMeters,
      );
    }
    return null;
  }
}

RouteTransaction _makeTx({
  required String id,
  required double lat,
  required double lon,
  required DateTime capturedAt,
  bool isManual = false,
  bool isImported = false,
}) {
  return RouteTransaction(
    transactionId: id,
    routeDate: '2026-12-15',
    salesRepName: 'Mark Alvin Razon',
    salesRepCode: 'SM01',
    customerName: 'Store $id',
    customerCode: 'C-$id',
    address: 'Sumacab Norte',
    invoiceCode: 'INV-$id',
    invoiceDate: '2026-12-15',
    items: const [],
    csQty: 1,
    scQty: 0,
    pcQty: 0,
    totalAmount: 100.0,
    pageCount: 1,
    lat: lat,
    lon: lon,
    capturedAt: capturedAt,
    isManual: isManual,
    isImported: isImported,
  );
}

SalesRoute _makeSampleRoute({
  String routeId = 'route-1',
  String salesmanId = 'salesman-1',
  List<RouteCheckpoint> checkpoints = const [],
  List<RouteTransaction> transactions = const [],
  bool hasFirstCall = true,
  bool hasLastCall = false,
  RoutePoint? first,
  RoutePoint? last,
}) {
  final baseTime = DateTime(2026, 12, 15, 8, 25);
  return SalesRoute(
    routeId: routeId,
    salesmanId: salesmanId,
    supervisorId: 'sup-1',
    date: '2026-12-15',
    first: first ??
        RoutePoint(
          lat: 15.4500,
          lon: 120.9500,
          imageUrl: '',
          timestamp: baseTime,
        ),
    last: last ??
        RoutePoint(
          lat: 15.4600,
          lon: 120.9600,
          imageUrl: '',
          timestamp: baseTime.add(const Duration(hours: 2)),
        ),
    hasFirstCall: hasFirstCall,
    hasLastCall: hasLastCall,
    checkpoints: checkpoints,
    transactions: transactions,
  );
}

void main() {
  group('Chronological stop interleaving & estimatedDistanceKm', () {
    test(
      'interleaves First Call -> CP1 -> CP2 -> Tx1 -> CP3 -> Tx2 -> Last Call strictly by timestamp and excludes manual/imported/no-GPS transactions',
      () {
        final t0 = DateTime(2026, 12, 15, 8, 25);
        final route = _makeSampleRoute(
          hasFirstCall: true,
          hasLastCall: true,
          first: RoutePoint(lat: 15.4500, lon: 120.9500, imageUrl: '', timestamp: t0),
          last: RoutePoint(
            lat: 15.4560,
            lon: 120.9560,
            imageUrl: '',
            timestamp: t0.add(const Duration(minutes: 60)),
          ),
          checkpoints: [
            RouteCheckpoint(
              lat: 15.4510,
              lon: 120.9510,
              timestamp: t0.add(const Duration(minutes: 1)),
            ),
            RouteCheckpoint(
              lat: 15.4520,
              lon: 120.9520,
              timestamp: t0.add(const Duration(minutes: 2)),
            ),
            RouteCheckpoint(
              lat: 15.4540,
              lon: 120.9540,
              timestamp: t0.add(const Duration(minutes: 20)),
            ),
          ],
          transactions: [
            _makeTx(
              id: 'tx1',
              lat: 15.4530,
              lon: 120.9530,
              capturedAt: t0.add(const Duration(minutes: 7)),
            ),
            _makeTx(
              id: 'tx2',
              lat: 15.4550,
              lon: 120.9550,
              capturedAt: t0.add(const Duration(minutes: 30)),
            ),
            // Excluded: manual transaction even if it has coordinates
            _makeTx(
              id: 'tx-manual',
              lat: 15.4599,
              lon: 120.9599,
              capturedAt: t0.add(const Duration(minutes: 10)),
              isManual: true,
            ),
            // Excluded: imported transaction
            _makeTx(
              id: 'tx-imported',
              lat: 15.4588,
              lon: 120.9588,
              capturedAt: t0.add(const Duration(minutes: 12)),
              isImported: true,
            ),
            // Excluded: missing GPS (0, 0)
            _makeTx(
              id: 'tx-nogps',
              lat: 0.0,
              lon: 0.0,
              capturedAt: t0.add(const Duration(minutes: 15)),
            ),
          ],
        );

        final stops = route.buildChronologicalStops();
        expect(
          stops.map((s) => s.kind).toList(),
          [
            RouteStopKind.firstCall,
            RouteStopKind.checkpoint,
            RouteStopKind.checkpoint,
            RouteStopKind.transaction,
            RouteStopKind.checkpoint,
            RouteStopKind.transaction,
            RouteStopKind.lastCall,
          ],
        );
        expect(stops.map((s) => s.lat).toList(), [
          15.4500,
          15.4510,
          15.4520,
          15.4530,
          15.4540,
          15.4550,
          15.4560,
        ]);

        // estimatedDistanceKm includes the GPS transaction detour cleanly.
        final routeWithoutTx = _makeSampleRoute(
          hasFirstCall: true,
          hasLastCall: false,
          first: RoutePoint(lat: 15.4500, lon: 120.9500, imageUrl: '', timestamp: t0),
          checkpoints: [
            RouteCheckpoint(
              lat: 15.4500,
              lon: 120.9520,
              timestamp: t0.add(const Duration(minutes: 20)),
            ),
          ],
        );
        final routeWithSideTx = _makeSampleRoute(
          hasFirstCall: true,
          hasLastCall: false,
          first: RoutePoint(lat: 15.4500, lon: 120.9500, imageUrl: '', timestamp: t0),
          checkpoints: [
            RouteCheckpoint(
              lat: 15.4500,
              lon: 120.9520,
              timestamp: t0.add(const Duration(minutes: 20)),
            ),
          ],
          transactions: [
            _makeTx(
              id: 'side-tx',
              lat: 15.4550,
              lon: 120.9510,
              capturedAt: t0.add(const Duration(minutes: 10)),
            ),
          ],
        );
        expect(
          routeWithSideTx.estimatedDistanceKm,
          greaterThan(routeWithoutTx.estimatedDistanceKm),
        );
      },
    );

    test(
      'never drops GPS transactions to indoor jitter filtering (<50m) or >200 checkpoint downsampling',
      () {
        final t0 = DateTime(2026, 12, 15, 8, 0);
        // 250 checkpoints + 1 transaction only 20m away from a checkpoint
        final checkpoints = List<RouteCheckpoint>.generate(250, (i) {
          return RouteCheckpoint(
            lat: 15.4500 + (i * 0.0005),
            lon: 120.9500,
            timestamp: t0.add(Duration(minutes: i + 1)),
          );
        });
        // Add a micro-jitter checkpoint 15m from checkpoint 2
        checkpoints.add(
          RouteCheckpoint(
            lat: 15.4500 + (2 * 0.0005) + 0.00012, // ~13m north
            lon: 120.9500,
            timestamp: t0.add(const Duration(minutes: 3, seconds: 10)),
          ),
        );
        // Transaction only ~22m from checkpoint 5
        final txLat = 15.4500 + (5 * 0.0005) + 0.0002;
        final tx = _makeTx(
          id: 'close-tx',
          lat: txLat,
          lon: 120.9500,
          capturedAt: t0.add(const Duration(minutes: 6, seconds: 30)),
        );

        final route = _makeSampleRoute(
          checkpoints: checkpoints,
          transactions: [tx],
        );

        final provider = RouteProvider(routingService: _FakeRoutingService());
        final anchors = provider.extractFilteredAnchors(route);

        expect(
          anchors.any((p) => (p.latitude - txLat).abs() < 0.000001),
          isTrue,
          reason: 'GPS-captured transaction must never be dropped',
        );
      },
    );
  });

  group('RoutingService shortest-road selection & OSRM parameters', () {
    test('selectShortestOsrmRoute picks minimum distance over faster index 0', () {
      const routes = [
        // Index 0: "fastest" highway loop (1800m)
        {
          'distance': 1800.0,
          'duration': 90.0,
          'geometry': {
            'coordinates': [
              [120.9500, 15.4500],
              [120.9450, 15.4550],
              [120.9520, 15.4520],
            ],
          },
        },
        // Index 1: shorter local road (320m)
        {
          'distance': 320.0,
          'duration': 110.0,
          'geometry': {
            'coordinates': [
              [120.9500, 15.4500],
              [120.9510, 15.4510],
              [120.9520, 15.4520],
            ],
          },
        },
      ];

      final picked = RoutingService.selectShortestOsrmRoute(routes);
      expect(picked, isNotNull);
      expect(picked!.distanceMeters, 320.0);
      expect(picked.points[1], const LatLng(15.4510, 120.9510));
    });

    test('parseOsrmBatchLegs extracts exact per-leg geometries from steps', () {
      const waypoints = [
        LatLng(15.4500, 120.9500),
        LatLng(15.4520, 120.9520),
        LatLng(15.4540, 120.9540),
      ];
      final routeObj = {
        'legs': [
          {
            'distance': 310.0,
            'steps': [
              {
                'geometry': {
                  'coordinates': [
                    [120.9500, 15.4500],
                    [120.9510, 15.4510],
                  ],
                },
              },
              {
                'geometry': {
                  'coordinates': [
                    [120.9510, 15.4510], // duplicate seam point
                    [120.9520, 15.4520],
                  ],
                },
              },
            ],
          },
          {
            'distance': 290.0,
            'steps': [
              {
                'geometry': {
                  'coordinates': [
                    [120.9520, 15.4520],
                    [120.9540, 15.4540],
                  ],
                },
              },
            ],
          },
        ],
      };

      final legs = RoutingService.parseOsrmBatchLegs(
        routeObj,
        waypoints: waypoints,
      );
      expect(legs, isNotNull);
      expect(legs!.length, 2);
      expect(legs[0].distanceMeters, 310.0);
      expect(legs[0].points.length, 3); // deduplicated boundary point
      expect(legs[1].distanceMeters, 290.0);
      expect(legs[1].points.length, 2);
    });

    test(
      'sends continue_straight=false & alternatives=true on pair calls and respects clearCache()',
      () async {
        final adapter = _FakeHttpClientAdapter((options) {
          return {
            'code': 'Ok',
            'routes': [
              {
                'distance': 900.0,
                'geometry': {
                  'coordinates': [
                    [120.9500, 15.4500],
                    [120.9480, 15.4510],
                    [120.9520, 15.4520],
                  ],
                },
              },
              {
                'distance': 280.0,
                'geometry': {
                  'coordinates': [
                    [120.9500, 15.4500],
                    [120.9520, 15.4520],
                  ],
                },
              },
            ],
          };
        });
        final dio = Dio()..httpClientAdapter = adapter;
        final service = RoutingService.forTesting(dio: dio);

        const a = LatLng(15.4500, 120.9500);
        const b = LatLng(15.4520, 120.9520);

        final first = await service.getShortestDrivingLeg(a, b);
        expect(first.distanceMeters, 280.0);
        expect(adapter.requests.length, 1);
        expect(
          adapter.requests.first.uri.queryParameters['continue_straight'],
          'false',
        );
        expect(
          adapter.requests.first.uri.queryParameters['alternatives'],
          'true',
        );

        // Cached second call should not hit HTTP.
        await service.getShortestDrivingLeg(a, b);
        expect(adapter.requests.length, 1);

        // After clearCache(), must re-fetch!
        service.clearCache();
        await service.getShortestDrivingLeg(a, b);
        expect(adapter.requests.length, 2);
      },
    );
  });

  group('RouteProvider per-leg shortest refinement, recovery & focused realign', () {
    test(
      'refines longer batched leg with shorter 2-point alternative and recovers sharp detour via non-one-way fallback',
      () async {
        final t0 = DateTime(2026, 12, 15, 8, 25);
        const p0 = LatLng(15.4500, 120.9500);
        const p1 = LatLng(15.4520, 120.9500); // ~222m north
        const p2 = LatLng(15.4540, 120.9500); // ~222m north

        final route = _makeSampleRoute(
          first: RoutePoint(lat: p0.latitude, lon: p0.longitude, imageUrl: '', timestamp: t0),
          checkpoints: [
            RouteCheckpoint(
              lat: p1.latitude,
              lon: p1.longitude,
              timestamp: t0.add(const Duration(minutes: 5)),
            ),
            RouteCheckpoint(
              lat: p2.latitude,
              lon: p2.longitude,
              timestamp: t0.add(const Duration(minutes: 10)),
            ),
          ],
        );

        final fakeRouting = _FakeRoutingService(
          batchHandler: (waypoints) async => [
            // Leg 0: batched driving took a 500m route (222m straight -> triggers shorter alternative check)
            const RoadLegResult(
              points: [p0, LatLng(15.4510, 120.9520), p1],
              distanceMeters: 500.0,
            ),
            // Leg 1: batched driving took a huge 1400m loop (sharp detour > 222*2.5+150 = 705m!)
            const RoadLegResult(
              points: [p1, LatLng(15.4530, 120.9450), p2],
              distanceMeters: 1400.0,
            ),
          ],
          pairHandler: (start, end) async {
            if (start == p0 && end == p1) {
              // Shorter driving alternative exists (240m)!
              return const RoadLegResult(
                points: [p0, LatLng(15.4510, 120.9502), p1],
                distanceMeters: 240.0,
              );
            }
            // Driving still loops 1400m on leg 1 due to one-way tag
            return const RoadLegResult(
              points: [p1, LatLng(15.4530, 120.9450), p2],
              distanceMeters: 1400.0,
            );
          },
          fallbackHandler: (start, end, {maxAcceptableMeters}) async {
            // Non-one-way road recovery finds the direct 235m street!
            return const RoadLegResult(
              points: [p1, LatLng(15.4530, 120.9501), p2],
              distanceMeters: 235.0,
            );
          },
        );

        final provider = RouteProvider(routingService: fakeRouting);
        provider.setRoutesForTesting([route]);

        final result = await provider.realignRoutesToRoads();
        expect(result.fallbackRoutes, 0);
        expect(provider.isApproximate(route.routeId), isFalse);
        expect(fakeRouting.clearCacheCalls, 1);
        expect(fakeRouting.fallbackCalls, 1);

        final segments = provider.routePolylines[route.routeId]!;
        expect(segments.length, 1);
        expect(segments.first.isApproximate, isFalse);
        // Verify both shorter alternative midpoint and recovered road midpoint are used!
        expect(segments.first.points, contains(const LatLng(15.4510, 120.9502)));
        expect(segments.first.points, contains(const LatLng(15.4530, 120.9501)));
      },
    );

    test(
      'emits dotted fallback for ONLY an unmapped disconnected leg while keeping surrounding legs solid and badge as Road',
      () async {
        final t0 = DateTime(2026, 12, 15, 8, 25);
        const p0 = LatLng(15.4500, 120.9500);
        const p1 = LatLng(15.4520, 120.9500);
        const p2 = LatLng(15.4540, 120.9500);
        const p3 = LatLng(15.4560, 120.9500);

        final route = _makeSampleRoute(
          first: RoutePoint(lat: p0.latitude, lon: p0.longitude, imageUrl: '', timestamp: t0),
          checkpoints: [
            RouteCheckpoint(lat: p1.latitude, lon: p1.longitude, timestamp: t0.add(const Duration(minutes: 5))),
            RouteCheckpoint(lat: p2.latitude, lon: p2.longitude, timestamp: t0.add(const Duration(minutes: 10))),
            RouteCheckpoint(lat: p3.latitude, lon: p3.longitude, timestamp: t0.add(const Duration(minutes: 15))),
          ],
        );

        final fakeRouting = _FakeRoutingService(
          batchHandler: (waypoints) async => [
            const RoadLegResult(points: [p0, p1], distanceMeters: 230.0),
            // Middle leg has a broken OSM junction forcing a 2000m loop
            const RoadLegResult(points: [p1, LatLng(15.4530, 120.9400), p2], distanceMeters: 2000.0),
            const RoadLegResult(points: [p2, p3], distanceMeters: 230.0),
          ],
          pairHandler: (start, end) async =>
              const RoadLegResult(points: [p1, LatLng(15.4530, 120.9400), p2], distanceMeters: 2000.0),
          // Even bike/foot recovery still detours 1800m (truly unmapped private alley)
          fallbackHandler: (start, end, {maxAcceptableMeters}) async =>
              const RoadLegResult(points: [p1, LatLng(15.4530, 120.9410), p2], distanceMeters: 1800.0),
        );

        final provider = RouteProvider(routingService: fakeRouting);
        provider.setRoutesForTesting([route]);

        final result = await provider.realignRoutesToRoads();
        expect(result.fallbackRoutes, 0);
        expect(
          provider.isApproximate(route.routeId),
          isFalse,
          reason: 'Badge stays Road when overall road snapping succeeded',
        );

        final segments = provider.routePolylines[route.routeId]!;
        expect(segments.length, 3);
        expect(segments[0].isApproximate, isFalse); // p0 -> p1 solid
        expect(segments[1].isApproximate, isTrue); // p1 -> p2 dotted
        expect(segments[2].isApproximate, isFalse); // p2 -> p3 solid
      },
    );

    test(
      'realignRoutesToRoads(routeId: focused) only re-aligns the focused salesman route',
      () async {
        final t0 = DateTime(2026, 12, 15, 8, 25);
        final r1 = _makeSampleRoute(
          routeId: 'route-focused',
          salesmanId: 'sm-1',
          checkpoints: [
            RouteCheckpoint(
              lat: 15.4520,
              lon: 120.9500,
              timestamp: t0.add(const Duration(minutes: 5)),
            ),
          ],
        );
        final r2 = _makeSampleRoute(
          routeId: 'route-other',
          salesmanId: 'sm-2',
          checkpoints: [
            RouteCheckpoint(
              lat: 15.4620,
              lon: 120.9600,
              timestamp: t0.add(const Duration(minutes: 5)),
            ),
          ],
        );

        final fakeRouting = _FakeRoutingService(
          pairHandler: (start, end) async => RoadLegResult(
            points: [start, end],
            distanceMeters: RoutingService.haversineMeters(start, end),
          ),
        );

        final provider = RouteProvider(routingService: fakeRouting);
        provider.setRoutesForTesting([r1, r2]);

        final result = await provider.realignRoutesToRoads(
          routeId: 'route-focused',
        );
        expect(result.isSingleRoute, isTrue);
        expect(result.totalRoutes, 1);
        expect(result.roadAlignedRoutes, 1);
        expect(fakeRouting.clearCacheCalls, 1);
        expect(fakeRouting.pairCalls, 1);
        expect(provider.isApproximate('route-focused'), isFalse);
        // Untouched route remains in its seeded approximate state
        expect(provider.isApproximate('route-other'), isTrue);
      },
    );
  });
}

