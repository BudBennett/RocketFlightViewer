import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../controllers/flight_controller.dart';
import '../widgets/flight_chart.dart';
import '../widgets/live_widget.dart';
import '../widgets/stats_widget.dart';
import '../widgets/monitor_widget.dart';
import '../widgets/firmware_widgets.dart';
import '../widgets/save_flights_dialog.dart';
import 'settings_screen.dart';
import 'history_screen.dart';
import 'imu_cal_screen.dart';

Future<void> _saveFlightData(BuildContext context, FlightController ctrl) async {
  final fileName = ctrl.defaultExportFileName;
  ctrl.exportCsv(fileName);
}

String _saveFlightDataLabel(FlightController ctrl) {
  final n = ctrl.flightData?.metadata.flightNumber;
  return n != null ? 'Save Flight $n Data' : 'Save Flight Data';
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  bool _showMonitor = false;
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onHistory = _tabController.index == 2;
    return Consumer<FlightController>(
      builder: (context, ctrl, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('Rocket Flight Viewer'),
            actions: [
              if (!Platform.isAndroid)
                IconButton(
                  icon: Icon(
                    Icons.terminal,
                    color: _showMonitor ? Theme.of(context).colorScheme.primary : null,
                  ),
                  tooltip: 'Toggle monitor',
                  onPressed: () => setState(() => _showMonitor = !_showMonitor),
                ),
            ],
            bottom: TabBar(
              controller: _tabController,
              tabs: const [
                Tab(icon: Icon(Icons.rocket_launch), text: 'Flight Data'),
                Tab(icon: Icon(Icons.settings), text: 'Settings'),
                Tab(icon: Icon(Icons.history), text: 'History'),
              ],
            ),
          ),
          body: Column(
            children: [
              if (!onHistory) _ConnectionBar(ctrl: ctrl),
              if (!onHistory) _StatusBar(ctrl: ctrl),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _FlightDataTab(ctrl: ctrl),
                    const SettingsScreen(),
                    const HistoryScreen(),
                  ],
                ),
              ),
              if (_showMonitor)
                SizedBox(
                  height: 200,
                  child: MonitorWidget(
                    entries: ctrl.commLog,
                    onClear: ctrl.clearLog,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Flight Data tab
// ---------------------------------------------------------------------------

class _FlightDataTab extends StatefulWidget {
  final FlightController ctrl;

  const _FlightDataTab({required this.ctrl});

  @override
  State<_FlightDataTab> createState() => _FlightDataTabState();
}

class _FlightDataTabState extends State<_FlightDataTab> {
  bool _statsVisible = true;

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    return Column(
      children: [
        if (ctrl.isConnected) _FlightDataActionRow(ctrl: ctrl),
        if (ctrl.isConnected) FirmwareBanner(ctrl: ctrl),
        Expanded(child: _buildContent(context, ctrl)),
      ],
    );
  }

  Widget _buildContent(BuildContext context, FlightController ctrl) {
    if (ctrl.liveActive) {
      return LiveWidget(
        sample: ctrl.liveSample,
        history: ctrl.liveHistory,
        useImperial: ctrl.useImperial,
        baroType: ctrl.baroType,
        onCalibrate: ctrl.calSupported && !Platform.isAndroid
            ? () {
                ctrl.stopLive();
                Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const ImuCalScreen()));
              }
            : null,
      );
    }

    if (ctrl.payloadSleeping) {
      return const Center(
        child: Text(
          'Payload sleeping — charging. Unplug and replug USB to resume.',
        ),
      );
    }

    if (ctrl.isBusy) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(ctrl.statusMessage, style: const TextStyle(fontSize: 13)),
          if (ctrl.downloadProgress > 0) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: LinearProgressIndicator(value: ctrl.downloadProgress),
            ),
          ],
        ],
      );
    }

    if (ctrl.flightData != null && !ctrl.flightData!.isEmpty) {
      if (Platform.isAndroid) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _FlightTabs(ctrl: ctrl),
              const SizedBox(height: 8),
              _AndroidSaveRow(
                key: ValueKey(ctrl.flightData!.metadata.fingerprint ?? ctrl.viewIndex),
                ctrl: ctrl,
              ),
              const SizedBox(height: 8),
              _SaveFlightsButton(ctrl: ctrl),
              if (ctrl.flightStats != null) ...[
                const SizedBox(height: 12),
                StatsWidget(
                  stats: ctrl.flightStats!,
                ),
              ],
            ],
          ),
        );
      }

      return Column(
        children: [
          _FlightTabs(ctrl: ctrl),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.save_alt, size: 16),
                    label: Text(_saveFlightDataLabel(ctrl)),
                    onPressed: () => _saveFlightData(context, ctrl),
                  ),
                  _SaveFlightsButton(ctrl: ctrl),
                ],
              ),
            ),
          ),
          Expanded(
            child: FlightChart(
              data: ctrl.flightData!,
              useImperial: ctrl.useImperial,
            ),
          ),
          if (ctrl.flightStats != null) ...[
            InkWell(
              onTap: () => setState(() => _statsVisible = !_statsVisible),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Row(
                  children: [
                    Icon(
                      _statsVisible ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _statsVisible ? 'Hide Stats' : 'Show Stats',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_statsVisible)
              SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: StatsWidget(
                  stats: ctrl.flightStats!,
                ),
              ),
          ],
        ],
      );
    }

    return Center(
      child: Text(
        ctrl.bootloaderResident != null
            ? 'Payload is in update mode'
            : ctrl.isLegacy
            ? 'This payload\'s firmware is too old for this Viewer.\n'
                'Update it (Settings → Payload Firmware) to read flights.'
            : ctrl.isConnected && ctrl.storage != null && !ctrl.storage!.known
            ? 'Payload memory is not set up yet — press Erase to set it up.'
            : ctrl.isConnected && ctrl.hasStorage && ctrl.flights.isEmpty
            ? 'No flights stored on the payload'
            : ctrl.isConnected
            ? 'Press Download Flights to read the flights from the payload'
            : Platform.isAndroid
                ? 'Connect a USB device and tap Connect'
                : 'Select a serial port and connect',
      ),
    );
  }
}

