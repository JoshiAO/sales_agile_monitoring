import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

/// Salesman filter slicers available inside the Analytics Selector Modal
/// (and applied to multi-salesman dashboard views & grids).
enum AnalyticsSalesmanFilter {
  all,
  withSales,
  withNoSales,
  hitSttTarget,
  belowSttTarget,
}

/// Salesman sort slicers available inside the Analytics Selector Modal
/// (and applied to multi-salesman dashboard views & grids).
enum AnalyticsSalesmanSort {
  salesDesc,
  salesAsc,
  prodCallsDesc,
  prodCallsAsc,
}

String analyticsFilterLabel(AnalyticsSalesmanFilter filter) {
  switch (filter) {
    case AnalyticsSalesmanFilter.all:
      return 'All';
    case AnalyticsSalesmanFilter.withSales:
      return 'With Sales';
    case AnalyticsSalesmanFilter.withNoSales:
      return 'With No Sales';
    case AnalyticsSalesmanFilter.hitSttTarget:
      return 'Hit STT Target (≥100%)';
    case AnalyticsSalesmanFilter.belowSttTarget:
      return 'Below STT Target';
  }
}

String analyticsSortLabel(AnalyticsSalesmanSort sort) {
  switch (sort) {
    case AnalyticsSalesmanSort.salesDesc:
      return 'Highest to Lowest Sales';
    case AnalyticsSalesmanSort.salesAsc:
      return 'Lowest to Highest Sales';
    case AnalyticsSalesmanSort.prodCallsDesc:
      return 'Most Productive Calls';
    case AnalyticsSalesmanSort.prodCallsAsc:
      return 'Least Productive Calls';
  }
}

/// Precomputed per-salesman weekly metrics for instant filtering/sorting in the
/// Analytics Selector Modal (0 Firestore reads).
class AnalyticsSalesmanQuickStat {
  final AppUser salesman;
  final double weeklySales;
  final double weeklyTargetStt;
  final int weeklyProdCalls;
  final int invoiceCount;

  const AnalyticsSalesmanQuickStat({
    required this.salesman,
    required this.weeklySales,
    required this.weeklyTargetStt,
    required this.weeklyProdCalls,
    required this.invoiceCount,
  });

  double? get sttPct =>
      weeklyTargetStt > 0 ? (weeklySales / weeklyTargetStt) * 100.0 : null;

  bool matchesFilter(AnalyticsSalesmanFilter filter) {
    switch (filter) {
      case AnalyticsSalesmanFilter.all:
        return true;
      case AnalyticsSalesmanFilter.withSales:
        return weeklySales > 0;
      case AnalyticsSalesmanFilter.withNoSales:
        return weeklySales <= 0;
      case AnalyticsSalesmanFilter.hitSttTarget:
        return weeklyTargetStt > 0 && weeklySales >= weeklyTargetStt;
      case AnalyticsSalesmanFilter.belowSttTarget:
        return weeklyTargetStt > 0 && weeklySales < weeklyTargetStt;
    }
  }

  static int compare(
    AnalyticsSalesmanQuickStat a,
    AnalyticsSalesmanQuickStat b,
    AnalyticsSalesmanSort sort,
  ) {
    int cmp;
    switch (sort) {
      case AnalyticsSalesmanSort.salesDesc:
        cmp = b.weeklySales.compareTo(a.weeklySales);
        break;
      case AnalyticsSalesmanSort.salesAsc:
        cmp = a.weeklySales.compareTo(b.weeklySales);
        break;
      case AnalyticsSalesmanSort.prodCallsDesc:
        cmp = b.weeklyProdCalls.compareTo(a.weeklyProdCalls);
        if (cmp == 0) cmp = b.weeklySales.compareTo(a.weeklySales);
        break;
      case AnalyticsSalesmanSort.prodCallsAsc:
        cmp = a.weeklyProdCalls.compareTo(b.weeklyProdCalls);
        if (cmp == 0) cmp = a.weeklySales.compareTo(b.weeklySales);
        break;
    }
    if (cmp != 0) return cmp;
    final aName = (a.salesman.name?.trim().isNotEmpty == true)
        ? a.salesman.name!.trim().toLowerCase()
        : a.salesman.email.toLowerCase();
    final bName = (b.salesman.name?.trim().isNotEmpty == true)
        ? b.salesman.name!.trim().toLowerCase()
        : b.salesman.email.toLowerCase();
    return aName.compareTo(bName);
  }
}

class AnalyticsScopeSelectionResult {
  /// `null` means viewing the whole group (All Salesmen or Selected Team).
  final String? selectedSalesmanId;

  /// `null` means All Teams; non-null means specific Supervisor's team.
  final String? selectedTeamSupervisorId;

  final AnalyticsSalesmanFilter filter;
  final AnalyticsSalesmanSort sort;

