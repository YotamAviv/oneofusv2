import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:oneofus/core/config.dart';
import 'package:oneofus_common/channel_factory.dart' show FireChoice, channelFactory;
import 'package:oneofus_common/crypto/crypto25519.dart';
import 'package:oneofus_common/oou_signer.dart';
import 'package:oneofus_common/trust_statement.dart';

/// Run by bin/test_old_and_new_apps.sh, in turns in this checkout and in a checkout of the last
/// phone app from before home statements, so it must compile against both.
///
/// Two keys: one the old app starts, so with no home statement, and one the new app starts.
/// Each turn, the app reads both streams and adds to them. A third key's stream starts with only a
/// home statement, as when the write after it failed. Only the new app can add to that one.

const String _step = String.fromEnvironment('step');
const String _stateFile = String.fromEnvironment('state');
const String _oneofus = 'https://export.one-of-us.net';

/// Who wrote what, oldest first. The old app's key is 'old', the new app's 'new'.
const List<String> _turns = ['old', 'new', 'old', 'new'];

/// Written as the new app would, but without the statement that should follow it.
Future<void> _writeLoneHome(Json me, OouSigner signer) async {
  final Jsonish home = await Jsonish.makeSign({
    'statement': 'net.one-of-us.home',
    'time': DateTime.now().toUtc().toIso8601String(),
    'I': me,
    'home': {'url': _oneofus},
  }, signer);
  final response = await http.post(Uri.parse(channelFactory.resolveUrl('https://write.one-of-us.net')),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'statement': home.json, 'streamName': 'statements'}));
  expect(response.statusCode, 200, reason: response.body);
}

Future<List<Json>> _raw(String token) async {
  final uri = Uri.parse(channelFactory.resolveUrl(_oneofus)).replace(queryParameters: {
    'spec': jsonEncode(token),
    'distinct': 'false',
    'home': 'true',
    'includeId': 'true',
    'checkPrevious': 'true',
  });
  final response = await http.get(uri);
  expect(response.statusCode, 200, reason: response.body);
  return (jsonDecode(response.body)[token] as List).cast<Json>().reversed.toList();
}

void main() {
  test('step $_step', () async {
    expect(_step, isNotEmpty, reason: 'Run by bin/test_old_and_new_apps.sh');
    expect(Config.fireChoice, FireChoice.emulator);
    final int turn = int.parse(_step);
    final String app = _turns[turn];
    TrustStatement.init();
    // Or the app takes this for the Android emulator, which reaches the host at 10.0.2.2.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    Config.initChannelFactory();

    final File file = File(_stateFile);
    final Json state = turn == 0
        ? {'keys': <String, dynamic>{}, 'subjects': <String, dynamic>{}}
        : jsonDecode(file.readAsStringSync());
    if (turn == 0 || turn == 1) {
      state['keys'][app] = await (await const CryptoFactoryEd25519().createKeyPair()).json;
      state['subjects'][app] = [];
    }
    if (turn == 1) {
      final keyPair = await const CryptoFactoryEd25519().createKeyPair();
      state['keys']['cut'] = await keyPair.json;
      state['subjects']['cut'] = [];
      await _writeLoneHome(await (await keyPair.publicKey).json, await OouSigner.make(keyPair));
    }

    for (final String whose in (state['keys'] as Json).keys) {
      if (whose == 'cut' && app == 'old') continue;
      final keyPair = await const CryptoFactoryEd25519().parseKeyPair(state['keys'][whose]);
      final Json me = await (await keyPair.publicKey).json;
      final String token = getToken(me);
      final List<Json> subjects = (state['subjects'][whose] as List).cast<Json>();

      final channel = channelFactory.getChannel<TrustStatement>(_oneofus, 'statements');
      final List<TrustStatement> read = (await channel.fetch({token: null}))[token]!;
      expect(read.map((s) => s.subjectToken).toSet(), subjects.map(getToken).toSet(),
          reason: 'The $app app reads what the $whose key said');

      final Json subject = await (await (await const CryptoFactoryEd25519().createKeyPair()).publicKey).json;
      final json = TrustStatement.make(me, subject, TrustVerb.trust);
      await channel.push(json, await OouSigner.make(keyPair));
      state['subjects'][whose] = [...subjects, subject];

      final List<Json> stored = await _raw(token);
      final int homes = stored.where((s) => s['statement'] == 'net.one-of-us.home').length;
      expect(homes, whose == 'old' ? 0 : 1, reason: "the $whose key");
      if (homes == 1) expect(stored.first['home'], {'url': _oneofus});
      expect(stored.length, homes + subjects.length + 1);
    }
    file.writeAsStringSync(jsonEncode(state));
  });
}
