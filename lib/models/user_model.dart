import 'package:cloud_firestore/cloud_firestore.dart';

enum UserRole { salesman, supervisor, superuser, admin, manager, encoder }

enum SalesmanClassification { vanExTruck, booking }

DateTime? _dateTimeFromDynamic(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(value);
  }
  if (value is String) {
    return DateTime.tryParse(value);
  }
  return null;
}

class AppUser {
  final String uid;
  final String email;
  final String? name;
  final String? fsName;
  final UserRole role;
  final bool active;
  final String? supervisorId;
  final String? encoderId;
  final SalesmanClassification salesmanClassification;
  final String? profilePic;
  final bool logoutRequestPending;
  final bool logoutRequestApproved;
  final String? logoutRequestStatus;
  final DateTime? logoutRequestedAt;
  final DateTime? logoutResolvedAt;
  final String? logoutResolvedBy;
  final String? logoutResolvedByName;
  final String? companyId;
  final String? branchId;
  final List<String> branchIds;
  final String? salesmanRefCode;

  AppUser({
    required this.uid,
    required this.email,
    this.name,
    this.fsName,
    required this.role,
    required this.active,
    this.supervisorId,
    this.encoderId,
    this.salesmanClassification = SalesmanClassification.booking,
    this.profilePic,
    required this.logoutRequestPending,
    required this.logoutRequestApproved,
    this.logoutRequestStatus,
    this.logoutRequestedAt,
    this.logoutResolvedAt,
    this.logoutResolvedBy,
    this.logoutResolvedByName,
    this.companyId,
    this.branchId,
    this.branchIds = const [],
    this.salesmanRefCode,
  });

  bool get isVanExTruck =>
      salesmanClassification == SalesmanClassification.vanExTruck;

  bool get isBooking =>
      salesmanClassification == SalesmanClassification.booking;

  bool get isBranchExempt => role == UserRole.superuser;

  bool get isSingleBranchRole =>
      role == UserRole.salesman || role == UserRole.encoder;

  bool get isMultiBranchRole =>
      role == UserRole.admin ||
      role == UserRole.manager ||
      role == UserRole.supervisor;

  /// Canonical set of branch IDs assigned to this user regardless of whether
  /// stored as `branchId` (single-branch) or `branchIds` (multi-branch).
  Set<String> get effectiveBranchIds {
    final result = <String>{};
    if (isSingleBranchRole) {
      final single = branchId?.trim();
      if (single != null && single.isNotEmpty) {
        result.add(single);
      } else if (branchIds.isNotEmpty) {
        final first = branchIds.first.trim();
        if (first.isNotEmpty) result.add(first);
      }
      return result;
    }
    if (isMultiBranchRole) {
      for (final id in branchIds) {
        final trimmed = id.trim();
        if (trimmed.isNotEmpty) result.add(trimmed);
      }
      final single = branchId?.trim();
      if (single != null && single.isNotEmpty) {
        result.add(single);
      }
      return result;
    }
    return result;
  }

  bool get hasAssignedBranches => effectiveBranchIds.isNotEmpty;

  bool get hasSalesmanRefCode =>
      salesmanRefCode != null && salesmanRefCode!.trim().isNotEmpty;

  String get emailPrefix {
    final trimmed = email.trim();
    final atIndex = trimmed.indexOf('@');
    if (atIndex <= 0) return trimmed.toUpperCase();
    return trimmed.substring(0, atIndex).toUpperCase();
  }

  /// Displays the DMS Salesman Reference Code when assigned; otherwise falls
  /// back to the email prefix (e.g. `KEA0002`) so operational views stay clean.
  String get displaySalesmanCode {
    final code = salesmanRefCode?.trim();
    if (code != null && code.isNotEmpty) return code.toUpperCase();
    return emailPrefix.isNotEmpty ? emailPrefix : email;
  }

  factory AppUser.fromMap(Map<String, dynamic> data, {required String uid}) {
    final rawClassification =
        (data['salesmanClassification'] ??
                data['classification'] ??
                data['salesmanType'])
            as String?;
    final parsedRole = roleFromString(data['role'] as String? ?? 'salesman');
    final rawBranchId = (data['branchId'] as String?)?.trim();
    final normalizedBranchId =
        (rawBranchId != null && rawBranchId.isNotEmpty) ? rawBranchId : null;
    final rawBranchIds = <String>[];
    if (data['branchIds'] is Iterable) {
      for (final entry in (data['branchIds'] as Iterable)) {
        final v = entry?.toString().trim() ?? '';
        if (v.isNotEmpty && !rawBranchIds.contains(v)) {
          rawBranchIds.add(v);
        }
      }
    }
    if (rawBranchIds.isEmpty &&
        normalizedBranchId != null &&
        (parsedRole == UserRole.admin ||
            parsedRole == UserRole.manager ||
            parsedRole == UserRole.supervisor)) {
      rawBranchIds.add(normalizedBranchId);
    }
    final rawRefCode =
        (data['salesmanRefCode'] ?? data['salesmanCode']) as String?;
    final normalizedRefCode =
        (rawRefCode != null && rawRefCode.trim().isNotEmpty)
            ? rawRefCode.trim().toUpperCase()
            : null;
    return AppUser(
      uid: uid,
      email: data['email'] as String? ?? '',
      name: data['name'] as String?,
      fsName: data['fsName'] as String?,
      role: parsedRole,
      active: data['active'] as bool? ?? false,
      supervisorId: data['supervisorId'] as String?,
      encoderId: (data['encoderId'] as String?)?.trim().isEmpty == true
          ? null
          : (data['encoderId'] as String?)?.trim(),
      salesmanClassification: classificationFromString(rawClassification),
      profilePic: data['profilePic'] as String?,
      logoutRequestPending: data['logoutRequestPending'] as bool? ?? false,
      logoutRequestApproved: data['logoutRequestApproved'] as bool? ?? false,
      logoutRequestStatus: data['logoutRequestStatus'] as String?,
      logoutRequestedAt: _dateTimeFromDynamic(data['logoutRequestedAt']),
      logoutResolvedAt: _dateTimeFromDynamic(data['logoutResolvedAt']),
      logoutResolvedBy: data['logoutResolvedBy'] as String?,
      logoutResolvedByName: data['logoutResolvedByName'] as String?,
      companyId:
          ((data['company_ID'] ??
                      data['companyId'] ??
                      data['company_id'] ??
                      data['companyID'])
                  as String?)
              ?.trim(),
      branchId: normalizedBranchId,
      branchIds: List<String>.unmodifiable(rawBranchIds),
      salesmanRefCode: normalizedRefCode,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'email': email,
      'name': name,
      'fsName': fsName,
      'role': roleToString(role),
      'active': active,
      'supervisorId': supervisorId,
      'encoderId': encoderId,
      'salesmanClassification': classificationToString(salesmanClassification),
      'profilePic': profilePic,
      'logoutRequestPending': logoutRequestPending,
      'logoutRequestApproved': logoutRequestApproved,
      'logoutRequestStatus': logoutRequestStatus,
      'logoutRequestedAt': logoutRequestedAt,
      'logoutResolvedAt': logoutResolvedAt,
      'logoutResolvedBy': logoutResolvedBy,
      'logoutResolvedByName': logoutResolvedByName,
      'company_ID': companyId,
      'branchId': branchId,
      'branchIds': branchIds,
      'salesmanRefCode': salesmanRefCode,
    };
  }

