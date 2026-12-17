import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:oneofus/core/config.dart';
import 'package:oneofus/core/keys.dart';
import 'package:oneofus/main.dart' as app;
import 'package:oneofus_common/channel_factory.dart' show FireChoice, channelFactory;
import 'package:oneofus_common/crypto/crypto25519.dart';
import 'package:oneofus_common/jsonish.dart';
import 'package:oneofus_common/trust_statement.dart' show TrustVerb;
import 'test_utils.dart';

const _oneofus = 'https://export.one-of-us.net';
const _karennet = 'https://export.karennet.net';

// From the Simpsons demo. Her home is karennet.net.
const _marge = {
  "crv": "Ed25519",
  "kty": "OKP",
  "x": "a5N9jzYyJArx5-e_4G6faauTve0RcuUNXq7k7bG7klg"
};

/// Everything [server] has by [token], oldest first. Asked directly, as the app's own channels hide
/// home statements.
Future<List<Json>> _read(String server, String token) async {
  final uri = Uri.parse(channelFactory.resolveUrl(server)).replace(
      queryParameters: {'spec': jsonEncode(token), 'distinct': 'false', 'home': 'true'});
  final response = await http.get(uri);
  expect(response.statusCode, 200, reason: response.body);
  return (jsonDecode(response.body)[token] as List).cast<Json>().reversed.toList();
}

/// The current key's stream, having checked that it starts by saying that ONE-OF-US.NET is its home.
Future<List<Json>> _myStream() async {
  final Json key = (await Keys().getIdentityPublicKeyJson())!;
  final List<Json> stream = await _read(_oneofus, getToken(key));
  expect(stream.first['statement'], 'net.one-of-us.home');
  expect(stream.first['home'], {'url': _oneofus});
  expect(stream.first.containsKey('previous'), isFalse);
  expect(stream.where((s) => s.containsKey('home')).length, 1);
  for (final (i, s) in stream.indexed) {
    expect(s['I'], key);
    if (i > 0) expect(s['previous'], getToken(stream[i - 1]));
  }
  return stream;
}

/// What [stream] says: the latest about each subject, oldest first, without its home or who said it when.
List<Json> _says(List<Json> stream) {
  final Map<String, Json> latest = {};
  for (final s in stream.where((s) => !s.containsKey('home'))) {
    final verb = TrustVerb.values.firstWhere((v) => s.containsKey(v.label)).label;
    final String subject = getToken(s[verb]);
    latest.remove(subject); // so that it goes last
    latest[subject] = s;
  }
  return [
    for (final s in latest.values)
      Map.of(s)..removeWhere((k, _) => const {'I', 'time', 'previous', 'signature'}.contains(k))
  ];
}

void _expectReplaces(Json statement, Json oldKey, String oldHome) {
  expect(statement['replace'], oldKey);
  expect(statement['with']['endpoint'], {'url': oldHome});
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (int i = 0; i < 60 && !tester.any(finder); i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  expect(finder, findsOneWidget);
  await tester.pump(const Duration(milliseconds: 500)); // animations
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _waitFor(tester, finder);
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 500));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _startAppWithNoKeys(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await Keys().clearAll();
  Config.initChannelFactory();
  await tester.pumpWidget(app.App(key: UniqueKey(), isTesting: true));
}

/// Pastes [json] into the scanner, as if scanned.
Future<void> _scan(WidgetTester tester, Json json) async {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' ? {'text': jsonEncode(json)} : null);
  await _tap(tester, find.byIcon(Icons.paste_rounded));
}

/// Keeps every statement, which is the default.
Future<void> _finishReplacing(WidgetTester tester, String success) async {
  await _tap(tester, find.text('START RECOVERY'));
  await _waitFor(tester, find.text(success));
  await _tap(tester, find.text('DONE'));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Not fake: this is about what reaches the server. Not prod: this writes.
    expect(Config.fireChoice, FireChoice.emulator);
    await Config.initFirebase();
  });

  testWidgets('A new key, and the key that replaces it, each start with their own home statement', (
    WidgetTester tester,
  ) async {
    await _startAppWithNoKeys(tester);
    await _tap(tester, find.text('CREATE NEW IDENTITY KEY'));
    await _tap(tester, find.text('Okay'));
    await tester.pumpAndSettle();
    final Json oldKey = (await Keys().getIdentityPublicKeyJson())!;
    expect(await _read(_oneofus, getToken(oldKey)), isEmpty,
        reason: 'Nothing is written until the first statement');

    final Json bart = await (await (await const CryptoFactoryEd25519().createKeyPair()).publicKey).json;
    await _tap(tester, find.byIcon(Icons.qr_code_scanner_rounded));
    await _scan(tester, bart);
    final name = find.widgetWithText(TextField, 'Name you know them by');
    await _waitFor(tester, name);
    await tester.enterText(name, 'Bart');
    await _tap(tester, find.text('PUBLISH'));
    await _waitFor(tester, find.byType(SnackBar)); // It covers the menu button
    for (int i = 0; i < 30 && tester.any(find.byType(SnackBar)); i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    final List<Json> before = await _myStream();
    expect(before.length, 2);
    expect(before[1]['trust'], bart);

    await navigateToScreen(tester, 'ADVANCED');
    await _tap(tester, find.text('ROTATE IDENTITY KEY'));
    await _tap(tester, find.text('I UNDERSTAND, PROCEED'));
    await _finishReplacing(tester, 'Identity Recovered!');
    final List<Json> after = await _myStream();
    expect(after.length, 3);
    expect(_says(after.sublist(0, 2)), _says(before));
    _expectReplaces(after[2], oldKey, _oneofus);

    expect(await _read(_oneofus, getToken(oldKey)), before);
  });

  // The new key claims to replace Marge's, but nobody vouches for it, so no other test notices.
  testWidgets('Marge moves from karennet.net to ONE-OF-US.NET', (WidgetTester tester) async {
    final List<Json> before = await _read(_karennet, getToken(_marge));
    expect(before.first['home'], {'url': _karennet}, reason: 'See _marge: are there newer demo keys?');

    await _startAppWithNoKeys(tester);
    await _tap(tester, find.text('CLAIM (REPLACE) IDENTITY KEY'));
    await _tap(tester, find.text('I UNDERSTAND, PROCEED'));
    await _tap(tester, find.text('SCAN OLD IDENTITY QR'));
    await _scan(tester, {'key': _marge, 'url': _karennet});
    await _tap(tester, find.text('FOUND IT, PROCEED'));
    await _finishReplacing(tester, 'Key Claimed!');

    final List<Json> after = await _myStream();
    expect(_says(after.sublist(0, after.length - 1)), _says(before));
    _expectReplaces(after.last, _marge, _karennet);

    expect(await _read(_karennet, getToken(_marge)), before);
  });
}
