import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:rocket_flight_viewer/models/flight_attitude.dart';
import 'package:rocket_flight_viewer/models/flight_data.dart';
import 'package:rocket_flight_viewer/models/flight_sample.dart';
import 'package:rocket_flight_viewer/models/imu_cal.dart';

List<double> unit(List<double> v) {
  final m = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
  return [v[0] / m, v[1] / m, v[2] / m];
}

List<double> cross(List<double> a, List<double> b) =>
    [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];

/// Synthetic flight. The payload sits at an odd angle in the airframe: the
/// rocket's axis is [axis] in payload coordinates. Rod leaned 10°.
/// Boost 0-0.5 s at 5 g spinning 100 °/s about the axis; coast to 2 s with
/// [pitchDps] about axis×up for the first second; ejection spike at 2 s.
FlightData synth({double pitchDps = 0, double scatterDeg = 0, double rollDps = 100}) {
  final axis = unit([1, 2, -0.5]);
  final q = unit(cross(axis, [0, 0, 1]));
  const lean0 = 10 * pi / 180;
  final up = [for (var k = 0; k < 3; k++) cos(lean0) * axis[k] + sin(lean0) * q[k]];
  final p = unit(cross(axis, up));
  final r = Random(5);

  int a(double g) => (g * accelNominalCountsPerG).round();
  int w(double dps) => (dps / gyroDpsPerLsb).round();
  FlightSample s(int t, List<double> accG, List<double> gyroDps) => FlightSample(
      timeMs: t, rawPress: 3400000,
      accelX: a(accG[0]), accelY: a(accG[1]), accelZ: a(accG[2]),
      gyroX: w(gyroDps[0]), gyroY: w(gyroDps[1]), gyroZ: w(gyroDps[2]));

  final samples = <FlightSample>[
    for (var i = -25; i < 0; i++) s(i * 20, up, [0, 0, 0]),
  ];
  for (var t = 0; t <= 2000; t += 20) {
    List<double> acc;
    List<double> gyro;
    if (t < 500) {
      var dir = axis;
      if (scatterDeg > 0) {
        final e = scatterDeg * pi / 180 * (r.nextDouble() * 2 - 1);
        dir = unit([for (var k = 0; k < 3; k++) cos(e) * axis[k] + sin(e) * q[k]]);
      }
      acc = [for (final c in dir) 5 * c];
      gyro = [for (final c in axis) rollDps * c];
    } else if (t < 2000) {
      acc = [for (final c in axis) -0.2 * c]; // drag
      gyro = t < 1500 ? [for (final c in p) pitchDps * c] : [0, 0, 0];
    } else {
      acc = [for (final c in axis) 8 * c]; // ejection
      gyro = [0, 0, 0];
    }
    samples.add(s(t, acc, gyro));
  }
  return FlightData.calibrated(
    metadata: FlightMetadata(
        fastPeriodMs: 20, slowPeriodMs: 1000, fastCount: samples.length - 25,
        totalCount: samples.length, preLaunchCount: 25, preLaunchGyro: true),
    samples: samples,
  );
}

void main() {
  test('launch lean and roll rate regardless of payload mounting', () {
    final att = FlightAttitude.compute(synth());
    expect(att.status, AttitudeStatus.ok);
    expect(att.launchLeanDeg!, closeTo(10, 0.2));
    expect(att.maxRollRateDps!, closeTo(100, 0.5));
    // 100 °/s over boost samples 0-480 ms (24 steps = 48°) plus the
    // half-step into coast (1°) = 49°.
    expect(att.rollDeg.first, 0);
    expect(att.rollDeg.last, closeTo(49, 0.2));
    // Pure roll doesn't change lean.
    expect(att.leanDeg.reduce(max), closeTo(10, 0.5));
    expect(att.end, AttitudeEnd.ejection);
    expect(att.timeSec.last, lessThan(2.0)); // stops before the ejection sample
  });

  test('pitch-over during coast changes lean by the integrated angle', () {
    // -20 °/s about axis×up for 1 s tips the nose 20° further from vertical.
    // No roll: a roll would turn the payload-fixed pitch axis away from the
    // lean plane (that's real geometry, and what the integration tracks).
    final att = FlightAttitude.compute(synth(pitchDps: -20, rollDps: 0));
    expect(att.leanDeg.last, closeTo(30, 0.5));
  });

  test('scattered boost direction = payload shifted', () {
    final att = FlightAttitude.compute(synth(scatterDeg: 30));
    expect(att.status, AttitudeStatus.shifted);
    expect(att.ok, isFalse);        // stats withhold the numbers
    expect(att.hasCurves, isTrue);  // the chart still draws them (dashed)
  });

  test('flights without pre-launch gyro get no flight path', () {
    final d = synth();
    final old = FlightData(
        metadata: FlightMetadata(
            fastPeriodMs: 20, slowPeriodMs: 1000,
            fastCount: d.metadata.fastCount, totalCount: d.metadata.totalCount,
            preLaunchCount: 25),
        samples: d.samples);
    expect(FlightAttitude.compute(old).status, AttitudeStatus.noGyro);
  });
}
