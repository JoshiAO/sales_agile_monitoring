import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/salesman_performance_helper.dart';
import 'package:compact_sales_monitoring/widgets/agile_target_manager_dialog.dart';
import 'package:compact_sales_monitoring/widgets/branch_filter_bar.dart';
import 'package:compact_sales_monitoring/widgets/dashboard_card_theme.dart';
import 'package:compact_sales_monitoring/widgets/date_selector_widget.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

enum _SuperuserAgileViewMode { wide, compact }

class SuperuserAgilePage extends StatefulWidget {
  const SuperuserAgilePage({super.key});

  @override
  State<SuperuserAgilePage> createState() => _SuperuserAgilePageState();
}

class _SuperuserAgilePageState extends State<SuperuserAgilePage> {
  final FirestoreService _firestoreService = FirestoreService();

  late DateTime _selectedDate;
  late Future<_SuperuserAgileData> _pageFuture;
  _SuperuserAgileData? _latestData;
  _SuperuserAgileViewMode _viewMode = _SuperuserAgileViewMode.wide;
  List<CompanyBranch> _branches = const [];
  Map<String, CompanyBranch> _branchesById = const {};
  String _selectedBranchFilter = BranchFilterValue.all;

  @override
  void initState() {
    super.initState();
    _selectedDate = DateTime.now();
    _pageFuture = _loadPageData();
  }

  Future<_SuperuserAgileData> _loadPageData() async {
    final date = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final currentUser = context.read<AuthProvider>().currentUser;
    final companyId = currentUser?.companyId;

    final List<AppUser> rawSupervisors;
    final List<AppUser> rawSalesmen;
    final branches = await _firestoreService.getBranchesByCompany(companyId);
    if (mounted) {
      _branches = branches;
      _branchesById = {for (final b in branches) b.id: b};
    }

    if (companyId != null && companyId.isNotEmpty) {
      rawSupervisors = await _firestoreService.getUsersByRoleAndCompany(
        UserRole.supervisor,
        companyId,
      );
      rawSalesmen = await _firestoreService.getUsersByRoleAndCompany(
        UserRole.salesman,
        companyId,
      );
    } else {
      rawSupervisors =
          await _firestoreService.getUsersByRole(UserRole.supervisor);
      rawSalesmen =
          await _firestoreService.getUsersByRole(UserRole.salesman);
    }

    final scopedSupervisors = currentUser == null
        ? rawSupervisors.where((u) => u.active).toList()
        : BranchScopeHelper.filterUsersForViewer(
            rawSupervisors,
            viewer: currentUser,
            selectedBranchFilter: _selectedBranchFilter,
            activeOnly: true,
          );
    final scopedSalesmen = currentUser == null
        ? rawSalesmen.where((u) => u.active).toList()
        : BranchScopeHelper.filterUsersForViewer(
            rawSalesmen,
            viewer: currentUser,
            selectedBranchFilter: _selectedBranchFilter,
            activeOnly: true,
          );

    final results = await Future.wait([
      _firestoreService.getAgileTargetsByDate(date: date),
      _firestoreService.getAllAgileSubmissionsByDate(date: date),
      (companyId != null && companyId.isNotEmpty)
          ? _firestoreService.getAllRoutesByDateAndCompany(companyId, date)
          : _firestoreService.getAllRoutesByDate(date),
    ]);

    final supervisors = scopedSupervisors.toList()
      ..sort(
        (left, right) => _displayName(left).compareTo(_displayName(right)),
      );
    final salesmen = scopedSalesmen;
    final targetsBySalesman = results[0] as Map<String, AgileTarget>;
    final rawSubmissions = results[1] as Map<String, AgileSubmission>;
    final routes = results[2] as List<SalesRoute>;
    final submissionsBySalesman =
        SalesmanPerformanceHelper.buildEffectiveSubmissionsBySalesman(
          salesmen: salesmen,
          date: date,
          rawAgileSubmissions: rawSubmissions,
          routes: routes,
        );

    final salesmenBySupervisor = <String, List<AppUser>>{};
    for (final salesman in salesmen) {
      final supervisorId = salesman.supervisorId;
      if (supervisorId == null || supervisorId.isEmpty) {
        continue;
      }
      salesmenBySupervisor.putIfAbsent(supervisorId, () => []).add(salesman);
    }

    for (final team in salesmenBySupervisor.values) {
      team.sort(
        (left, right) => _displayName(left).compareTo(_displayName(right)),
      );
    }

    final summaries = supervisors
        .map(
          (supervisor) => _SupervisorAgileSummary(
            supervisor: supervisor,
            team: salesmenBySupervisor[supervisor.uid] ?? const [],
          ),
        )
        .toList();

    final loaded = _SuperuserAgileData(
      date: date,
      summaries: summaries,
      allSalesmen: salesmen,
      targetsBySalesman: targetsBySalesman,
      submissionsBySalesman: submissionsBySalesman,
    );
    if (mounted) {
      _latestData = loaded;
    }
    return loaded;
  }

