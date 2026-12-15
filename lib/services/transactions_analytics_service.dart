import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/customer_masterdata_model.dart';
import 'package:compact_sales_monitoring/models/geo_hierarchy_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/ph_address_parser.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';

/// Indicates how a transaction's City/Barangay was resolved in BI Analytics.
enum AnalyticsGeoSource {
  /// Matched directly against uploaded Customer Reference Data.
  customerRef,

  /// Parsed against uploaded Geo Hierarchy Data (manual / unlisted customer).
  geoRef,

  /// Fallback built-in Philippine address heuristic parser.
  parsed,
}

/// A geo-located transaction pin plotted on the BI Map Analysis panel.
class AnalyticsTransactionPin {
  final RouteTransaction transaction;
  final String salesmanId;
  final String salesmanName;
  final String city;
  final String barangay;
  final String barangayKey;

  const AnalyticsTransactionPin({
    required this.transaction,
    required this.salesmanId,
    required this.salesmanName,
    required this.city,
    required this.barangay,
    required this.barangayKey,
  });

  double get lat => transaction.lat;
  double get lon => transaction.lon;
}

/// Aggregated City sales & call performance ranking (with nested Barangays & Customers).
class AnalyticsCityStat {
  final String city;
  final String province;
  final double totalSales;
  final int productiveCalls;
  final int invoiceCount;
  final List<AnalyticsBarangayHotspot> barangays;
  final List<AnalyticsCustomerStat> customers;

  const AnalyticsCityStat({
    required this.city,
    this.province = '',
    required this.totalSales,
    required this.productiveCalls,
    required this.invoiceCount,
    this.barangays = const [],
    this.customers = const [],
  });
}

/// Aggregated Barangay hotspot metrics and centroid for Map Analysis.
class AnalyticsBarangayHotspot {
  final String barangayKey;
  final String barangay;
  final String city;
  final String province;
  final double totalSales;
  final int productiveCalls;
  final int invoiceCount;
  final double? centroidLat;
  final double? centroidLon;
  final int geoPinCount;
  final List<AnalyticsCustomerStat> topCustomers;
  final List<AnalyticsCustomerStat> customers;
  final int salesRank; // 1 = highest sales
  final int prodCallsRank; // 1 = highest productive calls

  const AnalyticsBarangayHotspot({
    required this.barangayKey,
    required this.barangay,
    required this.city,
    this.province = '',
    required this.totalSales,
    required this.productiveCalls,
    required this.invoiceCount,
    this.centroidLat,
    this.centroidLon,
    required this.geoPinCount,
    required this.topCustomers,
    this.customers = const [],
    required this.salesRank,
    required this.prodCallsRank,
  });

  bool get hasCentroid => centroidLat != null && centroidLon != null;
  String get displayLabel => city == 'Unspecified'
      ? barangay
      : (barangay == 'Unspecified' ? city : '$barangay, $city');
}

/// Aggregated Customer performance ranking.
class AnalyticsCustomerStat {
  final String customerCode;
  final String customerName;
  final String city;
  final String barangay;
  final String province;
  final String tin;
  final double totalSales;
  final int invoiceCount;
  final int productiveCalls;
  final List<String> salesmanNames;
  final AnalyticsGeoSource geoSource;

  const AnalyticsCustomerStat({
    this.customerCode = '',
    required this.customerName,
    required this.city,
    required this.barangay,
    this.province = '',
    this.tin = '',
    required this.totalSales,
    required this.invoiceCount,
    this.productiveCalls = 0,
    this.salesmanNames = const [],
    this.geoSource = AnalyticsGeoSource.parsed,
  });
}

/// Single day cell inside the 7-day (Sun–Sat) bottom BI grids.
class AnalyticsDayCell {
  final DateTime date;
  final String dateKey; // YYYY-MM-DD
  final bool isFuture;
  final bool hasFirstCall;
  final bool hasLastCall;
  final DateTime? firstCallTime;
  final DateTime? lastCallTime;
  final double actualStt;
  final double targetStt;
  final int actualProdCalls;
  final int targetProdCalls;
  final int invoiceCount;

  const AnalyticsDayCell({
    required this.date,
    required this.dateKey,
    required this.isFuture,
    required this.hasFirstCall,
    required this.hasLastCall,
    this.firstCallTime,
    this.lastCallTime,
    required this.actualStt,
    required this.targetStt,
    required this.actualProdCalls,
    required this.targetProdCalls,
    required this.invoiceCount,
  });

  double? get sttAchievementPct =>
      targetStt > 0 ? (actualStt / targetStt) * 100.0 : null;

  double? get prodCallsAchievementPct =>
      targetProdCalls > 0 ? (actualProdCalls / targetProdCalls) * 100.0 : null;
}

/// One salesman's full Sun–Sat row for the bottom 3 weekly BI grids.
class AnalyticsSalesmanWeekRow {
  final AppUser salesman;
  final String salesmanLabel;
  final List<AnalyticsDayCell> days; // length 7 (Sun..Sat)
  final int completedCallDays;
  final double totalActualStt;
  final double totalTargetStt;
  final int totalActualProdCalls;
  final int totalTargetProdCalls;
  final int totalInvoices;

