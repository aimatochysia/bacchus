import 'package:bacchus/src/popup_policy.dart';
import 'package:bacchus/src/url_input.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('resolveInput', () {
    test('keeps full URLs', () {
      expect(resolveInput('https://example.com/a'), 'https://example.com/a');
      expect(resolveInput('about:blank'), 'about:blank');
    });
    test('adds https to bare hosts', () {
      expect(resolveInput('example.com'), 'https://example.com');
      expect(resolveInput('mozilla.org/en-US/'), 'https://mozilla.org/en-US/');
      expect(resolveInput('192.168.1.1:8080'), 'https://192.168.1.1:8080');
    });
    test('searches everything else on Startpage', () {
      expect(
        resolveInput('christmas cake'),
        'https://www.startpage.com/sp/search?query=christmas+cake',
      );
      expect(
        resolveInput('flutter'),
        startsWith('https://www.startpage.com/sp/search'),
      );
      expect(resolveInput('   '), startpageHome);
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
