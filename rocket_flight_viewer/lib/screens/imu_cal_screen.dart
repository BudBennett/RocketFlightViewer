import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/flight_controller.dart';
import '../models/imu_cal.dart';

/// Accelerometer calibration: the user holds the payload still in each of
/// six orientations (±X, ±Y, ±Z pointing up); the app averages each still
/// pose, fits offset + scale per axis (AccelCal.fit) and stores the result
/// on the payload ('W'). Extra tilted poses are welcome — they all go into
/// the fit. Gyro bias isn't calibrated here: it's measured on the pad for
/// every flight.
class ImuCalScreen extends StatefulWidget {
  const ImuCalScreen({super.key});

  @override
  State<ImuCalScreen> createState() => _ImuCalScreenState();
}

/// One face = one axis pointing up (accel reads +1 g on it).
class _Face {
  final int axis; // 0=X 1=Y 2=Z
  final int sign; // +1 / -1
  const _Face(this.axis, this.sign);
  String get label => '${sign > 0 ? '+' : '−'}${'XYZ'[axis]}';
}

const _faces = [
  _Face(0, 1), _Face(0, -1), _Face(1, 1), _Face(1, -1), _Face(2, 1), _Face(2, -1),
];

class _Raw {
  final DateTime t;
  final int ax, ay, az, gx, gy, gz;
  _Raw(this.t, this.ax, this.ay, this.az, this.gx, this.gy, this.gz);
}

class _ImuCalScreenState extends State<ImuCalScreen> {
  // Stillness: over the last _windowMs, every sample's rotation rate below
  // _maxDps and each accel axis within _maxSpreadCounts (~0.03 g).
  static const _windowMs = 1200;
  static const _minWindowSamples = 6;
  static const _maxDps = 4.0;
  static const _maxSpreadCounts = 30;
  // A pose counts toward a face when that axis carries >= 90% of gravity
  // (within ~25° of straight up/down).
  static const _faceAlign = 0.90;

