import 'dart:async';

import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/agile_model.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/route_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/agile_target_template_service.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/salesman_performance_helper.dart';
import 'package:compact_sales_monitoring/widgets/agile_target_manager_dialog.dart';
import 'package:compact_sales_monitoring/widgets/branch_filter_bar.dart';
import 'package:compact_sales_monitoring/widgets/dashboard_card_theme.dart';
import 'package:compact_sales_monitoring/widgets/date_selector_widget.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

enum _SupervisorAgileViewMode { wide, compact }

class SupervisorAgilePage extends StatefulWidget {
  const SupervisorAgilePage({super.key});

  @override
  State<SupervisorAgilePage> createState() => _SupervisorAgilePageState();
}

class _SupervisorAgilePageState extends State<SupervisorAgilePage> {
  final FirestoreService _firestoreService = FirestoreService();
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  late DateTime _selectedDate;
  late Future<_SupervisorAgileData> _pageFuture;
  _SupervisorAgileData? _latestData;
  _SupervisorAgileViewMode _viewMode = _SupervisorAgileViewMode.wide;
  bool _isSavingTargets = false;
  List<CompanyBranch> _branches = const [];
  String _selectedBranchFilter = BranchFilterValue.all;

  final Map<String, TextEditingController> _productiveTargetControllers = {};
  final Map<String, TextEditingController> _sttTargetControllers = {};

  @override
  void initState() {
    super.initState();
    _selectedDate = DateTime.now();
    _pageFuture = _loadPageData();
  }

