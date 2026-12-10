import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/screens/shared/web_analytics_page.dart';
import 'package:compact_sales_monitoring/screens/shared/web_transactions_page.dart';
import 'package:compact_sales_monitoring/screens/superuser/database_management_screen.dart';
import 'package:compact_sales_monitoring/screens/superuser/superuser_dashboard.dart';
import 'package:compact_sales_monitoring/screens/superuser/superuser_home_screen.dart';
import 'package:compact_sales_monitoring/screens/superuser/superuser_agile_page.dart';
import 'package:compact_sales_monitoring/screens/superuser/user_management_screen.dart';
import 'package:compact_sales_monitoring/screens/superuser/app_version_settings_screen.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/widgets/approval_requests_dialog.dart';

class SuperuserTabsScreen extends StatefulWidget {
  const SuperuserTabsScreen({super.key});

  @override
  State<SuperuserTabsScreen> createState() => _SuperuserTabsScreenState();
}

class _SuperuserTabsScreenState extends State<SuperuserTabsScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  int _currentIndex = 0;
  DateTime _lastRefreshAt = DateTime.now();
  int _refreshTick = 0;
  final Set<int> _visitedTabs = {0};
  late Stream<int> _pendingLogoutStream;
  late Stream<int> _newUploadsStream;
  Stream<int>? _pendingApprovalsStream;
  String? _approvalsStreamKey;

  @override
  void initState() {
    super.initState();
    _pendingLogoutStream = _createPendingLogoutRequestsCountStream();
    _newUploadsStream = _createNewUploadsCountStream();
  }

  Stream<int> _ensurePendingApprovalsStream(AppUser? currentUser) {
    final isSuperuser = currentUser?.role == UserRole.superuser;
    final key =
        '${currentUser?.uid}|${currentUser?.companyId}|${isSuperuser ? 'su' : 'ad'}';
    if (_pendingApprovalsStream != null && _approvalsStreamKey == key) {
      return _pendingApprovalsStream!;
    }
    _approvalsStreamKey = key;
    if (currentUser == null) {
      _pendingApprovalsStream = Stream<int>.value(0);
    } else {
      _pendingApprovalsStream =
          _firestoreService.watchPendingApprovalRequestsCount(
        companyId: currentUser.companyId,
        requesterUid: isSuperuser ? null : currentUser.uid,
      );
    }
    return _pendingApprovalsStream!;
  }

  String _todayDateStr() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  Widget _badgeIcon(IconData icon, int count) {
    if (count <= 0) {
      return Icon(icon);
    }

    final text = count > 99 ? '99+' : '$count';
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon),
        Positioned(
          right: -10,
          top: -8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: Colors.red,
              borderRadius: BorderRadius.circular(999),
            ),
            constraints: const BoxConstraints(minWidth: 18),
            child: Text(
              text,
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
    );
  }

  Stream<int> _createPendingLogoutRequestsCountStream() {
    return FirebaseFirestore.instance
        .collection('users')
        .where('role', isEqualTo: 'salesman')
        .where('logoutRequestPending', isEqualTo: true)
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  Widget _buildTabPage(int index) {
    switch (index) {
      case 0:
        return SuperuserHomeScreen(key: ValueKey('su-home-$_refreshTick'));
      case 1:
        return SuperUserDashboard(key: ValueKey('su-map-$_refreshTick'));
      case 2:
        return WebTransactionsPage(key: ValueKey('su-tx-$_refreshTick'));
      case 3:
        return WebAnalyticsPage(key: ValueKey('su-analytics-$_refreshTick'));
      case 4:
        return SuperuserAgilePage(key: ValueKey('su-agile-$_refreshTick'));
      case 5:
        return UserManagementScreen(key: ValueKey('su-users-$_refreshTick'));
      case 6:
        return DatabaseManagementScreen(
          key: ValueKey('su-database-$_refreshTick'),
        );
      case 7:
        return const AppVersionSettingsScreen(key: ValueKey('su-appversion'));
      default:
        return const SizedBox.shrink();
    }
  }

  List<Widget> _buildPages({required bool isSuperuser}) {
    final tabCount = isSuperuser ? 8 : 7;
    return List<Widget>.generate(
      tabCount,
      (index) => _visitedTabs.contains(index)
          ? _buildTabPage(index)
          : const SizedBox.shrink(),
    );
  }

  Widget _buildApprovalsButton(
    bool isExpandedRail,
    int pendingCount, {
    required bool isSuperuser,
  }) {
    final label = isSuperuser ? 'Approvals' : 'My Requests';
    return Builder(
      builder: (context) {
        if (!isExpandedRail) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: IconButton(
              tooltip: label,
              onPressed: () => showApprovalRequestsDialog(
                context,
                onResolved: _handleRefresh,
              ),
              icon: _badgeIcon(Icons.approval_outlined, pendingCount),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: SizedBox(
            width: 172,
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  minimumSize: const Size(172, 40),
                  maximumSize: const Size(172, 40),
                  alignment: Alignment.centerLeft,
                ),
                icon: const Icon(Icons.approval_outlined),
                label: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (pendingCount > 0) _buildBadge(pendingCount),
                  ],
                ),
                onPressed: () => showApprovalRequestsDialog(
                  context,
                  onResolved: _handleRefresh,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildMenuHeader(bool isExpandedRail) {
    if (!isExpandedRail) {
      return const Padding(
        padding: EdgeInsets.only(top: 12, bottom: 16),
        child: Tooltip(
          message: 'Sales Agile Monitoring\nCreated by: Joshua A. Ocampo',
          child: Icon(Icons.dashboard_customize_outlined),
        ),
      );
    }

    return const Padding(
      padding: EdgeInsets.fromLTRB(12, 16, 12, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Sales Agile Monitoring',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 4),
          Text(
            'Created by: Joshua A. Ocampo',
            style: TextStyle(fontSize: 11, color: Colors.black54),
          ),
        ],
      ),
    );
  }

  Widget _buildLogoutButton(bool isExpandedRail) {
    return Builder(
      builder: (context) {
        if (!isExpandedRail) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: IconButton(
              tooltip: 'Logout',
              icon: const Icon(Icons.logout),
              onPressed: () => context.read<AuthProvider>().logout(),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          child: SizedBox(
            width: 172,
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  minimumSize: const Size(172, 40),
                  maximumSize: const Size(172, 40),
                  alignment: Alignment.centerLeft,
                ),
                icon: const Icon(Icons.logout),
                label: const Text('Logout'),
                onPressed: () => context.read<AuthProvider>().logout(),
              ),
            ),
          ),
        );
      },
    );
  }

  Stream<int> _createNewUploadsCountStream() {
    final baseline = _lastRefreshAt;
    final todayStr = _todayDateStr();
    return FirebaseFirestore.instance
        .collection('agile_submissions')
        .where('date', isEqualTo: todayStr)
        .snapshots()
        .map((snapshot) {
          var count = 0;
          for (final doc in snapshot.docs) {
            final data = doc.data();
            final submittedAt = data['submittedAt'];
            if (submittedAt is! Timestamp) continue;
            if (submittedAt.toDate().isAfter(baseline)) {
              count++;
            }
          }
          return count;
        });
  }

  void _selectTab(int index) {
    setState(() {
      _currentIndex = index;
      _visitedTabs.add(index);
    });
  }

  Future<void> _handleRefresh() async {
    setState(() {
      _lastRefreshAt = DateTime.now();
      _refreshTick++;
      _visitedTabs
        ..clear()
        ..add(_currentIndex);
      _newUploadsStream = _createNewUploadsCountStream();
    });
  }

  Widget _buildBadge(int count) {
    final hasNewData = count > 0;
    final background = hasNewData ? Colors.red : Colors.green;
    final text = count > 99 ? '99+' : '$count';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      constraints: const BoxConstraints(minWidth: 22),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildRefreshButton(bool isExpandedRail, int newCount) {
    return Builder(
      builder: (context) {
        if (!isExpandedRail) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: IconButton(
              tooltip: 'Refresh',
              onPressed: _handleRefresh,
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.refresh),
                  Positioned(
                    top: -8,
                    right: -14,
                    child: _buildBadge(newCount),
                  ),
                ],
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: SizedBox(
            width: 172,
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  minimumSize: const Size(172, 40),
                  maximumSize: const Size(172, 40),
                  alignment: Alignment.centerLeft,
                ),
                icon: const Icon(Icons.refresh),
                label: Row(
                  children: [
                    const Expanded(child: Text('Refresh')),
                    _buildBadge(newCount),
                  ],
                ),
                onPressed: _handleRefresh,
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = context.watch<AuthProvider>().currentUser;
    final isSuperuser = currentUser?.role == UserRole.superuser;
    final pages = _buildPages(isSuperuser: isSuperuser);
    final safeIndex = _currentIndex.clamp(0, pages.length - 1);
    final approvalsStream = _ensurePendingApprovalsStream(currentUser);

    if (kIsWeb) {
      return StreamBuilder<int>(
        stream: _pendingLogoutStream,
        initialData: 0,
        builder: (context, pendingSnapshot) {
          final pendingCount = pendingSnapshot.data ?? 0;
          return LayoutBuilder(
            builder: (context, constraints) {
              final isExpandedRail = constraints.maxWidth >= 1450;
              return Scaffold(
                body: SafeArea(
                  child: Row(
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.max,
                        children: [
                          Expanded(
                            child: NavigationRail(
                              selectedIndex: safeIndex,
                              onDestinationSelected: _selectTab,
                              leading: _buildMenuHeader(isExpandedRail),
                              extended: isExpandedRail,
                              labelType: NavigationRailLabelType.none,
                              minWidth: 68,
                              minExtendedWidth: 196,
                              destinations: [
                                const NavigationRailDestination(
                                  icon: Icon(Icons.home_outlined),
                                  selectedIcon: Icon(Icons.home),
                                  label: Text('Home'),
                                ),
                                const NavigationRailDestination(
                                  icon: Icon(Icons.map_outlined),
                                  selectedIcon: Icon(Icons.map),
                                  label: Text('Map'),
                                ),
                                const NavigationRailDestination(
                                  icon: Icon(Icons.receipt_long_outlined),
                                  selectedIcon: Icon(Icons.receipt_long),
                                  label: Text('Transactions'),
                                ),
                                const NavigationRailDestination(
                                  icon: Icon(Icons.analytics_outlined),
                                  selectedIcon: Icon(Icons.analytics),
                                  label: Text('Analytics'),
                                ),
                                const NavigationRailDestination(
                                  icon: Icon(Icons.auto_graph_outlined),
                                  selectedIcon: Icon(Icons.auto_graph),
                                  label: Text('Agile'),
                                ),
                                NavigationRailDestination(
                                  icon: _badgeIcon(
                                    Icons.manage_accounts_outlined,
                                    pendingCount,
                                  ),
                                  selectedIcon: _badgeIcon(
                                    Icons.manage_accounts,
                                    pendingCount,
                                  ),
                                  label: const Text('Users'),
                                ),
                                const NavigationRailDestination(
                                  icon: Icon(Icons.storage_outlined),
                                  selectedIcon: Icon(Icons.storage),
                                  label: Text('Database'),
                                ),
                                if (isSuperuser)
                                  const NavigationRailDestination(
                                    icon: Icon(Icons.system_update_outlined),
                                    selectedIcon: Icon(Icons.system_update),
                                    label: Text('App Version'),
                                  ),
                              ],
                            ),
                          ),
                          StreamBuilder<int>(
                            stream: approvalsStream,
                            initialData: 0,
                            builder: (context, approvalSnap) {
                              return _buildApprovalsButton(
                                isExpandedRail,
                                approvalSnap.data ?? 0,
                                isSuperuser: isSuperuser,
                              );
                            },
                          ),
                          StreamBuilder<int>(
                            stream: _newUploadsStream,
                            initialData: 0,
                            builder: (context, snapshot) {
                              return _buildRefreshButton(
                                isExpandedRail,
                                snapshot.data ?? 0,
                              );
                            },
                          ),
                          _buildLogoutButton(isExpandedRail),
                        ],
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: IndexedStack(index: safeIndex, children: pages),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      );
    }

    return StreamBuilder<int>(
      stream: _pendingLogoutStream,
      initialData: 0,
      builder: (context, pendingSnapshot) {
        final pendingCount = pendingSnapshot.data ?? 0;
        return Scaffold(
          body: IndexedStack(index: safeIndex, children: pages),
          bottomNavigationBar: BottomNavigationBar(
            type: BottomNavigationBarType.fixed,
            backgroundColor: Theme.of(context).colorScheme.surface,
            selectedItemColor: Theme.of(context).colorScheme.primary,
            unselectedItemColor: Colors.grey.shade700,
            selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
            currentIndex: safeIndex.clamp(0, 6),
            onTap: _selectTab,
            items: [
              const BottomNavigationBarItem(
                icon: Icon(Icons.home_outlined),
                activeIcon: Icon(Icons.home),
                label: 'Home',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.map_outlined),
                activeIcon: Icon(Icons.map),
                label: 'Map',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.receipt_long_outlined),
                activeIcon: Icon(Icons.receipt_long),
                label: 'Transactions',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.analytics_outlined),
                activeIcon: Icon(Icons.analytics),
                label: 'Analytics',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.auto_graph_outlined),
                activeIcon: Icon(Icons.auto_graph),
                label: 'Agile',
              ),
              BottomNavigationBarItem(
                icon: _badgeIcon(Icons.manage_accounts_outlined, pendingCount),
                activeIcon: _badgeIcon(Icons.manage_accounts, pendingCount),
                label: 'Users',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.storage_outlined),
                activeIcon: Icon(Icons.storage),
                label: 'Database',
              ),
            ],
          ),
        );
      },
    );
  }
}
