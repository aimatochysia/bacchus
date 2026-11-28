// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'core/vault.dart';
import 'search.dart';
import 'vault_screen.dart';

/// First-run screens: what Bacchus blocks, the password vault, and the
/// search engine. Shown once; everything here can be changed in Settings.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, required this.settings, this.vault});
  final AppSettings settings;
  final VaultService? vault;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _pages = PageController();
  int _page = 0;
  static const _count = 3;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _next() {
    if (_page == _count - 1) {
      widget.settings.onboarded = true;
    } else {
      _pages.nextPage(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView(
                controller: _pages,
                onPageChanged: (i) => setState(() => _page = i),
                children: [
                  const _BlocksPage(),
                  _VaultPage(vault: widget.vault),
                  _SearchPage(settings: widget.settings),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Row(
                children: [
                  for (var i = 0; i < _count; i++)
                    Container(
                      key: ValueKey('dot$i'),
                      width: 8,
                      height: 8,
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i == _page
                            ? scheme.primary
                            : scheme.outlineVariant,
                      ),
                    ),
                  const Spacer(),
                  if (_page < _count - 1)
                    TextButton(
                      onPressed: () => widget.settings.onboarded = true,
                      child: const Text('Skip'),
                    ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _next,
                    child: Text(
                      _page == _count - 1 ? 'Start browsing' : 'Next',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({
    required this.icon,
    required this.title,
    required this.children,
  });
  final Widget icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
      children: [
        Center(child: icon),
        const SizedBox(height: 16),
        Text(
          title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 16),
        ...children,
      ],
    );
  }
}

class _Point extends StatelessWidget {
  const _Point(this.icon, this.title, this.text);
  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(text),
  );
}

class _BlocksPage extends StatelessWidget {
  const _BlocksPage();

  @override
  Widget build(BuildContext context) {
    return _Page(
      icon: Image.asset(
        'assets/icon/bacchus.png',
        width: 96,
        height: 96,
        filterQuality: FilterQuality.none,
      ),
      title: 'Welcome to Bacchus',
      children: const [
        _Point(
          Icons.shield_outlined,
          'Ads and trackers blocked',
          'Built-in blocking with the same lists as uBlock Origin, cookie banners rejected, '
              'tracking parameters removed from links.',
        ),
        _Point(
          Icons.fingerprint,
          'Harder to fingerprint',
          'Strict fingerprinting protection and isolated cookies on every site.',
        ),
        _Point(
          Icons.web_asset_off_outlined,
          'Popups held back',
          'A chip in the corner asks before any site opens a new window.',
        ),
        _Point(
          Icons.gpp_maybe_outlined,
          'Dangerous sites and files flagged',
          'Phishing and malware lists are checked on your phone. Nothing you visit is sent anywhere.',
        ),
        _Point(
          Icons.visibility_off_outlined,
          'No data collection',
          'No telemetry, no accounts, no crash reports. History stays encrypted on this device.',
        ),
      ],
    );
  }
}

class _VaultPage extends StatelessWidget {
  const _VaultPage({this.vault});
  final VaultService? vault;

  @override
  Widget build(BuildContext context) {
    final v = vault;
    return _Page(
      icon: const Icon(Icons.key, size: 72),
      title: 'Your passwords, encrypted',
      children: [
        const Text(
          'The vault keeps logins encrypted with a master password only you know. '
          'Bacchus fills them in on the right site and can unlock with your fingerprint. '
          'You can export an encrypted backup at any time.',
        ),
        const SizedBox(height: 24),
        if (v == null)
          const Text('The vault is not available on this device.')
        else
          ListenableBuilder(
            listenable: v,
            builder: (context, _) => v.exists
                ? const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.check_circle_outline),
                    title: Text('Vault created'),
                  )
                : Center(
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.lock_outline),
                      label: const Text('Set up the vault'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => VaultScreen(vault: v),
                        ),
                      ),
                    ),
                  ),
          ),
        const SizedBox(height: 12),
        Text(
          'Not now? Open it later from the menu under Passwords.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _SearchPage extends StatelessWidget {
  const _SearchPage({required this.settings});
  final AppSettings settings;

  static const _about = {
    SearchEngine.startpage:
        'Google results without tracking. Searches are sent as a form, '
        'so they never appear in a URL.',
    SearchEngine.duckduckgo: 'Private search with its own results and Bing.',
    SearchEngine.brave: 'Its own independent index.',
    SearchEngine.mojeek: 'A small independent index, no tracking.',
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => _Page(
        icon: const Icon(Icons.search, size: 72),
        title: 'Pick a search engine',
        children: [
          for (final e in SearchEngine.values)
            ListTile(
              key: ValueKey('engine_${e.name}'),
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                e == settings.searchEngine
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
              ),
              title: Text(e.label),
              subtitle: Text(_about[e] ?? ''),
              selected: e == settings.searchEngine,
              onTap: () => settings.searchEngine = e,
            ),
          const SizedBox(height: 8),
          Text(
            'Searches are saved in your encrypted history so you can find them again. '
            'Turn that off in Settings.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
