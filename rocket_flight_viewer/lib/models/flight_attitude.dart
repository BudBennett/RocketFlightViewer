import 'dart:math';

import 'flight_data.dart';
import 'flight_sample.dart';

/// Why there's no (trustworthy) Flight Path for a flight.
enum AttitudeStatus {
  ok,
  noGyro,    // recorded before fw 2.2.0: no pre-launch gyro
  noPad,     // no resting pre-launch samples → no starting "up"
  noBoost,   // too few boost samples to find the rocket's axis
  shifted,   // boost thrust direction scattered: payload moved in the airframe
}

/// Why the attitude window ends where it does.
enum AttitudeEnd { ejection, gyroSaturated, fastPhaseEnd }

/// Lean and roll rate from ignition to ejection (CLAUDE.md item 4b).
///
/// Nothing is assumed about how the payload sits in the airframe:
/// - "up" at the pad = mean resting pre-launch accel (gravity reaction);
/// - the rocket's long axis = mean boost thrust direction (|a| > 2 g) —
///   thrust and drag act along the airframe, gravity isn't sensed in
///   flight. If that direction scatters, the payload moved in the
///   airframe ([AttitudeStatus.shifted]);
/// - "up" is carried through the flight by integrating the bias-corrected
///   gyro; lean = angle between the rocket axis and up, roll rate = gyro
///   about the rocket axis.
/// After ejection the data is a tumble and isn't used.
class FlightAttitude {
  final AttitudeStatus status;
  final AttitudeEnd? end;
  final List<double> timeSec;     // true-ignition-relative (FlightData.shiftedTimeSec)
  final List<double> leanDeg;
  final List<double> rollRateDps; // signed (right-hand about the nose direction)
  /// Roll angle: degrees turned about the rocket axis since ignition
  /// (integrated roll rate, unwrapped — 720 = two full turns). Plotted
  /// instead of the rate: people can picture an angle, not a rate.
  final List<double> rollDeg;
  /// Full orientation for the 3D replay, one per [timeSec] entry: the nose
  /// direction and a fin direction (unit, at right angles) in a world frame
  /// with z up and x toward the launch lean. There is no compass, so the
  /// world heading is arbitrary.
  final List<List<double>> noseWorld;
  final List<List<double>> finWorld;
  final int firstSample;          // FlightData.samples index of timeSec[0]
  final double? launchLeanDeg;
  final double? maxRollRateDps;   // magnitude
  final double? boostScatterDeg;  // RMS spread of the boost thrust direction
  final bool biasCorrected;       // pad gyro bias was measured and removed

  /// Everything that makes these curves less trustworthy, for display.
  final List<String> warnings;

  const FlightAttitude._({
    required this.status,
    this.warnings = const [],
    this.end,
    this.timeSec = const [],
    this.leanDeg = const [],
    this.rollRateDps = const [],
    this.rollDeg = const [],
    this.noseWorld = const [],
    this.finWorld = const [],
    this.firstSample = 0,
    this.launchLeanDeg,
    this.maxRollRateDps,
    this.boostScatterDeg,
    this.biasCorrected = false,
  });

  bool get ok => status == AttitudeStatus.ok;
  /// Curves exist (always, except for flights without pre-launch gyro).
  bool get hasCurves => timeSec.isNotEmpty;

  static const double _boostG = 2.0;        // boost sample: |a| above this
  static const double _burnoutG = 1.3;      // matches FlightStats burnout
  static const double _ejectionG = 3.0;     // post-burnout spike = ejection
  static const double _maxScatterDeg = 10.0;
  static const int _minBoostSamples = 3;
  static const int _gyroClipRaw = 32700;    // ±500 dps full scale ≈ ±32767

  /// Short user-facing reason when [ok] is false (stats table).
  String get unavailableReason => status == AttitudeStatus.noGyro
      ? 'Not available — flight recorded before payload firmware 2.2.0'
      : warnings.isEmpty
          ? ''
          : 'Unreliable — ${warnings.first}';

  String get endLabel => switch (end) {
        AttitudeEnd.ejection => 'ejection',
        AttitudeEnd.gyroSaturated => 'gyro saturated',
        AttitudeEnd.fastPhaseEnd => 'end of fast recording',
        null => '',
      };

  static List<double> _unit(List<double> v) {
    final m = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    return m == 0 ? v : [v[0] / m, v[1] / m, v[2] / m];
  }

