import 'dart:math';
import 'lps22hb.dart' as lps22hb;
import 'flight_attitude.dart';
import 'flight_data.dart';

class FlightStats {
  final int flightTimeMs;
  final int maxAccelMg;
  final int minRawPress;
  final int timeBurnoutMs;
  final int timeApogeeMs;
  final int timeRecoveryMs;
  final int groundRawPress;   // baro pressure at arm time; 0 = not recorded
  final int groundRawTemp;    // baro temperature at arm time; 0 = not recorded
  final double? maxAltM;      // max altitude above ground
  final int baroType;         // 1=LPS22HB, 2=BMP581 — needed to scale groundRawPress to an absolute MSL altitude
  final int ignitionOffsetMs; // true-ignition shift applied to all *Ms fields above — see FlightData.ignitionOffsetMs
  final double? maxVelocityMps; // peak upward speed, accel-integrated; null = can't compute
  final double? descentRateMps; // steady chute descent speed (positive = down), baro; null = no slow-phase descent
  // Flight Path (FlightAttitude). hasFlightPath = flight carries pre-launch
  // gyro (fw 2.2.0+); the values are null when flightPathNote says why.
  final bool hasFlightPath;
  final double? launchLeanDeg;
  final double? maxRollRateDps;
  final String? flightPathNote;

  const FlightStats({
    required this.flightTimeMs,
    required this.maxAccelMg,
    required this.minRawPress,
    required this.timeBurnoutMs,
    required this.timeApogeeMs,
    required this.timeRecoveryMs,
    this.groundRawPress = 0,
    this.groundRawTemp = 0,
    this.maxAltM,
    this.baroType = 1,
    this.ignitionOffsetMs = 0,
    this.maxVelocityMps,
    this.descentRateMps,
    this.hasFlightPath = false,
    this.launchLeanDeg,
    this.maxRollRateDps,
    this.flightPathNote,
  });

  static const double _g0 = 9.80665; // m/s² per g

  // Max velocity: integrate the accelerometer component along the pre-launch
  // gravity direction, minus 1 g, from true ignition to apogee. The "up" unit
  // vector and the 1 g magnitude both come from the resting pre-launch
  // samples, so a constant scale/offset error along that axis cancels out.
  // The boost window is short, so drift is negligible without IMU
  // calibration. Validated on a BMP581 hand toss: −2.5% vs free-fall truth.
  // Rejected: |a|−1g (counts sideways motion, +10%) and baro dh/dt (−25% and
  // ~0.1 s late — baro filter lag).
  static double? _maxVelocity(FlightData data, int apogeeIdx) {
    final samples = data.samples;
    final pre = min(data.metadata.preLaunchCount, samples.length);
    double gx = 0, gy = 0, gz = 0;
    final still = data.padStillAccelG; // rail launch: the truly still stretch
    if (still != null) {
      gx = still[0]; gy = still[1]; gz = still[2];
    } else {
      // Hand toss / older file: every resting pre-launch sample.
      int n = 0;
      for (int i = 0; i < pre; i++) {
        final s = samples[i];
        if (s.accelMagG >= FlightData.restingAccelMagGMax) continue;
        gx += s.axG; gy += s.ayG; gz += s.azG;
        n++;
      }
      if (n == 0) return null; // no resting reference (e.g. pre-2.0 CSV)
      gx /= n; gy /= n; gz /= n;
    }
    final gMag = sqrt(gx * gx + gy * gy + gz * gz); // g (≈1 when calibrated)
    if (gMag < 0.5) return null;
    final ux = gx / gMag, uy = gy / gMag, uz = gz / gMag;
    // Upward accel in m/s²: specific force along gravity's direction minus 1 g.
    double aUp(int i) {
      final s = samples[i];
      return ((s.axG * ux + s.ayG * uy + s.azG * uz) / gMag - 1.0) * _g0;
    }

    // Start at true ignition, backed up to motion onset (the last sample still
    // at or below 1 g) — the ignition rule needs a 1.3 g crossing, which can
    // miss a slower start (a hand toss). For a motor this backs up ~0-1
    // samples.
    final ignMs = data.ignitionOffsetMs;
    int start = 0;
    while (start < samples.length && samples[start].timeMs < ignMs) {
      start++;
    }
    while (start > 0 && aUp(start - 1) > 0) {
      start--;
    }
    // Velocity peaks where net upward accel first turns negative after being
    // positive (burnout / release); stop there so post-burnout tumbling
    // can't add error. Apogee and the end of the fast phase are backstops.
    final fastEnd = min(pre + data.metadata.fastCount, samples.length);
    final end = min(apogeeIdx, fastEnd - 1);
    if (end <= start) return null;

    double v = 0, vMax = 0;
    double aPrev = aUp(start);
    bool powered = aPrev > 0;
    for (int i = start + 1; i <= end; i++) {
      final a = aUp(i);
      final dt = (samples[i].timeMs - samples[i - 1].timeMs) / 1000.0;
      v += 0.5 * (a + aPrev) * dt;
      aPrev = a;
      if (v > vMax) vMax = v;
      if (a > 0) {
        powered = true;
      } else if (powered) {
        break;
      }
    }
    return vMax > 0 ? vMax : null;
  }

