import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';

class UserFormSubmission {
  final String name;
  final String email;
  final String? password;
  final UserRole role;
  final bool active;
  final String? supervisorId;
  final String? encoderId;
  final SalesmanClassification salesmanClassification;
  final String? branchId;
  final List<String> branchIds;
  final String? salesmanRefCode;

  const UserFormSubmission({
    required this.name,
    required this.email,
    this.password,
    required this.role,
    required this.active,
    this.supervisorId,
    this.encoderId,
    required this.salesmanClassification,
    this.branchId,
    this.branchIds = const [],
    this.salesmanRefCode,
  });
}

/// Redesigned responsive Add / Edit User modal with section cards, dynamic
/// single/multi-branch selection, Salesman Reference Code uniqueness check,
/// and Admin approval-submission support.
Future<UserFormSubmission?> showUserFormDialog({
  required BuildContext context,
  required AppUser actor,
  required List<CompanyBranch> allBranches,
  required List<AppUser> allUsers,
  required List<AppUser> supervisors,
  required List<AppUser> encoders,
  AppUser? editingUser,
}) {
  return showDialog<UserFormSubmission>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UserFormDialog(
      actor: actor,
      allBranches: allBranches,
      allUsers: allUsers,
      supervisors: supervisors,
      encoders: encoders,
      editingUser: editingUser,
    ),
  );
}

class _UserFormDialog extends StatefulWidget {
  final AppUser actor;
  final List<CompanyBranch> allBranches;
  final List<AppUser> allUsers;
  final List<AppUser> supervisors;
  final List<AppUser> encoders;
  final AppUser? editingUser;

  const _UserFormDialog({
    required this.actor,
    required this.allBranches,
    required this.allUsers,
    required this.supervisors,
    required this.encoders,
    this.editingUser,
  });

  @override
  State<_UserFormDialog> createState() => _UserFormDialogState();
}

