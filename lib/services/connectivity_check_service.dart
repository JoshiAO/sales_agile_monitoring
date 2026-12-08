import 'dart:async';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

/// A real internet connectivity checker that validates actual HTTP/HTTPS data
/// pass-through (preventing false-positives on zero-balance SIM cards or
/// carrier captive portals where DNS port 53 still resolves).
///
/// Strategy (all free — no API keys, zero Firebase quota usage):
///   1. Fast-fail: Radio status via [connectivity_plus] (< 1ms)
///   2. Parallel HTTP 204 race across 3 failover endpoints with a 3s timeout
///      (resolves immediately on the first 204 response; worst-case 3s instead
///      of 12s sequential stall on dead/zero-balance SIMs).
class ConnectivityCheckService {
  ConnectivityCheckService._();

  static const List<String> _probeUrls = <String>[
    'https://connectivitycheck.gstatic.com/generate_204',
    'https://clients3.google.com/generate_204',
    'https://cp.cloudflare.com/generate_204',
  ];

  static const Duration _probeTimeout = Duration(seconds: 3);
  static const Duration _cacheTtl = Duration(seconds: 2);

  static bool? _lastResult;
  static DateTime? _lastCheckedAt;

  /// Clears any short-lived cached probe result (useful in tests or explicit retries).
  static void clearCache() {
    _lastResult = null;
    _lastCheckedAt = null;
  }

  /// Returns [true] if the device has a working internet connection capable of
  /// reaching external HTTPS endpoints without captive-portal redirection.
  /// Returns [false] if offline, zero-balance captive portal, or timed out.
  static Future<bool> hasInternetConnection({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh &&
        _lastResult != null &&
        _lastCheckedAt != null &&
        DateTime.now().difference(_lastCheckedAt!) < _cacheTtl) {
      return _lastResult!;
    }

    // Layer 1: Radio status — instant fail if airplane mode / Wi-Fi off / no SIM.
    try {
      final result = await Connectivity().checkConnectivity();
      if (result.contains(ConnectivityResult.none)) {
        debugPrint('[ConnectivityCheck] Layer 1 failed: no radio connection.');
        _cacheOutcome(false);
        return false;
      }
    } catch (e) {
      debugPrint('[ConnectivityCheck] Layer 1 error (continuing): $e');
    }

    if (kIsWeb) {
      _cacheOutcome(true);
      return true;
    }

    // Layer 2: Parallel HTTP 204 race across failover endpoints.
    final passed = await raceProbes(
      _probeUrls.map((url) => () => _probeHttp204(url)).toList(),
    );

    if (!passed) {
      debugPrint(
        '[ConnectivityCheck] All parallel HTTP 204 probes failed — device is offline.',
      );
    }
    _cacheOutcome(passed);
    return passed;
  }

  static void _cacheOutcome(bool value) {
    _lastResult = value;
    _lastCheckedAt = DateTime.now();
  }

  /// Runs [probes] concurrently and completes with `true` as soon as ANY probe
  /// returns `true`, or `false` once all probes finish without returning `true`.
  @visibleForTesting
  static Future<bool> raceProbes(List<Future<bool> Function()> probes) async {
    if (probes.isEmpty) return false;
    final completer = Completer<bool>();
    var remaining = probes.length;

    for (final probe in probes) {
      unawaited(
        probe().then(
          (ok) {
            if (ok && !completer.isCompleted) {
              completer.complete(true);
              return;
            }
            remaining--;
            if (remaining == 0 && !completer.isCompleted) {
              completer.complete(false);
            }
          },
          onError: (_) {
            remaining--;
            if (remaining == 0 && !completer.isCompleted) {
              completer.complete(false);
            }
          },
        ),
      );
    }

    return completer.future;
  }

  static Future<bool> _probeHttp204(String url) async {
    final client = HttpClient()..connectionTimeout = _probeTimeout;
    try {
      final uri = Uri.parse(url);
      final request = await client.getUrl(uri).timeout(_probeTimeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache, no-store');

      final response = await request.close().timeout(_probeTimeout);
      await response.drain<void>().timeout(_probeTimeout);

      final ok = response.statusCode == HttpStatus.noContent;
      if (ok) {
        debugPrint('[ConnectivityCheck] HTTP 204 passed via $url');
      }
      return ok;
    } catch (e) {
      debugPrint('[ConnectivityCheck] Probe failed ($url): $e');
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
