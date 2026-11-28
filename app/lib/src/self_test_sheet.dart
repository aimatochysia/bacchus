// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'files.dart';
import 'self_test.dart';

/// Results of a self-test run, grouped, with report export and outside checks.
class SelfTestSheet extends StatelessWidget {
  const SelfTestSheet({
    super.key,
    required this.run,
    required this.onOpen,
    required this.onRerun,
  });

  final SelfTestRun run;
  final ValueChanged<String> onOpen;
  final VoidCallback onRerun;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: run.report()));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Report copied')));
    }
  }

  Future<void> _save(BuildContext context) async {
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(
      RegExp(r'[:.]'),
      '-',
    );
    try {
      final ok = await saveTextFile(
        'bacchus-selftest-$stamp.txt',
        run.report(),
      );
      if (context.mounted && ok) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Report saved')));
      }
    } on PlatformException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not save: ${e.message}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final groups = <String, List<SelfTestResult>>{};
    for (final r in run.results) {
      groups.putIfAbsent(r.group, () => []).add(r);
    }
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text('Self-test', style: text.titleLarge),
          Text(
            '${run.count(TestStatus.pass)} passed · ${run.count(TestStatus.fail)} failed · '
            '${run.count(TestStatus.info)} info',
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _copy(context),
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy report'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _save(context),
                  icon: const Icon(Icons.save_alt),
                  label: const Text('Save report'),
                ),
              ),
            ],
          ),
          for (final MapEntry(key: group, value: items) in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 4),
              child: Text(group, style: text.titleMedium),
            ),
            for (final r in items)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  switch (r.status) {
                    TestStatus.pass => Icons.check_circle,
                    TestStatus.fail => Icons.cancel,
                    TestStatus.info => Icons.info_outline,
                  },
                  color: switch (r.status) {
                    TestStatus.pass => Colors.green,
                    TestStatus.fail => scheme.error,
                    TestStatus.info => scheme.outline,
                  },
                ),
                title: Text(r.name),
                subtitle: Text(r.detail),
              ),
          ],
          const Divider(height: 32),
          Text('Check on outside sites', style: text.titleMedium),
          for (final (label, url) in externalChecks)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.open_in_browser),
              title: Text(label),
              subtitle: Text(url),
              onTap: () {
                Navigator.pop(context);
                onOpen(url);
              },
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(context);
              onRerun();
            },
            icon: const Icon(Icons.refresh),
            label: const Text('Run again'),
          ),
        ],
      ),
    );
  }
}
