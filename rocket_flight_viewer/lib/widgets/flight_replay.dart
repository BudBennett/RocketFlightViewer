import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../models/flight_attitude.dart';
import '../models/flight_data.dart';
import '../models/lps22hb.dart' as lps22hb;
import '../utils/theme_utils.dart';

/// 3D attitude replay, ignition → ejection: a model rocket that leans and
/// rolls as the flight did, with a time slider and play button. Attitude
/// only — the rocket stays in place (there is no trustworthy sideways
/// position); altitude is shown as a number.
class FlightReplay extends StatefulWidget {
  final FlightData data;
  final FlightData? data2;
  final bool useImperial;
  final Color colorA, colorB;

  const FlightReplay({
    super.key,
    required this.data,
    this.data2,
    this.useImperial = true,
    required this.colorA,
    required this.colorB,
  });

  @override
  State<FlightReplay> createState() => _FlightReplayState();
}

class _FlightReplayState extends State<FlightReplay>
    with SingleTickerProviderStateMixin {
  static const _speeds = [0.1, 0.25, 0.5, 1.0];
  static const _homeYaw = -math.pi / 2; // side view of the launch lean
  static const _homePitch = 0.25;

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  late FlightAttitude _attA;
  FlightAttitude? _attB;
  late List<double> _altA;
  List<double> _altB = const [];
  double _t = 0, _t0 = 0, _t1 = 0;
  double _speed = 0.25;
  double _yaw = _homeYaw, _pitch = _homePitch;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    _load();
  }

  @override
  void didUpdateWidget(FlightReplay old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data || old.data2 != widget.data2) {
      _ticker.stop();
      _load();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  static List<double> _altitudes(FlightData d, FlightAttitude a) {
    final ground = d.groundRawPress;
    return [
      for (var i = 0; i < a.timeSec.length; i++)
        lps22hb.altitudeM(d.samples[a.firstSample + i].rawPress, ground)
    ];
  }

  void _load() {
    _attA = FlightAttitude.compute(widget.data);
    _altA = _altitudes(widget.data, _attA);
    final d2 = widget.data2;
    _attB = d2 == null ? null : FlightAttitude.compute(d2);
    _altB = d2 == null ? const [] : _altitudes(d2, _attB!);
    final shown = [_attA, ?_attB].where((a) => a.hasCurves);
    _t0 = shown.isEmpty ? 0 : shown.map((a) => a.timeSec.first).reduce(math.min);
    _t1 = shown.isEmpty ? 0 : shown.map((a) => a.timeSec.last).reduce(math.max);
    _t = _t0;
  }

  void _tick(Duration now) {
    final dt = (now - _lastTick).inMicroseconds / 1e6;
    _lastTick = now;
    setState(() {
      _t += dt * _speed;
      if (_t >= _t1) {
        _t = _t1;
        _ticker.stop();
      }
    });
  }

  void _togglePlay() => setState(() {
        if (_ticker.isActive) {
          _ticker.stop();
        } else {
          if (_t >= _t1) _t = _t0;
          _lastTick = Duration.zero;
          _ticker.start();
        }
      });

  @override
  Widget build(BuildContext context) {
    final b = _attB;
    if (!_attA.hasCurves && (b == null || !b.hasCurves)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_attA.unavailableReason, textAlign: TextAlign.center),
        ),
      );
    }
    final muted = TextStyle(fontSize: 11, color: secondaryTextColor(context));
    final warn = muted.copyWith(
        color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              'Rocket direction and roll, ignition → ejection. '
              'Drag to look around; double-click to reset the view. '
              'Compass heading is unknown.',
              style: muted),
          for (final (a, who) in [(_attA, b == null ? '' : 'A: '), if (b != null) (b, 'B: ')])
            for (final w in a.warnings) Text('$who⚠ $w', style: warn),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (e) => setState(() {
                _yaw -= e.delta.dx * 0.01;
                _pitch = (_pitch + e.delta.dy * 0.01).clamp(-0.3, math.pi / 2);
              }),
              onDoubleTap: () => setState(() {
                _yaw = _homeYaw;
                _pitch = _homePitch;
              }),
              child: Row(children: [
                Expanded(child: _view(_attA, _altA, widget.colorA, b == null ? '' : 'A')),
                if (b != null) Expanded(child: _view(b, _altB, widget.colorB, 'B')),
              ]),
            ),
          ),
          Row(children: [
            IconButton(
              tooltip: _ticker.isActive ? 'Pause' : 'Play',
              icon: Icon(_ticker.isActive ? Icons.pause : Icons.play_arrow),
              onPressed: _togglePlay,
            ),
            Expanded(
              child: Slider(
                min: _t0,
                max: math.max(_t1, _t0 + 0.001),
                value: _t,
                onChanged: (v) => setState(() {
                  _ticker.stop();
                  _t = v.clamp(_t0, _t1);
                }),
              ),
            ),
            SizedBox(width: 56, child: Text('${_t.toStringAsFixed(2)} s')),
            DropdownButton<double>(
              value: _speed,
              underline: const SizedBox(),
              items: [
                for (final s in _speeds)
                  DropdownMenuItem(value: s, child: Text(s == 1 ? 'Real time' : '$s×')),
              ],
              onChanged: (v) => setState(() => _speed = v!),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _view(FlightAttitude a, List<double> alt, Color color, String name) {
    if (!a.hasCurves) {
      return Center(child: Text(a.unavailableReason, textAlign: TextAlign.center));
    }
    // Interpolate between samples so slow motion is smooth.
    final ts = a.timeSec;
    var i = 0;
    while (i < ts.length - 2 && ts[i + 1] <= _t) {
      i++;
    }
    final j = math.min(i + 1, ts.length - 1);
    final f = j == i ? 0.0 : ((_t - ts[i]) / (ts[j] - ts[i])).clamp(0.0, 1.0);
    double mix(List<double> v) => v[i] + (v[j] - v[i]) * f;
    List<double> mixV(List<List<double>> v) =>
        [for (var k = 0; k < 3; k++) v[i][k] + (v[j][k] - v[i][k]) * f];

    final scale = widget.useImperial ? 3.28084 : 1.0;
    final unit = widget.useImperial ? 'ft' : 'm';
    final atEnd = _t >= ts.last;
    return Stack(children: [
      Positioned.fill(
        child: ClipRect(
          child: CustomPaint(
            painter: RocketPainter(
              nose: mixV(a.noseWorld),
              fin: mixV(a.finWorld),
              trail: [...a.noseWorld.take(i + 1), mixV(a.noseWorld)],
              yaw: _yaw,
              pitch: _pitch,
              color: color,
              lineColor: secondaryTextColor(context),
            ),
          ),
        ),
      ),
      Positioned(
        left: 4,
        top: 8,
        child: IgnorePointer(
          child: Text(
            '${name.isEmpty ? '' : 'Flight $name\n'}'
            'Altitude  ${(mix(alt) * scale).toStringAsFixed(0)} $unit\n'
            'Lean  ${mix(a.leanDeg).toStringAsFixed(0)}°\n'
            'Roll  ${mix(a.rollDeg).toStringAsFixed(0)}°'
            '${atEnd ? '\nEnd: ${a.endLabel}' : ''}',
            style: const TextStyle(fontSize: 13, height: 1.4),
          ),
        ),
      ),
    ]);
  }
}

typedef _V = List<double>;

double _dot(_V a, _V b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
_V _cross(_V a, _V b) => [
      a[1] * b[2] - a[2] * b[1],
      a[2] * b[0] - a[0] * b[2],
      a[0] * b[1] - a[1] * b[0],
    ];
_V _unit(_V v) {
  final m = math.sqrt(_dot(v, v));
  return m == 0 ? v : [v[0] / m, v[1] / m, v[2] / m];
}

/// Draws the rocket (flat-shaded polygons, far to near), a ground ring, a
/// vertical reference line and the path traced by the nose. World z is up.
class RocketPainter extends CustomPainter {
  final List<double> nose, fin;
  final List<List<double>> trail;
  final double yaw, pitch;
  final Color color, lineColor;

  RocketPainter({
    required this.nose,
    required this.fin,
    required this.trail,
    required this.yaw,
    required this.pitch,
    required this.color,
    required this.lineColor,
  });

  static const _finColor = Colors.redAccent; // the marked fin and stripe
  static const _sides = 24;
  static const _tail = -0.8, _shoulder = 0.45, _tip = 1.0, _radius = 0.085;
  static const _ground = -1.05;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final d = [math.cos(pitch) * math.cos(yaw), math.cos(pitch) * math.sin(yaw), math.sin(pitch)];
    final right = [-math.sin(yaw), math.cos(yaw), 0.0];
    final top = _cross(d, right);
    final px = math.min(size.width, size.height) / 3.1;
    final centre = size.center(Offset.zero) - Offset(0, px * 0.12);
    Offset project(_V p) =>
        centre + Offset(_dot(p, right), -_dot(p, top)) * (px * 5 / (5 - _dot(p, d)));

    // Ground ring, cross and vertical reference.
    final line = Paint()
      ..color = lineColor.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final r in [0.5, 1.0]) {
      canvas.drawPath(
          Path()
            ..addPolygon([
              for (var k = 0; k < 48; k++)
                project([r * math.cos(k * math.pi / 24), r * math.sin(k * math.pi / 24), _ground])
            ], true),
          line);
    }
    canvas.drawLine(project([-1, 0, _ground]), project([1, 0, _ground]), line);
    canvas.drawLine(project([0, -1, _ground]), project([0, 1, _ground]), line);
    for (var z = _ground; z < 1.15; z += 0.1) {
      canvas.drawLine(project([0, 0, z]), project([0, 0, z + 0.05]), line);
    }

    // Path of the nose tip.
    if (trail.length > 1) {
      canvas.drawPath(
          Path()..addPolygon([for (final n in trail) project(_unit(n))], false),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2);
    }

    // Rocket axes in the world: n = nose, e1 = marked fin, e2 completes it.
    final n = _unit(nose);
    final k = _dot(fin, n);
    final e1 = _unit([for (var c = 0; c < 3; c++) fin[c] - k * n[c]]);
    final e2 = _cross(n, e1);
    _V at(double r, double ang, double z) => [
          for (var c = 0; c < 3; c++)
            r * (math.cos(ang) * e1[c] + math.sin(ang) * e2[c]) + z * n[c]
        ];

    final faces = <(double, List<Offset>, Color)>[];
    final light = _unit([for (var c = 0; c < 3; c++) d[c] + 0.5 * top[c] - 0.4 * right[c]]);
    void face(List<_V> pts, Color col, {_V? outward}) {
      final normal = outward ??
          _unit(_cross([for (var c = 0; c < 3; c++) pts[1][c] - pts[0][c]],
              [for (var c = 0; c < 3; c++) pts[2][c] - pts[0][c]]));
      final mid = [
        for (var c = 0; c < 3; c++)
          pts.fold<double>(0, (a, p) => a + p[c]) / pts.length
      ];
      final lit = _dot(normal, light);
      // Closed surfaces: skip faces pointing away from the camera.
      if (outward != null) {
        final toCam = [for (var c = 0; c < 3; c++) 5 * d[c] - mid[c]];
        if (_dot(normal, toCam) <= 0) return;
      }
      final b = 0.4 + 0.6 * (outward != null ? math.max(0.0, lit) : lit.abs());
      faces.add((
        _dot(mid, d),
        [for (final p in pts) project(p)],
        Color.lerp(Colors.black, col, b.clamp(0.0, 1.0))!
      ));
    }

    const step = 2 * math.pi / _sides;
    const segs = 10;
    for (var s = 0; s < _sides; s++) {
      final a0 = (s - 0.5) * step, a1 = (s + 0.5) * step;
      final out = at(1, s * step, 0);
      for (var g = 0; g < segs; g++) {
        final z0 = _tail + (_shoulder - _tail) * g / segs;
        final z1 = _tail + (_shoulder - _tail) * (g + 1) / segs;
        face([at(_radius, a0, z0), at(_radius, a1, z0), at(_radius, a1, z1), at(_radius, a0, z1)],
            s == 0 ? _finColor : Colors.white,
            outward: out);
      }
      // Ogive nose in slices.
      const slices = 6;
      double rad(double q) => _radius * math.sqrt(math.max(0.0, 1 - math.pow(q, 1.6)));
      for (var g = 0; g < slices; g++) {
        final q0 = g / slices, q1 = (g + 1) / slices;
        final z0 = _shoulder + (_tip - _shoulder) * q0;
        final z1 = _shoulder + (_tip - _shoulder) * q1;
        face([at(rad(q0), a0, z0), at(rad(q0), a1, z0), at(rad(q1), a1, z1), at(rad(q1), a0, z1)],
            color,
            outward: _unit([
              for (var c = 0; c < 3; c++)
                out[c] * (z1 - z0) + n[c] * (rad(q0) - rad(q1))
            ]));
      }
      face([at(0, 0, _tail), at(_radius, a1, _tail), at(_radius, a0, _tail)],
          Colors.grey.shade700,
          outward: [for (final c in n) -c]);
    }
    // Three swept fins, each cut into strips so depth sorting works. The
    // red one is in line with the red body stripe.
    const strips = 4, span = 0.26;
    for (var m = 0; m < 3; m++) {
      final ang = m * 2 * math.pi / 3;
      for (var g = 0; g < strips; g++) {
        double lead(double q) => _tail + 0.36 - 0.28 * q;
        double trailEdge(double q) => _tail - 0.1 * q;
        final q0 = g / strips, q1 = (g + 1) / strips;
        face([
          at(_radius + span * q0, ang, trailEdge(q0)),
          at(_radius + span * q1, ang, trailEdge(q1)),
          at(_radius + span * q1, ang, lead(q1)),
          at(_radius + span * q0, ang, lead(q0)),
        ], m == 0 ? _finColor : Colors.blueGrey.shade200);
      }
    }
    faces.sort((a, b) => a.$1.compareTo(b.$1));
    for (final (_, pts, col) in faces) {
      final path = Path()..addPolygon(pts, true);
      canvas.drawPath(path, Paint()..color = col);
      // Same-colour outline hides the hairline seams between faces.
      canvas.drawPath(
          path,
          Paint()
            ..color = col
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.7);
    }
  }

  @override
  bool shouldRepaint(RocketPainter old) => true;
}
