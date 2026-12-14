import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/si_line_config_service.dart';
import 'package:compact_sales_monitoring/services/virtual_printer/invoice_paginator.dart';
import 'package:compact_sales_monitoring/widgets/dashboard_card_theme.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';

class AppVersionSettingsScreen extends StatefulWidget {
  const AppVersionSettingsScreen({super.key});

  @override
  State<AppVersionSettingsScreen> createState() =>
      _AppVersionSettingsScreenState();
}

class _AppVersionSettingsScreenState extends State<AppVersionSettingsScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final TextEditingController _versionController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();

  bool _isLoading = true;
  bool _isSavingOta = false;
  bool _isSavingSiLines = false;
  String? _loadError;

  // Saved baseline values for dirty-state indicators
  String _savedVersion = '';
  String _savedUrl = '';
  SiLineConfig _savedSiConfig = SiLineConfig.fallback;

  // Live editable SI line state
  int _defaultLinesPerPage = InvoicePaginator.maxLinesPerPage;
  Map<String, int> _branchOverrides = {};
  List<CompanyBranch> _branches = const [];
  String? _previewBranchId; // null = preview Company Default

  static const List<int> _quickLinePresets = [8, 9, 10, 12];

  bool get _isOtaDirty =>
      _versionController.text.trim() != _savedVersion ||
      _urlController.text.trim() != _savedUrl;

  bool get _isSiLinesDirty {
    if (_defaultLinesPerPage != _savedSiConfig.defaultLinesPerPage) {
      return true;
    }
    if (_branchOverrides.length != _savedSiConfig.branchLinesPerPage.length) {
      return true;
    }
    for (final entry in _branchOverrides.entries) {
      if (_savedSiConfig.branchLinesPerPage[entry.key] != entry.value) {
        return true;
      }
    }
    return false;
  }

  bool get _hasValidHttpsUrl {
    final text = _urlController.text.trim();
    final uri = Uri.tryParse(text);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    _versionController.addListener(_onTextChanged);
    _urlController.addListener(_onTextChanged);
    _loadAll();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadAll() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final companyId = context.read<AuthProvider>().currentUser?.companyId;
      final results = await Future.wait<dynamic>([
        _firestoreService.getAppConfig(),
        _firestoreService.getBranchesByCompany(companyId),
      ]);
      if (!mounted) return;

      final config = results[0] as Map<String, dynamic>?;
      final branches = (results[1] as List<CompanyBranch>)
        ..sort((a, b) {
          if (a.active != b.active) return a.active ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });

      final version = (config?['latest_version'] as String?)?.trim() ?? '';
      final url = (config?['download_url'] as String?)?.trim() ?? '';
      final siConfig = SiLineConfig.fromAppConfigMap(config);
      SiLineConfigService.primeMemoryCache(siConfig);

      _versionController.text = version;
      _urlController.text = url;

      setState(() {
        _savedVersion = version;
        _savedUrl = url;
        _savedSiConfig = siConfig;
        _defaultLinesPerPage = siConfig.defaultLinesPerPage;
        _branchOverrides = Map<String, int>.from(siConfig.branchLinesPerPage);
        _branches = branches;
        if (_previewBranchId != null &&
            !branches.any((b) => b.id == _previewBranchId)) {
          _previewBranchId = null;
        }
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Failed to load settings: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _saveOtaConfig() async {
    final version = _versionController.text.trim();
    final url = _urlController.text.trim();

    if (version.isEmpty || url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please fill out both Latest App Version and APK Download URL.'),
        ),
      );
      return;
    }

    setState(() => _isSavingOta = true);
    try {
      await _firestoreService.updateAppConfig(version, url);
      if (!mounted) return;
      setState(() {
        _savedVersion = version;
        _savedUrl = url;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('OTA App Version configuration updated successfully!'),
          backgroundColor: Color(0xFF059669),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to save OTA config: $e'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSavingOta = false);
      }
    }
  }

  Future<void> _saveSiLineConfig() async {
    setState(() => _isSavingSiLines = true);
    try {
      final cleanDefault = InvoicePaginator.normalizeLinesPerPage(
        _defaultLinesPerPage,
      );
      final cleanOverrides = <String, int>{};
      for (final entry in _branchOverrides.entries) {
        final normalized = InvoicePaginator.normalizeLinesPerPage(entry.value);
        cleanOverrides[entry.key] = normalized;
      }

      await _firestoreService.updateSiLineConfig(
        defaultLinesPerPage: cleanDefault,
        branchLinesPerPage: cleanOverrides,
      );

      final updated = SiLineConfig(
        defaultLinesPerPage: cleanDefault,
        branchLinesPerPage: cleanOverrides,
      );
      await SiLineConfigService.saveCachedConfig(updated);

      if (!mounted) return;
      setState(() {
        _savedSiConfig = updated;
        _defaultLinesPerPage = cleanDefault;
        _branchOverrides = Map<String, int>.from(cleanOverrides);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Sales Invoice item line settings saved! New captures, manual entries, and Excel imports will use these limits.',
          ),
          backgroundColor: Color(0xFF059669),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to save SI line settings: $e'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSavingSiLines = false);
      }
    }
  }

  void _resetSiLineEdits() {
    setState(() {
      _defaultLinesPerPage = _savedSiConfig.defaultLinesPerPage;
      _branchOverrides = Map<String, int>.from(
        _savedSiConfig.branchLinesPerPage,
      );
    });
  }

  void _setDefaultLines(int next) {
    final clamped = InvoicePaginator.normalizeLinesPerPage(next);
    setState(() => _defaultLinesPerPage = clamped);
  }

  void _setBranchLines(String branchId, int next) {
    final clamped = InvoicePaginator.normalizeLinesPerPage(next);
    setState(() {
      _branchOverrides[branchId] = clamped;
      _previewBranchId = branchId;
    });
  }

  void _clearBranchOverride(String branchId) {
    setState(() {
      _branchOverrides.remove(branchId);
      if (_previewBranchId == branchId) {
        _previewBranchId = null;
      }
    });
  }

  int _effectiveLinesForBranch(String branchId) {
    return _branchOverrides[branchId] ?? _defaultLinesPerPage;
  }

  @override
  void dispose() {
    _versionController.removeListener(_onTextChanged);
    _urlController.removeListener(_onTextChanged);
    _versionController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('App Version & SI Settings'),
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Reload settings',
            onPressed: _isLoading ? null : _loadAll,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: DeviceActivationBannerWrapper(
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _loadError != null
                ? _buildErrorState()
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 980;
                      final horizontalPad = constraints.maxWidth >= 640 ? 24.0 : 14.0;
                      return SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          horizontalPad,
                          20,
                          horizontalPad,
                          32,
                        ),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1220),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildHeroHeader(constraints.maxWidth),
                                const SizedBox(height: 18),
                                if (isWide)
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        flex: 5,
                                        child: _buildOtaUpdateCard(),
                                      ),
                                      const SizedBox(width: 18),
                                      Expanded(
                                        flex: 7,
                                        child: _buildSiLinesCard(),
                                      ),
                                    ],
                                  )
                                else ...[
                                  _buildSiLinesCard(),
                                  const SizedBox(height: 18),
                                  _buildOtaUpdateCard(),
                                ],
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
      ),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Container(
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(24),
        constraints: const BoxConstraints(maxWidth: 460),
        decoration: DashboardCardTheme.elevatedCardDecoration(),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 44,
              color: Colors.red.shade600,
            ),
            const SizedBox(height: 12),
            Text(
              _loadError ?? 'Unable to load settings.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _loadAll,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroHeader(double maxWidth) {
    final versionLabel = _savedVersion.isEmpty ? 'Not Set' : 'v$_savedVersion';
    final overrideCount = _branchOverrides.length;

    return Container(
      padding: EdgeInsets.all(maxWidth < 600 ? 16 : 20),
      decoration: DashboardCardTheme.elevatedCardDecoration(
        borderColor: const Color(0xFFE0E7FF),
      ),
      child: Wrap(
        spacing: 16,
        runSpacing: 14,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF4F46E5), Color(0xFF0D9488)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: const Icon(
                  Icons.tune_rounded,
                  color: Colors.white,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxWidth < 640 ? maxWidth - 110 : 520,
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'App Version & Sales Invoice Configuration',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                        letterSpacing: -0.2,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      'Manage forced Android OTA releases and customize physical BIR Sales Invoice item line limits per branch.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF64748B),
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              DashboardPill(
                label: 'APK $versionLabel',
                backgroundColor: const Color(0xFFEEF2FF),
                foregroundColor: const Color(0xFF3730A3),
                icon: Icons.android_rounded,
              ),
              DashboardPill(
                label: 'Default SI: $_defaultLinesPerPage lines',
                backgroundColor: const Color(0xFFECFDF5),
                foregroundColor: const Color(0xFF047857),
                icon: Icons.receipt_long_rounded,
              ),
              DashboardPill(
                label: overrideCount == 0
                    ? 'No Branch Overrides'
                    : '$overrideCount Branch ${overrideCount == 1 ? 'Override' : 'Overrides'}',
                backgroundColor: overrideCount > 0
                    ? const Color(0xFFFFFBEB)
                    : const Color(0xFFF1F5F9),
                foregroundColor: overrideCount > 0
                    ? const Color(0xFFB45309)
                    : const Color(0xFF475569),
                icon: Icons.account_tree_rounded,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOtaUpdateCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: DashboardCardTheme.elevatedCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFEEF2FF),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.system_update_rounded,
                  color: Color(0xFF4F46E5),
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Automated OTA Updates',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Android APK release gate',
                      style: TextStyle(
                        fontSize: 12,
                        color: Color(0xFF64748B),
                      ),
                    ),
                  ],
                ),
              ),
              if (_isOtaDirty)
                const DashboardPill(
                  label: 'Unsaved',
                  backgroundColor: Color(0xFFFFF7ED),
                  foregroundColor: Color(0xFFC2410C),
                  showDot: true,
                ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: Color(0xFF4F46E5),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Salesmen running an older Android version will be prompted to install the new APK. Updates automatically defer while a salesman has an active call or unsynced offline data.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Color(0xFF475569),
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _versionController,
            decoration: InputDecoration(
              labelText: 'Latest App Version',
              hintText: 'e.g., 3.3.0',
              helperText: 'Must match the pubspec.yaml version (MAJOR.MINOR.PATCH)',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              prefixIcon: const Icon(Icons.new_releases_outlined),
              suffixIcon: _versionController.text.trim().isNotEmpty
                  ? Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          'v${_versionController.text.trim()}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF3730A3),
                          ),
                        ),
                        backgroundColor: const Color(0xFFEEF2FF),
                        side: BorderSide.none,
                      ),
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: 'APK Download URL',
              hintText: 'https://github.com/.../app-release.apk',
              helperText: _urlController.text.trim().isEmpty
                  ? 'Direct download URL to the signed release APK'
                  : (_hasValidHttpsUrl
                      ? 'Valid download URL detected'
                      : 'URL should start with https://'),
              helperStyle: TextStyle(
                color: _urlController.text.trim().isEmpty
                    ? null
                    : (_hasValidHttpsUrl
                        ? const Color(0xFF059669)
                        : const Color(0xFFD97706)),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              prefixIcon: const Icon(Icons.link_rounded),
              suffixIcon: _urlController.text.trim().isNotEmpty
                  ? IconButton(
                      tooltip: 'Copy URL',
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: _urlController.text.trim()),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('APK URL copied to clipboard.'),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18),
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 22),
          SizedBox(
            height: 46,
            child: FilledButton.icon(
              onPressed: _isSavingOta ? null : _saveOtaConfig,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF4F46E5),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: _isSavingOta
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : const Icon(Icons.save_rounded, size: 19),
              label: Text(
                _isSavingOta ? 'Saving OTA Settings...' : 'Save OTA Settings',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSiLinesCard() {
    final previewBranch = _previewBranchId == null
        ? null
        : _branches.where((b) => b.id == _previewBranchId).firstOrNull;
    final previewLines = previewBranch != null
        ? _effectiveLinesForBranch(previewBranch.id)
        : _defaultLinesPerPage;
    final previewTitle = previewBranch != null
        ? previewBranch.displayLabel
        : 'Company Default';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: DashboardCardTheme.elevatedCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.receipt_long_rounded,
                  color: Color(0xFF059669),
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Sales Invoice (SI) Item Lines',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Per-branch physical BIR SI form capacity (5–25 lines per page)',
                      style: TextStyle(
                        fontSize: 12,
                        color: Color(0xFF64748B),
                      ),
                    ),
                  ],
                ),
              ),
              if (_isSiLinesDirty)
                const DashboardPill(
                  label: 'Unsaved',
                  backgroundColor: Color(0xFFFFF7ED),
                  foregroundColor: Color(0xFFC2410C),
                  showDot: true,
                ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF0FDF4),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFBBF7D0)),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.verified_outlined,
                  size: 16,
                  color: Color(0xFF047857),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Customize how many item rows fit on one Sales Invoice page per branch (e.g., Aurora KEA = 10 lines, Nueva Ecija KNE = 9 lines). Applies to Android SFA capture, Manual Transactions, and Single/Bulk Excel Imports while keeping historical invoices intact.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Color(0xFF065F46),
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // Section 1: Company Default Fallback
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Company Default Fallback',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Used for branches without a custom rule and unassigned salesmen',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                    _buildLineStepper(
                      value: _defaultLinesPerPage,
                      onChanged: _setDefaultLines,
                      accentColor: const Color(0xFF4F46E5),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Quick presets:',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF64748B),
                      ),
                    ),
                    for (final preset in _quickLinePresets)
                      ChoiceChip(
                        label: Text('$preset lines'),
                        selected: _defaultLinesPerPage == preset,
                        visualDensity: VisualDensity.compact,
                        labelStyle: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: _defaultLinesPerPage == preset
                              ? const Color(0xFF3730A3)
                              : const Color(0xFF475569),
                        ),
                        selectedColor: const Color(0xFFEEF2FF),
                        onSelected: (_) => _setDefaultLines(preset),
                      ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),

          // Section 2: Per-Branch SI Line Overrides
          Row(
            children: [
              const Text(
                'Per-Branch SI Line Rules',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(width: 8),
              DashboardPill(
                label: '${_branches.length} ${_branches.length == 1 ? 'Branch' : 'Branches'}',
                backgroundColor: const Color(0xFFF1F5F9),
                foregroundColor: const Color(0xFF475569),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_branches.isEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: const Row(
                children: [
                  Icon(Icons.account_tree_outlined, color: Color(0xFF94A3B8)),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'No branches configured yet. Create branches in Users -> + -> Branch Management to assign branch-specific SI line counts.',
                      style: TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
                    ),
                  ),
                ],
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < _branches.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _buildBranchLineTile(_branches[i]),
                ],
              ],
            ),

          const SizedBox(height: 18),

          // Section 3: Live Mini BIR Invoice Grid Preview
          _buildLiveSiPreview(
            title: previewTitle,
            linesPerPage: previewLines,
          ),

          const SizedBox(height: 20),

          // Save / Reset actions
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.end,
            children: [
              if (_isSiLinesDirty)
                OutlinedButton.icon(
                  onPressed: _isSavingSiLines ? null : _resetSiLineEdits,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 46),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  label: const Text('Discard Changes'),
                ),
              FilledButton.icon(
                onPressed: _isSavingSiLines ? null : _saveSiLineConfig,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF059669),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(210, 46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: _isSavingSiLines
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.save_rounded, size: 19),
                label: Text(
                  _isSavingSiLines
                      ? 'Saving SI Settings...'
                      : 'Save SI Line Settings',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBranchLineTile(CompanyBranch branch) {
    final isCustomized = _branchOverrides.containsKey(branch.id);
    final effectiveLines = _effectiveLinesForBranch(branch.id);
    final isPreviewSelected = _previewBranchId == branch.id;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isCustomized
            ? const Color(0xFFF0FDF4)
            : (isPreviewSelected ? const Color(0xFFF8FAFC) : Colors.white),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isPreviewSelected
              ? const Color(0xFF059669)
              : (isCustomized
                  ? const Color(0xFF86EFAC)
                  : const Color(0xFFE2E8F0)),
          width: isPreviewSelected ? 1.4 : 1.0,
        ),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _previewBranchId = branch.id),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: isCustomized
                        ? const Color(0xFFD1FAE5)
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.storefront_rounded,
                    size: 19,
                    color: isCustomized
                        ? const Color(0xFF047857)
                        : const Color(0xFF64748B),
                  ),
                ),
                const SizedBox(width: 11),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          branch.name,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        if (branch.code != null && branch.code!.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEEF2FF),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              branch.code!,
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF3730A3),
                              ),
                            ),
                          ),
                        ],
                        if (!branch.active) ...[
                          const SizedBox(width: 6),
                          DashboardPill.status(active: false),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isCustomized
                              ? Icons.tune_rounded
                              : Icons.subdirectory_arrow_right_rounded,
                          size: 13,
                          color: isCustomized
                              ? const Color(0xFF047857)
                              : const Color(0xFF64748B),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isCustomized
                              ? 'Custom: $effectiveLines lines / SI page'
                              : 'Using Default ($effectiveLines lines / SI page)',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: isCustomized
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isCustomized
                                ? const Color(0xFF047857)
                                : const Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildLineStepper(
                value: effectiveLines,
                onChanged: (next) => _setBranchLines(branch.id, next),
                accentColor: isCustomized
                    ? const Color(0xFF059669)
                    : const Color(0xFF475569),
              ),
              const SizedBox(width: 4),
              if (isCustomized)
                IconButton(
                  tooltip: 'Reset to Company Default ($_defaultLinesPerPage)',
                  onPressed: () => _clearBranchOverride(branch.id),
                  icon: const Icon(
                    Icons.restart_alt_rounded,
                    size: 19,
                    color: Color(0xFF64748B),
                  ),
                )
              else
                const SizedBox(width: 8),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLineStepper({
    required int value,
    required ValueChanged<int> onChanged,
    required Color accentColor,
  }) {
    final canDecrement = value > InvoicePaginator.minAllowedLinesPerPage;
    final canIncrement = value < InvoicePaginator.maxAllowedLinesPerPage;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFCBD5E1)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Decrease lines',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            onPressed: canDecrement ? () => onChanged(value - 1) : null,
            icon: const Icon(Icons.remove_rounded, size: 17),
          ),
          Container(
            constraints: const BoxConstraints(minWidth: 52),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$value',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: accentColor,
                    height: 1.0,
                  ),
                ),
                const Text(
                  'lines',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF64748B),
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Increase lines',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            onPressed: canIncrement ? () => onChanged(value + 1) : null,
            icon: const Icon(Icons.add_rounded, size: 17),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveSiPreview({
    required String title,
    required int linesPerPage,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFDF7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE5DEC3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.visibility_outlined,
                    size: 16,
                    color: Color(0xFF92400E),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'BIR SI Sheet Preview · $title ($linesPerPage lines)',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF78350F),
                    ),
                  ),
                ],
              ),
              if (_branches.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    ChoiceChip(
                      label: const Text('Default'),
                      selected: _previewBranchId == null,
                      visualDensity: VisualDensity.compact,
                      labelStyle: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                      onSelected: (_) => setState(() => _previewBranchId = null),
                    ),
                    for (final b in _branches.where((e) => e.active))
                      ChoiceChip(
                        label: Text(b.code?.isNotEmpty == true ? b.code! : b.name),
                        selected: _previewBranchId == b.id,
                        visualDensity: VisualDensity.compact,
                        labelStyle: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                        onSelected: (_) =>
                            setState(() => _previewBranchId = b.id),
                      ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: const Color(0xFF475569), width: 0.9),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  decoration: const BoxDecoration(
                    color: Color(0xFFF3EEC8),
                    border: Border(
                      bottom: BorderSide(color: Color(0xFF475569), width: 0.8),
                    ),
                  ),
                  child: const Row(
                    children: [
                      SizedBox(
                        width: 28,
                        child: Text(
                          'No.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 5,
                        child: Text(
                          'Item Description',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          'QTY',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          'Amount',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                for (var row = 1; row <= linesPerPage; row++)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: row == linesPerPage && linesPerPage != 9
                          ? const Color(0xFFECFDF5)
                          : (row.isEven
                              ? const Color(0xFFFAFAFA)
                              : Colors.white),
                      border: row < linesPerPage
                          ? const Border(
                              bottom: BorderSide(
                                color: Color(0xFFE2E8F0),
                                width: 0.7,
                              ),
                            )
                          : null,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 28,
                          child: Text(
                            '$row',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: row == linesPerPage && linesPerPage != 9
                                  ? const Color(0xFF047857)
                                  : const Color(0xFF64748B),
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 5,
                          child: Text(
                            row <= 2
                                ? 'SAMPLE PRODUCT LINE $row'
                                : (row == linesPerPage
                                    ? 'Last physical line on Page 1 (Row $row)'
                                    : '—'),
                            style: TextStyle(
                              fontSize: 10,
                              color: row <= 2
                                  ? const Color(0xFF1E293B)
                                  : (row == linesPerPage
                                      ? const Color(0xFF047857)
                                      : const Color(0xFFCBD5E1)),
                              fontStyle: row == linesPerPage
                                  ? FontStyle.italic
                                  : FontStyle.normal,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            row <= 2 ? '${row * 2} CS' : '',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 10,
                              color: Color(0xFF475569),
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            row <= 2 ? (row * 652.62).toStringAsFixed(2) : '',
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