  const AnalyticsSalesmanWeekRow({
    required this.salesman,
    required this.salesmanLabel,
    required this.days,
    required this.completedCallDays,
    required this.totalActualStt,
    required this.totalTargetStt,
    required this.totalActualProdCalls,
    required this.totalTargetProdCalls,
    required this.totalInvoices,
  });

  double? get weeklySttPct =>
      totalTargetStt > 0 ? (totalActualStt / totalTargetStt) * 100.0 : null;

  double? get weeklyProdCallsPct => totalTargetProdCalls > 0
      ? (totalActualProdCalls / totalTargetProdCalls) * 100.0
      : null;
}

/// Complete BI Analytics snapshot for a selected scope (1 salesman, 1 team, or
/// all covered salesmen) and 7-day week (Sun..Sat).
class TransactionsAnalyticsSnapshot {
  final List<DateTime> weekDays;
  final String scopeTitle;
  final String scopeSubtitle;
  final int salesmenCount;

  // Left 2x3 KPIs
  final double totalWeeklySales;
  final double averageDailySales;
  final int totalWeeklyCustomers;
  final double averageDailyCustomers;
  final int activeSellingDays;
  /// Effective working-day denominator (capped at 6 working days per week).
  int get effectiveWorkingDays =>
      activeSellingDays.clamp(0, TransactionsAnalyticsService.maxWorkingDaysPerWeek);
  final int totalSiBookletsUsed;
  final int totalSiPagesUsed;
  final int assignedSiPages;
  final int voidedSiPages;
  final int totalInvoices;
  final double totalCs;
  final double totalSc;
  final double totalPc;

  // Right 2x3 Highlights + full rankings
  final AnalyticsCityStat? highestCity;
  final AnalyticsBarangayHotspot? highestBarangay;
  final AnalyticsCustomerStat? highestCustomer;
  final List<AnalyticsCityStat> cityRankings;
  final List<AnalyticsBarangayHotspot> barangayHotspots;
  final List<AnalyticsCustomerStat> customerRankings;

  // Map pins
  final List<AnalyticsTransactionPin> geoPins;

  // Bottom 3 Weekly Grids
  final List<AnalyticsSalesmanWeekRow> salesmanRows;
  final List<AnalyticsDayCell> dailyTotals;
  final double grandActualStt;
  final double grandTargetStt;
  final int grandActualProdCalls;
  final int grandTargetProdCalls;

  /// `true` when this snapshot represents a single selected date (Daily mode).
  bool get isSingleDay => weekDays.length == 1;

  double? get grandSttPct =>
      grandTargetStt > 0 ? (grandActualStt / grandTargetStt) * 100.0 : null;

  double? get grandProdCallsPct => grandTargetProdCalls > 0
      ? (grandActualProdCalls / grandTargetProdCalls) * 100.0
      : null;

  int get activeSalesmenWithActivity => salesmanRows
      .where(
        (r) =>
            r.totalActualStt > 0 ||
            r.totalActualProdCalls > 0 ||
            r.totalInvoices > 0,
      )
      .length;

  double get averageSalesPerSalesman {
    final denom = activeSalesmenWithActivity > 0
        ? activeSalesmenWithActivity
        : salesmenCount;
    return denom > 0 ? totalWeeklySales / denom : 0.0;
  }

  double get averageCallsPerSalesman {
    final denom = activeSalesmenWithActivity > 0
        ? activeSalesmenWithActivity
        : salesmenCount;
    return denom > 0 ? totalWeeklyCustomers / denom : 0.0;
  }

  const TransactionsAnalyticsSnapshot({
    required this.weekDays,
    required this.scopeTitle,
    required this.scopeSubtitle,
    required this.salesmenCount,
    required this.totalWeeklySales,
    required this.averageDailySales,
    required this.totalWeeklyCustomers,
    required this.averageDailyCustomers,
    required this.activeSellingDays,
    required this.totalSiBookletsUsed,
    required this.totalSiPagesUsed,
    required this.assignedSiPages,
    required this.voidedSiPages,
    required this.totalInvoices,
    required this.totalCs,
    required this.totalSc,
    required this.totalPc,
    this.highestCity,
    this.highestBarangay,
    this.highestCustomer,
    required this.cityRankings,
    required this.barangayHotspots,
    required this.customerRankings,
    required this.geoPins,
    required this.salesmanRows,
    required this.dailyTotals,
    required this.grandActualStt,
    required this.grandTargetStt,
    required this.grandActualProdCalls,
    required this.grandTargetProdCalls,
  });
}

/// Pure week-calendar helpers (matching Calls View) and BI Analytics aggregator.
class TransactionsAnalyticsService {
  /// Standard maximum working days per week (Mon–Sat = 6). Sunday overtime still
  /// appears in the Sun–Sat grids, but completed-day targets and daily averages
  /// are capped at 6 working days.
  static const int maxWorkingDaysPerWeek = 6;

