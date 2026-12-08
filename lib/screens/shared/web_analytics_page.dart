import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/constants/app_constants.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'package:compact_sales_monitoring/widgets/transactions_analytics_view.dart';

/// Standalone Web BI Analytics page placed directly under `Transactions` in the
/// side navigation for Superuser, Manager, Supervisor, and Encoder roles.
class WebAnalyticsPage extends StatefulWidget {
  const WebAnalyticsPage({super.key});

  @override
  State<WebAnalyticsPage> createState() => _WebAnalyticsPageState();
}

class _WebAnalyticsPageState extends State<WebAnalyticsPage> {
  final FirestoreService _firestoreService = FirestoreService();

  List<AppUser> _coveredSalesmen = const [];
  bool _isLoading = true;
  String? _errorMessage;
  int _refreshNonce = 0;

  @override
  void initState() {
    super.initState();
    if (AppConstants.enableTransactionsFeature) {
      _loadCoveredSalesmen();
    } else {
      _isLoading = false;
    }
  }

  Future<void> _loadCoveredSalesmen({bool bumpAnalyticsRefresh = false}) async {
    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final companyId = currentUser.companyId?.trim();
      List<AppUser> rawSalesmen = const [];
      switch (currentUser.role) {
        case UserRole.superuser:
        case UserRole.manager:
          rawSalesmen = (companyId != null && companyId.isNotEmpty)
              ? await _firestoreService.getUsersByRoleAndCompany(
                  UserRole.salesman,
                  companyId,
                )
              : await _firestoreService.getUsersByRole(UserRole.salesman);
          break;
        case UserRole.supervisor:
          rawSalesmen = await _firestoreService.getSupervisorTeam(
            currentUser.uid,
          );
          break;
        case UserRole.encoder:
          rawSalesmen = await _firestoreService.getSalesmenByEncoder(
            currentUser.uid,
            companyId: companyId,
          );
          break;
        case UserRole.salesman:
          rawSalesmen = [currentUser];
          break;
      }

      final vanSalesmen = rawSalesmen.where((u) => u.isVanExTruck).toList();
      if (!mounted) return;
      setState(() {
        _coveredSalesmen = vanSalesmen;
        _isLoading = false;
        if (bumpAnalyticsRefresh) {
          _refreshNonce++;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Failed to load analytics scope: $e';
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = context.watch<AuthProvider>().currentUser;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Transactions Analytics'),
        actions: [
          IconButton(
            tooltip: 'Refresh Analytics',
            onPressed: _isLoading
                ? null
                : () => setState(() => _refreshNonce++),
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: DeviceActivationBannerWrapper(
        child: !AppConstants.enableTransactionsFeature
            ? const Center(
                child: Text('Transactions Analytics is currently disabled.'),
              )
            : _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _errorMessage!,
                              style: const TextStyle(color: Colors.red),
                            ),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: () =>
                                  _loadCoveredSalesmen(bumpAnalyticsRefresh: true),
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      )
                    : currentUser == null
                        ? const Center(child: Text('Not signed in.'))
                        : TransactionsAnalyticsView(
                            currentUser: currentUser,
                            coveredSalesmen: _coveredSalesmen,
                            initialDate: DateTime.now(),
                            refreshNonce: _refreshNonce,
                          ),
      ),
    );
  }
}

