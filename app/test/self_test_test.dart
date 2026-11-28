import 'package:bacchus/src/self_test.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses the page report', () {
    final r = parsePageReport(
      '{"results":[{"group":"G","id":"gpc","name":"GPC","status":"pass","detail":"true"},'
      '{"id":"x","name":"X","status":"weird","detail":3}],"log":["a","b"]}',
    )!;
    expect(r.results.length, 2);
    expect(r.results[0].status, TestStatus.pass);
    expect(r.results[1].status, TestStatus.info);
    expect(r.results[1].group, 'Other');
    expect(r.results[1].detail, '3');
    expect(r.log, ['a', 'b']);
    expect(parsePageReport('not json'), isNull);
    expect(parsePageReport('[1,2]'), isNull);
  });

  test('tracking tag stripping check', () {
    expect(
      checkStripped('https://example.com/?keep=1').status,
      TestStatus.pass,
    );
    expect(
      checkStripped('https://example.com/?fbclid=a&keep=1').status,
      TestStatus.fail,
    );
    expect(
      checkStripped('https://example.com/').status,
      TestStatus.fail,
      reason: 'stripping everything is also wrong',
    );
  });

  test('https upgrade check', () {
    expect(checkHttpsUpgrade('https://example.com/').status, TestStatus.pass);
    expect(checkHttpsUpgrade('http://example.com/').status, TestStatus.fail);
  });

  test('dark mode check', () {
    Map<String, dynamic> st(Map<String, dynamic> page) => {
      'connected': true,
      'enabled': true,
      'diag': {'broadcasts': 1},
      'pages': [
        {'url': 'https://other.example/', 'on': false, 'styles': 0},
        page,
      ],
    };
    expect(
      checkDark(st({'url': darkProbeUrl, 'on': true, 'styles': 4, 'error': ''}))
          .status,
      TestStatus.pass,
    );
    final failed = checkDark(
      st({'url': darkProbeUrl, 'on': true, 'styles': 0, 'error': 'enable: x'}),
    );
    expect(failed.status, TestStatus.fail);
    expect(failed.detail, contains('enable: x'));
    expect(
      checkDark({'connected': true, 'pages': []}).detail,
      contains('never reported'),
    );
    expect(checkDark({'connected': false}).status, TestStatus.fail);
  });
}