  static double _dot(List<double> a, List<double> b) =>
      a[0] * b[0] + a[1] * b[1] + a[2] * b[2];

  static List<double> _cross(List<double> a, List<double> b) => [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
      ];

  /// Any unit vector at right angles to [v].
  static List<double> _perp(List<double> v) =>
      _unit(_cross(v, v[0].abs() < 0.7 ? [1.0, 0.0, 0.0] : [0.0, 1.0, 0.0]));

  static double _angleDeg(List<double> a, List<double> b) =>
      acos(_dot(a, b).clamp(-1.0, 1.0)) * 180 / pi;

  static bool _clipped(FlightSample s) =>
      s.gyroX.abs() >= _gyroClipRaw ||
      s.gyroY.abs() >= _gyroClipRaw ||
      s.gyroZ.abs() >= _gyroClipRaw;

  factory FlightAttitude.compute(FlightData data) {
    if (!data.metadata.preLaunchGyro) {
      return const FlightAttitude._(status: AttitudeStatus.noGyro);
    }
    final s = data.samples;
    final pre = min(data.metadata.preLaunchCount, s.length);
    final fastEnd = min(pre + data.metadata.fastCount, s.length);
    final ignMs = data.ignitionOffsetMs;

    // Every check that fails becomes a visible warning; the curves are
    // always drawn (user, 2026-11-14: "just plot the data, no matter how
    // ugly"). status = the first problem found; stats withhold numbers
    // unless ok.
    var status = AttitudeStatus.ok;
    final warnings = <String>[];
    void problem(AttitudeStatus st, String w) {
      if (status == AttitudeStatus.ok) status = st;
      warnings.add(w);
    }

    // Pad "up" in the payload frame.
    List<double> meanAccel(bool Function(FlightSample) use) {
      final v = [0.0, 0.0, 0.0];
      for (var i = 0; i < pre; i++) {
        final x = s[i];
        if (x.timeMs >= ignMs || !use(x)) continue;
        v[0] += x.axG; v[1] += x.ayG; v[2] += x.azG;
      }
      return v;
    }
    final nPad = [
      for (var i = 0; i < pre; i++)
        if (s[i].timeMs < ignMs && s[i].accelMagG < FlightData.restingAccelMagGMax) i
    ].length;
    List<double> up;
    final still = data.padStillAccelG;
    if (still != null) {
      up = _unit(still); // still stretch only — no igniter jolt
    } else if (nPad >= 3) {
      up = _unit(meanAccel((x) => x.accelMagG < FlightData.restingAccelMagGMax));
    } else {
      problem(AttitudeStatus.noPad,
          'Payload wasn\'t still before launch — the starting "up" is approximate');
      final any = meanAccel((_) => true);
      up = _unit(any.every((c) => c == 0) && s.isNotEmpty
          ? [s.first.axG, s.first.ayG, s.first.azG]
          : any);
    }

    // Ignition index, then boost samples up to burnout.
    var ign = 0;
    while (ign < fastEnd && s[ign].timeMs < ignMs) {
      ign++;
    }
    final boostDirs = <List<double>>[];
    var burnout = -1;
    var seenBoost = false;
    for (var i = ign; i < fastEnd; i++) {
      final g = s[i].accelMagG;
      if (g >= _boostG) {
        seenBoost = true;
        boostDirs.add(_unit([s[i].axG, s[i].ayG, s[i].azG]));
      } else if (seenBoost && g < _burnoutG) {
        burnout = i;
        break;
      }
    }
    if (boostDirs.length < _minBoostSamples) {
      problem(AttitudeStatus.noBoost,
          'Boost too short (${boostDirs.length} samples above '
          '${_boostG.toStringAsFixed(0)} g) — rocket axis is a guess'
          '${boostDirs.isEmpty ? ' (assumed straight up from the pad)' : ''}');
    }
    final axis = boostDirs.isEmpty
        ? [...up]
        : _unit([
            boostDirs.fold<double>(0, (a, d) => a + d[0]),
            boostDirs.fold<double>(0, (a, d) => a + d[1]),
            boostDirs.fold<double>(0, (a, d) => a + d[2]),
          ]);
    final double? scatter = boostDirs.length < 2
        ? null
        : sqrt(boostDirs
                .map((d) => pow(_angleDeg(d, axis), 2).toDouble())
                .reduce((a, b) => a + b) /
            boostDirs.length);
    if (scatter != null && scatter > _maxScatterDeg) {
      problem(AttitudeStatus.shifted,
          'Boost direction varied ${scatter.toStringAsFixed(0)}° '
          '(limit ${_maxScatterDeg.toStringAsFixed(0)}°) — payload shifted in '
          'the airframe, or a hand toss');
    }

    // End of the window: ejection spike after burnout, or the gyro clipping,
    // whichever comes first; end of the fast phase as backstop.
    var endIdx = fastEnd - 1;
    var end = AttitudeEnd.fastPhaseEnd;
    for (var i = ign; i < fastEnd; i++) {
      if (_clipped(s[i])) {
        endIdx = i - 1;
        end = AttitudeEnd.gyroSaturated;
        break;
      }
      if (burnout >= 0 && i > burnout && s[i].accelMagG > _ejectionG) {
        endIdx = i - 1;
        end = AttitudeEnd.ejection;
        break;
      }
    }

    const d2r = pi / 180;
    List<double> omega(FlightSample x) => [x.gxDps, x.gyDps, x.gzDps];

    final t = <double>[], lean = <double>[], roll = <double>[], rollAng = <double>[];
    var u = [...up];
    // World x as seen from the payload: the horizontal part of the rocket
    // axis (any horizontal direction if the rod is vertical).
    final along = _dot(axis, up);
    final horiz = [for (var k = 0; k < 3; k++) axis[k] - along * up[k]];
    var north = _dot(horiz, horiz) < 1e-8 ? _perp(up) : _unit(horiz);
    // Marked fin: faces the replay's starting camera (world -y), turned a
    // little so it isn't seen edge-on.
    final west0 = _cross(up, north), side = _cross(axis, west0);
    final fin = [for (var k = 0; k < 3; k++) -0.8 * west0[k] - 0.6 * side[k]];
    final noseW = <List<double>>[], finW = <List<double>>[];
    var maxRoll = 0.0;
    for (var i = ign; i <= endIdx; i++) {
      if (i > ign) {
        // Rotate "up" by the average body rate over the step: a world-fixed
        // vector seen from the body turns opposite to the body (du/dt = -ω×u).
        final a = omega(s[i - 1]), b = omega(s[i]);
        final w = [(a[0] + b[0]) / 2 * d2r, (a[1] + b[1]) / 2 * d2r, (a[2] + b[2]) / 2 * d2r];
        final dt = (s[i].timeMs - s[i - 1].timeMs) / 1000.0;
        final wMag = sqrt(_dot(w, w));
        if (wMag > 0 && dt > 0) {
          final k = [w[0] / wMag, w[1] / wMag, w[2] / wMag];
          final phi = -wMag * dt;
          final c = cos(phi), sn = sin(phi);
          List<double> turn(List<double> v) {
            final kd = _dot(k, v), kx = _cross(k, v);
            return _unit([
              for (var j = 0; j < 3; j++) v[j] * c + kx[j] * sn + k[j] * kd * (1 - c)
            ]);
          }
          u = turn(u);
          north = turn(north);
        }
      }
      final west = _cross(u, north);
      noseW.add([_dot(north, axis), _dot(west, axis), _dot(u, axis)]);
      finW.add([_dot(north, fin), _dot(west, fin), _dot(u, fin)]);
      final r = _dot(omega(s[i]), axis);
      // Roll angle: trapezoid-integrated roll rate, 0 at ignition.
      final ang = rollAng.isEmpty
          ? 0.0
          : rollAng.last +
              (r + roll.last) / 2 * (s[i].timeMs - s[i - 1].timeMs) / 1000.0;
      t.add(data.shiftedTimeSec(s[i]));
      lean.add(_angleDeg(axis, u));
      roll.add(r);
      rollAng.add(ang);
      if (r.abs() > maxRoll) maxRoll = r.abs();
    }

    if (data.imu.gyroBias == null) {
      warnings.add('Gyro bias not measured (payload moved before launch) — '
          'lean drifts about 1° per second');
    }
    return FlightAttitude._(
      status: status,
      warnings: warnings,
      end: end,
      timeSec: t,
      leanDeg: lean,
      rollRateDps: roll,
      rollDeg: rollAng,
      noseWorld: noseW,
      finWorld: finW,
      firstSample: ign,
      launchLeanDeg: _angleDeg(axis, up),
      maxRollRateDps: maxRoll,
      boostScatterDeg: scatter,
      biasCorrected: data.imu.gyroBias != null,
    );
  }
}
