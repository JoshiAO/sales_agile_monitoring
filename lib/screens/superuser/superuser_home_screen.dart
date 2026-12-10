import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/screens/superuser/superuser_team_preview_screen.dart';
import 'package:compact_sales_monitoring/screens/superuser/superuser_calls_view_screen.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/salesman_performance_helper.dart';
import 'package:compact_sales_monitoring/widgets/branch_filter_bar.dart';
import 'package:compact_sales_monitoring/widgets/dashboard_card_theme.dart';
import 'package:compact_sales_monitoring/widgets/date_selector_widget.dart';
import 'package:compact_sales_monitoring/widgets/loading_skeletons.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

enum _SuperuserCardMode { wide, compact }

class SuperuserHomeScreen extends StatefulWidget {
  const SuperuserHomeScreen({super.key});

  @override
  State<SuperuserHomeScreen> createState() => _SuperuserHomeScreenState();
}

class _SuperuserHomeScreenState extends State<SuperuserHomeScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  late DateTime _selectedDate;
  late Future<_SuperuserHomeData> _homeDataFuture;
  _SuperuserCardMode _cardMode = _SuperuserCardMode.wide;
  List<CompanyBranch> _branches = const [];
  Map<String, CompanyBranch> _branchesById = const {};
  String _selectedBranchFilter = BranchFilterValue.all;

  @override
  void initState() {
    super.initState();
    _selectedDate = DateTime.now();
    _homeDataFuture = _loadHomeData();
  }

  Future<_SuperuserHomeData> _loadHomeData() async {
    final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final currentUser = context.read<AuthProvider>().currentUser;
    final companyId = currentUser?.companyId?.trim();

    final results = await Future.wait([
      (companyId != null && companyId.isNotEmpty)
          ? _firestoreService.getUsersByRoleAndCompany(
              UserRole.supervisor,
              companyId,
            )
          : _firestoreService.getUsersByRole(UserRole.supervisor),
      (companyId != null && companyId.isNotEmpty)
          ? _firestoreService.getUsersByRoleAndCompany(
              UserRole.salesman,
              companyId,
            )
          : _firestoreService.getUsersByRole(UserRole.salesman),
      (companyId != null && companyId.isNotEmpty)
          ? _firestoreService.getAllRoutesByDateAndCompany(companyId, dateStr)
          : _firestoreService.getAllRoutesByDate(dateStr),
      _firestoreService.getAllAgileSubmissionsByDate(date: dateStr),
      _firestoreService.getBranchesByCompany(companyId),
    ]);

    final rawSupervisors = (results[0] as List<AppUser>).toList();
    final rawSalesmen = (results[1] as List<AppUser>).toList();
    final routes = results[2] as List<SalesRoute>;
    final rawSubmissions = results[3] as Map<String, AgileSubmission>;
    final branches = results[4] as List<CompanyBranch>;
    if (mounted) {
      _branches = branches;
      _branchesById = {for (final b in branches) b.id: b};
    }

    final supervisors = currentUser == null
        ? rawSupervisors.where((u) => u.active).toList()
        : BranchScopeHelper.filterUsersForViewer(
            rawSupervisors,
            viewer: currentUser,
            selectedBranchFilter: _selectedBranchFilter,
            activeOnly: true,
          );
    final salesmen = currentUser == null
        ? rawSalesmen.where((u) => u.active).toList()
        : BranchScopeHelper.filterUsersForViewer(
            rawSalesmen,
            viewer: currentUser,
            selectedBranchFilter: _selectedBranchFilter,
            activeOnly: true,
          );
    final submissionsBySalesman =
        SalesmanPerformanceHelper.buildEffectiveSubmissionsBySalesman(
          salesmen: salesmen,
          date: dateStr,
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

    final routesBySalesman = <String, SalesRoute>{};
    for (final route in routes) {
      final existing = routesBySalesman[route.salesmanId];
      if (existing == null ||
          _routeSortTime(route).isAfter(_routeSortTime(existing))) {
        routesBySalesman[route.salesmanId] = route;
      }
    }

    supervisors.sort(
      (left, right) => _displayName(left).compareTo(_displayName(right)),
    );

    final summaries = supervisors
        .map(
          (supervisor) => _SupervisorSummary(
            supervisor: supervisor,
            assignedSalesmen: (salesmenBySupervisor[supervisor.uid] ?? [])
              ..sort(
                (left, right) =>
                    _displayName(left).compareTo(_displayName(right)),
              ),
          ),
        )
        .toList();

    return _SuperuserHomeData(
      selectedDate: _selectedDate,
      routesBySalesman: routesBySalesman,
      submissionsBySalesman: submissionsBySalesman,
      supervisorSummaries: summaries,
    );
  }

  DateTime _routeSortTime(SalesRoute route) {
    if (route.hasLastCall) {
      return route.last.timestamp;
    }
    if (route.hasFirstCall) {
      return route.first.timestamp;
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  String _displayName(AppUser user) {
    final trimmedName = user.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : user.email;
  }

  Future<void> _refresh() async {
    final nextFuture = _loadHomeData();
    setState(() {
      _homeDataFuture = nextFuture;
    });
    await nextFuture;
  }

  int _cardsPerRow(double maxWidth) {
    return DashboardCardTheme.responsiveColumns(
      maxWidth,
      maxColumns: _cardMode == _SuperuserCardMode.compact ? 4 : 3,
      minCardWidth: _cardMode == _SuperuserCardMode.compact ? 300 : 350,
    );
  }

  void _onDateChanged(DateTime newDate) {
    setState(() {
      _selectedDate = newDate;
      _homeDataFuture = _loadHomeData();
    });
  }

  void _openTeamPreview({
    required AppUser supervisor,
    required DateTime selectedDate,
  }) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SuperuserTeamPreviewScreen(
          supervisor: supervisor,
          selectedDate: selectedDate,
          selectedBranchFilter: _selectedBranchFilter,
        ),
      ),
    );
  }

  void _openCallsPreview({
    required AppUser supervisor,
    required DateTime selectedDate,
  }) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SuperuserCallsViewScreen(
          supervisor: supervisor,
          selectedDate: selectedDate,
          selectedBranchFilter: _selectedBranchFilter,
        ),
      ),
    );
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
        title: const Text('Home'),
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
                    _homeDataFuture = _loadHomeData();
                  });
                },
              ),
            ),
          if (!kIsWeb)
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Center(
                child: GestureDetector(
                  onTap: () {
                    context.read<AuthProvider>().logout();
                  },
                  child: const Text('Logout', style: TextStyle(fontSize: 14)),
                ),
              ),
            ),
        ],
      ),
      body: DeviceActivationBannerWrapper(
        child: FutureBuilder<_SuperuserHomeData>(
        future: _homeDataFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const CardsLoadingSkeleton(cardCount: 5);
          }

          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Unable to load supervisor team summaries.',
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

          return LayoutBuilder(
            builder: (context, constraints) {
              final columns = _cardsPerRow(constraints.maxWidth);
              const spacing = 12.0;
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
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Supervisor Team Summary',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleLarge,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${data.supervisorSummaries.length} supervisor${data.supervisorSummaries.length == 1 ? '' : 's'}',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            color: Colors.grey.shade700,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              _CardModeToggle(
                                mode: _cardMode,
                                onModeChanged: (mode) {
                                  setState(() {
                                    _cardMode = mode;
                                  });
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: data.supervisorSummaries.map((summary) {
                        return SizedBox(
                          width: cardWidth,
                          child: _SupervisorSummaryCard(
                            summary: summary,
                            cardMode: _cardMode,
                            routesBySalesman: data.routesBySalesman,
                            submissionsBySalesman: data.submissionsBySalesman,
                            branchLabel: BranchScopeHelper.branchSummaryForUser(
                              summary.supervisor,
                              _branchesById,
                            ),
                            onPreviewTeam: () {
                              _openTeamPreview(
                                supervisor: summary.supervisor,
                                selectedDate: data.selectedDate,
                              );
                            },
                            onPreviewCalls: () {
                              _openCallsPreview(
                                supervisor: summary.supervisor,
                                selectedDate: data.selectedDate,
                              );
                            },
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

class _SupervisorSummaryCard extends StatelessWidget {
  final _SupervisorSummary summary;
  final _SuperuserCardMode cardMode;
  final Map<String, SalesRoute> routesBySalesman;
  final Map<String, AgileSubmission> submissionsBySalesman;
  final String branchLabel;
  final VoidCallback onPreviewTeam;
  final VoidCallback onPreviewCalls;

  const _SupervisorSummaryCard({
    required this.summary,
    required this.cardMode,
    required this.routesBySalesman,
    required this.submissionsBySalesman,
    required this.branchLabel,
    required this.onPreviewTeam,
    required this.onPreviewCalls,
  });

  String get _displayName {
    final trimmedName = summary.supervisor.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : summary.supervisor.email;
  }

  int get _teamSize => summary.assignedSalesmen.length;

  int get _activeTeamSize =>
      summary.assignedSalesmen.where((salesman) => salesman.active).length;

  int get _inactiveTeamSize => _teamSize - _activeTeamSize;

  int get _firstCallSuccessCount => summary.assignedSalesmen
      .where((salesman) => routesBySalesman[salesman.uid]?.hasFirstCall == true)
      .length;

  int get _lastCallSuccessCount => summary.assignedSalesmen
      .where((salesman) => routesBySalesman[salesman.uid]?.hasLastCall == true)
      .length;

  int get _actualProductiveCallsTotal => summary.assignedSalesmen.fold(
    0,
    (total, salesman) =>
        total + (submissionsBySalesman[salesman.uid]?.productiveCalls ?? 0),
  );

  double get _actualSttTotal => summary.assignedSalesmen.fold(
    0.0,
    (total, salesman) =>
        total + (submissionsBySalesman[salesman.uid]?.sttActual ?? 0.0),
  );

  String get _actualSttTotalText =>
      NumberFormat('#,##0.00').format(_actualSttTotal);

  String get _actualSttCompactText {
    if (_actualSttTotal >= 1000000) {
      return '${NumberFormat('#,##0.00').format(_actualSttTotal / 1000000)}M';
    } else if (_actualSttTotal >= 1000) {
      return '${NumberFormat('#,##0.00').format(_actualSttTotal / 1000)}K';
    } else {
      return NumberFormat('#,##0.00').format(_actualSttTotal);
    }
  }

  List<_SuccessfulCallEntry> _successfulCalls({required bool isFirst}) {
    final entries = <_SuccessfulCallEntry>[];

    for (final salesman in summary.assignedSalesmen) {
      final route = routesBySalesman[salesman.uid];
      if (route == null) continue;

      final hasCall = isFirst ? route.hasFirstCall : route.hasLastCall;
      if (!hasCall) continue;

      final trimmedName = salesman.name?.trim() ?? '';
      final displayName = trimmedName.isNotEmpty
          ? '$trimmedName (${salesman.displaySalesmanCode})'
          : salesman.displaySalesmanCode;
      final point = isFirst ? route.first : route.last;

      entries.add(
        _SuccessfulCallEntry(
          salesmanName: displayName,
          timestamp: point.timestamp,
          imageUrl: point.imageUrl,
        ),
      );
    }

    entries.sort(
      (a, b) => isFirst
          ? a.timestamp.compareTo(b.timestamp)
          : b.timestamp.compareTo(a.timestamp),
    );
    return entries;
  }

  Future<void> _showCallImagePreview(
    BuildContext context, {
    required String imageUrl,
    required String title,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700, maxHeight: 520),
          child: InteractiveViewer(
            child: Image.network(
              imageUrl,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) => const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Unable to load image preview.'),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showSuccessfulCallsDialog(
    BuildContext context, {
    required bool isFirst,
  }) async {
    final entries = _successfulCalls(isFirst: isFirst);
    final title =
        isFirst ? 'Successfull First Calls' : 'Successfull Last Calls';
    final timeFormat = DateFormat('MMM d, yyyy h:mm a');

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final screenSize = MediaQuery.of(dialogContext).size;
        final desiredWidth = screenSize.width * 0.4;
        final dialogWidth = desiredWidth.clamp(340.0, 860.0).toDouble();

        return Dialog(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: dialogWidth,
              maxHeight: screenSize.height * 0.75,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(dialogContext).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: entries.isEmpty
                        ? const Center(child: Text('No successful calls yet.'))
                        : ListView.separated(
                            itemCount: entries.length,
                          separatorBuilder: (context, index) =>
                                const SizedBox(height: 8),
                            itemBuilder: (context, index) {
                              final entry = entries[index];
                              final label =
                                  isFirst ? 'First Call' : 'Last Call';

                              return Card(
                                margin: EdgeInsets.zero,
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              entry.salesmanName,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              '$label: ${timeFormat.format(entry.timestamp)}',
                                              style: TextStyle(
                                                color: Colors.grey.shade800,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton(
                                        onPressed: entry.imageUrl.isEmpty
                                            ? null
                                            : () => _showCallImagePreview(
                                                dialogContext,
                                                imageUrl: entry.imageUrl,
                                                title:
                                                    '${entry.salesmanName} - $label',
                                              ),
                                        child: Text(
                                          entry.imageUrl.isEmpty
                                              ? 'No Image'
                                              : 'Preview',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: const Text('Close'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildWideCard(BuildContext context) {
    final firstPct =
        _teamSize > 0 ? (_firstCallSuccessCount / _teamSize) * 100.0 : 0.0;
    final lastPct =
        _teamSize > 0 ? (_lastCallSuccessCount / _teamSize) * 100.0 : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            UserAvatar(
              profilePicUrl: summary.supervisor.profilePic,
              displayName: _displayName,
              radius: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      DashboardPill.status(
                        active: true,
                        customLabel: 'Active $_activeTeamSize',
                      ),
                      if (_inactiveTeamSize > 0)
                        DashboardPill.status(
                          active: false,
                          customLabel: 'Inactive $_inactiveTeamSize',
                        ),
                      if (branchLabel != 'Unassigned')
                        DashboardPill(
                          label: branchLabel,
                          backgroundColor: const Color(0xFFF1F5F9),
                          foregroundColor: const Color(0xFF475569),
                          icon: Icons.account_tree_outlined,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final compactRow = constraints.maxWidth < 320;
            final tiles = [
              DashboardMetricTile(
                label: 'Salesmen',
                value: '$_teamSize',
                icon: Icons.groups_outlined,
                accentColor: const Color(0xFF4F46E5),
              ),
              DashboardMetricTile(
                label: 'Prod. Calls',
                value: '$_actualProductiveCallsTotal',
                icon: Icons.storefront_outlined,
                accentColor: const Color(0xFF0284C7),
              ),
              DashboardMetricTile(
                label: 'Actual STT',
                value: _actualSttTotalText,
                icon: Icons.payments_outlined,
                accentColor: const Color(0xFF059669),
              ),
            ];
            if (compactRow) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  tiles[0],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: tiles[1]),
                      const SizedBox(width: 8),
                      Expanded(child: tiles[2]),
                    ],
                  ),
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: tiles[0]),
                const SizedBox(width: 8),
                Expanded(child: tiles[1]),
                const SizedBox(width: 8),
                Expanded(flex: 2, child: tiles[2]),
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _showSuccessfulCallsDialog(context, isFirst: true),
                child: DashboardMetricTile(
                  label: 'First Calls',
                  value: '$_firstCallSuccessCount / $_teamSize',
                  subtitle: '${firstPct.toStringAsFixed(0)}% logged • Tap to view',
                  icon: Icons.outlined_flag_rounded,
                  accentColor: const Color(0xFF16A34A),
                  progressPercent: firstPct,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () =>
                    _showSuccessfulCallsDialog(context, isFirst: false),
                child: DashboardMetricTile(
                  label: 'Last Calls',
                  value: '$_lastCallSuccessCount / $_teamSize',
                  subtitle: '${lastPct.toStringAsFixed(0)}% logged • Tap to view',
                  icon: Icons.flag_rounded,
                  accentColor: const Color(0xFFDC2626),
                  progressPercent: lastPct,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: onPreviewTeam,
                icon: const Icon(Icons.groups_2_outlined, size: 17),
                label: const Text('Team Preview'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: onPreviewCalls,
                icon: const Icon(Icons.call_outlined, size: 17),
                label: const Text('Calls Preview'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCompactCard(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            UserAvatar(
              profilePicUrl: summary.supervisor.profilePic,
              displayName: _displayName,
              radius: 17,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  if (branchLabel != 'Unassigned')
                    Text(
                      branchLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF64748B),
                      ),
                    ),
                ],
              ),
            ),
            DashboardPill.status(
              active: _activeTeamSize > 0,
              customLabel: '$_activeTeamSize/$_teamSize',
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            DashboardPill(
              label: '1st: $_firstCallSuccessCount',
              backgroundColor: const Color(0xFFECFDF5),
              foregroundColor: const Color(0xFF047857),
              icon: Icons.outlined_flag_rounded,
            ),
            DashboardPill(
              label: 'Last: $_lastCallSuccessCount',
              backgroundColor: const Color(0xFFFEF2F2),
              foregroundColor: const Color(0xFFB91C1C),
              icon: Icons.flag_rounded,
            ),
            DashboardPill(
              label: 'PC: $_actualProductiveCallsTotal',
              backgroundColor: const Color(0xFFEFF6FF),
              foregroundColor: const Color(0xFF1D4ED8),
              icon: Icons.storefront_outlined,
            ),
            DashboardPill(
              label: 'STT: $_actualSttCompactText',
              backgroundColor: const Color(0xFFF0FDF4),
              foregroundColor: const Color(0xFF15803D),
              icon: Icons.payments_outlined,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: onPreviewTeam,
                child: const Text('Team Preview'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.tonal(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: onPreviewCalls,
                child: const Text('Calls Preview'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: DashboardCardTheme.elevatedCardDecoration(),
      padding: EdgeInsets.all(cardMode == _SuperuserCardMode.wide ? 16 : 14),
      child: cardMode == _SuperuserCardMode.wide
          ? _buildWideCard(context)
          : _buildCompactCard(context),
    );
  }
}

class _CardModeToggle extends StatelessWidget {
  final _SuperuserCardMode mode;
  final ValueChanged<_SuperuserCardMode> onModeChanged;

  const _CardModeToggle({required this.mode, required this.onModeChanged});

  @override
  Widget build(BuildContext context) {
    final isExpanded = MediaQuery.sizeOf(context).width >= 700;
    return ToggleButtons(
      constraints: const BoxConstraints(minWidth: 40, minHeight: 36),
      isSelected: [
        mode == _SuperuserCardMode.wide,
        mode == _SuperuserCardMode.compact,
      ],
      onPressed: (index) {
        onModeChanged(
          index == 0 ? _SuperuserCardMode.wide : _SuperuserCardMode.compact,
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

class _MetricCell extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback? onTap;

  const _MetricCell({required this.label, required this.value, this.onTap});

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            label,
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          Text(
            value,
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: Colors.grey.shade800),
          ),
        ],
      ),
    );

    if (onTap == null) {
      return content;
    }

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: content,
    );
  }
}

class _CompactMetric extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String value;

  const _CompactMetric({
    required this.icon,
    required this.value,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 16, color: iconColor ?? Colors.grey.shade700),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

class _TeamStatusChip extends StatelessWidget {
  final String label;
  final Color backgroundColor;
  final Color foregroundColor;

  const _TeamStatusChip({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foregroundColor,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SuperuserHomeData {
  final DateTime selectedDate;
  final Map<String, SalesRoute> routesBySalesman;
  final Map<String, AgileSubmission> submissionsBySalesman;
  final List<_SupervisorSummary> supervisorSummaries;

  const _SuperuserHomeData({
    required this.selectedDate,
    required this.routesBySalesman,
    required this.submissionsBySalesman,
    required this.supervisorSummaries,
  });
}

class _SupervisorSummary {
  final AppUser supervisor;
  final List<AppUser> assignedSalesmen;

  const _SupervisorSummary({
    required this.supervisor,
    required this.assignedSalesmen,
  });
}

class _SuccessfulCallEntry {
  final String salesmanName;
  final DateTime timestamp;
  final String imageUrl;

  const _SuccessfulCallEntry({
    required this.salesmanName,
    required this.timestamp,
    required this.imageUrl,
  });
}
