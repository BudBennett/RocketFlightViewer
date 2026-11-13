import 'dart:io';
import 'package:flutter/material.dart';
import '../controllers/flight_controller.dart';
import '../models/firmware_package.dart';
import '../utils/theme_utils.dart';

// Firmware updates are desktop-only (decided 2026-11-09): updating is a
// bench job, phone USB/OTG is the likeliest place for an interruption, and
// Android users need the desktop viewer for plotting anyway. Android shows
// versions and points to the desktop viewer. Remove this gate to enable it —
// the update code itself is shared.
final bool _canUpdateHere = !Platform.isAndroid;
const _useDesktop =
    'Use the desktop Viewer (Windows/Mac/Linux) to update payload firmware.';

const _keepConnected =
    'Takes about 10 seconds. Keep the USB cable connected until it finishes. '
    'Recorded flights and payload settings are kept, but downloading any '
    'flights you want first is a good idea.';

const _storageChange =
    'Takes about 10 seconds. Keep the USB cable connected until it finishes.\n\n'
    'This update changes how flights are stored. Flights now on the payload '
    'can\'t be read afterwards, and the payload must be erased (Erase button) '
    'before it will arm. Download any flights you want to keep first, using '
    'the Viewer version you used before this one.';

/// Update note for installing [img] on the connected payload.
String _updateNote(FlightController ctrl, FirmwareImage img) {
  final pt = ctrl.productType;
  return pt != null && img.changesStorageFrom(pt) ? _storageChange : _keepConnected;
}

bool _needsConfirm(FlightController ctrl, FirmwareImage img) =>
    _updateNote(ctrl, img) == _storageChange;

/// Asks for confirmation, then installs [img]. Used by the Settings card.
Future<void> confirmAndUpdate(
  BuildContext context,
  FlightController ctrl,
  FirmwareImage img,
) async {
  final cur = ctrl.payloadFw?.version;
  final verb = cur == null || img.version > cur
      ? 'Update'
      : img.version == cur
      ? 'Reinstall'
      : 'Downgrade';
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('$verb payload firmware?'),
      content: Text(
        '${cur ?? '?'} → ${img.version}  (${img.description})\n\n${_updateNote(ctrl, img)}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Cancel'),
        ),
        TextButton(onPressed: () => Navigator.pop(c, true), child: Text(verb)),
      ],
    ),
  );
  if (ok == true) await ctrl.updateFirmware(img);
}