class _FlightDataActionRow extends StatelessWidget {
  final FlightController ctrl;

  const _FlightDataActionRow({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final disableNonLive = ctrl.isBusy || ctrl.liveActive;

    // In update mode only the bootloader is listening — app commands would
    // go unanswered (and keep resetting its idle timer).
    if (ctrl.bootloaderResident != null) return const SizedBox.shrink();

    if (ctrl.payloadSleeping) {
      // No app-side "Reconnect" anymore — the firmware only wakes on a real
      // unplug/replug (or the physical arm-magnet gesture), so there is
      // nothing left for a button here to do.
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          'Unplug and replug USB to resume.',
          style: TextStyle(fontStyle: FontStyle.italic),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _actions(context, disableNonLive),
          if (ctrl.storage != null) _MemoryStatus(ctrl: ctrl),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context, bool disableNonLive) {
    return Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          if (ctrl.hasStorage)
            _ActionButton(
              label: ctrl.flights.isEmpty
                  ? 'Download Flights'
                  : 'Download Flights (${ctrl.flights.length})',
              icon: Icons.download,
              busy: disableNonLive || ctrl.flights.isEmpty,
              onPressed: () => ctrl.downloadAllFlights(),
            ),
          if (ctrl.hasStorage)
            _ActionButton(
              label: 'Erase',
              icon: Icons.delete_forever,
              busy: disableNonLive,
              danger: true,
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (_) => AlertDialog(
                    title: const Text('Erase payload memory?'),
                    content: Text(() {
                      final all = ctrl.flights;
                      if (all.isEmpty) {
                        return 'This clears the payload memory and checks its size.';
                      }
                      final unsaved = [
                        for (final f in all)
                          if (!ctrl.isFlightSaved(f)) 'Flight ${f.number}',
                      ];
                      return 'This permanently deletes all ${all.length} '
                          'flight${all.length == 1 ? '' : 's'} on the payload. '
                          'Flight numbering restarts at 1.\n\n'
                          '${unsaved.isEmpty ? 'All of them are saved on this computer.' : 'Not saved on this computer — these will be lost: ${unsaved.join(', ')}.'}';
                    }()),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(context, true),
                        style: TextButton.styleFrom(
                            foregroundColor: Colors.red),
                        child: const Text('Erase'),
                      ),
                    ],
                  ),
                );
                if (ok == true) ctrl.eraseStorage();
              },
            ),
          _ActionButton(
            label: ctrl.liveActive ? 'Stop Live' : 'Live',
            icon: ctrl.liveActive ? Icons.stop_circle_outlined : Icons.sensors,
            busy: ctrl.isBusy,
            onPressed: () {
              if (ctrl.liveActive) {
                ctrl.stopLive();
              } else {
                ctrl.startLive();
              }
            },
          ),
          _ActionButton(
            label: 'Sleep (Charging)',
            icon: Icons.bedtime_outlined,
            busy: disableNonLive,
            onPressed: () => ctrl.sleepForCharging(),
          ),
        ],
    );
  }
}

// ---------------------------------------------------------------------------
// Memory status line: size, flights, free space, whether it will arm
// ---------------------------------------------------------------------------

