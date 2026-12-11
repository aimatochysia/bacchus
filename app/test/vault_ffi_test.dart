import 'dart:io';

import 'package:bacchus/src/app_lock.dart';
import 'package:bacchus/src/app_settings.dart';
import 'package:bacchus/src/core/native.dart';
import 'package:bacchus/src/core/vault.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lib = File('../core/target/release/libbacchus_core.so');
  final skip = lib.existsSync() || Platform.environment['CI'] == 'true'
      ? false
      : 'host libbacchus_core.so not built';

  test('vault through FFI', () async {
    final core = NativeCore.load(path: lib.absolute.path);
    final dir = Directory.systemTemp.createTempSync('bacchus-vault');
    addTearDown(() {
      core.call('vault.lock');
      dir.deleteSync(recursive: true);
    });
    final v = VaultService(core, '${dir.path}/v.bchv')..refresh();
    expect(v.exists, isFalse);
    await expectLater(v.create('short'), throwsA(isA<CoreError>()));
    await v.create('correct horse battery');
    expect((v.exists, v.unlocked), (true, true));

    final id = v.add(
      origin: 'https://www.example.com/login',
      username: 'me',
      password: 'pw1',
    );
    expect(
      v.list().single.password,
      isNull,
      reason: 'list never returns passwords',
    );
    expect(v.get(id).password, 'pw1');
    expect(v.find('https://www.example.com').single.username, 'me');
    expect(v.find('https://other.example'), isEmpty);
    // The engine asks by domain: a www. login is found for "example.com".
    expect(v.findDomain('example.com').single.username, 'me');
    expect(v.findDomain('notexample.com'), isEmpty);

    final kek = v.kek();
    v.lock();
    expect(v.unlocked, isFalse);
    expect(v.find('https://www.example.com'), isEmpty);
    await expectLater(v.unlock('wrong password'), throwsA(isA<CoreError>()));
    await v.unlockWithKek(kek);
    expect(v.count, 1);

    final export = await v.exportEncrypted('export password');
    v.remove(id);
    expect(v.count, 0);
    expect(await v.importEncrypted(export, 'export password'), 1);
    expect(v.exportCsv(), contains('pw1'));
    expect(v.importCsv('url,username,password\nhttps://b.example,x,y\n'), 1);

    await v.changePassword('correct horse battery', 'new password here');
    v.lock();
    await v.unlock('new password here');
    expect(v.count, 2);

    expect(v.generate(length: 30).length, 30);
    final t = Map<String, dynamic>.from(core.call('vault.selftest') as Map);
    expect(
      t['encrypted'] &&
          t['round_trip'] &&
          t['wrong_password_rejected'] &&
          t['tamper_rejected'],
      isTrue,
    );

    v.wipe();
    expect(v.exists, isFalse);
  }, skip: skip);

  test('vault locks after the app sat in the background', () async {
    final core = NativeCore.load(path: lib.absolute.path);
    final dir = Directory.systemTemp.createTempSync('bacchus-vault');
    addTearDown(() {
      core.call('vault.lock');
      dir.deleteSync(recursive: true);
    });
    final v = VaultService(core, '${dir.path}/v.bchv')..refresh();
    await v.create('correct horse battery');
    v.onBackground();
    v.onResume();
    expect(v.unlocked, isTrue, reason: 'a quick switch keeps it open');
    v.backgroundLock = Duration.zero;
    v.onBackground();
    v.onResume();
    expect(v.unlocked, isFalse);
  }, skip: skip);

  test('app lock PIN', () async {
    final core = NativeCore.load(path: lib.absolute.path);
    final s = AppSettings();
    final lock = AppLock(s, core);
    expect(lock.needsSetup, isTrue);
    await lock.setPin('1234');
    expect((lock.enabled, lock.locked), (true, false));
    lock.locked = true;
    expect(await lock.tryPin('0000'), isFalse);
    expect(lock.locked, isTrue);
    expect(await lock.tryPin('1234'), isTrue);
    expect(lock.locked, isFalse);
    for (var i = 0; i < 5; i++) {
      await lock.tryPin('9999');
    }
    expect(lock.waitLeft, isNotNull);
    expect(await lock.tryPin('1234'), isFalse, reason: 'blocked while waiting');
    // Killing the app (a new AppLock on the same settings) keeps the wait.
    final again = AppLock(s, core);
    expect(again.waitLeft, isNotNull, reason: 'wait survives a restart');
    expect(await again.tryPin('1234'), isFalse);
  }, skip: skip);

  test('keyboard through FFI', () {
    final core = NativeCore.load(path: lib.absolute.path);
    final l = Map<String, dynamic>.from(
      core.call('keyboard.reset', {'mode': 'text'}) as Map,
    );
    final rows = (l['rows'] as List).cast<List>();
    expect(rows.first.first['label'], 'Q', reason: 'starts capitalized');
    Map<String, dynamic> press(int r, int c) => Map<String, dynamic>.from(
      (core.call('keyboard.press', {'row': r, 'col': c}) as Map)['result']
          as Map,
    );
    expect(press(0, 0), {'action': 'insert', 'text': 'Q'});
    // Shift is the first key of the third row; the next letter is uppercase.
    expect(rows[2].first['kind'], 'shift');
    expect(press(2, 0)['action'], 'redraw');
    expect(press(0, 1), {'action': 'insert', 'text': 'W'});
    expect(press(0, 1), {'action': 'insert', 'text': 'w'});
    expect(press(2, rows[2].length - 1)['action'], 'delete');
    expect(
      () => core.call('keyboard.press', {'row': 99, 'col': 0}),
      throwsA(isA<CoreError>()),
    );
  }, skip: skip);
}
