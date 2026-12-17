import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';

/// Parsed & validated booklet range input entered by an encoder.
class ParsedBookletRange {
  final int startNumber;
  final int endNumber;
  final int padWidth;

  const ParsedBookletRange({
    required this.startNumber,
    required this.endNumber,
    required this.padWidth,
  });

  int get totalPages => endNumber - startNumber + 1;
  String get startFormatted => formatSiNumber(startNumber, padWidth);
  String get endFormatted => formatSiNumber(endNumber, padWidth);
}

class SiAllocationResult {
  final SalesmanSiBookletState updatedState;
  final List<String?> pageSiNumbers;
  final bool exhausted;

  const SiAllocationResult({
    required this.updatedState,
    required this.pageSiNumbers,
    required this.exhausted,
  });
}

class SalesmanVoidResult {
  final SalesmanSiBookletState updatedState;
  final RouteTransaction updatedTransaction;
  final SiVoidEntry voidedEntry;
  final bool exhausted;

  const SalesmanVoidResult({
    required this.updatedState,
    required this.updatedTransaction,
    required this.voidedEntry,
    required this.exhausted,
  });
}

class SalesmanSiAssignResult {
  final SalesmanSiBookletState updatedState;
  final RouteTransaction updatedTransaction;
  final List<String> releasedSiNumbers;
  final List<String> assignedSiNumbers;

  const SalesmanSiAssignResult({
    required this.updatedState,
    required this.updatedTransaction,
    required this.releasedSiNumbers,
    required this.assignedSiNumbers,
  });
}

class BookletSkippedGapGroup {
  final String bookletId;
  final String rangeLabel;
  final List<String> skippedNumbers;

  const BookletSkippedGapGroup({
    required this.bookletId,
    required this.rangeLabel,
    required this.skippedNumbers,
  });
}

class EncoderSiAuditSummary {
  final Set<String> missingSiTxIds;
  final Set<String> conflictTxIds;
  final List<BookletSkippedGapGroup> skippedGapGroups;

  const EncoderSiAuditSummary({
    required this.missingSiTxIds,
    required this.conflictTxIds,
    required this.skippedGapGroups,
  });

  int get missingSiCount => missingSiTxIds.length;
  int get conflictCount => conflictTxIds.length;
  int get totalSkippedGaps =>
      skippedGapGroups.fold<int>(0, (s, g) => s + g.skippedNumbers.length);
  bool get hasAnyIssues =>
      missingSiCount > 0 || conflictCount > 0 || totalSkippedGaps > 0;
}

class TransactionSiDiff {
  final RouteTransaction before;
  final RouteTransaction after;

  const TransactionSiDiff({required this.before, required this.after});
}

class EncoderCascadePreview {
  final bool isUnvoid;
  final SiVoidEntry targetVoidEntry;
  final List<TransactionSiDiff> diffs;
  final SalesmanSiBookletState updatedState;
  final int unassignedSlotsCount;
  final Set<String> affectedDates;

  const EncoderCascadePreview({
    required this.isUnvoid,
    required this.targetVoidEntry,
    required this.diffs,
    required this.updatedState,
    required this.unassignedSlotsCount,
    required this.affectedDates,
  });

  bool get crossesMultipleDates => affectedDates.length > 1;
}

class AvailableSiOption {
  final int numeric;
  final String formatted;
  final String bookletId;
  final String bookletRangeLabel;
  final bool isReleasedGap;
  final bool isCurrentlyAssignedToTarget;
  final bool isFromRetrievedBooklet;

  const AvailableSiOption({
    required this.numeric,
    required this.formatted,
    required this.bookletId,
    required this.bookletRangeLabel,
    this.isReleasedGap = false,
    this.isCurrentlyAssignedToTarget = false,
    this.isFromRetrievedBooklet = false,
  });
}

class EncoderSiOverwriteResult {
  final RouteTransaction updatedTransaction;
  final SalesmanSiBookletState updatedState;
  final List<String> releasedSiNumbers;
  final List<String> assignedSiNumbers;

  const EncoderSiOverwriteResult({
    required this.updatedTransaction,
    required this.updatedState,
    required this.releasedSiNumbers,
    required this.assignedSiNumbers,
  });
}

enum SiBookletTransferMode {
  /// Misassigned by mistake: strip all wrong SIs & voids from the source
  /// salesman's affected transactions and move the entire reset booklet to the
  /// target salesman.
  fullReassign,

  /// Custody handoff: keep all legitimately used pages on the source salesman
  /// (capping their booklet at `lastUsedNumber`) and transfer only the remaining
  /// unused pages (`nextNumber..endNumber`) to the target salesman.
  remainingHandoff,
}

class StrippedTransactionSummary {
  final String routeId;
  final String routeDate;
  final RouteTransaction before;
  final RouteTransaction after;
  final List<String> removedSiNumbers;
  final List<String> removedVoidedSiNumbers;

  const StrippedTransactionSummary({
    required this.routeId,
    required this.routeDate,
    required this.before,
    required this.after,
    required this.removedSiNumbers,
    required this.removedVoidedSiNumbers,
  });
}

class BookletTransferResult {
  final SalesmanSiBookletState updatedSourceState;
  final SalesmanSiBookletState? updatedTargetState;
  final SiBooklet? movedBooklet;
  final SiBooklet? cappedSourceBooklet;
  final String? removedSourceBookletId;
  final List<StrippedTransactionSummary> strippedTransactions;

  const BookletTransferResult({
    required this.updatedSourceState,
    this.updatedTargetState,
    this.movedBooklet,
    this.cappedSourceBooklet,
    this.removedSourceBookletId,
    this.strippedTransactions = const [],
  });
}

/// Specifies a physical voided sheet attached to [pageNo] (1-based) of a
/// transaction during Bulk SI Re-Sequencing.
class BulkVoidSpec {
  final String id;
  final int pageNo;
  final String? reason;
  final DateTime? voidedAt;
  final String? voidedBy;
  final String? voidedByRole;
  final String? voidedByName;

  const BulkVoidSpec({
    required this.id,
    required this.pageNo,
    this.reason,
    this.voidedAt,
    this.voidedBy,
    this.voidedByRole,
    this.voidedByName,
  });
}

class BulkSiTransactionRowPreview {
  final RouteTransaction before;
  final RouteTransaction after;
  final bool isSkipped;
  final bool hasChanged;

  const BulkSiTransactionRowPreview({
    required this.before,
    required this.after,
    required this.isSkipped,
    required this.hasChanged,
  });
}

class BulkSiPreviewResult {
  final List<BulkSiTransactionRowPreview> rows;
  final SalesmanSiBookletState updatedState;
  final int changedTransactionsCount;
  final int unassignedSlotsCount;
  final List<String> releasedSiNumbers;
  final int totalVoidsCount;

  const BulkSiPreviewResult({
    required this.rows,
    required this.updatedState,
    required this.changedTransactionsCount,
    required this.unassignedSlotsCount,
    required this.releasedSiNumbers,
    required this.totalVoidsCount,
  });
}

class _ParsedSiToken {
  final String formatted;
  final int numeric;

  const _ParsedSiToken(this.formatted, this.numeric);
}

/// Pure, deterministic business logic for SI booklet range validation,
/// chronological allocation, voiding/un-voiding cascades, and summary formatting.
class SiSeriesEngine {
  static const int maxPagesPerBooklet = 100000;
  static final RegExp _digitsOnly = RegExp(r'^\d+$');

  /// Validates raw text inputs from encoder ("0001001" .. "0001050").
  /// Throws [FormatException] with a user-friendly message when invalid.
  static ParsedBookletRange parseBookletInput(String startRaw, String endRaw) {
    final s = startRaw.trim();
    final e = endRaw.trim();
    if (s.isEmpty || e.isEmpty) {
      throw const FormatException('Please enter both first page and last page.');
    }
    if (!_digitsOnly.hasMatch(s) || !_digitsOnly.hasMatch(e)) {
      throw const FormatException(
        'SI series numbers must contain digits only (0–9).',
      );
    }
    final start = int.tryParse(s);
    final end = int.tryParse(e);
    if (start == null || end == null || start < 0 || end < 0) {
      throw const FormatException('Invalid SI series number.');
    }
    if (end < start) {
      throw const FormatException(
        'Last page number must be greater than or equal to first page number.',
      );
    }
    final count = end - start + 1;
    if (count > maxPagesPerBooklet) {
      throw const FormatException(
        'A single booklet cannot exceed $maxPagesPerBooklet pages.',
      );
    }
    final preserveWidth = (s.startsWith('0') || e.startsWith('0'))
        ? (s.length >= e.length ? s.length : e.length)
        : 0;
    return ParsedBookletRange(
      startNumber: start,
      endNumber: end,
      padWidth: preserveWidth,
    );
  }

