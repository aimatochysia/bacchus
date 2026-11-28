// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'downloads.dart';
import 'safety.dart';

String formatBytes(int b) {
  if (b < 0) return '?';
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  if (b < 1024 * 1024 * 1024) {
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

class DownloadsSheet extends StatelessWidget {
  const DownloadsSheet({
    super.key,
    required this.downloads,
    required this.virusTotalOn,
  });
  final DownloadsController downloads;
  final bool virusTotalOn;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final items = downloads.items
            .where((d) => d.state != DownloadState.discarded)
            .toList();
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.85,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 12),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Downloads',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      TextButton(
                        onPressed: downloads.clearFinished,
                        child: const Text('Clear finished'),
                      ),
                    ],
                  ),
                ),
                if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'No downloads. Files are checked on this device before you save them.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                for (final d in items)
                  _DownloadCard(
                    d: d,
                    downloads: downloads,
                    virusTotalOn: virusTotalOn,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DownloadCard extends StatelessWidget {
  const _DownloadCard({
    required this.d,
    required this.downloads,
    required this.virusTotalOn,
  });
  final Download d;
  final DownloadsController downloads;
  final bool virusTotalOn;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    Widget line(IconData icon, String text, {Color? color}) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: small?.copyWith(color: color)),
          ),
        ],
      ),
    );
    final status = switch (d.state) {
      DownloadState.downloading =>
        '${formatBytes(d.bytes)} of ${formatBytes(d.size)}',
      DownloadState.ready => '${formatBytes(d.bytes)} · checked, not saved yet',
      DownloadState.saved => '${formatBytes(d.bytes)} · saved',
      DownloadState.failed => 'Failed: ${d.error ?? 'unknown error'}',
      DownloadState.discarded => 'Deleted',
    };
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      color: d.dangerous ? scheme.errorContainer : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  d.dangerous
                      ? Icons.dangerous_outlined
                      : Icons.insert_drive_file_outlined,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    d.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(status, style: small),
            ),
            if (d.state == DownloadState.downloading)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(
                  value: d.size > 0 ? d.bytes / d.size : null,
                ),
              ),
            Text(Uri.tryParse(d.url)?.host ?? '', style: small),
            if (d.knownMalware)
              line(
                Icons.dangerous,
                'Known malware: this exact file is in MalwareBazaar.',
                color: scheme.error,
              ),
            if (d.urlVerdict != null)
              line(
                Icons.dangerous,
                'The download address is on ${d.urlVerdict!.listName}.',
                color: scheme.error,
              ),
            for (final w in d.warnings)
              line(Icons.warning_amber, fileWarningText(w)),
            if (d.vt != null)
              line(
                d.vt!.bad ? Icons.dangerous : Icons.travel_explore,
                d.vt!.summary,
                color: d.vt!.bad ? scheme.error : null,
              ),
            if (d.state == DownloadState.ready &&
                !d.dangerous &&
                d.warnings.isEmpty)
              line(
                Icons.verified_outlined,
                'No match in the local malware lists.',
              ),
            if (d.sha256 != null)
              InkWell(
                onTap: () => Clipboard.setData(ClipboardData(text: d.sha256!)),
                child: line(
                  Icons.tag,
                  'SHA-256 ${d.sha256!.substring(0, 16)}… (tap to copy)',
                ),
              ),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 4,
              children: [
                if (d.state == DownloadState.ready &&
                    virusTotalOn &&
                    d.vt == null)
                  TextButton(
                    onPressed: d.vtRunning
                        ? null
                        : () => downloads.checkVirusTotal(d),
                    child: Text(
                      d.vtRunning ? 'Checking…' : 'Check hash on VirusTotal',
                    ),
                  ),
                if (d.state == DownloadState.downloading)
                  TextButton(
                    onPressed: () => downloads.discard(d),
                    child: const Text('Cancel'),
                  ),
                if (d.state == DownloadState.ready) ...[
                  TextButton(
                    onPressed: () => downloads.discard(d),
                    child: const Text('Delete'),
                  ),
                  d.dangerous
                      ? TextButton(
                          onPressed: () => _confirmSave(context),
                          child: const Text('Save anyway'),
                        )
                      : FilledButton.tonal(
                          onPressed: () => _save(context),
                          child: const Text('Save'),
                        ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save(BuildContext context) async {
    try {
      await downloads.save(d);
    } on PlatformException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not save: ${e.message}')));
      }
    }
  }

  Future<void> _confirmSave(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.dangerous_outlined),
        title: const Text('Save a dangerous file?'),
        content: const Text(
          'This file matched a malware list. Opening it could harm your device '
          'or steal your data.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Don\'t save'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Save anyway'),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) await _save(context);
  }
}