  const AnalyticsScopeSelectionResult({
    required this.selectedSalesmanId,
    required this.selectedTeamSupervisorId,
    required this.filter,
    required this.sort,
  });
}

Future<AnalyticsScopeSelectionResult?> showAnalyticsScopeSelectorDialog(
  BuildContext context, {
  required String weekLabel,
  required List<AnalyticsSalesmanQuickStat> salesmanStats,
  required Map<String, AppUser> supervisorsById,
  required bool canFilterByTeam,
  required String? initialSalesmanId,
  required String? initialTeamSupervisorId,
  required AnalyticsSalesmanFilter initialFilter,
  required AnalyticsSalesmanSort initialSort,
}) {
  return showDialog<AnalyticsScopeSelectionResult>(
    context: context,
    builder: (_) => _AnalyticsScopeSelectorDialog(
      weekLabel: weekLabel,
      salesmanStats: salesmanStats,
      supervisorsById: supervisorsById,
      canFilterByTeam: canFilterByTeam,
      initialSalesmanId: initialSalesmanId,
      initialTeamSupervisorId: initialTeamSupervisorId,
      initialFilter: initialFilter,
      initialSort: initialSort,
    ),
  );
}

class _AnalyticsScopeSelectorDialog extends StatefulWidget {
  final String weekLabel;
  final List<AnalyticsSalesmanQuickStat> salesmanStats;
  final Map<String, AppUser> supervisorsById;
  final bool canFilterByTeam;
  final String? initialSalesmanId;
  final String? initialTeamSupervisorId;
  final AnalyticsSalesmanFilter initialFilter;
  final AnalyticsSalesmanSort initialSort;

  const _AnalyticsScopeSelectorDialog({
    required this.weekLabel,
    required this.salesmanStats,
    required this.supervisorsById,
    required this.canFilterByTeam,
    required this.initialSalesmanId,
    required this.initialTeamSupervisorId,
    required this.initialFilter,
    required this.initialSort,
  });

  @override
  State<_AnalyticsScopeSelectorDialog> createState() =>
      _AnalyticsScopeSelectorDialogState();
}

