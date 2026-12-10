import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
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
import 'package:compact_sales_monitoring/widgets/branch_filter_bar.dart';
import 'package:compact_sales_monitoring/widgets/dashboard_card_theme.dart';
import 'package:compact_sales_monitoring/widgets/route_detail_modal.dart';
import 'package:compact_sales_monitoring/widgets/loading_skeletons.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

class SupervisorHomeScreen extends StatefulWidget {
  const SupervisorHomeScreen({super.key});

  @override
  State<SupervisorHomeScreen> createState() => _SupervisorHomeScreenState();
}

class _SupervisorHomeScreenState extends State<SupervisorHomeScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  late Future<_SupervisorHomeData> _homeDataFuture;
  _SupervisorCardMode _cardMode = _SupervisorCardMode.wide;
  bool _showNotificationsPanel = false;
  bool _isMarkingNotificationsRead = false;
  List<CompanyBranch> _branches = const [];
  String _selectedBranchFilter = BranchFilterValue.all;

  @override
  void initState() {
    super.initState();
    _homeDataFuture = _loadHomeData();
  }

  Future<_SupervisorHomeData> _loadHomeData() async {
    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null) {
      throw StateError('No authenticated supervisor found.');
    }

    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final results = await Future.wait([
      _firestoreService.getSupervisorTeam(currentUser.uid),
      _firestoreService.getRoutesByDate(currentUser.uid, today),
      _firestoreService.getAgileSubmissionsForSupervisorByDate(
        supervisorId: currentUser.uid,
        date: today,
      ),
      _firestoreService.getBranchesByCompany(currentUser.companyId),
    ]);

    final rawTeam = results[0] as List<AppUser>;
    final routes = results[1] as List<SalesRoute>;
    final rawSubmissions = results[2] as Map<String, AgileSubmission>;
    final branches = results[3] as List<CompanyBranch>;
    if (mounted) {
      _branches = branches;
    }

    final team = BranchScopeHelper.filterUsersForViewer(
      rawTeam,
      viewer: currentUser,
      selectedBranchFilter: _selectedBranchFilter,
      activeOnly: true,
    );
    final submissionsBySalesman =
        SalesmanPerformanceHelper.buildEffectiveSubmissionsBySalesman(
          salesmen: team,
          date: today,
          rawAgileSubmissions: rawSubmissions,
          routes: routes,
        );
    final routesBySalesman = <String, SalesRoute>{};

    for (final route in routes) {
      final existing = routesBySalesman[route.salesmanId];
      if (existing == null ||
          _routeSortTime(route).isAfter(_routeSortTime(existing))) {
        routesBySalesman[route.salesmanId] = route;
      }
    }

    team.sort(
      (left, right) => _displayName(left).compareTo(_displayName(right)),
    );

    return _SupervisorHomeData(
      team: team,
      routesBySalesman: routesBySalesman,
      submissionsBySalesman: submissionsBySalesman,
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

  String _displayName(AppUser salesman) {
    final trimmedName = salesman.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : salesman.email;
  }

  String _formatCallTime({required bool hasCall, required DateTime timestamp}) {
    if (!hasCall) {
      return '--';
    }
    return DateFormat('h:mm a').format(timestamp);
  }

  Future<void> _refresh() async {
    final nextFuture = _loadHomeData();
    setState(() {
      _homeDataFuture = nextFuture;
    });
    await nextFuture;
  }

  List<_SuccessfulCallEntry> _successfulCalls(
    _SupervisorHomeData data, {
    required bool isFirst,
  }) {
    final entries = <_SuccessfulCallEntry>[];

    for (final salesman in data.team) {
      final route = data.routesBySalesman[salesman.uid];
      if (route == null) continue;

      final hasCall = isFirst ? route.hasFirstCall : route.hasLastCall;
      if (!hasCall) continue;

      final point = isFirst ? route.first : route.last;
      entries.add(
        _SuccessfulCallEntry(
          salesmanName: _displayName(salesman),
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
    _SupervisorHomeData data, {
    required bool isFirst,
  }) async {
    final entries = _successfulCalls(data, isFirst: isFirst);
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

  String _formatNotificationTime(dynamic value) {
    if (value is Timestamp) {
      return DateFormat('MMM d, yyyy h:mm a').format(value.toDate().toLocal());
    }
    return 'Unknown time';
  }

  Future<void> _markAllNotificationsAsRead(String uid) async {
    setState(() => _isMarkingNotificationsRead = true);
    try {
      await _firestoreService.markAllUserNotificationsRead(uid: uid);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Notifications marked as read.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to mark as read: $error')),
      );
    } finally {
      if (mounted) {
        setState(() => _isMarkingNotificationsRead = false);
      }
    }
  }

  Widget _buildNotificationsPanel(String uid) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final panelWidth = (screenWidth - 24).clamp(280.0, 360.0).toDouble();

    return Align(
      alignment: Alignment.centerRight,
      child: GestureDetector(
        onTap: () {},
        child: Container(
          width: panelWidth,
          margin: const EdgeInsets.fromLTRB(0, 16, 16, 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.grey.shade300),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.16),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
                child: Row(
                  children: [
                    Text(
                      'Notifications',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Spacer(),
                    StreamBuilder<int>(
                      stream: _firestoreService.watchUnreadUserNotificationCount(
                        uid: uid,
                      ),
                      initialData: 0,
                      builder: (context, snapshot) {
                        final unread = snapshot.data ?? 0;
                        return TextButton(
                          onPressed: unread == 0 || _isMarkingNotificationsRead
                              ? null
                              : () => _markAllNotificationsAsRead(uid),
                          child: Text('Mark all ($unread)'),
                        );
                      },
                    ),
                    IconButton(
                      tooltip: 'Close notifications',
                      onPressed: () {
                        setState(() => _showNotificationsPanel = false);
                      },
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: _firestoreService.watchUserNotifications(uid: uid),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snapshot.hasError) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            'Unable to load notifications: ${snapshot.error}',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      );
                    }

                    final docs = (snapshot.data?.docs ?? const []).where((doc) {
                      final data = doc.data();
                      final occurrence =
                          ((data['occurrence'] as String?) ?? '').toLowerCase();
                      final isRead = data['readAt'] != null;
                      // One-time notifications are removed from the list once read.
                      return !(occurrence == 'once' && isRead);
                    }).toList();
                    if (docs.isEmpty) {
                      return const Center(child: Text('No notifications yet.'));
                    }

                    return ListView.separated(
                      padding: const EdgeInsets.all(10),
                      itemCount: docs.length,
                      separatorBuilder: (context, index) =>
                          const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final data = docs[index].data();
                        final title =
                            (data['title'] as String?) ?? 'Notification';
                        final message = (data['message'] as String?) ?? '';
                        final isUnread = data['readAt'] == null;

                        return ListTile(
                          tileColor: isUnread ? Colors.yellow.shade50 : null,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(color: Colors.grey.shade300),
                          ),
                          leading: CircleAvatar(
                            backgroundColor:
                                Colors.blueGrey.withValues(alpha: 0.12),
                            child: const Icon(
                              Icons.notifications,
                              color: Colors.blueGrey,
                            ),
                          ),
                          title: Row(
                            children: [
                              Expanded(child: Text(title)),
                              if (isUnread)
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: const BoxDecoration(
                                    color: Colors.red,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 4),
                              Text(message),
                              const SizedBox(height: 6),
                              Text(
                                _formatNotificationTime(data['createdAt']),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  int _cardsPerRow(double maxWidth) {
    return DashboardCardTheme.responsiveColumns(
      maxWidth,
      maxColumns: 4,
      minCardWidth: _cardMode == _SupervisorCardMode.compact ? 290 : 320,
    );
  }

  Future<void> _openRoutePreview(AppUser salesman, SalesRoute route) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => RouteDetailModal(
        route: route,
        salesman: salesman,
        onRouteChanged: _refresh,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = context.watch<AuthProvider>().currentUser;
    final uid = currentUser?.uid;
    final visibleBranches = currentUser == null
        ? const <CompanyBranch>[]
        : BranchScopeHelper.visibleBranchesForViewer(
            _branches,
            currentUser,
            activeOnly: false,
          );
    final unreadStream = uid == null
        ? const Stream<int>.empty()
        : _firestoreService.watchUnreadUserNotificationCount(uid: uid);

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
          if (uid != null)
            StreamBuilder<int>(
              stream: unreadStream,
              initialData: 0,
              builder: (context, snapshot) {
                final unread = snapshot.data ?? 0;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Notifications',
                        onPressed: () {
                          setState(() {
                            _showNotificationsPanel = !_showNotificationsPanel;
                          });
                        },
                        icon: const Icon(Icons.notifications_outlined),
                      ),
                      if (unread > 0)
                        Positioned(
                          top: 8,
                          right: 4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.red,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            constraints: const BoxConstraints(minWidth: 16),
                            child: Text(
                              unread > 99 ? '99+' : '$unread',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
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
        child: Stack(
        children: [
          FutureBuilder<_SupervisorHomeData>(
            future: _homeDataFuture,
            builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const CardsLoadingSkeleton(cardCount: 6);
          }

          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Unable to load assigned salesmen.',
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

          if (data.team.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(24),
                children: const [
                  SizedBox(height: 120),
                  Icon(Icons.group_off, size: 48),
                  SizedBox(height: 16),
                  Text(
                    'No salesmen are assigned to this supervisor yet.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            );
          }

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
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Assigned Salesmen',
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${data.team.length} team member${data.team.length == 1 ? '' : 's'}',
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(color: Colors.grey.shade700),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    _HeaderMetricChip(
                                      label: 'Successfull First Calls',
                                      value:
                                          '${_successfulCalls(data, isFirst: true).length}',
                                      onTap: () => _showSuccessfulCallsDialog(
                                        data,
                                        isFirst: true,
                                      ),
                                    ),
                                    _HeaderMetricChip(
                                      label: 'Successfull Last Calls',
                                      value:
                                          '${_successfulCalls(data, isFirst: false).length}',
                                      onTap: () => _showSuccessfulCallsDialog(
                                        data,
                                        isFirst: false,
                                      ),
                                    ),
                                  ],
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
                    ),
                    Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: data.team.map((salesman) {
                        final route = data.routesBySalesman[salesman.uid];
                        return SizedBox(
                          width: cardWidth,
                          child: _SalesmanSummaryCard(
                            salesman: salesman,
                            route: route,
                            submission:
                                data.submissionsBySalesman[salesman.uid],
                            cardMode: _cardMode,
                            formatCallTime: _formatCallTime,
                            onPreviewCalls: route == null
                                ? null
                                : () => _openRoutePreview(salesman, route),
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
          if (_showNotificationsPanel && uid != null) ...[
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  setState(() => _showNotificationsPanel = false);
                },
                child: const SizedBox.expand(),
              ),
            ),
            _buildNotificationsPanel(uid),
          ],
        ],
      ),
      ),
    );
  }
}

class _SalesmanSummaryCard extends StatelessWidget {
  final AppUser salesman;
  final SalesRoute? route;
  final AgileSubmission? submission;
  final _SupervisorCardMode cardMode;
  final String Function({required bool hasCall, required DateTime timestamp})
  formatCallTime;
  final Future<void> Function()? onPreviewCalls;

  const _SalesmanSummaryCard({
    required this.salesman,
    required this.route,
    required this.submission,
    required this.cardMode,
    required this.formatCallTime,
    required this.onPreviewCalls,
  });

  String get _displayName {
    final trimmedName = salesman.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : salesman.displaySalesmanCode;
  }

  String get _firstCallText {
    if (route == null) {
      return '--';
    }
    return formatCallTime(
      hasCall: route!.hasFirstCall,
      timestamp: route!.first.timestamp,
    );
  }

  String get _lastCallText {
    if (route == null) {
      return '--';
    }
    return formatCallTime(
      hasCall: route!.hasLastCall,
      timestamp: route!.last.timestamp,
    );
  }

  String get _actualProductiveCallsText {
    if (submission == null) {
      return '--';
    }
    return '${submission!.productiveCalls}';
  }

  String get _actualSttText {
    if (submission == null) {
      return '--';
    }
    return NumberFormat('#,##0.00').format(submission!.sttActual);
  }

  String get _actualSttCompactText {
    if (submission == null) {
      return '--';
    }
    final value = submission!.sttActual;
    if (value >= 1000000) {
      return '${NumberFormat('#,##0.00').format(value / 1000000)}M';
    } else if (value >= 1000) {
      return '${NumberFormat('#,##0.00').format(value / 1000)}K';
    } else {
      return NumberFormat('#,##0.00').format(value);
    }
  }

  Widget _buildWideCard(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            UserAvatar(
              profilePicUrl: salesman.profilePic,
              displayName: _displayName,
              radius: 20,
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
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 4),
                  DashboardPill.code(salesman.displaySalesmanCode),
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
                label: 'First Call',
                value: _firstCallText,
                icon: Icons.outlined_flag_rounded,
                accentColor: const Color(0xFF16A34A),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DashboardMetricTile(
                label: 'Last Call',
                value: _lastCallText,
                icon: Icons.flag_rounded,
                accentColor: const Color(0xFFDC2626),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: DashboardMetricTile(
                label: 'Prod. Calls',
                value: _actualProductiveCallsText,
                icon: Icons.storefront_outlined,
                accentColor: const Color(0xFF2563EB),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DashboardMetricTile(
                label: 'Actual STT',
                value: _actualSttText,
                icon: Icons.payments_outlined,
                accentColor: const Color(0xFF0D9488),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: route == null
              ? OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: null,
                  icon: const Icon(Icons.phone_disabled_outlined, size: 16),
                  label: const Text('No Calls Yet'),
                )
              : FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () {
                    onPreviewCalls?.call();
                  },
                  icon: const Icon(Icons.visibility_outlined, size: 17),
                  label: const Text('Preview Calls'),
                ),
        ),
      ],
    );
  }

  Widget _buildCompactCard(BuildContext context) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            UserAvatar(
              profilePicUrl: salesman.profilePic,
              displayName: _displayName,
              radius: 16,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                ),
              ),
            ),
            const SizedBox(width: 6),
            DashboardPill.code(salesman.displaySalesmanCode),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            DashboardPill(
              label: '1st: $_firstCallText',
              backgroundColor: const Color(0xFFECFDF5),
              foregroundColor: const Color(0xFF047857),
              icon: Icons.outlined_flag_rounded,
            ),
            DashboardPill(
              label: 'Last: $_lastCallText',
              backgroundColor: const Color(0xFFFEF2F2),
              foregroundColor: const Color(0xFFB91C1C),
              icon: Icons.flag_rounded,
            ),
            DashboardPill(
              label: 'PC: $_actualProductiveCallsText',
              backgroundColor: const Color(0xFFEFF6FF),
              foregroundColor: const Color(0xFF1D4ED8),
            ),
            DashboardPill(
              label: 'STT: $_actualSttCompactText',
              backgroundColor: const Color(0xFFF0FDF4),
              foregroundColor: const Color(0xFF15803D),
            ),
          ],
        ),
      ],
    );

    if (onPreviewCalls == null) {
      return content;
    }

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        onPreviewCalls!();
      },
      child: content,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: DashboardCardTheme.elevatedCardDecoration(),
      padding: EdgeInsets.all(cardMode == _SupervisorCardMode.wide ? 15 : 13),
      child: cardMode == _SupervisorCardMode.wide
          ? _buildWideCard(context)
          : _buildCompactCard(context),
    );
  }
}

class _StateBadge extends StatelessWidget {
  final bool active;

  const _StateBadge({required this.active});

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

class _CardModeToggle extends StatelessWidget {
  final _SupervisorCardMode mode;
  final ValueChanged<_SupervisorCardMode> onModeChanged;

  const _CardModeToggle({required this.mode, required this.onModeChanged});

  @override
  Widget build(BuildContext context) {
    final isExpanded = MediaQuery.sizeOf(context).width >= 700;
    return ToggleButtons(
      constraints: const BoxConstraints(minWidth: 40, minHeight: 36),
      isSelected: [
        mode == _SupervisorCardMode.wide,
        mode == _SupervisorCardMode.compact,
      ],
      onPressed: (index) {
        onModeChanged(
          index == 0 ? _SupervisorCardMode.wide : _SupervisorCardMode.compact,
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

  const _MetricCell({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: Colors.grey.shade900,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeaderMetricChip extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback onTap;

  const _HeaderMetricChip({
    required this.label,
    required this.value,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.shade300),
          borderRadius: BorderRadius.circular(10),
          color: Colors.grey.shade50,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              value,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SupervisorHomeData {
  final List<AppUser> team;
  final Map<String, SalesRoute> routesBySalesman;
  final Map<String, AgileSubmission> submissionsBySalesman;

  const _SupervisorHomeData({
    required this.team,
    required this.routesBySalesman,
    required this.submissionsBySalesman,
  });
}

enum _SupervisorCardMode { wide, compact }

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
