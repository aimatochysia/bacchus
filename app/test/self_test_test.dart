import 'package:bacchus/src/self_test.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses results reported through the page title', () {
    final r = parseSelfTestTitle(
      '$selfTestTitlePrefix[{"id":"gpc","name":"GPC","status":"pass","detail":"true"},'
      '{"id":"x","name":"X","status":"weird","detail":"?"}]',
    )!;
    expect(r.length, 2);
    expect(r[0].status, TestStatus.pass);
    expect(r[1].status, TestStatus.info);
    expect(parseSelfTestTitle('Some page'), isNull);
    expect(parseSelfTestTitle('${selfTestTitlePrefix}not json'), isNull);
  });

  test('tracking tag stripping check', () {
    expect(
      checkStripped('https://example.com/?keep=1').status,
      TestStatus.pass,
    );
    expect(checkStripped(stripProbeUrl).status, TestStatus.fail);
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
}
