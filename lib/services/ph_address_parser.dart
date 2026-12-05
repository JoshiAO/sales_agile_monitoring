/// Parsed Philippine City/Municipality and Barangay extracted from an SFA
/// customer address string without requiring external geocoding API calls.
class ParsedPhAddress {
  final String city;
  final String barangay;
  final String cityKey;
  final String barangayKey;

  const ParsedPhAddress({
    required this.city,
    required this.barangay,
    required this.cityKey,
    required this.barangayKey,
  });

  /// Composite display label e.g. `Kalikid Sur, Cabanatuan City`.
  String get barangayDisplayLabel {
    if (barangay == 'Unspecified' && city == 'Unspecified') return 'Unspecified';
    if (barangay == 'Unspecified') return city;
    if (city == 'Unspecified') return barangay;
    return '$barangay, $city';
  }
}

/// Fast local Philippine address parser tailored for SFA customer addresses
/// (with strong coverage of Nueva Ecija, Central Luzon, and major PH cities).
class PhAddressParser {
  // Ordered longest-first so multi-word municipalities match before shorter tokens.
  static const List<MapEntry<String, String>> _knownCities = [
    // Nueva Ecija (all 5 cities + 27 municipalities, plus common abbreviations)
    MapEntry('SCIENCE CITY OF MUNOZ', 'Science City of Munoz'),
    MapEntry('SCIENCE CITY OF MUÑOZ', 'Science City of Munoz'),
    MapEntry('CABANATUAN CITY', 'Cabanatuan City'),
    MapEntry('CABANATUAN', 'Cabanatuan City'),
    MapEntry('SAN JOSE CITY', 'San Jose City'),
    MapEntry('PALAYAN CITY', 'Palayan City'),
    MapEntry('PALAYAN', 'Palayan City'),
    MapEntry('GAPAN CITY', 'Gapan City'),
    MapEntry('GAPAN', 'Gapan City'),
    MapEntry('GENERAL MAMERTO NATIVIDAD', 'General Mamerto Natividad'),
    MapEntry('GEN MAMERTO NATIVIDAD', 'General Mamerto Natividad'),
    MapEntry('GENERAL NATIVIDAD', 'General Mamerto Natividad'),
    MapEntry('GEN NATIVIDAD', 'General Mamerto Natividad'),
    MapEntry('GENERAL TINIO', 'General Tinio'),
    MapEntry('GEN TINIO', 'General Tinio'),
    MapEntry('SANTA ROSA', 'Santa Rosa'),
    MapEntry('STA ROSA', 'Santa Rosa'),
    MapEntry('SANTO DOMINGO', 'Santo Domingo'),
    MapEntry('STO DOMINGO', 'Santo Domingo'),
    MapEntry('SAN LEONARDO', 'San Leonardo'),
    MapEntry('SAN ANTONIO', 'San Antonio'),
    MapEntry('SAN ISIDRO', 'San Isidro'),
    MapEntry('PANTABANGAN', 'Pantabangan'),
    MapEntry('CARRANGLAN', 'Carranglan'),
    MapEntry('PENARANDA', 'Penaranda'),
    MapEntry('PEÑARANDA', 'Penaranda'),
    MapEntry('NAMPICUAN', 'Nampicuan'),
    MapEntry('TALUGTUG', 'Talugtug'),
    MapEntry('ZARAGOZA', 'Zaragoza'),
    MapEntry('TALAVERA', 'Talavera'),
    MapEntry('BONGABON', 'Bongabon'),
    MapEntry('GABALDON', 'Gabaldon'),
    MapEntry('LLANERA', 'Llanera'),
    MapEntry('ALIAGA', 'Aliaga'),
    MapEntry('CABIAO', 'Cabiao'),
    MapEntry('CUYAPO', 'Cuyapo'),
    MapEntry('GUIMBA', 'Guimba'),
    MapEntry('LICAB', 'Licab'),
    MapEntry('LUPAO', 'Lupao'),
    MapEntry('MUNOZ', 'Science City of Munoz'),
    MapEntry('MUÑOZ', 'Science City of Munoz'),
    MapEntry('QUEZON', 'Quezon'),
    MapEntry('RIZAL', 'Rizal'),
    MapEntry('JAEN', 'Jaen'),
    MapEntry('LAUR', 'Laur'),
    // Nearby Central Luzon / Aurora / Bulacan / Tarlac / Pampanga / Pangasinan
    MapEntry('SAN JOSE DEL MONTE', 'San Jose del Monte'),
    MapEntry('CITY OF SAN FERNANDO', 'San Fernando'),
    MapEntry('SAN FERNANDO', 'San Fernando'),
    MapEntry('ANGELES CITY', 'Angeles City'),
    MapEntry('TARLAC CITY', 'Tarlac City'),
    MapEntry('MALOLOS CITY', 'Malolos City'),
    MapEntry('BALIWAG CITY', 'Baliwag'),
    MapEntry('BALIUAG', 'Baliwag'),
    MapEntry('BALIWAG', 'Baliwag'),
    MapEntry('SAN ILDEFONSO', 'San Ildefonso'),
    MapEntry('SAN MIGUEL', 'San Miguel'),
    MapEntry('SAN RAFAEL', 'San Rafael'),
    MapEntry('DINGALAN', 'Dingalan'),
    MapEntry('BALER', 'Baler'),
    MapEntry('MARIA AURORA', 'Maria Aurora'),
    MapEntry('DIPACULAO', 'Dipaculao'),
    MapEntry('SAN LUIS', 'San Luis'),
    MapEntry('MABALACAT', 'Mabalacat City'),
    MapEntry('CONCEPCION', 'Concepcion'),
    MapEntry('CAPAS', 'Capas'),
    MapEntry('VICTORIA', 'Victoria'),
    MapEntry('LA PAZ', 'La Paz'),
    MapEntry('GERONA', 'Gerona'),
    MapEntry('PANIQUI', 'Paniqui'),
    MapEntry('MONCADA', 'Moncada'),
    MapEntry('CAMILING', 'Camiling'),
    MapEntry('URDANETA', 'Urdaneta City'),
    MapEntry('DAGUPAN', 'Dagupan City'),
    MapEntry('ROSALES', 'Rosales'),
    MapEntry('QUEZON CITY', 'Quezon City'),
    MapEntry('CALOOCAN', 'Caloocan City'),
    MapEntry('VALENZUELA', 'Valenzuela City'),
    MapEntry('MANILA', 'Manila'),
  ];