  /// Formats a transaction's per-page SI series into compact summary notation:
  /// - Single page: `123456`
  /// - Contiguous within same prefix (last 3 digits differ): `123456-461`
  /// - Contiguous crossing thousand/prefix boundary: `123998-124002`
  /// - Split by void or booklet jump: `123456-458,123460-461`
  static String formatSeriesSummary(List<String?> pageSiNumbers) {
    final tokens = <_ParsedSiToken>[];
    for (final raw in pageSiNumbers) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) continue;
      final numeric = int.tryParse(trimmed);
      if (numeric == null) continue;
      tokens.add(_ParsedSiToken(trimmed, numeric));
    }
    if (tokens.isEmpty) return '';

    final segments = <String>[];
    var runStart = tokens.first;
    var runPrev = tokens.first;

    void flushRun() {
      if (runStart.numeric == runPrev.numeric) {
        segments.add(runStart.formatted);
        return;
      }
      final a = runStart.formatted;
      final b = runPrev.formatted;
      final canShortenToLast3 = a.length >= 4 &&
          a.length == b.length &&
          a.substring(0, a.length - 3) == b.substring(0, b.length - 3);
      if (canShortenToLast3) {
        segments.add('$a-${b.substring(b.length - 3)}');
      } else {
        segments.add('$a-$b');
      }
    }

    for (var i = 1; i < tokens.length; i++) {
      final current = tokens[i];
      if (current.numeric == runPrev.numeric + 1) {
        runPrev = current;
      } else {
        flushRun();
        runStart = current;
        runPrev = current;
      }
    }
    flushRun();

    return segments.join(',');
  }

  /// Formats voided SI numbers on a transaction (sorted ascending, comma-separated).
  static String formatVoidedSummary(List<SiVoidEntry> voidedEntries) {
    if (voidedEntries.isEmpty) return '';
    final sorted = List<SiVoidEntry>.from(voidedEntries)
      ..sort((a, b) => a.numericValue.compareTo(b.numericValue));
    return sorted
        .map((e) => e.siNumber.trim())
        .where((s) => s.isNotEmpty)
        .join(',');
  }

  /// Finds which booklet contains [numericValue], if any.
  static SiBooklet? findBookletContaining(
    SalesmanSiBookletState state,
    int numericValue,
  ) {
    for (final b in state.sortedBooklets) {
      if (b.containsNumber(numericValue)) return b;
    }
    return null;
  }

  /// Allocates [pageCount] sequential SI numbers from the salesman's booklets
  /// ordered ascending by `startNumber`, seamlessly spanning across booklets.
  /// If booklets run out mid-allocation, trailing slots are `null` (non-blocking).
  static SiAllocationResult allocatePages(
    SalesmanSiBookletState state,
    int pageCount, {
    DateTime? now,
  }) {
    if (pageCount <= 0) {
      return SiAllocationResult(
        updatedState: state,
        pageSiNumbers: const [],
        exhausted: false,
      );
    }

    final timestamp = now ?? DateTime.now();
    final updatedBooklets = state.sortedBooklets
        .map((b) => b.copyWith())
        .toList();
    final assigned = <String?>[];
    var exhausted = false;

    for (var i = 0; i < pageCount; i++) {
      String? picked;
      for (var bi = 0; bi < updatedBooklets.length; bi++) {
        final b = updatedBooklets[bi];
        if (b.canAutoAllocate) {
          picked = b.formatValue(b.nextNumber);
          updatedBooklets[bi] = b.copyWith(
            nextNumber: b.nextNumber + 1,
            updatedAt: timestamp,
          );
          break;
        }
      }
      if (picked == null) {
        exhausted = true;
      }
      assigned.add(picked);
    }

    final changed = assigned.any((s) => s != null);
    final updatedState = changed
        ? state.copyWith(
            booklets: updatedBooklets,
            updatedAt: timestamp,
            hasPendingSync: true,
          )
        : state;

    return SiAllocationResult(
      updatedState: updatedState,
      pageSiNumbers: assigned,
      exhausted: exhausted,
    );
  }

  /// Salesman live void: marks [pageNo] (1-based) on [transaction] as void,
  /// shifts [pageNo..pageCount] forward by 1, and pulls 1 new SI number from
  /// [state] for the last page of [transaction].
  static SalesmanVoidResult voidPageOnTransaction({
    required SalesmanSiBookletState state,
    required RouteTransaction transaction,
    required int pageNo,
    String? reason,
    String? voidedBy,
    String? voidedByName,
    String voidedByRole = 'salesman',
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final pageIndex = pageNo - 1;
    final currentPages = _normalizedPageList(transaction);

    if (pageIndex < 0 || pageIndex >= currentPages.length) {
      throw ArgumentError('Invalid page number $pageNo.');
    }

    final targetSi = currentPages[pageIndex]?.trim();
    if (targetSi == null || targetSi.isEmpty) {
      throw StateError('Page $pageNo does not have an assigned SI number.');
    }

    final targetNumeric = int.tryParse(targetSi) ?? 0;
    final matchedBooklet = findBookletContaining(state, targetNumeric);

    final voidEntry = SiVoidEntry(
      siNumber: targetSi,
      numericValue: targetNumeric,
      bookletId: matchedBooklet?.id,
      pageNo: pageNo,
      transactionId: transaction.transactionId,
      invoiceCode: transaction.invoiceCode,
      reason: reason?.trim().isEmpty == true ? null : reason?.trim(),
      voidedAt: timestamp,
      voidedBy: voidedBy,
      voidedByRole: voidedByRole,
      voidedByName: voidedByName,
    );

    // Pull 1 replacement SI number from the booklet pool for the tail slot.
    final nextAlloc = allocatePages(state, 1, now: timestamp);
    final tailReplacement = nextAlloc.pageSiNumbers.isNotEmpty
        ? nextAlloc.pageSiNumbers.first
        : null;

    final shiftedPages = List<String?>.from(currentPages);
    for (var i = pageIndex; i < shiftedPages.length - 1; i++) {
      shiftedPages[i] = shiftedPages[i + 1];
    }
    shiftedPages[shiftedPages.length - 1] = tailReplacement;

    final updatedVoids = [...transaction.voidedSiEntries, voidEntry]
      ..sort((a, b) => a.numericValue.compareTo(b.numericValue));

    final updatedTx = transaction.copyWith(
      pageSiNumbers: shiftedPages,
      voidedSiEntries: updatedVoids,
      siRevision: transaction.siRevision + 1,
      needsRemoteUpdate: transaction.isUploaded ? true : transaction.needsRemoteUpdate,
    );

    final updatedState = nextAlloc.updatedState.copyWith(
      recentVoids: [...nextAlloc.updatedState.recentVoids, voidEntry],
      updatedAt: timestamp,
      hasPendingSync: true,
    );

    return SalesmanVoidResult(
      updatedState: updatedState,
      updatedTransaction: updatedTx,
      voidedEntry: voidEntry,
      exhausted: nextAlloc.exhausted,
    );
  }

  /// Sorts transactions chronologically for cascade operations using their
  /// assigned SI order first (clock-skew proof), falling back to `capturedAt`.
  static List<RouteTransaction> sortTransactionsChronologically(
    List<RouteTransaction> transactions,
  ) {
    final copy = List<RouteTransaction>.from(transactions);
    copy.sort((a, b) {
      final aNum = a.firstAssignedSiNumeric;
      final bNum = b.firstAssignedSiNumeric;
      if (aNum != null && bNum != null && aNum != bNum) {
        return aNum.compareTo(bNum);
      }
      final timeCmp = a.capturedAt.compareTo(b.capturedAt);
      if (timeCmp != 0) return timeCmp;
      return a.transactionId.compareTo(b.transactionId);
    });
    return copy;
  }

  /// Builds a preview (and final mutated objects) for an Encoder/Superuser void
  /// that cascades chronologically across [scopedTransactions].
  static EncoderCascadePreview previewEncoderVoidCascade({
    required SalesmanSiBookletState state,
    required List<RouteTransaction> scopedTransactions,
    required String targetTransactionId,
    required int targetPageNo,
    String? reason,
    String? voidedBy,
    String? voidedByName,
    String voidedByRole = 'encoder',
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final ordered = sortTransactionsChronologically(scopedTransactions);

    final targetTxIdx = ordered.indexWhere(
      (t) => t.transactionId == targetTransactionId,
    );
    if (targetTxIdx < 0) {
      throw StateError('Target transaction not found in scope.');
    }

    final targetTx = ordered[targetTxIdx];
    final targetPages = _normalizedPageList(targetTx);
    final pageIdx = targetPageNo - 1;
    if (pageIdx < 0 || pageIdx >= targetPages.length) {
      throw ArgumentError('Invalid page number $targetPageNo.');
    }

    final targetSi = targetPages[pageIdx]?.trim();
    if (targetSi == null || targetSi.isEmpty) {
      throw StateError('Page $targetPageNo has no SI number to void.');
    }

    final targetNumeric = int.tryParse(targetSi) ?? 0;
    final matchedBooklet = findBookletContaining(state, targetNumeric);

    final voidEntry = SiVoidEntry(
      siNumber: targetSi,
      numericValue: targetNumeric,
      bookletId: matchedBooklet?.id,
      pageNo: targetPageNo,
      transactionId: targetTx.transactionId,
      invoiceCode: targetTx.invoiceCode,
      reason: reason?.trim().isEmpty == true ? null : reason?.trim(),
      voidedAt: timestamp,
      voidedBy: voidedBy,
      voidedByRole: voidedByRole,
      voidedByName: voidedByName,
    );

    // Gather every slot starting from (targetTxIdx, pageIdx) through the end
    // of all numbered transactions in scope.
    final slots = <({int txIdx, int slotIdx, String? currentSi})>[];
    for (var ti = targetTxIdx; ti < ordered.length; ti++) {
      final tx = ordered[ti];
      // Skip completely unnumbered transactions after the target so we don't
      // accidentally number unrelated historical/unassigned rows.
      if (ti > targetTxIdx && !tx.hasAnySiAssigned) continue;
      final pages = _normalizedPageList(tx);
      final startSlot = ti == targetTxIdx ? pageIdx : 0;
      for (var si = startSlot; si < pages.length; si++) {
        slots.add((txIdx: ti, slotIdx: si, currentSi: pages[si]));
      }
    }

    // Pull 1 replacement SI number from the booklet pool for the final tail slot.
    final tailAlloc = allocatePages(state, 1, now: timestamp);
    final tailReplacement = tailAlloc.pageSiNumbers.isNotEmpty
        ? tailAlloc.pageSiNumbers.first
        : null;

    // Shift all slots forward by 1.
    final newValues = <String?>[];
    for (var i = 0; i < slots.length - 1; i++) {
      newValues.add(slots[i + 1].currentSi);
    }
    newValues.add(tailReplacement);

    // Apply shifted values back to copies of affected transactions.
    final mutatedPagesByTxIdx = <int, List<String?>>{};
    var unassignedCount = 0;
    for (var i = 0; i < slots.length; i++) {
      final slot = slots[i];
      final list = mutatedPagesByTxIdx.putIfAbsent(
        slot.txIdx,
        () => _normalizedPageList(ordered[slot.txIdx]),
      );
      list[slot.slotIdx] = newValues[i];
      if (newValues[i] == null || newValues[i]!.isEmpty) {
        unassignedCount++;
      }
    }

    final diffs = <TransactionSiDiff>[];
    final affectedDates = <String>{};
    for (final entry in mutatedPagesByTxIdx.entries) {
      final before = ordered[entry.key];
      final updatedVoids = entry.key == targetTxIdx
          ? ([...before.voidedSiEntries, voidEntry]
            ..sort((a, b) => a.numericValue.compareTo(b.numericValue)))
          : before.voidedSiEntries;
      final after = before.copyWith(
        pageSiNumbers: entry.value,
        voidedSiEntries: updatedVoids,
        siRevision: before.siRevision + 1,
        siConflict: false,
      );
      diffs.add(TransactionSiDiff(before: before, after: after));
      affectedDates.add(before.routeDate);
    }

    final updatedState = tailAlloc.updatedState.copyWith(
      revision: state.revision + 1,
      recentVoids: [...tailAlloc.updatedState.recentVoids, voidEntry],
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    return EncoderCascadePreview(
      isUnvoid: false,
      targetVoidEntry: voidEntry,
      diffs: diffs,
      updatedState: updatedState,
      unassignedSlotsCount: unassignedCount,
      affectedDates: affectedDates,
    );
  }

  /// Builds a preview to **un-void** a mistakenly voided SI number on
  /// [targetTransactionId], restoring it chronologically and shifting subsequent
  /// slots back by 1 (and stepping the booklet pointer back if the freed tail
  /// sits at `nextNumber - 1`).
  static EncoderCascadePreview previewEncoderUnvoidCascade({
    required SalesmanSiBookletState state,
    required List<RouteTransaction> scopedTransactions,
    required String targetTransactionId,
    required String voidedSiNumber,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final ordered = sortTransactionsChronologically(scopedTransactions);

    final targetTxIdx = ordered.indexWhere(
      (t) => t.transactionId == targetTransactionId,
    );
    if (targetTxIdx < 0) {
      throw StateError('Target transaction not found in scope.');
    }

    final targetTx = ordered[targetTxIdx];
    final targetVoid = targetTx.voidedSiEntries.firstWhere(
      (v) => v.siNumber.trim() == voidedSiNumber.trim(),
      orElse: () => throw StateError(
        'Voided SI $voidedSiNumber not found on this transaction.',
      ),
    );

    // Find the insertion slot on targetTx: first page whose assigned numeric SI
    // is greater than targetVoid.numericValue (or fallback to targetVoid.pageNo - 1).
    final targetPages = _normalizedPageList(targetTx);
    var insertSlotIdx = -1;
    for (var i = 0; i < targetPages.length; i++) {
      final numVal = int.tryParse(targetPages[i]?.trim() ?? '');
      if (numVal != null && numVal > targetVoid.numericValue) {
        insertSlotIdx = i;
        break;
      }
    }
    if (insertSlotIdx < 0) {
      insertSlotIdx = (targetVoid.pageNo - 1).clamp(0, targetPages.length - 1);
    }

    final slots = <({int txIdx, int slotIdx, String? currentSi})>[];
    for (var ti = targetTxIdx; ti < ordered.length; ti++) {
      final tx = ordered[ti];
      if (ti > targetTxIdx && !tx.hasAnySiAssigned) continue;
      final pages = _normalizedPageList(tx);
      final startSlot = ti == targetTxIdx ? insertSlotIdx : 0;
      for (var si = startSlot; si < pages.length; si++) {
        slots.add((txIdx: ti, slotIdx: si, currentSi: pages[si]));
      }
    }

    if (slots.isEmpty) {
      throw StateError('No pages available to restore.');
    }

    final freedTailSi = slots.last.currentSi;
    final newValues = <String?>[targetVoid.siNumber];
    for (var i = 0; i < slots.length - 1; i++) {
      newValues.add(slots[i].currentSi);
    }

    final mutatedPagesByTxIdx = <int, List<String?>>{};
    var unassignedCount = 0;
    for (var i = 0; i < slots.length; i++) {
      final slot = slots[i];
      final list = mutatedPagesByTxIdx.putIfAbsent(
        slot.txIdx,
        () => _normalizedPageList(ordered[slot.txIdx]),
      );
      list[slot.slotIdx] = newValues[i];
      if (newValues[i] == null || newValues[i]!.isEmpty) {
        unassignedCount++;
      }
    }

    final diffs = <TransactionSiDiff>[];
    final affectedDates = <String>{};
    for (final entry in mutatedPagesByTxIdx.entries) {
      final before = ordered[entry.key];
      final updatedVoids = entry.key == targetTxIdx
          ? before.voidedSiEntries
              .where((v) => v.siNumber.trim() != targetVoid.siNumber.trim())
              .toList()
          : before.voidedSiEntries;
      final after = before.copyWith(
        pageSiNumbers: entry.value,
        voidedSiEntries: updatedVoids,
        siRevision: before.siRevision + 1,
        siConflict: false,
      );
      diffs.add(TransactionSiDiff(before: before, after: after));
      affectedDates.add(before.routeDate);
    }

    // Reclaim the freed tail SI number back into its booklet if it sits right
    // at `nextNumber - 1` (so the salesman's next invoice reuses it seamlessly).
    final updatedBooklets = state.sortedBooklets
        .map((b) => b.copyWith())
        .toList();
    final freedNumeric = int.tryParse(freedTailSi?.trim() ?? '');
    if (freedNumeric != null) {
      for (var bi = 0; bi < updatedBooklets.length; bi++) {
        final b = updatedBooklets[bi];
        if (b.containsNumber(freedNumeric) &&
            b.nextNumber == freedNumeric + 1) {
          updatedBooklets[bi] = b.copyWith(
            nextNumber: freedNumeric,
            updatedAt: timestamp,
          );
          break;
        }
      }
    }

    final updatedRecentVoids = state.recentVoids
        .where(
          (v) =>
              !(v.siNumber.trim() == targetVoid.siNumber.trim() &&
                  v.transactionId == targetTransactionId),
        )
        .toList();

    final updatedState = state.copyWith(
      revision: state.revision + 1,
      booklets: updatedBooklets,
      recentVoids: updatedRecentVoids,
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    return EncoderCascadePreview(
      isUnvoid: true,
      targetVoidEntry: targetVoid,
      diffs: diffs,
      updatedState: updatedState,
      unassignedSlotsCount: unassignedCount,
      affectedDates: affectedDates,
    );
  }

  /// Returns all selectable SI numbers across [state]'s booklets for manually
  /// adjusting [targetTransaction]:
  /// - Mid-sequence `releasedNumbers` on every booklet
  /// - Upcoming unused numbers `nextNumber..endNumber` on every booklet (capped
  ///   per booklet at [maxUpcomingPerBooklet] for UI dropdown performance)
  /// - Plus [targetTransaction]'s own currently assigned SI numbers
  /// Excludes any SI number used by another transaction in [allSalesmanTransactions]
  /// or marked void in any transaction / `state.recentVoids`.
  static List<AvailableSiOption> getAvailableSiOptions({
    required SalesmanSiBookletState state,
    required RouteTransaction targetTransaction,
    required List<RouteTransaction> allSalesmanTransactions,
    int maxUpcomingPerBooklet = 250,
  }) {
    final blockedNumerics = _collectBlockedNumerics(
      state: state,
      allSalesmanTransactions: allSalesmanTransactions,
      excludeTransactionId: targetTransaction.transactionId,
    );

    final targetCurrentNumerics = <int>{};
    for (final raw in targetTransaction.pageSiNumbers) {
      final n = int.tryParse(raw?.trim() ?? '');
      if (n != null) targetCurrentNumerics.add(n);
    }

    final optionsByNumeric = <int, AvailableSiOption>{};

    for (final b in state.sortedBooklets) {
      // 1. Released gaps on this booklet
      for (final n in b.releasedNumbers) {
        if (blockedNumerics.contains(n)) continue;
        optionsByNumeric[n] = AvailableSiOption(
          numeric: n,
          formatted: b.formatValue(n),
          bookletId: b.id,
          bookletRangeLabel: b.rangeLabel,
          isReleasedGap: true,
          isCurrentlyAssignedToTarget: targetCurrentNumerics.contains(n),
          isFromRetrievedBooklet: b.isRetrieved,
        );
      }

      // 2. Target transaction's own currently assigned SIs that belong to this booklet
      for (final n in targetCurrentNumerics) {
        if (!b.containsNumber(n) || blockedNumerics.contains(n)) continue;
        optionsByNumeric.putIfAbsent(
          n,
          () => AvailableSiOption(
            numeric: n,
            formatted: b.formatValue(n),
            bookletId: b.id,
            bookletRangeLabel: b.rangeLabel,
            isReleasedGap: false,
            isCurrentlyAssignedToTarget: true,
            isFromRetrievedBooklet: b.isRetrieved,
          ),
        );
      }

      // 3. Upcoming unallocated numbers in this booklet
      if (!b.isExhausted) {
        var added = 0;
        for (var n = b.nextNumber;
            n <= b.endNumber && added < maxUpcomingPerBooklet;
            n++) {
          if (blockedNumerics.contains(n)) continue;
          optionsByNumeric.putIfAbsent(
            n,
            () => AvailableSiOption(
              numeric: n,
              formatted: b.formatValue(n),
              bookletId: b.id,
              bookletRangeLabel: b.rangeLabel,
              isReleasedGap: false,
              isCurrentlyAssignedToTarget: targetCurrentNumerics.contains(n),
              isFromRetrievedBooklet: b.isRetrieved,
            ),
          );
          added++;
        }
      }
    }

    final list = optionsByNumeric.values.toList()
      ..sort((a, b) => a.numeric.compareTo(b.numeric));
    return list;
  }

  /// Encoder / Superuser overwrite: strips all assigned SI numbers from
  /// [transaction] WITHOUT cascading to other transactions, keeps existing
  /// `voidedSiEntries` intact, clears `siConflict`, and releases the removed
  /// SI numbers back into their owning booklet(s).
  ///
  /// Tail numbers (`nextNumber - 1` on non-retrieved booklets) roll `nextNumber`
  /// back so the salesman's next invoice reuses them automatically; mid-sequence
  /// numbers are recorded in `releasedNumbers` for manual assignment.
  static EncoderSiOverwriteResult removeSiFromTransaction({
    required SalesmanSiBookletState state,
    required RouteTransaction transaction,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final currentPages = _normalizedPageList(transaction);
    final removedFormatted = <String>[];
    final removedNumerics = <int>[];

    for (final raw in currentPages) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) continue;
      removedFormatted.add(trimmed);
      final n = int.tryParse(trimmed);
      if (n != null) removedNumerics.add(n);
    }

    if (removedFormatted.isEmpty) {
      throw StateError('This transaction has no assigned SI numbers to remove.');
    }

    final updatedBooklets = _releaseNumericsToBooklets(
      state.sortedBooklets,
      removedNumerics,
      timestamp: timestamp,
    );

    final clearedPages = List<String?>.filled(currentPages.length, null);
    final updatedTx = transaction.copyWith(
      pageSiNumbers: clearedPages,
      siRevision: transaction.siRevision + 1,
      siConflict: false,
    );

    final updatedState = state.copyWith(
      revision: state.revision + 1,
      booklets: updatedBooklets,
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    return EncoderSiOverwriteResult(
      updatedTransaction: updatedTx,
      updatedState: updatedState,
      releasedSiNumbers: removedFormatted,
      assignedSiNumbers: const [],
    );
  }

  /// Encoder / Superuser overwrite: manually assigns [newPageSiNumbers] to
  /// [transaction] based on the salesman's available booklets.
  ///
  /// - Validates no duplicates, no voided/colliding SIs, and every SI belongs to
  ///   one of the salesman's booklets.
  /// - Releases any replaced SI numbers back to their booklets (rolling back
  ///   `nextNumber` at tail or adding to `releasedNumbers` mid-sequence).
  /// - Consumes newly picked SI numbers (removing from `releasedNumbers` or
  ///   advancing `nextNumber` while storing any skipped gaps in `releasedNumbers`).
  static EncoderSiOverwriteResult adjustTransactionSiManually({
    required SalesmanSiBookletState state,
    required RouteTransaction transaction,
    required List<String?> newPageSiNumbers,
    required List<RouteTransaction> allSalesmanTransactions,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final currentPages = _normalizedPageList(transaction);
    if (newPageSiNumbers.length != currentPages.length) {
      throw ArgumentError(
        'Expected ${currentPages.length} page SI slot(s), got ${newPageSiNumbers.length}.',
      );
    }

    final blockedNumerics = _collectBlockedNumerics(
      state: state,
      allSalesmanTransactions: allSalesmanTransactions,
      excludeTransactionId: transaction.transactionId,
    );

    final normalizedNewPages = <String?>[];
    final newNumericsSet = <int>{};
    final newNumericsOrdered = <int>[];

    for (var i = 0; i < newPageSiNumbers.length; i++) {
      final raw = newPageSiNumbers[i]?.trim() ?? '';
      if (raw.isEmpty) {
        normalizedNewPages.add(null);
        continue;
      }
      if (!_digitsOnly.hasMatch(raw)) {
        throw FormatException('Page ${i + 1}: SI number "$raw" must contain digits only.');
      }
      final numVal = int.tryParse(raw);
      if (numVal == null) {
        throw FormatException('Page ${i + 1}: Invalid SI number "$raw".');
      }
      if (!newNumericsSet.add(numVal)) {
        throw StateError('Duplicate SI number "$raw" selected across multiple pages.');
      }
      final booklet = findBookletContaining(state, numVal);
      if (booklet == null) {
        throw StateError(
          'SI number "$raw" does not belong to any booklet assigned to this salesman.',
        );
      }
      if (blockedNumerics.contains(numVal)) {
        throw StateError(
          'SI number "${booklet.formatValue(numVal)}" is already used or voided.',
        );
      }
      normalizedNewPages.add(booklet.formatValue(numVal));
      newNumericsOrdered.add(numVal);
    }

    final oldNumericsSet = <int>{};
    final oldFormattedByNumeric = <int, String>{};
    for (final raw in currentPages) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) continue;
      final n = int.tryParse(trimmed);
      if (n != null) {
        oldNumericsSet.add(n);
        oldFormattedByNumeric[n] = trimmed;
      }
    }

    final toRelease = oldNumericsSet.difference(newNumericsSet).toList()..sort();
    final toConsume = newNumericsOrdered.where((n) => !oldNumericsSet.contains(n)).toList()
      ..sort();

    // 1. Consume newly picked numbers from their booklets.
    var updatedBooklets = state.sortedBooklets.map((b) => b.copyWith()).toList();
    for (final numVal in toConsume) {
      final bi = updatedBooklets.indexWhere((b) => b.containsNumber(numVal));
      if (bi < 0) continue;
      final b = updatedBooklets[bi];
      final releasedSet = b.releasedNumbers.toSet();

      if (releasedSet.remove(numVal)) {
        updatedBooklets[bi] = b.copyWith(
          releasedNumbers: releasedSet.toList()..sort(),
          updatedAt: timestamp,
        );
      } else if (numVal >= b.nextNumber) {
        // Record any skipped numbers between `b.nextNumber` and `numVal - 1`
        // as released gaps so they remain available for manual assignment.
        for (var gap = b.nextNumber; gap < numVal; gap++) {
          if (!blockedNumerics.contains(gap) && !newNumericsSet.contains(gap)) {
            releasedSet.add(gap);
          }
        }
        updatedBooklets[bi] = b.copyWith(
          nextNumber: numVal + 1,
          releasedNumbers: releasedSet.toList()..sort(),
          updatedAt: timestamp,
        );
      }
    }

    // 2. Release replaced numbers back to their booklets (with tail compaction).
    if (toRelease.isNotEmpty) {
      updatedBooklets = _releaseNumericsToBooklets(
        updatedBooklets,
        toRelease,
        timestamp: timestamp,
      );
    }

    final updatedTx = transaction.copyWith(
      pageSiNumbers: normalizedNewPages,
      siRevision: transaction.siRevision + 1,
      siConflict: false,
    );

    final updatedState = state.copyWith(
      revision: state.revision + 1,
      booklets: updatedBooklets,
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    final releasedStrings = toRelease
        .map((n) => oldFormattedByNumeric[n] ?? n.toString())
        .toList();
    final assignedStrings = normalizedNewPages.whereType<String>().toList();

    return EncoderSiOverwriteResult(
      updatedTransaction: updatedTx,
      updatedState: updatedState,
      releasedSiNumbers: releasedStrings,
      assignedSiNumbers: assignedStrings,
    );
  }

  /// Salesman-side SI selection / change (from the front-layer SI Wheel):
  /// - Validates all picked SIs belong to active (non-retrieved) booklets of
  ///   this salesman (or were already assigned to [transaction]).
  /// - Releases any replaced SIs back into `releasedNumbers` / tail compaction
  ///   and records any forward-skipped numbers in `releasedNumbers`.
  /// - **Preserves `state.revision`** so Firestore's `isSafeSalesmanBookletUpdate()`
  ///   security rule allows the salesman to sync booklet progress directly.
  /// - Marks `updatedState.hasPendingSync = true` and sets
  ///   `updatedTransaction.needsRemoteUpdate = transaction.isUploaded`.
  static SalesmanSiAssignResult assignTransactionSiAsSalesman({
    required SalesmanSiBookletState state,
    required RouteTransaction transaction,
    required List<String?> newPageSiNumbers,
    required List<RouteTransaction> allSalesmanTransactions,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final existingOwnNumerics = <int>{};
    for (final raw in transaction.pageSiNumbers) {
      final n = int.tryParse(raw?.trim() ?? '');
      if (n != null) existingOwnNumerics.add(n);
    }

    // Ensure salesman does not newly pick from a physically retrieved booklet.
    for (final raw in newPageSiNumbers) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) continue;
      final n = int.tryParse(trimmed);
      if (n == null) continue;
      final booklet = findBookletContaining(state, n);
      if (booklet != null &&
          booklet.isRetrieved &&
          !existingOwnNumerics.contains(n)) {
        throw StateError(
          'SI number "${booklet.formatValue(n)}" belongs to a retrieved booklet and cannot be selected.',
        );
      }
    }

    final overwrite = adjustTransactionSiManually(
      state: state,
      transaction: transaction,
      newPageSiNumbers: newPageSiNumbers,
      allSalesmanTransactions: allSalesmanTransactions,
      now: timestamp,
    );

    final salesmanState = overwrite.updatedState.copyWith(
      revision: state.revision, // MUST match remote revision for salesman rules
      hasPendingSync: true,
      updatedAt: timestamp,
    );

    final salesmanTx = overwrite.updatedTransaction.copyWith(
      needsRemoteUpdate: transaction.isUploaded,
    );

    return SalesmanSiAssignResult(
      updatedState: salesmanState,
      updatedTransaction: salesmanTx,
      releasedSiNumbers: overwrite.releasedSiNumbers,
      assignedSiNumbers: overwrite.assignedSiNumbers,
    );
  }

  /// Computes a lightweight SI audit summary for Web Encoders/Admins/Superusers:
  /// - [missingSiTxIds]: invoices with 0 or incomplete page SI numbers
  /// - [conflictTxIds]: invoices marked `siConflict` or sharing a duplicate SI
  /// - [skippedGapGroups]: skipped/released unused SI numbers per booklet
  static EncoderSiAuditSummary computeEncoderSiAudit({
    required List<RouteTransaction> transactions,
    required SalesmanSiBookletState? bookletState,
  }) {
    final missingSiTxIds = <String>{};
    final conflictTxIds = <String>{};
    final txIdsBySi = <String, List<String>>{};

    for (final tx in transactions) {
      if (tx.hasMissingSiPages) {
        missingSiTxIds.add(tx.transactionId);
      }
      if (tx.siConflict) {
        conflictTxIds.add(tx.transactionId);
      }
      for (final raw in tx.pageSiNumbers) {
        final s = raw?.trim() ?? '';
        if (s.isEmpty) continue;
        final key = int.tryParse(s)?.toString() ?? s;
        txIdsBySi.putIfAbsent(key, () => <String>[]).add(tx.transactionId);
      }
    }

    for (final ids in txIdsBySi.values) {
      if (ids.length > 1) {
        conflictTxIds.addAll(ids);
      }
    }

    final skippedGroups = <BookletSkippedGapGroup>[];
    if (bookletState != null && bookletState.hasBooklets) {
      final voidedNumerics = <int>{
        for (final v in bookletState.recentVoids)
          if (v.numericValue > 0) v.numericValue,
        for (final tx in transactions)
          for (final v in tx.voidedSiEntries)
            if (v.numericValue > 0) v.numericValue,
      };
      for (final b in bookletState.sortedBooklets) {
        final gaps = b.releasedNumbers
            .where((n) => !voidedNumerics.contains(n) && b.containsNumber(n))
            .toList()
          ..sort();
        if (gaps.isNotEmpty) {
          skippedGroups.add(
            BookletSkippedGapGroup(
              bookletId: b.id,
              rangeLabel: b.rangeLabel,
              skippedNumbers: gaps.map(b.formatValue).toList(),
            ),
          );
        }
      }
    }

    return EncoderSiAuditSummary(
      missingSiTxIds: missingSiTxIds,
      conflictTxIds: conflictTxIds,
      skippedGapGroups: skippedGroups,
    );
  }

  /// Records a physical **Retrieval Date** on [bookletId], closing its current
  /// open sub-range (auto-filled from `lastUsedNumber` or overridden via
  /// [customEndNumber]) and pausing live automatic allocation on that booklet
  /// until it is Re-Released.
  static SalesmanSiBookletState recordBookletRetrieval({
    required SalesmanSiBookletState state,
    required String bookletId,
    required DateTime retrievalDate,
    int? customEndNumber,
    bool noPagesUsedInCycle = false,
    String? actorUid,
    String? actorName,
    String? notes,
    required String newSubRangeId,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final normalizedRetrieval = DateTime(
      retrievalDate.year,
      retrievalDate.month,
      retrievalDate.day,
    );

    final booklets = state.sortedBooklets.map((b) => b.copyWith()).toList();
    final idx = booklets.indexWhere((b) => b.id == bookletId);
    if (idx < 0) {
      throw StateError('Booklet not found.');
    }

    final target = booklets[idx];
    if (target.isRetrieved) {
      throw StateError('This booklet is already marked as Retrieved.');
    }

    final existingSubRanges = List<SiBookletSubRange>.from(target.subRanges);
    final SiBookletSubRange openRange;
    if (existingSubRanges.isNotEmpty && existingSubRanges.last.isOpen) {
      openRange = existingSubRanges.removeLast();
    } else {
      // Backwards-compatible migration for legacy booklets created before sub-ranges.
      openRange = SiBookletSubRange(
        id: newSubRangeId,
        startNumber: target.startNumber,
        releasedDate: DateTime(
          target.createdAt.year,
          target.createdAt.month,
          target.createdAt.day,
        ),
        releasedBy: target.createdBy,
        releasedByName: target.createdByName,
      );
    }

    final releasedDay = DateTime(
      openRange.releasedDate.year,
      openRange.releasedDate.month,
      openRange.releasedDate.day,
    );
    if (normalizedRetrieval.isBefore(releasedDay)) {
      throw const FormatException(
        'Retrieval date cannot be earlier than the release date.',
      );
    }

    int? resolvedEnd;
    var updatedNext = target.nextNumber;
    if (noPagesUsedInCycle) {
      resolvedEnd = null;
    } else if (customEndNumber != null) {
      if (customEndNumber < openRange.startNumber ||
          customEndNumber > target.endNumber) {
        throw FormatException(
          'Ending SI number must be between ${target.formatValue(openRange.startNumber)} '
          'and ${target.endFormatted}.',
        );
      }
      resolvedEnd = customEndNumber;
      if (customEndNumber >= updatedNext) {
        updatedNext = customEndNumber + 1;
      }
    } else {
      final lastUsed = target.lastUsedNumber;
      if (lastUsed != null && lastUsed >= openRange.startNumber) {
        resolvedEnd = lastUsed.clamp(openRange.startNumber, target.endNumber);
      } else {
        resolvedEnd = null;
      }
    }

    final closedRange = openRange.copyWith(
      endNumber: resolvedEnd,
      clearEndNumber: resolvedEnd == null,
      retrievedDate: normalizedRetrieval,
      retrievedBy: actorUid,
      retrievedByName: actorName,
      notes: (notes != null && notes.trim().isNotEmpty) ? notes.trim() : openRange.notes,
    );
    existingSubRanges.add(closedRange);

    booklets[idx] = target.copyWith(
      nextNumber: updatedNext.clamp(target.startNumber, target.endNumber + 1),
      subRanges: existingSubRanges,
      updatedAt: timestamp,
    );

    return state.copyWith(
      revision: state.revision + 1,
      booklets: booklets,
      updatedAt: timestamp,
      hasPendingSync: false,
    );
  }

  /// Records a **Re-Release Date** on a retrieved booklet [bookletId] for the
  /// same salesman, opening a new sub-range starting at `booklet.nextNumber`
  /// and resuming live automatic allocation.
  static SalesmanSiBookletState recordBookletReRelease({
    required SalesmanSiBookletState state,
    required String bookletId,
    required DateTime reReleaseDate,
    String? actorUid,
    String? actorName,
    String? notes,
    required String newSubRangeId,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final normalizedReRelease = DateTime(
      reReleaseDate.year,
      reReleaseDate.month,
      reReleaseDate.day,
    );

    final booklets = state.sortedBooklets.map((b) => b.copyWith()).toList();
    final idx = booklets.indexWhere((b) => b.id == bookletId);
    if (idx < 0) {
      throw StateError('Booklet not found.');
    }

    final target = booklets[idx];
    if (target.isExhausted) {
      throw StateError('Cannot re-release an exhausted booklet.');
    }
    if (!target.isRetrieved) {
      throw StateError('This booklet is already released and active.');
    }

    final latestRetrieved = target.latestRetrievalDate;
    if (latestRetrieved != null) {
      final retrievedDay = DateTime(
        latestRetrieved.year,
        latestRetrieved.month,
        latestRetrieved.day,
      );
      if (normalizedReRelease.isBefore(retrievedDay)) {
        throw const FormatException(
          'Re-release date cannot be earlier than the last retrieval date.',
        );
      }
    }

    final newSubRange = SiBookletSubRange(
      id: newSubRangeId,
      startNumber: target.nextNumber,
      endNumber: null,
      releasedDate: normalizedReRelease,
      retrievedDate: null,
      releasedBy: actorUid,
      releasedByName: actorName,
      notes: (notes != null && notes.trim().isNotEmpty) ? notes.trim() : null,
    );

    booklets[idx] = target.copyWith(
      subRanges: [...target.subRanges, newSubRange],
      updatedAt: timestamp,
    );

    return state.copyWith(
      revision: state.revision + 1,
      booklets: booklets,
      updatedAt: timestamp,
      hasPendingSync: false,
    );
  }

  /// Sorts transactions strictly from **oldest to newest** (`capturedAt` asc,
  /// tie-breaking on `routeDate` and `transactionId`) for Bulk SI editing.
  static List<RouteTransaction> sortTransactionsOldestFirst(
    List<RouteTransaction> transactions,
  ) {
    final copy = List<RouteTransaction>.from(transactions);
    copy.sort((a, b) {
      final timeCmp = a.capturedAt.compareTo(b.capturedAt);
      if (timeCmp != 0) return timeCmp;
      final dateCmp = a.routeDate.compareTo(b.routeDate);
      if (dateCmp != 0) return dateCmp;
      return a.transactionId.compareTo(b.transactionId);
    });
    return copy;
  }

  /// Returns selectable starting SI options for a bulk re-sequence over
  /// [batchTransactions]: includes all SI numbers currently held/voided by
  /// [batchTransactions], all `releasedNumbers` gaps, and upcoming numbers
  /// `nextNumber..endNumber` across [state]'s booklets — excluding any SI used
  /// or voided by transactions *outside* [batchTransactions].
  static List<AvailableSiOption> getBulkStartingSiOptions({
    required SalesmanSiBookletState state,
    required List<RouteTransaction> batchTransactions,
    required List<RouteTransaction> allSalesmanTransactions,
    int maxUpcomingPerBooklet = 250,
  }) {
    final batchIds = batchTransactions.map((t) => t.transactionId).toSet();
    final blockedOutside = _collectBlockedOutsideBatch(
      state: state,
      allSalesmanTransactions: allSalesmanTransactions,
      batchTransactionIds: batchIds,
    );

    final batchCurrentNumerics = <int>{};
    for (final tx in batchTransactions) {
      for (final raw in tx.pageSiNumbers) {
        final n = int.tryParse(raw?.trim() ?? '');
        if (n != null) batchCurrentNumerics.add(n);
      }
      for (final v in tx.voidedSiEntries) {
        if (v.siNumber.trim().isNotEmpty) batchCurrentNumerics.add(v.numericValue);
      }
    }

    final optionsByNumeric = <int, AvailableSiOption>{};

    for (final b in state.sortedBooklets) {
      for (final n in b.releasedNumbers) {
        if (blockedOutside.contains(n)) continue;
        optionsByNumeric[n] = AvailableSiOption(
          numeric: n,
          formatted: b.formatValue(n),
          bookletId: b.id,
          bookletRangeLabel: b.rangeLabel,
          isReleasedGap: true,
          isCurrentlyAssignedToTarget: batchCurrentNumerics.contains(n),
          isFromRetrievedBooklet: b.isRetrieved,
        );
      }

      for (final n in batchCurrentNumerics) {
        if (!b.containsNumber(n) || blockedOutside.contains(n)) continue;
        optionsByNumeric.putIfAbsent(
          n,
          () => AvailableSiOption(
            numeric: n,
            formatted: b.formatValue(n),
            bookletId: b.id,
            bookletRangeLabel: b.rangeLabel,
            isReleasedGap: false,
            isCurrentlyAssignedToTarget: true,
            isFromRetrievedBooklet: b.isRetrieved,
          ),
        );
      }

      if (!b.isExhausted) {
        var added = 0;
        for (var n = b.nextNumber;
            n <= b.endNumber && added < maxUpcomingPerBooklet;
            n++) {
          if (blockedOutside.contains(n)) continue;
          optionsByNumeric.putIfAbsent(
            n,
            () => AvailableSiOption(
              numeric: n,
              formatted: b.formatValue(n),
              bookletId: b.id,
              bookletRangeLabel: b.rangeLabel,
              isReleasedGap: false,
              isCurrentlyAssignedToTarget: batchCurrentNumerics.contains(n),
              isFromRetrievedBooklet: b.isRetrieved,
            ),
          );
          added++;
        }
      }
    }

    final list = optionsByNumeric.values.toList()
      ..sort((a, b) => a.numeric.compareTo(b.numeric));
    return list;
  }

  /// Computes a complete live preview & mutated objects for **Bulk Edit SI**:
  /// - Sorts [batchTransactions] oldest → newest.
  /// - Starts sequential numbering at [startingSiNumeric] (if non-null) and
  ///   automatically flows through all included transactions across booklets,
  ///   skipping any SI blocked by transactions *outside* this batch.
  /// - Applies per-transaction [voidsByTransactionId] at the specified page(s),
  ///   consuming a voided SI sheet and automatically cascading all following
  ///   pages and transactions forward.
  /// - Reconciles booklet `nextNumber`, `releasedNumbers` (with tail compaction),
  ///   and `recentVoids` atomically.
  static BulkSiPreviewResult previewBulkReSequence({
    required SalesmanSiBookletState state,
    required List<RouteTransaction> batchTransactions,
    required List<RouteTransaction> allSalesmanTransactions,
    required int? startingSiNumeric,
    Set<String> skippedTransactionIds = const {},
    Map<String, List<BulkVoidSpec>> voidsByTransactionId = const {},
    String? actorUid,
    String? actorName,
    String actorRole = 'encoder',
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final ordered = sortTransactionsOldestFirst(batchTransactions);
    final batchIds = ordered.map((t) => t.transactionId).toSet();
    final blockedOutside = _collectBlockedOutsideBatch(
      state: state,
      allSalesmanTransactions: allSalesmanTransactions,
      batchTransactionIds: batchIds,
    );

    // Build ordered pool of candidate SI numbers starting at `startingSiNumeric`
    // across all booklets sorted by `startNumber`.
    final sortedBooklets = state.sortedBooklets;
    final availableQueue = <({int numeric, String formatted, String bookletId})>[];
    if (startingSiNumeric != null) {
      final startBooklet = findBookletContaining(state, startingSiNumeric);
      if (startBooklet == null) {
        throw StateError(
          'Starting SI $startingSiNumeric does not belong to any assigned booklet.',
        );
      }
      if (blockedOutside.contains(startingSiNumeric)) {
        throw StateError(
          'Starting SI ${startBooklet.formatValue(startingSiNumeric)} is already used or voided on another transaction outside this batch.',
        );
      }

      // Compute exact number of slots needed (pages + voids) so we only
      // materialize as many numbers from booklets as needed (safe even for large booklets).
      var slotsNeeded = 0;
      for (final tx in ordered) {
        if (skippedTransactionIds.contains(tx.transactionId)) continue;
        final pages = tx.pageCount > 0 ? tx.pageCount : 1;
        final voids = voidsByTransactionId[tx.transactionId]?.length ?? 0;
        slotsNeeded += pages + voids;
      }

      for (final b in sortedBooklets) {
        if (b.endNumber < startingSiNumeric) continue;
        final rangeStart =
            startingSiNumeric > b.startNumber ? startingSiNumeric : b.startNumber;
        for (var n = rangeStart;
            n <= b.endNumber && availableQueue.length < slotsNeeded;
            n++) {
          if (blockedOutside.contains(n)) continue;
          availableQueue.add((
            numeric: n,
            formatted: b.formatValue(n),
            bookletId: b.id,
          ));
        }
        if (availableQueue.length >= slotsNeeded) break;
      }
    }

    var queueCursor = 0;
    ({int numeric, String formatted, String bookletId})? pullNext() {
      if (queueCursor >= availableQueue.length) return null;
      return availableQueue[queueCursor++];
    }

    final rows = <BulkSiTransactionRowPreview>[];
    var changedCount = 0;
    var unassignedCount = 0;
    var totalVoids = 0;

    final oldBatchConsumed = <int>{};
    final oldFormattedByNumeric = <int, String>{};
    final newBatchConsumed = <int>{};
    final allNewBatchVoids = <SiVoidEntry>[];

    for (final tx in ordered) {
      final oldPages = _normalizedPageList(tx);
      for (final raw in oldPages) {
        final s = raw?.trim() ?? '';
        if (s.isEmpty) continue;
        final n = int.tryParse(s);
        if (n != null) {
          oldBatchConsumed.add(n);
          oldFormattedByNumeric[n] = s;
        }
      }
      for (final v in tx.voidedSiEntries) {
        if (v.siNumber.trim().isNotEmpty) {
          oldBatchConsumed.add(v.numericValue);
          oldFormattedByNumeric[v.numericValue] = v.siNumber.trim();
        }
      }

      final pageCount = tx.pageCount > 0 ? tx.pageCount : 1;
      final isSkipped = skippedTransactionIds.contains(tx.transactionId);

      final newPages = List<String?>.filled(pageCount, null);
      final newVoids = <SiVoidEntry>[];

      if (!isSkipped && startingSiNumeric != null) {
        final specs = List<BulkVoidSpec>.from(
          voidsByTransactionId[tx.transactionId] ?? const [],
        );
        final consumedSpecIds = <String>{};

        for (var pageNo = 1; pageNo <= pageCount; pageNo++) {
          for (final spec in specs) {
            if (spec.pageNo == pageNo && consumedSpecIds.add(spec.id)) {
              final vSlot = pullNext();
              if (vSlot != null) {
                newBatchConsumed.add(vSlot.numeric);
                newVoids.add(
                  SiVoidEntry(
                    siNumber: vSlot.formatted,
                    numericValue: vSlot.numeric,
                    bookletId: vSlot.bookletId,
                    pageNo: pageNo,
                    transactionId: tx.transactionId,
                    invoiceCode: tx.invoiceCode,
                    reason: spec.reason?.trim().isEmpty == true
                        ? null
                        : spec.reason?.trim(),
                    voidedAt: spec.voidedAt ?? timestamp,
                    voidedBy: spec.voidedBy ?? actorUid,
                    voidedByRole: spec.voidedByRole ?? actorRole,
                    voidedByName: spec.voidedByName ?? actorName,
                  ),
                );
              }
            }
          }

          final pSlot = pullNext();
          if (pSlot != null) {
            newBatchConsumed.add(pSlot.numeric);
            newPages[pageNo - 1] = pSlot.formatted;
          } else {
            newPages[pageNo - 1] = null;
            unassignedCount++;
          }
        }

        // Any remaining void specs whose pageNo exceeded pageCount
        for (final spec in specs) {
          if (consumedSpecIds.add(spec.id)) {
            final vSlot = pullNext();
            if (vSlot != null) {
              newBatchConsumed.add(vSlot.numeric);
              newVoids.add(
                SiVoidEntry(
                  siNumber: vSlot.formatted,
                  numericValue: vSlot.numeric,
                  bookletId: vSlot.bookletId,
                  pageNo: spec.pageNo.clamp(1, pageCount),
                  transactionId: tx.transactionId,
                  invoiceCode: tx.invoiceCode,
                  reason: spec.reason?.trim().isEmpty == true
                      ? null
                      : spec.reason?.trim(),
                  voidedAt: spec.voidedAt ?? timestamp,
                  voidedBy: spec.voidedBy ?? actorUid,
                  voidedByRole: spec.voidedByRole ?? actorRole,
                  voidedByName: spec.voidedByName ?? actorName,
                ),
              );
            }
          }
        }
      } else if (!isSkipped && startingSiNumeric == null) {
        unassignedCount += pageCount;
      }

      newVoids.sort((a, b) => a.numericValue.compareTo(b.numericValue));
      totalVoids += newVoids.length;
      allNewBatchVoids.addAll(newVoids);

      final changed = !_nullableStringListEquals(oldPages, newPages) ||
          !_voidListEquals(tx.voidedSiEntries, newVoids) ||
          tx.siConflict;

      final afterTx = changed
          ? tx.copyWith(
              pageSiNumbers: newPages,
              voidedSiEntries: newVoids,
              siRevision: tx.siRevision + 1,
              siConflict: false,
            )
          : tx;

      if (changed) changedCount++;
      rows.add(
        BulkSiTransactionRowPreview(
          before: tx,
          after: afterTx,
          isSkipped: isSkipped,
          hasChanged: changed,
        ),
      );
    }

    // Reconcile booklet pointers & releasedNumbers cleanly.
    final toRelease = oldBatchConsumed.difference(newBatchConsumed).toList()
      ..sort();
    final toConsume = newBatchConsumed.difference(oldBatchConsumed).toList()
      ..sort();

    var updatedBooklets = sortedBooklets.map((b) => b.copyWith()).toList();
    for (final numVal in toConsume) {
      final bi = updatedBooklets.indexWhere((b) => b.containsNumber(numVal));
      if (bi < 0) continue;
      final b = updatedBooklets[bi];
      final releasedSet = b.releasedNumbers.toSet();
      if (releasedSet.remove(numVal)) {
        updatedBooklets[bi] = b.copyWith(
          releasedNumbers: releasedSet.toList()..sort(),
          updatedAt: timestamp,
        );
      } else if (numVal >= b.nextNumber) {
        for (var gap = b.nextNumber; gap < numVal; gap++) {
          if (!blockedOutside.contains(gap) && !newBatchConsumed.contains(gap)) {
            releasedSet.add(gap);
          }
        }
        updatedBooklets[bi] = b.copyWith(
          nextNumber: numVal + 1,
          releasedNumbers: releasedSet.toList()..sort(),
          updatedAt: timestamp,
        );
      }
    }

    if (toRelease.isNotEmpty) {
      updatedBooklets = _releaseNumericsToBooklets(
        updatedBooklets,
        toRelease,
        timestamp: timestamp,
      );
    }

    // Replace recentVoids entries for transactions in this batch with the new voids.
    final retainedOutsideVoids = state.recentVoids
        .where((v) => v.transactionId == null || !batchIds.contains(v.transactionId))
        .toList();
    final mergedRecentVoids = [...retainedOutsideVoids, ...allNewBatchVoids]
      ..sort((a, b) => a.voidedAt.compareTo(b.voidedAt));

    final updatedState = state.copyWith(
      revision: state.revision + 1,
      booklets: updatedBooklets,
      recentVoids: mergedRecentVoids,
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    final releasedStrings = toRelease
        .map((n) => oldFormattedByNumeric[n] ?? n.toString())
        .toList();

    return BulkSiPreviewResult(
      rows: rows,
      updatedState: updatedState,
      changedTransactionsCount: changedCount,
      unassignedSlotsCount: unassignedCount,
      releasedSiNumbers: releasedStrings,
      totalVoidsCount: totalVoids,
    );
  }

  static Set<int> _collectBlockedOutsideBatch({
    required SalesmanSiBookletState state,
    required List<RouteTransaction> allSalesmanTransactions,
    required Set<String> batchTransactionIds,
  }) {
    final blocked = <int>{};
    for (final v in state.recentVoids) {
      if (v.transactionId != null && batchTransactionIds.contains(v.transactionId)) {
        continue;
      }
      if (v.siNumber.trim().isNotEmpty) blocked.add(v.numericValue);
    }
    for (final tx in allSalesmanTransactions) {
      if (batchTransactionIds.contains(tx.transactionId)) continue;
      for (final v in tx.voidedSiEntries) {
        if (v.siNumber.trim().isNotEmpty) blocked.add(v.numericValue);
      }
      for (final raw in tx.pageSiNumbers) {
        final n = int.tryParse(raw?.trim() ?? '');
        if (n != null) blocked.add(n);
      }
    }
    return blocked;
  }

  static bool _nullableStringListEquals(List<String?> a, List<String?> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if ((a[i]?.trim() ?? '') != (b[i]?.trim() ?? '')) return false;
    }
    return true;
  }

  static bool _voidListEquals(List<SiVoidEntry> a, List<SiVoidEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].siNumber.trim() != b[i].siNumber.trim() ||
          a[i].pageNo != b[i].pageNo ||
          (a[i].reason ?? '') != (b[i].reason ?? '')) {
        return false;
      }
    }
    return true;
  }

  static Set<int> _collectBlockedNumerics({
    required SalesmanSiBookletState state,
    required List<RouteTransaction> allSalesmanTransactions,
    required String excludeTransactionId,
  }) {
    final blocked = <int>{};
    for (final v in state.recentVoids) {
      if (v.numericValue > 0) blocked.add(v.numericValue);
    }
    for (final tx in allSalesmanTransactions) {
      for (final v in tx.voidedSiEntries) {
        if (v.numericValue > 0) blocked.add(v.numericValue);
      }
      if (tx.transactionId == excludeTransactionId) continue;
      for (final raw in tx.pageSiNumbers) {
        final n = int.tryParse(raw?.trim() ?? '');
        if (n != null) blocked.add(n);
      }
    }
    return blocked;
  }

  static List<SiBooklet> _releaseNumericsToBooklets(
    List<SiBooklet> booklets,
    List<int> numericsToRelease, {
    required DateTime timestamp,
  }) {
    final updated = booklets.map((b) => b.copyWith()).toList();
    for (var bi = 0; bi < updated.length; bi++) {
      final b = updated[bi];
      final matching = numericsToRelease
          .where((n) => b.containsNumber(n) && n < b.nextNumber)
          .toList();
      if (matching.isEmpty) continue;

      final releasedSet = b.releasedNumbers.toSet()..addAll(matching);
      var nextNum = b.nextNumber;

      // Only roll `nextNumber` back for contiguous tail numbers when the booklet
      // is NOT currently retrieved (so closed retrieval sub-ranges remain intact).
      if (!b.isRetrieved) {
        final activeStart = b.activeSubRange?.startNumber ?? b.startNumber;
        while (nextNum > activeStart && releasedSet.contains(nextNum - 1)) {
          releasedSet.remove(nextNum - 1);
          nextNum--;
        }
      }

      updated[bi] = b.copyWith(
        nextNumber: nextNum,
        releasedNumbers: releasedSet.toList()..sort(),
        updatedAt: timestamp,
      );
    }
    return updated;
  }

  /// Reconciles local salesman booklet state against remote Firestore state.
  /// - If encoder bumped `remote.revision > local.revision`, remote structure
  ///   and pointers win (`hasPendingSync = false`).
  /// - If `remote.revision == local.revision && local.hasPendingSync`, local
  ///   salesman wheel picks, skipped gaps (`releasedNumbers`), and Change-SI
  ///   pointer updates are authoritative and preserved for upload.
  /// - Otherwise, adopts remote pointers & released gaps cleanly (while keeping
  ///   any local-ahead pointer if `lb.nextNumber > rb.nextNumber`).
  static SalesmanSiBookletState reconcileBookletStates({
    required SalesmanSiBookletState local,
    required SalesmanSiBookletState remote,
  }) {
    if (remote.revision > local.revision) {
      return remote.copyWith(hasPendingSync: false);
    }

    final localById = {for (final b in local.booklets) b.id: b};
    final mergedBooklets = <SiBooklet>[];
    var localAhead = false;

    for (final rb in remote.sortedBooklets) {
      final lb = localById[rb.id];
      if (lb == null) {
        mergedBooklets.add(rb);
      } else if (local.hasPendingSync && local.revision == remote.revision) {
        final nextClamped = lb.nextNumber.clamp(rb.startNumber, rb.endNumber + 1);
        final validReleased = lb.releasedNumbers
            .where((n) => n >= rb.startNumber && n < nextClamped)
            .toSet()
            .toList()
          ..sort();
        if (nextClamped != rb.nextNumber ||
            validReleased.length != rb.releasedNumbers.length ||
            !validReleased.every(rb.releasedNumbers.contains)) {
          localAhead = true;
        }
        mergedBooklets.add(
          rb.copyWith(
            nextNumber: nextClamped,
            releasedNumbers: validReleased,
            updatedAt: lb.updatedAt ?? rb.updatedAt,
          ),
        );
      } else {
        final bestNext = lb.nextNumber > rb.nextNumber
            ? lb.nextNumber
            : rb.nextNumber;
        if (lb.nextNumber > rb.nextNumber) {
          localAhead = true;
        }
        mergedBooklets.add(
          rb.copyWith(
            nextNumber: bestNext.clamp(rb.startNumber, rb.endNumber + 1),
          ),
        );
      }
    }

    // Merge recentVoids uniquely by (siNumber, transactionId)
    final voidKeys = <String>{};
    final mergedVoids = <SiVoidEntry>[];
    for (final v in [...remote.recentVoids, ...local.recentVoids]) {
      final key = '${v.siNumber}|${v.transactionId ?? ''}';
      if (voidKeys.add(key)) {
        mergedVoids.add(v);
      }
    }
    mergedVoids.sort((a, b) => a.voidedAt.compareTo(b.voidedAt));

    return SalesmanSiBookletState(
      salesmanId: remote.salesmanId,
      companyId: remote.companyId ?? local.companyId,
      revision: remote.revision,
      booklets: mergedBooklets..sort((a, b) => a.startNumber.compareTo(b.startNumber)),
      recentVoids: mergedVoids.length > SalesmanSiBookletState.maxRecentVoids
          ? mergedVoids.sublist(
              mergedVoids.length - SalesmanSiBookletState.maxRecentVoids,
            )
          : mergedVoids,
      updatedAt: local.updatedAt.isAfter(remote.updatedAt)
          ? local.updatedAt
          : remote.updatedAt,
      hasPendingSync: local.hasPendingSync || localAhead,
    );
  }

  /// Checks whether any SI number on [candidate] collides with SI numbers
  /// already used or voided on [existingRemoteTransactions].
  static bool hasSiCollision(
    RouteTransaction candidate,
    List<RouteTransaction> existingRemoteTransactions,
  ) {
    final candidateNums = candidate.pageSiNumbers
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
    if (candidateNums.isEmpty) return false;

    for (final other in existingRemoteTransactions) {
      if (other.transactionId == candidate.transactionId) continue;
      for (final used in other.pageSiNumbers) {
        if (used != null && candidateNums.contains(used.trim())) {
          return true;
        }
      }
      for (final v in other.voidedSiEntries) {
        if (candidateNums.contains(v.siNumber.trim())) {
          return true;
        }
      }
    }
    return false;
  }

  /// Scans all [transactionsByRouteId] on a source salesman and produces a
  /// preview of every transaction whose `pageSiNumbers` or `voidedSiEntries`
  /// fall inside [booklet]'s numeric range (`startNumber..endNumber`).
  static List<StrippedTransactionSummary> previewBookletStrip({
    required SiBooklet booklet,
    required Map<String, List<RouteTransaction>> transactionsByRouteId,
  }) {
    final affected = <StrippedTransactionSummary>[];

    for (final entry in transactionsByRouteId.entries) {
      final routeId = entry.key;
      for (final tx in entry.value) {
        final currentPages = _normalizedPageList(tx);
        final updatedPages = List<String?>.from(currentPages);
        final removedSis = <String>[];
        var changed = false;

        for (var i = 0; i < currentPages.length; i++) {
          final raw = currentPages[i]?.trim() ?? '';
          if (raw.isEmpty) continue;
          final n = int.tryParse(raw);
          if (n != null && booklet.containsNumber(n)) {
            updatedPages[i] = null;
            removedSis.add(raw);
            changed = true;
          }
        }

        final retainedVoids = <SiVoidEntry>[];
        final removedVoids = <String>[];
        for (final v in tx.voidedSiEntries) {
          final matchesBooklet = (v.bookletId != null && v.bookletId == booklet.id) ||
              (v.numericValue > 0 && booklet.containsNumber(v.numericValue));
          if (matchesBooklet) {
            removedVoids.add(v.siNumber);
            changed = true;
          } else {
            retainedVoids.add(v);
          }
        }

        if (!changed) continue;

        final updatedTx = tx.copyWith(
          pageSiNumbers: updatedPages,
          voidedSiEntries: retainedVoids,
          siRevision: tx.siRevision + 1,
          siConflict: false,
        );
        affected.add(
          StrippedTransactionSummary(
            routeId: routeId,
            routeDate: tx.routeDate,
            before: tx,
            after: updatedTx,
            removedSiNumbers: removedSis,
            removedVoidedSiNumbers: removedVoids,
          ),
        );
      }
    }

    affected.sort((a, b) {
      final dateCmp = a.routeDate.compareTo(b.routeDate);
      if (dateCmp != 0) return dateCmp;
      return a.before.capturedAt.compareTo(b.before.capturedAt);
    });
    return affected;
  }

  /// Plans an atomic SI booklet transfer from [sourceState] to [targetState]
  /// supporting both:
  /// - [SiBookletTransferMode.fullReassign]: strips wrong SIs & voids from
  ///   affected source transactions and moves the entire reset booklet.
  /// - [SiBookletTransferMode.remainingHandoff]: keeps legitimately used pages
  ///   on the source salesman (capping their booklet at `nextNumber - 1`) and
  ///   moves only the remaining unused range (`nextNumber..endNumber`).
  static BookletTransferResult planBookletTransfer({
    required SalesmanSiBookletState sourceState,
    required SalesmanSiBookletState targetState,
    required String bookletId,
    required SiBookletTransferMode mode,
    required Map<String, List<RouteTransaction>> sourceTransactionsByRouteId,
    required String sourceSalesmanLabel,
    required String targetSalesmanLabel,
    required String newBookletId,
    required String newSubRangeId,
    DateTime? transferDate,
    String? actorUid,
    String? actorName,
    String? notes,
    DateTime? now,
  }) {
    if (sourceState.salesmanId == targetState.salesmanId) {
      throw StateError('Source and destination salesman must be different.');
    }
    final timestamp = now ?? DateTime.now();
    final effectiveTransferDate = transferDate ?? timestamp;
    final trimmedNotes = notes?.trim() ?? '';

    final sourceIdx = sourceState.booklets.indexWhere((b) => b.id == bookletId);
    if (sourceIdx < 0) {
      throw StateError('Selected booklet no longer exists on source salesman.');
    }
    final booklet = sourceState.booklets[sourceIdx];

    // If the booklet is completely unused (0 used pages, never advanced),
    // treat remainingHandoff identically to fullReassign so we don't leave a
    // meaningless 0-page stub on the source salesman.
    final effectiveMode =
        (mode == SiBookletTransferMode.remainingHandoff &&
                booklet.nextNumber <= booklet.startNumber &&
                booklet.usedPages == 0)
            ? SiBookletTransferMode.fullReassign
            : mode;

    if (effectiveMode == SiBookletTransferMode.fullReassign) {
      for (final tb in targetState.booklets) {
        if (tb.overlapsRange(booklet.startNumber, booklet.endNumber)) {
          throw StateError(
            'Range ${booklet.rangeLabel} overlaps with existing booklet '
            '${tb.rangeLabel} on $targetSalesmanLabel.',
          );
        }
      }

      final stripped = previewBookletStrip(
        booklet: booklet,
        transactionsByRouteId: sourceTransactionsByRouteId,
      );

      final updatedSourceBooklets =
          sourceState.booklets.where((b) => b.id != booklet.id).toList();
      final retainedSourceVoids = sourceState.recentVoids.where((v) {
        final match = (v.bookletId != null && v.bookletId == booklet.id) ||
            (v.numericValue > 0 && booklet.containsNumber(v.numericValue));
        return !match;
      }).toList();

      final updatedSourceState = sourceState.copyWith(
        revision: sourceState.revision + 1,
        booklets: updatedSourceBooklets,
        recentVoids: retainedSourceVoids,
        updatedAt: timestamp,
        hasPendingSync: false,
      );

      final handoffNote = trimmedNotes.isNotEmpty
          ? 'Reassigned from $sourceSalesmanLabel — $trimmedNotes'
          : 'Reassigned from $sourceSalesmanLabel';

      final movedBooklet = SiBooklet(
        id: newBookletId,
        startNumber: booklet.startNumber,
        endNumber: booklet.endNumber,
        padWidth: booklet.padWidth,
        nextNumber: booklet.startNumber,
        releasedNumbers: const [],
        subRanges: [
          SiBookletSubRange(
            id: newSubRangeId,
            startNumber: booklet.startNumber,
            releasedDate: effectiveTransferDate,
            releasedBy: actorUid,
            releasedByName: actorName,
            notes: handoffNote,
          ),
        ],
        createdAt: timestamp,
        createdBy: actorUid,
        createdByName: actorName,
        updatedAt: timestamp,
      );

      final updatedTargetState = targetState.copyWith(
        revision: targetState.revision + 1,
        booklets: [...targetState.booklets, movedBooklet]
          ..sort((a, b) => a.startNumber.compareTo(b.startNumber)),
        updatedAt: timestamp,
        hasPendingSync: false,
      );

      return BookletTransferResult(
        updatedSourceState: updatedSourceState,
        updatedTargetState: updatedTargetState,
        movedBooklet: movedBooklet,
        removedSourceBookletId: booklet.id,
        strippedTransactions: stripped,
      );
    }

    // Mode 2: Custody handoff of remaining unused pages (nextNumber..endNumber)
    if (booklet.isExhausted || booklet.nextNumber > booklet.endNumber) {
      throw StateError(
        'Booklet ${booklet.rangeLabel} has no remaining sequential pages left to hand off.',
      );
    }

    final splitEndForSource = booklet.nextNumber - 1;
    final newStartForTarget = booklet.nextNumber;
    final movedRangeLabel =
        '${formatSiNumber(newStartForTarget, booklet.padWidth)}–${booklet.endFormatted}';

    for (final tb in targetState.booklets) {
      if (tb.overlapsRange(newStartForTarget, booklet.endNumber)) {
        throw StateError(
          'Remaining range $movedRangeLabel overlaps with existing booklet '
          '${tb.rangeLabel} on $targetSalesmanLabel.',
        );
      }
    }

    final sourceHandoffNote = trimmedNotes.isNotEmpty
        ? 'Transferred remaining $movedRangeLabel to $targetSalesmanLabel — $trimmedNotes'
        : 'Transferred remaining $movedRangeLabel to $targetSalesmanLabel';
    final targetHandoffNote = trimmedNotes.isNotEmpty
        ? 'Transferred from $sourceSalesmanLabel (orig. ${booklet.rangeLabel}) — $trimmedNotes'
        : 'Transferred from $sourceSalesmanLabel (orig. ${booklet.rangeLabel})';

    final updatedSubRanges = List<SiBookletSubRange>.from(booklet.subRanges);
    if (updatedSubRanges.isEmpty) {
      updatedSubRanges.add(
        SiBookletSubRange(
          id: 'handoff_close_${booklet.id}',
          startNumber: booklet.startNumber,
          endNumber: splitEndForSource,
          releasedDate: booklet.createdAt,
          retrievedDate: effectiveTransferDate,
          releasedBy: booklet.createdBy,
          releasedByName: booklet.createdByName,
          retrievedBy: actorUid,
          retrievedByName: actorName,
          notes: sourceHandoffNote,
        ),
      );
    } else if (updatedSubRanges.last.isOpen) {
      final last = updatedSubRanges.last;
      updatedSubRanges[updatedSubRanges.length - 1] = last.copyWith(
        endNumber: splitEndForSource >= last.startNumber
            ? splitEndForSource
            : null,
        clearEndNumber: splitEndForSource < last.startNumber,
        retrievedDate: effectiveTransferDate,
        retrievedBy: actorUid,
        retrievedByName: actorName,
        notes: sourceHandoffNote,
      );
    }

    final cappedSourceBooklet = booklet.copyWith(
      endNumber: splitEndForSource,
      nextNumber: splitEndForSource + 1,
      releasedNumbers: booklet.releasedNumbers
          .where((n) => n >= booklet.startNumber && n <= splitEndForSource)
          .toList()
        ..sort(),
      subRanges: updatedSubRanges,
      updatedAt: timestamp,
    );

    final updatedSourceBooklets = List<SiBooklet>.from(sourceState.booklets);
    updatedSourceBooklets[sourceIdx] = cappedSourceBooklet;

    final updatedSourceState = sourceState.copyWith(
      revision: sourceState.revision + 1,
      booklets: updatedSourceBooklets,
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    final movedBooklet = SiBooklet(
      id: newBookletId,
      startNumber: newStartForTarget,
      endNumber: booklet.endNumber,
      padWidth: booklet.padWidth,
      nextNumber: newStartForTarget,
      releasedNumbers: const [],
      subRanges: [
        SiBookletSubRange(
          id: newSubRangeId,
          startNumber: newStartForTarget,
          releasedDate: effectiveTransferDate,
          releasedBy: actorUid,
          releasedByName: actorName,
          notes: targetHandoffNote,
        ),
      ],
      createdAt: timestamp,
      createdBy: actorUid,
      createdByName: actorName,
      updatedAt: timestamp,
    );

    final updatedTargetState = targetState.copyWith(
      revision: targetState.revision + 1,
      booklets: [...targetState.booklets, movedBooklet]
        ..sort((a, b) => a.startNumber.compareTo(b.startNumber)),
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    return BookletTransferResult(
      updatedSourceState: updatedSourceState,
      updatedTargetState: updatedTargetState,
      movedBooklet: movedBooklet,
      cappedSourceBooklet: cappedSourceBooklet,
      strippedTransactions: const [],
    );
  }

  /// Plans an atomic Strip-and-Delete of a misassigned or typo booklet: strips
  /// all SI numbers and void entries belonging to [bookletId] from the source
  /// salesman's affected transactions and deletes the booklet completely.
  static BookletTransferResult planBookletForceDelete({
    required SalesmanSiBookletState sourceState,
    required String bookletId,
    required Map<String, List<RouteTransaction>> sourceTransactionsByRouteId,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final sourceIdx = sourceState.booklets.indexWhere((b) => b.id == bookletId);
    if (sourceIdx < 0) {
      throw StateError('Selected booklet no longer exists.');
    }
    final booklet = sourceState.booklets[sourceIdx];

    final stripped = previewBookletStrip(
      booklet: booklet,
      transactionsByRouteId: sourceTransactionsByRouteId,
    );

    final updatedSourceBooklets =
        sourceState.booklets.where((b) => b.id != booklet.id).toList();
    final retainedSourceVoids = sourceState.recentVoids.where((v) {
      final match = (v.bookletId != null && v.bookletId == booklet.id) ||
          (v.numericValue > 0 && booklet.containsNumber(v.numericValue));
      return !match;
    }).toList();

    final updatedSourceState = sourceState.copyWith(
      revision: sourceState.revision + 1,
      booklets: updatedSourceBooklets,
      recentVoids: retainedSourceVoids,
      updatedAt: timestamp,
      hasPendingSync: false,
    );

    return BookletTransferResult(
      updatedSourceState: updatedSourceState,
      removedSourceBookletId: booklet.id,
      strippedTransactions: stripped,
    );
  }

  static List<String?> _normalizedPageList(RouteTransaction tx) {
    final count = tx.pageCount > 0 ? tx.pageCount : 1;
    return List<String?>.generate(
      count,
      (i) => i < tx.pageSiNumbers.length ? tx.pageSiNumbers[i] : null,
    );
  }
}

