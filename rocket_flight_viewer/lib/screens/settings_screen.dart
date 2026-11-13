import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../controllers/flight_controller.dart';
import '../models/payload_storage.dart';
import '../utils/theme_utils.dart';
import '../widgets/firmware_widgets.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

const _lpfLabels = [
  'ODR/4  — 26 Hz',
  'ODR/10 — 10 Hz',
  'ODR/20 — 5 Hz',
  'ODR/45 — 2.3 Hz',
  'ODR/100 — 1 Hz',
  'ODR/200 — 0.5 Hz',
  'ODR/400 — 0.26 Hz',
  'ODR/800 — 0.13 Hz',
];

const _odrLabels = {
  0x02: '50 Hz',
  0x03: '25 Hz',
  0x04: '10 Hz',
};

/// Maximum allowed fast-phase duration in seconds: lesser of 255 (uint8 max)
/// and the longest fast phase whose arm reserve (with [reserveMin] minutes of
/// slow phase) still fits in the payload's memory — anything longer could
/// never arm. 255 while the memory size is unknown.
int _maxFastMaxS(FlightController ctrl, int odrSel, int reserveMin) {
  final size = ctrl.storage?.sizeBytes ?? 0;
  if (size == 0) return 255;
  final samples = (size - flightHeaderBytes) ~/ sampleBytes -
      preLaunchSamples - reserveMin * 60;
  final limit = samples ~/ fastRateHz(odrSel);
  return limit < 5 ? 5 : (limit < 255 ? limit : 255);
}

String _kb(int b) => '${(b / 1024).toStringAsFixed(b < 10240 ? 1 : 0)} KB';

class _SettingsScreenState extends State<SettingsScreen> {
  final _thrController = TextEditingController();
  bool _thrChanged = false;
  int? _lastSyncedThrMg;
  int _lpfSetting = 1; // default ODR/10
  int? _lastSyncedLpf;
  final _fastMaxController = TextEditingController();
  bool _fastMaxChanged = false;
  int? _lastSyncedFastMax;
  int _odrSel = 0x02; // default 50 Hz
  int? _lastSyncedOdrSel;
  int _launchConfirm = 3; // default 3 samples
  int? _lastSyncedLaunchConfirm;
  final _reserveController = TextEditingController();
  bool _reserveChanged = false;
  int? _lastSyncedReserve;

  @override
  void dispose() {
    _thrController.dispose();
    _fastMaxController.dispose();
    _reserveController.dispose();
    super.dispose();
  }

  int get _reserveMin => int.tryParse(_reserveController.text) ?? 5;

