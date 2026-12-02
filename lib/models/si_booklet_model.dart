import 'package:cloud_firestore/cloud_firestore.dart';

DateTime? _parseSiDateTime(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value);
  return null;
}

enum SiBookletStatus { unused, active, retrieved, exhausted }

/// Formats an integer SI number using [padWidth] to preserve leading zeros.
String formatSiNumber(int number, int padWidth) {
  final raw = number.toString();
  if (padWidth <= raw.length) return raw;
  return raw.padLeft(padWidth, '0');
}

/// Represents a single physical release/retrieval custody cycle under an [SiBooklet].
class SiBookletSubRange {
  final String id;
  final int startNumber;

  /// Inclusive ending SI number for this cycle once retrieved/closed, or `null`
  /// while currently released (or if retrieved with 0 pages consumed).
  final int? endNumber;
  final DateTime releasedDate;
  final DateTime? retrievedDate;
  final String? releasedBy;
  final String? releasedByName;
  final String? retrievedBy;
  final String? retrievedByName;
  final String? notes;

  const SiBookletSubRange({
    required this.id,
    required this.startNumber,
    this.endNumber,
    required this.releasedDate,
    this.retrievedDate,
    this.releasedBy,
    this.releasedByName,
    this.retrievedBy,
    this.retrievedByName,
    this.notes,
  });

  bool get isRetrieved => retrievedDate != null;
  bool get isOpen => retrievedDate == null;

  String startFormatted(int padWidth) => formatSiNumber(startNumber, padWidth);

  String? endFormatted(int padWidth) =>
      endNumber == null ? null : formatSiNumber(endNumber!, padWidth);

  /// Number of pages covered by this sub-range.
  /// For closed sub-ranges, returns `endNumber - startNumber + 1` (or 0 if none used).
  /// For an open sub-range, derives pages consumed so far from [bookletNextNumber].
  int usedPagesCount(int bookletNextNumber, int bookletEndNumber) {
    if (isRetrieved) {
      if (endNumber == null || endNumber! < startNumber) return 0;
      return endNumber! - startNumber + 1;
    }
    final upper = (bookletNextNumber - 1).clamp(startNumber - 1, bookletEndNumber);
    if (upper < startNumber) return 0;
    return upper - startNumber + 1;
  }

  /// Human-readable range label for this cycle.
  String rangeLabel(int padWidth, {int? bookletNextNumber, int? bookletEndNumber}) {
    final startStr = startFormatted(padWidth);
    if (isRetrieved) {
      if (endNumber == null || endNumber! < startNumber) {
        return 'None used (from $startStr)';
      }
      return '$startStr – ${formatSiNumber(endNumber!, padWidth)}';
    }
    if (bookletNextNumber != null && bookletEndNumber != null) {
      final lastUsed = (bookletNextNumber - 1).clamp(startNumber - 1, bookletEndNumber);
      if (lastUsed >= startNumber) {
        return '$startStr – ${formatSiNumber(lastUsed, padWidth)} (ongoing)';
      }
    }
    return '$startStr – ... (ongoing)';
  }

  SiBookletSubRange copyWith({
    String? id,
    int? startNumber,
    int? endNumber,
    bool clearEndNumber = false,
    DateTime? releasedDate,
    DateTime? retrievedDate,
    bool clearRetrievedDate = false,
    String? releasedBy,
    String? releasedByName,
    String? retrievedBy,
    String? retrievedByName,
    String? notes,
  }) {
    return SiBookletSubRange(
      id: id ?? this.id,
      startNumber: startNumber ?? this.startNumber,
      endNumber: clearEndNumber ? null : (endNumber ?? this.endNumber),
      releasedDate: releasedDate ?? this.releasedDate,
      retrievedDate: clearRetrievedDate ? null : (retrievedDate ?? this.retrievedDate),
      releasedBy: releasedBy ?? this.releasedBy,
      releasedByName: releasedByName ?? this.releasedByName,
      retrievedBy: retrievedBy ?? this.retrievedBy,
      retrievedByName: retrievedByName ?? this.retrievedByName,
      notes: notes ?? this.notes,
    );
  }

