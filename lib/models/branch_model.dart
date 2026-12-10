import 'package:cloud_firestore/cloud_firestore.dart';

DateTime? _branchDateTimeFromDynamic(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value);
  return null;
}

class CompanyBranch {
  final String id;
  final String companyId;
  final String name;
  final String? code;
  final bool active;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const CompanyBranch({
    required this.id,
    required this.companyId,
    required this.name,
    this.code,
    this.active = true,
    this.createdAt,
    this.updatedAt,
  });

  String get displayLabel {
    final c = code?.trim();
    if (c != null && c.isNotEmpty) {
      return '$name ($c)';
    }
    return name;
  }

  factory CompanyBranch.fromMap(Map<String, dynamic> data, {required String id}) {
    final rawCode = (data['code'] as String?)?.trim();
    return CompanyBranch(
      id: id,
      companyId: (data['company_ID'] ?? data['companyId'] ?? '').toString().trim(),
      name: (data['name'] ?? '').toString().trim(),
      code: (rawCode != null && rawCode.isNotEmpty) ? rawCode.toUpperCase() : null,
      active: data['active'] as bool? ?? true,
      createdAt: _branchDateTimeFromDynamic(data['createdAt']),
      updatedAt: _branchDateTimeFromDynamic(data['updatedAt']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'company_ID': companyId,
      'name': name.trim(),
      'code': (code != null && code!.trim().isNotEmpty)
          ? code!.trim().toUpperCase()
          : null,
      'active': active,
      if (createdAt != null) 'createdAt': Timestamp.fromDate(createdAt!),
      if (updatedAt != null) 'updatedAt': Timestamp.fromDate(updatedAt!),
    };
  }

  CompanyBranch copyWith({
    String? id,
    String? companyId,
    String? name,
    String? code,
    bool clearCode = false,
    bool? active,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return CompanyBranch(
      id: id ?? this.id,
      companyId: companyId ?? this.companyId,
      name: name ?? this.name,
      code: clearCode ? null : (code ?? this.code),
      active: active ?? this.active,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