  @override
  Widget build(BuildContext context) {
    return Consumer<FlightController>(
      builder: (context, ctrl, _) {
        // Sync local state from controller, but only on actual changes to avoid
        // overwriting the field on every live-poll rebuild.
        if (ctrl.configThrMg == null && _lastSyncedThrMg != null) {
          _lastSyncedThrMg = null;
          _thrController.clear();
          _thrChanged = false;
        } else if (ctrl.configThrMg != null && ctrl.configThrMg != _lastSyncedThrMg) {
          _lastSyncedThrMg = ctrl.configThrMg;
          if (!_thrChanged) _thrController.text = ctrl.configThrMg.toString();
        }
        if (ctrl.configLpfSetting == null && _lastSyncedLpf != null) {
          _lastSyncedLpf = null;
          _lpfSetting = 1;
        } else if (ctrl.configLpfSetting != null && ctrl.configLpfSetting != _lastSyncedLpf) {
          _lastSyncedLpf = ctrl.configLpfSetting;
          _lpfSetting = ctrl.configLpfSetting!.clamp(0, 7);
        }
        if (ctrl.configFastMaxS == null && _lastSyncedFastMax != null) {
          _lastSyncedFastMax = null;
          _fastMaxController.clear();
          _fastMaxChanged = false;
        } else if (ctrl.configFastMaxS != null && ctrl.configFastMaxS != _lastSyncedFastMax) {
          _lastSyncedFastMax = ctrl.configFastMaxS;
          if (!_fastMaxChanged) _fastMaxController.text = ctrl.configFastMaxS.toString();
        }
        if (ctrl.configOdrSel == null && _lastSyncedOdrSel != null) {
          _lastSyncedOdrSel = null;
          _odrSel = 0x02;
        } else if (ctrl.configOdrSel != null && ctrl.configOdrSel != _lastSyncedOdrSel) {
          _lastSyncedOdrSel = ctrl.configOdrSel;
          _odrSel = ctrl.configOdrSel!.clamp(0x02, 0x04);
        }
        if (ctrl.configLaunchConfirmSamples == null && _lastSyncedLaunchConfirm != null) {
          _lastSyncedLaunchConfirm = null;
          _launchConfirm = 3;
        } else if (ctrl.configLaunchConfirmSamples != null && ctrl.configLaunchConfirmSamples != _lastSyncedLaunchConfirm) {
          _lastSyncedLaunchConfirm = ctrl.configLaunchConfirmSamples;
          _launchConfirm = ctrl.configLaunchConfirmSamples!.clamp(1, 5);
        }
        if (ctrl.configReserveMin == null && _lastSyncedReserve != null) {
          _lastSyncedReserve = null;
          _reserveController.clear();
          _reserveChanged = false;
        } else if (ctrl.configReserveMin != null && ctrl.configReserveMin != _lastSyncedReserve) {
          _lastSyncedReserve = ctrl.configReserveMin;
          if (!_reserveChanged) _reserveController.text = ctrl.configReserveMin.toString();
        }
        // Settings need fw 2.2.0+ (7-byte 'C'/'S'); older firmware is
        // identify-and-update only.
        final canEdit = ctrl.hasStorage;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // ----------------------------------------------------------------
            // Payload settings
            // ----------------------------------------------------------------
            Text(
              'Payload Settings',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Launch Threshold',
                        style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Text(
                      'Net acceleration above resting gravity to detect launch. Valid range: 500–10000 mg.',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: secondaryTextColor(context)),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _thrController,
                            enabled: canEdit,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              hintText: canEdit ? 'e.g. 2000' : 'Not connected',
                              suffixText: 'mg',
                              border: const OutlineInputBorder(),
                            ),
                            onChanged: (_) => setState(() => _thrChanged = true),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: (_thrChanged &&
                                  canEdit &&
                                  !ctrl.isBusy &&
                                  !ctrl.liveActive)
                              ? () async {
                                  final val =
                                      int.tryParse(_thrController.text);
                                  if (val != null &&
                                      val >= 500 &&
                                      val <= 10000) {
                                    await ctrl.setConfig(
                                      val,
                                      ctrl.configLpfSetting ?? 1,
                                      int.tryParse(_fastMaxController.text) ?? ctrl.configFastMaxS ?? 30,
                                      _odrSel,
                                      _launchConfirm,
                                    );
                                    setState(() => _thrChanged = false);
                                  }
                                }
                              : null,
                          child: const Text('Update'),
                        ),
                      ],
                    ),
                    if (!canEdit)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          ctrl.isLegacy
                              ? 'Update the payload firmware (below) to read or change settings'
                              : 'Connect to payload to read or update',
                          style: TextStyle(color: secondaryTextColor(context), fontSize: 12),
                        ),
                      )
                    else if (ctrl.liveActive)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Stop Live mode (Payload tab) before updating',
                          style: TextStyle(color: Colors.orange, fontSize: 12),
                        ),
                      ),
                    const SizedBox(height: 16),
                    Text('Accel LPF2 Bandwidth',
                        style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Text(
                      'Lower frequency = more filtering. Use lower BW for larger rockets.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: secondaryTextColor(context)),
                    ),
                    const SizedBox(height: 8),
                    DropdownButton<int>(
                      value: _lpfSetting,
                      isExpanded: true,
                      items: List.generate(8, (i) => DropdownMenuItem(
                        value: i,
                        child: Text(_lpfLabels[i]),
                      )),
                      onChanged: (canEdit && !ctrl.isBusy && !ctrl.liveActive)
                          ? (v) {
                              if (v != null) {
                                setState(() => _lpfSetting = v);
                                ctrl.setConfig(
                                  int.tryParse(_thrController.text) ?? ctrl.configThrMg ?? 2000,
                                  v,
                                  int.tryParse(_fastMaxController.text) ?? ctrl.configFastMaxS ?? 30,
                                  _odrSel,
                                  _launchConfirm,
                                );
                              }
                            }
                          : null,
                    ),
                    const SizedBox(height: 16),
                    Text('Fast Sample Rate',
                        style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Text(
                      'Lower rates extend fast-phase capacity at the cost of time resolution.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: secondaryTextColor(context)),
                    ),
                    const SizedBox(height: 8),
                    DropdownButton<int>(
                      value: _odrSel,
                      isExpanded: true,
                      items: _odrLabels.entries.map((e) => DropdownMenuItem(
                        value: e.key,
                        child: Text(e.value),
                      )).toList(),
                      onChanged: (canEdit && !ctrl.isBusy && !ctrl.liveActive)
                          ? (v) {
                              if (v != null) {
                                setState(() => _odrSel = v);
                                ctrl.setConfig(
                                  int.tryParse(_thrController.text) ?? ctrl.configThrMg ?? 2000,
                                  _lpfSetting,
                                  int.tryParse(_fastMaxController.text) ?? ctrl.configFastMaxS ?? 30,
                                  v,
                                  _launchConfirm,
                                );
                              }
                            }
                          : null,
                    ),
                    const SizedBox(height: 16),
                    Text('Fast Phase Duration',
                        style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Builder(builder: (context) {
                      final hz = _odrLabels[_odrSel] ?? '50 Hz';
                      return Text(
                        'Maximum duration of $hz recording (launch through apogee). '
                        'Apogee detection ends the fast phase earlier when detected.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: secondaryTextColor(context)),
                      );
                    }),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 120,
                          child: TextField(
                            controller: _fastMaxController,
                            enabled: canEdit,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              hintText: canEdit ? 'e.g. 30' : 'Not connected',
                              suffixText: 's',
                              border: const OutlineInputBorder(),
                            ),
                            onChanged: (_) => setState(() => _fastMaxChanged = true),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: (_fastMaxChanged &&
                                  canEdit &&
                                  !ctrl.isBusy &&
                                  !ctrl.liveActive)
                              ? () async {
                                  final val = int.tryParse(_fastMaxController.text);
                                  final maxS = _maxFastMaxS(ctrl, _odrSel, _reserveMin);
                                  if (val != null && val >= 5 && val <= maxS) {
                                    await ctrl.setConfig(
                                      int.tryParse(_thrController.text) ?? ctrl.configThrMg ?? 2000,
                                      _lpfSetting,
                                      val,
                                      _odrSel,
                                      _launchConfirm,
                                    );
                                    setState(() => _fastMaxChanged = false);
                                  }
                                }
                              : null,
                          child: const Text('Update'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Builder(builder: (context) {
                      final fastMax = int.tryParse(_fastMaxController.text) ?? ctrl.configFastMaxS;
                      final maxS = _maxFastMaxS(ctrl, _odrSel, _reserveMin);
                      final hzLabel = _odrLabels[_odrSel] ?? '50 Hz';
                      final style = Theme.of(context).textTheme.bodySmall;
                      if (fastMax == null) {
                        return Text('Range: 5–$maxS s.',
                            style: style?.copyWith(color: secondaryTextColor(context)));
                      }
                      if (fastMax > maxS) {
                        return Text(
                          'Max allowed: $maxS s at $hzLabel (with $_reserveMin min of descent '
                          'recording, more would not fit in the payload memory).',
                          style: style?.copyWith(color: Colors.orange),
                        );
                      }
                      return Text(
                        'Up to ${fastMax * fastRateHz(_odrSel)} fast samples ($fastMax s at $hzLabel).',
                        style: style?.copyWith(color: secondaryTextColor(context)),
                      );
                    }),
                    const SizedBox(height: 16),
                    Text('Max Descent Recording Time',
                        style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Text(
                      'How long to keep recording (once per second) after the fast phase — '
                      'long enough to cover the parachute descent. Recording also stops '
                      'automatically when landing is detected. The payload only arms if a '
                      'full fast phase plus this much time fits in its free memory. '
                      'Range 1–60 min.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: secondaryTextColor(context)),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 120,
                          child: TextField(
                            controller: _reserveController,
                            enabled: canEdit,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              hintText: canEdit ? 'e.g. 5' : 'Not connected',
                              suffixText: 'min',
                              border: const OutlineInputBorder(),
                            ),
                            onChanged: (_) => setState(() => _reserveChanged = true),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: (_reserveChanged &&
                                  canEdit &&
                                  !ctrl.isBusy &&
                                  !ctrl.liveActive)
                              ? () async {
                                  final val = int.tryParse(_reserveController.text);
                                  final fastMax = int.tryParse(_fastMaxController.text) ?? ctrl.configFastMaxS ?? 30;
                                  if (val != null && val >= 1 && val <= 60 &&
                                      fastMax <= _maxFastMaxS(ctrl, _odrSel, val)) {
                                    await ctrl.setConfig(
                                      int.tryParse(_thrController.text) ?? ctrl.configThrMg ?? 2000,
                                      _lpfSetting,
                                      fastMax,
                                      _odrSel,
                                      _launchConfirm,
                                      reserveMin: val,
                                    );
                                    setState(() => _reserveChanged = false);
                                  }
                                }
                              : null,
                          child: const Text('Update'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Builder(builder: (context) {
                      final style = Theme.of(context).textTheme.bodySmall;
                      final st = ctrl.storage;
                      final fastMax = int.tryParse(_fastMaxController.text) ?? ctrl.configFastMaxS;
                      final r = int.tryParse(_reserveController.text);
                      if (fastMax == null || r == null || st == null) {
                        return const SizedBox.shrink();
                      }
                      if (r < 1 || r > 60) {
                        return Text('Enter 1–60 minutes.',
                            style: style?.copyWith(color: Colors.orange));
                      }
                      final reserve = armReserveBytes(fastMax, _odrSel, r);
                      if (!st.known) {
                        return Text('Space needed to arm: ${_kb(reserve)}. '
                            'Memory size unknown until the payload is erased.',
                            style: style?.copyWith(color: secondaryTextColor(context)));
                      }
                      if (reserve > st.sizeBytes) {
                        return Text(
                          'Needs ${_kb(reserve)} to arm — more than the payload memory '
                          '(${_kb(st.sizeBytes)}). Shorten this or the fast phase.',
                          style: style?.copyWith(color: Colors.orange),
                        );
                      }
                      final more = st.freeBytes ~/ reserve;
                      return Text(
                        'Space needed to arm: ${_kb(reserve)}. Memory ${_kb(st.sizeBytes)}, '
                        '${_kb(st.freeBytes)} free — room for at least $more more '
                        'flight${more == 1 ? '' : 's'} (typical flights use much less).',
                        style: style?.copyWith(
                            color: more == 0 ? Colors.orange : secondaryTextColor(context)),
                      );
                    }),
                    const SizedBox(height: 16),
                    Text('Launch Confirmation',
                        style: Theme.of(context).textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Text(
                      'Consecutive IMU samples above threshold to confirm launch. Lower = easier to trigger.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: secondaryTextColor(context)),
                    ),
                    const SizedBox(height: 8),
                    DropdownButton<int>(
                      value: _launchConfirm,
                      isExpanded: true,
                      items: const [
                        DropdownMenuItem(value: 1, child: Text('1 sample  — easiest (hand toss)')),
                        DropdownMenuItem(value: 2, child: Text('2 samples')),
                        DropdownMenuItem(value: 3, child: Text('3 samples — default')),
                        DropdownMenuItem(value: 4, child: Text('4 samples')),
                        DropdownMenuItem(value: 5, child: Text('5 samples — most robust')),
                      ],
                      onChanged: (canEdit && !ctrl.isBusy && !ctrl.liveActive)
                          ? (v) {
                              if (v != null) {
                                setState(() => _launchConfirm = v);
                                ctrl.setConfig(
                                  int.tryParse(_thrController.text) ?? ctrl.configThrMg ?? 2000,
                                  _lpfSetting,
                                  int.tryParse(_fastMaxController.text) ?? ctrl.configFastMaxS ?? 30,
                                  _odrSel,
                                  v,
                                );
                              }
                            }
                          : null,
                    ),
                    const SizedBox(height: 16),
                    const Divider(),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        icon: const Icon(Icons.restart_alt, size: 16),
                        label: const Text('Reset to Defaults'),
                        style: TextButton.styleFrom(foregroundColor: secondaryTextColor(context)),
                        onPressed: (canEdit && !ctrl.isBusy && !ctrl.liveActive)
                            ? () async {
                                const defaultThr = 2000;
                                const defaultLpf = 1;
                                const defaultFastMax = 30;
                                const defaultOdrSel = 0x02;
                                const defaultLaunchConfirm = 3;
                                const defaultReserve = 5;
                                await ctrl.setConfig(defaultThr, defaultLpf, defaultFastMax, defaultOdrSel, defaultLaunchConfirm,
                                    reserveMin: defaultReserve);
                                setState(() {
                                  _thrController.text = defaultThr.toString();
                                  _thrChanged = false;
                                  _lpfSetting = defaultLpf;
                                  _fastMaxController.text = defaultFastMax.toString();
                                  _fastMaxChanged = false;
                                  _odrSel = defaultOdrSel;
                                  _launchConfirm = defaultLaunchConfirm;
                                  _reserveController.text = defaultReserve.toString();
                                  _reserveChanged = false;
                                });
                              }
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 24),

            // ----------------------------------------------------------------
            // Payload firmware (field update via the UART bootloader)
            // ----------------------------------------------------------------
            Text(
              'Payload Firmware',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            FirmwareCard(ctrl: ctrl),

            const SizedBox(height: 24),

            // ----------------------------------------------------------------
            // App settings
            // ----------------------------------------------------------------
            Text(
              'App Settings',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  ListTile(
                    title: const Text('Theme'),
                    trailing: DropdownButton<ThemeMode>(
                      value: ctrl.themeMode,
                      underline: const SizedBox(),
                      items: const [
                        DropdownMenuItem(
                            value: ThemeMode.system, child: Text('System')),
                        DropdownMenuItem(
                            value: ThemeMode.light, child: Text('Light')),
                        DropdownMenuItem(
                            value: ThemeMode.dark, child: Text('Dark')),
                      ],
                      onChanged: (v) {
                        if (v != null) ctrl.setThemeMode(v);
                      },
                    ),
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    title: const Text('Units'),
                    subtitle: Text(
                        ctrl.useImperial ? 'Imperial (ft, lbf)' : 'Metric (m, N)'),
                    value: ctrl.useImperial,
                    onChanged: (v) => ctrl.setUnits(v),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
