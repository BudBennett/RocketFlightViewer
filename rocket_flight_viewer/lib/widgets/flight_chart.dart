import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../models/lps22hb.dart' as lps22hb;
import '../models/flight_attitude.dart';
import '../models/flight_data.dart';
import '../utils/theme_utils.dart';
import 'flight_replay.dart';

class FlightChart extends StatefulWidget {
  final FlightData data;
  final bool useImperial;
  final FlightData? data2;
  final void Function(Color colorA, Color colorB)? onColorsChanged;

  const FlightChart({
    super.key,
    required this.data,
    this.useImperial = true,
    this.data2,
    this.onColorsChanged,
  });

  @override
  State<FlightChart> createState() => _FlightChartState();
}

class _FlightChartState extends State<FlightChart>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  static const _altColorA   = Colors.blue;
  static const _altColorB   = Colors.pinkAccent;
  static const _accelColorA = Colors.orange;
  static const _accelColorB = Colors.teal;
  static const _leanColorA  = Colors.purpleAccent;
  static const _leanColorB  = Colors.lightGreen;
  static const _rollColor   = Colors.amber;

  Color get _colorA => switch (_tabs.index) {
        0 => _altColorA, 1 => _accelColorA, _ => _leanColorA };
  Color get _colorB => switch (_tabs.index) {
        0 => _altColorB, 1 => _accelColorB, _ => _leanColorB };

  // Zoom state — null means "use data range"
  double? _zoomMinX, _zoomMaxX;
  double? _zoomMinY, _zoomMaxY;

  // Rubber band selection state
  Offset? _selStart;
  Offset? _selCurrent;

  bool get _isZoomed =>
      _zoomMinX != null || _zoomMaxX != null ||
      _zoomMinY != null || _zoomMaxY != null;

  bool get _isComparing =>
      widget.data2 != null && !widget.data2!.isEmpty;

  void _resetZoom() => setState(() {
        _zoomMinX = _zoomMaxX = _zoomMinY = _zoomMaxY = null;
      });

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging) {
        _resetZoom();
        widget.onColorsChanged?.call(_colorA, _colorB);
      }
    });
  }

  @override
  void didUpdateWidget(FlightChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data2 != widget.data2) _resetZoom();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: 'Altitude'),
            Tab(text: 'Acceleration'),
            Tab(text: 'Flight Path'),
            Tab(text: '3D Replay'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _buildAltitudeChart(),
              _buildAccelChart(),
              _buildFlightPathChart(),
              FlightReplay(
                data: widget.data,
                data2: _isComparing ? widget.data2 : null,
                useImperial: widget.useImperial,
                colorA: _leanColorA,
                colorB: _leanColorB,
              ),
            ],
          ),
        ),
        if (!_isComparing) _buildSummaryRow(),
      ],
    );
  }

  Widget _buildAltitudeChart() {
    final samples = widget.data.samples;
    if (samples.isEmpty) return const Center(child: Text('No data'));

    final scale = widget.useImperial ? 3.28084 : 1.0;
    final unit  = widget.useImperial ? 'ft' : 'm';
    final label = 'Altitude above launch ($unit)';

    // Always recomputed from raw pressure against FlightData.groundRawPress
    // (the averaged, motion-filtered pre-launch reading) — never trust an
    // altitude column stored in an older CSV export, so this always agrees
    // with the Max Altitude stat for the same flight.
    final groundRawPress = widget.data.groundRawPress;
    final spotsA = samples.map((s) {
      final alt = lps22hb.altitudeM(s.rawPress, groundRawPress);
      return FlSpot(widget.data.shiftedTimeSec(s), alt * scale);
    }).toList();

    List<FlSpot> spotsB = const [];
    if (_isComparing) {
      final s2 = widget.data2!.samples;
      final groundRawPress2 = widget.data2!.groundRawPress;
      spotsB = s2.map((s) {
        final alt = lps22hb.altitudeM(s.rawPress, groundRawPress2);
        return FlSpot(widget.data2!.shiftedTimeSec(s), alt * scale);
      }).toList();
    }

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: secondaryTextColor(context))),
          const SizedBox(height: 4),
          Expanded(
            child: _lineChart(
              spotsA, _altColorA, unit,
              spotsB: spotsB, colorB: _altColorB,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccelChart() {
    final samples = widget.data.samples;
    if (samples.isEmpty) return const Center(child: Text('No data'));

    final spotsA = samples
        .map((s) => FlSpot(widget.data.shiftedTimeSec(s), s.accelMagG))
        .toList();
    final spotsB = _isComparing
        ? widget.data2!.samples
            .map((s) => FlSpot(widget.data2!.shiftedTimeSec(s), s.accelMagG))
            .toList()
        : const <FlSpot>[];

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Acceleration magnitude (g)',
              style: TextStyle(fontSize: 11, color: secondaryTextColor(context))),
          const SizedBox(height: 4),
          Expanded(
            child: _lineChart(
              spotsA, _accelColorA, 'g',
              spotsB: spotsB, colorB: _accelColorB,
            ),
          ),
        ],
      ),
    );
  }

  // Lean (left axis) and roll rate (right axis), ignition → ejection.
  // Comparing: lean of both flights only (roll for two flights is too busy).
  Widget _buildFlightPathChart() {
    final attA = FlightAttitude.compute(widget.data);
    final attB = _isComparing ? FlightAttitude.compute(widget.data2!) : null;
    final muted = TextStyle(fontSize: 11, color: secondaryTextColor(context));

    if (!attA.hasCurves && (attB == null || !attB.hasCurves)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(attA.unavailableReason, textAlign: TextAlign.center),
        ),
      );
    }

    List<FlSpot> leanSpots(FlightAttitude a) => a.hasCurves
        ? [for (var i = 0; i < a.timeSec.length; i++) FlSpot(a.timeSec[i], a.leanDeg[i])]
        : const [];
    final spotsA = leanSpots(attA);
    final spotsB = attB == null ? const <FlSpot>[] : leanSpots(attB);

    // Roll angle (degrees turned since ignition) is drawn on the lean
    // scale: its range [rLo, rHi] maps onto [0, leanTop]; the right-axis
    // labels map back. Angle, not rate — people can picture an angle.
    List<FlSpot> spotsR = const [];
    double Function(double)? rollAt;
    if (!_isComparing && attA.hasCurves) {
      final leanTop = math.max(10.0, attA.leanDeg.reduce(math.max) * 1.1);
      var rLo = math.min(0.0, attA.rollDeg.reduce(math.min));
      var rHi = math.max(0.0, attA.rollDeg.reduce(math.max));
      if (rHi - rLo < 30) {
        final mid = (rHi + rLo) / 2;
        rLo = mid - 15;
        rHi = mid + 15;
      }
      final span = rHi - rLo;
      double toY(double r) => (r - rLo) / span * leanTop;
      rollAt = (y) => y / leanTop * span + rLo;
      spotsR = [
        for (var i = 0; i < attA.timeSec.length; i++)
          FlSpot(attA.timeSec[i], toY(attA.rollDeg[i]))
      ];
    }

    String note(FlightAttitude a, String who) {
      if (!a.hasCurves) return '$who${a.unavailableReason}';
      return '${who}ignition → ${a.endLabel}';
    }
    // Curves are always drawn; anything that makes them less trustworthy is
    // listed in red above the plot.
    final warnings = [
      for (final (a, who) in [(attA, _isComparing ? 'A: ' : ''), if (attB != null) (attB, 'B: ')])
        for (final w in a.warnings) '$who⚠ $w',
    ];

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(spacing: 16, children: [
            Text('Lean — angle from vertical (°)',
                style: muted.copyWith(color: _isComparing ? null : _leanColorA)),
            if (spotsR.isNotEmpty)
              Text('Roll about long axis — degrees turned since ignition (right axis)',
                  style: muted.copyWith(color: _rollColor)),
          ]),
          Text(_isComparing
              ? '${note(attA, 'A: ')}\n${note(attB!, 'B: ')}'
              : note(attA, ''),
              style: muted),
          for (final w in warnings)
            Text(w,
                style: muted.copyWith(
                    color: Theme.of(context).colorScheme.error,
                    fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Expanded(
            child: spotsA.isEmpty && spotsB.isEmpty
                ? const SizedBox()
                : _lineChart(
                    spotsA.isNotEmpty ? spotsA : spotsB,
                    spotsA.isNotEmpty ? _leanColorA : _leanColorB,
                    '°',
                    spotsB: spotsA.isNotEmpty ? spotsB : const [],
                    colorB: _leanColorB,
                    spotsR: spotsR,
                    colorR: _rollColor,
                    rightValue: rollAt,
                    rightUnit: '°',
                    nameA: _isComparing ? null : 'Lean',
                    nameR: 'Roll',
                  ),
          ),
        ],
      ),
    );
  }

  Widget _lineChart(
    List<FlSpot> spotsA,
    Color colorA,
    String yUnit, {
    List<FlSpot> spotsB = const [],
    Color colorB = Colors.red,
    // Optional second quantity drawn on the same y range; rightValue maps a
    // y value back to its own units for the right axis and tooltip.
    List<FlSpot> spotsR = const [],
    Color colorR = Colors.amber,
    double Function(double y)? rightValue,
    String rightUnit = '',
    // Tooltip names; null = "A"/"B" when comparing, none otherwise.
    String? nameA,
    String? nameB,
    String nameR = '',
  }) {
    LineChartBarData bar(List<FlSpot> spots, Color c, double w) =>
        LineChartBarData(
          spots: spots,
          isCurved: false,
          color: c,
          barWidth: w,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(show: false),
        );
    if (spotsA.isEmpty) return const SizedBox();

    // Data range is the union of both datasets.
    final dataMinX = spotsB.isEmpty
        ? spotsA.first.x
        : math.min(spotsA.first.x, spotsB.first.x);
    final dataMaxX = spotsB.isEmpty
        ? spotsA.last.x
        : math.max(spotsA.last.x, spotsB.last.x);
    final allY = [
      ...spotsA.map((s) => s.y),
      ...spotsB.map((s) => s.y),
      ...spotsR.map((s) => s.y),
    ];
    final dataMinY = allY.reduce(math.min);
    final dataMaxY = allY.reduce(math.max);
    final yPad = (dataMaxY - dataMinY) * 0.05;

    final viewMinX = _zoomMinX ?? dataMinX;
    final viewMaxX = _zoomMaxX ?? dataMaxX;
    final viewMinY = (_zoomMinY ?? dataMinY) - yPad;
    final viewMaxY = (_zoomMaxY ?? dataMaxY) + yPad;

    // Explicit tick spacing + matching label precision, instead of
    // fl_chart's default auto-interval + a fixed 1-decimal label: when
    // zoomed in, the default interval can land closer together than 0.1
    // apart, so consecutive ticks rounded to 1 decimal render as visually
    // duplicate labels (e.g. "0.1  0.1  0.2  0.2"). Deriving both from the
    // same "nice" step keeps them in sync at any zoom level.
    final xStep = _niceStep(viewMaxX - viewMinX);
    final yStep = _niceStep(viewMaxY - viewMinY);
    final xDecimals = _decimalsForStep(xStep);
    final yDecimals = _decimalsForStep(yStep);

    // Approximate chart area margins within the widget.
    // Left = y-axis reserved size; bottom = x-axis reserved + axis name label.
    const leftMargin   = 56.0;
    final rightMargin  = rightValue != null ? 52.0 : 8.0;
    const topMargin    = 8.0;
    const bottomMargin = 52.0;

    return LayoutBuilder(builder: (context, constraints) {
      final chartW = constraints.maxWidth  - leftMargin - rightMargin;
      final chartH = constraints.maxHeight - topMargin  - bottomMargin;

      double toDataX(double px) {
        if (chartW <= 0) return viewMinX;
        final frac = ((px - leftMargin) / chartW).clamp(0.0, 1.0);
        return viewMinX + frac * (viewMaxX - viewMinX);
      }

      double toDataY(double py) {
        if (chartH <= 0) return viewMinY;
        final frac = ((py - topMargin) / chartH).clamp(0.0, 1.0);
        // Y axis: top = max, bottom = min
        return viewMaxY - frac * (viewMaxY - viewMinY);
      }

      return Stack(
        children: [
          // Listener captures raw pointer events before the gesture arena,
          // so it works even though fl_chart claims the pan gesture internally.
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) {
              if (e.kind == PointerDeviceKind.mouse &&
                  e.buttons == kPrimaryMouseButton) {
                setState(() {
                  _selStart   = e.localPosition;
                  _selCurrent = e.localPosition;
                });
              }
            },
            onPointerMove: (e) {
              if (_selStart != null) {
                setState(() => _selCurrent = e.localPosition);
              }
            },
            onPointerUp: (e) {
              final s = _selStart;
              final c = _selCurrent;
              if (s != null && c != null) {
                final x1 = toDataX(s.dx); final x2 = toDataX(c.dx);
                final y1 = toDataY(s.dy); final y2 = toDataY(c.dy);
                final newMinX = math.min(x1, x2);
                final newMaxX = math.max(x1, x2);
                final newMinY = math.min(y1, y2);
                final newMaxY = math.max(y1, y2);
                if ((newMaxX - newMinX) > 0.01 && (newMaxY - newMinY) > 0.001) {
                  setState(() {
                    _zoomMinX = newMinX.clamp(dataMinX, dataMaxX);
                    _zoomMaxX = newMaxX.clamp(dataMinX, dataMaxX);
                    _zoomMinY = newMinY;
                    _zoomMaxY = newMaxY;
                  });
                }
              }
              setState(() { _selStart = null; _selCurrent = null; });
            },
            child: LineChart(
              LineChartData(
                minX: viewMinX,
                maxX: viewMaxX,
                minY: viewMinY,
                maxY: viewMaxY,
                clipData: const FlClipData.all(),
                gridData: const FlGridData(show: true),
                borderData: FlBorderData(show: true),
                lineTouchData: LineTouchData(
                  touchTooltipData: LineTouchTooltipData(
                    // Background uses fl_chart's default (Colors.blueGrey.darken(15)),
                    // always dark regardless of theme — unchanged from before.
                    // One combined box: a labelled, line-coloured row per
                    // series (A, B, R order), then the time at the bottom.
                    // fl_chart wants one item per touched spot — the first
                    // carries everything, the rest are null.
                    getTooltipItems: (touched) {
                      if (touched.isEmpty) return [];
                      // Force white text only in light mode, where the ambient
                      // text color is dark and unreadable on the dark tooltip bg.
                      final isDark = Theme.of(context).brightness == Brightness.dark;
                      final base = TextStyle(fontSize: 11, color: isDark ? null : Colors.white);
                      final rIndex = spotsR.isEmpty ? -1 : (spotsB.isNotEmpty ? 2 : 1);
                      final sorted = [...touched]..sort((a, b) => a.barIndex.compareTo(b.barIndex));
                      final spans = <TextSpan>[];
                      for (final s in sorted) {
                        final isR = s.barIndex == rIndex;
                        final name = isR
                            ? nameR
                            : s.barIndex == 0
                                ? (nameA ?? (spotsB.isNotEmpty ? 'A' : ''))
                                : (nameB ?? 'B');
                        final value = isR
                            ? '${rightValue!(s.y).toStringAsFixed(0)}$rightUnit'
                            : '${s.y.toStringAsFixed(2)} $yUnit';
                        spans.add(TextSpan(
                          text: '${spans.isEmpty ? '' : '\n'}'
                              '${name.isEmpty ? '' : '$name: '}$value',
                          style: base.copyWith(
                              color: isR ? colorR : s.barIndex == 0 ? colorA : colorB,
                              fontWeight: FontWeight.w600),
                        ));
                      }
                      spans.add(TextSpan(
                          text: '\nt = ${touched.first.x.toStringAsFixed(2)} s', style: base));
                      return [
                        LineTooltipItem('', base, children: spans),
                        for (var i = 1; i < touched.length; i++) null,
                      ];
                    },
                  ),
                ),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false)),
                  rightTitles: rightValue == null
                      ? const AxisTitles(sideTitles: SideTitles(showTitles: false))
                      : AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 44,
                            interval: yStep,
                            getTitlesWidget: (v, _) => Text(
                                rightValue(v).toStringAsFixed(0),
                                style: TextStyle(fontSize: 10, color: colorR)),
                          ),
                        ),
                  bottomTitles: AxisTitles(
                    axisNameWidget: const Text('Time (s)',
                        style: TextStyle(fontSize: 11)),
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 28,
                      interval: xStep,
                      getTitlesWidget: (v, _) {
                        return Text(v.toStringAsFixed(xDecimals),
                            style: const TextStyle(fontSize: 10));
                      },
                    ),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 52,
                      interval: yStep,
                      getTitlesWidget: (v, _) {
                        // Two y axes: colour each axis's labels like its line.
                        return Text(v.toStringAsFixed(yDecimals),
                            style: TextStyle(
                                fontSize: 10,
                                color: rightValue != null ? colorA : null));
                      },
                    ),
                  ),
                ),
                lineBarsData: [
                  bar(spotsA, colorA, 1.5),
                  if (spotsB.isNotEmpty) bar(spotsB, colorB, 1.5),
                  if (spotsR.isNotEmpty) bar(spotsR, colorR, 1.2),
                ],
              ),
            ),
          ),

          // Rubber-band selection box
          if (_selStart != null && _selCurrent != null)
            Positioned.fromRect(
              rect: Rect.fromPoints(_selStart!, _selCurrent!),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.blue.withOpacity(0.15),
                  border: Border.all(color: Colors.blue.shade400, width: 1.5),
                ),
              ),
            ),

          // Reset zoom button — only shown when zoomed
          if (_isZoomed)
            Positioned(
              top: 4,
              right: 4,
              child: ElevatedButton.icon(
                onPressed: _resetZoom,
                icon: const Icon(Icons.zoom_out_map, size: 14),
                label: const Text('Reset', style: TextStyle(fontSize: 11)),
                style: ElevatedButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
        ],
      );
    });
  }

  // Picks a "nice" grid step (1, 2, or 5 * 10^n) targeting ~6 ticks across
  // the given axis range, so tick values stay evenly spaced and legible at
  // any zoom level.
  static double _niceStep(double range, {int targetTicks = 6}) {
    if (range <= 0) return 1.0;
    final rough = range / targetTicks;
    final exponent = (math.log(rough) / math.ln10).floor();
    final magnitude = math.pow(10, exponent).toDouble();
    final residual = rough / magnitude;
    final double niceResidual;
    if (residual < 1.5) {
      niceResidual = 1;
    } else if (residual < 3.5) {
      niceResidual = 2;
    } else if (residual < 7.5) {
      niceResidual = 5;
    } else {
      niceResidual = 10;
    }
    return niceResidual * magnitude;
  }

  // Decimal places needed so consecutive multiples of `step` never round to
  // the same displayed label. _niceStep always returns {1,2,5} * 10^n, so
  // this is just -n (clamped to 0 for whole-number steps).
  static int _decimalsForStep(double step) {
    if (step <= 0) return 0;
    final exponent = (math.log(step) / math.ln10).floor();
    return math.max(0, -exponent);
  }

  Widget _buildSummaryRow() {
    final meta = widget.data.metadata;
    final n = meta.totalCount;
    final fastSec =
        (meta.fastCount * meta.fastPeriodMs / 1000).toStringAsFixed(1);
    final totalSec = widget.data.samples.isNotEmpty
        ? widget.data.shiftedTimeSec(widget.data.samples.last).toStringAsFixed(1)
        : '—';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Text(
        '$n samples  •  ${meta.fastPeriodMs}ms fast / ${meta.slowPeriodMs}ms slow'
        '  •  fast: ${fastSec}s  •  total: ${totalSec}s',
        style: TextStyle(fontSize: 11, color: secondaryTextColor(context)),
      ),
    );
  }
}
