import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:compact_sales_monitoring/models/approval_request_model.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/providers/auth_provider.dart';
import 'package:compact_sales_monitoring/services/archive_service.dart';
import 'package:compact_sales_monitoring/services/firestore_service.dart';
import 'package:compact_sales_monitoring/services/user_provisioning_service.dart';

/// Central Approval Requests modal for Superuser (Approve & Execute / Reject)
/// and Admin (My Requests status & cancellation).
Future<void> showApprovalRequestsDialog(
  BuildContext context, {
  VoidCallback? onResolved,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ApprovalRequestsDialog(onResolved: onResolved),
  );
}

class _ApprovalRequestsDialog extends StatefulWidget {
  final VoidCallback? onResolved;

  const _ApprovalRequestsDialog({this.onResolved});

  @override
  State<_ApprovalRequestsDialog> createState() =>
      _ApprovalRequestsDialogState();
}

class _ApprovalRequestsDialogState extends State<_ApprovalRequestsDialog>
    with SingleTickerProviderStateMixin {
  static final DateFormat _dtFmt = DateFormat('MMM d, yyyy • h:mm a');

  final FirestoreService _firestoreService = FirestoreService();
  final UserProvisioningService _provisioningService =
      UserProvisioningService();
  final ArchiveService _archiveService = ArchiveService();

  late final TabController _tabController;
  Map<String, CompanyBranch> _branchesById = const {};
  String? _processingRequestId;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _loadBranches();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadBranches() async {
    final companyId = context.read<AuthProvider>().currentUser?.companyId;
    try {
      final list = await _firestoreService.getBranchesByCompany(companyId);
      if (!mounted) return;
      setState(() {
        _branchesById = {for (final b in list) b.id: b};
      });
    } catch (_) {
      // Non-blocking fallback.
    }
  }

  String _branchNamesFromPayload(Map<String, dynamic> payload) {
    final ids = <String>[];
    final single = (payload['branchId'] as String?)?.trim();
    if (single != null && single.isNotEmpty) ids.add(single);
    if (payload['branchIds'] is Iterable) {
      for (final item in (payload['branchIds'] as Iterable)) {
        final v = item?.toString().trim() ?? '';
        if (v.isNotEmpty && !ids.contains(v)) ids.add(v);
      }
    }
    if (ids.isEmpty) return 'Unassigned';
    return ids.map((id) => _branchesById[id]?.name ?? id).join(', ');
  }

  Future<void> _handleApprove(ApprovalRequest req, AppUser resolver) async {
    if (_processingRequestId != null) return;

    if (req.type == ApprovalRequestType.createUser) {
      final password = await _promptInitialPassword(req);
      if (password == null || !mounted) return;
      await _executeApproval(req, resolver, initialPassword: password);
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Approve & Execute: ${approvalRequestTypeLabel(req.type)}'),
        content: Text(_buildApprovalConfirmMessage(req)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: req.type == ApprovalRequestType.deleteSavedImages ||
                      req.type == ApprovalRequestType.deleteUser
                  ? Colors.red.shade700
                  : null,
              foregroundColor: req.type == ApprovalRequestType.deleteSavedImages ||
                      req.type == ApprovalRequestType.deleteUser
                  ? Colors.white
                  : null,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Approve & Execute'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await _executeApproval(req, resolver);
  }

  String _buildApprovalConfirmMessage(ApprovalRequest req) {
    final p = req.payload;
    switch (req.type) {
      case ApprovalRequestType.createUser:
        return 'Create user account for ${p['name'] ?? p['email']}?';
      case ApprovalRequestType.deleteUser:
        final label = (p['targetName']?.toString().trim().isNotEmpty == true)
            ? '${p['targetName']} (${p['targetEmail'] ?? ''})'
            : (p['targetEmail']?.toString() ?? p['targetUid']?.toString() ?? 'User');
        return 'Permanently delete user $label from the app database? Salesman routes will also be removed.';
      case ApprovalRequestType.deleteSavedImages:
        final start = p['startDate'] ?? '-';
        final end = p['endDate'] ?? start;
        final range = start == end ? '$start' : '$start to $end';
        final imgCount = p['imageCount'] ?? 0;
        final branches = _branchNamesFromPayload(p);
        return 'Permanently delete approximately $imgCount saved call image(s) for $range (Branch scope: $branches)? GPS routes and transactions will be preserved.';
    }
  }

  Future<String?> _promptInitialPassword(ApprovalRequest req) async {
    final passwordController = TextEditingController();
    final confirmController = TextEditingController();
    var obscure = true;
    String? errorText;

    try {
      return await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            final p = req.payload;
            return AlertDialog(
              title: const Text('Approve & Set Initial Password'),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Creating account for ${p['name'] ?? p['email']} (${p['email']}) as ${(p['role'] ?? 'salesman').toString().toUpperCase()}.',
                      style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: passwordController,
                      obscureText: obscure,
                      decoration: InputDecoration(
                        labelText: 'Initial Password',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () =>
                              setDialogState(() => obscure = !obscure),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: confirmController,
                      obscureText: obscure,
                      decoration: const InputDecoration(
                        labelText: 'Confirm Password',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (errorText != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        errorText!,
                        style: const TextStyle(color: Colors.red, fontSize: 12.5),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () {
                    final pw = passwordController.text.trim();
                    final confirm = confirmController.text.trim();
                    if (pw.length < 6) {
                      setDialogState(
                        () => errorText = 'Password must be at least 6 characters.',
                      );
                      return;
                    }
                    if (pw != confirm) {
                      setDialogState(
                        () => errorText = 'Passwords do not match.',
                      );
                      return;
                    }
                    Navigator.pop(ctx, pw);
                  },
                  child: const Text('Approve & Create User'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      passwordController.dispose();
      confirmController.dispose();
    }
  }

  Future<void> _executeApproval(
    ApprovalRequest req,
    AppUser resolver, {
    String? initialPassword,
  }) async {
    setState(() => _processingRequestId = req.id);
    try {
      String summary;
      final p = req.payload;

      switch (req.type) {
        case ApprovalRequestType.createUser:
          final role = roleFromString(p['role']?.toString() ?? 'salesman');
          final email = (p['email'] ?? '').toString().trim().toLowerCase();
          final name = (p['name'] as String?)?.trim();
          final active = p['active'] as bool? ?? true;
          final supervisorId = (p['supervisorId'] as String?)?.trim();
          final encoderId = (p['encoderId'] as String?)?.trim();
          final classification = classificationFromString(
            p['salesmanClassification']?.toString(),
          );
          final branchId = (p['branchId'] as String?)?.trim();
          final branchIds = (p['branchIds'] is Iterable)
              ? (p['branchIds'] as Iterable)
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList()
              : <String>[];
          final refCode = (p['salesmanRefCode'] as String?)?.trim();

          await _provisioningService.createManagedUser(
            email: email,
            password: initialPassword!,
            role: role,
            supervisorId: supervisorId,
            encoderId: encoderId,
            salesmanClassification: classification,
            name: name,
            active: active,
            companyId: req.companyId.isNotEmpty
                ? req.companyId
                : resolver.companyId,
            branchId: branchId,
            branchIds: branchIds,
            salesmanRefCode: refCode,
          );
          summary = 'Created user ${name?.isNotEmpty == true ? name : email} (${roleToString(role)}).';
          break;

        case ApprovalRequestType.deleteUser:
          final targetUid = (p['targetUid'] ?? '').toString().trim();
          final targetRole =
              roleFromString(p['targetRole']?.toString() ?? 'salesman');
          if (targetUid.isEmpty) {
            throw StateError('Missing target user UID in request.');
          }
          await _firestoreService.deleteUserData(
            uid: targetUid,
            role: targetRole,
          );
          summary =
              'Deleted user ${p['targetName'] ?? p['targetEmail'] ?? targetUid}.';
          break;

        case ApprovalRequestType.deleteSavedImages:
          final startStr = (p['startDate'] ?? '').toString().trim();
          final endStr = (p['endDate'] ?? startStr).toString().trim();
          final startDate = DateTime.parse(startStr);
          final endDate = DateTime.parse(endStr);

          Set<String>? allowedSalesmanIds;
          final scopedBranchIds = (p['branchIds'] is Iterable)
              ? (p['branchIds'] as Iterable)
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toSet()
              : <String>{};

          if (scopedBranchIds.isNotEmpty) {
            final companyId = req.companyId.isNotEmpty
                ? req.companyId
                : resolver.companyId;
            final salesmen = (companyId != null && companyId.isNotEmpty)
                ? await _firestoreService.getUsersByRoleAndCompany(
                    UserRole.salesman,
                    companyId,
                  )
                : await _firestoreService.getUsersByRole(UserRole.salesman);
            allowedSalesmanIds = salesmen
                .where(
                  (s) => s.effectiveBranchIds.any(scopedBranchIds.contains),
                )
                .map((s) => s.uid)
                .toSet();
          }

          final result = await _archiveService.deleteSavedImages(
            startDate: startDate,
            endDate: endDate,
            companyId: req.companyId.isNotEmpty
                ? req.companyId
                : resolver.companyId,
            allowedSalesmanIds: allowedSalesmanIds,
          );
          summary =
              'Deleted ${result.deletedImageCount} image(s) across ${result.affectedRouteCount} route(s) for $startStr${startStr == endStr ? '' : ' to $endStr'}.';
          break;
      }

      await _firestoreService.resolveApprovalRequest(
        requestId: req.id,
        status: ApprovalRequestStatus.approved,
        resolver: resolver,
        executionSummary: summary,
      );

      widget.onResolved?.call();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Approved: $summary')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red.shade700,
          content: Text('Approval failed: $e'),
        ),
      );
    } finally {
      if (mounted) setState(() => _processingRequestId = null);
    }
  }

  Future<void> _handleReject(ApprovalRequest req, AppUser resolver) async {
    if (_processingRequestId != null) return;
    final reasonController = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Reject Request'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Reject ${approvalRequestTypeLabel(req.type)} request from ${req.requesterDisplay}?',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Reason (optional)',
                    hintText: 'Add a short note for the Admin',
                    border: OutlineInputBorder(),
                  ),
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
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Reject'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      setState(() => _processingRequestId = req.id);
      await _firestoreService.resolveApprovalRequest(
        requestId: req.id,
        status: ApprovalRequestStatus.rejected,
        resolver: resolver,
        rejectionReason: reasonController.text.trim(),
      );
      widget.onResolved?.call();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Request rejected.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Reject failed: $e')),
      );
    } finally {
      reasonController.dispose();
      if (mounted) setState(() => _processingRequestId = null);
    }
  }

  Future<void> _handleCancel(ApprovalRequest req) async {
    if (_processingRequestId != null) return;
    setState(() => _processingRequestId = req.id);
    try {
      await _firestoreService.cancelApprovalRequest(req.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Request cancelled.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cancel failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _processingRequestId = null);
    }
  }

  Widget _buildRequestCard(
    ApprovalRequest req,
    AppUser currentUser,
    bool isSuperuser,
  ) {
    final isBusy = _processingRequestId == req.id;
    final p = req.payload;

    IconData icon;
    Color accent;
    String title;
    final details = <String>[];

    switch (req.type) {
      case ApprovalRequestType.createUser:
        icon = Icons.person_add_alt_1_outlined;
        accent = Colors.indigo;
        title = 'Create User: ${p['name'] ?? p['email'] ?? 'New User'}';
        details.add('Email: ${p['email'] ?? '-'}');
        details.add('Role: ${(p['role'] ?? 'salesman').toString().toUpperCase()}');
        details.add('Branch: ${_branchNamesFromPayload(p)}');
        if (p['salesmanRefCode'] != null &&
            p['salesmanRefCode'].toString().trim().isNotEmpty) {
          details.add('Salesman Code: ${p['salesmanRefCode']}');
        }
        break;

      case ApprovalRequestType.deleteUser:
        icon = Icons.person_remove_outlined;
        accent = Colors.red.shade700;
        title =
            'Delete User: ${p['targetName'] ?? p['targetEmail'] ?? p['targetUid']}';
        details.add('Email: ${p['targetEmail'] ?? '-'}');
        details.add(
          'Role: ${(p['targetRole'] ?? '-').toString().toUpperCase()}',
        );
        details.add('Branch: ${_branchNamesFromPayload(p)}');
        break;

      case ApprovalRequestType.deleteSavedImages:
        icon = Icons.delete_sweep_outlined;
        accent = Colors.deepOrange.shade700;
        final start = p['startDate'] ?? '-';
        final end = p['endDate'] ?? start;
        final range = start == end ? '$start' : '$start to $end';
        title = 'Delete Saved Images ($range)';
        details.add('Matching Routes: ${p['routeCount'] ?? 0}');
        details.add('Saved Call Images: ${p['imageCount'] ?? 0}');
        details.add('Branch Scope: ${_branchNamesFromPayload(p)}');
        break;
    }

    Color statusBg;
    Color statusFg;
    String statusText;
    switch (req.status) {
      case ApprovalRequestStatus.pending:
        statusBg = Colors.amber.shade100;
        statusFg = Colors.amber.shade900;
        statusText = 'Pending';
        break;
      case ApprovalRequestStatus.approved:
        statusBg = Colors.green.shade100;
        statusFg = Colors.green.shade900;
        statusText = 'Approved';
        break;
      case ApprovalRequestStatus.rejected:
        statusBg = Colors.red.shade100;
        statusFg = Colors.red.shade900;
        statusText = 'Rejected';
        break;
      case ApprovalRequestStatus.cancelled:
        statusBg = Colors.grey.shade200;
        statusFg = Colors.grey.shade800;
        statusText = 'Cancelled';
        break;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: req.isPending ? accent.withValues(alpha: 0.35) : Colors.grey.shade200,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: accent.withValues(alpha: 0.12),
                child: Icon(icon, size: 18, color: accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Requested by ${req.requesterDisplay}${req.requestedAt != null ? ' • ${_dtFmt.format(req.requestedAt!.toLocal())}' : ''}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: statusBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: statusFg,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: details
                .map(
                  (d) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      d,
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade800,
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
          if (req.executionSummary != null &&
              req.executionSummary!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Result: ${req.executionSummary}',
              style: TextStyle(
                fontSize: 12,
                color: Colors.green.shade800,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (req.rejectionReason != null &&
              req.rejectionReason!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Reason: ${req.rejectionReason}',
              style: TextStyle(
                fontSize: 12,
                color: Colors.red.shade800,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (req.resolvedByName != null && req.resolvedAt != null) ...[
            const SizedBox(height: 4),
            Text(
              'Resolved by ${req.resolvedByName} • ${_dtFmt.format(req.resolvedAt!.toLocal())}',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
            ),
          ],
          if (req.isPending) ...[
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (isSuperuser) ...[
                  OutlinedButton(
                    onPressed: isBusy ? null : () => _handleReject(req, currentUser),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red.shade700,
                    ),
                    child: const Text('Reject'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed:
                        isBusy ? null : () => _handleApprove(req, currentUser),
                    icon: isBusy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_circle_outline, size: 17),
                    label: Text(isBusy ? 'Executing...' : 'Approve & Execute'),
                  ),
                ] else if (req.requestedByUid == currentUser.uid) ...[
                  OutlinedButton.icon(
                    onPressed: isBusy ? null : () => _handleCancel(req),
                    icon: const Icon(Icons.close, size: 16),
                    label: const Text('Cancel Request'),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = context.watch<AuthProvider>().currentUser;
    if (currentUser == null) return const SizedBox.shrink();

    final isSuperuser = currentUser.role == UserRole.superuser;
    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = (screenSize.width - 32).clamp(320.0, 760.0);
    final dialogHeight = (screenSize.height - 64).clamp(420.0, 680.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: Colors.deepPurple.shade50,
                    child: Icon(
                      Icons.approval_outlined,
                      color: Colors.deepPurple.shade700,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isSuperuser
                              ? 'Superuser Approval Requests'
                              : 'My Approval Requests',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          isSuperuser
                              ? 'Review and execute Admin requests for users and saved images.'
                              : 'Track your submitted requests awaiting Superuser approval.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.grey.shade600,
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
            TabBar(
              controller: _tabController,
              tabs: const [
                Tab(text: 'Pending'),
                Tab(text: 'History'),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: StreamBuilder<List<ApprovalRequest>>(
                stream: _firestoreService.watchApprovalRequests(
                  companyId: currentUser.companyId,
                  requesterUid: isSuperuser ? null : currentUser.uid,
                ),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting &&
                      !snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          'Failed to load approval requests: ${snapshot.error}',
                          style: const TextStyle(color: Colors.red),
                        ),
                      ),
                    );
                  }

                  final all = snapshot.data ?? const [];
                  final pending = all.where((r) => r.isPending).toList();
                  final history = all.where((r) => !r.isPending).toList();

                  Widget buildList(
                    List<ApprovalRequest> items,
                    String emptyMsg,
                  ) {
                    if (items.isEmpty) {
                      return Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.inbox_outlined,
                              size: 42,
                              color: Colors.grey.shade400,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              emptyMsg,
                              style: TextStyle(color: Colors.grey.shade600),
                            ),
                          ],
                        ),
                      );
                    }
                    return ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: items.length,
                      itemBuilder: (_, idx) => _buildRequestCard(
                        items[idx],
                        currentUser,
                        isSuperuser,
                      ),
                    );
                  }

                  return TabBarView(
                    controller: _tabController,
                    children: [
                      buildList(
                        pending,
                        'No pending approval requests right now.',
                      ),
                      buildList(
                        history,
                        'No resolved requests yet.',
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

