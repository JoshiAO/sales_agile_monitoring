import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';

/// Special filter token used by Branch filter selectors.
class BranchFilterValue {
  static const String all = '__ALL__';
  static const String unassigned = '__UNASSIGNED__';
}

/// Centralizes the hierarchical Branch Users Visibility Matrix across all
/// dashboards, User Management, Team/Calls Preview, and Database Management.
///
/// Visibility rules:
/// - **Superuser** (Exempted): sees all branches, all roles, and unassigned users.
/// - **Admin** (Multi-Branch, set by Superuser): sees/manages non-Superuser users
///   whose assigned branch(es) overlap with the Admin's assigned branch(es).
/// - **Manager** (Multi-Branch):
///   - 1 branch -> sees only Supervisors & Salesmen in that branch.
///   - 2+ branches -> sees all Supervisors & Salesmen in any of those branches.
///   - Migration fallback: if the Manager has no branches assigned yet, preserves
///     company-wide visibility until branches are assigned.
/// - **Supervisor** (Multi-Branch):
///   - 1 branch -> sees only directly assigned Salesmen in that branch.
///   - 2+ branches -> sees all directly assigned Salesmen in any of those branches.
///   - Migration fallback: if the Supervisor has no branches assigned yet, shows
///     their directly assigned Salesmen until branches are assigned.
/// - **Encoder** (Single-Branch):
///   - Sees only directly assigned Salesmen in the same branch (with migration
///     fallback if Encoder has no branch assigned yet).
class BranchScopeHelper {
  const BranchScopeHelper._();

  /// Returns true if [a] and [b] share at least one assigned branch ID.
  static bool sharesBranch(AppUser a, AppUser b) {
    final aBranches = a.effectiveBranchIds;
    final bBranches = b.effectiveBranchIds;
    if (aBranches.isEmpty || bBranches.isEmpty) return false;
    for (final id in aBranches) {
      if (bBranches.contains(id)) return true;
    }
    return false;
  }

  /// Returns true if [target] matches an explicit [branchFilter] selection.
  /// Passing `null` or [BranchFilterValue.all] matches all users.
  static bool matchesBranchFilter(AppUser target, String? branchFilter) {
    if (branchFilter == null ||
        branchFilter.isEmpty ||
        branchFilter == BranchFilterValue.all) {
      return true;
    }
    if (branchFilter == BranchFilterValue.unassigned) {
      return !target.isBranchExempt && !target.hasAssignedBranches;
    }
    return target.effectiveBranchIds.contains(branchFilter);
  }

  /// Evaluates whether [target] is visible to [viewer] under the Branch Users
  /// Visibility Matrix.
  static bool isUserVisibleToViewer(
    AppUser target,
    AppUser viewer, {
    bool forUserManagement = false,
  }) {
    if (viewer.role == UserRole.superuser) {
      return true;
    }

    if (viewer.role == UserRole.admin) {
      // Admin cannot manage Superusers or other Admins.
      if (target.role == UserRole.superuser) return false;
      if (forUserManagement && target.role == UserRole.admin) return false;
      // Admin is strictly branch-restricted by Superuser assignment.
      if (!viewer.hasAssignedBranches) return false;
      return sharesBranch(target, viewer);
    }

    if (viewer.role == UserRole.manager) {
      // Manager sees Supervisors and Salesmen within their assigned branch(es).
      if (target.role != UserRole.supervisor &&
          target.role != UserRole.salesman) {
        return false;
      }
      if (!viewer.hasAssignedBranches) {
        return true; // Safe migration fallback before branches are assigned.
      }
      return sharesBranch(target, viewer);
    }

    if (viewer.role == UserRole.supervisor) {
      if (target.uid == viewer.uid) return true;
      if (target.role != UserRole.salesman) return false;
      if (target.supervisorId != viewer.uid) return false;
      if (!viewer.hasAssignedBranches) {
        return true; // Safe migration fallback before branches are assigned.
      }
      return sharesBranch(target, viewer);
    }

    if (viewer.role == UserRole.encoder) {
      if (target.role != UserRole.salesman) return false;
      if (target.encoderId != viewer.uid) return false;
      if (!viewer.hasAssignedBranches) {
        return true; // Safe migration fallback before branches are assigned.
      }
      return sharesBranch(target, viewer);
    }

    // Salesman only sees self.
    return target.uid == viewer.uid;
  }

