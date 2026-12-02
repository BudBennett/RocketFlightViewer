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
FlightData synth({
  double pitchDps = 0,
  double scatterDeg = 0,
  double rollDps = 100,
  List<double> bias = const [0, 0, 0], // gyro zero-rate offset, dps
  bool igniterJolt = false, // pad jolt 220-60 ms before t=0 (seen 2026-11-30)
  bool handHeld = false,    // pad gyro wobbling the whole time
}) {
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

  List<double> plusBias(List<double> g) => [for (var k = 0; k < 3; k++) g[k] + bias[k]];
  final samples = <FlightSample>[];
  for (var i = -25; i < 0; i++) {
    var acc = up;
    var gyro = [0.0, 0.0, 0.0];
    if (handHeld) {
      gyro = [30 * sin(i * 1.3), 20 * cos(i * 0.9), 25 * sin(i * 0.7)];
    } else if (igniterJolt && i >= -11 && i <= -3) {
      // Rocket rattles on the rod: big gyro swings, accel tipped ~15°.
      final sgn = i.isEven ? 1.0 : -1.0;
      gyro = [for (final c in axis) 40 * sgn * c];
      acc = unit([for (var k = 0; k < 3; k++) up[k] + 0.27 * sgn * p[k]]);
    }
    samples.add(s(i * 20, acc, plusBias(gyro)));
  }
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
    samples.add(s(t, acc, plusBias(gyro)));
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

  test('3D orientation agrees with lean and roll', () {
    double dot(List<double> a, List<double> b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    final att = FlightAttitude.compute(synth(pitchDps: -20));
    expect(att.noseWorld.length, att.timeSec.length);
    for (var i = 0; i < att.timeSec.length; i++) {
      expect(dot(att.noseWorld[i], att.finWorld[i]), closeTo(0, 1e-6));
      expect(acos(att.noseWorld[i][2].clamp(-1.0, 1.0)) * 180 / pi,
          closeTo(att.leanDeg[i], 1e-4));
    }
    // Starts leaning toward +x by the rod angle.
    expect(att.noseWorld.first[0], closeTo(sin(10 * pi / 180), 0.004));
    expect(att.noseWorld.first[1], closeTo(0, 1e-6));

    // Pure roll: the fin turns right-handed about a nose that stays put.
    final spin = FlightAttitude.compute(synth());
    final n = spin.noseWorld.last, f0 = spin.finWorld.first, f1 = spin.finWorld.last;
    expect(dot(n, spin.noseWorld.first), closeTo(1, 1e-4));
    final turned = atan2(dot(cross(f0, f1), n), dot(f0, f1)) * 180 / pi;
    expect(turned, closeTo(spin.rollDeg.last, 0.3));
  });

  test('scattered boost direction = payload shifted', () {
    final att = FlightAttitude.compute(synth(scatterDeg: 30));
    expect(att.status, AttitudeStatus.shifted);
    expect(att.ok, isFalse);        // stats withhold the numbers
    expect(att.hasCurves, isTrue);  // the chart still draws them (dashed)
  });

  test('igniter jolt before thrust: bias and "up" from the still stretch', () {
    // Before the fix the jolt samples were averaged in: std > 2 dps → no
    // bias, and the tipped accel skewed the pad "up".
    final d = synth(bias: [-2.2, 0.25, -0.15], igniterJolt: true);
    expect(d.padStillRange, (0, 14));
    final b = d.imu.gyroBias!;
    expect(b.bx * gyroDpsPerLsb, closeTo(-2.2, 0.02));
    expect(b.by * gyroDpsPerLsb, closeTo(0.25, 0.02));
    expect(b.bz * gyroDpsPerLsb, closeTo(-0.15, 0.02));
    final att = FlightAttitude.compute(d);
    expect(att.biasCorrected, isTrue);
    expect(att.warnings, isEmpty);
    expect(att.launchLeanDeg!, closeTo(10, 0.2));
    expect(att.maxRollRateDps!, closeTo(100, 0.5));
  });

  test('hand-held pad wobble: no bias', () {
    final d = synth(handHeld: true);
    expect(d.padStillRange, isNull);
    expect(d.imu.gyroBias, isNull);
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