class _MemoryStatus extends StatelessWidget {
  final FlightController ctrl;
  const _MemoryStatus({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final st = ctrl.storage!;
    final small = Theme.of(context).textTheme.bodySmall;
    if (!st.known) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          'Memory not set up — the payload won\'t arm until you press Erase.',
          style: small?.copyWith(color: Colors.orange),
        ),
      );
    }
    String kb(int b) => '${(b / 1024).toStringAsFixed(b < 10240 ? 1 : 0)} KB';
    final n = st.flightCount;
    final text = 'Memory ${kb(st.sizeBytes)}: $n flight${n == 1 ? '' : 's'}, '
        '${kb(st.freeBytes)} free';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        st.canArm
            ? text
            : '$text — FULL: needs ${kb(st.reserveBytes)} to arm. '
                'Download and erase, or shorten Max Descent Recording Time in Settings.',
        style: st.canArm ? small : small?.copyWith(color: Colors.orange),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Flight tabs (downloaded flights) + save buttons, above the chart/stats
// ---------------------------------------------------------------------------

class _FlightTabs extends StatelessWidget {
  final FlightController ctrl;
  const _FlightTabs({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final list = ctrl.downloaded;
    if (list.length < 2) return const SizedBox.shrink();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Row(
        children: [
          for (var i = 0; i < list.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Flight ${list[i].metadata.flightNumber ?? i + 1}'),
                    if (ctrl.isDataSaved(list[i])) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.check, size: 14, color: Colors.green[400]),
                    ],
                  ],
                ),
                tooltip: ctrl.isDataSaved(list[i]) ? 'Saved on this computer' : 'Not saved yet',
                selected: i == ctrl.viewIndex,
                showCheckmark: false,
                onSelected: (_) => ctrl.viewFlight(i),
              ),
            ),
        ],
      ),
    );
  }
}

class _SaveFlightsButton extends StatelessWidget {
  final FlightController ctrl;
  const _SaveFlightsButton({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    if (ctrl.downloaded.length < 2) return const SizedBox.shrink();
    return OutlinedButton.icon(
      icon: const Icon(Icons.library_add_check_outlined, size: 16),
      label: const Text('Save Flights…'),
      onPressed: () => showSaveFlights(context, ctrl),
    );
  }
}

// ---------------------------------------------------------------------------
// Connection bar
// ---------------------------------------------------------------------------

class _ConnectionBar extends StatefulWidget {
  final FlightController ctrl;
  const _ConnectionBar({required this.ctrl});