  @override
  void dispose() {
    for (final controller in _productiveTargetControllers.values) {
      controller.dispose();
    }
    for (final controller in _sttTargetControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<_SupervisorAgileData> _loadPageData() async {
    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null) {
      throw StateError('No authenticated supervisor found.');
    }

    final date = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final results = await Future.wait([
      _firestoreService.getSupervisorTeam(currentUser.uid),
      _firestoreService.getAgileTargetsForSupervisorByDate(
        supervisorId: currentUser.uid,
        date: date,
      ),
      _firestoreService.getAgileSubmissionsForSupervisorByDate(
        supervisorId: currentUser.uid,
        date: date,
      ),
      _firestoreService.getRoutesByDate(currentUser.uid, date),
      _firestoreService.getBranchesByCompany(currentUser.companyId),
    ]);

    final rawTeam = results[0] as List<AppUser>;
    final branches = results[4] as List<CompanyBranch>;
    if (mounted) {
      _branches = branches;
    }
    final team = BranchScopeHelper.filterUsersForViewer(
      rawTeam,
      viewer: currentUser,
      selectedBranchFilter: _selectedBranchFilter,
      activeOnly: true,
    )..sort(
        (left, right) => _displayName(left).compareTo(_displayName(right)),
      );
    final targetsBySalesman = results[1] as Map<String, AgileTarget>;
    final rawSubmissions = results[2] as Map<String, AgileSubmission>;
    final routes = results[3] as List<SalesRoute>;
    final submissionsBySalesman =
        SalesmanPerformanceHelper.buildEffectiveSubmissionsBySalesman(
          salesmen: team,
          date: date,
          rawAgileSubmissions: rawSubmissions,
          routes: routes,
        );

    final loaded = _SupervisorAgileData(
      date: date,
      team: team,
      targetsBySalesman: targetsBySalesman,
      submissionsBySalesman: submissionsBySalesman,
    );

    if (!mounted) {
      return loaded;
    }

    _latestData = loaded;
    _syncControllers(team, targetsBySalesman);
    return loaded;
  }

  void _syncControllers(
    List<AppUser> team,
    Map<String, AgileTarget> targetsBySalesman,
  ) {
    final activeIds = team.map((salesman) => salesman.uid).toSet();

    final staleProductiveIds = _productiveTargetControllers.keys
        .where((id) => !activeIds.contains(id))
        .toList();
    for (final id in staleProductiveIds) {
      _productiveTargetControllers.remove(id)?.dispose();
    }

    final staleSttIds = _sttTargetControllers.keys
        .where((id) => !activeIds.contains(id))
        .toList();
    for (final id in staleSttIds) {
      _sttTargetControllers.remove(id)?.dispose();
    }

    for (final salesman in team) {
      final target = targetsBySalesman[salesman.uid];
      _productiveTargetControllers.putIfAbsent(
        salesman.uid,
        () => TextEditingController(
          text: target?.productiveCallsTarget.toString() ?? '0',
        ),
      );
      _sttTargetControllers.putIfAbsent(
        salesman.uid,
        () => TextEditingController(
          text: (target?.sttTarget ?? 0.0).toStringAsFixed(2),
        ),
      );

      final productiveController = _productiveTargetControllers[salesman.uid]!;
      final sttController = _sttTargetControllers[salesman.uid]!;
      final expectedProductive =
          target?.productiveCallsTarget.toString() ?? '0';
      final expectedStt = (target?.sttTarget ?? 0.0).toStringAsFixed(2);

      if (productiveController.text != expectedProductive) {
        productiveController.text = expectedProductive;
      }
      if (sttController.text != expectedStt) {
        sttController.text = expectedStt;
      }
    }
  }

  String _displayName(AppUser user) {
    final trimmedName = user.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : user.email;
  }

  int _productiveTargetFor(String salesmanId) {
    final parsed = int.tryParse(
      _productiveTargetControllers[salesmanId]?.text.trim() ?? '',
    );
    if (parsed == null) return 0;
    return parsed.clamp(0, 100);
  }

  double _sttTargetFor(String salesmanId) {
    final parsed = double.tryParse(
      _sttTargetControllers[salesmanId]?.text.trim() ?? '',
    );
    if (parsed == null) return 0;
    return double.parse(parsed.toStringAsFixed(2));
  }

  bool _isProductiveDirty(String salesmanId, AgileTarget? saved) {
    final savedValue = saved?.productiveCallsTarget ?? 0;
    final text = _productiveTargetControllers[salesmanId]?.text.trim() ?? '';
    final parsed = int.tryParse(text);
    if (parsed == null) return true;
    return parsed != savedValue;
  }

  bool _isSttDirty(String salesmanId, AgileTarget? saved) {
    final savedValue = saved?.sttTarget ?? 0.0;
    final text = _sttTargetControllers[salesmanId]?.text.trim() ?? '';
    final parsed = double.tryParse(text);
    if (parsed == null) return true;
    return (parsed - savedValue).abs() > 0.001;
  }

  int _countUnsavedTargetFields(_SupervisorAgileData? data) {
    if (data == null) return 0;
    var count = 0;
    for (final salesman in data.team) {
      final saved = data.targetsBySalesman[salesman.uid];
      if (_isProductiveDirty(salesman.uid, saved)) count++;
      if (_isSttDirty(salesman.uid, saved)) count++;
    }
    return count;
  }

  String _currentScopeLabel(List<CompanyBranch> visibleBranches) {
    if (_selectedBranchFilter == BranchFilterValue.all) {
      return visibleBranches.length > 1
          ? 'All My Branches (${visibleBranches.length})'
          : 'All Assigned Salesmen';
    }
    for (final b in visibleBranches) {
      if (b.id == _selectedBranchFilter) {
        return b.name;
      }
    }
    return 'Filtered Branch';
  }

  Future<void> _refresh() async {
    final nextFuture = _loadPageData();
    setState(() {
      _pageFuture = nextFuture;
    });
    await nextFuture;
    if (mounted) setState(() {});
  }

  void _onDateChanged(DateTime newDate) {
    setState(() {
      _selectedDate = newDate;
      _pageFuture = _loadPageData();
    });
  }

  Future<void> _saveAllTargets(_SupervisorAgileData data) async {
    final formValid = _formKey.currentState?.validate() ?? false;
    if (!formValid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please fix target validation errors.')),
      );
      return;
    }

    final currentUser = context.read<AuthProvider>().currentUser;
    if (currentUser == null) return;

    setState(() => _isSavingTargets = true);
    try {
      final dirtySalesmen = data.team.where((salesman) {
        final saved = data.targetsBySalesman[salesman.uid];
        return _isProductiveDirty(salesman.uid, saved) ||
            _isSttDirty(salesman.uid, saved);
      }).toList();

      final salesmenToSave =
          dirtySalesmen.isNotEmpty ? dirtySalesmen : data.team;

      final targets = salesmenToSave
          .map(
            (salesman) => AgileTarget(
              salesmanId: salesman.uid,
              supervisorId: currentUser.uid,
              date: data.date,
              productiveCallsTarget: _productiveTargetFor(salesman.uid),
              sttTarget: _sttTargetFor(salesman.uid),
            ),
          )
          .toList();

      await _firestoreService.batchUpsertAgileTargets(targets);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Targets saved successfully.')),
      );
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to save targets: $error')));
    } finally {
      if (mounted) {
        setState(() => _isSavingTargets = false);
      }
    }
  }

  Future<void> _openTargetManager(
    List<CompanyBranch> visibleBranches,
  ) async {
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;

    _SupervisorAgileData? data = _latestData;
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

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AgileTargetManagerDialog(
        supervisor: user,
        team: data!.team,
        initialSelectedDate: _selectedDate,
        scopeLabel: _currentScopeLabel(visibleBranches),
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
    final compactActions = MediaQuery.sizeOf(context).width < 680;
    final currentUser = context.watch<AuthProvider>().currentUser;
    final visibleBranches = currentUser == null
        ? const <CompanyBranch>[]
        : BranchScopeHelper.visibleBranchesForViewer(
            _branches,
            currentUser,
            activeOnly: false,
          );
    final unsavedCount = _countUnsavedTargetFields(_latestData);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Agile'),
            if (unsavedCount > 0) ...[
              const SizedBox(width: 10),
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFFFCA5A5)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 14,
                        color: Color(0xFFDC2626),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          compactActions
                              ? '$unsavedCount Unsaved'
                              : '$unsavedCount Unsaved Target${unsavedCount == 1 ? '' : 's'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFDC2626),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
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
                compact: compactActions,
                onChanged: (val) {
                  setState(() {
                    _selectedBranchFilter = val;
                    _pageFuture = _loadPageData();
                  });
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Center(
              child: compactActions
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
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Center(
              child: compactActions
                  ? IconButton(
                      tooltip: unsavedCount > 0
                          ? 'Save ($unsavedCount unsaved)'
                          : 'Save',
                      onPressed: _isSavingTargets
                          ? null
                          : () async {
                              try {
                                final data = await _pageFuture;
                                if (!context.mounted) return;
                                await _saveAllTargets(data);
                              } catch (_) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Unable to save targets right now.',
                                    ),
                                  ),
                                );
                              }
                            },
                      icon: _isSavingTargets
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              Icons.save_outlined,
                              color: unsavedCount > 0
                                  ? const Color(0xFFDC2626)
                                  : null,
                            ),
                    )
                  : FilledButton.icon(
                      style: unsavedCount > 0
                          ? FilledButton.styleFrom(
                              backgroundColor: const Color(0xFFDC2626),
                              foregroundColor: Colors.white,
                            )
                          : null,
                      onPressed: _isSavingTargets
                          ? null
                          : () async {
                              try {
                                final data = await _pageFuture;
                                if (!context.mounted) return;
                                await _saveAllTargets(data);
                              } catch (_) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Unable to save targets right now.',
                                    ),
                                  ),
                                );
                              }
                            },
                      icon: _isSavingTargets
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.save_outlined, size: 18),
                      label: Text(
                        unsavedCount > 0 ? 'Save ($unsavedCount)' : 'Save',
                      ),
                    ),
            ),
          ),
        ],
      ),
      body: DeviceActivationBannerWrapper(
        child: FutureBuilder<_SupervisorAgileData>(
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
                        'Unable to load supervisor agile data.',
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
            final pageUnsavedCount = _countUnsavedTargetFields(data);
            final totalProductiveTarget = data.team
                .map((salesman) => _productiveTargetFor(salesman.uid))
                .fold<int>(0, (sum, value) => sum + value);
            final totalProductive = data.team
                .map(
                  (salesman) =>
                      data.submissionsBySalesman[salesman.uid]
                          ?.productiveCalls ??
                      0,
                )
                .fold<int>(0, (sum, value) => sum + value);
            final totalSttTarget = data.team
                .map((salesman) => _sttTargetFor(salesman.uid))
                .fold<double>(0.0, (sum, value) => sum + value);
            final totalActualSale = data.team
                .map(
                  (salesman) =>
                      data.submissionsBySalesman[salesman.uid]?.sttActual ??
                      0.0,
                )
                .fold<double>(0.0, (sum, value) => sum + value);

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

            return RefreshIndicator(
              onRefresh: _refresh,
              child: Form(
                key: _formKey,
                autovalidateMode: AutovalidateMode.onUserInteraction,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = DashboardCardTheme.responsiveColumns(
                      constraints.maxWidth,
                      maxColumns:
                          _viewMode == _SupervisorAgileViewMode.compact ? 4 : 3,
                      minCardWidth:
                          _viewMode == _SupervisorAgileViewMode.compact
                              ? 290
                              : 340,
                    );
                    const spacing = 12.0;
                    const horizontalPadding = 32.0;
                    final availableWidth =
                        constraints.maxWidth -
                        horizontalPadding -
                        ((columns - 1) * spacing);
                    final cardWidth = (availableWidth / columns)
                        .floorToDouble()
                        .clamp(0.0, constraints.maxWidth);

                    return ListView(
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
                                  final compactHeader =
                                      headerConstraints.maxWidth < 760;

                                  final headerText = Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Agile Team Performance',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge,
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${data.team.length} team member${data.team.length == 1 ? '' : 's'} • Date: ${data.date}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.copyWith(
                                              color: Colors.grey.shade700,
                                            ),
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
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(child: headerText),
                                      const SizedBox(width: 12),
                                      toggle,
                                    ],
                                  );
                                },
                              ),
                              if (pageUnsavedCount > 0) ...[
                                const SizedBox(height: 10),
                                _UnsavedTargetsWarningBanner(
                                  unsavedCount: pageUnsavedCount,
                                  isSaving: _isSavingTargets,
                                  onSavePressed: () => _saveAllTargets(data),
                                ),
                              ],
                              const SizedBox(height: 12),
                              LayoutBuilder(
                                builder: (context, kpiConstraints) {
                                  final prodRatio = totalProductiveTarget > 0
                                      ? totalProductive / totalProductiveTarget
                                      : 0.0;
                                  final salesRatio = totalSttTarget > 0
                                      ? totalActualSale / totalSttTarget
                                      : 0.0;

                                  final prodTargetCard = DashboardHeroKpiCard(
                                    label: 'Prod. Calls Target',
                                    value: '$totalProductiveTarget',
                                    subtitle:
                                        '${data.team.length} active salesm${data.team.length == 1 ? 'an' : 'en'}',
                                    icon: Icons.flag_rounded,
                                    accentColor: const Color(0xFF4F46E5),
                                  );
                                  final prodActualCard = DashboardHeroKpiCard(
                                    label: 'Actual Prod. Calls',
                                    value: '$totalProductive',
                                    subtitle: totalProductiveTarget > 0
                                        ? '${(prodRatio * 100).toStringAsFixed(1)}% of target • ${prodRatio.toStringAsFixed(2)}x'
                                        : 'No target set',
                                    icon: Icons.storefront_rounded,
                                    accentColor: const Color(0xFF2563EB),
                                  );
                                  final salesTargetCard = DashboardHeroKpiCard(
                                    label: 'Sales Target',
                                    value: '₱${currency.format(totalSttTarget)}',
                                    subtitle: 'Daily team STT goal',
                                    icon: Icons.track_changes_rounded,
                                    accentColor: const Color(0xFF7C3AED),
                                  );
                                  final salesActualCard = DashboardHeroKpiCard(
                                    label: 'Actual Sales',
                                    value: '₱${currency.format(totalActualSale)}',
                                    subtitle: totalSttTarget > 0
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
                          children: data.team.map((salesman) {
                            final submission =
                                data.submissionsBySalesman[salesman.uid];
                            final savedTarget =
                                data.targetsBySalesman[salesman.uid];
                            final productiveActual =
                                submission?.productiveCalls ?? 0;
                            final sttActual = submission?.sttActual ?? 0.0;
                            final productiveTarget = _productiveTargetFor(
                              salesman.uid,
                            );
                            final sttTarget = _sttTargetFor(salesman.uid);
                            final isProdDirty = _isProductiveDirty(
                              salesman.uid,
                              savedTarget,
                            );
                            final isSttDirty = _isSttDirty(
                              salesman.uid,
                              savedTarget,
                            );

                            return SizedBox(
                              width: cardWidth,
                              child: _SupervisorSalesmanAgileCard(
                                salesman: salesman,
                                productiveTargetController:
                                    _productiveTargetControllers[salesman.uid]!,
                                sttTargetController:
                                    _sttTargetControllers[salesman.uid]!,
                                productiveActual: productiveActual,
                                sttActual: sttActual,
                                productiveTarget: productiveTarget,
                                sttTarget: sttTarget,
                                isProductiveDirty: isProdDirty,
                                isSttDirty: isSttDirty,
                                onTargetChanged: () => setState(() {}),
                                mode: _viewMode,
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    );
                  },
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _UnsavedTargetsWarningBanner extends StatelessWidget {
  final int unsavedCount;
  final bool isSaving;
  final VoidCallback onSavePressed;

  const _UnsavedTargetsWarningBanner({
    required this.unsavedCount,
    required this.isSaving,
    required this.onSavePressed,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFCA5A5)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 19,
            color: Color(0xFFDC2626),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'You have $unsavedCount unsaved target change${unsavedCount == 1 ? '' : 's'} (highlighted in bold red). Click Save to apply.',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF991B1B),
              ),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            onPressed: isSaving ? null : onSavePressed,
            child: const Text('Save Now'),
          ),
        ],
      ),
    );
  }
}

