import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:compact_sales_monitoring/models/si_booklet_model.dart';
import 'package:compact_sales_monitoring/models/transaction_model.dart';
import 'package:compact_sales_monitoring/services/si_series_engine.dart';

/// Front-layer modal overlay shown directly in front of the blurred/dimmed
/// invoice view so salesmen MUST confirm the physical SI number(s) from their
/// assigned booklet(s) before copying/closing the invoice.
///
/// Supports:
/// - Single-page & multi-page invoices (spinning Page 1 auto-fills consecutive
///   pages; tapping any Page chip overrides that page individually).
/// - Multi-booklet selector chips when the salesman holds 2+ active booklets.
/// - Tactile `ListWheelScrollView` drum picker + `-1 / +1` nudge buttons.
/// - `Next` / `Skipped` / `Current` badges.
/// - Empty / exhausted booklet fallback with optional live **Sync Booklets**
///   retry and **"Continue Unassigned"** button.
class SalesmanSiWheelOverlay extends StatefulWidget {
  final RouteTransaction transaction;
  final SalesmanSiBookletState bookletState;
  final List<RouteTransaction> allSalesmanTransactions;
  final bool allowCancel;
  final Future<void> Function(List<String?> selectedPageSis) onConfirmSi;
  final VoidCallback? onContinueUnassigned;
  final VoidCallback? onCancel;
  final Future<SalesmanSiBookletState?> Function()? onSyncBookletsRequested;

  const SalesmanSiWheelOverlay({
    super.key,
    required this.transaction,
    required this.bookletState,
    required this.allSalesmanTransactions,
    required this.onConfirmSi,
    this.allowCancel = false,
    this.onContinueUnassigned,
    this.onCancel,
    this.onSyncBookletsRequested,
  });

  @override
  State<SalesmanSiWheelOverlay> createState() => _SalesmanSiWheelOverlayState();
}

class _SalesmanSiWheelOverlayState extends State<SalesmanSiWheelOverlay> {
  static const double _wheelItemExtent = 46.0;

  late SalesmanSiBookletState _bookletState;
  late List<AvailableSiOption> _allOptions;
  late List<SiBooklet> _selectableBooklets;
  String? _selectedBookletId; // null = all booklets

  late int _pageCount;
  int _activePageIndex = 0;
  late List<String?> _selectedPageSis;

