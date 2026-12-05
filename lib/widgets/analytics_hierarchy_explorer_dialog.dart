import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/services/transactions_analytics_service.dart';

enum AnalyticsExplorerTab { cities, barangays, customers }

enum _ExplorerSortBy { sales, prodCalls }

/// Interactive 3-level BI Drill-Down Explorer (City -> Barangay -> Customer)
/// for Transactions Analytics.
Future<void> showAnalyticsHierarchyExplorerDialog(
  BuildContext context, {
  required TransactionsAnalyticsSnapshot snapshot,
  required String weekLabel,
  AnalyticsExplorerTab initialTab = AnalyticsExplorerTab.cities,
  String? initialCity,
  String? initialBarangayKey,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _AnalyticsHierarchyExplorerDialog(
      snapshot: snapshot,
      weekLabel: weekLabel,
      initialTab: initialTab,
      initialCity: initialCity,
      initialBarangayKey: initialBarangayKey,
    ),
  );
}

class _AnalyticsHierarchyExplorerDialog extends StatefulWidget {
  final TransactionsAnalyticsSnapshot snapshot;
  final String weekLabel;
  final AnalyticsExplorerTab initialTab;
  final String? initialCity;
  final String? initialBarangayKey;

  const _AnalyticsHierarchyExplorerDialog({
    required this.snapshot,
    required this.weekLabel,
    required this.initialTab,
    this.initialCity,
    this.initialBarangayKey,
  });

  @override
  State<_AnalyticsHierarchyExplorerDialog> createState() =>
      _AnalyticsHierarchyExplorerDialogState();
}