class _UserFormDialogState extends State<_UserFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _emailController;
  late final TextEditingController _passwordController;
  late final TextEditingController _refCodeController;

  late UserRole _selectedRole;
  late bool _isActive;
  String? _selectedSupervisorId;
  String? _selectedEncoderId;
  late SalesmanClassification _selectedClassification;
  String? _selectedSingleBranchId;
  late Set<String> _selectedMultiBranchIds;
  bool _obscurePassword = true;
  String? _validationError;

  bool get _isEditing => widget.editingUser != null;
  bool get _isActorSuperuser => widget.actor.role == UserRole.superuser;
  bool get _isAdminCreateRequest => !_isEditing && !_isActorSuperuser;

  List<CompanyBranch> get _availableBranches =>
      BranchScopeHelper.visibleBranchesForViewer(
        widget.allBranches,
        widget.actor,
        activeOnly: true,
      );

  List<UserRole> get _allowedRoles {
    if (_isActorSuperuser) {
      return const [
        UserRole.salesman,
        UserRole.encoder,
        UserRole.supervisor,
        UserRole.manager,
        UserRole.admin,
        UserRole.superuser,
      ];
    }
    return const [
      UserRole.salesman,
      UserRole.encoder,
      UserRole.supervisor,
      UserRole.manager,
    ];
  }

  @override
  void initState() {
    super.initState();
    final u = widget.editingUser;
    _nameController = TextEditingController(text: u?.name ?? '');
    _emailController = TextEditingController(text: u?.email ?? '');
    _passwordController = TextEditingController();
    _refCodeController = TextEditingController(text: u?.salesmanRefCode ?? '');

    _selectedRole = u?.role ?? UserRole.salesman;
    if (!_allowedRoles.contains(_selectedRole)) {
      _selectedRole = _allowedRoles.first;
    }
    _isActive = u?.active ?? true;
    _selectedSupervisorId = u?.supervisorId;
    _selectedEncoderId = u?.encoderId;
    _selectedClassification =
        u?.salesmanClassification ?? SalesmanClassification.booking;

    final availIds = _availableBranches.map((b) => b.id).toSet();
    final initSingle = u?.branchId?.trim();
    _selectedSingleBranchId =
        (initSingle != null && availIds.contains(initSingle))
            ? initSingle
            : (!_isActorSuperuser && _availableBranches.length == 1
                ? _availableBranches.first.id
                : null);

    _selectedMultiBranchIds = (u?.effectiveBranchIds ?? const <String>{})
        .where(availIds.contains)
        .toSet();
    if (!_isEditing &&
        !_isActorSuperuser &&
        _availableBranches.length == 1 &&
        _selectedMultiBranchIds.isEmpty) {
      _selectedMultiBranchIds.add(_availableBranches.first.id);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _refCodeController.dispose();
    super.dispose();
  }

  String _roleLabel(UserRole role) {
    switch (role) {
      case UserRole.salesman:
        return 'Salesman';
      case UserRole.encoder:
        return 'Encoder';
      case UserRole.supervisor:
        return 'Supervisor';
      case UserRole.manager:
        return 'Manager';
      case UserRole.admin:
        return 'Admin';
      case UserRole.superuser:
        return 'Superuser';
    }
  }

  IconData _roleIcon(UserRole role) {
    switch (role) {
      case UserRole.salesman:
        return Icons.badge_outlined;
      case UserRole.encoder:
        return Icons.keyboard_alt_outlined;
      case UserRole.supervisor:
        return Icons.supervisor_account_outlined;
      case UserRole.manager:
        return Icons.business_center_outlined;
      case UserRole.admin:
        return Icons.admin_panel_settings_outlined;
      case UserRole.superuser:
        return Icons.verified_user_outlined;
    }
  }

  bool get _isSingleBranch =>
      _selectedRole == UserRole.salesman || _selectedRole == UserRole.encoder;

  bool get _isMultiBranch =>
      _selectedRole == UserRole.admin ||
      _selectedRole == UserRole.manager ||
      _selectedRole == UserRole.supervisor;

  bool _isRefCodeDuplicate(String rawCode) {
    final normalized = rawCode.trim().toUpperCase();
    if (normalized.isEmpty) return false;
    for (final u in widget.allUsers) {
      if (u.uid == widget.editingUser?.uid) continue;
      if ((u.salesmanRefCode ?? '').trim().toUpperCase() == normalized) {
        return true;
      }
    }
    return false;
  }

  void _handleSubmit() {
    setState(() => _validationError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final email = _emailController.text.trim().toLowerCase();
    final password = _passwordController.text.trim();
    final refCode = _refCodeController.text.trim().toUpperCase();

    if (_selectedRole == UserRole.admin && _selectedMultiBranchIds.isEmpty) {
      setState(() {
        _validationError =
            'Assign at least one branch for an Admin account to manage.';
      });
      return;
    }

    if (!_isActorSuperuser) {
      if (_isSingleBranch &&
          (_selectedSingleBranchId == null ||
              _selectedSingleBranchId!.isEmpty)) {
        setState(() {
          _validationError =
              'Select one of your assigned branches for this user.';
        });
        return;
      }
      if (_isMultiBranch && _selectedMultiBranchIds.isEmpty) {
        setState(() {
          _validationError =
              'Select at least one of your assigned branches for this user.';
        });
        return;
      }
    }

    if (_selectedRole == UserRole.salesman && _isRefCodeDuplicate(refCode)) {
      setState(() {
        _validationError =
            'Salesman Reference Code "$refCode" is already assigned to another user.';
      });
      return;
    }

    Navigator.pop(
      context,
      UserFormSubmission(
        name: _nameController.text.trim(),
        email: email,
        password: password.isEmpty ? null : password,
        role: _selectedRole,
        active: _isActive,
        supervisorId:
            _selectedRole == UserRole.salesman ? _selectedSupervisorId : null,
        encoderId:
            _selectedRole == UserRole.salesman ? _selectedEncoderId : null,
        salesmanClassification: _selectedClassification,
        branchId: _isSingleBranch ? _selectedSingleBranchId : null,
        branchIds: _isMultiBranch ? _selectedMultiBranchIds.toList() : const [],
        salesmanRefCode: _selectedRole == UserRole.salesman && refCode.isNotEmpty
            ? refCode
            : null,
      ),
    );
  }

  Widget _buildSectionCard({
    required IconData icon,
    required String title,
    String? subtitle,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: Colors.indigo.shade700),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey.shade600,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _buildBranchSection() {
    final branches = _availableBranches;
    if (_selectedRole == UserRole.superuser) {
      return _buildSectionCard(
        icon: Icons.verified_user_outlined,
        title: 'Branch Access',
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.indigo.shade50,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(Icons.public, size: 18, color: Colors.indigo.shade700),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Superuser is exempted from branch restrictions and has company-wide access.',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (branches.isEmpty) {
      return _buildSectionCard(
        icon: Icons.account_tree_outlined,
        title: 'Branch Assignment',
        child: Text(
          _isActorSuperuser
              ? 'No active branches yet. Create branches first in "+ -> Branch Management".'
              : 'You have no assigned branches yet. Contact Superuser.',
          style: TextStyle(fontSize: 12.5, color: Colors.orange.shade900),
        ),
      );
    }

    if (_isSingleBranch) {
      return _buildSectionCard(
        icon: Icons.account_tree_outlined,
        title: 'Branch Assignment (Single Branch)',
        subtitle: '${_roleLabel(_selectedRole)} belongs to one branch.',
        child: DropdownButtonFormField<String?>(
          initialValue: _selectedSingleBranchId,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Assigned Branch',
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(),
            isDense: true,
          ),
          items: [
            if (_isActorSuperuser)
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Unassigned'),
              ),
            ...branches.map(
              (b) => DropdownMenuItem<String?>(
                value: b.id,
                child: Text(b.displayLabel, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
          onChanged: (val) => setState(() => _selectedSingleBranchId = val),
        ),
      );
    }

    return _buildSectionCard(
      icon: Icons.account_tree_outlined,
      title: 'Branch Assignment (Multi-Branch)',
      subtitle:
          'Select one or more branches that this ${_roleLabel(_selectedRole)} can access.',
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: branches.map((branch) {
          final selected = _selectedMultiBranchIds.contains(branch.id);
          return FilterChip(
            selected: selected,
            label: Text(branch.displayLabel),
            selectedColor: Colors.indigo.shade100,
            checkmarkColor: Colors.indigo.shade800,
            onSelected: (v) {
              setState(() {
                if (v) {
                  _selectedMultiBranchIds.add(branch.id);
                } else {
                  _selectedMultiBranchIds.remove(branch.id);
                }
              });
            },
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSalesmanConfigSection() {
    if (_selectedRole != UserRole.salesman) return const SizedBox.shrink();

    // Filter supervisor/encoder dropdowns nicely if a single branch is chosen
    final filteredSupervisors = _selectedSingleBranchId == null
        ? widget.supervisors
        : widget.supervisors.where((s) {
            if (!s.hasAssignedBranches) return true;
            return s.effectiveBranchIds.contains(_selectedSingleBranchId);
          }).toList();
    final supervisorOptions = filteredSupervisors.isEmpty
        ? widget.supervisors
        : filteredSupervisors;

    final filteredEncoders = _selectedSingleBranchId == null
        ? widget.encoders
        : widget.encoders.where((e) {
            if (!e.hasAssignedBranches) return true;
            return e.effectiveBranchIds.contains(_selectedSingleBranchId);
          }).toList();
    final encoderOptions =
        filteredEncoders.isEmpty ? widget.encoders : filteredEncoders;

    final safeSupervisorId =
        supervisorOptions.any((s) => s.uid == _selectedSupervisorId)
            ? _selectedSupervisorId
            : null;
    final safeEncoderId = encoderOptions.any((e) => e.uid == _selectedEncoderId)
        ? _selectedEncoderId
        : null;

    return _buildSectionCard(
      icon: Icons.badge_outlined,
      title: 'Salesman Settings & DMS Reference',
      subtitle: 'Classification, DMS reference code, and team assignments.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<SalesmanClassification>(
            segments: const [
              ButtonSegment(
                value: SalesmanClassification.booking,
                label: Text('Booking'),
                icon: Icon(Icons.assignment_outlined, size: 16),
              ),
              ButtonSegment(
                value: SalesmanClassification.vanExTruck,
                label: Text('Van Ex-Truck'),
                icon: Icon(Icons.local_shipping_outlined, size: 16),
              ),
            ],
            selected: {_selectedClassification},
            onSelectionChanged: (sel) =>
                setState(() => _selectedClassification = sel.first),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _refCodeController,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Salesman Reference Code (DMS)',
              hintText: 'e.g. KNEA-001',
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(),
              isDense: true,
              prefixIcon: Icon(Icons.qr_code_2_outlined, size: 18),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            initialValue: safeSupervisorId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Assigned Supervisor',
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Not assigned'),
              ),
              ...supervisorOptions.map(
                (s) => DropdownMenuItem<String?>(
                  value: s.uid,
                  child: Text(
                    (s.name?.trim().isNotEmpty == true) ? s.name! : s.email,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            onChanged: (val) => setState(() => _selectedSupervisorId = val),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            initialValue: safeEncoderId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Assigned Encoder (Optional)',
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Not assigned'),
              ),
              ...encoderOptions.map(
                (e) => DropdownMenuItem<String?>(
                  value: e.uid,
                  child: Text(
                    (e.name?.trim().isNotEmpty == true) ? e.name! : e.email,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            onChanged: (val) => setState(() => _selectedEncoderId = val),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final isWide = screenSize.width >= 820;
    final dialogWidth = (screenSize.width - 32).clamp(320.0, 820.0);

    final identityCard = _buildSectionCard(
      icon: Icons.person_outline,
      title: 'Account Identity',
      child: Column(
        children: [
          TextFormField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'Full Name',
              hintText: 'e.g. Juan Dela Cruz',
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(),
              isDense: true,
            ),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Name is required' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'Login Email',
              hintText: 'user@company.com',
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(),
              isDense: true,
            ),
            validator: (v) {
              final text = (v ?? '').trim();
              if (text.isEmpty || !text.contains('@')) {
                return 'Enter a valid email address';
              }
              return null;
            },
          ),
          if (!_isAdminCreateRequest) ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: _isEditing
                    ? 'New Password (leave blank to keep current)'
                    : 'Initial Password',
                filled: true,
                fillColor: Colors.white,
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              validator: (v) {
                final text = (v ?? '').trim();
                if (!_isEditing && text.length < 6) {
                  return 'Password must be at least 6 characters';
                }
                if (_isEditing && text.isNotEmpty && text.length < 6) {
                  return 'Password must be at least 6 characters';
                }
                return null;
              },
            ),
          ] else ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade200),
              ),
              child: Row(
                children: [
                  Icon(Icons.approval_outlined,
                      size: 18, color: Colors.amber.shade900),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Admin user creation requires Superuser approval. Superuser will set the initial password upon approval.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.amber.shade900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Active Account',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              _isActive
                  ? 'User can sign in and access assigned screens.'
                  : 'User is deactivated and cannot sign in.',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
            ),
            value: _isActive,
            onChanged: (v) => setState(() => _isActive = v),
          ),
        ],
      ),
    );

    final roleCard = _buildSectionCard(
      icon: Icons.shield_outlined,
      title: 'Role & Permissions',
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: _allowedRoles.map((role) {
          final selected = _selectedRole == role;
          return ChoiceChip(
            selected: selected,
            avatar: Icon(
              _roleIcon(role),
              size: 16,
              color: selected ? Colors.indigo.shade800 : Colors.grey.shade700,
            ),
            label: Text(_roleLabel(role)),
            selectedColor: Colors.indigo.shade100,
            onSelected: (_) => setState(() => _selectedRole = role),
          );
        }).toList(),
      ),
    );

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: dialogWidth,
          maxHeight: screenSize.height * 0.9,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Gradient / tinted header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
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
                    child: Icon(
                      _isEditing
                          ? Icons.edit_outlined
                          : Icons.person_add_alt_1_outlined,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isEditing
                              ? 'Edit User Profile'
                              : (_isAdminCreateRequest
                                  ? 'Request New User'
                                  : 'Create New User'),
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          _isEditing
                              ? 'Update role, branch access, DMS reference code, or login credentials.'
                              : 'Configure identity, role permissions, and branch assignment.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Flexible(
              child: Form(
                key: _formKey,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_validationError != null) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.error_outline,
                                  size: 18, color: Colors.red.shade700),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _validationError!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Colors.red.shade900,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (isWide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                children: [
                                  identityCard,
                                  const SizedBox(height: 14),
                                  roleCard,
                                ],
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                children: [
                                  _buildBranchSection(),
                                  if (_selectedRole == UserRole.salesman) ...[
                                    const SizedBox(height: 14),
                                    _buildSalesmanConfigSection(),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        )
                      else ...[
                        identityCard,
                        const SizedBox(height: 12),
                        roleCard,
                        const SizedBox(height: 12),
                        _buildBranchSection(),
                        if (_selectedRole == UserRole.salesman) ...[
                          const SizedBox(height: 12),
                          _buildSalesmanConfigSection(),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: _handleSubmit,
                    icon: Icon(
                      _isAdminCreateRequest
                          ? Icons.send_outlined
                          : (_isEditing
                              ? Icons.save_outlined
                              : Icons.person_add_outlined),
                      size: 18,
                    ),
                    label: Text(
                      _isEditing
                          ? 'Save Changes'
                          : (_isAdminCreateRequest
                              ? 'Submit for Superuser Approval'
                              : 'Create User'),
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
