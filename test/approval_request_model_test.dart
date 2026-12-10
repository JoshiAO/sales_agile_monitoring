import 'package:flutter_test/flutter_test.dart';
import 'package:compact_sales_monitoring/models/approval_request_model.dart';

void main() {
  group('ApprovalRequest Model Tests', () {
    test('round-trips create_user approval request', () {
      final req = ApprovalRequest.fromMap({
        'company_ID': 'COMP1',
        'type': 'create_user',
        'status': 'pending',
        'requestedByUid': 'admin1',
        'requestedByName': 'Admin One',
        'requestedByEmail': 'admin1@kenea.com',
        'payload': {
          'email': 'new@kenea.com',
          'role': 'salesman',
          'branchId': 'b_north',
          'salesmanRefCode': 'SLM-099',
        },
      }, id: 'req_1');

      expect(req.id, 'req_1');
      expect(req.type, ApprovalRequestType.createUser);
      expect(req.status, ApprovalRequestStatus.pending);
      expect(req.isPending, true);
      expect(req.requesterDisplay, 'Admin One');
      expect(req.payload['salesmanRefCode'], 'SLM-099');

      final mapped = req.toMap();
      expect(mapped['type'], 'create_user');
      expect(mapped['status'], 'pending');
      expect(mapped['company_ID'], 'COMP1');
    });

    test('parses delete_user and delete_saved_images statuses cleanly', () {
      final delUser = ApprovalRequest.fromMap({
        'company_ID': 'COMP1',
        'type': 'delete_user',
        'status': 'approved',
        'requestedByUid': 'admin1',
        'resolvedByName': 'Superuser',
        'executionSummary': 'Deleted user X',
      }, id: 'req_2');

      expect(delUser.type, ApprovalRequestType.deleteUser);
      expect(delUser.status, ApprovalRequestStatus.approved);
      expect(delUser.isPending, false);
      expect(delUser.executionSummary, 'Deleted user X');

      final delImg = ApprovalRequest.fromMap({
        'company_ID': 'COMP1',
        'type': 'delete_saved_images',
        'status': 'rejected',
        'requestedByUid': 'admin1',
        'rejectionReason': 'Please archive first',
      }, id: 'req_3');

      expect(delImg.type, ApprovalRequestType.deleteSavedImages);
      expect(delImg.status, ApprovalRequestStatus.rejected);
      expect(delImg.rejectionReason, 'Please archive first');
    });
  });
}