  static final DateFormat _dateKeyFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _shortDayFmt = DateFormat('MMM d');

  /// Sunday starting Week 1 of [month] (first day of month minus its Sunday offset).
  static DateTime firstWeekSunday(DateTime month) {
    final firstDay = DateTime(month.year, month.month, 1);
    final sundayOffset = firstDay.weekday % 7; // Sun=0, Mon=1, ..., Sat=6
    return firstDay.subtract(Duration(days: sundayOffset));
  }

  /// Total Sunday..Saturday weeks overlapping [month].
  static int weeksInMonth(DateTime month) {
    final firstDay = DateTime(month.year, month.month, 1);
    final daysInMonth = DateUtils.getDaysInMonth(month.year, month.month);
    final sundayOffset = firstDay.weekday % 7;
    return ((daysInMonth + sundayOffset - 1) ~/ 7) + 1;
  }

  /// 1-based week index in [month] containing [date].
  static int weekIndexForDate(DateTime date, DateTime month) {
    final firstDay = DateTime(month.year, month.month, 1);
    final sundayOffset = firstDay.weekday % 7;
    final week = ((date.day + sundayOffset - 1) ~/ 7) + 1;
    return week.clamp(1, weeksInMonth(month));
  }

  /// Returns the 7 consecutive calendar dates (Sun..Sat) for [month] & [week].
  static List<DateTime> daysInSelectedWeek(DateTime month, int week) {
    final sunday = firstWeekSunday(month).add(Duration(days: (week - 1) * 7));
    return List.generate(
      7,
      (i) => DateTime(sunday.year, sunday.month, sunday.day + i),
    );
  }

  /// Month options for dropdown (last 12 months through current/selected month).
  static List<DateTime> monthOptions(DateTime selectedMonth) {
    final now = DateTime.now();
    final currentMonth = DateTime(now.year, now.month, 1);
    final selectedNorm = DateTime(selectedMonth.year, selectedMonth.month, 1);
    final latestMonth =
        currentMonth.isAfter(selectedNorm) ? currentMonth : selectedNorm;

    final months = <DateTime>[];
    for (int i = 11; i >= 0; i--) {
      months.add(DateTime(latestMonth.year, latestMonth.month - i, 1));
    }
    if (!months.any(
      (m) => m.year == selectedNorm.year && m.month == selectedNorm.month,
    )) {
      months.add(selectedNorm);
      months.sort();
    }
    return months;
  }

  /// Human-readable week dropdown label, e.g. `Week 1 (Nov 29 - Dec 5)`.
  static String formatWeekLabel(DateTime month, int week) {
    final days = daysInSelectedWeek(month, week);
    return 'Week $week (${_shortDayFmt.format(days.first)} - ${_shortDayFmt.format(days.last)})';
  }

  /// Human-readable single-day period label, e.g. `Tue, Dec 15, 2026`.
  static String formatSingleDayLabel(DateTime date) {
    return DateFormat('EEE, MMM d, yyyy').format(date);
  }

  static String _salesmanDisplayName(AppUser u) {
    final n = u.name?.trim();
    return (n != null && n.isNotEmpty) ? n : u.email;
  }

  static String _normalizeCustomerKey(RouteTransaction tx) {
    final code = tx.customerCode.trim().toUpperCase();
    if (code.isNotEmpty && code != 'NEW') return 'CODE:$code';
    final name = tx.customerName.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
    return 'NAME:$name';
  }

