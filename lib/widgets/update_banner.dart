import 'package:flutter/material.dart';
import '../services/update_service.dart';

/// "version is on the NAS" strip at the top of the main screen. Update
/// downloads and installs; Later hides it for that version (it comes back
/// for the next). Identical in every app; colours from the ColorScheme.
///
/// [isEInk] (Nov 21 2026, the Mudita Kompakt apps): white with a black
/// border, no moving progress bar, and the download count only changes in
/// steps of ten percent so the screen is not redrawn for every chunk.
class UpdateBanner extends StatelessWidget {
  final bool isEInk;
  const UpdateBanner({super.key, this.isEInk = false});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: UpdateService.dismissed,
      builder: (context, dismissed, _) => ValueListenableBuilder<UpdateInfo?>(
        valueListenable: UpdateService.available,
        builder: (context, info, _) {
          if (info == null || dismissed == info.version) return const SizedBox.shrink();
          final cs = Theme.of(context).colorScheme;
          if (isEInk) return _eInk(info);
          return ValueListenableBuilder<UpdatePhase>(
            valueListenable: UpdateService.phase,
            builder: (context, phase, __) {
              final busy = phase == UpdatePhase.downloading || phase == UpdatePhase.verifying || phase == UpdatePhase.installing;
              return Container(
                margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(14)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Icon(Icons.system_update_alt, size: 20, color: cs.onPrimaryContainer),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('$kUpdateAppName ${info.version} is on the NAS  ·  you have ${UpdateService.installedVersion}',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: cs.onPrimaryContainer)),
                    ),
                    if (!busy)
                      TextButton(
                        onPressed: () => UpdateService.dismiss(info.version),
                        style: TextButton.styleFrom(foregroundColor: cs.onPrimaryContainer, visualDensity: VisualDensity.compact),
                        child: const Text('Later'),
                      ),
                    if (!busy)
                      FilledButton(
                        onPressed: () => UpdateService.install(info),
                        style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('Update'),
                      ),
                  ]),
                  if (info.notes.isNotEmpty && !busy)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(30, 4, 4, 0),
                      child: Text(info.notes, maxLines: 4, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, height: 1.3, color: cs.onPrimaryContainer.withAlpha(217))),
                    ),
                  if (busy)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(30, 8, 4, 2),
                      child: ValueListenableBuilder<double>(
                        valueListenable: UpdateService.progress,
                        builder: (_, pr, ___) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          LinearProgressIndicator(value: phase == UpdatePhase.downloading ? pr : null, minHeight: 6, borderRadius: BorderRadius.circular(3)),
                          const SizedBox(height: 4),
                          Text(
                            phase == UpdatePhase.downloading
                                ? 'Downloading ${UpdateService.human((pr * info.size).round())} of ${UpdateService.human(info.size)}'
                                : phase == UpdatePhase.verifying
                                    ? 'Checking the download'
                                    : 'Handing over to the installer',
                            style: TextStyle(fontSize: 11.5, color: cs.onPrimaryContainer),
                          ),
                        ]),
                      ),
                    ),
                  ValueListenableBuilder<String>(
                    valueListenable: UpdateService.error,
                    builder: (_, err, ___) => err.isEmpty
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.fromLTRB(30, 6, 4, 0),
                            child: Text(err, style: TextStyle(fontSize: 12, color: cs.error)),
                          ),
                  ),
                ]),
              );
            },
          );
        },
      ),
    );
  }

  Widget _eInk(UpdateInfo info) {
    const ink = Colors.black;
    final btn = OutlinedButton.styleFrom(
      foregroundColor: ink,
      backgroundColor: Colors.white,
      side: const BorderSide(color: ink, width: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
      splashFactory: NoSplash.splashFactory,
    );
    return ValueListenableBuilder<UpdatePhase>(
      valueListenable: UpdateService.phase,
      builder: (context, phase, __) {
        final busy = phase == UpdatePhase.downloading || phase == UpdatePhase.verifying || phase == UpdatePhase.installing;
        return Container(
          margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(color: Colors.white, border: Border.all(color: ink, width: 2)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('$kUpdateAppName ${info.version} is on the NAS. You have ${UpdateService.installedVersion}.',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: ink)),
            if (info.notes.isNotEmpty && !busy)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(info.notes, maxLines: 3, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, height: 1.25, color: ink)),
              ),
            if (!busy)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  OutlinedButton(onPressed: () => UpdateService.dismiss(info.version), style: btn, child: const Text('LATER')),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () => UpdateService.install(info),
                    style: btn.copyWith(
                      backgroundColor: const WidgetStatePropertyAll(ink),
                      foregroundColor: const WidgetStatePropertyAll(Colors.white),
                    ),
                    child: const Text('UPDATE'),
                  ),
                ]),
              ),
            if (busy)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: ValueListenableBuilder<double>(
                  valueListenable: UpdateService.progress,
                  builder: (_, pr, ___) => Text(
                    phase == UpdatePhase.downloading
                        ? 'Downloading: ${(pr * 10).floor() * 10}% of ${UpdateService.human(info.size)}'
                        : phase == UpdatePhase.verifying
                            ? 'Checking the download'
                            : 'Handing over to the installer',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: ink),
                  ),
                ),
              ),
            ValueListenableBuilder<String>(
              valueListenable: UpdateService.error,
              builder: (_, err, ___) => err.isEmpty
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(err, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ink)),
                    ),
            ),
          ]),
        );
      },
    );
  }
}
