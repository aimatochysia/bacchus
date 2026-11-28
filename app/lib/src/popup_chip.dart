// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'popup_policy.dart';

/// Small, non-modal notification shown top-right when a site tries to open a
/// popup or new tab. The page underneath stays usable.
class PopupChip extends StatelessWidget {
  const PopupChip({
    super.key,
    required this.openerHost,
    required this.targetHost,
    required this.count,
    required this.onChoice,
  });

  final String openerHost;
  final String targetHost;
  final int count;
  final ValueChanged<PopupChoice> onChoice;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: Material(
        elevation: 4,
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.open_in_new_off, size: 18, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      count > 1
                          ? '$openerHost tried to open $count popups'
                          : '$openerHost wants to open a popup',
                      style: text.labelLarge,
                    ),
                  ),
                ],
              ),
              if (targetHost.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 26, top: 2),
                  child: Text(
                    targetHost,
                    style: text.bodySmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => onChoice(PopupChoice.trustSite),
                    child: const Text('Trust site'),
                  ),
                  TextButton(
                    onPressed: () => onChoice(PopupChoice.allowOnce),
                    child: const Text('Allow once'),
                  ),
                  IconButton(
                    tooltip: 'Deny',
                    onPressed: () => onChoice(PopupChoice.deny),
                    icon: const Icon(Icons.close),
                  ),
                  IconButton(
                    tooltip: 'Block popups from this site',
                    onPressed: () => onChoice(PopupChoice.block),
                    icon: const Icon(Icons.block),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
