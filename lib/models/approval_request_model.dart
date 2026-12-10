import 'package:cloud_firestore/cloud_firestore.dart';

enum ApprovalRequestType {
  createUser,
  deleteUser,
  deleteSavedImages,
}

enum ApprovalRequestStatus {
  pending,
  approved,
  rejected,
  cancelled,
}

ApprovalRequestType approvalRequestTypeFromString(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'create_user':
    case 'createuser':
      return ApprovalRequestType.createUser;
    case 'delete_user':
    case 'deleteuser':
      return ApprovalRequestType.deleteUser;
    case 'delete_saved_images':
    case 'deletesavedimages':
      return ApprovalRequestType.deleteSavedImages;
    default:
      return ApprovalRequestType.createUser;
  }
}

String approvalRequestTypeToString(ApprovalRequestType type) {
  switch (type) {
    case ApprovalRequestType.createUser:
      return 'create_user';
    case ApprovalRequestType.deleteUser:
      return 'delete_user';
    case ApprovalRequestType.deleteSavedImages:
      return 'delete_saved_images';
  }
}

String approvalRequestTypeLabel(ApprovalRequestType type) {
  switch (type) {
    case ApprovalRequestType.createUser:
      return 'Create User';
    case ApprovalRequestType.deleteUser:
      return 'Delete User';
    case ApprovalRequestType.deleteSavedImages:
      return 'Delete Saved Images';
  }
}

ApprovalRequestStatus approvalRequestStatusFromString(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'approved':
      return ApprovalRequestStatus.approved;
    case 'rejected':
      return ApprovalRequestStatus.rejected;
    case 'cancelled':
      return ApprovalRequestStatus.cancelled;
    case 'pending':
    default:
      return ApprovalRequestStatus.pending;
  }
}

String approvalRequestStatusToString(ApprovalRequestStatus status) {
  switch (status) {
    case ApprovalRequestStatus.pending:
      return 'pending';
    case ApprovalRequestStatus.approved:
      return 'approved';
    case ApprovalRequestStatus.rejected:
      return 'rejected';
    case ApprovalRequestStatus.cancelled:
      return 'cancelled';
  }
}

DateTime? _approvalDateTimeFromDynamic(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value);
  return null;
}

class ApprovalRequest {
  final String id;
  final String companyId;
  final ApprovalRequestType type;
  final ApprovalRequestStatus status;
  final String requestedByUid;
  final String? requestedByName;
  final String? requestedByEmail;
  final DateTime? requestedAt;
  final String? resolvedByUid;
  final String? resolvedByName;
  final DateTime? resolvedAt;
  final String? rejectionReason;
  final String? executionSummary;
  final Map<String, dynamic> payload;

  const ApprovalRequest({
    required this.id,
    required this.companyId,
    required this.type,
    required this.status,
    required this.requestedByUid,
    this.requestedByName,
    this.requestedByEmail,
    this.requestedAt,
    this.resolvedByUid,
    this.resolvedByName,
    this.resolvedAt,
    this.rejectionReason,
    this.executionSummary,
    this.payload = const {},
  });

  bool get isPending => status == ApprovalRequestStatus.pending;

  String get requesterDisplay {
    final name = requestedByName?.trim();
    if (name != null && name.isNotEmpty) return name;
    final email = requestedByEmail?.trim();
    if (email != null && email.isNotEmpty) return email;
    return requestedByUid;
  }

  factory ApprovalRequest.fromMap(
    Map<String, dynamic> data, {
    required String id,
  }) {
    final rawPayload = data['payload'];
    final payloadMap = rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : <String, dynamic>{};

    return ApprovalRequest(
      id: id,
      companyId: (data['company_ID'] ?? data['companyId'] ?? '')
          .toString()
          .trim(),
      type: approvalRequestTypeFromString(data['type']?.toString()),
      status: approvalRequestStatusFromString(data['status']?.toString()),
      requestedByUid: (data['requestedByUid'] ?? '').toString().trim(),
      requestedByName: (data['requestedByName'] as String?)?.trim(),
      requestedByEmail: (data['requestedByEmail'] as String?)?.trim(),
      requestedAt: _approvalDateTimeFromDynamic(data['requestedAt']),
      resolvedByUid: (data['resolvedByUid'] as String?)?.trim(),
      resolvedByName: (data['resolvedByName'] as String?)?.trim(),
      resolvedAt: _approvalDateTimeFromDynamic(data['resolvedAt']),
      rejectionReason: (data['rejectionReason'] as String?)?.trim(),
      executionSummary: (data['executionSummary'] as String?)?.trim(),
      payload: payloadMap,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'company_ID': companyId,
      'type': approvalRequestTypeToString(type),
      'status': approvalRequestStatusToString(status),
      'requestedByUid': requestedByUid,
      'requestedByName': requestedByName,
      'requestedByEmail': requestedByEmail,
      'requestedAt': requestedAt != null
          ? Timestamp.fromDate(requestedAt!)
          : FieldValue.serverTimestamp(),
      'resolvedByUid': resolvedByUid,
      'resolvedByName': resolvedByName,
      'resolvedAt': resolvedAt != null ? Timestamp.fromDate(resolvedAt!) : null,
      'rejectionReason': rejectionReason,
      'executionSummary': executionSummary,
      'payload': payload,
    };
  }
}

