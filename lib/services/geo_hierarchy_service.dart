import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:compact_sales_monitoring/models/geo_hierarchy_model.dart';
import 'package:compact_sales_monitoring/services/firebase_service.dart';

/// Manages company-scoped Geo Hierarchy Data in `geo_hierarchy/{companyId}`.
///
/// Stores entries as a compact single bucket array inside `{companyId}` (1 read
/// for typical companies up to ~15,000 barangays), and transparently spills into
/// `{companyId}__chunk_1`, `{companyId}__chunk_2`, ... ONLY if payload size
/// exceeds ~700 KB so Firestore's 1 MiB document limit is never exceeded.
class GeoHierarchyService {
  static const String _collectionName = 'geo_hierarchy';
  static const int _maxBytesPerChunk = 700 * 1024;

  final FirebaseService _firebaseService = FirebaseService();

  static String _chunkDocId(String companyId, int chunkIndex) =>
      chunkIndex == 0 ? companyId : '${companyId}__chunk_$chunkIndex';

  static List<List<String>> _partitionCompactRows(List<String> compactRows) {
    if (compactRows.isEmpty) return const [<String>[]];
    final chunks = <List<String>>[];
    var current = <String>[];
    var currentBytes = 0;

    for (final row in compactRows) {
      final rowBytes = utf8.encode(row).length + 12;
      if (current.isNotEmpty && currentBytes + rowBytes > _maxBytesPerChunk) {
        chunks.add(current);
        current = <String>[];
        currentBytes = 0;
      }
      current.add(row);
      currentBytes += rowBytes;
    }
    if (current.isNotEmpty) {
      chunks.add(current);
    }
    return chunks;
  }

  /// Fetches the company's Geo Hierarchy Data (1 read for single-doc datasets).
  Future<GeoHierarchyData> getRemoteGeoHierarchy(String companyId) async {
    final trimmed = companyId.trim();
    if (trimmed.isEmpty) {
      return GeoHierarchyData.empty('');
    }
    final col = _firebaseService.firestore.collection(_collectionName);
    final primaryDoc = await col.doc(trimmed).get();
    if (!primaryDoc.exists || primaryDoc.data() == null) {
      return GeoHierarchyData.empty(trimmed);
    }

    final primaryData = primaryDoc.data()!;
    final chunkCount = (primaryData['chunkCount'] as num?)?.toInt() ?? 1;
    final overflowMaps = <Map<String, dynamic>>[];

    if (chunkCount > 1) {
      final futures = <Future<DocumentSnapshot<Map<String, dynamic>>>>[];
      for (var i = 1; i < chunkCount; i++) {
        futures.add(col.doc(_chunkDocId(trimmed, i)).get());
      }
      final snaps = await Future.wait(futures);
      for (final s in snaps) {
        if (s.exists && s.data() != null) {
          overflowMaps.add(s.data()!);
        }
      }
    }

    return GeoHierarchyData.fromMaps(
      primaryMap: primaryData,
      companyId: trimmed,
      overflowMaps: overflowMaps,
    );
  }

  /// Replaces the company's Geo Hierarchy Data atomically.
  Future<GeoHierarchyData> replaceGeoHierarchy({
    required String companyId,
    required List<GeoHierarchyEntry> entries,
    String? updatedBy,
    String? updatedByName,
    String? sourceFileName,
  }) async {
    final trimmed = companyId.trim();
    if (trimmed.isEmpty) {
      throw StateError('Missing company ID for Geo Hierarchy upload.');
    }

    final db = _firebaseService.firestore;
    final col = db.collection(_collectionName);
    final primaryRef = col.doc(trimmed);

    final compactRows = entries.map((e) => e.toCompactRow()).toList();
    final chunks = _partitionCompactRows(compactRows);
    final totalChunks = chunks.length;

    final existingSnap = await primaryRef.get();
    final existingData = existingSnap.data();
    final prevVersion = (existingData?['version'] as num?)?.toInt() ?? 0;
    final prevChunks = (existingData?['chunkCount'] as num?)?.toInt() ?? 1;

    final next = GeoHierarchyData(
      companyId: trimmed,
      version: prevVersion + 1,
      updatedAt: DateTime.now(),
      updatedBy: updatedBy,
      updatedByName: updatedByName,
      sourceFileName: sourceFileName,
      chunkCount: totalChunks,
      entries: List.unmodifiable(entries),
    );

    final batch = db.batch();
    batch.set(
      primaryRef,
      next.toPrimaryFirestoreMap(
        primaryCompactRows: chunks.first,
        totalChunkCount: totalChunks,
      ),
    );

    for (var i = 1; i < totalChunks; i++) {
      batch.set(col.doc(_chunkDocId(trimmed, i)), {
        'company_ID': trimmed,
        'version': next.version,
        'chunkIndex': i,
        'entries': chunks[i],
      });
    }

    if (prevChunks > totalChunks) {
      for (var i = totalChunks; i < prevChunks; i++) {
        batch.delete(col.doc(_chunkDocId(trimmed, i)));
      }
    }

    await batch.commit();
    return next;
  }
}

