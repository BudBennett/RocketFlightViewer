import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Desktop layout for a flight: chart plus stats with a Hide/Show toggle.
///
/// Tall windows: stats under the chart. Short windows (laptops): stats always
/// to the right of the chart; if the window is too small for both, the whole
/// area scrolls (horizontally and vertically). The stats also scroll on their
/// own, so they can never squeeze the chart out of view.
class ChartStatsLayout extends StatefulWidget {
  final Widget chart;
  final Widget? stats;

  /// Width of the stats panel when it sits beside the chart.
  final double sidePanelWidth;

  const ChartStatsLayout({
    super.key,
    required this.chart,
    required this.stats,
    this.sidePanelWidth = 380,
  });

  @override
  State<ChartStatsLayout> createState() => _ChartStatsLayoutState();
}

class _ChartStatsLayoutState extends State<ChartStatsLayout> {
  /// Below this height, stats move beside the chart.
  static const double _stackedMinHeight = 850;
  static const double _minChartWidth = 500;
  static const double _minHeight = 320;
  static const double _scrollbarSpace = 14;

  bool _statsVisible = true;
  final _scroll = ScrollController();
  final _hScroll = ScrollController();
  final _vScroll = ScrollController();
  // Keeps the chart's tab/zoom/replay state when the layout switches.
  final _chartKey = GlobalKey();

  @override
  void dispose() {
    _scroll.dispose();
    _hScroll.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final chart = KeyedSubtree(key: _chartKey, child: widget.chart);
      if (widget.stats == null) return chart;

      final beside = box.maxHeight < _stackedMinHeight;
      final stats = Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: widget.stats,
        ),
      );

      if (beside) {
        return Column(children: [
          Expanded(child: _beside(chart, stats)),
          _toggle(context),
        ]);
      }
      return Column(children: [
        Expanded(child: chart),
        _toggle(context),
        if (_statsVisible)
          ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: math.max(box.maxHeight * 0.4, box.maxHeight - 400)),
            child: stats,
          ),
      ]);
    });
  }

  Widget _beside(Widget chart, Widget stats) {
    return LayoutBuilder(builder: (context, box) {
      final minW = _minChartWidth + (_statsVisible ? widget.sidePanelWidth : 0);
      final hBar = box.maxWidth < minW;
      final vBar = box.maxHeight < _minHeight + (hBar ? _scrollbarSpace : 0);
      final w = math.max(box.maxWidth, minW);
      final h = math.max(
          box.maxHeight - (hBar ? _scrollbarSpace : 0), _minHeight);
      // Both scrollbars sit outside both scroll views so they stay on screen.
      return Scrollbar(
        controller: _hScroll,
        thumbVisibility: hBar,
        notificationPredicate: (n) => n.depth == 0,
        child: Scrollbar(
          controller: _vScroll,
          thumbVisibility: vBar,
          notificationPredicate: (n) => n.depth == 1,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
            child: SingleChildScrollView(
              controller: _hScroll,
              scrollDirection: Axis.horizontal,
              child: SingleChildScrollView(
                controller: _vScroll,
                child: Padding(
                  padding: EdgeInsets.only(bottom: hBar ? _scrollbarSpace : 0),
                  child: SizedBox(
                    width: w,
                    height: h,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: chart),
                        if (_statsVisible)
                          SizedBox(width: widget.sidePanelWidth, child: stats),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _toggle(BuildContext context) {
    final color = Theme.of(context).colorScheme.outline;
    return InkWell(
      onTap: () => setState(() => _statsVisible = !_statsVisible),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Icon(_statsVisible ? Icons.expand_less : Icons.expand_more,
                size: 16, color: color),
            const SizedBox(width: 4),
            Text(_statsVisible ? 'Hide Stats' : 'Show Stats',
                style: TextStyle(fontSize: 12, color: color)),
          ],
        ),
      ),
    );
  }
}