  @override
  State<_ConnectionBar> createState() => _ConnectionBarState();
}

class _ConnectionBarState extends State<_ConnectionBar> {
  List<String> _ports = [];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    await widget.ctrl.refreshPorts();
    if (!mounted) return;
    setState(() => _ports = widget.ctrl.availablePorts);
    if (!_ports.contains(widget.ctrl.selectedPort)) {
      widget.ctrl.selectPort(_ports.isNotEmpty ? _ports.first : null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: Platform.isAndroid ? 'Scan for USB devices' : 'Refresh port list',
            onPressed: ctrl.isBusy ? null : () => _refresh(),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              value: _ports.contains(ctrl.selectedPort) ? ctrl.selectedPort : null,
              hint: Text(Platform.isAndroid ? 'Select USB device' : 'Select port'),
              items: _ports
                  .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                  .toList(),
              onChanged: ctrl.isConnected || ctrl.isBusy
                  ? null
                  : (p) => ctrl.selectPort(p),
            ),
          ),
          const SizedBox(width: 12),
          ElevatedButton(
            // While asleep, neither Disconnect nor Connect can do anything
            // useful: the PIC only wakes on a real unplug/replug, which the
            // app already detects on its own (onDisconnect fires when the
            // COM port itself disappears) and resets payloadSleeping then.
            // Closing our own handle here and reopening it would just hand
            // back a "connected" port the sleeping PIC never answers,
            // reproducing the confusing read-failed reconnect this button
            // is disabled to prevent.
            onPressed: ctrl.isBusy || ctrl.payloadSleeping
                ? null
                : ctrl.isConnected
                    ? ctrl.disconnect
                    : () => ctrl.connect(),
            style: ElevatedButton.styleFrom(
              backgroundColor: ctrl.isBusy || ctrl.payloadSleeping
                  ? null
                  : ctrl.isConnected
                      ? Colors.red[700]
                      : Colors.green[700],
              foregroundColor: ctrl.isBusy || ctrl.payloadSleeping ? null : Colors.white,
            ),
            child: Text(ctrl.payloadSleeping
                ? 'Sleeping…'
                : ctrl.isConnected
                    ? 'Disconnect'
                    : 'Connect'),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Status bar
// ---------------------------------------------------------------------------

class _StatusBar extends StatelessWidget {
  final FlightController ctrl;
  const _StatusBar({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      // payloadSleeping is checked ahead of isConnected — the status bar
      // otherwise looks identical to a normal connected/ready payload, which
      // is exactly the confusing state that led the user to try Disconnect/
      // Connect and hit a read-failed reconnect.
      color: ctrl.isError
          ? Colors.orange.withOpacity(0.35)
          : ctrl.isBusy
              ? cs.secondaryContainer.withOpacity(0.4)
              : ctrl.payloadSleeping
                  ? Colors.indigo.withOpacity(0.35)
                  : ctrl.isConnected
                      ? cs.primaryContainer.withOpacity(0.4)
                      : cs.surfaceContainerHighest.withOpacity(0.4),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          Icon(
            ctrl.isError
                ? Icons.cancel
                : ctrl.isBusy
                    ? Icons.hourglass_top
                    : ctrl.payloadSleeping
                        ? Icons.bedtime
                        : ctrl.isConnected
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
            size: 14,
            color: ctrl.isError
                ? Colors.red[400]
                : ctrl.isBusy
                    ? cs.secondary
                    : ctrl.payloadSleeping
                        ? Colors.indigo[300]
                        : ctrl.isConnected
                            ? Colors.green[400]
                            : cs.outline,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              ctrl.statusMessage,
              style: const TextStyle(fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (ctrl.productType != null) ...[
            const SizedBox(width: 8),
            _ProductChip(productType: ctrl.productType!),
          ],
          if (ctrl.batteryVoltage != null && !ctrl.payloadSleeping) ...[
            const SizedBox(width: 8),
            _BatteryChip(voltage: ctrl.batteryVoltage!),
          ],
        ],
      ),
    );
  }
}

class _ProductChip extends StatelessWidget {
  final int productType;
  const _ProductChip({required this.productType});

  @override
  Widget build(BuildContext context) {
    // Unified (2.2.0+) payloads show no product chip label beyond the memory
    // line; older firmware is flagged so it's obvious why nothing works.
    final label = productType == 2
        ? 'STD (old fw)'
        : productType == 3
        ? 'PRO (old fw)'
        : 'v2.2+';
    final color = Theme.of(context).colorScheme.outline;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        border: Border.all(color: color, width: 0.8),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(label, style: TextStyle(fontSize: 11, color: color)),
    );
  }
}

class _BatteryChip extends StatelessWidget {
  final double voltage;
  const _BatteryChip({required this.voltage});

  @override
  Widget build(BuildContext context) {
    final IconData icon;
    final Color color;
    if (voltage >= 4.0) {
      icon = Icons.battery_full;
      color = Colors.green[400]!;
    } else if (voltage >= 3.7) {
      icon = Icons.battery_4_bar;
      color = Colors.green[400]!;
    } else if (voltage >= 3.6) {
      icon = Icons.battery_2_bar;
      color = Colors.orange;
    } else {
      icon = Icons.battery_alert;
      color = Colors.red[400]!;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 2),
        Text(
          '${voltage.toStringAsFixed(2)}V',
          style: TextStyle(fontSize: 12, color: color),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Shared action button
// ---------------------------------------------------------------------------

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool busy;
  final bool danger;
  final VoidCallback onPressed;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.busy,
    required this.onPressed,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      icon: Icon(icon, size: 16),
      label: Text(label),
      onPressed: busy ? null : onPressed,
      style: danger
          ? OutlinedButton.styleFrom(foregroundColor: Colors.red)
          : null,
    );
  }
}

// ---------------------------------------------------------------------------
// Android inline filename field + save button
// ---------------------------------------------------------------------------

class _AndroidSaveRow extends StatefulWidget {
  final FlightController ctrl;
  const _AndroidSaveRow({super.key, required this.ctrl});

  @override
  State<_AndroidSaveRow> createState() => _AndroidSaveRowState();
}

class _AndroidSaveRowState extends State<_AndroidSaveRow> {
  late final TextEditingController _nameCtrl;

  @override
  void initState() {
    super.initState();
    final full = widget.ctrl.defaultExportFileName;
    _nameCtrl = TextEditingController(
      text: full.endsWith('.csv') ? full.substring(0, full.length - 4) : full,
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              suffixText: '.csv',
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            ),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          icon: const Icon(Icons.save_alt, size: 16),
          label: const Text('Save'),
          onPressed: () {
            final name = _nameCtrl.text.trim();
            if (name.isEmpty) return;
            widget.ctrl.exportCsv('$name.csv');
          },
        ),
      ],
    );
  }
}