  /// Filters [users] for [viewer] and an optional [selectedBranchFilter].
  /// Set [activeOnly] to `true` on dashboards and performance views so inactive
  /// users only appear in User Management and Team View.
  static List<AppUser> filterUsersForViewer(
    List<AppUser> users, {
    required AppUser viewer,
    String? selectedBranchFilter,
    bool forUserManagement = false,
    bool activeOnly = false,
  }) {
    return users
        .where(
          (user) =>
              (!activeOnly || user.active) &&
              isUserVisibleToViewer(
                user,
                viewer,
                forUserManagement: forUserManagement,
              ) &&
              matchesBranchFilter(user, selectedBranchFilter),
        )
        .toList();
  }

  /// Filters a specific Supervisor's [team] for [viewer] (e.g. when a Manager,
  /// Admin, or Supervisor opens Team Preview or Calls View). Even if a
  /// Supervisor spans multiple branches, a Manager or Admin only sees the
  /// salesmen within the viewer's assigned branch(es).
  static List<AppUser> filterSupervisorTeamForViewer({
    required List<AppUser> team,
    required AppUser viewer,
    String? selectedBranchFilter,
    bool activeOnly = false,
  }) {
    return team.where((salesman) {
      if (activeOnly && !salesman.active) {
        return false;
      }
      if (!matchesBranchFilter(salesman, selectedBranchFilter)) {
        return false;
      }
      if (viewer.role == UserRole.superuser) return true;
      if (viewer.role == UserRole.admin) {
        return viewer.hasAssignedBranches && sharesBranch(salesman, viewer);
      }
      if (viewer.role == UserRole.manager) {
        if (!viewer.hasAssignedBranches) return true;
        return sharesBranch(salesman, viewer);
      }
      if (viewer.role == UserRole.supervisor) {
        if (salesman.supervisorId != viewer.uid) return false;
        if (!viewer.hasAssignedBranches) return true;
        return sharesBranch(salesman, viewer);
      }
      if (viewer.role == UserRole.encoder) {
        if (salesman.encoderId != viewer.uid) return false;
        if (!viewer.hasAssignedBranches) return true;
        return sharesBranch(salesman, viewer);
      }
      return salesman.uid == viewer.uid;
    }).toList();
  }

  /// Returns branches that [viewer] is allowed to view / filter by.
  static List<CompanyBranch> visibleBranchesForViewer(
    List<CompanyBranch> allBranches,
    AppUser viewer, {
    bool activeOnly = true,
  }) {
    final base = activeOnly
        ? allBranches.where((b) => b.active).toList()
        : List<CompanyBranch>.from(allBranches);
    base.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    if (viewer.role == UserRole.superuser) {
      return base;
    }

    final allowedIds = viewer.effectiveBranchIds;
    if (allowedIds.isEmpty) {
      // Admins with no branches assigned see no branches; legacy Managers/Supervisors
      // without branch config yet can view existing branches only once assigned.
      return const [];
    }

    return base.where((b) => allowedIds.contains(b.id)).toList();
  }

  /// Whether [viewer] should see a Branch filter selector on dashboards.
  static bool shouldShowBranchFilter(
    List<CompanyBranch> visibleBranches,
    AppUser viewer,
  ) {
    if (viewer.role == UserRole.superuser) {
      return visibleBranches.isNotEmpty;
    }
    return visibleBranches.length >= 2;
  }

  /// Formats a user's assigned branch names cleanly for cards and tables.
  static String branchSummaryForUser(
    AppUser user,
    Map<String, CompanyBranch> branchesById,
  ) {
    if (user.isBranchExempt) return 'All Branches (Exempted)';
    final ids = user.effectiveBranchIds;
    if (ids.isEmpty) return 'Unassigned';
    final names = ids
        .map((id) => branchesById[id]?.name ?? 'Unknown Branch')
        .toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return names.join(', ');
  }
}