  FixedExtentScrollController? _wheelController;
  bool _isProgrammaticScroll = false;
  bool _isConfirming = false;
  bool _isSyncingBooklets = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _bookletState = widget.bookletState;
    _pageCount =
        widget.transaction.pageCount > 0 ? widget.transaction.pageCount : 1;
    _rebuildOptionsAndInitialSelection(preserveExisting: true);
  }

  @override
  void dispose() {
    _wheelController?.dispose();
    super.dispose();
  }

  List<AvailableSiOption> get _filteredOptions {
    if (_selectedBookletId == null) return _allOptions;
    return _allOptions
        .where((o) => o.bookletId == _selectedBookletId)
        .toList(growable: false);
  }

  void _rebuildOptionsAndInitialSelection({required bool preserveExisting}) {
    final rawOptions = SiSeriesEngine.getAvailableSiOptions(
      state: _bookletState,
      targetTransaction: widget.transaction,
      allSalesmanTransactions: widget.allSalesmanTransactions,
      maxUpcomingPerBooklet: 300,
    );

    // Filter out retrieved booklets unless already assigned to this transaction.
    _allOptions = rawOptions
        .where(
          (o) => !o.isFromRetrievedBooklet || o.isCurrentlyAssignedToTarget,
        )
        .toList(growable: false);

    final availableBookletIds = _allOptions.map((o) => o.bookletId).toSet();
    _selectableBooklets = _bookletState.sortedBooklets
        .where((b) => availableBookletIds.contains(b.id))
        .toList(growable: false);

    if (_selectableBooklets.length == 1) {
      _selectedBookletId = _selectableBooklets.first.id;
    } else if (_selectedBookletId != null &&
        !availableBookletIds.contains(_selectedBookletId)) {
      _selectedBookletId = null;
    }

    // Seed selection: existing assigned SIs (when changing) OR next sequential SI.
    final nextSlots = List<String?>.filled(_pageCount, null);
    var seededFromExisting = false;
    if (preserveExisting && widget.transaction.hasAnySiAssigned) {
      for (var i = 0; i < _pageCount; i++) {
        final existingSi = widget.transaction.siNumberForPage(i + 1);
        if (existingSi != null &&
            _allOptions.any((o) => o.formatted == existingSi)) {
          nextSlots[i] = existingSi;
          seededFromExisting = true;
        }
      }
    }

    if (!seededFromExisting) {
      final preferredNext = _bookletState.nextAvailableFormatted;
      final startIdx = preferredNext != null
          ? _allOptions.indexWhere((o) => o.formatted == preferredNext)
          : 0;
      final effectiveStart = startIdx >= 0 ? startIdx : 0;
      for (var p = 0; p < _pageCount; p++) {
        final idx = effectiveStart + p;
        if (idx < _allOptions.length) {
          nextSlots[p] = _allOptions[idx].formatted;
        }
      }
    }

    _selectedPageSis = nextSlots;

    // If multi-booklet, default filter to the booklet containing Page 1's SI
    if (_selectableBooklets.length > 1 && _selectedPageSis.first != null) {
      final firstOpt = _allOptions.where(
        (o) => o.formatted == _selectedPageSis.first,
      );
      if (firstOpt.isNotEmpty) {
        _selectedBookletId = firstOpt.first.bookletId;
      }
    }

    _resetWheelControllerToActivePage();
  }

  void _resetWheelControllerToActivePage() {
    final options = _filteredOptions;
    final currentVal = _selectedPageSis[_activePageIndex];
    var idx = currentVal != null
        ? options.indexWhere((o) => o.formatted == currentVal)
        : 0;
    if (idx < 0) idx = 0;

    _wheelController?.dispose();
    _wheelController = FixedExtentScrollController(initialItem: idx);
  }

  void _jumpWheelToOption(String? formatted) {
    final options = _filteredOptions;
    if (options.isEmpty || _wheelController == null) return;
    var idx = formatted != null
        ? options.indexWhere((o) => o.formatted == formatted)
        : 0;
    if (idx < 0) idx = 0;
    if (!_wheelController!.hasClients) return;
    _isProgrammaticScroll = true;
    _wheelController!.jumpToItem(idx);
    Future.microtask(() => _isProgrammaticScroll = false);
  }

  void _onWheelIndexChanged(int wheelIdx) {
    if (_isProgrammaticScroll) return;
    final options = _filteredOptions;
    if (wheelIdx < 0 || wheelIdx >= options.length) return;

    HapticFeedback.selectionClick();
    final picked = options[wheelIdx].formatted;

    setState(() {
      _error = null;
      if (_activePageIndex == 0 && _pageCount > 1) {
        // Spinning Page 1 auto-fills consecutive pages from `_allOptions`
        final globalIdx =
            _allOptions.indexWhere((o) => o.formatted == picked);
        for (var p = 0; p < _pageCount; p++) {
          final targetIdx = globalIdx + p;
          if (globalIdx >= 0 && targetIdx < _allOptions.length) {
            _selectedPageSis[p] = _allOptions[targetIdx].formatted;
          } else if (p == 0) {
            _selectedPageSis[0] = picked;
          } else {
            _selectedPageSis[p] = null;
          }
        }
      } else {
        _selectedPageSis[_activePageIndex] = picked;
      }
    });
  }

  void _nudgeWheel(int delta) {
    final options = _filteredOptions;
    final ctrl = _wheelController;
    if (options.isEmpty || ctrl == null || !ctrl.hasClients) return;
    final current = ctrl.selectedItem;
    final next = (current + delta).clamp(0, options.length - 1);
    if (next == current) return;
    ctrl.animateToItem(
      next,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
    );
  }

  void _selectPageChip(int pageIdx) {
    if (pageIdx == _activePageIndex) return;
    setState(() {
      _activePageIndex = pageIdx;
      _error = null;
      final pageSi = _selectedPageSis[pageIdx];
      if (pageSi != null && _selectedBookletId != null) {
        final inCurrentBooklet = _filteredOptions.any(
          (o) => o.formatted == pageSi,
        );
        if (!inCurrentBooklet) {
          final match = _allOptions.where((o) => o.formatted == pageSi);
          if (match.isNotEmpty) {
            _selectedBookletId = match.first.bookletId;
          }
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpWheelToOption(_selectedPageSis[_activePageIndex]);
    });
  }

  void _selectBookletFilter(String? bookletId) {
    if (_selectedBookletId == bookletId) return;
    setState(() {
      _selectedBookletId = bookletId;
      _error = null;
      final opts = _filteredOptions;
      if (opts.isNotEmpty) {
        final curVal = _selectedPageSis[_activePageIndex];
        if (curVal == null || !opts.any((o) => o.formatted == curVal)) {
          final firstFormatted = opts.first.formatted;
          if (_activePageIndex == 0 && _pageCount > 1) {
            final globalIdx =
                _allOptions.indexWhere((o) => o.formatted == firstFormatted);
            for (var p = 0; p < _pageCount; p++) {
              final targetIdx = globalIdx + p;
              _selectedPageSis[p] =
                  (globalIdx >= 0 && targetIdx < _allOptions.length)
                      ? _allOptions[targetIdx].formatted
                      : null;
            }
          } else {
            _selectedPageSis[_activePageIndex] = firstFormatted;
          }
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpWheelToOption(_selectedPageSis[_activePageIndex]);
    });
  }

  Future<void> _handleSyncBooklets() async {
    if (_isSyncingBooklets || widget.onSyncBookletsRequested == null) return;
    setState(() {
      _isSyncingBooklets = true;
      _error = null;
    });
    try {
      final refreshed = await widget.onSyncBookletsRequested!();
      if (!mounted) return;
      if (refreshed != null) {
        setState(() {
          _bookletState = refreshed;
          _rebuildOptionsAndInitialSelection(preserveExisting: true);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Booklet sync failed: $e');
    } finally {
      if (mounted) setState(() => _isSyncingBooklets = false);
    }
  }

  Future<void> _handleConfirm() async {
    if (_isConfirming) return;

    // Validate all pages have a unique SI selected.
    final chosen = <String>{};
    for (var i = 0; i < _pageCount; i++) {
      final val = _selectedPageSis[i]?.trim();
      if (val == null || val.isEmpty) {
        setState(() {
          _error = 'Please pick an SI number for Page ${i + 1}.';
        });
        return;
      }
      if (!chosen.add(val)) {
        setState(() {
          _error =
              'Duplicate SI "$val" selected across pages. Tap a page chip to choose a distinct SI.';
        });
        return;
      }
    }

    setState(() {
      _isConfirming = true;
      _error = null;
    });
    try {
      await widget.onConfirmSi(List<String?>.from(_selectedPageSis));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Bad state: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _isConfirming = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasEnoughOptions = _allOptions.length >= _pageCount;
    final options = _filteredOptions;
    final nextExpected = _bookletState.nextAvailableFormatted;
    final selectedSummary =
        SiSeriesEngine.formatSeriesSummary(_selectedPageSis);

    return Positioned.fill(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
          child: Container(
            color: const Color(0xFF131126).withValues(alpha: 0.62),
            padding: const EdgeInsets.all(14),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Material(
                  color: Colors.white,
                  elevation: 14,
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Header banner
                        Container(
                          padding: const EdgeInsets.fromLTRB(16, 13, 14, 12),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              colors: [Color(0xFF3E349A), Color(0xFF5A4FCF)],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(7),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(
                                  Icons.format_list_numbered_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      widget.allowCancel
                                          ? 'Change Sales Invoice SI'
                                          : 'Set Sales Invoice (SI) Number',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${widget.transaction.customerName.isEmpty ? widget.transaction.invoiceCode : widget.transaction.customerName}  •  $_pageCount page${_pageCount == 1 ? '' : 's'}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (widget.allowCancel && widget.onCancel != null)
                                IconButton(
                                  tooltip: 'Cancel',
                                  onPressed:
                                      _isConfirming ? null : widget.onCancel,
                                  icon: const Icon(
                                    Icons.close,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                ),
                            ],
                          ),
                        ),

                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (!widget.allowCancel && hasEnoughOptions)
                                Text(
                                  'Spin the wheel to match the physical BIR Sales Invoice sheet you are writing on, then tap Confirm SI to view the invoice.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey.shade700,
                                    height: 1.35,
                                  ),
                                ),

                              if (_error != null) ...[
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.all(9),
                                  decoration: BoxDecoration(
                                    color: Colors.red.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                    border:
                                        Border.all(color: Colors.red.shade200),
                                  ),
                                  child: Text(
                                    _error!,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.red.shade900,
                                    ),
                                  ),
                                ),
                              ],

                              if (!hasEnoughOptions) ...[
                                const SizedBox(height: 8),
                                _buildNoBookletsFallback(context),
                              ] else ...[
                                // Multi-booklet selector chips
                                if (_selectableBooklets.length > 1) ...[
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final b in _selectableBooklets)
                                        ChoiceChip(
                                          label: Text(
                                            '${b.rangeLabel} (${b.remainingPages} left)',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          selected: _selectedBookletId == b.id,
                                          onSelected: (_) =>
                                              _selectBookletFilter(b.id),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                    ],
                                  ),
                                ],

                                // Multi-page selection chips
                                if (_pageCount > 1) ...[
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (var p = 0; p < _pageCount; p++)
                                        ChoiceChip(
                                          avatar: CircleAvatar(
                                            radius: 9,
                                            backgroundColor: p ==
                                                    _activePageIndex
                                                ? const Color(0xFF4A3FB5)
                                                : Colors.grey.shade300,
                                            child: Text(
                                              '${p + 1}',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w800,
                                                color: p == _activePageIndex
                                                    ? Colors.white
                                                    : Colors.grey.shade800,
                                              ),
                                            ),
                                          ),
                                          label: Text(
                                            'Pg ${p + 1}: ${_selectedPageSis[p] ?? '—'}',
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          selected: p == _activePageIndex,
                                          onSelected: (_) => _selectPageChip(p),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                    ],
                                  ),
                                ],

                                const SizedBox(height: 12),

                                // Tactile SI Wheel Picker with -1 / +1 buttons
                                Container(
                                  height: 186,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF6F5FC),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: const Color(0xFFD6D1F5),
                                    ),
                                  ),
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      // Center selection highlight bar
                                      Container(
                                        height: _wheelItemExtent,
                                        margin: const EdgeInsets.symmetric(
                                          horizontal: 46,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: const Color(0xFF4A3FB5),
                                            width: 1.6,
                                          ),
                                          boxShadow: [
                                            BoxShadow(
                                              color: const Color(0xFF4A3FB5)
                                                  .withValues(alpha: 0.12),
                                              blurRadius: 8,
                                              offset: const Offset(0, 2),
                                            ),
                                          ],
                                        ),
                                      ),

                                      // Wheel
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 48,
                                        ),
                                        child: ListWheelScrollView.useDelegate(
                                          controller: _wheelController,
                                          itemExtent: _wheelItemExtent,
                                          diameterRatio: 1.45,
                                          perspective: 0.003,
                                          physics:
                                              const FixedExtentScrollPhysics(),
                                          onSelectedItemChanged:
                                              _onWheelIndexChanged,
                                          childDelegate:
                                              ListWheelChildBuilderDelegate(
                                            childCount: options.length,
                                            builder: (ctx, idx) {
                                              final opt = options[idx];
                                              final isSelected =
                                                  _selectedPageSis[
                                                          _activePageIndex] ==
                                                      opt.formatted;
                                              final isNext =
                                                  nextExpected == opt.formatted;
                                              return Center(
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Text(
                                                      opt.formatted,
                                                      style: TextStyle(
                                                        fontSize:
                                                            isSelected ? 22 : 16,
                                                        fontWeight: isSelected
                                                            ? FontWeight.w900
                                                            : FontWeight.w600,
                                                        color: isSelected
                                                            ? const Color(
                                                                0xFF1F1A4B,
                                                              )
                                                            : Colors
                                                                .grey.shade500,
                                                        fontFeatures: const [
                                                          FontFeature
                                                              .tabularFigures(),
                                                        ],
                                                      ),
                                                    ),
                                                    if (opt
                                                        .isCurrentlyAssignedToTarget) ...[
                                                      const SizedBox(width: 6),
                                                      _WheelTag(
                                                        label: 'CURRENT',
                                                        bg: Colors
                                                            .indigo.shade100,
                                                        fg: Colors
                                                            .indigo.shade900,
                                                      ),
                                                    ] else if (opt
                                                        .isReleasedGap) ...[
                                                      const SizedBox(width: 6),
                                                      _WheelTag(
                                                        label: 'SKIPPED',
                                                        bg: Colors
                                                            .amber.shade100,
                                                        fg: Colors
                                                            .amber.shade900,
                                                      ),
                                                    ] else if (isNext) ...[
                                                      const SizedBox(width: 6),
                                                      _WheelTag(
                                                        label: 'NEXT',
                                                        bg: Colors
                                                            .teal.shade100,
                                                        fg: Colors
                                                            .teal.shade900,
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ),

                                      // Left -1 nudge button
                                      Positioned(
                                        left: 4,
                                        child: IconButton(
                                          tooltip: 'Previous SI',
                                          onPressed: _isConfirming
                                              ? null
                                              : () => _nudgeWheel(-1),
                                          icon: Icon(
                                            Icons.remove_circle_outline,
                                            color: Colors.deepPurple.shade700,
                                          ),
                                        ),
                                      ),

                                      // Right +1 nudge button
                                      Positioned(
                                        right: 4,
                                        child: IconButton(
                                          tooltip: 'Next SI',
                                          onPressed: _isConfirming
                                              ? null
                                              : () => _nudgeWheel(1),
                                          icon: Icon(
                                            Icons.add_circle_outline,
                                            color: Colors.deepPurple.shade700,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                const SizedBox(height: 12),

                                // Action buttons
                                Row(
                                  children: [
                                    if (widget.allowCancel &&
                                        widget.onCancel != null) ...[
                                      Expanded(
                                        flex: 2,
                                        child: OutlinedButton(
                                          onPressed: _isConfirming
                                              ? null
                                              : widget.onCancel,
                                          child: const Text('Cancel'),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    Expanded(
                                      flex: 4,
                                      child: FilledButton.icon(
                                        style: FilledButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFF4A3FB5),
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 13,
                                          ),
                                        ),
                                        onPressed: _isConfirming
                                            ? null
                                            : _handleConfirm,
                                        icon: _isConfirming
                                            ? const SizedBox(
                                                width: 16,
                                                height: 16,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: Colors.white,
                                                ),
                                              )
                                            : const Icon(
                                                Icons.check_circle_outline,
                                                size: 19,
                                              ),
                                        label: Text(
                                          _isConfirming
                                              ? 'Saving SI...'
                                              : (selectedSummary.isNotEmpty
                                                  ? 'Confirm SI ($selectedSummary)'
                                                  : 'Confirm SI'),
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNoBookletsFallback(BuildContext context) {
    final noBooklets = !_bookletState.hasBooklets;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.amber.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: Colors.amber.shade900,
                size: 22,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  noBooklets
                      ? 'No SI Booklet Synced Yet'
                      : 'Not Enough SI Pages Remaining',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.amber.shade900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            noBooklets
                ? 'Ask your Encoder to add your SI booklet, then tap Sync Booklets. You may still view this invoice unassigned and set the SI later.'
                : 'This invoice requires $_pageCount page(s), but only ${_allOptions.length} unused SI number(s) remain in your active booklets.',
            style: TextStyle(
              fontSize: 12,
              color: Colors.amber.shade900,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 12),
          if (widget.onSyncBookletsRequested != null) ...[
            FilledButton.tonalIcon(
              onPressed: _isSyncingBooklets ? null : _handleSyncBooklets,
              icon: _isSyncingBooklets
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync, size: 17),
              label: Text(
                _isSyncingBooklets ? 'Syncing Booklets...' : 'Sync Booklets',
              ),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton(
            onPressed: widget.onContinueUnassigned ?? widget.onCancel,
            child: const Text('Continue Unassigned'),
          ),
        ],
      ),
    );
  }
}

class _WheelTag extends StatelessWidget {
  final String label;
  final Color bg;
  final Color fg;

  const _WheelTag({
    required this.label,
    required this.bg,
    required this.fg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          color: fg,
        ),
      ),
    );
  }
}

