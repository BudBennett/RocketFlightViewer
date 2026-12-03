import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rocket_flight_viewer/models/flight_stats.dart';
import 'package:rocket_flight_viewer/widgets/chart_stats_layout.dart';
import 'package:rocket_flight_viewer/widgets/flight_chart.dart';
import 'package:rocket_flight_viewer/widgets/stats_widget.dart';
import 'flight_attitude_test.dart' show synth;

void main() {
  for (final compare in [false, true]) {
    // Content areas: laptop at 150% / 125% scaling, default window, narrow,
    // desktop.
    for (final size in const [
      Size(1280, 520), Size(1536, 680), Size(1280, 440), Size(800, 600),
      Size(1800, 1100), Size(1000, 600), Size(600, 400), Size(500, 220),
    ]) {
      testWidgets('chart and stats both usable $size compare=$compare', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final data = synth();
        final stats = FlightStats.fromData(data);
        await t.pumpWidget(MaterialApp(
          home: Scaffold(
            body: ChartStatsLayout(
              sidePanelWidth: compare ? 560 : 380,
              chart: FlightChart(
                  data: data, useImperial: true, data2: compare ? data : null),
              stats: StatsWidget(stats: stats, stats2: compare ? stats : null),
            ),
          ),
        ));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(t.getSize(find.byType(FlightChart)).height, greaterThan(300));
        if (size.height < 850) {
          // Short window: stats stay to the right of the chart.
          expect(t.getTopLeft(find.byType(StatsWidget)).dx,
              greaterThanOrEqualTo(t.getTopRight(find.byType(FlightChart)).dx));
          // The horizontal scroll bar is on screen exactly when needed.
          final fits = size.width >= 500 + (compare ? 560 : 380);
          final shown = t.widgetList<Scrollbar>(find.byType(Scrollbar))
              .where((s) => s.thumbVisibility == true).length;
          if (!fits) expect(shown, greaterThanOrEqualTo(2));
        }
        // The last stats row can be scrolled into view.
        await t.ensureVisible(find.text('Max roll rate'));
        await t.pumpAndSettle();
        expect(find.text('Max roll rate').hitTestable(), findsOneWidget);
        // The chart keeps its tab when the layout switches.
        await t.ensureVisible(find.text('3D Replay'));
        await t.pumpAndSettle();
        await t.tap(find.text('3D Replay'));
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(1800, 1100);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final tabs = t.widget<TabBar>(find.byType(TabBar));
        expect(tabs.controller!.index, 3);
      });
    }
  }
}