  AppUser copyWith({
    String? uid,
    String? email,
    String? name,
    String? fsName,
    UserRole? role,
    bool? active,
    String? supervisorId,
    String? encoderId,
    bool clearEncoderId = false,
    SalesmanClassification? salesmanClassification,
    String? profilePic,
    bool? logoutRequestPending,
    bool? logoutRequestApproved,
    String? logoutRequestStatus,
    DateTime? logoutRequestedAt,
    DateTime? logoutResolvedAt,
    String? logoutResolvedBy,
    String? logoutResolvedByName,
    String? companyId,
    String? branchId,
    bool clearBranchId = false,
    List<String>? branchIds,
    String? salesmanRefCode,
    bool clearSalesmanRefCode = false,
  }) {
    return AppUser(
      uid: uid ?? this.uid,
      email: email ?? this.email,
      name: name ?? this.name,
      fsName: fsName ?? this.fsName,
      role: role ?? this.role,
      active: active ?? this.active,
      supervisorId: supervisorId ?? this.supervisorId,
      encoderId: clearEncoderId ? null : (encoderId ?? this.encoderId),
      salesmanClassification:
          salesmanClassification ?? this.salesmanClassification,
      profilePic: profilePic ?? this.profilePic,
      logoutRequestPending: logoutRequestPending ?? this.logoutRequestPending,
      logoutRequestApproved:
          logoutRequestApproved ?? this.logoutRequestApproved,
      logoutRequestStatus: logoutRequestStatus ?? this.logoutRequestStatus,
      logoutRequestedAt: logoutRequestedAt ?? this.logoutRequestedAt,
      logoutResolvedAt: logoutResolvedAt ?? this.logoutResolvedAt,
      logoutResolvedBy: logoutResolvedBy ?? this.logoutResolvedBy,
      logoutResolvedByName: logoutResolvedByName ?? this.logoutResolvedByName,
      companyId: companyId ?? this.companyId,
      branchId: clearBranchId ? null : (branchId ?? this.branchId),
      branchIds: branchIds ?? this.branchIds,
      salesmanRefCode: clearSalesmanRefCode
          ? null
          : (salesmanRefCode ?? this.salesmanRefCode),
    );
  }
}

UserRole roleFromString(String role) {
  switch (role) {
    case 'salesman':
      return UserRole.salesman;
    case 'supervisor':
      return UserRole.supervisor;
    case 'superuser':
      return UserRole.superuser;
    case 'admin':
      return UserRole.admin;
    case 'manager':
      return UserRole.manager;
    case 'encoder':
      return UserRole.encoder;
    default:
      return UserRole.salesman;
  }
}

String roleToString(UserRole role) {
  switch (role) {
    case UserRole.salesman:
      return 'salesman';
    case UserRole.supervisor:
      return 'supervisor';
    case UserRole.superuser:
      return 'superuser';
    case UserRole.admin:
      return 'admin';
    case UserRole.manager:
      return 'manager';
    case UserRole.encoder:
      return 'encoder';
  }
}

SalesmanClassification classificationFromString(String? value) {
  final normalized = (value ?? '').trim().toLowerCase().replaceAll(
    RegExp(r'[\s\-]+'),
    '_',
  );
  switch (normalized) {
    case 'van_ex_truck':
    case 'vanextruck':
    case 'ex_truck':
    case 'extruck':
      return SalesmanClassification.vanExTruck;
    case 'booking':
    case '':
    default:
      return SalesmanClassification.booking;
  }
}

String classificationToString(SalesmanClassification classification) {
  switch (classification) {
    case SalesmanClassification.vanExTruck:
      return 'van_ex_truck';
    case SalesmanClassification.booking:
      return 'booking';
  }
}

String classificationLabel(SalesmanClassification classification) {
  switch (classification) {
    case SalesmanClassification.vanExTruck:
      return 'Van Ex-Truck';
    case SalesmanClassification.booking:
      return 'Booking';
  }
}