class _AnalyticsScopeSelectorDialogState
    extends State<_AnalyticsScopeSelectorDialog> {
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.00');
  static final NumberFormat _compactMoneyFmt = NumberFormat('#,##0');

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String? _selectedTeamSupervisorId;
  late AnalyticsSalesmanFilter _filter;
  late AnalyticsSalesmanSort _sort;

  @override
  void initState() {
    super.initState();
    _selectedTeamSupervisorId = widget.initialTeamSupervisorId;
    _filter = widget.initialFilter;
    _sort = widget.initialSort;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _displayName(AppUser u) {
    final n = u.name?.trim();
    return (n != null && n.isNotEmpty) ? n : u.email;
  }

  List<AnalyticsSalesmanQuickStat> get _teamScopedStats {
    if (!widget.canFilterByTeam || _selectedTeamSupervisorId == null) {
      return widget.salesmanStats;
    }
    return widget.salesmanStats
        .where(
          (s) => (s.salesman.supervisorId ?? '').trim() == _selectedTeamSupervisorId,
        )
        .toList();
  }

  List<AnalyticsSalesmanQuickStat> get _visibleSalesmen {
    final q = _searchQuery.trim().toLowerCase();
    final filtered = _teamScopedStats.where((stat) {
      if (!stat.matchesFilter(_filter)) return false;
      if (q.isEmpty) return true;
      final name = _displayName(stat.salesman).toLowerCase();
      final code = stat.salesman.displaySalesmanCode.toLowerCase();
      final email = stat.salesman.email.toLowerCase();
      return name.contains(q) || code.contains(q) || email.contains(q);
    }).toList();

    filtered.sort(
      (a, b) => AnalyticsSalesmanQuickStat.compare(a, b, _sort),
    );
    return filtered;
  }

  List<({String id, AppUser? supervisor, String name, int count, double totalSales})>
      get _teamCards {
    final grouped = <String, List<AnalyticsSalesmanQuickStat>>{};
    for (final s in widget.salesmanStats) {
      final supId = (s.salesman.supervisorId ?? '').trim();
      if (supId.isEmpty) continue;
      grouped.putIfAbsent(supId, () => []).add(s);
    }

    final list = grouped.entries.map((entry) {
      final sup = widget.supervisorsById[entry.key];
      final name = sup != null ? _displayName(sup) : 'Supervisor Team';
      final sales = entry.value.fold<double>(0.0, (sum, s) => sum + s.weeklySales);
      return (
        id: entry.key,
        supervisor: sup,
        name: name,
        count: entry.value.length,
        totalSales: sales,
      );
    }).toList()
      ..sort((a, b) => b.totalSales.compareTo(a.totalSales));

    return list;
  }

  int _countForFilter(AnalyticsSalesmanFilter filter) {
    return _teamScopedStats.where((s) => s.matchesFilter(filter)).length;
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    final dialogWidth = (screen.width * 0.84).clamp(560.0, 960.0);
    final dialogHeight = (screen.height * 0.84).clamp(480.0, 720.0);
    final visible = _visibleSalesmen;
    final teamScoped = _teamScopedStats;
    final teamCards = widget.canFilterByTeam
        ? _teamCards
        : const <({String id, AppUser? supervisor, String name, int count, double totalSales})>[];

    final selectedTeamSup = _selectedTeamSupervisorId != null
        ? widget.supervisorsById[_selectedTeamSupervisorId]
        : null;
    final groupCtaLabel = _selectedTeamSupervisorId == null
        ? 'View All Salesmen (${visible.length})'
        : 'View ${selectedTeamSup != null ? _displayName(selectedTeamSup) : 'Selected'} Team (${visible.length})';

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
                    Icons.tune_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Salesman & Team Selector',
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          '${widget.weekLabel}  •  Pick an individual salesman or filter & view a team',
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

            // 2-Column Body: Left = Search + Salesman Cards | Right = Team Cards + Filters + Sort
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 680;
                  final leftPane = _buildSalesmenColumn(
                    visible: visible,
                    totalInTeam: teamScoped.length,
                  );
                  final rightPane = _buildTeamsAndSlicersColumn(
                    teamCards: teamCards,
                    allSalesmenCount: widget.salesmanStats.length,
                  );

                  if (wide) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 55, child: leftPane),
                        VerticalDivider(
                          width: 1,
                          color: Colors.grey.shade300,
                        ),
                        Expanded(flex: 45, child: rightPane),
                      ],
                    );
                  }
                  return SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: 320, child: leftPane),
                        const Divider(height: 1),
                        rightPane,
                      ],
                    ),
                  );
                },
              ),
            ),

            // Bottom Footer Bar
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
                  TextButton.icon(
                    onPressed: (_selectedTeamSupervisorId == null &&
                            _filter == AnalyticsSalesmanFilter.all &&
                            _sort == AnalyticsSalesmanSort.salesDesc &&
                            _searchQuery.isEmpty)
                        ? null
                        : () {
                            _searchController.clear();
                            setState(() {
                              _searchQuery = '';
                              _selectedTeamSupervisorId = null;
                              _filter = AnalyticsSalesmanFilter.all;
                              _sort = AnalyticsSalesmanSort.salesDesc;
                            });
                          },
                    icon: const Icon(Icons.restart_alt_rounded, size: 17),
                    label: const Text('Reset Slicers'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.teal.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: visible.isEmpty
                        ? null
                        : () {
                            Navigator.pop(
                              context,
                              AnalyticsScopeSelectionResult(
                                selectedSalesmanId: null,
                                selectedTeamSupervisorId:
                                    _selectedTeamSupervisorId,
                                filter: _filter,
                                sort: _sort,
                              ),
                            );
                          },
                    icon: const Icon(Icons.groups_outlined, size: 18),
                    label: Text(groupCtaLabel),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSalesmenColumn({
    required List<AnalyticsSalesmanQuickStat> visible,
    required int totalInTeam,
  }) {
    return Container(
      color: Colors.grey.shade50,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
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
                    hintText: 'Search salesman name or email...',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onChanged: (v) => setState(() => _searchQuery = v),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      'Salesmen (${visible.length} of $totalInTeam)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      'Tap a card to view',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade500,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: visible.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        'No salesmen match the current search and filter.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey.shade600),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(14, 2, 14, 14),
                    itemCount: visible.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final stat = visible[index];
                      final s = stat.salesman;
                      final isSelected = widget.initialSalesmanId == s.uid;
                      final pct = stat.sttPct;

                      return Material(
                        color: isSelected
                            ? Colors.teal.shade50
                            : Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            Navigator.pop(
                              context,
                              AnalyticsScopeSelectionResult(
                                selectedSalesmanId: s.uid,
                                selectedTeamSupervisorId:
                                    _selectedTeamSupervisorId,
                                filter: _filter,
                                sort: _sort,
                              ),
                            );
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isSelected
                                    ? Colors.teal.shade600
                                    : Colors.grey.shade300,
                                width: isSelected ? 1.5 : 1.0,
                              ),
                            ),
                            child: Row(
                              children: [
                                UserAvatar(
                                  profilePicUrl: s.profilePic,
                                  displayName: _displayName(s),
                                  radius: 21,
                                ),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _displayName(s),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        s.displaySalesmanCode,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: Colors.grey.shade600,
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
                                      '₱${_moneyFmt.format(stat.weeklySales)}',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13,
                                        color: stat.weeklySales > 0
                                            ? Colors.teal.shade800
                                            : Colors.grey.shade500,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '${stat.weeklyProdCalls} calls',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),
                                        if (pct != null) ...[
                                          const SizedBox(width: 5),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: pct >= 100
                                                  ? const Color(0xFFE6F4EA)
                                                  : (pct >= 75
                                                      ? const Color(0xFFFEF7E0)
                                                      : const Color(0xFFFCE8E6)),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              '${pct.toStringAsFixed(0)}%',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w800,
                                                color: pct >= 100
                                                    ? const Color(0xFF137333)
                                                    : (pct >= 75
                                                        ? const Color(0xFFB06000)
                                                        : const Color(0xFFC5221F)),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildTeamsAndSlicersColumn({
    required List<({String id, AppUser? supervisor, String name, int count, double totalSales})>
        teamCards,
    required int allSalesmenCount,
  }) {
    final allTeamsSales = widget.salesmanStats.fold<double>(
      0.0,
      (sum, s) => sum + s.weeklySales,
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.canFilterByTeam && teamCards.isNotEmpty) ...[
            Row(
              children: [
                Icon(
                  Icons.supervisor_account_outlined,
                  size: 16,
                  color: Colors.teal.shade800,
                ),
                const SizedBox(width: 6),
                Text(
                  'TEAM (SUPERVISOR)',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: Colors.grey.shade700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // "All Teams" card (no avatar)
            _buildTeamCard(
              isSelected: _selectedTeamSupervisorId == null,
              avatar: null,
              title: 'All Teams',
              subtitle: '$allSalesmenCount salesman(s)',
              salesAmount: allTeamsSales,
              onTap: () => setState(() => _selectedTeamSupervisorId = null),
            ),
            const SizedBox(height: 6),

            // Supervisor cards with Supervisor UserAvatar
            for (final team in teamCards) ...[
              _buildTeamCard(
                isSelected: _selectedTeamSupervisorId == team.id,
                avatar: UserAvatar(
                  profilePicUrl: team.supervisor?.profilePic,
                  displayName: team.name,
                  radius: 18,
                ),
                title: team.name,
                subtitle: '${team.count} salesman(s)',
                salesAmount: team.totalSales,
                onTap: () => setState(() => _selectedTeamSupervisorId = team.id),
              ),
              const SizedBox(height: 6),
            ],
            const SizedBox(height: 10),
            Divider(height: 1, color: Colors.grey.shade200),
            const SizedBox(height: 12),
          ],

          // Filters Slicer
          Row(
            children: [
              Icon(
                Icons.filter_alt_outlined,
                size: 16,
                color: Colors.indigo.shade700,
              ),
              const SizedBox(width: 6),
              Text(
                'FILTERS',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: Colors.grey.shade700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final f in AnalyticsSalesmanFilter.values)
                ChoiceChip(
                  label: Text(
                    '${analyticsFilterLabel(f)} (${_countForFilter(f)})',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight:
                          _filter == f ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                  selected: _filter == f,
                  selectedColor: Colors.teal.shade100,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _filter = f),
                ),
            ],
          ),

          const SizedBox(height: 16),
          Divider(height: 1, color: Colors.grey.shade200),
          const SizedBox(height: 12),

          // Sort Slicer
          Row(
            children: [
              Icon(
                Icons.sort_rounded,
                size: 16,
                color: Colors.deepOrange.shade700,
              ),
              const SizedBox(width: 6),
              Text(
                'SORT BY',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: Colors.grey.shade700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Column(
            children: [
              for (final s in AnalyticsSalesmanSort.values) ...[
                Material(
                  color: _sort == s
                      ? Colors.teal.shade50
                      : Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(() => _sort = s),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _sort == s
                              ? Colors.teal.shade600
                              : Colors.grey.shade300,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _sort == s
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            size: 17,
                            color: _sort == s
                                ? Colors.teal.shade700
                                : Colors.grey.shade500,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              analyticsSortLabel(s),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: _sort == s
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _sort == s
                                    ? Colors.teal.shade900
                                    : Colors.grey.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTeamCard({
    required bool isSelected,
    required Widget? avatar,
    required String title,
    required String subtitle,
    required double salesAmount,
    required VoidCallback onTap,
  }) {
    return Material(
      color: isSelected ? Colors.teal.shade50 : Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected ? Colors.teal.shade600 : Colors.grey.shade300,
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              if (avatar != null) ...[
                avatar,
                const SizedBox(width: 9),
              ] else ...[
                CircleAvatar(
                  radius: 18,
                  backgroundColor: Colors.teal.shade100,
                  child: Icon(
                    Icons.groups_outlined,
                    size: 18,
                    color: Colors.teal.shade800,
                  ),
                ),
                const SizedBox(width: 9),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '₱${_compactMoneyFmt.format(salesAmount)}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: Colors.teal.shade800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

