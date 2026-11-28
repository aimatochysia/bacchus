// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'self_test.dart';

/// Results of a self-test run, plus links to outside checks.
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Self-test: ${run.passed} passed, ${run.failed} failed',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (final r in run.results)
            ListTile(
              dense: true,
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
          const Divider(),
          Text(
            'Check on outside sites',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final (label, url) in externalChecks)
            ListTile(
              dense: true,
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