  factory SiBookletSubRange.fromMap(Map<String, dynamic> data) {
    final start = (data['startNumber'] as num?)?.toInt() ?? 0;
    final end = (data['endNumber'] as num?)?.toInt();
    return SiBookletSubRange(
      id: (data['id'] as String? ?? '').trim(),
      startNumber: start,
      endNumber: end,
      releasedDate: _parseSiDateTime(data['releasedDate']) ?? DateTime.now(),
      retrievedDate: _parseSiDateTime(data['retrievedDate']),
      releasedBy: (data['releasedBy'] as String?)?.trim(),
      releasedByName: (data['releasedByName'] as String?)?.trim(),
      retrievedBy: (data['retrievedBy'] as String?)?.trim(),
      retrievedByName: (data['retrievedByName'] as String?)?.trim(),
      notes: (data['notes'] as String?)?.trim(),
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    return {
      'id': id,
      'startNumber': startNumber,
      if (endNumber != null) 'endNumber': endNumber,
      'releasedDate': releasedDate,
      if (retrievedDate != null) 'retrievedDate': retrievedDate,
      if (releasedBy != null && releasedBy!.isNotEmpty) 'releasedBy': releasedBy,
      if (releasedByName != null && releasedByName!.isNotEmpty)
        'releasedByName': releasedByName,
      if (retrievedBy != null && retrievedBy!.isNotEmpty)
        'retrievedBy': retrievedBy,
      if (retrievedByName != null && retrievedByName!.isNotEmpty)
        'retrievedByName': retrievedByName,
      if (notes != null && notes!.isNotEmpty) 'notes': notes,
    };
  }

  Map<String, dynamic> toLocalJson() {
    final map = toFirestoreMap();
    map['releasedDate'] = releasedDate.millisecondsSinceEpoch;
    if (retrievedDate != null) {
      map['retrievedDate'] = retrievedDate!.millisecondsSinceEpoch;
    }
    return map;
  }
}

/// Represents a single physical BIR Sales Invoice booklet assigned to a salesman.
class SiBooklet {
  final String id;
  final int startNumber;
  final int endNumber;
  final int padWidth;
  final int nextNumber;
  final List<int> releasedNumbers;
  final List<SiBookletSubRange> subRanges;
  final DateTime createdAt;
  final String? createdBy;
  final String? createdByName;
  final DateTime? updatedAt;

  const SiBooklet({
    required this.id,
    required this.startNumber,
    required this.endNumber,
    required this.padWidth,
    required this.nextNumber,
    this.releasedNumbers = const [],
    this.subRanges = const [],
    required this.createdAt,
    this.createdBy,
    this.createdByName,
    this.updatedAt,
  });

  int get totalPages =>
      endNumber >= startNumber ? (endNumber - startNumber + 1) : 0;

  /// Sequential unallocated pages remaining from `nextNumber` through `endNumber`.
  int get upcomingRemainingPages =>
      (endNumber - nextNumber + 1).clamp(0, totalPages);

  /// Total remaining pages (sequential upcoming + mid-sequence released gaps).
  int get remainingPages =>
      (upcomingRemainingPages + releasedNumbers.length).clamp(0, totalPages);

  int get usedPages => (totalPages - remainingPages).clamp(0, totalPages);

  bool get isUnused =>
      nextNumber <= startNumber &&
      releasedNumbers.isEmpty &&
      subRanges.every((s) => !s.isRetrieved);

  bool get isExhausted => nextNumber > endNumber;

  /// True when the booklet has been physically retrieved by the office and not
  /// yet re-released (pauses live automatic allocation on the salesman device).
  bool get isRetrieved =>
      !isExhausted && subRanges.isNotEmpty && subRanges.last.isRetrieved;

  /// True if the salesman's device may automatically pull sequential SI numbers
  /// from this booklet.
  bool get canAutoAllocate => !isExhausted && !isRetrieved;

  SiBookletSubRange? get activeSubRange =>
      (subRanges.isNotEmpty && subRanges.last.isOpen) ? subRanges.last : null;

  SiBookletSubRange? get latestSubRange =>
      subRanges.isNotEmpty ? subRanges.last : null;

  DateTime get initialReleaseDate =>
      subRanges.isNotEmpty ? subRanges.first.releasedDate : createdAt;

  DateTime? get latestReleaseDate =>
      subRanges.isNotEmpty ? subRanges.last.releasedDate : createdAt;

  DateTime? get latestRetrievalDate {
    DateTime? latest;
    for (final s in subRanges) {
      final d = s.retrievedDate;
      if (d != null && (latest == null || d.isAfter(latest))) {
        latest = d;
      }
    }
    return latest;
  }