  String _displayName(AppUser user) {
    final trimmedName = user.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : user.email;
  }

  Future<void> _refresh() async {
    final nextFuture = _loadPageData();
    setState(() {
      _pageFuture = nextFuture;
    });
    await nextFuture;
  }

  void _onDateChanged(DateTime newDate) {
    setState(() {
      _selectedDate = newDate;
      _pageFuture = _loadPageData();
    });
  }

  String _currentScopeLabel(List<CompanyBranch> visibleBranches) {
    if (_selectedBranchFilter == BranchFilterValue.all) {
      return visibleBranches.length > 1
          ? 'All Branches (${visibleBranches.length})'
          : 'All Scoped Teams';
    }
    for (final b in visibleBranches) {
      if (b.id == _selectedBranchFilter) {
        return b.name;
      }
    }
    return 'Filtered Branch';
  }

  Future<void> _openTargetManager(
    List<CompanyBranch> visibleBranches,
  ) async {
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;

    _SuperuserAgileData? data = _latestData;
    if (data == null) {
      try {
        data = await _pageFuture;
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please wait for team data to load first.'),
          ),
        );
        return;
      }
    }

    if (!mounted) return;

    final allowedSupervisorIds = data.summaries
        .map((s) => s.supervisor.uid)
        .where((id) => id.isNotEmpty)
        .toSet();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AgileTargetManagerDialog(
        supervisor: user,
        team: data!.allSalesmen,
        initialSelectedDate: _selectedDate,
        scopeLabel: _currentScopeLabel(visibleBranches),
        multiTeamMode: true,
        allowedSupervisorIds:
            allowedSupervisorIds.isEmpty ? null : allowedSupervisorIds,
        onTargetsImported: () {
          if (mounted) {
            _refresh();
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currency = NumberFormat.currency(symbol: '', decimalDigits: 2);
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
        title: const Text('Agile'),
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
                  setState(() {
                    _selectedBranchFilter = val;
                    _pageFuture = _loadPageData();
                  });
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Center(
              child: MediaQuery.sizeOf(context).width < 680
                  ? IconButton(
                      tooltip: 'Target Manager',
                      onPressed: () => _openTargetManager(visibleBranches),
                      icon: const Icon(Icons.tune_rounded),
                    )
                  : OutlinedButton.icon(
                      onPressed: () => _openTargetManager(visibleBranches),
                      icon: const Icon(Icons.tune_rounded, size: 18),
                      label: const Text('Target Manager'),
                    ),
            ),
          ),
        ],
      ),
      body: DeviceActivationBannerWrapper(
        child: FutureBuilder<_SuperuserAgileData>(
        future: _pageFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Unable to load superuser agile data.',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${snapshot.error}',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey.shade700),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _refresh,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            );
          }

          final data = snapshot.data!;
          final filtered = data.summaries;

          final allScopedTeam =
              data.summaries.expand((summary) => summary.team).toList();
          final overallProductiveTarget = allScopedTeam
              .map(
                (salesman) =>
                    data.targetsBySalesman[salesman.uid]
                        ?.productiveCallsTarget ??
                    0,
              )
              .fold<int>(0, (sum, value) => sum + value);
          final overallProductive = allScopedTeam
              .map(
                (salesman) =>
                    data.submissionsBySalesman[salesman.uid]?.productiveCalls ??
                    0,
              )
              .fold<int>(0, (sum, value) => sum + value);
          final overallSttTarget = allScopedTeam
              .map(
                (salesman) =>
                    data.targetsBySalesman[salesman.uid]?.sttTarget ?? 0.0,
              )
              .fold<double>(0.0, (sum, value) => sum + value);
          final overallSale = allScopedTeam
              .map(
                (salesman) =>
                    data.submissionsBySalesman[salesman.uid]?.sttActual ?? 0.0,
              )
              .fold<double>(0.0, (sum, value) => sum + value);

          if (data.summaries.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(24),
                children: const [
                  SizedBox(height: 120),
                  Icon(Icons.supervisor_account_outlined, size: 48),
                  SizedBox(height: 16),
                  Text('No supervisors found.', textAlign: TextAlign.center),
                ],
              ),
            );
          }

          return LayoutBuilder(
            builder: (context, constraints) {
              final columns = DashboardCardTheme.responsiveColumns(
                constraints.maxWidth,
                maxColumns: _viewMode == _SuperuserAgileViewMode.compact ? 4 : 3,
                minCardWidth:
                    _viewMode == _SuperuserAgileViewMode.compact ? 290 : 340,
              );
              const spacing = 14.0;
              const horizontalListPadding = 32.0;
              final scrollbarCompensation = kIsWeb ? 14.0 : 0.0;
              final availableWidth =
                  constraints.maxWidth -
                  horizontalListPadding -
                  ((columns - 1) * spacing) -
                  scrollbarCompensation;
              final cardWidth = (availableWidth / columns)
                  .floorToDouble()
                  .clamp(0.0, constraints.maxWidth);

              return RefreshIndicator(
                onRefresh: _refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DateSelectorWidget(
                            initialDate: _selectedDate,
                            onDateChanged: _onDateChanged,
                          ),
                          const SizedBox(height: 12),
                          LayoutBuilder(
                            builder: (context, headerConstraints) {
                              final compactHeader = headerConstraints.maxWidth <
                                  760;

                              final headerText = Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Supervisor Agile Overview',
                                    style: Theme.of(context).textTheme.titleLarge,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${data.summaries.length} supervisor${data.summaries.length == 1 ? '' : 's'} • Date: ${data.date}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(color: Colors.grey.shade700),
                                  ),
                                ],
                              );

                              final toggle = _AgileViewToggle(
                                mode: _viewMode,
                                onChanged: (mode) {
                                  setState(() {
                                    _viewMode = mode;
                                  });
                                },
                              );

                              if (compactHeader) {
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    headerText,
                                    const SizedBox(height: 10),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: toggle,
                                    ),
                                  ],
                                );
                              }

                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: headerText),
                                  const SizedBox(width: 12),
                                  toggle,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 12),
                          LayoutBuilder(
                            builder: (context, kpiConstraints) {
                              final prodRatio = overallProductiveTarget > 0
                                  ? overallProductive / overallProductiveTarget
                                  : 0.0;
                              final salesRatio = overallSttTarget > 0
                                  ? overallSale / overallSttTarget
                                  : 0.0;

                              final prodTargetCard = DashboardHeroKpiCard(
                                label: 'Prod. Calls Target',
                                value: '$overallProductiveTarget',
                                subtitle:
                                    '${allScopedTeam.length} active salesm${allScopedTeam.length == 1 ? 'an' : 'en'}',
                                icon: Icons.flag_rounded,
                                accentColor: const Color(0xFF4F46E5),
                              );
                              final prodActualCard = DashboardHeroKpiCard(
                                label: 'Actual Prod. Calls',
                                value: '$overallProductive',
                                subtitle: overallProductiveTarget > 0
                                    ? '${(prodRatio * 100).toStringAsFixed(1)}% of target • ${prodRatio.toStringAsFixed(2)}x'
                                    : 'No target set',
                                icon: Icons.storefront_rounded,
                                accentColor: const Color(0xFF2563EB),
                              );
                              final salesTargetCard = DashboardHeroKpiCard(
                                label: 'Sales Target',
                                value: '₱${currency.format(overallSttTarget)}',
                                subtitle: 'Overall daily STT goal',
                                icon: Icons.track_changes_rounded,
                                accentColor: const Color(0xFF7C3AED),
                              );
                              final salesActualCard = DashboardHeroKpiCard(
                                label: 'Actual Sales',
                                value: '₱${currency.format(overallSale)}',
                                subtitle: overallSttTarget > 0
                                    ? '${(salesRatio * 100).toStringAsFixed(1)}% of target • ${salesRatio.toStringAsFixed(2)}x'
                                    : 'No target set',
                                icon: Icons.payments_rounded,
                                accentColor: const Color(0xFF0D9488),
                              );

                              if (kpiConstraints.maxWidth >= 960) {
                                return IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(child: prodTargetCard),
                                      const SizedBox(width: 10),
                                      Expanded(child: prodActualCard),
                                      const SizedBox(width: 10),
                                      Expanded(child: salesTargetCard),
                                      const SizedBox(width: 10),
                                      Expanded(child: salesActualCard),
                                    ],
                                  ),
                                );
                              }

                              if (kpiConstraints.maxWidth >= 520) {
                                return Column(
                                  children: [
                                    IntrinsicHeight(
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Expanded(child: prodTargetCard),
                                          const SizedBox(width: 10),
                                          Expanded(child: prodActualCard),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    IntrinsicHeight(
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Expanded(child: salesTargetCard),
                                          const SizedBox(width: 10),
                                          Expanded(child: salesActualCard),
                                        ],
                                      ),
                                    ),
                                  ],
                                );
                              }

                              return Column(
                                children: [
                                  prodTargetCard,
                                  const SizedBox(height: 10),
                                  prodActualCard,
                                  const SizedBox(height: 10),
                                  salesTargetCard,
                                  const SizedBox(height: 10),
                                  salesActualCard,
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: filtered.map((summary) {
                        final teamProductiveTarget = summary.team
                            .map(
                              (salesman) =>
                                  data
                                      .targetsBySalesman[salesman.uid]
                                      ?.productiveCallsTarget ??
                                  0,
                            )
                            .fold<int>(0, (sum, value) => sum + value);
                        final teamProductiveActual = summary.team
                            .map(
                              (salesman) =>
                                  data
                                      .submissionsBySalesman[salesman.uid]
                                      ?.productiveCalls ??
                                  0,
                            )
                            .fold<int>(0, (sum, value) => sum + value);
                        final teamSttTarget = summary.team
                            .map(
                              (salesman) =>
                                  data
                                      .targetsBySalesman[salesman.uid]
                                      ?.sttTarget ??
                                  0.0,
                            )
                            .fold<double>(0.0, (sum, value) => sum + value);
                        final teamSttActual = summary.team
                            .map(
                              (salesman) =>
                                  data
                                      .submissionsBySalesman[salesman.uid]
                                      ?.sttActual ??
                                  0.0,
                            )
                            .fold<double>(0.0, (sum, value) => sum + value);

                        return SizedBox(
                          width: cardWidth,
                          child: _SupervisorAggregateCard(
                            summary: summary,
                            mode: _viewMode,
                            branchLabel: BranchScopeHelper.branchSummaryForUser(
                              summary.supervisor,
                              _branchesById,
                            ),
                            productiveTarget: teamProductiveTarget,
                            productiveActual: teamProductiveActual,
                            sttTarget: teamSttTarget,
                            sttActual: teamSttActual,
                            targetsBySalesman: data.targetsBySalesman,
                            submissionsBySalesman: data.submissionsBySalesman,
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
      ),
    );
  }
}

class _SupervisorAggregateCard extends StatelessWidget {
  final _SupervisorAgileSummary summary;
  final _SuperuserAgileViewMode mode;
  final String branchLabel;
  final int productiveTarget;
  final int productiveActual;
  final double sttTarget;
  final double sttActual;
  final Map<String, AgileTarget> targetsBySalesman;
  final Map<String, AgileSubmission> submissionsBySalesman;

  const _SupervisorAggregateCard({
    required this.summary,
    required this.mode,
    required this.branchLabel,
    required this.productiveTarget,
    required this.productiveActual,
    required this.sttTarget,
    required this.sttActual,
    required this.targetsBySalesman,
    required this.submissionsBySalesman,
  });

  void _openSalesmanPreview(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _SalesmanPerformancePreviewPage(
          summary: summary,
          targetsBySalesman: targetsBySalesman,
          submissionsBySalesman: submissionsBySalesman,
        ),
      ),
    );
  }

  String _displayName(AppUser user) {
    final trimmedName = user.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : user.email;
  }

  double _indexValue({required double actual, required double target}) {
    if (target <= 0) return 0;
    return actual / target;
  }

  @override
  Widget build(BuildContext context) {
    final currency = NumberFormat.currency(symbol: '', decimalDigits: 2);
    final productiveIndex = _indexValue(
      actual: productiveActual.toDouble(),
      target: productiveTarget.toDouble(),
    );
    final sttIndex = _indexValue(actual: sttActual, target: sttTarget);
    final productivePercent = productiveIndex * 100;
    final sttPercent = sttIndex * 100;

    return Container(
      decoration: DashboardCardTheme.elevatedCardDecoration(),
      padding: EdgeInsets.all(mode == _SuperuserAgileViewMode.wide ? 16 : 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              UserAvatar(
                profilePicUrl: summary.supervisor.profilePic,
                displayName: _displayName(summary.supervisor),
                radius: mode == _SuperuserAgileViewMode.wide ? 21 : 17,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _displayName(summary.supervisor),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize:
                            mode == _SuperuserAgileViewMode.wide ? 15.5 : 14,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Text(
                          '${summary.team.length} salesmen',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF64748B),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (branchLabel != 'Unassigned')
                          Text(
                            '• $branchLabel',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFF64748B),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              DashboardPill.status(active: summary.supervisor.active),
            ],
          ),
          const SizedBox(height: 12),
          if (mode == _SuperuserAgileViewMode.wide) ...[
            LayoutBuilder(
              builder: (context, constraints) {
                final stacked = constraints.maxWidth < 280;

                final productiveBox = DashboardMetricTile(
                  icon: Icons.storefront_outlined,
                  accentColor: const Color(0xFF2563EB),
                  label: 'Prod. Calls (Actual / Target)',
                  value: '$productiveActual / $productiveTarget',
                  subtitle:
                      'Index ${productiveIndex.toStringAsFixed(2)}x • ${productivePercent.toStringAsFixed(1)}%',
                  progressPercent: productivePercent,
                );

                final sttBox = DashboardMetricTile(
                  icon: Icons.payments_outlined,
                  accentColor: const Color(0xFF0D9488),
                  label: 'STT (Actual / Target)',
                  value:
                      '${currency.format(sttActual)} / ${currency.format(sttTarget)}',
                  subtitle:
                      'Index ${sttIndex.toStringAsFixed(2)}x • ${sttPercent.toStringAsFixed(1)}%',
                  progressPercent: sttPercent,
                );

                if (stacked) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      productiveBox,
                      const SizedBox(height: 8),
                      sttBox,
                    ],
                  );
                }

                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: productiveBox),
                      const SizedBox(width: 10),
                      Expanded(child: sttBox),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => _openSalesmanPreview(context),
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: const Text('Preview Salesman Performance'),
              ),
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: DashboardMetricTile(
                    icon: Icons.storefront_outlined,
                    accentColor: const Color(0xFF2563EB),
                    label: 'Prod. Calls',
                    value: '$productiveActual / $productiveTarget',
                    subtitle: '${productivePercent.toStringAsFixed(1)}%',
                    progressPercent: productivePercent,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: DashboardMetricTile(
                    icon: Icons.payments_outlined,
                    accentColor: const Color(0xFF0D9488),
                    label: 'STT Sale',
                    value: currency.format(sttActual),
                    subtitle: '${sttPercent.toStringAsFixed(1)}%',
                    progressPercent: sttPercent,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _openSalesmanPreview(context),
                icon: const Icon(Icons.open_in_new_rounded, size: 15),
                label: const Text('Salesmen'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SalesmanPerformancePreviewPage extends StatelessWidget {
  final _SupervisorAgileSummary summary;
  final Map<String, AgileTarget> targetsBySalesman;
  final Map<String, AgileSubmission> submissionsBySalesman;

  const _SalesmanPerformancePreviewPage({
    required this.summary,
    required this.targetsBySalesman,
    required this.submissionsBySalesman,
  });

  String _displayName(AppUser user) {
    final trimmedName = user.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : user.displaySalesmanCode;
  }

  @override
  Widget build(BuildContext context) {
    final currency = NumberFormat.currency(symbol: '', decimalDigits: 2);
    return Scaffold(
      appBar: AppBar(
        title: Text('Salesmen: ${_displayName(summary.supervisor)}'),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth;
          final columns = DashboardCardTheme.responsiveColumns(
            maxWidth,
            maxColumns: 4,
            minCardWidth: 320,
          );
          const spacing = 14.0;
          const horizontalPadding = 32.0;
          final availableWidth =
              maxWidth - horizontalPadding - ((columns - 1) * spacing);
          final cardWidth = (availableWidth / columns)
              .floorToDouble()
              .clamp(0.0, maxWidth);

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: summary.team.map((salesman) {
                final submission = submissionsBySalesman[salesman.uid];
                final target = targetsBySalesman[salesman.uid];
                final productiveActual = submission?.productiveCalls ?? 0;
                final sttActual = submission?.sttActual ?? 0.0;
                final productiveTarget = target?.productiveCallsTarget ?? 0;
                final sttTarget = target?.sttTarget ?? 0.0;
                final productiveIndex = productiveTarget == 0
                    ? 0.0
                    : productiveActual / productiveTarget;
                final sttIndex = sttTarget == 0 ? 0.0 : sttActual / sttTarget;
                final prodPct = productiveIndex * 100;
                final sttPct = sttIndex * 100;

                return SizedBox(
                  width: cardWidth,
                  child: Container(
                    decoration: DashboardCardTheme.elevatedCardDecoration(),
                    padding: const EdgeInsets.all(15),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            UserAvatar(
                              profilePicUrl: salesman.profilePic,
                              displayName: _displayName(salesman),
                              radius: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _displayName(salesman),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFF0F172A),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  DashboardPill.code(
                                    salesman.displaySalesmanCode,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            DashboardPill.status(active: salesman.active),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: DashboardMetricTile(
                                icon: Icons.storefront_outlined,
                                accentColor: const Color(0xFF2563EB),
                                label: 'Prod. Calls',
                                value: '$productiveActual / $productiveTarget',
                                subtitle:
                                    '${productiveIndex.toStringAsFixed(2)}x • ${prodPct.toStringAsFixed(1)}%',
                                progressPercent: prodPct,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: DashboardMetricTile(
                                icon: Icons.payments_outlined,
                                accentColor: const Color(0xFF0D9488),
                                label: 'STT',
                                value:
                                    '${currency.format(sttActual)} / ${currency.format(sttTarget)}',
                                subtitle:
                                    '${sttIndex.toStringAsFixed(2)}x • ${sttPct.toStringAsFixed(1)}%',
                                progressPercent: sttPct,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          );
        },
      ),
    );
  }
}

class _AgileViewToggle extends StatelessWidget {
  final _SuperuserAgileViewMode mode;
  final ValueChanged<_SuperuserAgileViewMode> onChanged;

  const _AgileViewToggle({required this.mode, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final isExpanded = MediaQuery.sizeOf(context).width >= 700;
    return ToggleButtons(
      constraints: const BoxConstraints(minWidth: 40, minHeight: 36),
      isSelected: [
        mode == _SuperuserAgileViewMode.wide,
        mode == _SuperuserAgileViewMode.compact,
      ],
      onPressed: (index) {
        onChanged(
          index == 0
              ? _SuperuserAgileViewMode.wide
              : _SuperuserAgileViewMode.compact,
        );
      },
      children: [
        Tooltip(
          message: 'Wide view',
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: isExpanded
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.view_agenda_outlined),
                      SizedBox(width: 6),
                      Text('Wide'),
                    ],
                  )
                : const Icon(Icons.view_agenda_outlined),
          ),
        ),
        Tooltip(
          message: 'Compact view',
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: isExpanded
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.view_list_outlined),
                      SizedBox(width: 6),
                      Text('Compact'),
                    ],
                  )
                : const Icon(Icons.view_list_outlined),
          ),
        ),
      ],
    );
  }
}

class _SummaryMetricCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;

  const _SummaryMetricCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: color.withValues(alpha: 0.16),
              foregroundColor: color,
              child: Icon(icon),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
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

class _MetricWithIndexBox extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final double indexValue;

  const _MetricWithIndexBox({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    required this.indexValue,
  });

  @override
  Widget build(BuildContext context) {
    final percent = (indexValue * 100).toStringAsFixed(1);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: iconColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            Text(
              'Index ${indexValue.toStringAsFixed(2)}x • $percent%',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Colors.blueGrey.shade700,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompactIndexIcon extends StatelessWidget {
  final IconData icon;
  final String label;
  final double percent;
  final Color color;

  const _CompactIndexIcon({
    required this.icon,
    required this.label,
    required this.percent,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '$label ${percent.toStringAsFixed(1)}%',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: Colors.blueGrey.shade700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusTag extends StatelessWidget {
  final bool active;

  const _StatusTag({required this.active});

  @override
  Widget build(BuildContext context) {
    final bgColor = active ? Colors.green.shade50 : Colors.orange.shade50;
    final fgColor = active ? Colors.green.shade700 : Colors.orange.shade700;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        active ? 'Active' : 'Inactive',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: fgColor,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SuperuserAgileData {
  final String date;
  final List<_SupervisorAgileSummary> summaries;
  final List<AppUser> allSalesmen;
  final Map<String, AgileTarget> targetsBySalesman;
  final Map<String, AgileSubmission> submissionsBySalesman;

  const _SuperuserAgileData({
    required this.date,
    required this.summaries,
    required this.allSalesmen,
    required this.targetsBySalesman,
    required this.submissionsBySalesman,
  });
}

class _SupervisorAgileSummary {
  final AppUser supervisor;
  final List<AppUser> team;

  const _SupervisorAgileSummary({required this.supervisor, required this.team});
}
