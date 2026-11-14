import 'dart:io';
import 'package:flutter/material.dart';
import '../controllers/flight_controller.dart';
import '../models/flight_data.dart';
import '../utils/theme_utils.dart';

/// Save Flights…: checklist of the downloaded flights (ticked unless already
/// saved on this computer), an editable file name per ticked flight, a
/// folder (desktop), then save. Works from memory — nothing is re-read from
/// the payload, and payload memory is never changed here.
Future<void> showSaveFlights(BuildContext context, FlightController ctrl) async {
  final items = await showDialog<List<(FlightData, String)>>(
    context: context,
    builder: (_) => _ChecklistDialog(ctrl: ctrl),
  );
  if (items == null || items.isEmpty || !context.mounted) return;

  String? folder;
  if (!Platform.isAndroid) {
    folder = await ctrl.pickSaveFolder();
    if (folder == null) return;
  }
  await ctrl.saveFlights(items, folder);
}

String _dur(FlightData d) {
  final s = d.samples;
  if (s.isEmpty) return '0 s';
  final secs = (s.last.timeMs / 1000).round();
  return secs >= 60 ? '${secs ~/ 60} min ${secs % 60} s' : '$secs s';
}

/// Keeps names usable as file names on every platform, and ending in .csv.
String _cleanName(String s) {
  var n = s.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  if (n.isEmpty) return n;
  if (!n.toLowerCase().endsWith('.csv')) n = '$n.csv';
  return n;
}

class _ChecklistDialog extends StatefulWidget {
  final FlightController ctrl;
  const _ChecklistDialog({required this.ctrl});

  @override
  State<_ChecklistDialog> createState() => _ChecklistDialogState();
}

class _ChecklistDialogState extends State<_ChecklistDialog> {
  late final List<FlightData> _flights = widget.ctrl.downloaded;
  late final List<bool> _ticked =
      [for (final d in _flights) !widget.ctrl.isDataSaved(d)];
  late final List<TextEditingController> _names = [
    for (final d in _flights)
      TextEditingController(
          text: widget.ctrl.defaultFileNameFor(d.metadata.flightNumber ?? 0)),
  ];

  @override
  void dispose() {
    for (final c in _names) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = _ticked.where((t) => t).length;
    final badName = [
      for (var i = 0; i < _flights.length; i++)
        if (_ticked[i] && _cleanName(_names[i].text).isEmpty) i,
    ].isNotEmpty;
    final small = Theme.of(context)
        .textTheme
        .bodySmall
        ?.copyWith(color: secondaryTextColor(context));

    return AlertDialog(
      title: const Text('Save flights'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Flights already saved on this computer are unticked.', style: small),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _flights.length,
                itemBuilder: (context, i) {
                  final d = _flights[i];
                  final saved = widget.ctrl.isDataSaved(d);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Checkbox(
                          value: _ticked[i],
                          onChanged: (v) => setState(() => _ticked[i] = v ?? false),
                        ),
                        SizedBox(
                          width: 150,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Flight ${d.metadata.flightNumber ?? i + 1}'),
                              Text('${_dur(d)}${saved ? ' · saved' : ''}', style: small),
                            ],
                          ),
                        ),
                        Expanded(
                          child: TextField(
                            controller: _names[i],
                            enabled: _ticked[i],
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: n == 0 || badName
              ? null
              : () => Navigator.pop(context, [
                    for (var i = 0; i < _flights.length; i++)
                      if (_ticked[i]) (_flights[i], _cleanName(_names[i].text)),
                  ]),
          child: Text('Save $n'),
        ),
      ],
    );
  }
}
