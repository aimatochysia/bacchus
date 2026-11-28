import 'dart:convert';

import 'package:bacchus/src/popup_policy.dart';
import 'package:bacchus/src/search.dart';
import 'package:bacchus/src/url_input.dart';
import 'package:flutter_test/flutter_test.dart';

String _url(AddressInput i) => (i as GoTo).url;
String _query(AddressInput i) => (i as Search).query;

void main() {
  group('classifyInput', () {
    test('keeps full URLs', () {
      expect(
        _url(classifyInput('https://example.com/a')),
        'https://example.com/a',
      );
      expect(_url(classifyInput('about:blank')), 'about:blank');
    });
    test('adds https to bare hosts', () {
      expect(_url(classifyInput('example.com')), 'https://example.com');
      expect(
        _url(classifyInput('mozilla.org/en-US/')),
        'https://mozilla.org/en-US/',
      );
      expect(
        _url(classifyInput('192.168.1.1:8080')),
        'https://192.168.1.1:8080',
      );
      expect(_url(classifyInput('localhost:3000')), 'https://localhost:3000');
    });
    test('everything else is a search', () {
      expect(_query(classifyInput('  christmas cake ')), 'christmas cake');
      expect(_query(classifyInput('flutter')), 'flutter');
      expect(
        _query(classifyInput('what is example.com')),
        'what is example.com',
      );
    });
  });

  test('displayUrl hides internal pages and shows search terms', () {
    expect(displayUrl('data:text/html;base64,xx'), '');
    expect(
      displayUrl('https://www.startpage.com/sp/search', query: 'cake'),
      'cake',
    );
    expect(displayUrl('https://a.com/'), 'https://a.com/');
    expect(siteKey('https://www.a.com/x?y'), 'https://a.com');
  });

  group('search', () {
    test('Startpage POST keeps the query out of the URL', () {
      final url = searchUrl(SearchEngine.startpage, 'secret "terms" & <stuff>');
      expect(url, startsWith('data:text/html'));
      expect(url, isNot(contains('secret')));
      final html = utf8.decode(
        base64.decode(url.substring(url.indexOf(',') + 1)),
      );
      expect(html, contains('method="post"'));
      expect(html, contains('action="https://www.startpage.com/sp/search"'));
      expect(
        html,
        contains('value="secret &quot;terms&quot; &amp; &lt;stuff&gt;"'),
      );
      expect(html, contains('no-referrer'));
    });
    test('GET and other engines', () {
      expect(
        searchUrl(SearchEngine.startpage, 'a b', startpagePost: false),
        'https://www.startpage.com/sp/search?query=a+b',
      );
      expect(
        searchUrl(SearchEngine.duckduckgo, 'a b'),
        'https://duckduckgo.com/?q=a+b',
      );
      expect(
        searchUrl(SearchEngine.brave, 'x'),
        'https://search.brave.com/search?q=x',
      );
      expect(
        searchUrl(SearchEngine.mojeek, 'x'),
        'https://www.mojeek.com/search?q=x',
      );
      expect(SearchEngine.byName('brave'), SearchEngine.brave);
      expect(SearchEngine.byName('nope'), SearchEngine.startpage);
    });
  });

  group('PopupPolicy', () {
    test('trust and block are remembered per site, once/deny are not', () {
      final p = PopupPolicy();
      expect(p.apply('https://www.a.com/x', PopupChoice.allowOnce), isTrue);
      expect(p.ruleFor('https://a.com'), SitePopupRule.ask);
      expect(p.apply('https://a.com', PopupChoice.deny), isFalse);
      expect(p.ruleFor('https://a.com'), SitePopupRule.ask);

      expect(p.apply('https://a.com/page', PopupChoice.trustSite), isTrue);
      expect(p.ruleFor('https://www.a.com/other'), SitePopupRule.allow);

      expect(p.apply('https://ads.example', PopupChoice.block), isFalse);
      expect(p.ruleFor('https://ads.example/x'), SitePopupRule.block);

      p.forget('https://a.com');
      expect(p.ruleFor('https://a.com'), SitePopupRule.ask);
    });
  });
}