  /// The highest number already consumed from this booklet, or null if unused.
  int? get lastUsedNumber => nextNumber <= startNumber ? null : (nextNumber - 1);

  SiBookletStatus get status {
    if (isExhausted) return SiBookletStatus.exhausted;
    if (isRetrieved) return SiBookletStatus.retrieved;
    if (isUnused) return SiBookletStatus.unused;
    return SiBookletStatus.active;
  }

  String get startFormatted => formatSiNumber(startNumber, padWidth);
  String get endFormatted => formatSiNumber(endNumber, padWidth);
  String? get nextFormatted =>
      !canAutoAllocate ? null : formatSiNumber(nextNumber, padWidth);
  String get rangeLabel => '$startFormatted – $endFormatted';

  List<String> get releasedNumbersFormatted =>
      (List<int>.from(releasedNumbers)..sort())
          .map((n) => formatSiNumber(n, padWidth))
          .toList();

  String formatValue(int number) => formatSiNumber(number, padWidth);

  bool containsNumber(int number) =>
      number >= startNumber && number <= endNumber;

  bool overlapsRange(int otherStart, int otherEnd) =>
      startNumber <= otherEnd && otherStart <= endNumber;

  SiBooklet copyWith({
    String? id,
    int? startNumber,
    int? endNumber,
    int? padWidth,
    int? nextNumber,
    List<int>? releasedNumbers,
    List<SiBookletSubRange>? subRanges,
    DateTime? createdAt,
    String? createdBy,
    String? createdByName,
    DateTime? updatedAt,
  }) {
    final cleanedReleased = releasedNumbers != null
        ? (releasedNumbers.toSet().toList()..sort())
        : this.releasedNumbers;
    return SiBooklet(
      id: id ?? this.id,
      startNumber: startNumber ?? this.startNumber,
      endNumber: endNumber ?? this.endNumber,
      padWidth: padWidth ?? this.padWidth,
      nextNumber: nextNumber ?? this.nextNumber,
      releasedNumbers: cleanedReleased,
      subRanges: subRanges ?? this.subRanges,
      createdAt: createdAt ?? this.createdAt,
      createdBy: createdBy ?? this.createdBy,
      createdByName: createdByName ?? this.createdByName,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory SiBooklet.fromMap(Map<String, dynamic> data) {
    final start = (data['startNumber'] as num?)?.toInt() ?? 0;
    final end = (data['endNumber'] as num?)?.toInt() ?? start;
    final padWidth = (data['padWidth'] as num?)?.toInt() ??
        start.toString().length;
    final next = (data['nextNumber'] as num?)?.toInt() ?? start;

    final rawReleased = (data['releasedNumbers'] as List<dynamic>?) ?? const [];
    final parsedReleased = rawReleased
        .whereType<num>()
        .map((n) => n.toInt())
        .where((n) => n >= start && n <= end && n < next)
        .toSet()
        .toList()
      ..sort();

    final rawSubRanges = (data['subRanges'] as List<dynamic>?) ?? const [];
    final parsedSubRanges = rawSubRanges
        .whereType<Map<String, dynamic>>()
        .map(SiBookletSubRange.fromMap)
        .toList();

    return SiBooklet(
      id: (data['id'] as String? ?? '').trim(),
      startNumber: start,
      endNumber: end,
      padWidth: padWidth,
      nextNumber: next,
      releasedNumbers: parsedReleased,
      subRanges: parsedSubRanges,
      createdAt: _parseSiDateTime(data['createdAt']) ?? DateTime.now(),
      createdBy: (data['createdBy'] as String?)?.trim(),
      createdByName: (data['createdByName'] as String?)?.trim(),
      updatedAt: _parseSiDateTime(data['updatedAt']),
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    final sortedReleased = List<int>.from(releasedNumbers)..sort();
    return {
      'id': id,
      'startNumber': startNumber,
      'endNumber': endNumber,
      'padWidth': padWidth,
      'nextNumber': nextNumber,
      if (sortedReleased.isNotEmpty) 'releasedNumbers': sortedReleased,
      if (subRanges.isNotEmpty)
        'subRanges': subRanges.map((s) => s.toFirestoreMap()).toList(),
      'createdAt': createdAt,
      if (createdBy != null && createdBy!.isNotEmpty) 'createdBy': createdBy,
      if (createdByName != null && createdByName!.isNotEmpty)
        'createdByName': createdByName,
      if (updatedAt != null) 'updatedAt': updatedAt,
    };
  }

  Map<String, dynamic> toLocalJson() {
    final map = toFirestoreMap();
    map['createdAt'] = createdAt.millisecondsSinceEpoch;
    if (updatedAt != null) {
      map['updatedAt'] = updatedAt!.millisecondsSinceEpoch;
    }
    if (subRanges.isNotEmpty) {
      map['subRanges'] = subRanges.map((s) => s.toLocalJson()).toList();
    }
    return map;
  }
}

/// Audit record for a voided physical Sales Invoice page.
class SiVoidEntry {
  final String siNumber;
  final int numericValue;
  final String? bookletId;
  final int pageNo;
  final String? transactionId;
  final String? invoiceCode;
  final String? reason;
  final DateTime voidedAt;
  final String? voidedBy;
  final String? voidedByRole;
  final String? voidedByName;

  const SiVoidEntry({
    required this.siNumber,
    required this.numericValue,
    this.bookletId,
    required this.pageNo,
    this.transactionId,
    this.invoiceCode,
    this.reason,
    required this.voidedAt,
    this.voidedBy,
    this.voidedByRole,
    this.voidedByName,
  });

  factory SiVoidEntry.fromMap(Map<String, dynamic> data) {
    final siStr = (data['siNumber'] as String? ?? '').trim();
    final numeric = (data['numericValue'] as num?)?.toInt() ??
        int.tryParse(siStr) ??
        0;
    return SiVoidEntry(
      siNumber: siStr,
      numericValue: numeric,
      bookletId: (data['bookletId'] as String?)?.trim(),
      pageNo: (data['pageNo'] as num?)?.toInt() ?? 1,
      transactionId: (data['transactionId'] as String?)?.trim(),
      invoiceCode: (data['invoiceCode'] as String?)?.trim(),
      reason: (data['reason'] as String?)?.trim(),
      voidedAt: _parseSiDateTime(data['voidedAt']) ?? DateTime.now(),
      voidedBy: (data['voidedBy'] as String?)?.trim(),
      voidedByRole: (data['voidedByRole'] as String?)?.trim(),
      voidedByName: (data['voidedByName'] as String?)?.trim(),
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    return {
      'siNumber': siNumber,
      'numericValue': numericValue,
      if (bookletId != null && bookletId!.isNotEmpty) 'bookletId': bookletId,
      'pageNo': pageNo,
      if (transactionId != null && transactionId!.isNotEmpty)
        'transactionId': transactionId,
      if (invoiceCode != null && invoiceCode!.isNotEmpty)
        'invoiceCode': invoiceCode,
      if (reason != null && reason!.isNotEmpty) 'reason': reason,
      'voidedAt': voidedAt,
      if (voidedBy != null && voidedBy!.isNotEmpty) 'voidedBy': voidedBy,
      if (voidedByRole != null && voidedByRole!.isNotEmpty)
        'voidedByRole': voidedByRole,
      if (voidedByName != null && voidedByName!.isNotEmpty)
        'voidedByName': voidedByName,
    };
  }

  Map<String, dynamic> toLocalJson() {
    final map = toFirestoreMap();
    map['voidedAt'] = voidedAt.millisecondsSinceEpoch;
    return map;
  }
}

/// Complete booklet state for a single salesman (`si_booklets/{salesmanId}`).
class SalesmanSiBookletState {
  static const int maxRecentVoids = 200;

  final String salesmanId;
  final String? companyId;
  final int revision;
  final List<SiBooklet> booklets;
  final List<SiVoidEntry> recentVoids;
  final DateTime updatedAt;
  final bool hasPendingSync;

  const SalesmanSiBookletState({
    required this.salesmanId,
    this.companyId,
    this.revision = 0,
    this.booklets = const [],
    this.recentVoids = const [],
    required this.updatedAt,
    this.hasPendingSync = false,
  });

  factory SalesmanSiBookletState.empty(
    String salesmanId, {
    String? companyId,
  }) {
    return SalesmanSiBookletState(
      salesmanId: salesmanId,
      companyId: companyId,
      revision: 0,
      booklets: const [],
      recentVoids: const [],
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      hasPendingSync: false,
    );
  }

  List<SiBooklet> get sortedBooklets {
    final copy = List<SiBooklet>.from(booklets)
      ..sort((a, b) => a.startNumber.compareTo(b.startNumber));
    return copy;
  }

  SiBooklet? get nextActiveBooklet {
    for (final b in sortedBooklets) {
      if (b.canAutoAllocate) return b;
    }
    return null;
  }

  int get totalRemainingPages =>
      booklets.fold<int>(0, (acc, b) => acc + b.remainingPages);

  int get totalAllocatablePages => booklets
      .where((b) => b.canAutoAllocate)
      .fold<int>(0, (acc, b) => acc + b.upcomingRemainingPages);

  int get totalReleasedNumbers =>
      booklets.fold<int>(0, (acc, b) => acc + b.releasedNumbers.length);

  int get totalAssignedPages =>
      booklets.fold<int>(0, (acc, b) => acc + b.totalPages);

  int get totalUsedPages =>
      booklets.fold<int>(0, (acc, b) => acc + b.usedPages);

  bool get hasBooklets => booklets.isNotEmpty;

  bool get hasAvailablePages => nextActiveBooklet != null;

  String? get nextAvailableFormatted => nextActiveBooklet?.nextFormatted;

  SalesmanSiBookletState copyWith({
    String? salesmanId,
    String? companyId,
    int? revision,
    List<SiBooklet>? booklets,
    List<SiVoidEntry>? recentVoids,
    DateTime? updatedAt,
    bool? hasPendingSync,
  }) {
    final sorted = booklets != null
        ? (List<SiBooklet>.from(booklets)
          ..sort((a, b) => a.startNumber.compareTo(b.startNumber)))
        : this.booklets;
    final trimmedVoids = recentVoids != null && recentVoids.length > maxRecentVoids
        ? recentVoids.sublist(recentVoids.length - maxRecentVoids)
        : (recentVoids ?? this.recentVoids);
    return SalesmanSiBookletState(
      salesmanId: salesmanId ?? this.salesmanId,
      companyId: companyId ?? this.companyId,
      revision: revision ?? this.revision,
      booklets: sorted,
      recentVoids: trimmedVoids,
      updatedAt: updatedAt ?? this.updatedAt,
      hasPendingSync: hasPendingSync ?? this.hasPendingSync,
    );
  }

  factory SalesmanSiBookletState.fromMap(
    Map<String, dynamic> data, {
    required String salesmanId,
  }) {
    final rawBooklets = (data['booklets'] as List<dynamic>?) ?? const [];
    final parsedBooklets = rawBooklets
        .whereType<Map<String, dynamic>>()
        .map(SiBooklet.fromMap)
        .toList()
      ..sort((a, b) => a.startNumber.compareTo(b.startNumber));

    final rawVoids = (data['recentVoids'] as List<dynamic>?) ?? const [];
    final parsedVoids = rawVoids
        .whereType<Map<String, dynamic>>()
        .map(SiVoidEntry.fromMap)
        .toList();

    return SalesmanSiBookletState(
      salesmanId: (data['salesmanId'] as String?)?.trim().isNotEmpty == true
          ? (data['salesmanId'] as String).trim()
          : salesmanId,
      companyId: ((data['company_ID'] ?? data['companyId']) as String?)?.trim(),
      revision: (data['revision'] as num?)?.toInt() ?? 0,
      booklets: parsedBooklets,
      recentVoids: parsedVoids,
      updatedAt: _parseSiDateTime(data['updatedAt']) ?? DateTime.now(),
      hasPendingSync: data['hasPendingSync'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    final trimmedVoids = recentVoids.length > maxRecentVoids
        ? recentVoids.sublist(recentVoids.length - maxRecentVoids)
        : recentVoids;
    return {
      'salesmanId': salesmanId,
      if (companyId != null && companyId!.isNotEmpty) 'company_ID': companyId,
      'revision': revision,
      'booklets': sortedBooklets.map((b) => b.toFirestoreMap()).toList(),
      'recentVoids': trimmedVoids.map((v) => v.toFirestoreMap()).toList(),
      'updatedAt': updatedAt,
    };
  }

  Map<String, dynamic> toLocalJson() {
    final trimmedVoids = recentVoids.length > maxRecentVoids
        ? recentVoids.sublist(recentVoids.length - maxRecentVoids)
        : recentVoids;
    return {
      'salesmanId': salesmanId,
      if (companyId != null && companyId!.isNotEmpty) 'company_ID': companyId,
      'revision': revision,
      'booklets': sortedBooklets.map((b) => b.toLocalJson()).toList(),
      'recentVoids': trimmedVoids.map((v) => v.toLocalJson()).toList(),
      'updatedAt': updatedAt.millisecondsSinceEpoch,
      'hasPendingSync': hasPendingSync,
    };
  }
}

/// Lightweight entry in `si_booklet_registry/{companyId}` for 1-read company-wide
/// overlap checks and Encoder Home summaries.
class SiRegistryEntry {
  final String bookletId;
  final String salesmanId;
  final String? salesmanName;
  final int startNumber;
  final int endNumber;
  final int padWidth;
  final int nextNumber;
  final bool isRetrieved;

  const SiRegistryEntry({
    required this.bookletId,
    required this.salesmanId,
    this.salesmanName,
    required this.startNumber,
    required this.endNumber,
    required this.padWidth,
    required this.nextNumber,
    this.isRetrieved = false,
  });

  int get totalPages =>
      endNumber >= startNumber ? (endNumber - startNumber + 1) : 0;

  int get remainingPages => (endNumber - nextNumber + 1).clamp(0, totalPages);

  bool get isExhausted => nextNumber > endNumber;

  bool get canAutoAllocate => !isExhausted && !isRetrieved;

  String get startFormatted => formatSiNumber(startNumber, padWidth);
  String get endFormatted => formatSiNumber(endNumber, padWidth);
  String? get nextFormatted =>
      !canAutoAllocate ? null : formatSiNumber(nextNumber, padWidth);

  bool overlapsRange(int otherStart, int otherEnd) =>
      startNumber <= otherEnd && otherStart <= endNumber;

  factory SiRegistryEntry.fromMap(
    Map<String, dynamic> data, {
    required String bookletId,
  }) {
    final start = (data['startNumber'] as num?)?.toInt() ?? 0;
    final end = (data['endNumber'] as num?)?.toInt() ?? start;
    return SiRegistryEntry(
      bookletId: bookletId,
      salesmanId: (data['salesmanId'] as String? ?? '').trim(),
      salesmanName: (data['salesmanName'] as String?)?.trim(),
      startNumber: start,
      endNumber: end,
      padWidth: (data['padWidth'] as num?)?.toInt() ??
          start.toString().length,
      nextNumber: (data['nextNumber'] as num?)?.toInt() ?? start,
      isRetrieved: data['isRetrieved'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'salesmanId': salesmanId,
      if (salesmanName != null && salesmanName!.isNotEmpty)
        'salesmanName': salesmanName,
      'startNumber': startNumber,
      'endNumber': endNumber,
      'padWidth': padWidth,
      'nextNumber': nextNumber,
      if (isRetrieved) 'isRetrieved': true,
    };
  }
}

class CompanySiRegistry {
  final String companyId;
  final Map<String, SiRegistryEntry> entries;

  const CompanySiRegistry({
    required this.companyId,
    this.entries = const {},
  });

  List<SiRegistryEntry> entriesForSalesman(String salesmanId) {
    final list = entries.values
        .where((e) => e.salesmanId == salesmanId)
        .toList()
      ..sort((a, b) => a.startNumber.compareTo(b.startNumber));
    return list;
  }

  /// Returns the first existing entry overlapping [startNumber..endNumber],
  /// optionally excluding [excludeBookletId] when editing an existing booklet.
  SiRegistryEntry? findOverlap(
    int startNumber,
    int endNumber, {
    String? excludeBookletId,
  }) {
    for (final entry in entries.values) {
      if (excludeBookletId != null && entry.bookletId == excludeBookletId) {
        continue;
      }
      if (entry.overlapsRange(startNumber, endNumber)) {
        return entry;
      }
    }
    return null;
  }

  factory CompanySiRegistry.fromMap(
    Map<String, dynamic> data, {
    required String companyId,
  }) {
    final raw = (data['entries'] as Map<String, dynamic>?) ?? const {};
    final parsed = <String, SiRegistryEntry>{};
    raw.forEach((key, value) {
      if (value is Map<String, dynamic>) {
        parsed[key] = SiRegistryEntry.fromMap(value, bookletId: key);
      }
    });
    return CompanySiRegistry(companyId: companyId, entries: parsed);
  }

  Map<String, dynamic> toFirestoreMap() {
    return {
      'company_ID': companyId,
      'entries': {
        for (final e in entries.entries) e.key: e.value.toMap(),
      },
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }
}