class _AnalyticsHierarchyExplorerDialogState
    extends State<_AnalyticsHierarchyExplorerDialog> {
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00');

  late AnalyticsExplorerTab _activeTab;
  _ExplorerSortBy _sortBy = _ExplorerSortBy.sales;
  String _searchQuery = '';
  String? _cityFilter; // null = All Cities
  String? _barangayFilterKey; // null = All Barangays (Customers tab)

  // Expanded city names & barangay keys
  final Set<String> _expandedCities = <String>{};
  final Set<String> _expandedBrgyKeys = <String>{};
  // Per-city toggle: false = By Barangay, true = All Customers in City
  final Map<String, bool> _cityShowAllCustomers = <String, bool>{};

  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    _cityFilter = widget.initialCity;
    if (widget.initialCity != null) {
      _expandedCities.add(widget.initialCity!);
    } else if (widget.snapshot.cityRankings.isNotEmpty) {
      // Auto-expand the #1 city for immediate visibility
      _expandedCities.add(widget.snapshot.cityRankings.first.city);
    }
    if (widget.initialBarangayKey != null) {
      _expandedBrgyKeys.add(widget.initialBarangayKey!);
      _barangayFilterKey = widget.initialBarangayKey;
    } else if (widget.snapshot.barangayHotspots.isNotEmpty &&
        _activeTab == AnalyticsExplorerTab.barangays) {
      _expandedBrgyKeys.add(widget.snapshot.barangayHotspots.first.barangayKey);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<String> get _availableCities =>
      widget.snapshot.cityRankings.map((c) => c.city).toList();

  List<AnalyticsBarangayHotspot> get _barangaysForSelectedCity {
    if (_cityFilter == null) return widget.snapshot.barangayHotspots;
    return widget.snapshot.barangayHotspots
        .where((b) => b.city == _cityFilter)
        .toList();
  }

  bool _customerMatchesQuery(AnalyticsCustomerStat c, String q) {
    if (q.isEmpty) return true;
    return c.customerName.toLowerCase().contains(q) ||
        c.customerCode.toLowerCase().contains(q) ||
        c.barangay.toLowerCase().contains(q) ||
        c.city.toLowerCase().contains(q) ||
        c.province.toLowerCase().contains(q) ||
        c.tin.toLowerCase().contains(q) ||
        c.salesmanNames.any((s) => s.toLowerCase().contains(q));
  }

  bool _barangayMatchesQuery(AnalyticsBarangayHotspot b, String q) {
    if (q.isEmpty) return true;
    return b.barangay.toLowerCase().contains(q) ||
        b.city.toLowerCase().contains(q) ||
        b.province.toLowerCase().contains(q) ||
        b.customers.any((c) => _customerMatchesQuery(c, q));
  }

  bool _cityMatchesQuery(AnalyticsCityStat c, String q) {
    if (q.isEmpty) return true;
    return c.city.toLowerCase().contains(q) ||
        c.province.toLowerCase().contains(q) ||
        c.barangays.any((b) => _barangayMatchesQuery(b, q)) ||
        c.customers.any((cu) => _customerMatchesQuery(cu, q));
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.snapshot;
    final screenSize = MediaQuery.of(context).size;
    final dialogWidth = (screenSize.width * 0.82).clamp(520.0, 960.0);
    final dialogHeight = (screenSize.height * 0.84).clamp(460.0, 740.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 14, 12),
              decoration: BoxDecoration(
                color: Colors.teal.shade800,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.account_tree_outlined,
                    color: Colors.white,
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Area & Customer Sales Breakdown',
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          '${snap.scopeTitle}  •  ${widget.weekLabel}  •  Total ₱${_moneyFmt.format(snap.totalWeeklySales)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFFCCFBF1),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, color: Colors.white),
                  ),
                ],
              ),
            ),

            // Tabs + Filters Bar
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<AnalyticsExplorerTab>(
                        showSelectedIcon: false,
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          padding: WidgetStateProperty.all(
                            const EdgeInsets.symmetric(horizontal: 12),
                          ),
                        ),
                        segments: [
                          ButtonSegment(
                            value: AnalyticsExplorerTab.cities,
                            icon: const Icon(
                              Icons.location_city_outlined,
                              size: 16,
                            ),
                            label: Text('Cities (${snap.cityRankings.length})'),
                          ),
                          ButtonSegment(
                            value: AnalyticsExplorerTab.barangays,
                            icon: const Icon(Icons.place_outlined, size: 16),
                            label: Text(
                              'Barangays (${snap.barangayHotspots.length})',
                            ),
                          ),
                          ButtonSegment(
                            value: AnalyticsExplorerTab.customers,
                            icon: const Icon(
                              Icons.storefront_outlined,
                              size: 16,
                            ),
                            label: Text(
                              'Customers (${snap.customerRankings.length})',
                            ),
                          ),
                        ],
                        selected: {_activeTab},
                        onSelectionChanged: (sel) {
                          setState(() => _activeTab = sel.first);
                        },
                      ),
                      SegmentedButton<_ExplorerSortBy>(
                        showSelectedIcon: false,
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          padding: WidgetStateProperty.all(
                            const EdgeInsets.symmetric(horizontal: 10),
                          ),
                        ),
                        segments: const [
                          ButtonSegment(
                            value: _ExplorerSortBy.sales,
                            label: Text(
                              'By Sales',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                          ButtonSegment(
                            value: _ExplorerSortBy.prodCalls,
                            label: Text(
                              'By Prod. Calls',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                        selected: {_sortBy},
                        onSelectionChanged: (sel) {
                          setState(() => _sortBy = sel.first);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 290,
                        child: TextField(
                          controller: _searchController,
                          decoration: InputDecoration(
                            isDense: true,
                            filled: true,
                            fillColor: Colors.white,
                            prefixIcon: const Icon(Icons.search, size: 18),
                            suffixIcon: _searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close, size: 16),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _searchQuery = '');
                                    },
                                  )
                                : null,
                            hintText: 'Search city, barangay, customer, code...',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onChanged: (v) => setState(() => _searchQuery = v),
                        ),
                      ),
                      if (_activeTab != AnalyticsExplorerTab.cities &&
                          _availableCities.isNotEmpty)
                        SizedBox(
                          width: 200,
                          child: DropdownButtonFormField<String?>(
                            initialValue: _availableCities.contains(_cityFilter)
                                ? _cityFilter
                                : null,
                            isDense: true,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: 'Filter City',
                              filled: true,
                              fillColor: Colors.white,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 9,
                              ),
                            ),
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('All Cities'),
                              ),
                              for (final city in _availableCities)
                                DropdownMenuItem<String?>(
                                  value: city,
                                  child: Text(
                                    city,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (val) {
                              setState(() {
                                _cityFilter = val;
                                _barangayFilterKey = null;
                              });
                            },
                          ),
                        ),
                      if (_activeTab == AnalyticsExplorerTab.customers &&
                          _barangaysForSelectedCity.isNotEmpty)
                        SizedBox(
                          width: 220,
                          child: DropdownButtonFormField<String?>(
                            initialValue: _barangaysForSelectedCity.any(
                                    (b) => b.barangayKey == _barangayFilterKey)
                                ? _barangayFilterKey
                                : null,
                            isDense: true,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: 'Filter Barangay',
                              filled: true,
                              fillColor: Colors.white,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 9,
                              ),
                            ),
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('All Barangays'),
                              ),
                              for (final b in _barangaysForSelectedCity)
                                DropdownMenuItem<String?>(
                                  value: b.barangayKey,
                                  child: Text(
                                    _cityFilter == null
                                        ? '${b.barangay} (${b.city})'
                                        : b.barangay,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (val) {
                              setState(() => _barangayFilterKey = val);
                            },
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),

            // Body Content
            Expanded(
              child: switch (_activeTab) {
                AnalyticsExplorerTab.cities => _buildCitiesTab(),
                AnalyticsExplorerTab.barangays => _buildBarangaysTab(),
                AnalyticsExplorerTab.customers => _buildCustomersTab(),
              },
            ),

            // Footer
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  _sourceLegendPill(
                    label: 'Ref',
                    tooltip: 'Matched from uploaded Customer Reference Data',
                    bg: Colors.teal.shade50,
                    fg: Colors.teal.shade800,
                  ),
                  const SizedBox(width: 6),
                  _sourceLegendPill(
                    label: 'Geo',
                    tooltip: 'Matched from uploaded Geo Hierarchy Data',
                    bg: Colors.deepOrange.shade50,
                    fg: Colors.deepOrange.shade800,
                  ),
                  const SizedBox(width: 6),
                  _sourceLegendPill(
                    label: 'Parsed',
                    tooltip: 'Parsed from raw transaction address',
                    bg: Colors.grey.shade200,
                    fg: Colors.grey.shade800,
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 1: Cities -> Barangays -> Customers
  // ---------------------------------------------------------------------------
  Widget _buildCitiesTab() {
    final q = _searchQuery.trim().toLowerCase();
    final cities = widget.snapshot.cityRankings
        .where((c) => _cityMatchesQuery(c, q))
        .toList();

    cities.sort((a, b) {
      if (_sortBy == _ExplorerSortBy.prodCalls) {
        final cmp = b.productiveCalls.compareTo(a.productiveCalls);
        if (cmp != 0) return cmp;
      }
      return b.totalSales.compareTo(a.totalSales);
    });

    if (cities.isEmpty) {
      return const Center(
        child: Text('No matching cities in selected week.'),
      );
    }

    final grandSales = widget.snapshot.totalWeeklySales;

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: cities.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final city = cities[idx];
        final isExpanded = q.isNotEmpty || _expandedCities.contains(city.city);
        final showAllCusts = _cityShowAllCustomers[city.city] ?? false;
        final sharePct = grandSales > 0
            ? (city.totalSales / grandSales) * 100.0
            : 0.0;

        final filteredBrgys = city.barangays
            .where((b) => _barangayMatchesQuery(b, q))
            .toList()
          ..sort((a, b) {
            if (_sortBy == _ExplorerSortBy.prodCalls) {
              final cmp = b.productiveCalls.compareTo(a.productiveCalls);
              if (cmp != 0) return cmp;
            }
            return b.totalSales.compareTo(a.totalSales);
          });

        final filteredCusts = city.customers
            .where((cu) => _customerMatchesQuery(cu, q))
            .toList()
          ..sort((a, b) {
            if (_sortBy == _ExplorerSortBy.prodCalls) {
              final cmp = b.productiveCalls.compareTo(a.productiveCalls);
              if (cmp != 0) return cmp;
            }
            return b.totalSales.compareTo(a.totalSales);
          });

        return Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isExpanded ? Colors.teal.shade300 : Colors.grey.shade300,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  setState(() {
                    if (_expandedCities.contains(city.city)) {
                      _expandedCities.remove(city.city);
                    } else {
                      _expandedCities.add(city.city);
                    }
                  });
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      _rankBadge(idx + 1, accent: Colors.blue.shade800),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    city.city,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 14.5,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (city.province.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Text(
                                    '• ${city.province}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${city.barangays.length} barangay(s)  •  ${city.customers.length} customer(s)  •  ${city.productiveCalls} prod. call(s)  •  ${city.invoiceCount} inv',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '₱${_moneyFmt.format(city.totalSales)}',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14.5,
                              color: Colors.teal.shade800,
                            ),
                          ),
                          Text(
                            '${sharePct.toStringAsFixed(1)}% of total',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        isExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        color: Colors.grey.shade700,
                      ),
                    ],
                  ),
                ),
              ),
              if (isExpanded) ...[
                Divider(height: 1, color: Colors.grey.shade200),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          ChoiceChip(
                            label: Text('Barangays (${filteredBrgys.length})'),
                            selected: !showAllCusts,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) {
                              setState(
                                () => _cityShowAllCustomers[city.city] = false,
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                          ChoiceChip(
                            label: Text(
                              'All Customers (${filteredCusts.length})',
                            ),
                            selected: showAllCusts,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) {
                              setState(
                                () => _cityShowAllCustomers[city.city] = true,
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (!showAllCusts)
                        ...filteredBrgys.asMap().entries.map(
                              (entry) => Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: _buildExpandableBarangayCard(
                                  hotspot: entry.value,
                                  rank: entry.key + 1,
                                  parentTotalSales: city.totalSales,
                                  searchQuery: q,
                                  nested: true,
                                ),
                              ),
                            )
                      else
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.grey.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.grey.shade200),
                          ),
                          child: Column(
                            children: [
                              for (var i = 0; i < filteredCusts.length; i++) ...[
                                if (i > 0)
                                  Divider(
                                    height: 1,
                                    color: Colors.grey.shade200,
                                  ),
                                _buildCustomerRow(
                                  filteredCusts[i],
                                  rank: i + 1,
                                  showLocation: true,
                                ),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 2: Barangays -> Customers
  // ---------------------------------------------------------------------------
  Widget _buildBarangaysTab() {
    final q = _searchQuery.trim().toLowerCase();
    final list = _barangaysForSelectedCity
        .where((b) => _barangayMatchesQuery(b, q))
        .toList();

    list.sort((a, b) {
      if (_sortBy == _ExplorerSortBy.prodCalls) {
        final cmp = b.productiveCalls.compareTo(a.productiveCalls);
        if (cmp != 0) return cmp;
      }
      return b.totalSales.compareTo(a.totalSales);
    });

    if (list.isEmpty) {
      return const Center(
        child: Text('No matching barangays in selected week.'),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: list.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, idx) => _buildExpandableBarangayCard(
        hotspot: list[idx],
        rank: idx + 1,
        parentTotalSales: widget.snapshot.totalWeeklySales,
        searchQuery: q,
        nested: false,
      ),
    );
  }

  Widget _buildExpandableBarangayCard({
    required AnalyticsBarangayHotspot hotspot,
    required int rank,
    required double parentTotalSales,
    required String searchQuery,
    required bool nested,
  }) {
    final isExpanded =
        searchQuery.isNotEmpty || _expandedBrgyKeys.contains(hotspot.barangayKey);
    final sharePct = parentTotalSales > 0
        ? (hotspot.totalSales / parentTotalSales) * 100.0
        : 0.0;

    final customers = hotspot.customers
        .where((c) => _customerMatchesQuery(c, searchQuery))
        .toList()
      ..sort((a, b) {
        if (_sortBy == _ExplorerSortBy.prodCalls) {
          final cmp = b.productiveCalls.compareTo(a.productiveCalls);
          if (cmp != 0) return cmp;
        }
        return b.totalSales.compareTo(a.totalSales);
      });

    return Container(
      decoration: BoxDecoration(
        color: nested ? Colors.grey.shade50 : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isExpanded
              ? Colors.deepOrange.shade200
              : Colors.grey.shade300,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              setState(() {
                if (_expandedBrgyKeys.contains(hotspot.barangayKey)) {
                  _expandedBrgyKeys.remove(hotspot.barangayKey);
                } else {
                  _expandedBrgyKeys.add(hotspot.barangayKey);
                }
              });
            },
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: nested ? 10 : 14,
                vertical: nested ? 9 : 11,
              ),
              child: Row(
                children: [
                  _rankBadge(
                    rank,
                    accent: Colors.deepOrange.shade700,
                    small: nested,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          hotspot.barangay,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: nested ? 13 : 14,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${nested ? '' : '${hotspot.city}  •  '}${hotspot.customers.length} customer(s)  •  ${hotspot.productiveCalls} prod. call(s)  •  ${hotspot.invoiceCount} inv',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '₱${_moneyFmt.format(hotspot.totalSales)}',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: nested ? 13 : 14,
                          color: Colors.teal.shade800,
                        ),
                      ),
                      Text(
                        '${sharePct.toStringAsFixed(1)}%',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    isExpanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 20,
                    color: Colors.grey.shade700,
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            Divider(height: 1, color: Colors.grey.shade200),
            Container(
              color: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: customers.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(10),
                      child: Text(
                        'No matching customers in this barangay.',
                        style: TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                    )
                  : Column(
                      children: [
                        for (var i = 0; i < customers.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              indent: 14,
                              endIndent: 14,
                              color: Colors.grey.shade200,
                            ),
                          _buildCustomerRow(
                            customers[i],
                            rank: i + 1,
                            showLocation: false,
                          ),
                        ],
                      ],
                    ),
            ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 3: Customers (Searchable & Filterable by City & Barangay)
  // ---------------------------------------------------------------------------
  Widget _buildCustomersTab() {
    final q = _searchQuery.trim().toLowerCase();
    final targetBrgy = _barangayFilterKey != null
        ? widget.snapshot.barangayHotspots
            .where((b) => b.barangayKey == _barangayFilterKey)
            .firstOrNull
        : null;

    var list = widget.snapshot.customerRankings.where((c) {
      if (_cityFilter != null && c.city != _cityFilter) return false;
      if (targetBrgy != null &&
          (c.city != targetBrgy.city || c.barangay != targetBrgy.barangay)) {
        return false;
      }
      return _customerMatchesQuery(c, q);
    }).toList();

    list.sort((a, b) {
      if (_sortBy == _ExplorerSortBy.prodCalls) {
        final cmp = b.productiveCalls.compareTo(a.productiveCalls);
        if (cmp != 0) return cmp;
      }
      return b.totalSales.compareTo(a.totalSales);
    });

    if (list.isEmpty) {
      return const Center(
        child: Text('No matching customers in selected week.'),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: list.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: Colors.grey.shade200),
      itemBuilder: (_, idx) => _buildCustomerRow(
        list[idx],
        rank: idx + 1,
        showLocation: true,
      ),
    );
  }

  Widget _buildCustomerRow(
    AnalyticsCustomerStat c, {
    required int rank,
    required bool showLocation,
  }) {
    final sourceBadge = switch (c.geoSource) {
      AnalyticsGeoSource.customerRef => (
          label: 'Ref',
          bg: Colors.teal.shade50,
          fg: Colors.teal.shade800,
        ),
      AnalyticsGeoSource.geoRef => (
          label: 'Geo',
          bg: Colors.deepOrange.shade50,
          fg: Colors.deepOrange.shade800,
        ),
      AnalyticsGeoSource.parsed => (
          label: 'Parsed',
          bg: Colors.grey.shade200,
          fg: Colors.grey.shade700,
        ),
    };

    final metaParts = <String>[
      if (showLocation)
        '${c.barangay}, ${c.city}${c.province.isNotEmpty ? ' (${c.province})' : ''}',
      if (c.tin.isNotEmpty) 'TIN: ${c.tin}',
      if (c.salesmanNames.isNotEmpty) c.salesmanNames.join(', '),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 28,
            child: Text(
              '#$rank',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: rank == 1 ? Colors.amber.shade900 : Colors.grey.shade600,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      c.customerName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    if (c.customerCode.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.indigo.shade50,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          c.customerCode,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Colors.indigo.shade800,
                          ),
                        ),
                      ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: sourceBadge.bg,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        sourceBadge.label,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          color: sourceBadge.fg,
                        ),
                      ),
                    ),
                  ],
                ),
                if (metaParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    metaParts.join('  •  '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.grey.shade700,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '₱${_moneyFmt.format(c.totalSales)}',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                  color: Colors.teal.shade800,
                ),
              ),
              Text(
                '${c.invoiceCount} inv${c.productiveCalls > 0 ? ' • ${c.productiveCalls} call${c.productiveCalls == 1 ? '' : 's'}' : ''}',
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey.shade600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _rankBadge(int rank, {required Color accent, bool small = false}) {
    final isTop = rank == 1;
    return CircleAvatar(
      radius: small ? 12 : 14,
      backgroundColor: isTop
          ? Colors.amber.shade100
          : accent.withValues(alpha: 0.12),
      child: Text(
        '#$rank',
        style: TextStyle(
          fontSize: small ? 10 : 11,
          fontWeight: FontWeight.w800,
          color: isTop ? Colors.amber.shade900 : accent,
        ),
      ),
    );
  }

  Widget _sourceLegendPill({
    required String label,
    required String tooltip,
    required Color bg,
    required Color fg,
  }) {
    return Tooltip(
      message: tooltip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            color: fg,
          ),
        ),
      ),
    );
  }
}