  static final List<RegExp> _provinceSuffixes = [
    RegExp(r'\bNUEVA\s+ECIJA\b', caseSensitive: false),
    RegExp(r'\bN\s*\.?\s*E\s*\.?$', caseSensitive: false),
    RegExp(r'\bBULACAN\b', caseSensitive: false),
    RegExp(r'\bTARLAC\b', caseSensitive: false),
    RegExp(r'\bPAMPANGA\b', caseSensitive: false),
    RegExp(r'\bAURORA\b', caseSensitive: false),
    RegExp(r'\bPANGASINAN\b', caseSensitive: false),
    RegExp(r'\bZAMBALES\b', caseSensitive: false),
    RegExp(r'\bBATAAN\b', caseSensitive: false),
    RegExp(r'\bMETRO\s+MANILA\b', caseSensitive: false),
    RegExp(r'\bPHILIPPINES\b', caseSensitive: false),
  ];

  /// Extracts normalized [city] and [barangay] from a raw customer [address].
  static ParsedPhAddress parse(String rawAddress) {
    final cleanedRaw = rawAddress
        .replaceAll('\n', ' ')
        .replaceAll('\r', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleanedRaw.isEmpty) {
      return const ParsedPhAddress(
        city: 'Unspecified',
        barangay: 'Unspecified',
        cityKey: 'UNSPECIFIED',
        barangayKey: 'UNSPECIFIED|UNSPECIFIED',
      );
    }

    // Remove province suffixes first so city sits cleanly at the right edge.
    var working = cleanedRaw.toUpperCase();
    for (final rx in _provinceSuffixes) {
      working = working.replaceAll(rx, ' ');
    }
    working = working
        .replaceAll(RegExp(r'[,;/|]+'), ' , ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'^[\s,.\-]+|[\s,.\-]+$'), '')
        .trim();

    String? matchedCity;
    String remainderBeforeCity = working;

    // 1. Try explicit dictionary match (preferring the rightmost match in the address
    //    because Philippine addresses follow: Street / Purok -> Barangay -> City -> Province).
    final dotNormalized = working.replaceAll('.', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    int bestMatchStart = -1;
    int bestMatchLen = 0;
    String? bestCityDisplay;

    for (final entry in _knownCities) {
      final rx = RegExp(
        r'(?:^|[\s,])(' + RegExp.escape(entry.key) + r')(?:$|[\s,])',
      );
      for (final m in rx.allMatches(dotNormalized)) {
        final start = m.start + (m.group(0)!.startsWith(entry.key) ? 0 : 1);
        // Prefer rightmost match; tie-break by longest token
        if (start > bestMatchStart ||
            (start == bestMatchStart && entry.key.length > bestMatchLen)) {
          bestMatchStart = start;
          bestMatchLen = entry.key.length;
          bestCityDisplay = entry.value;
        }
      }
    }

    if (bestCityDisplay != null && bestMatchStart >= 0) {
      matchedCity = bestCityDisplay;
      remainderBeforeCity = dotNormalized.substring(0, bestMatchStart).trim();
    } else {
      // 2. Fallback: generic "<Word(s)> CITY" pattern
      final cityWordMatch = RegExp(
        r'([A-Z]+(?:\s+[A-Z]+)?\s+CITY)\b',
      ).allMatches(dotNormalized).lastOrNull;
      if (cityWordMatch != null) {
        matchedCity = _toTitleCase(cityWordMatch.group(1)!);
        remainderBeforeCity =
            dotNormalized.substring(0, cityWordMatch.start).trim();
      } else {
        // 3. Comma-separated fallback: "Barangay, City"
        final commaParts = working
            .split(',')
            .map((p) => p.trim())
            .where((p) => p.isNotEmpty)
            .toList();
        if (commaParts.length >= 2) {
          matchedCity = _toTitleCase(commaParts.last);
          remainderBeforeCity =
              commaParts.sublist(0, commaParts.length - 1).join(', ');
        }
      }
    }

    final cityDisplay = (matchedCity == null || matchedCity.isEmpty)
        ? 'Unspecified'
        : matchedCity;

    final barangayDisplay = _extractBarangay(remainderBeforeCity);

    final cityKey = cityDisplay.toUpperCase();
    final barangayKey = '${barangayDisplay.toUpperCase()}|$cityKey';

    return ParsedPhAddress(
      city: cityDisplay,
      barangay: barangayDisplay,
      cityKey: cityKey,
      barangayKey: barangayKey,
    );
  }

  static String _extractBarangay(String rawPrefix) {
    if (rawPrefix.trim().isEmpty) return 'Unspecified';

    var text = rawPrefix
        .replaceAll(RegExp(r'^[\s,.\-]+|[\s,.\-]+$'), '')
        .trim();
    if (text.isEmpty) return 'Unspecified';

    // If an explicit "BRGY" / "BGY" / "BARANGAY" marker exists, take everything after it.
    final brgyMarker = RegExp(
      r'\b(?:BARANGAY|BRGY|BGY)\.?\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (brgyMarker != null) {
      text = brgyMarker.group(1)!.trim();
    } else {
      // Otherwise if comma-separated (e.g. "PUROK 2, KALIKID SUR"), take the rightmost meaningful segment.
      final segments = text
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (segments.length > 1) {
        text = segments.last;
      }
    }

    // Strip leading sub-barangay markers: Purok N, Zone N, Sitio X, Lot/Blk, House #, Highway
    text = text.replaceFirst(
      RegExp(
        r'^(?:(?:PUROK|PRK|P)\s*\.?\s*[A-Z0-9\-]+|ZONE\s*[A-Z0-9\-]+|BLK\.?\s*\d+|LOT\.?\s*\d+|PHASE\s*\d+|#?\d+[A-Z]?)\s*[\-,]?\s*',
        caseSensitive: false,
      ),
      '',
    );
    // Repeat once in case both Zone + Purok appear consecutively (e.g. "ZONE 1 PUROK 2 ...")
    text = text.replaceFirst(
      RegExp(
        r'^(?:(?:PUROK|PRK|P)\s*\.?\s*[A-Z0-9\-]+|ZONE\s*[A-Z0-9\-]+|SITIO\s+[A-Z0-9\-]+|MAHARLIKA\s+HIGHWAY|NATIONAL\s+HIGHWAY|HIGHWAY)\s*[\-,]?\s*',
        caseSensitive: false,
      ),
      '',
    );
    // Strip trailing stray commas/punctuation or leftover BRGY token
    text = text
        .replaceAll(RegExp(r'\b(?:BARANGAY|BRGY|BGY)\.?\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'[,.\-]+$'), '')
        .replaceAll(RegExp(r'^[,.\-]+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (text.isEmpty || RegExp(r'^\d+$').hasMatch(text)) {
      return 'Unspecified';
    }
    return _toTitleCase(text);
  }

  static String _toTitleCase(String input) {
    final cleaned = input.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.isEmpty) return '';
    return cleaned.split(' ').map((word) {
      if (word.isEmpty) return '';
      final upper = word.toUpperCase();
      if (upper == 'OF' || upper == 'DE' || upper == 'DEL' || upper == 'LA') {
        return upper.toLowerCase();
      }
      if (word.length == 1) return upper;
      return '${word[0].toUpperCase()}${word.substring(1).toLowerCase()}';
    }).join(' ');
  }
}