  /// Aggregates weekly KPIs, City/Barangay/Customer rankings, map pins &
  /// hotspots, and bottom Sun–Sat grids cleanly from in-memory data.
  static TransactionsAnalyticsSnapshot compute({
    required List<AppUser> salesmen,
    required List<DateTime> weekDays,
    required List<SalesRoute> routes,
    required List<AgileTarget> targets,
    CompanySiRegistry? bookletRegistry,
    CustomerMasterdata? customerMasterdata,
    GeoHierarchyData? geoHierarchy,
    bool preserveSalesmenOrder = false,
    required String scopeTitle,
    required String scopeSubtitle,
    DateTime? referenceToday,
  }) {
    final customerLookup =
        (customerMasterdata != null && customerMasterdata.isNotEmpty)
            ? customerMasterdata.buildLookup()
            : null;
    final geoLookup =
        (geoHierarchy != null && geoHierarchy.isNotEmpty)
            ? geoHierarchy.buildLookup()
            : null;
    final today = referenceToday ?? DateTime.now();
    final todayOnly = DateTime(today.year, today.month, today.day);
    final weekDateKeys = weekDays.map(_dateKeyFmt.format).toList();
    final weekDateSet = weekDateKeys.toSet();
    final salesmanById = {for (final s in salesmen) s.uid: s};
    final scopeSalesmanIds = salesmanById.keys.toSet();

    // Index routes by (salesmanId, date)
    final routesBySalesmanDate = <String, List<SalesRoute>>{};
    for (final r in routes) {
      if (!scopeSalesmanIds.contains(r.salesmanId)) continue;
      if (!weekDateSet.contains(r.date)) continue;
      routesBySalesmanDate
          .putIfAbsent('${r.salesmanId}|${r.date}', () => <SalesRoute>[])
          .add(r);
    }

    // Index agile targets by (salesmanId, date)
    final targetsBySalesmanDate = <String, AgileTarget>{};
    for (final t in targets) {
      if (!scopeSalesmanIds.contains(t.salesmanId)) continue;
      if (!weekDateSet.contains(t.date)) continue;
      targetsBySalesmanDate['${t.salesmanId}|${t.date}'] = t;
    }

    // Index company booklet entries per salesman for instant booklet matching
    final registryBySalesman = <String, List<SiRegistryEntry>>{};
    if (bookletRegistry != null) {
      for (final entry in bookletRegistry.entries.values) {
        if (scopeSalesmanIds.contains(entry.salesmanId)) {
          registryBySalesman
              .putIfAbsent(entry.salesmanId, () => <SiRegistryEntry>[])
              .add(entry);
        }
      }
    }

    double totalWeeklySales = 0.0;
    int totalWeeklyCustomers = 0;
    int totalInvoices = 0;
    double totalCs = 0.0;
    double totalSc = 0.0;
    double totalPc = 0.0;
    int assignedSiPages = 0;
    int voidedSiPages = 0;
    final activeSellingDateKeys = <String>{};
    final usedBookletIds = <String>{};
    final geoPins = <AnalyticsTransactionPin>[];

    // Aggregation accumulators
    final citySales = <String, double>{};
    final cityDisplay = <String, String>{};
    final cityProvinceMap = <String, String>{};
    final cityInvoices = <String, int>{};
    final cityDailyCustomerKeys = <String, Set<String>>{};
    final cityCustomerMap = <String, Map<String, _CustomerAccum>>{};

    final brgySales = <String, double>{};
    final brgyNameMap = <String, String>{};
    final brgyCityMap = <String, String>{};
    final brgyCityKeyMap = <String, String>{};
    final brgyProvinceMap = <String, String>{};
    final brgyInvoices = <String, int>{};
    final brgyDailyCustomerKeys = <String, Set<String>>{};
    final brgyLatSum = <String, double>{};
    final brgyLonSum = <String, double>{};
    final brgyPinCount = <String, int>{};
    final brgyCustomerSales = <String, Map<String, _CustomerAccum>>{};

    final globalCustomers = <String, _CustomerAccum>{};

    // Helper: resolves canonical City, Barangay, Province, and Customer metadata
    // using priority: Customer Reference -> Geo Hierarchy -> PhAddressParser.
    ({
      String city,
      String cityKey,
      String barangay,
      String barangayKey,
      String province,
      String customerCode,
      String customerName,
      String tin,
      AnalyticsGeoSource source,
    }) resolveTransactionGeo(RouteTransaction tx) {
      final rawName = tx.customerName.trim().isEmpty
          ? 'Unknown Customer'
          : tx.customerName.trim();
      final rawCode = tx.customerCode.trim();
      final rawTin = (tx.tin ?? '').trim();

      String city = '';
      String barangay = '';
      String province = '';
      String resolvedCode = rawCode;
      String resolvedName = rawName;
      String resolvedTin = rawTin;
      AnalyticsGeoSource source = AnalyticsGeoSource.parsed;

      // 1. Existing Customer lookup (Customer Reference Data)
      final ref = customerLookup?.find(
        customerCode: rawCode,
        customerName: rawName,
      );
      if (ref != null) {
        source = AnalyticsGeoSource.customerRef;
        if (resolvedCode.isEmpty && ref.customerCode.isNotEmpty) {
          resolvedCode = ref.customerCode;
        }
        if (ref.customerName.isNotEmpty) {
          resolvedName = ref.customerName;
        }
        if (resolvedTin.isEmpty && ref.tin.isNotEmpty) {
          resolvedTin = ref.tin;
        }
        city = ref.city.trim();
        barangay = ref.barangay.trim();
        province = ref.province.trim();

        // Canonicalize against Geo Hierarchy if uploaded for 100% uniformity
        if (geoLookup != null && (city.isNotEmpty || barangay.isNotEmpty)) {
          final canon = geoLookup.canonicalize(
            barangay: barangay,
            city: city,
            province: province,
          );
          if (canon != null) {
            if (canon.city.isNotEmpty) city = canon.city;
            if (canon.barangay.isNotEmpty) barangay = canon.barangay;
            if (canon.province.isNotEmpty) province = canon.province;
          }
        }

        // Fill missing city/brgy from reference address or tx address if blank
        if (city.isEmpty || barangay.isEmpty) {
          final fallbackAddr =
              ref.address.trim().isNotEmpty ? ref.address : tx.address;
          final geoRes = geoLookup?.resolveAddress(fallbackAddr);
          if (geoRes != null) {
            if (city.isEmpty && geoRes.city.isNotEmpty) city = geoRes.city;
            if (barangay.isEmpty && geoRes.barangay.isNotEmpty) {
              barangay = geoRes.barangay;
            }
            if (province.isEmpty && geoRes.province.isNotEmpty) {
              province = geoRes.province;
            }
          }
        }
      } else if (geoLookup != null) {
        // 2. Manual / unlisted customer: parse against Geo Hierarchy Data
        final geoRes = geoLookup.resolveAddress(tx.address);
        if (geoRes != null) {
          source = AnalyticsGeoSource.geoRef;
          city = geoRes.city;
          barangay = geoRes.barangay;
          province = geoRes.province;
        }
      }

      // 3. Fallback built-in PhAddressParser for any unresolved city/barangay
      if (city.isEmpty || barangay.isEmpty || barangay == 'Unspecified') {
        final parsed = PhAddressParser.parse(tx.address);
        if (city.isEmpty) city = parsed.city;
        if (barangay.isEmpty || barangay == 'Unspecified') {
          barangay = parsed.barangay;
        }
        // Final canonicalization pass against Geo Hierarchy if we just found city/brgy
        if (geoLookup != null &&
            city != 'Unspecified' &&
            barangay != 'Unspecified') {
          final canon = geoLookup.canonicalize(
            barangay: barangay,
            city: city,
            province: province,
          );
          if (canon != null) {
            if (canon.city.isNotEmpty) city = canon.city;
            if (canon.barangay.isNotEmpty) barangay = canon.barangay;
            if (canon.province.isNotEmpty) province = canon.province;
          }
        }
      }

      if (city.trim().isEmpty) city = 'Unspecified';
      if (barangay.trim().isEmpty) barangay = 'Unspecified';

      final cKey = city == 'Unspecified'
          ? 'unspecified'
          : normalizeGeoToken(city).toLowerCase();
      final bNorm = barangay == 'Unspecified'
          ? 'unspecified'
          : normalizeGeoToken(barangay).toLowerCase();
      final bKey = '$cKey|$bNorm';

      return (
        city: city,
        cityKey: cKey,
        barangay: barangay,
        barangayKey: bKey,
        province: province,
        customerCode: resolvedCode,
        customerName: resolvedName,
        tin: resolvedTin,
        source: source,
      );
    }

    // Helper to match an SI numeric value to a booklet ID in registry
    void recordBookletForSi(String salesmanId, String? rawSi, {String? explicitBookletId}) {
      if (explicitBookletId != null && explicitBookletId.trim().isNotEmpty) {
        usedBookletIds.add(explicitBookletId.trim());
        return;
      }
      final numeric = int.tryParse(rawSi?.trim() ?? '');
      if (numeric == null) return;
      final list = registryBySalesman[salesmanId];
      if (list == null) return;
      for (final entry in list) {
        if (numeric >= entry.startNumber && numeric <= entry.endNumber) {
          usedBookletIds.add(entry.bookletId);
          return;
        }
      }
    }

    // Build per-salesman 7-day rows
    final sortedSalesmen = preserveSalesmenOrder
        ? List<AppUser>.from(salesmen)
        : (List<AppUser>.from(salesmen)
          ..sort(
            (a, b) => _salesmanDisplayName(a)
                .toLowerCase()
                .compareTo(_salesmanDisplayName(b).toLowerCase()),
          ));

    final salesmanRows = <AnalyticsSalesmanWeekRow>[];

    for (final salesman in sortedSalesmen) {
      final sName = _salesmanDisplayName(salesman);
      final dayCells = <AnalyticsDayCell>[];
      var sCompletedDays = 0;
      var sTotalActualStt = 0.0;
      var sTotalTargetStt = 0.0;
      var sTotalActualProd = 0;
      var sTotalTargetProd = 0;
      var sTotalInvoices = 0;

      for (var di = 0; di < weekDays.length; di++) {
        final day = weekDays[di];
        final dateKey = weekDateKeys[di];
        final isFuture = DateTime(day.year, day.month, day.day).isAfter(todayOnly);
        final key = '${salesman.uid}|$dateKey';
        final dayRoutes = routesBySalesmanDate[key] ?? const [];
        final target = targetsBySalesmanDate[key];

        var hasFirst = false;
        var hasLast = false;
        DateTime? firstTime;
        DateTime? lastTime;
        final rawDayTxs = <RouteTransaction>[];

        for (final r in dayRoutes) {
          if (r.hasFirstCall) {
            hasFirst = true;
            if (firstTime == null || r.first.timestamp.isBefore(firstTime)) {
              firstTime = r.first.timestamp;
            }
          }
          if (r.hasLastCall) {
            hasLast = true;
            if (lastTime == null || r.last.timestamp.isAfter(lastTime)) {
              lastTime = r.last.timestamp;
            }
          }
          rawDayTxs.addAll(r.transactions);
        }

        final dayTxs = RouteTransaction.deduplicate(rawDayTxs);

        if (hasFirst && hasLast) sCompletedDays++;

        var daySales = 0.0;
        final dayUniqueCustomers = <String>{};

        for (final tx in dayTxs) {
          daySales += tx.totalAmount;
          totalWeeklySales += tx.totalAmount;
          totalInvoices++;
          totalCs += tx.csQty;
          totalSc += tx.scQty;
          totalPc += tx.pcQty;
          activeSellingDateKeys.add(dateKey);

          final custKey = _normalizeCustomerKey(tx);
          dayUniqueCustomers.add(custKey);

          // SI pages used (assigned + voided) & distinct booklets
          for (final si in tx.pageSiNumbers) {
            if (si != null && si.trim().isNotEmpty) {
              assignedSiPages++;
              recordBookletForSi(salesman.uid, si);
            }
          }
          for (final v in tx.voidedSiEntries) {
            if (v.siNumber.trim().isNotEmpty) {
              voidedSiPages++;
              recordBookletForSi(
                salesman.uid,
                v.siNumber,
                explicitBookletId: v.bookletId,
              );
            }
          }

          // Resolve City, Barangay, Province & Customer metadata
          final resolved = resolveTransactionGeo(tx);
          final dailyCustToken = '${salesman.uid}|$dateKey|$custKey';

          citySales[resolved.cityKey] =
              (citySales[resolved.cityKey] ?? 0.0) + tx.totalAmount;
          cityDisplay[resolved.cityKey] = resolved.city;
          if (resolved.province.isNotEmpty) {
            cityProvinceMap[resolved.cityKey] = resolved.province;
          }
          cityInvoices[resolved.cityKey] =
              (cityInvoices[resolved.cityKey] ?? 0) + 1;
          cityDailyCustomerKeys
              .putIfAbsent(resolved.cityKey, () => <String>{})
              .add(dailyCustToken);

          final bKey = resolved.barangayKey;
          brgySales[bKey] = (brgySales[bKey] ?? 0.0) + tx.totalAmount;
          brgyNameMap[bKey] = resolved.barangay;
          brgyCityMap[bKey] = resolved.city;
          brgyCityKeyMap[bKey] = resolved.cityKey;
          if (resolved.province.isNotEmpty) {
            brgyProvinceMap[bKey] = resolved.province;
          }
          brgyInvoices[bKey] = (brgyInvoices[bKey] ?? 0) + 1;
          brgyDailyCustomerKeys
              .putIfAbsent(bKey, () => <String>{})
              .add(dailyCustToken);

          if (tx.hasValidLocation) {
            brgyLatSum[bKey] = (brgyLatSum[bKey] ?? 0.0) + tx.lat;
            brgyLonSum[bKey] = (brgyLonSum[bKey] ?? 0.0) + tx.lon;
            brgyPinCount[bKey] = (brgyPinCount[bKey] ?? 0) + 1;
            geoPins.add(
              AnalyticsTransactionPin(
                transaction: tx,
                salesmanId: salesman.uid,
                salesmanName: sName,
                city: resolved.city,
                barangay: resolved.barangay,
                barangayKey: bKey,
              ),
            );
          }

          void accumulateCustomer(
            Map<String, _CustomerAccum> bucket,
            String key,
          ) {
            final acc = bucket.putIfAbsent(
              key,
              () => _CustomerAccum(
                code: resolved.customerCode,
                name: resolved.customerName,
                city: resolved.city,
                barangay: resolved.barangay,
                province: resolved.province,
                tin: resolved.tin,
                geoSource: resolved.source,
              ),
            );
            acc.totalSales += tx.totalAmount;
            acc.invoiceCount++;
            acc.dailyCallTokens.add(dailyCustToken);
            acc.salesmanNames.add(sName);
          }

          accumulateCustomer(globalCustomers, custKey);
          accumulateCustomer(
            cityCustomerMap.putIfAbsent(
              resolved.cityKey,
              () => <String, _CustomerAccum>{},
            ),
            custKey,
          );
          accumulateCustomer(
            brgyCustomerSales.putIfAbsent(
              bKey,
              () => <String, _CustomerAccum>{},
            ),
            custKey,
          );
        }

        final actualProd = dayUniqueCustomers.length;
        final targetStt = target?.sttTarget ?? 0.0;
        final targetProd = target?.productiveCallsTarget ?? 0;

        totalWeeklyCustomers += actualProd;
        sTotalActualStt += daySales;
        sTotalTargetStt += targetStt;
        sTotalActualProd += actualProd;
        sTotalTargetProd += targetProd;
        sTotalInvoices += dayTxs.length;

        dayCells.add(
          AnalyticsDayCell(
            date: day,
            dateKey: dateKey,
            isFuture: isFuture,
            hasFirstCall: hasFirst,
            hasLastCall: hasLast,
            firstCallTime: firstTime,
            lastCallTime: lastTime,
            actualStt: InvoicePaginator.round2(daySales),
            targetStt: InvoicePaginator.round2(targetStt),
            actualProdCalls: actualProd,
            targetProdCalls: targetProd,
            invoiceCount: dayTxs.length,
          ),
        );
      }

      salesmanRows.add(
        AnalyticsSalesmanWeekRow(
          salesman: salesman,
          salesmanLabel: sName,
          days: List.unmodifiable(dayCells),
          completedCallDays: sCompletedDays,
          totalActualStt: InvoicePaginator.round2(sTotalActualStt),
          totalTargetStt: InvoicePaginator.round2(sTotalTargetStt),
          totalActualProdCalls: sTotalActualProd,
          totalTargetProdCalls: sTotalTargetProd,
          totalInvoices: sTotalInvoices,
        ),
      );
    }

    // Build daily totals across all salesmen in scope
    final dailyTotals = <AnalyticsDayCell>[];
    var grandActualStt = 0.0;
    var grandTargetStt = 0.0;
    var grandActualProd = 0;
    var grandTargetProd = 0;

    for (var di = 0; di < weekDays.length; di++) {
      final day = weekDays[di];
      final dateKey = weekDateKeys[di];
      final isFuture = DateTime(day.year, day.month, day.day).isAfter(todayOnly);
      var sumActualStt = 0.0;
      var sumTargetStt = 0.0;
      var sumActualProd = 0;
      var sumTargetProd = 0;
      var sumInv = 0;
      var anyFirst = false;
      var anyLast = false;

      for (final row in salesmanRows) {
        final c = row.days[di];
        sumActualStt += c.actualStt;
        sumTargetStt += c.targetStt;
        sumActualProd += c.actualProdCalls;
        sumTargetProd += c.targetProdCalls;
        sumInv += c.invoiceCount;
        if (c.hasFirstCall) anyFirst = true;
        if (c.hasLastCall) anyLast = true;
      }

      grandActualStt += sumActualStt;
      grandTargetStt += sumTargetStt;
      grandActualProd += sumActualProd;
      grandTargetProd += sumTargetProd;

      dailyTotals.add(
        AnalyticsDayCell(
          date: day,
          dateKey: dateKey,
          isFuture: isFuture,
          hasFirstCall: anyFirst,
          hasLastCall: anyLast,
          actualStt: InvoicePaginator.round2(sumActualStt),
          targetStt: InvoicePaginator.round2(sumTargetStt),
          actualProdCalls: sumActualProd,
          targetProdCalls: sumTargetProd,
          invoiceCount: sumInv,
        ),
      );
    }

    // Helper to convert accumulated customer buckets into sorted stats
    List<AnalyticsCustomerStat> buildCustomerStats(
      Iterable<_CustomerAccum> accums,
    ) {
      final list = accums
          .map(
            (c) => AnalyticsCustomerStat(
              customerCode: c.code,
              customerName: c.name,
              city: c.city,
              barangay: c.barangay,
              province: c.province,
              tin: c.tin,
              totalSales: InvoicePaginator.round2(c.totalSales),
              invoiceCount: c.invoiceCount,
              productiveCalls: c.dailyCallTokens.length,
              salesmanNames: List.unmodifiable(c.salesmanNames.toList()..sort()),
              geoSource: c.geoSource,
            ),
          )
          .toList()
        ..sort((a, b) => b.totalSales.compareTo(a.totalSales));
      return List.unmodifiable(list);
    }

    // Build Barangay hotspots & dual rankings (by Sales & by Productive Calls)
    final rawBrgy = brgySales.keys.map((k) {
      final pinCnt = brgyPinCount[k] ?? 0;
      final allCusts = buildCustomerStats(
        brgyCustomerSales[k]?.values ?? const [],
      );
      return (
        key: k,
        cityKey: brgyCityKeyMap[k] ?? 'unspecified',
        barangay: brgyNameMap[k] ?? 'Unspecified',
        city: brgyCityMap[k] ?? 'Unspecified',
        province: brgyProvinceMap[k] ?? '',
        sales: InvoicePaginator.round2(brgySales[k] ?? 0.0),
        prodCalls: brgyDailyCustomerKeys[k]?.length ?? 0,
        invoices: brgyInvoices[k] ?? 0,
        lat: pinCnt > 0 ? (brgyLatSum[k]! / pinCnt) : null,
        lon: pinCnt > 0 ? (brgyLonSum[k]! / pinCnt) : null,
        pinCount: pinCnt,
        customers: allCusts,
        topCustomers: List<AnalyticsCustomerStat>.unmodifiable(
          allCusts.take(5),
        ),
      );
    }).toList();

    final bySalesKeys = List.of(rawBrgy)
      ..sort((a, b) => b.sales.compareTo(a.sales));
    final byProdKeys = List.of(rawBrgy)
      ..sort((a, b) {
        final cmp = b.prodCalls.compareTo(a.prodCalls);
        return cmp != 0 ? cmp : b.sales.compareTo(a.sales);
      });

    final salesRankMap = <String, int>{
      for (var i = 0; i < bySalesKeys.length; i++) bySalesKeys[i].key: i + 1,
    };
    final prodRankMap = <String, int>{
      for (var i = 0; i < byProdKeys.length; i++) byProdKeys[i].key: i + 1,
    };

    final barangayHotspots = bySalesKeys
        .map(
          (b) => AnalyticsBarangayHotspot(
            barangayKey: b.key,
            barangay: b.barangay,
            city: b.city,
            province: b.province,
            totalSales: b.sales,
            productiveCalls: b.prodCalls,
            invoiceCount: b.invoices,
            centroidLat: b.lat,
            centroidLon: b.lon,
            geoPinCount: b.pinCount,
            topCustomers: b.topCustomers,
            customers: b.customers,
            salesRank: salesRankMap[b.key] ?? 999,
            prodCallsRank: prodRankMap[b.key] ?? 999,
          ),
        )
        .toList();

    final highestBarangay = barangayHotspots
            .where((b) => b.barangay != 'Unspecified')
            .firstOrNull ??
        barangayHotspots.firstOrNull;

    // Group Barangay hotspots by City key for instant City -> Barangay drill-down
    final brgysByCityKey = <String, List<AnalyticsBarangayHotspot>>{};
    for (final h in barangayHotspots) {
      final ck = brgyCityKeyMap[h.barangayKey] ?? 'unspecified';
      brgysByCityKey.putIfAbsent(ck, () => []).add(h);
    }

    // Build City rankings with nested Barangays & Customers
    final cityList = citySales.keys.map((k) {
      return AnalyticsCityStat(
        city: cityDisplay[k] ?? k,
        province: cityProvinceMap[k] ?? '',
        totalSales: InvoicePaginator.round2(citySales[k] ?? 0.0),
        productiveCalls: cityDailyCustomerKeys[k]?.length ?? 0,
        invoiceCount: cityInvoices[k] ?? 0,
        barangays: List.unmodifiable(brgysByCityKey[k] ?? const []),
        customers: buildCustomerStats(cityCustomerMap[k]?.values ?? const []),
      );
    }).toList()
      ..sort((a, b) => b.totalSales.compareTo(a.totalSales));

    final highestCity = cityList
            .where((c) => c.city != 'Unspecified')
            .firstOrNull ??
        cityList.firstOrNull;

    // Build Customer rankings
    final customerRankings = buildCustomerStats(globalCustomers.values);

    final activeDays = activeSellingDateKeys.length;
    final workingDays = activeDays.clamp(0, maxWorkingDaysPerWeek);
    final avgDailySales = workingDays > 0
        ? InvoicePaginator.round2(totalWeeklySales / workingDays)
        : 0.0;
    final avgDailyCustomers = workingDays > 0
        ? InvoicePaginator.round2(totalWeeklyCustomers / workingDays)
        : 0.0;

    return TransactionsAnalyticsSnapshot(
      weekDays: List.unmodifiable(weekDays),
      scopeTitle: scopeTitle,
      scopeSubtitle: scopeSubtitle,
      salesmenCount: salesmen.length,
      totalWeeklySales: InvoicePaginator.round2(totalWeeklySales),
      averageDailySales: avgDailySales,
      totalWeeklyCustomers: totalWeeklyCustomers,
      averageDailyCustomers: avgDailyCustomers,
      activeSellingDays: activeDays,
      totalSiBookletsUsed: usedBookletIds.length,
      totalSiPagesUsed: assignedSiPages + voidedSiPages,
      assignedSiPages: assignedSiPages,
      voidedSiPages: voidedSiPages,
      totalInvoices: totalInvoices,
      totalCs: InvoicePaginator.round2(totalCs),
      totalSc: InvoicePaginator.round2(totalSc),
      totalPc: InvoicePaginator.round2(totalPc),
      highestCity: highestCity,
      highestBarangay: highestBarangay,
      highestCustomer: customerRankings.firstOrNull,
      cityRankings: List.unmodifiable(cityList),
      barangayHotspots: List.unmodifiable(barangayHotspots),
      customerRankings: List.unmodifiable(customerRankings),
      geoPins: List.unmodifiable(geoPins),
      salesmanRows: List.unmodifiable(salesmanRows),
      dailyTotals: List.unmodifiable(dailyTotals),
      grandActualStt: InvoicePaginator.round2(grandActualStt),
      grandTargetStt: InvoicePaginator.round2(grandTargetStt),
      grandActualProdCalls: grandActualProd,
      grandTargetProdCalls: grandTargetProd,
    );
  }
}

class _CustomerAccum {
  final String code;
  final String name;
  final String city;
  final String barangay;
  final String province;
  final String tin;
  final AnalyticsGeoSource geoSource;
  double totalSales = 0.0;
  int invoiceCount = 0;
  final Set<String> dailyCallTokens = <String>{};
  final Set<String> salesmanNames = <String>{};

  _CustomerAccum({
    required this.code,
    required this.name,
    required this.city,
    required this.barangay,
    required this.province,
    required this.tin,
    required this.geoSource,
  });
}

