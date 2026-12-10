import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';

/// Two-tab Branch Management modal:
/// - Tab 1: Create / Edit / Toggle Branches (Superuser-only write; Admin read-only)
/// - Tab 2: Assign Users to Branches (Single-Branch for Salesman/Encoder,
///          Multi-Branch for Admin/Manager/Supervisor, Exempted for Superuser)
Future<bool> showBranchManagementDialog({
  required BuildContext context,
  required AppUser actor,
  required List<CompanyBranch> initialBranches,
  required List<AppUser> allUsers,
}) async {
  final changed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _BranchManagementDialog(
      actor: actor,
      initialBranches: initialBranches,
      allUsers: allUsers,
    ),
  );
  return changed == true;
}

class _BranchManagementDialog extends StatefulWidget {
  final AppUser actor;
  final List<CompanyBranch> initialBranches;
  final List<AppUser> allUsers;

  const _BranchManagementDialog({
    required this.actor,
    required this.initialBranches,
    required this.allUsers,
  });

  @override
  State<_BranchManagementDialog> createState() =>
      _BranchManagementDialogState();
}

class _BranchManagementDialogState extends State<_BranchManagementDialog>
    with SingleTickerProviderStateMixin {
  final FirestoreService _firestoreService = FirestoreService();
  late final TabController _tabController;

  late List<CompanyBranch> _branches;
  late List<AppUser> _users;

  // Tab 1 (Create branch)
  final TextEditingController _branchNameController = TextEditingController();
  final TextEditingController _branchCodeController = TextEditingController();
  bool _isSavingBranch = false;

  // Tab 2 (User assignment)
  final TextEditingController _userSearchController = TextEditingController();
  UserRole? _roleFilter;
  final Map<String, String?> _draftSingleBranch = {};
  final Map<String, Set<String>> _draftMultiBranches = {};
  final Set<String> _dirtyUserIds = {};
  bool _isSavingAssignments = false;
  bool _didChangeAnything = false;

  bool get _isSuperuser => widget.actor.role == UserRole.superuser;

  List<CompanyBranch> get _visibleBranches =>
      BranchScopeHelper.visibleBranchesForViewer(
        _branches,
        widget.actor,
        activeOnly: false,
      );

  List<CompanyBranch> get _assignableActiveBranches =>
      BranchScopeHelper.visibleBranchesForViewer(
        _branches,
        widget.actor,
        activeOnly: true,
      );

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _branches = List<CompanyBranch>.from(widget.initialBranches);
    _users = BranchScopeHelper.filterUsersForViewer(
      widget.allUsers,
      viewer: widget.actor,
      forUserManagement: true,
    );
    _seedDrafts();
  }

  void _seedDrafts() {
    _draftSingleBranch.clear();
    _draftMultiBranches.clear();
    for (final u in _users) {
      if (u.isSingleBranchRole) {
        _draftSingleBranch[u.uid] = u.branchId;
      } else if (u.isMultiBranchRole) {
        _draftMultiBranches[u.uid] = Set<String>.from(u.effectiveBranchIds);
      }
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _branchNameController.dispose();
    _branchCodeController.dispose();
    _userSearchController.dispose();
    super.dispose();
  }

  int _assignedCountForBranch(String branchId) {
    var count = 0;
    for (final u in widget.allUsers) {
      if (u.effectiveBranchIds.contains(branchId)) count++;
    }
    return count;
  }

  Future<void> _handleCreateBranch() async {
    final name = _branchNameController.text.trim();
    final code = _branchCodeController.text.trim().toUpperCase();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a Branch Name first.')),
      );
      return;
    }
    final dup = _branches.any(
      (b) => b.name.toLowerCase() == name.toLowerCase(),
    );
    if (dup) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Branch "$name" already exists.')),
      );
      return;
    }

    final companyId = widget.actor.companyId?.trim() ?? '';
    if (companyId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Your account has no company ID set.')),
      );
      return;
    }

    setState(() => _isSavingBranch = true);
    try {
      final created = await _firestoreService.createBranch(
        companyId: companyId,
        name: name,
        code: code.isEmpty ? null : code,
      );
      if (!mounted) return;
      setState(() {
        _branches.add(created);
        _branches.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
        _branchNameController.clear();
        _branchCodeController.clear();
        _didChangeAnything = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Created branch "${created.name}".')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to create branch: $e')),
      );
    } finally {
      if (mounted) setState(() => _isSavingBranch = false);
    }
  }

  Future<void> _handleEditBranch(CompanyBranch branch) async {
    final nameCtrl = TextEditingController(text: branch.name);
    final codeCtrl = TextEditingController(text: branch.code ?? '');
    var active = branch.active;

    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('Edit Branch'),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Branch Name',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: codeCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Branch Code (Optional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Active'),
                    value: active,
                    onChanged: (v) => setDialogState(() => active = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      );
      if (saved != true || !mounted) return;

      final nextName = nameCtrl.text.trim();
      final nextCode = codeCtrl.text.trim().toUpperCase();
      if (nextName.isEmpty) return;

      await _firestoreService.updateBranch(
        branchId: branch.id,
        name: nextName,
        code: nextCode.isEmpty ? null : nextCode,
        active: active,
      );
      if (!mounted) return;
      setState(() {
        final idx = _branches.indexWhere((b) => b.id == branch.id);
        if (idx >= 0) {
          _branches[idx] = branch.copyWith(
            name: nextName,
            code: nextCode.isEmpty ? null : nextCode,
            clearCode: nextCode.isEmpty,
            active: active,
          );
          _branches.sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
        }
        _didChangeAnything = true;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to update branch: $e')),
      );
    } finally {
      nameCtrl.dispose();
      codeCtrl.dispose();
    }
  }

  Future<void> _handleSaveAssignments() async {
    if (_dirtyUserIds.isEmpty || _isSavingAssignments) return;
    setState(() => _isSavingAssignments = true);
    try {
      final updates =
          <String, ({UserRole role, String? branchId, List<String> branchIds})>{};
      for (final uid in _dirtyUserIds) {
        final user = _users.where((u) => u.uid == uid).firstOrNull;
        if (user == null || user.isBranchExempt) continue;
        updates[uid] = (
          role: user.role,
          branchId: user.isSingleBranchRole ? _draftSingleBranch[uid] : null,
          branchIds: user.isMultiBranchRole
              ? (_draftMultiBranches[uid]?.toList() ?? const <String>[])
              : const <String>[],
        );
      }
      await _firestoreService.batchUpdateUserBranches(updates);
      if (!mounted) return;
      setState(() {
        _dirtyUserIds.clear();
        _didChangeAnything = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Updated branch assignments for ${updates.length} user(s).',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save assignments: $e')),
      );
    } finally {
      if (mounted) setState(() => _isSavingAssignments = false);
    }
  }

  String _roleLabel(UserRole role) {
    switch (role) {
      case UserRole.superuser:
        return 'Superuser';
      case UserRole.admin:
        return 'Admin';
      case UserRole.manager:
        return 'Manager';
      case UserRole.supervisor:
        return 'Supervisor';
      case UserRole.encoder:
        return 'Encoder';
      case UserRole.salesman:
        return 'Salesman';
    }
  }

  Widget _buildBranchesTab() {
    final visible = _visibleBranches;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_isSuperuser)
          Container(
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 16),
            decoration: BoxDecoration(
              color: Colors.indigo.shade50,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.indigo.shade100),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Add New Branch',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 240,
                      child: TextField(
                        controller: _branchNameController,
                        decoration: const InputDecoration(
                          labelText: 'Branch Name',
                          hintText: 'e.g. Nueva Ecija North',
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 150,
                      child: TextField(
                        controller: _branchCodeController,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Code (Optional)',
                          hintText: 'e.g. NE-N',
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _isSavingBranch ? null : _handleCreateBranch,
                      icon: _isSavingBranch
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.add, size: 18),
                      label: const Text('Create Branch'),
                    ),
                  ],
                ),
              ],
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: Colors.blue.shade50,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              'You are managing your Superuser-assigned branch(es). Only Superuser can create or rename branches.',
              style: TextStyle(fontSize: 12.5, color: Colors.blue.shade900),
            ),
          ),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: Text(
                'No branches configured yet.',
                style: TextStyle(color: Colors.grey.shade600),
              ),
            ),
          )
        else
          ...visible.map((branch) {
            final assignedCount = _assignedCountForBranch(branch.id);
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: branch.active
                        ? Colors.indigo.shade50
                        : Colors.grey.shade200,
                    child: Icon(
                      Icons.account_tree_outlined,
                      size: 18,
                      color: branch.active
                          ? Colors.indigo.shade700
                          : Colors.grey.shade600,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                branch.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            if (branch.code != null &&
                                branch.code!.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.indigo.shade50,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  branch.code!,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.indigo.shade800,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$assignedCount assigned user(s) • ${branch.active ? 'Active' : 'Inactive'}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_isSuperuser)
                    IconButton(
                      tooltip: 'Edit Branch',
                      onPressed: () => _handleEditBranch(branch),
                      icon: const Icon(Icons.edit_outlined, size: 19),
                    ),
                ],
              ),
            );
          }),
      ],
    );
  }

  Widget _buildAssignmentsTab() {
    final activeBranches = _assignableActiveBranches;
    final query = _userSearchController.text.trim().toLowerCase();

    final filteredUsers = _users.where((u) {
      if (_roleFilter != null && u.role != _roleFilter) return false;
      if (query.isNotEmpty) {
        final hay =
            '${u.name ?? ''} ${u.email} ${u.displaySalesmanCode} ${_roleLabel(u.role)}'
                .toLowerCase();
        if (!hay.contains(query)) return false;
      }
      return true;
    }).toList()
      ..sort((a, b) {
        final roleCmp = a.role.index.compareTo(b.role.index);
        if (roleCmp != 0) return roleCmp;
        return (a.name ?? a.email)
            .toLowerCase()
            .compareTo((b.name ?? b.email).toLowerCase());
      });

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: TextField(
                  controller: _userSearchController,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    hintText: 'Search name, email, or code...',
                    prefixIcon: Icon(Icons.search, size: 18),
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              DropdownButton<UserRole?>(
                value: _roleFilter,
                hint: const Text('All Roles'),
                items: [
                  const DropdownMenuItem<UserRole?>(
                    value: null,
                    child: Text('All Roles'),
                  ),
                  if (_isSuperuser)
                    const DropdownMenuItem<UserRole?>(
                      value: UserRole.admin,
                      child: Text('Admins (Multi-Branch)'),
                    ),
                  const DropdownMenuItem<UserRole?>(
                    value: UserRole.manager,
                    child: Text('Managers (Multi-Branch)'),
                  ),
                  const DropdownMenuItem<UserRole?>(
                    value: UserRole.supervisor,
                    child: Text('Supervisors (Multi-Branch)'),
                  ),
                  const DropdownMenuItem<UserRole?>(
                    value: UserRole.encoder,
                    child: Text('Encoders (Single Branch)'),
                  ),
                  const DropdownMenuItem<UserRole?>(
                    value: UserRole.salesman,
                    child: Text('Salesmen (Single Branch)'),
                  ),
                ],
                onChanged: (v) => setState(() => _roleFilter = v),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: activeBranches.isEmpty
              ? Center(
                  child: Text(
                    'Create at least one active branch in the Branches tab first.',
                    style: TextStyle(color: Colors.grey.shade600),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: filteredUsers.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, idx) {
                    final u = filteredUsers[idx];
                    final isDirty = _dirtyUserIds.contains(u.uid);
                    final canEditUser =
                        _isSuperuser || (u.role != UserRole.superuser && u.role != UserRole.admin);

                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isDirty ? Colors.indigo.shade50.withValues(alpha: 0.45) : Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isDirty
                              ? Colors.indigo.shade300
                              : Colors.grey.shade200,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              UserAvatar(
                                profilePicUrl: u.profilePic,
                                displayName: (u.name?.trim().isNotEmpty == true)
                                    ? u.name!
                                    : u.email,
                                radius: 16,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      (u.name?.trim().isNotEmpty == true)
                                          ? u.name!
                                          : u.email,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                    Text(
                                      u.role == UserRole.salesman
                                          ? '${u.displaySalesmanCode} • ${u.email}'
                                          : u.email,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: Colors.grey.shade600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.blueGrey.shade50,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '${_roleLabel(u.role)} • ${u.isBranchExempt ? 'Exempted' : (u.isSingleBranchRole ? '1 Branch' : 'Multi-Branch')}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blueGrey.shade800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (u.isBranchExempt)
                            Text(
                              'Exempted from branch restrictions (company-wide).',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.indigo.shade700,
                                fontWeight: FontWeight.w500,
                              ),
                            )
                          else if (u.isSingleBranchRole)
                            DropdownButtonFormField<String?>(
                              initialValue: activeBranches.any(
                                      (b) => b.id == _draftSingleBranch[u.uid])
                                  ? _draftSingleBranch[u.uid]
                                  : null,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                isDense: true,
                                filled: true,
                                fillColor: Colors.white,
                                border: OutlineInputBorder(),
                                labelText: 'Assigned Branch',
                              ),
                              items: [
                                if (_isSuperuser)
                                  const DropdownMenuItem<String?>(
                                    value: null,
                                    child: Text('Unassigned'),
                                  ),
                                ...activeBranches.map(
                                  (b) => DropdownMenuItem<String?>(
                                    value: b.id,
                                    child: Text(b.displayLabel),
                                  ),
                                ),
                              ],
                              onChanged: !canEditUser
                                  ? null
                                  : (val) {
                                      setState(() {
                                        _draftSingleBranch[u.uid] = val;
                                        _dirtyUserIds.add(u.uid);
                                      });
                                    },
                            )
                          else
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: activeBranches.map((branch) {
                                final selectedSet =
                                    _draftMultiBranches.putIfAbsent(
                                  u.uid,
                                  () => <String>{},
                                );
                                final selected =
                                    selectedSet.contains(branch.id);
                                return FilterChip(
                                  selected: selected,
                                  label: Text(branch.displayLabel),
                                  selectedColor: Colors.indigo.shade100,
                                  onSelected: !canEditUser
                                      ? null
                                      : (v) {
                                          setState(() {
                                            if (v) {
                                              selectedSet.add(branch.id);
                                            } else {
                                              selectedSet.remove(branch.id);
                                            }
                                            _dirtyUserIds.add(u.uid);
                                          });
                                        },
                                );
                              }).toList(),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        if (_dirtyUserIds.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.indigo.shade50,
              border: Border(top: BorderSide(color: Colors.indigo.shade100)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${_dirtyUserIds.length} user assignment(s) modified.',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Colors.indigo.shade900,
                    ),
                  ),
                ),
                FilledButton.icon(
                  onPressed:
                      _isSavingAssignments ? null : _handleSaveAssignments,
                  icon: _isSavingAssignments
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save_outlined, size: 17),
                  label: Text(
                    _isSavingAssignments ? 'Saving...' : 'Save Assignments',
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = (screenSize.width - 32).clamp(320.0, 820.0);
    final dialogHeight = (screenSize.height - 64).clamp(440.0, 700.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
              decoration: BoxDecoration(
                color: Colors.indigo.shade50,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(18),
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: Colors.indigo.shade700,
                    foregroundColor: Colors.white,
                    child: const Icon(Icons.account_tree_outlined),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Branch Management',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Create branches and assign single-branch or multi-branch access.',
                          style: TextStyle(fontSize: 12.5, color: Colors.black54),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context, _didChangeAnything),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            TabBar(
              controller: _tabController,
              tabs: const [
                Tab(icon: Icon(Icons.store_outlined, size: 18), text: 'Branches'),
                Tab(
                  icon: Icon(Icons.people_alt_outlined, size: 18),
                  text: 'Assign Users',
                ),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildBranchesTab(),
                  _buildAssignmentsTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
