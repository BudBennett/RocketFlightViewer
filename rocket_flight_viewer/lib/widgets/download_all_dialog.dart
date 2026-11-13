import 'dart:io';
import 'package:flutter/material.dart';
import '../controllers/flight_controller.dart';
import '../models/payload_storage.dart';
import '../utils/theme_utils.dart';

/// Download All: checklist of the flights in payload memory (ticked unless
/// already saved on this computer), an editable file name per ticked flight,
/// a folder (desktop), then download + save, then an optional erase prompt.
/// Viewing or downloading never changes payload memory — erase is always
/// the user's choice.
Future<void> showDownloadAll(BuildContext context, FlightController ctrl) async {
  final items = await showDialog<List<(StoredFlight, String)>>(
    context: context,
    builder: (_) => _ChecklistDialog(ctrl: ctrl),
  );
  if (items == null || items.isEmpty || !context.mounted) return;

  String? folder;
  if (!Platform.isAndroid) {
    folder = await ctrl.pickSaveFolder();
    if (folder == null) return;
  }
  await ctrl.downloadAndSaveFlights(items, folder);
  if (!context.mounted || !ctrl.isConnected || ctrl.flights.isEmpty) return;
  await _offerErase(context, ctrl);
}

String _dur(Duration d) =>
    d.inMinutes > 0 ? '${d.inMinutes} min ${d.inSeconds % 60} s' : '${d.inSeconds} s';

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
  late final List<StoredFlight> _flights = widget.ctrl.flights;
  late final List<bool> _ticked =
      [for (final f in _flights) !widget.ctrl.isFlightSaved(f)];
  late final List<TextEditingController> _names = [
    for (final f in _flights)
      TextEditingController(text: widget.ctrl.defaultFileNameFor(f.number)),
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
      title: const Text('Download flights'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Flights already saved on this computer are unticked. '
              'Nothing on the payload is changed.',
              style: small,
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _flights.length,
                itemBuilder: (context, i) {
                  final f = _flights[i];
                  final saved = widget.ctrl.isFlightSaved(f);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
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
                              Text('Flight ${f.number}'),
                              Text(
                                '${_dur(f.duration)}${saved ? ' · saved' : ''}',
                                style: small,
                              ),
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
          child: Text('Download $n'),
        ),
      ],
    );
  }
}

/// Optional, never automatic. The only "will be lost" warning in the flow:
/// it names the flights not saved on this computer.
Future<void> _offerErase(BuildContext context, FlightController ctrl) async {
  final unsaved = [for (final f in ctrl.flights) if (!ctrl.isFlightSaved(f)) f.number];
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Erase payload memory?'),
      content: Text(unsaved.isEmpty
          ? 'All ${ctrl.flights.length} flights on the payload are saved on this '
              'computer. Erasing frees the memory and restarts flight numbering at 1.'
          : 'Not saved on this computer — these will be lost: '
              '${unsaved.map((n) => 'Flight $n').join(', ')}.\n\n'
              'Erasing frees the memory and restarts flight numbering at 1.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Keep flights'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(c, true),
          style: TextButton.styleFrom(foregroundColor: Colors.red),
          child: const Text('Erase'),
        ),
      ],
    ),
  );
  if (ok == true) await ctrl.eraseStorage();
}