class _SupervisorSalesmanAgileCard extends StatelessWidget {
  final AppUser salesman;
  final TextEditingController productiveTargetController;
  final TextEditingController sttTargetController;
  final int productiveActual;
  final double sttActual;
  final int productiveTarget;
  final double sttTarget;
  final bool isProductiveDirty;
  final bool isSttDirty;
  final VoidCallback onTargetChanged;
  final _SupervisorAgileViewMode mode;

  const _SupervisorSalesmanAgileCard({
    required this.salesman,
    required this.productiveTargetController,
    required this.sttTargetController,
    required this.productiveActual,
    required this.sttActual,
    required this.productiveTarget,
    required this.sttTarget,
    required this.isProductiveDirty,
    required this.isSttDirty,
    required this.onTargetChanged,
    required this.mode,
  });

  String get _displayName {
    final trimmedName = salesman.name?.trim() ?? '';
    return trimmedName.isNotEmpty ? trimmedName : salesman.displaySalesmanCode;
  }

  double _indexValue({required double actual, required double target}) {
    if (target <= 0) return 0;
    return actual / target;
  }

  Future<void> _pasteProductiveTarget(BuildContext context) async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = clip?.text?.trim() ?? '';
    final parsed = AgileTargetTemplateService.parseProductiveTargetText(raw);
    if (parsed == null || parsed < 0 || parsed > 100) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Clipboard does not contain a valid Prod. Calls target (0–100).',
          ),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final formatted = parsed.toString();
    productiveTargetController.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
    onTargetChanged();
  }

  Future<void> _pasteSttTarget(BuildContext context) async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = clip?.text?.trim() ?? '';
    final parsed = AgileTargetTemplateService.parseSttTargetText(raw);
    if (parsed == null || parsed < 0) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Clipboard does not contain a valid STT target amount.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final formatted = parsed.toStringAsFixed(2);
    sttTargetController.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
    onTargetChanged();
  }

  InputDecoration _buildTargetDecoration({
    required String labelText,
    required String hintText,
    required bool isDirty,
    required Color accentColor,
    required VoidCallback onPaste,
    required String pasteTooltip,
  }) {
    const unsavedRed = Color(0xFFDC2626);
    return InputDecoration(
      isDense: true,
      filled: true,
      fillColor: isDirty ? const Color(0xFFFEF2F2) : const Color(0xFFF8FAFC),
      labelText: labelText,
      labelStyle: isDirty
          ? const TextStyle(color: unsavedRed, fontWeight: FontWeight.w700)
          : null,
      floatingLabelStyle: isDirty
          ? const TextStyle(color: unsavedRed, fontWeight: FontWeight.w700)
          : null,
      hintText: hintText,
      border: const OutlineInputBorder(),
      enabledBorder: isDirty
          ? const OutlineInputBorder(
              borderSide: BorderSide(color: Color(0xFFFCA5A5), width: 1.3),
            )
          : null,
      focusedBorder: isDirty
          ? const OutlineInputBorder(
              borderSide: BorderSide(color: unsavedRed, width: 1.6),
            )
          : null,
      contentPadding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      suffixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      suffixIcon: _MiniPasteSuffixButton(
        tooltip: pasteTooltip,
        isDirty: isDirty,
        accentColor: accentColor,
        onTap: onPaste,
      ),
    );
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

    final copyProdAction = _MiniCopyActionButton(
      valueToCopy: '$productiveActual',
      tooltip: 'Copy Actual Prod. Calls ($productiveActual)',
      copiedMessage: 'Copied Actual Prod. Calls: $productiveActual',
      accentColor: const Color(0xFF2563EB),
    );
    final rawStt = sttActual.toStringAsFixed(2);
    final copySttAction = _MiniCopyActionButton(
      valueToCopy: rawStt,
      tooltip: 'Copy Actual STT ($rawStt)',
      copiedMessage: 'Copied Actual STT: $rawStt',
      accentColor: const Color(0xFF0D9488),
    );

    const unsavedTextStyle = TextStyle(
      color: Color(0xFFDC2626),
      fontWeight: FontWeight.w700,
    );

    return Container(
      decoration: DashboardCardTheme.elevatedCardDecoration(),
      padding: EdgeInsets.all(mode == _SupervisorAgileViewMode.wide ? 15 : 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              UserAvatar(
                profilePicUrl: salesman.profilePic,
                displayName: _displayName,
                radius: mode == _SupervisorAgileViewMode.wide ? 20 : 16,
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
                      style: TextStyle(
                        fontSize:
                            mode == _SupervisorAgileViewMode.wide ? 15 : 14,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFF0F172A),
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
          if (mode == _SupervisorAgileViewMode.wide) ...[
            LayoutBuilder(
              builder: (context, constraints) {
                final stacked = constraints.maxWidth < 340;

                final productiveField = TextFormField(
                  controller: productiveTargetController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: isProductiveDirty ? unsavedTextStyle : null,
                  onChanged: (_) => onTargetChanged(),
                  decoration: _buildTargetDecoration(
                    labelText: 'Prod. Calls Target',
                    hintText: '0-100',
                    isDirty: isProductiveDirty,
                    accentColor: const Color(0xFF2563EB),
                    pasteTooltip: 'Paste Prod. Calls target from clipboard',
                    onPaste: () => _pasteProductiveTarget(context),
                  ),
                  validator: (value) {
                    final parsed = int.tryParse((value ?? '').trim());
                    if (parsed == null) return 'Target is required';
                    if (parsed < 0 || parsed > 100) {
                      return 'Target must be between 0 and 100';
                    }
                    return null;
                  },
                );

                final sttField = TextFormField(
                  controller: sttTargetController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: const [_TwoDecimalInputFormatter()],
                  style: isSttDirty ? unsavedTextStyle : null,
                  onChanged: (_) => onTargetChanged(),
                  decoration: _buildTargetDecoration(
                    labelText: 'STT Target',
                    hintText: 'e.g. 5000.00',
                    isDirty: isSttDirty,
                    accentColor: const Color(0xFF0D9488),
                    pasteTooltip: 'Paste STT target from clipboard',
                    onPaste: () => _pasteSttTarget(context),
                  ),
                  validator: (value) {
                    final text = (value ?? '').trim();
                    if (text.isEmpty) return 'STT target is required';
                    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(text)) {
                      return 'Use numeric format, max 2 decimals';
                    }
                    return null;
                  },
                );

                if (stacked) {
                  return Column(
                    children: [
                      productiveField,
                      const SizedBox(height: 10),
                      sttField,
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(child: productiveField),
                    const SizedBox(width: 10),
                    Expanded(child: sttField),
                  ],
                );
              },
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final stacked = constraints.maxWidth < 260;

                final productiveBox = DashboardMetricTile(
                  icon: Icons.storefront_outlined,
                  accentColor: const Color(0xFF2563EB),
                  label: 'Prod. Calls (Actual / Target)',
                  value: '$productiveActual / $productiveTarget',
                  subtitle:
                      '${productiveIndex.toStringAsFixed(2)}x • ${productivePercent.toStringAsFixed(1)}%',
                  progressPercent: productivePercent,
                  trailingAction: copyProdAction,
                );
                final sttBox = DashboardMetricTile(
                  icon: Icons.payments_outlined,
                  accentColor: const Color(0xFF0D9488),
                  label: 'STT (Actual / Target)',
                  value:
                      '${currency.format(sttActual)} / ${currency.format(sttTarget)}',
                  subtitle:
                      '${sttIndex.toStringAsFixed(2)}x • ${sttPercent.toStringAsFixed(1)}%',
                  progressPercent: sttPercent,
                  trailingAction: copySttAction,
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
                      const SizedBox(width: 8),
                      Expanded(child: sttBox),
                    ],
                  ),
                );
              },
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
                    trailingAction: copyProdAction,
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
                    trailingAction: copySttAction,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Small, crisp, non-overlapping copy button positioned in the top-right header
/// row of each metric tile.
class _MiniCopyActionButton extends StatefulWidget {
  final String valueToCopy;
  final String tooltip;
  final String copiedMessage;
  final Color accentColor;

  const _MiniCopyActionButton({
    required this.valueToCopy,
    required this.tooltip,
    required this.copiedMessage,
    required this.accentColor,
  });

  @override
  State<_MiniCopyActionButton> createState() => _MiniCopyActionButtonState();
}

class _MiniCopyActionButtonState extends State<_MiniCopyActionButton> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleCopy() async {
    await Clipboard.setData(ClipboardData(text: widget.valueToCopy));
    if (!mounted) return;
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(widget.copiedMessage),
          duration: const Duration(milliseconds: 1400),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final activeColor =
        _copied ? const Color(0xFF059669) : widget.accentColor;

    return Tooltip(
      message: _copied ? 'Copied!' : widget.tooltip,
      child: Material(
        color: activeColor.withValues(alpha: _copied ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: _handleCopy,
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            width: 22,
            height: 22,
            child: Icon(
              _copied ? Icons.check_rounded : Icons.content_copy_rounded,
              size: 13,
              color: activeColor,
            ),
          ),
        ),
      ),
    );
  }
}

/// Small, crisp paste button rendered cleanly inside target input fields via
/// `suffixIcon` without overlapping text or floating labels.
class _MiniPasteSuffixButton extends StatelessWidget {
  final String tooltip;
  final bool isDirty;
  final Color accentColor;
  final VoidCallback onTap;

  const _MiniPasteSuffixButton({
    required this.tooltip,
    required this.isDirty,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = isDirty ? const Color(0xFFDC2626) : accentColor;
    return Center(
      widthFactor: 1.0,
      heightFactor: 1.0,
      child: Padding(
        padding: const EdgeInsets.only(right: 5),
        child: Tooltip(
          message: tooltip,
          child: Material(
            color: color.withValues(alpha: 0.1),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
              side: BorderSide(color: color.withValues(alpha: 0.25), width: 0.8),
            ),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(7),
              child: SizedBox(
                width: 26,
                height: 26,
                child: Center(
                  child: Icon(
                    Icons.content_paste_rounded,
                    size: 15,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AgileViewToggle extends StatelessWidget {
  final _SupervisorAgileViewMode mode;
  final ValueChanged<_SupervisorAgileViewMode> onChanged;

  const _AgileViewToggle({required this.mode, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final isExpanded = MediaQuery.sizeOf(context).width >= 700;
    return ToggleButtons(
      constraints: const BoxConstraints(minWidth: 40, minHeight: 36),
      isSelected: [
        mode == _SupervisorAgileViewMode.wide,
        mode == _SupervisorAgileViewMode.compact,
      ],
      onPressed: (index) {
        onChanged(
          index == 0
              ? _SupervisorAgileViewMode.wide
              : _SupervisorAgileViewMode.compact,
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

class _TwoDecimalInputFormatter extends TextInputFormatter {
  const _TwoDecimalInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.isEmpty) return newValue;

    final isValid = RegExp(r'^\d*(\.\d{0,2})?$').hasMatch(newValue.text);
    return isValid ? newValue : oldValue;
  }
}

class _SupervisorAgileData {
  final String date;
  final List<AppUser> team;
  final Map<String, AgileTarget> targetsBySalesman;
  final Map<String, AgileSubmission> submissionsBySalesman;

  const _SupervisorAgileData({
    required this.date,
    required this.team,
    required this.targetsBySalesman,
    required this.submissionsBySalesman,
  });
}
