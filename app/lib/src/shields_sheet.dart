// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'browser_controller.dart';
import 'shields.dart';

/// Shields panel for the current site: blocked count, per-site toggles and
/// the blocking engine's status.
class ShieldsSheet extends StatelessWidget {
  const ShieldsSheet({
    super.key,
    required this.browser,
    required this.shields,
    required this.popupsBlocked,
    this.onForgetSite,
    this.onOpenUbo,
  });
  final BrowserController browser;
  final ShieldsController shields;
  final int popupsBlocked;

  /// Clears this site's cookies, storage, history and settings.
  final Future<void> Function(String url)? onForgetSite;

  /// Opens uBlock Origin's dashboard, when it is the blocking engine.
  final VoidCallback? onOpenUbo;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([browser, shields]),
      builder: (context, _) {
        final tab = browser.active;
        final url = tab?.url ?? '';
        final web = url.startsWith('http');
        final host = Uri.tryParse(url)?.host ?? '';
        final on = shields.shieldsOn(url);
        final small = Theme.of(context).textTheme.bodySmall;
        final updated = shields.updated;
        final ubo = shields.engine == 'ubo';
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              ListTile(
                leading: Icon(
                  on ? Icons.shield : Icons.shield_outlined,
                  size: 32,
                ),
                title: Text(
                  web ? host : 'Shields',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                subtitle: Text(
                  !web
                      ? 'Open a website to change its settings.'
                      : ubo
                      ? 'Ads and trackers are blocked by uBlock Origin'
                            '${popupsBlocked > 0 ? '. $popupsBlocked popups blocked' : ''}'
                      : '${tab?.blocked ?? 0} ads and trackers blocked on this page'
                            '${popupsBlocked > 0 ? ', $popupsBlocked popups' : ''}',
                ),
              ),
              if (web) ...[
                if (!ubo)
                  SwitchListTile(
                    secondary: const Icon(Icons.block),
                    title: const Text('Block ads and trackers'),
                    subtitle: Text(
                      on
                          ? 'On for this site'
                          : 'Off for this site. Reload to apply.',
                    ),
                    value: on,
                    onChanged: (v) async {
                      await shields.setShields(url, v);
                      await browser.reload();
                    },
                  ),
                SwitchListTile(
                  secondary: const Icon(Icons.fingerprint),
                  title: const Text('Relax fingerprinting protection'),
                  subtitle: const Text(
                    'For sites that break with strict protection (wrong time zone, '
                    'blurry canvas). This site can then tell your device apart more easily.',
                  ),
                  value: shields.fingerprintingRelaxed(url),
                  onChanged: (v) => shields.setFingerprintingRelaxed(url, v),
                ),
                if (onForgetSite != null)
                  ListTile(
                    leading: const Icon(Icons.local_fire_department_outlined),
                    title: const Text('Forget this site'),
                    subtitle: const Text(
                      'Deletes its cookies, storage, cache, history and settings.',
                    ),
                    onTap: () async {
                      await onForgetSite!(url);
                      if (context.mounted) Navigator.pop(context);
                    },
                  ),
                if (shields.restartNeeded)
                  ListTile(
                    leading: const Icon(Icons.restart_alt),
                    title: const Text('Restart Bacchus to apply'),
                    subtitle: const Text(
                      'Fingerprinting settings are read when the engine starts. '
                      'Open tabs are closed.',
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: shields.restart,
                      child: const Text('Restart'),
                    ),
                  ),
              ],
              const Divider(),
              if (ubo)
                ListTile(
                  leading: const Icon(Icons.extension_outlined),
                  title: const Text('Managed by uBlock Origin'),
                  subtitle: const Text(
                    'Filter lists, per-site switches and your own filters are in its dashboard. '
                    'Tracking-parameter removal and beacon blocking stay on.',
                  ),
                  trailing: onOpenUbo == null
                      ? null
                      : TextButton(
                          onPressed: () {
                            Navigator.pop(context);
                            onOpenUbo!();
                          },
                          child: const Text('Open'),
                        ),
                )
              else
                ListTile(
                  leading: const Icon(Icons.filter_list),
                  title: Text(
                    shields.ready
                        ? '${shields.rules} filter rules'
                        : 'Blocking engine starting…',
                  ),
                  subtitle: Text(
                    [
                      if (updated != null)
                        'Lists from ${shields.source == 'bundled' ? 'this app version' : 'the network'}, '
                            '${updated.year}-${updated.month.toString().padLeft(2, '0')}-${updated.day.toString().padLeft(2, '0')}',
                      if (shields.errors.isNotEmpty)
                        'Problems: ${shields.errors.entries.map((e) => '${e.key}: ${e.value}').join('; ')}',
                    ].join('\n'),
                  ),
                  trailing: TextButton(
                    onPressed: shields.updating ? null : shields.updateLists,
                    child: Text(shields.updating ? 'Updating…' : 'Update'),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'Always on: strict tracking protection, cookie isolation, cookie-banner rejection, '
                  'HTTPS-only, encrypted DNS, Global Privacy Control, tracking-parameter removal.',
                  style: small,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
