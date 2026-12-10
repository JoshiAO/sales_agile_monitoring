import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';

AppUser _makeUser({
  required String uid,
  required UserRole role,
  String? branchId,
  List<String> branchIds = const [],
  String? supervisorId,
  String? encoderId,
}) {
  return AppUser(
    uid: uid,
    email: '$uid@kenea.com',
    name: uid.toUpperCase(),
    role: role,
    active: true,
    supervisorId: supervisorId,
    encoderId: encoderId,
    branchId: branchId,
    branchIds: branchIds,
    logoutRequestPending: false,
    logoutRequestApproved: false,
  );
}

void main() {
  const bNorth = CompanyBranch(id: 'b_north', companyId: 'C1', name: 'North');
  const bSouth = CompanyBranch(id: 'b_south', companyId: 'C1', name: 'South');
  const bEast = CompanyBranch(id: 'b_east', companyId: 'C1', name: 'East');
  final allBranches = [bNorth, bSouth, bEast];

  final superuser = _makeUser(uid: 'su', role: UserRole.superuser);
  final adminNorth = _makeUser(
    uid: 'admin_n',
    role: UserRole.admin,
    branchIds: const ['b_north'],
  );
  final adminNorthSouth = _makeUser(
    uid: 'admin_ns',
    role: UserRole.admin,
    branchIds: const ['b_north', 'b_south'],
  );
  final mgrNorth = _makeUser(
    uid: 'mgr_n',
    role: UserRole.manager,
    branchIds: const ['b_north'],
  );
  final mgrNorthSouth = _makeUser(
    uid: 'mgr_ns',
    role: UserRole.manager,
    branchIds: const ['b_north', 'b_south'],
  );
  final supNorth = _makeUser(
    uid: 'sup_n',
    role: UserRole.supervisor,
    branchIds: const ['b_north'],
  );
  final supNorthSouth = _makeUser(
    uid: 'sup_ns',
    role: UserRole.supervisor,
    branchIds: const ['b_north', 'b_south'],
  );
  final supEast = _makeUser(
    uid: 'sup_e',
    role: UserRole.supervisor,
    branchIds: const ['b_east'],
  );
  final encNorth = _makeUser(
    uid: 'enc_n',
    role: UserRole.encoder,
    branchId: 'b_north',
  );
  final sNorth = _makeUser(
    uid: 's_n',
    role: UserRole.salesman,
    branchId: 'b_north',
    supervisorId: 'sup_ns',
    encoderId: 'enc_n',
  );
  final sSouth = _makeUser(
    uid: 's_s',
    role: UserRole.salesman,
    branchId: 'b_south',
    supervisorId: 'sup_ns',
    encoderId: 'enc_n',
  );
  final sEast = _makeUser(
    uid: 's_e',
    role: UserRole.salesman,
    branchId: 'b_east',
    supervisorId: 'sup_ns',
  );
  final sUnassigned = _makeUser(
    uid: 's_u',
    role: UserRole.salesman,
    supervisorId: 'sup_n',
  );

  final allUsers = [
    superuser,
    adminNorth,
    adminNorthSouth,
    mgrNorth,
    mgrNorthSouth,
    supNorth,
    supNorthSouth,
    supEast,
    encNorth,
    sNorth,
    sSouth,
    sEast,
    sUnassigned,
  ];

  group('BranchScopeHelper - Branch Users Visibility Matrix', () {
    test('Superuser sees all branches, all roles, and unassigned users', () {
      final visible = BranchScopeHelper.filterUsersForViewer(
        allUsers,
        viewer: superuser,
      );
      expect(visible.length, allUsers.length);

      final unassigned = BranchScopeHelper.filterUsersForViewer(
        allUsers,
        viewer: superuser,
        selectedBranchFilter: BranchFilterValue.unassigned,
      );
      expect(unassigned.map((u) => u.uid), contains('s_u'));
      expect(unassigned.map((u) => u.uid), isNot(contains('su')));
    });

    test('Admin is branch-restricted and cannot manage Superuser or other Admins', () {
      final visibleForNorthAdmin = BranchScopeHelper.filterUsersForViewer(
        allUsers,
        viewer: adminNorth,
        forUserManagement: true,
      );
      final uids = visibleForNorthAdmin.map((u) => u.uid).toSet();
      expect(uids, containsAll(['mgr_n', 'mgr_ns', 'sup_n', 'sup_ns', 'enc_n', 's_n']));
      expect(uids, isNot(contains('su')));
      expect(uids, isNot(contains('admin_ns')));
      expect(uids, isNot(contains('sup_e')));
      expect(uids, isNot(contains('s_s')));
      expect(uids, isNot(contains('s_e')));

      final adminBranches = BranchScopeHelper.visibleBranchesForViewer(
        allBranches,
        adminNorthSouth,
      );
      expect(adminBranches.map((b) => b.id).toSet(), {'b_north', 'b_south'});
    });

    test('Manager with 1 branch sees only Supervisors and Salesmen in that branch', () {
      final visible = BranchScopeHelper.filterUsersForViewer(
        allUsers,
        viewer: mgrNorth,
      );
      final uids = visible.map((u) => u.uid).toSet();
      expect(uids, {'sup_n', 'sup_ns', 's_n'});
    });

    test('Manager with 2+ branches sees all Supervisors and Salesmen in those branches', () {
      final visible = BranchScopeHelper.filterUsersForViewer(
        allUsers,
        viewer: mgrNorthSouth,
      );
      final uids = visible.map((u) => u.uid).toSet();
      expect(uids, {'sup_n', 'sup_ns', 's_n', 's_s'});
    });

    test('Manager opening Team Preview of multi-branch Supervisor sees only overlapping salesmen', () {
      final team = [sNorth, sSouth, sEast];
      final forMgrNorth = BranchScopeHelper.filterSupervisorTeamForViewer(
        team: team,
        viewer: mgrNorth,
      );
      expect(forMgrNorth.map((u) => u.uid).toList(), ['s_n']);

      final forMgrNS = BranchScopeHelper.filterSupervisorTeamForViewer(
        team: team,
        viewer: mgrNorthSouth,
      );
      expect(forMgrNS.map((u) => u.uid).toSet(), {'s_n', 's_s'});
    });

    test('Supervisor with 1 branch vs 2+ branches sees only assigned salesmen in those branches', () {
      final sNorthForSupN = _makeUser(
        uid: 's_n2',
        role: UserRole.salesman,
        branchId: 'b_north',
        supervisorId: 'sup_n',
      );
      final sSouthForSupN = _makeUser(
        uid: 's_s2',
        role: UserRole.salesman,
        branchId: 'b_south',
        supervisorId: 'sup_n',
      );

      final supNVisible = BranchScopeHelper.filterUsersForViewer(
        [sNorthForSupN, sSouthForSupN, sNorth],
        viewer: supNorth,
      );
      expect(supNVisible.map((u) => u.uid).toList(), ['s_n2']);

      final supNSVisible = BranchScopeHelper.filterUsersForViewer(
        [sNorth, sSouth, sEast],
        viewer: supNorthSouth,
      );
      expect(supNSVisible.map((u) => u.uid).toSet(), {'s_n', 's_s'});
    });

    test('Encoder with 1 branch sees only assigned salesmen in that same branch', () {
      final visible = BranchScopeHelper.filterUsersForViewer(
        [sNorth, sSouth, sEast],
        viewer: encNorth,
      );
      expect(visible.map((u) => u.uid).toList(), ['s_n']);
    });

    test('activeOnly hides inactive users for dashboards while keeping them for Users and Team View', () {
      final inactiveSalesman = sNorth.copyWith(uid: 's_inactive', active: false);
      final inactiveSupervisor = supNorth.copyWith(uid: 'sup_inactive', active: false);

      final dashboardUsers = BranchScopeHelper.filterUsersForViewer(
        [sNorth, inactiveSalesman, supNorth, inactiveSupervisor],
        viewer: superuser,
        activeOnly: true,
      );
      expect(dashboardUsers.map((u) => u.uid).toSet(), {'s_n', 'sup_n'});

      final teamViewUsers = BranchScopeHelper.filterSupervisorTeamForViewer(
        team: [sNorth, inactiveSalesman],
        viewer: superuser,
        activeOnly: false,
      );
      expect(teamViewUsers.map((u) => u.uid).toSet(), {'s_n', 's_inactive'});

      final callsViewUsers = BranchScopeHelper.filterSupervisorTeamForViewer(
        team: [sNorth, inactiveSalesman],
        viewer: superuser,
        activeOnly: true,
      );
      expect(callsViewUsers.map((u) => u.uid).toList(), ['s_n']);
    });
  });
}