  // Descent rate: least-squares slope of baro altitude vs time over the slow
  // phase (1 Hz, starts 5 s after apogee — past the deployment tumble) up to
  // the landing point. Baro filter lag is ~0 at constant velocity, so this is
  // the steady chute speed. Null when the flight landed during the fast phase
  // (hand tosses) or too few slow samples were descending.
  static double? _descentRate(FlightData data, int slowStart, int landingIdx,
      int groundRawPress) {
    final samples = data.samples;
    final end = landingIdx > slowStart ? landingIdx : samples.length;
    if (end - slowStart < 3) return null;
    double st = 0, sh = 0, stt = 0, sth = 0;
    final n = end - slowStart;
    for (int i = slowStart; i < end; i++) {
      final t = samples[i].timeMs / 1000.0;
      final h = lps22hb.altitudeM(samples[i].rawPress, groundRawPress);
      st += t; sh += h; stt += t * t; sth += t * h;
    }
    final denom = n * stt - st * st;
    if (denom <= 0) return null;
    final slope = (n * sth - st * sh) / denom; // m/s, negative while descending
    // Require a real descent (> 0.5 m/s), not a payload sitting on the ground.
    return slope < -0.5 ? -slope : null;
  }

  factory FlightStats.fromData(FlightData data) {
    final samples = data.samples;
    if (samples.isEmpty) {
      return FlightStats(
        flightTimeMs: 0, maxAccelMg: 0, minRawPress: 0,
        timeBurnoutMs: 0, timeApogeeMs: 0, timeRecoveryMs: 0,
        groundRawPress: data.groundRawPress,
        groundRawTemp: data.metadata.groundRawTemp,
        baroType: data.metadata.baroType,
      );
    }

    // Burnout: first high→low crossing of 1300 mg in the fast phase.
    // Threshold sits above resting gravity (1000 mg) but below any meaningful
    // powered phase. Slow-phase samples (1 Hz) are too coarse for detection.
    int burnoutIdx = 0;
    int timeBurnoutMs = 0;
    const burnoutThreshMg = 1300;
    // samples[] has preLaunchCount pre-launch entries prepended before the
    // fast phase (see payload_service.dart's `fi = i - preLaunchCount`) — the
    // fast phase itself runs from preLaunchCount to preLaunchCount+fastCount.
    final fastStart = min(data.metadata.preLaunchCount, samples.length);
    final fastEnd = min(
        data.metadata.preLaunchCount + data.metadata.fastCount,
        samples.length);
    bool seenPowered = false;
    for (int i = fastStart; i < fastEnd; i++) {
      final mg = (samples[i].accelMagG * 1000).round();
      if (!seenPowered) {
        if (mg >= burnoutThreshMg) seenPowered = true;
      } else if (mg < burnoutThreshMg) {
        burnoutIdx = i;
        timeBurnoutMs = samples[i].timeMs;
        break;
      }
    }

    // Max accel: boost phase only (up to burnout) so chute deployment and
    // landing spikes don't inflate the stat. Fall back to full fast phase
    // if burnout wasn't detected.
    final boostEnd = burnoutIdx > 0 ? burnoutIdx : fastEnd;
    double maxAccelG = 0;
    for (int i = fastStart; i < boostEnd; i++) {
      final g = samples[i].accelMagG;
      if (g > maxAccelG) maxAccelG = g;
    }

    // Apogee + max altitude. Always recomputed from raw pressure against the
    // canonical ground reference (FlightData.groundRawPress — the averaged
    // pre-launch reading), rather than trusting any altitude stored in an
    // older CSV export, so this stays consistent no matter the data source.
    int apogeeIdx = 0;
    final groundRawPress = data.groundRawPress;
    double best = double.negativeInfinity;
    for (int i = 0; i < samples.length; i++) {
      final alt = lps22hb.altitudeM(samples[i].rawPress, groundRawPress);
      if (alt > best) { best = alt; apogeeIdx = i; }
    }
    final maxAltM = best > 0 ? best : 0.0;

    // Recovery: first window of 5 consecutive slow-phase samples within 1500 raw.
    int timeRecoveryMs = 0;
    int recoveryIdx = 0;
    const windowSize = 5;
    const pressureTol = 1500;
    final slowStart = fastEnd;
    if (samples.length >= slowStart + windowSize) {
      outer:
      for (int i = slowStart; i <= samples.length - windowSize; i++) {
        int lo = samples[i].rawPress;
        int hi = samples[i].rawPress;
        for (int j = i + 1; j < i + windowSize; j++) {
          final p = samples[j].rawPress;
          if (p < lo) lo = p;
          if (p > hi) hi = p;
          if (hi - lo > pressureTol) continue outer;
        }
        timeRecoveryMs = samples[i].timeMs;
        recoveryIdx = i;
        break;
      }
    }

    // Shift all reported times from firmware-t0-relative to true-ignition-
    // relative (see FlightData.ignitionOffsetMs). 0 is a "not detected"
    // sentinel for burnout/recovery only (see stats_widget.dart's _ms()) and
    // must be left alone rather than shifted into a false detected time;
    // flightTime/apogee are always real values, so shift unconditionally.
    final ignitionOffsetMs = data.ignitionOffsetMs;
    int shiftMs(int ms) => ms - ignitionOffsetMs;
    int shiftDetectedMs(int ms) => ms == 0 ? 0 : shiftMs(ms);

    final att = FlightAttitude.compute(data);

    return FlightStats(
      flightTimeMs: shiftMs(samples.last.timeMs),
      maxAccelMg: (maxAccelG * 1000).round(),
      minRawPress: samples[apogeeIdx].rawPress,
      timeBurnoutMs: shiftDetectedMs(timeBurnoutMs),
      timeApogeeMs: shiftMs(samples[apogeeIdx].timeMs),
      timeRecoveryMs: shiftDetectedMs(timeRecoveryMs),
      groundRawPress: groundRawPress,
      groundRawTemp: data.metadata.groundRawTemp,
      maxAltM: maxAltM,
      baroType: data.metadata.baroType,
      ignitionOffsetMs: ignitionOffsetMs,
      maxVelocityMps: _maxVelocity(data, apogeeIdx),
      descentRateMps:
          _descentRate(data, slowStart, recoveryIdx, groundRawPress),
      hasFlightPath: att.status != AttitudeStatus.noGyro,
      // Shown even when a check failed — the note says why to doubt them.
      launchLeanDeg: att.launchLeanDeg,
      maxRollRateDps: att.maxRollRateDps,
      flightPathNote: att.ok ? null : att.unavailableReason,
    );
  }
}
