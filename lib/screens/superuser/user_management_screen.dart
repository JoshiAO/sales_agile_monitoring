import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/widgets/device_activation_banner.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import 'package:compact_sales_monitoring/models/approval_request_model.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/storage_service.dart';
import 'package:compact_sales_monitoring/services/user_provisioning_service.dart';
import 'package:compact_sales_monitoring/widgets/approval_requests_dialog.dart';
import 'package:compact_sales_monitoring/widgets/branch_filter_bar.dart';
import 'package:compact_sales_monitoring/widgets/branch_management_dialog.dart';
import 'package:compact_sales_monitoring/widgets/profile_image_crop_dialog.dart';
import 'package:compact_sales_monitoring/widgets/salesman_ref_code_dialog.dart';
import 'package:compact_sales_monitoring/widgets/si_booklet_manager_dialog.dart';
import 'package:compact_sales_monitoring/widgets/user_avatar.dart';
import 'package:compact_sales_monitoring/widgets/user_form_dialog.dart';

class UserManagementScreen extends StatefulWidget {
  const UserManagementScreen({super.key});

  @override
  State<UserManagementScreen> createState() => _UserManagementScreenState();
}

class _UserManagementScreenState extends State<UserManagementScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final StorageService _storageService = StorageService();
  final ImagePicker _imagePicker = ImagePicker();
  final UserProvisioningService _userProvisioningService =
      UserProvisioningService();

  List<AppUser> _allUsers = [];
  List<AppUser> _supervisors = [];
  List<AppUser> _encoders = [];
  List<CompanyBranch> _branches = [];
  Map<String, CompanyBranch> _branchesById = {};
  String? _selectedSupervisorFilterId;
  String _selectedBranchFilter = BranchFilterValue.all;
  bool _isLoading = false;
  final GlobalKey _fabKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _loadUsers();
  }

  Future<void> _loadUsers({bool silent = false}) async {
    if (!silent || _allUsers.isEmpty) {
      setState(() => _isLoading = true);
    }
    try {
      final companyId =
          context.read<AuthProvider>().currentUser?.companyId;

      final List<AppUser> superusers;
      final List<AppUser> admins;
      final List<AppUser> managers;
      final List<AppUser> salesmen;
      final List<CompanyBranch> branches;

      if (companyId != null && companyId.isNotEmpty) {
        final results = await Future.wait([
          _firestoreService.getUsersByRoleAndCompany(
            UserRole.superuser,
            companyId,
          ),
          _firestoreService.getUsersByRoleAndCompany(
            UserRole.admin,
            companyId,
          ),
          _firestoreService.getUsersByRoleAndCompany(
            UserRole.manager,
            companyId,
          ),
          _firestoreService.getUsersByRoleAndCompany(
            UserRole.supervisor,
            companyId,
          ),
          _firestoreService.getUsersByRoleAndCompany(
            UserRole.encoder,
            companyId,
          ),
          _firestoreService.getUsersByRoleAndCompany(
            UserRole.salesman,
            companyId,
          ),
          _firestoreService.getBranchesByCompany(companyId),
        ]);
        superusers = results[0] as List<AppUser>;
        admins = results[1] as List<AppUser>;
        managers = results[2] as List<AppUser>;
        _supervisors = results[3] as List<AppUser>;
        _encoders = results[4] as List<AppUser>;
        salesmen = results[5] as List<AppUser>;
        branches = results[6] as List<CompanyBranch>;
      } else {
        final results = await Future.wait([
          _firestoreService.getUsersByRole(UserRole.superuser),
          _firestoreService.getUsersByRole(UserRole.admin),
          _firestoreService.getUsersByRole(UserRole.manager),
          _firestoreService.getUsersByRole(UserRole.supervisor),
          _firestoreService.getUsersByRole(UserRole.encoder),
          _firestoreService.getUsersByRole(UserRole.salesman),
          _firestoreService.getBranchesByCompany(null),
        ]);
        superusers = results[0] as List<AppUser>;
        admins = results[1] as List<AppUser>;
        managers = results[2] as List<AppUser>;
        _supervisors = results[3] as List<AppUser>;
        _encoders = results[4] as List<AppUser>;
        salesmen = results[5] as List<AppUser>;
        branches = results[6] as List<CompanyBranch>;
      }

      _branches = branches;
      _branchesById = {for (final b in branches) b.id: b};
      _allUsers = [
        ...superusers,
        ...admins,
        ...managers,
        ..._supervisors,
        ..._encoders,
        ...salesmen,
      ];
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Error loading users: $e')));
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<String?> _pickCropAndUploadProfilePhoto(AppUser user) async {
    final rootContext = context;
    try {
      final picked = await _imagePicker.pickImage(source: ImageSource.gallery);
      if (picked == null) return null;

      final sourceBytes = await picked.readAsBytes();
      if (!mounted || !rootContext.mounted) return null;

      final displayName = (user.name?.trim().isNotEmpty ?? false)
          ? user.name!.trim()
          : user.email;

      final cropped = await ProfileImageCropDialog.show(
        rootContext,
        imageBytes: sourceBytes,
        userDisplayName: displayName,
      );
      if (cropped == null || !mounted || !rootContext.mounted) return null;

      late final String uploadedUrl;
      await _runWithBlockingLoader(rootContext, () async {
        uploadedUrl = await _storageService.uploadProfilePicBytes(
          cropped.bytes,
          user.uid,
        );
        await _firestoreService.updateUser(user.uid, {
          'profilePic': uploadedUrl,
        });
      });

      if (!mounted) return uploadedUrl;
      await _loadUsers(silent: true);
      if (rootContext.mounted) {
        final kb = (cropped.bytes.length / 1024).toStringAsFixed(0);
        ScaffoldMessenger.of(rootContext).showSnackBar(
          SnackBar(content: Text('Profile photo updated ($kb KB)')),
        );
      }
      return uploadedUrl;
    } catch (e) {
      if (mounted && rootContext.mounted) {
        ScaffoldMessenger.of(rootContext).showSnackBar(
          SnackBar(content: Text('Photo upload error: ${_formatError(e)}')),
        );
      }
      return null;
    }
  }

  Future<bool> _removeProfilePhoto(AppUser user) async {
    final rootContext = context;
    final existingUrl = user.profilePic;
    if (existingUrl == null || existingUrl.isEmpty) return false;
    try {
      await _runWithBlockingLoader(rootContext, () async {
        await _storageService.deleteImage(existingUrl);
        await _firestoreService.updateUser(user.uid, {'profilePic': null});
      });
      if (!mounted) return true;
      await _loadUsers(silent: true);
      if (rootContext.mounted) {
        ScaffoldMessenger.of(rootContext).showSnackBar(
          const SnackBar(content: Text('Profile photo removed')),
        );
      }
      return true;
    } catch (e) {
      if (mounted && rootContext.mounted) {
        ScaffoldMessenger.of(rootContext).showSnackBar(
          SnackBar(content: Text('Remove photo error: ${_formatError(e)}')),
        );
      }
      return false;
    }
  }

  String _roleLabel(UserRole role) {
    switch (role) {
      case UserRole.salesman:
        return 'Salesman';
      case UserRole.supervisor:
        return 'Supervisor';
      case UserRole.manager:
        return 'Manager';
      case UserRole.encoder:
        return 'Encoder';
      case UserRole.admin:
        return 'Admin';
      case UserRole.superuser:
        return 'Superuser';
    }
  }

  String _formatError(Object error) {
    final message = error.toString();
    return message.startsWith('Exception: ')
        ? message.substring('Exception: '.length)
        : message;
  }

  String _formatDateTime(DateTime? value) {
    if (value == null) return 'Not available';
    return DateFormat('MMM d, yyyy h:mm a').format(value.toLocal());
  }

  String _emailCode(String email) {
    final atIndex = email.indexOf('@');
    if (atIndex <= 0) return email.toUpperCase();
    return email.substring(0, atIndex).toUpperCase();
  }

  int _compareByEmailCode(AppUser left, AppUser right) {
    final codeCompare = _emailCode(left.email).compareTo(_emailCode(right.email));
    if (codeCompare != 0) return codeCompare;
    return left.email.toLowerCase().compareTo(right.email.toLowerCase());
  }

  String _getSupervisorName(String? supervisorId) {
    if (supervisorId == null) return 'Not assigned';
    final supervisor = _supervisors.where((u) => u.uid == supervisorId).firstOrNull;
    if (supervisor == null) return 'Not assigned';
    return (supervisor.name?.trim().isNotEmpty == true)
        ? supervisor.name!
        : supervisor.email;
  }

  String _getEncoderName(String? encoderId) {
    if (encoderId == null || encoderId.isEmpty) return 'Not assigned';
    final encoder = _encoders.where((u) => u.uid == encoderId).firstOrNull;
    if (encoder == null) return 'Not assigned';
    return (encoder.name?.trim().isNotEmpty == true)
        ? encoder.name!
        : encoder.email;
  }

  String _activeFilterLabel() {
    final filterId = _selectedSupervisorFilterId;
    if (filterId == null) return '';
    final supervisor = _supervisors.where((u) => u.uid == filterId).firstOrNull;
    return supervisor == null
        ? ''
        : (supervisor.name?.trim().isNotEmpty == true
              ? supervisor.name!
              : supervisor.email);
  }

  Future<T> _runWithBlockingLoader<T>(
    BuildContext rootContext,
    Future<T> Function() action,
  ) async {
    showDialog<void>(
      context: rootContext,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      return await action();
    } finally {
      if (rootContext.mounted) {
        Navigator.of(rootContext, rootNavigator: true).pop();
      }
    }
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 8),
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  Widget _buildUserCard(AppUser user) {
    final hasLogoutRequest =
        user.role == UserRole.salesman && user.logoutRequestPending;
    final isFilterSelected =
        user.role == UserRole.supervisor &&
        _selectedSupervisorFilterId == user.uid;

    final displayName = user.name?.trim() ?? '';
    final showNameLine = displayName.isNotEmpty;
    final title = showNameLine ? displayName : user.email;
    final showEmailLine =
        showNameLine && displayName.toLowerCase() != user.email.trim().toLowerCase();

    final roleBg = switch (user.role) {
      UserRole.superuser => Colors.purple.shade50,
      UserRole.admin => Colors.deepPurple.shade50,
      UserRole.manager => Colors.teal.shade50,
      UserRole.supervisor => Colors.blue.shade50,
      UserRole.encoder => Colors.indigo.shade50,
      UserRole.salesman => Colors.grey.shade100,
    };
    final roleFg = switch (user.role) {
      UserRole.superuser => Colors.purple.shade700,
      UserRole.admin => Colors.deepPurple.shade700,
      UserRole.manager => Colors.teal.shade700,
      UserRole.supervisor => Colors.blue.shade700,
      UserRole.encoder => Colors.indigo.shade700,
      UserRole.salesman => Colors.grey.shade700,
    };
    final branchLabel =
        BranchScopeHelper.branchSummaryForUser(user, _branchesById);
    final actor = context.read<AuthProvider>().currentUser;
    final canModifyCard = user.role != UserRole.superuser &&
        !(actor?.role == UserRole.admin && user.role == UserRole.admin);
    final statusBg = user.active ? Colors.green.shade50 : Colors.orange.shade50;
    final statusFg = user.active ? Colors.green.shade700 : Colors.orange.shade700;

    return Stack(
      children: [
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: isFilterSelected
                  ? Theme.of(context).colorScheme.primary
                  : Colors.grey.shade300,
              width: isFilterSelected ? 1.4 : 1.0,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Tooltip(
                      message: 'Upload / Change Profile Photo',
                      child: UserAvatar(
                        profilePicUrl: user.profilePic,
                        displayName: title,
                        radius: 21,
                        showEditBadge: true,
                        onTap: () => _pickCropAndUploadProfilePhoto(user),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (showEmailLine) ...[
                            const SizedBox(height: 2),
                            Text(
                              user.email,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _UserBadge(
                      label: _roleLabel(user.role),
                      backgroundColor: roleBg,
                      foregroundColor: roleFg,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _UserBadge(
                      label: user.active ? 'Active' : 'Inactive',
                      backgroundColor: statusBg,
                      foregroundColor: statusFg,
                    ),
                    if (user.role == UserRole.salesman)
                      _UserBadge(
                        label: classificationLabel(user.salesmanClassification),
                        backgroundColor: user.isVanExTruck
                            ? Colors.teal.shade50
                            : Colors.amber.shade50,
                        foregroundColor: user.isVanExTruck
                            ? Colors.teal.shade800
                            : Colors.amber.shade900,
                      ),
                    if (user.role == UserRole.salesman)
                      _UserBadge(
                        label: user.hasSalesmanRefCode
                            ? 'Code: ${user.salesmanRefCode}'
                            : 'Code: ${user.emailPrefix} (Auto)',
                        backgroundColor: user.hasSalesmanRefCode
                            ? Colors.indigo.shade50
                            : Colors.grey.shade100,
                        foregroundColor: user.hasSalesmanRefCode
                            ? Colors.indigo.shade800
                            : Colors.grey.shade700,
                      ),
                    _UserBadge(
                      label: branchLabel,
                      backgroundColor: user.hasAssignedBranches ||
                              user.isBranchExempt
                          ? Colors.blueGrey.shade50
                          : Colors.orange.shade50,
                      foregroundColor: user.hasAssignedBranches ||
                              user.isBranchExempt
                          ? Colors.blueGrey.shade800
                          : Colors.orange.shade900,
                    ),
                    if (isFilterSelected)
                      _UserBadge(
                        label: 'Filter Active',
                        backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                        foregroundColor:
                            Theme.of(context).colorScheme.onPrimaryContainer,
                      ),
                  ],
                ),
                if (user.role == UserRole.salesman) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Supervisor: ${_getSupervisorName(user.supervisorId)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Encoder: ${_getEncoderName(user.encoderId)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: Colors.grey.shade700),
                  ),
                ],
                const SizedBox(height: 10),
                if (canModifyCard)
                  Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 2,
                    runSpacing: 2,
                    children: [
                      if (user.role == UserRole.supervisor)
                        IconButton(
                          tooltip: 'Filter Salesmen',
                          icon: Icon(
                            _selectedSupervisorFilterId == user.uid
                                ? Icons.filter_alt
                                : Icons.filter_alt_outlined,
                            size: 20,
                            color: _selectedSupervisorFilterId == user.uid
                                ? Theme.of(context).colorScheme.primary
                                : null,
                          ),
                          onPressed: () {
                            setState(() {
                              _selectedSupervisorFilterId =
                                  _selectedSupervisorFilterId == user.uid
                                  ? null
                                  : user.uid;
                            });
                          },
                        ),
                      if (user.role == UserRole.salesman && user.isVanExTruck)
                        IconButton(
                          tooltip: 'Manage SI Booklets',
                          icon: Icon(
                            Icons.menu_book_outlined,
                            color: Colors.teal.shade700,
                            size: 20,
                          ),
                          onPressed: () {
                            final actor =
                                context.read<AuthProvider>().currentUser;
                            if (actor == null) return;
                            showSiBookletManagerDialog(
                              context,
                              salesman: user,
                              actor: actor,
                            );
                          },
                        ),
                      IconButton(
                        tooltip: 'Upload Profile Photo',
                        icon: const Icon(Icons.add_a_photo_outlined, size: 20),
                        onPressed: () => _pickCropAndUploadProfilePhoto(user),
                      ),
                      IconButton(
                        tooltip: 'Delete',
                        icon: const Icon(
                          Icons.delete_outline,
                          color: Colors.red,
                          size: 20,
                        ),
                        onPressed: () => _showDeleteUserDialog(user),
                      ),
                      IconButton(
                        tooltip: 'Edit',
                        icon: const Icon(Icons.edit_outlined, size: 20),
                        onPressed: () => _showEditUserDialog(user),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        if (hasLogoutRequest)
          Positioned(
            left: 10,
            bottom: 10,
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => _showLogoutRequestDecisionDialog(user),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.red.shade600,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Logout Request',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      _formatDateTime(user.logoutRequestedAt),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _showLogoutRequestDecisionDialog(AppUser user) {
    final rootContext = context;
    final requesterName = user.name?.trim().isNotEmpty == true
        ? user.name!
        : user.email;
    final requestedAtText = _formatDateTime(user.logoutRequestedAt);
    final lastResolvedAtText = _formatDateTime(user.logoutResolvedAt);
    final lastResolvedByText = user.logoutResolvedByName ?? 'Not available';

    showDialog(
      context: rootContext,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Logout Request'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$requesterName requested to log out.'),
            const SizedBox(height: 8),
            Text('Requested at: $requestedAtText'),
            const SizedBox(height: 4),
            Text('Last approver: $lastResolvedByText'),
            const SizedBox(height: 4),
            Text('Last resolved at: $lastResolvedAtText'),
            const SizedBox(height: 12),
            const Text('Approve or reject this request?'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              try {
                final approver = rootContext.read<AuthProvider>().currentUser;
                final approverId = approver?.uid ?? 'unknown';
                final approverName = approver?.name?.trim().isNotEmpty == true
                    ? approver!.name!
                    : (approver?.email ?? 'Unknown');

                await _firestoreService.resolveLogoutApproval(
                  uid: user.uid,
                  approved: false,
                  resolvedBy: approverId,
                  resolvedByName: approverName,
                );

                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (!mounted) return;
                await _loadUsers(silent: true);
                if (!rootContext.mounted) return;
                ScaffoldMessenger.of(rootContext).showSnackBar(
                  const SnackBar(content: Text('Logout request rejected.')),
                );
              } catch (error) {
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (!mounted) return;
                if (!rootContext.mounted) return;
                ScaffoldMessenger.of(rootContext).showSnackBar(
                  SnackBar(content: Text('Failed to reject request: $error')),
                );
              }
            },
            child: const Text('Reject'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                final approver = rootContext.read<AuthProvider>().currentUser;
                final approverId = approver?.uid ?? 'unknown';
                final approverName = approver?.name?.trim().isNotEmpty == true
                    ? approver!.name!
                    : (approver?.email ?? 'Unknown');

                await _firestoreService.resolveLogoutApproval(
                  uid: user.uid,
                  approved: true,
                  resolvedBy: approverId,
                  resolvedByName: approverName,
                );

                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (!mounted) return;
                await _loadUsers(silent: true);
                if (!rootContext.mounted) return;
                ScaffoldMessenger.of(rootContext).showSnackBar(
                  const SnackBar(content: Text('Logout request approved.')),
                );
              } catch (error) {
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (!mounted) return;
                if (!rootContext.mounted) return;
                ScaffoldMessenger.of(rootContext).showSnackBar(
                  SnackBar(content: Text('Failed to approve request: $error')),
                );
              }
            },
            child: const Text('Approve'),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddUserDialog() async {
    final rootContext = context;
    final actor = rootContext.read<AuthProvider>().currentUser;
    if (actor == null) return;

    final submission = await showUserFormDialog(
      context: rootContext,
      actor: actor,
      allBranches: _branches,
      allUsers: _allUsers,
      supervisors: _supervisors,
      encoders: _encoders,
    );
    if (submission == null || !mounted || !rootContext.mounted) return;

    try {
      if (actor.role == UserRole.admin) {
        final companyId = actor.companyId?.trim() ?? '';
        await _runWithBlockingLoader(rootContext, () async {
          await _firestoreService.createApprovalRequest(
            companyId: companyId,
            type: ApprovalRequestType.createUser,
            requester: actor,
            payload: {
              'name': submission.name,
              'email': submission.email,
              'role': roleToString(submission.role),
              'active': submission.active,
              'supervisorId': submission.supervisorId,
              'encoderId': submission.encoderId,
              'salesmanClassification':
                  classificationToString(submission.salesmanClassification),
              'branchId': submission.branchId,
              'branchIds': submission.branchIds,
              'salesmanRefCode': submission.salesmanRefCode,
            },
          );
        });
        if (!rootContext.mounted) return;
        ScaffoldMessenger.of(rootContext).showSnackBar(
          const SnackBar(
            content: Text(
              'Create User request submitted for Superuser approval.',
            ),
          ),
        );
        return;
      }

      await _runWithBlockingLoader(rootContext, () async {
        await _userProvisioningService.createManagedUser(
          email: submission.email,
          password: submission.password ?? '',
          name: submission.name.isEmpty ? null : submission.name,
          active: submission.active,
          role: submission.role,
          supervisorId: submission.supervisorId,
          encoderId: submission.encoderId,
          salesmanClassification: submission.salesmanClassification,
          companyId: actor.companyId,
          branchId: submission.branchId,
          branchIds: submission.branchIds,
          salesmanRefCode: submission.salesmanRefCode,
        );
      });

      if (!mounted) return;
      await _loadUsers(silent: true);
      if (!rootContext.mounted) return;
      ScaffoldMessenger.of(rootContext).showSnackBar(
        const SnackBar(content: Text('User created successfully')),
      );
    } catch (e) {
      if (!mounted || !rootContext.mounted) return;
      ScaffoldMessenger.of(rootContext).showSnackBar(
        SnackBar(content: Text('Error: ${_formatError(e)}')),
      );
    }
  }

  Future<void> _showEditUserDialog(AppUser user) async {
    final rootContext = context;
    final actor = rootContext.read<AuthProvider>().currentUser;
    if (actor == null) return;

    final submission = await showUserFormDialog(
      context: rootContext,
      actor: actor,
      allBranches: _branches,
      allUsers: _allUsers,
      supervisors: _supervisors,
      encoders: _encoders,
      editingUser: user,
    );
    if (submission == null || !mounted || !rootContext.mounted) return;

    try {
      await _runWithBlockingLoader(rootContext, () async {
        await _userProvisioningService.updateManagedUser(
          uid: user.uid,
          currentEmail: user.email,
          newEmail: submission.email,
          newPassword: submission.password,
          name: submission.name,
          active: submission.active,
          role: submission.role,
          supervisorId: submission.supervisorId,
          encoderId: submission.encoderId,
          salesmanClassification: submission.salesmanClassification,
          branchId: submission.branchId,
          branchIds: submission.branchIds,
          salesmanRefCode: submission.salesmanRefCode,
          updateBranchFields: true,
          updateSalesmanRefCode: true,
        );
      });

      if (!mounted) return;
      await _loadUsers(silent: true);
      if (!rootContext.mounted) return;
      ScaffoldMessenger.of(rootContext).showSnackBar(
        const SnackBar(content: Text('User updated')),
      );
    } catch (e) {
      if (!mounted || !rootContext.mounted) return;
      ScaffoldMessenger.of(rootContext).showSnackBar(
        SnackBar(content: Text('Error: ${_formatError(e)}')),
      );
    }
  }

  Future<void> _openBranchManagement() async {
    final actor = context.read<AuthProvider>().currentUser;
    if (actor == null) return;
    final changed = await showBranchManagementDialog(
      context: context,
      actor: actor,
      initialBranches: _branches,
      allUsers: _allUsers,
    );
    if (changed && mounted) {
      await _loadUsers(silent: true);
    }
  }

  Future<void> _openSalesmanRefCodeManagement() async {
    final actor = context.read<AuthProvider>().currentUser;
    if (actor == null) return;
    final salesmen =
        _allUsers.where((u) => u.role == UserRole.salesman).toList();
    final saved = await showSalesmanRefCodeDialog(
      context: context,
      actor: actor,
      salesmen: salesmen,
      allBranches: _branches,
    );
    if (saved && mounted) {
      await _loadUsers(silent: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Salesmen reference codes saved.')),
        );
      }
    }
  }

  void _showDeleteUserDialog(AppUser user) {
    final rootContext = context;
    final actor = rootContext.read<AuthProvider>().currentUser;
    if (actor == null) return;
    final isAdmin = actor.role == UserRole.admin;

    showDialog(
      context: rootContext,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(isAdmin ? 'Request User Deletion' : 'Delete User'),
          content: Text(
            isAdmin
                ? 'Submit a deletion request for ${user.name ?? user.email}?\n\nSuperuser approval is required before this user and any associated salesman routes are permanently deleted.'
                : 'Delete ${user.name ?? user.email}?\n\nThis will remove the user document. Salesman routes are also deleted.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                try {
                  if (isAdmin) {
                    await _firestoreService.createApprovalRequest(
                      companyId: actor.companyId?.trim() ?? '',
                      type: ApprovalRequestType.deleteUser,
                      requester: actor,
                      payload: {
                        'targetUid': user.uid,
                        'targetName': user.name,
                        'targetEmail': user.email,
                        'targetRole': roleToString(user.role),
                        'branchId': user.branchId,
                        'branchIds': user.branchIds,
                      },
                    );
                    if (!mounted) return;
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (!rootContext.mounted) return;
                    ScaffoldMessenger.of(rootContext).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Delete User request submitted for Superuser approval.',
                        ),
                      ),
                    );
                    return;
                  }

                  await _firestoreService.deleteUserData(
                    uid: user.uid,
                    role: user.role,
                  );

                  if (!mounted) return;
                  if (!dialogContext.mounted) return;
                  Navigator.pop(dialogContext);
                  await _loadUsers(silent: true);
                  if (!rootContext.mounted) return;
                  ScaffoldMessenger.of(rootContext).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'User deleted from app database. Auth account may still exist.',
                      ),
                    ),
                  );
                } catch (e) {
                  if (!mounted) return;
                  if (!rootContext.mounted) return;
                  ScaffoldMessenger.of(
                    rootContext,
                  ).showSnackBar(SnackBar(content: Text('Delete error: $e')));
                }
              },
              child: Text(isAdmin ? 'Request Approval' : 'Delete'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openFabActionMenu() async {
    double rightOffset = 16;
    double bottomOffset = 16;
    final box = _fabKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final topLeft = box.localToGlobal(Offset.zero);
      final screenSize = MediaQuery.sizeOf(context);
      rightOffset =
          (screenSize.width - (topLeft.dx + box.size.width)).clamp(12.0, 200.0);
      bottomOffset = (screenSize.height - (topLeft.dy + box.size.height))
          .clamp(12.0, 200.0);
    }

    final selectedAction = await showGeneralDialog<String>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      barrierLabel: 'Close User Actions',
      barrierColor: Colors.black.withValues(alpha: 0.50),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        return Material(
          type: MaterialType.transparency,
          child: Stack(
            children: [
              Positioned(
                right: rightOffset,
                bottom: bottomOffset,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    _buildFabMenuOption(
                      icon: Icons.qr_code_2_outlined,
                      label: 'Salesmen Reference Code Management',
                      color: Colors.teal.shade700,
                      onTap: () => Navigator.of(dialogContext).pop('ref_codes'),
                    ),
                    const SizedBox(height: 10),
                    _buildFabMenuOption(
                      icon: Icons.account_tree_outlined,
                      label: 'Branch Management',
                      color: Colors.deepPurple.shade700,
                      onTap: () => Navigator.of(dialogContext).pop('branches'),
                    ),
                    const SizedBox(height: 10),
                    _buildFabMenuOption(
                      icon: Icons.person_add_alt_1_outlined,
                      label: 'Add User',
                      color: Colors.indigo.shade700,
                      onTap: () => Navigator.of(dialogContext).pop('add_user'),
                    ),
                    const SizedBox(height: 12),
                    FloatingActionButton(
                      heroTag: null,
                      tooltip: 'Close Menu',
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            alignment: Alignment.bottomRight,
            child: child,
          ),
        );
      },
    );

    if (!mounted || selectedAction == null) return;
    switch (selectedAction) {
      case 'add_user':
        await _showAddUserDialog();
        break;
      case 'branches':
        await _openBranchManagement();
        break;
      case 'ref_codes':
        await _openSalesmanRefCodeManagement();
        break;
    }
  }

  Widget _buildFabMenuOption({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: color.withValues(alpha: 0.3)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.22),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: color.withValues(alpha: 0.12),
                child: Icon(icon, size: 16, color: color),
              ),
              const SizedBox(width: 10),
              Text(
                label,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  int _cardsPerRow(double maxWidth) {
    final isMobileLayout = maxWidth < 700;
    if (isMobileLayout) {
      return 1;
    }

    const minCardWidth = 300.0;
    final columns = ((maxWidth + 12) / (minCardWidth + 12)).floor();
    return columns.clamp(1, 4);
  }

  @override
  Widget build(BuildContext context) {
    final compactAppBarAction = MediaQuery.sizeOf(context).width < 620;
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
        title: const Text('Manage Users'),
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
                compact: compactAppBarAction,
                onChanged: (val) => setState(() => _selectedBranchFilter = val),
              ),
            ),
          if (_selectedSupervisorFilterId != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: compactAppBarAction
                  ? IconButton(
                      tooltip: 'Remove Filter',
                      onPressed: () {
                        setState(() => _selectedSupervisorFilterId = null);
                      },
                      icon: const Icon(Icons.filter_alt_off),
                    )
                  : TextButton.icon(
                      onPressed: () {
                        setState(() => _selectedSupervisorFilterId = null);
                      },
                      icon: const Icon(Icons.filter_alt_off),
                      label: const Text('Remove Filter'),
                    ),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        key: _fabKey,
        tooltip: 'User Actions',
        onPressed: _openFabActionMenu,
        child: const Icon(Icons.add),
      ),
      body: DeviceActivationBannerWrapper(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : Builder(
                    builder: (context) {
                      final scopedUsers = currentUser == null
                          ? _allUsers
                          : BranchScopeHelper.filterUsersForViewer(
                              _allUsers,
                              viewer: currentUser,
                              selectedBranchFilter: _selectedBranchFilter,
                              forUserManagement: true,
                            );

                      final adminsOnly = scopedUsers
                          .where((u) => u.role == UserRole.admin)
                          .toList()
                        ..sort(_compareByEmailCode);
                      final managersOnly = scopedUsers
                          .where((u) => u.role == UserRole.manager)
                          .toList()
                        ..sort(_compareByEmailCode);
                      final supervisorsOnly = scopedUsers
                          .where((u) => u.role == UserRole.supervisor)
                          .toList()
                        ..sort(_compareByEmailCode);
                      final encodersOnly = scopedUsers
                          .where((u) => u.role == UserRole.encoder)
                          .toList()
                        ..sort(_compareByEmailCode);
                      final salesmenOnly = scopedUsers
                          .where((u) => u.role == UserRole.salesman)
                          .toList()
                        ..sort(_compareByEmailCode);

                      final visibleSalesmen =
                          _selectedSupervisorFilterId == null
                              ? salesmenOnly
                              : salesmenOnly
                                  .where(
                                    (u) =>
                                        u.supervisorId ==
                                        _selectedSupervisorFilterId,
                                  )
                                  .toList();
                      final filterLabel = _activeFilterLabel();

                      return LayoutBuilder(
                        builder: (context, constraints) {
                          final columns = _cardsPerRow(constraints.maxWidth);
                          const spacing = 12.0;
                          const horizontalPadding = 32.0;
                          final availableWidth = constraints.maxWidth -
                              horizontalPadding -
                              ((columns - 1) * spacing);
                          final cardWidth = (availableWidth / columns)
                              .floorToDouble()
                              .clamp(0.0, constraints.maxWidth);

                          Widget buildSectionGrid(List<AppUser> users) {
                            if (users.isEmpty) return const SizedBox.shrink();
                            return Wrap(
                              spacing: spacing,
                              runSpacing: spacing,
                              children: users
                                  .map(
                                    (u) => SizedBox(
                                      width: cardWidth,
                                      child: _buildUserCard(u),
                                    ),
                                  )
                                  .toList(),
                            );
                          }

                          return ListView(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                            children: [
                              if (currentUser != null &&
                                  currentUser.role == UserRole.admin &&
                                  !currentUser.hasAssignedBranches)
                                Container(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: Colors.amber.shade50,
                                    borderRadius: BorderRadius.circular(12),
                                    border:
                                        Border.all(color: Colors.amber.shade300),
                                  ),
                                  child: Text(
                                    'No branches are assigned to your Admin account yet. Ask a Superuser to assign your branch(es) in Branch Management.',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: Colors.amber.shade900,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              if (currentUser != null)
                                StreamBuilder<List<ApprovalRequest>>(
                                  stream: _firestoreService.watchApprovalRequests(
                                    companyId: currentUser.companyId,
                                    requesterUid:
                                        currentUser.role == UserRole.superuser
                                            ? null
                                            : currentUser.uid,
                                  ),
                                  builder: (context, snap) {
                                    final pendingUserReqs = (snap.data ?? const [])
                                        .where(
                                          (r) =>
                                              r.isPending &&
                                              (r.type ==
                                                      ApprovalRequestType
                                                          .createUser ||
                                                  r.type ==
                                                      ApprovalRequestType
                                                          .deleteUser),
                                        )
                                        .toList();
                                    if (pendingUserReqs.isEmpty) {
                                      return const SizedBox.shrink();
                                    }
                                    return Container(
                                      margin: const EdgeInsets.only(bottom: 12),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.deepPurple.shade50,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: Colors.deepPurple.shade200,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.approval_outlined,
                                            color: Colors.deepPurple.shade700,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Text(
                                              currentUser.role ==
                                                      UserRole.superuser
                                                  ? '${pendingUserReqs.length} pending Admin user request(s) awaiting your approval.'
                                                  : 'You have ${pendingUserReqs.length} pending user request(s) awaiting Superuser approval.',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color:
                                                    Colors.deepPurple.shade900,
                                              ),
                                            ),
                                          ),
                                          TextButton(
                                            onPressed: () =>
                                                showApprovalRequestsDialog(
                                              context,
                                              onResolved: () =>
                                                  _loadUsers(silent: true),
                                            ),
                                            child: const Text('Review'),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              if (currentUser?.role == UserRole.superuser &&
                                  adminsOnly.isNotEmpty) ...[
                                _buildSectionHeader('Admins'),
                                buildSectionGrid(adminsOnly),
                              ],
                              _buildSectionHeader('Managers'),
                              buildSectionGrid(managersOnly),
                              _buildSectionHeader('Supervisors'),
                              buildSectionGrid(supervisorsOnly),
                              _buildSectionHeader('Encoders'),
                              buildSectionGrid(encodersOnly),
                              if (encodersOnly.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Text(
                                    'No encoders found.',
                                    style:
                                        TextStyle(color: Colors.grey.shade700),
                                  ),
                                ),
                              _buildSectionHeader(
                                _selectedSupervisorFilterId == null
                                    ? 'Salesmen'
                                    : 'Salesmen ($filterLabel)',
                              ),
                              if (_selectedSupervisorFilterId != null)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Text(
                                    'Filtered by supervisor: $filterLabel',
                                    style:
                                        TextStyle(color: Colors.grey.shade700),
                                  ),
                                ),
                              buildSectionGrid(visibleSalesmen),
                              if (visibleSalesmen.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Text(
                                    _selectedSupervisorFilterId == null
                                        ? 'No salesmen found.'
                                        : 'No salesmen assigned to this supervisor.',
                                    style:
                                        TextStyle(color: Colors.grey.shade700),
                                  ),
                                ),
                            ],
                          );
                        },
                      );
                    },
                  ),
      ),
    );
  }
}

class _UserBadge extends StatelessWidget {
  final String label;
  final Color backgroundColor;
  final Color foregroundColor;

  const _UserBadge({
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
        style: TextStyle(
          color: foregroundColor,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