/// Payload stuck in the bootloader with no valid app: the bootloader only
/// reports the chip, so the user confirms which board this is (defaulting to
/// the last payload identified this session).
Future<void> showRecoveryDialog(
  BuildContext context,
  FlightController ctrl,
) async {
  final bl = ctrl.bootloaderResident;
  final pkg = ctrl.firmwarePackage;
  if (bl == null) return;
  final images = pkg?.imagesForDevid(bl.devid) ?? [];
  if (images.isEmpty) {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('No firmware for this payload'),
        content: Text(
          pkg == null
              ? 'No firmware package is loaded. Use "Load from file" in Settings.'
              : 'The loaded firmware package has no image for chip ID 0x${bl.devid.toRadixString(16)}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    return;
  }
  final last = ctrl.lastIdentity;
  bool isLast(FirmwareImage i) =>
      last != null && i.matches(last.$1, last.$2, bl.devid);
  FirmwareImage? pick = images.where(isLast).firstOrNull;
  final chosen = await showDialog<FirmwareImage>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        title: const Text('Reinstall payload firmware'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The last update did not finish, so the payload is waiting in '
                'update mode. Select which payload this is:',
              ),
              const SizedBox(height: 8),
              RadioGroup<FirmwareImage>(
                groupValue: pick,
                onChanged: (v) => setState(() => pick = v),
                child: Column(
                  children: [
                    for (final img in images)
                      RadioListTile<FirmwareImage>(
                        value: img,
                        dense: true,
                        title: Text(img.description),
                        subtitle: Text(
                          'Firmware ${img.version}'
                          '${isLast(img) ? ' — last connected payload' : ''}',
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Picking the wrong type is not permanent (reinstall with the right one), '
                'but the payload won\'t work correctly until you do.',
                style: TextStyle(fontSize: 12, color: secondaryTextColor(c)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: pick == null ? null : () => Navigator.pop(c, pick),
            child: const Text('Install'),
          ),
        ],
      ),
    ),
  );
  if (chosen != null) await ctrl.updateFirmware(chosen);
}

/// Shown under the Flight Data action row: update offer, recovery, or a
/// one-time "needs factory update" note.
class FirmwareBanner extends StatelessWidget {
  final FlightController ctrl;
  const FirmwareBanner({super.key, required this.ctrl});

  @override
  Widget build(BuildContext context) {
    if (ctrl.isBusy || ctrl.updating) return const SizedBox.shrink();

    if (ctrl.bootloaderResident != null) {
      return _banner(
        context,
        color: Colors.orange,
        icon: Icons.system_update,
        text:
            'Payload is in update mode — the last firmware update did not finish.'
            '${_canUpdateHere ? '' : ' Reinstall the firmware with the desktop Viewer.'}',
        actions: [
          if (_canUpdateHere)
            FilledButton(
              onPressed: () => showRecoveryDialog(context, ctrl),
              child: const Text('Reinstall firmware'),
            ),
        ],
      );
    }
    // On Android, update availability is shown only in Settings.
    if (!_canUpdateHere || ctrl.updateBannerDismissed || ctrl.payloadSleeping) {
      return const SizedBox.shrink();
    }

    if (ctrl.updateAvailable) {
      final img = ctrl.matchingImage!;
      return _banner(
        context,
        color: Theme.of(context).colorScheme.primary,
        icon: Icons.system_update,
        text:
            'Payload firmware ${img.version} is available (payload has ${ctrl.payloadFw!.version}). '
            '${_needsConfirm(ctrl, img) ? 'This payload\'s firmware is too old for this Viewer to read its flights.' : _keepConnected}',
        actions: [
          TextButton(
            onPressed: ctrl.dismissUpdateBanner,
            child: const Text('Later'),
          ),
          FilledButton(
            onPressed: () => _needsConfirm(ctrl, img)
                ? confirmAndUpdate(context, ctrl, img)
                : ctrl.updateFirmware(img),
            child: const Text('Update now'),
          ),
        ],
      );
    }
    if (ctrl.needsFactoryUpdate) {
      return _banner(
        context,
        color: Theme.of(context).colorScheme.outline,
        icon: Icons.info_outline,
        text:
            'This payload\'s firmware predates USB updates. It needs a one-time '
            'factory update before it can be updated from this app.',
        actions: [
          TextButton(
            onPressed: ctrl.dismissUpdateBanner,
            child: const Text('Dismiss'),
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  Widget _banner(
    BuildContext context, {
    required Color color,
    required IconData icon,
    required String text,
    required List<Widget> actions,
  }) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 4,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Flexible(child: Text(text, style: const TextStyle(fontSize: 13))),
            ],
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// Settings tab card: payload / available versions, update, load from file.
class FirmwareCard extends StatelessWidget {
  final FlightController ctrl;
  const FirmwareCard({super.key, required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final pkg = ctrl.firmwarePackage;
    final img = ctrl.matchingImage;
    final fw = ctrl.payloadFw;
    final small = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: secondaryTextColor(context));

    final String payloadText;
    if (!ctrl.isConnected) {
      payloadText = 'Not connected';
    } else if (ctrl.bootloaderResident != null) {
      payloadText = 'Update mode (firmware must be reinstalled)';
    } else if (fw != null) {
      payloadText =
          '${fw.version}${fw.updatable ? '' : ' (not USB-updatable)'}';
    } else if (ctrl.needsFactoryUpdate) {
      payloadText = 'Older than 2.1.0 — needs a one-time factory update';
    } else {
      payloadText = '—';
    }

    final String availText;
    if (pkg == null) {
      availText = 'None loaded';
    } else if (img != null) {
      availText = '${img.version} for ${img.description} (${pkg.source})';
    } else {
      availText = '${pkg.version} (${pkg.source})';
    }

    final canAct = ctrl.isConnected && !ctrl.isBusy && !ctrl.liveActive;
    final cur = fw?.version;
    final label = img == null || cur == null
        ? 'Update Firmware'
        : img.version > cur
        ? 'Update to ${img.version}'
        : img.version == cur
        ? 'Reinstall ${img.version}'
        : 'Downgrade to ${img.version}';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _row(context, 'Payload firmware', payloadText),
            const SizedBox(height: 6),
            _row(context, 'Available', availText),
            if (ctrl.updating) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: ctrl.downloadProgress > 0 ? ctrl.downloadProgress : null,
              ),
              const SizedBox(height: 4),
              Text(ctrl.statusMessage, style: small),
            ],
            if (!_canUpdateHere) ...[
              const SizedBox(height: 12),
              Text(
                ctrl.updateAvailable
                    ? 'Firmware ${img!.version} is available. $_useDesktop'
                    : _useDesktop,
                style: small,
              ),
            ] else ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (ctrl.bootloaderResident != null)
                    FilledButton.icon(
                      icon: const Icon(Icons.system_update, size: 16),
                      label: const Text('Reinstall Firmware'),
                      onPressed: ctrl.isBusy
                          ? null
                          : () => showRecoveryDialog(context, ctrl),
                    )
                  else
                    FilledButton.icon(
                      icon: const Icon(Icons.system_update, size: 16),
                      label: Text(label),
                      onPressed: canAct && ctrl.canUpdateFirmware
                          ? () => confirmAndUpdate(context, ctrl, img!)
                          : null,
                    ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: const Text('Load from File…'),
                    onPressed: ctrl.isBusy
                        ? null
                        : () async {
                            final err = await ctrl.loadFirmwareFile();
                            if (err != null && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(err),
                                  backgroundColor: Colors.red,
                                ),
                              );
                            }
                          },
                  ),
                  if (ctrl.loadedFw != null)
                    TextButton(
                      onPressed: ctrl.isBusy ? null : ctrl.useBuiltInFirmware,
                      child: const Text('Use Built-in'),
                    ),
                ],
              ),
              if (ctrl.isConnected &&
                  fw != null &&
                  fw.updatable &&
                  img == null &&
                  pkg != null) ...[
                const SizedBox(height: 8),
                Text(
                  'This firmware package has no image for this payload\'s hardware.',
                  style: small,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String k, String v) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 130,
        child: Text(k, style: Theme.of(context).textTheme.labelLarge),
      ),
      Expanded(child: Text(v)),
    ],
  );
}