  late final FlightController _ctrl;
  Timer? _timer;
  bool _polling = false;
  final List<_Raw> _window = [];
  final List<List<double>> _poses = [];
  final Map<int, int> _faceCount = {}; // face index → poses captured
  bool _needMove = false;   // after a capture, wait for motion before the next
  double _stillFrac = 0;    // 0..1 progress toward a capture
  DateTime? _stillSince;    // oldest sample of the current still run
  int? _currentFace;        // face the payload is near right now
  bool _noData = false;
  AccelFit? _fit;
  bool _fitFailed = false;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    _ctrl = context.read<FlightController>();
    if (_ctrl.liveActive) _ctrl.stopLive();
    _ctrl.calibrating = true;
    _startPolling();
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 60), (_) => _poll());
  }

  /// Stops polling and waits for a request still in flight, so its reply
  /// can't be mistaken for the answer to the next command.
  Future<void> _stopPolling() async {
    _timer?.cancel();
    _timer = null;
    while (_polling) {
      await Future.delayed(const Duration(milliseconds: 10));
    }
  }

  bool get _done => _allFaces && (_fit != null || _fitFailed);

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.calibrating = false;
    super.dispose();
  }

  void _restart() {
    setState(() {
      _window.clear();
      _poses.clear();
      _faceCount.clear();
      _needMove = false;
      _stillFrac = 0;
      _fit = null;
      _fitFailed = false;
      _saved = false;
    });
    _startPolling();
  }

  Future<void> _poll() async {
    if (_polling || !mounted) return;
    _polling = true;
    final s = await _ctrl.calibrationSample();
    _polling = false;
    if (!mounted) return;
    if (s == null) {
      setState(() => _noData = true);
      return;
    }
    _noData = false;
    final now = DateTime.now();
    _window.add(_Raw(now, s.accelX, s.accelY, s.accelZ, s.gyroX, s.gyroY, s.gyroZ));
    _window.removeWhere((r) => now.difference(r.t).inMilliseconds > _windowMs);

    final latest = _window.last;
    _currentFace = _faceOf([latest.ax.toDouble(), latest.ay.toDouble(), latest.az.toDouble()]);

    final still = _stillRun(now);
    if (_needMove) {
      if (still < 0.5) _needMove = false; // moved (or settling) — ready again
      _stillFrac = 0;
    } else {
      _stillFrac = still;
      if (still >= 1.0 &&
          _window.where((r) => !r.t.isBefore(_stillSince!)).length >= _minWindowSamples) {
        _capture();
      }
    }
    setState(() {});
  }

  /// Fraction of the window (from the newest sample back) that is still.
  double _stillRun(DateTime now) {
    DateTime? since;
    int lo0 = 1 << 30, hi0 = -(1 << 30), lo1 = lo0, hi1 = hi0, lo2 = lo0, hi2 = hi0;
    for (final r in _window.reversed) {
      final rate = sqrt((r.gx * r.gx + r.gy * r.gy + r.gz * r.gz).toDouble()) * gyroDpsPerLsb;
      lo0 = min(lo0, r.ax); hi0 = max(hi0, r.ax);
      lo1 = min(lo1, r.ay); hi1 = max(hi1, r.ay);
      lo2 = min(lo2, r.az); hi2 = max(hi2, r.az);
      if (rate > _maxDps ||
          hi0 - lo0 > _maxSpreadCounts ||
          hi1 - lo1 > _maxSpreadCounts ||
          hi2 - lo2 > _maxSpreadCounts) {
        break;
      }
      since = r.t;
    }
    _stillSince = since;
    if (since == null) return 0;
    return (now.difference(since).inMilliseconds / (_windowMs - 100)).clamp(0.0, 1.0);
  }

  int? _faceOf(List<double> v) {
    final mag = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (mag < 500) return null;
    for (var i = 0; i < _faces.length; i++) {
      final f = _faces[i];
      if (v[f.axis] * f.sign / mag >= _faceAlign) return i;
    }
    return null;
  }

  void _capture() {
    final since = _stillSince!;
    final w = _window.where((r) => !r.t.isBefore(since)).toList();
    final n = w.length;
    final p = [
      w.fold<int>(0, (a, r) => a + r.ax) / n,
      w.fold<int>(0, (a, r) => a + r.ay) / n,
      w.fold<int>(0, (a, r) => a + r.az) / n,
    ];
    _poses.add(p);
    final f = _faceOf(p);
    if (f != null) _faceCount[f] = (_faceCount[f] ?? 0) + 1;
    _needMove = true;
    _stillFrac = 0;
    _saved = false;
    if (_allFaces) {
      _fit = AccelCal.fit(_poses);
      _fitFailed = _fit == null;
      _timer?.cancel(); // finished — Restart starts a new set
      _timer = null;
    }
  }

  bool get _allFaces => _faceCount.length == _faces.length;

  Future<void> _save() async {
    final fit = _fit;
    if (fit == null) return;
    await _stopPolling();
    final ok = await _ctrl.saveAccelCal(fit.cal);
    if (!mounted) return;
    setState(() => _saved = ok);
  }

  Future<void> _clearPayloadCal() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear calibration?'),
        content: const Text('The payload will go back to the datasheet '
            'nominal accelerometer scale. Flights already saved to files keep '
            'the calibration they were saved with.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Clear')),
        ],
      ),
    );
    if (yes != true) return;
    await _stopPolling();
    await _ctrl.saveAccelCal(null);
    if (!mounted) return;
    _restart();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<FlightController>();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Accelerometer Calibration')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              ctrl.accelCal.calibrated
                  ? 'This payload is calibrated.'
                  : 'This payload is not calibrated (datasheet nominal scale).',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            const Text(
              'Hold the payload still with each axis pointing straight up, then '
              'straight down — six poses. Rest it against something solid; each '
              'pose is captured after about a second without motion. Move to the '
              'next pose after the tick. Extra poses at odd angles improve the fit.',
            ),
            const SizedBox(height: 16),
            if (_noData && !ctrl.isBusy)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text('No data from the payload — check the connection.',
                    style: TextStyle(color: theme.colorScheme.error)),
              ),
            _faceGrid(theme),
            const SizedBox(height: 16),
            _holdIndicator(theme),
            const SizedBox(height: 8),
            Text('Poses captured: ${_poses.length}'
                '${_poses.length > _faceCount.values.fold<int>(0, (a, b) => a + b) ? ' (incl. tilted)' : ''}'),
            const SizedBox(height: 16),
            if (_fit != null) _result(theme, _fit!),
            if (_fitFailed)
              Text('The fit failed — the poses don\'t make sense together. '
                  'Restart and hold each pose steadier.',
                  style: TextStyle(color: theme.colorScheme.error)),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _fit != null && ctrl.calSupported && !ctrl.isBusy && !_saved
                      ? _save
                      : null,
                  icon: const Icon(Icons.save),
                  label: Text(_saved ? 'Saved' : 'Save to Payload'),
                ),
                OutlinedButton.icon(
                  onPressed: _poses.isEmpty ? null : _restart,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Restart'),
                ),
                if (ctrl.accelCal.calibrated)
                  TextButton(
                    onPressed: ctrl.isBusy ? null : _clearPayloadCal,
                    child: const Text('Clear Payload Calibration'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _faceGrid(ThemeData theme) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (var i = 0; i < _faces.length; i++)
          _FaceTile(
            label: '${_faces[i].label} up',
            done: (_faceCount[i] ?? 0) > 0,
            current: _currentFace == i,
          ),
      ],
    );
  }

  Widget _holdIndicator(ThemeData theme) {
    final String msg;
    if (_done) {
      msg = _fit != null
          ? 'All six poses captured — check the result, then save'
          : 'All six poses captured';
      return Text(msg);
    } else if (_needMove) {
      msg = 'Captured — move to the next pose';
    } else if (_stillFrac > 0) {
      msg = 'Hold still…';
    } else {
      msg = 'Waiting for a still pose';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(msg),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: _needMove ? 1 : _stillFrac),
      ],
    );
  }

  Widget _result(ThemeData theme, AccelFit fit) {
    final c = fit.cal;
    String off(double o, double cpg) => '${(o / cpg * 1000).toStringAsFixed(1)} mg';
    String scale(double cpg) =>
        '${((cpg / accelNominalCountsPerG - 1) * 100).toStringAsFixed(2)} %';
    final errMg = fit.rmsErrorG * 1000;
    final quality = errMg < 5
        ? 'good'
        : errMg < 15
            ? 'fair — consider redoing it'
            : 'poor — restart and hold the poses steadier';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Result', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Table(
              columnWidths: const {0: IntrinsicColumnWidth()},
              children: [
                const TableRow(children: [Text(''), Text('Offset'), Text('Scale vs datasheet')]),
                for (final (a, o, s) in [('X', c.ox, c.cx), ('Y', c.oy, c.cy), ('Z', c.oz, c.cz)])
                  TableRow(children: [Text('$a   '), Text(off(o, s)), Text(scale(s))]),
              ],
            ),
            const SizedBox(height: 8),
            Text('Fit error: ${errMg.toStringAsFixed(1)} mg RMS ($quality)'),
          ],
        ),
      ),
    );
  }
}

class _FaceTile extends StatelessWidget {
  final String label;
  final bool done;
  final bool current;
  const _FaceTile({required this.label, required this.done, required this.current});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 96,
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: done ? cs.primaryContainer : null,
        border: Border.all(
            color: current ? cs.primary : cs.outlineVariant, width: current ? 3 : 1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          Icon(done ? Icons.check_circle : Icons.radio_button_unchecked,
              color: done ? cs.primary : cs.outline),
          const SizedBox(height: 4),
          Text(label),
        ],
      ),
    );
  }
}
