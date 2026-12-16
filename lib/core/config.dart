import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:oneofus_common/channel_factory.dart';
import '../firebase_options.dart';

class Config {
  // Pick the backend at build time: --dart-define=fire=emulator (or fake). bin/build_release.sh
  // and bin/build_ipa.sh grep this line for FireChoice.prod.
  static const String _fire = String.fromEnvironment('fire');
  static final FireChoice _fireChoice = _fire.isEmpty ? FireChoice.prod : FireChoice.values.byName(_fire);

  static FireChoice get fireChoice => _fireChoice;

  /// FILMING ONLY. Enables `keymeid://deletekey?domain=<d>`, which deletes one
  /// service's delegate key pair from secure storage.
  ///
  /// Why this exists: the intro video's sign-in shot has to show the app
  /// prompting "Create Delegate Key?", and that prompt only appears when the
  /// phone holds no delegate key for that service. A reshoot therefore needs a
  /// way back to "vouched, no delegate yet". Note this is local state only —
  /// the published delegate statement is separate and stays published, which is
  /// a legitimate state (you claimed a key pair represents you there; you just
  /// no longer hold it on this phone).
  ///
  /// Compile-time and off by default, so a shipped build has no such deep link
  /// at all. Build the filming rig with:
  ///
  ///   flutter build apk --debug --dart-define=filmTools=true
  ///
  /// See oneofus/doc/video_capture_manual.md section 5.
  static const bool filmTools = bool.fromEnvironment('filmTools');

  static String get _emulatorHost {
    if (kIsWeb) return 'localhost';
    // 10.0.2.2 is for Android Emulator, localhost for Desktop/iOS Simulator
    return (defaultTargetPlatform == TargetPlatform.android) ? '10.0.2.2' : 'localhost';
  }

  static Future<void> initFirebase() async {
    if (fireChoice != FireChoice.fake) {
      FirebaseOptions options = DefaultFirebaseOptions.currentPlatform;
      await Firebase.initializeApp(options: options);
      if (fireChoice == FireChoice.emulator) {
        FirebaseFirestore.instance.useFirestoreEmulator(_emulatorHost, 8081);
      }
    }
  }

  static void initChannelFactory() {
    // No optimistic writes: every statement here is a deliberate act by the user, who
    // must be told whether it landed. Nerdster and hablotengo want the opposite — they
    // take rapid repeated writes and cannot block the UI on each one.
    channelFactory = ChannelFactory(fireChoice, optimisticWrites: false, writesHome: true);
    channelFactory.register(
      'one-of-us.net',
      firestore: fireChoice == FireChoice.fake ? db : null,
    );
    if (fireChoice == FireChoice.emulator) {
      channelFactory.registerRedirect('https://export.one-of-us.net', 'http://$_emulatorHost:5002/one-of-us-net/us-central1/export');
      channelFactory.registerRedirect('https://write.one-of-us.net', 'http://$_emulatorHost:5002/one-of-us-net/us-central1/write2');
      channelFactory.registerRedirect('https://export.karennet.net', 'http://$_emulatorHost:5004/karennet/us-central1/export');
    }
  }

  static FirebaseFirestore? _db;
  static FirebaseFirestore get db {
    _db ??= (fireChoice == FireChoice.fake ? FakeFirebaseFirestore() : FirebaseFirestore.instance);
    return _db!;
  }

  /// Safety check for tests or destructive operations
  static void ensureNotProd() {
    debugPrint('fireChoice=$fireChoice');
    if (fireChoice == FireChoice.prod) {
      throw StateError("Operation not allowed in production environment!");
    }
  }

  // --- Service Registry (formerly V2Config) ---
  static final Map<String, String> _urls = {};

  static void registerUrl(String domain, String url) {
    _urls[domain] = url;
  }

  static String? getUrl(String domain) => _urls[domain];

  static Uri makeSimpleUri(String domain, dynamic spec, {String? revokeAt}) {
    final String? baseUrl = getUrl(domain);
    if (baseUrl == null) {
      return Uri.parse('about:blank');
    }

    final uri = Uri.parse(baseUrl);
    final params = <String, String>{'spec': jsonEncode(spec)};
    if (revokeAt != null) {
      params['revokeAt'] = revokeAt;
    }

    final newParams = Map<String, String>.from(uri.queryParameters)..addAll(params);
    return uri.replace(queryParameters: newParams);
  }

  /// Translates a canonical URL (e.g. from [FedKey.fetchUrl]) to the actual
  /// endpoint for the current environment.
  ///
  /// In emulator mode, prod URLs are silently redirected to local equivalents
  /// so call sites never need to know about [fireChoice].
  static String resolveUrl(String url) {
    if (fireChoice == FireChoice.emulator) {
      return _emulatorRedirects[url] ?? url;
    }
    return url;
  }

  static late final Map<String, String> _emulatorRedirects = {
    'https://export.one-of-us.net':
        'http://$_emulatorHost:5002/one-of-us-net/us-central1/export',
  };

  // --- Static Named Endpoints ---
  static String get exportUrl {
    switch (fireChoice) {
      case FireChoice.emulator:
        return 'http://$_emulatorHost:5002/one-of-us-net/us-central1/export';
      case FireChoice.prod:
      default:
        return 'https://export.one-of-us.net';
    }
  }

  /// This is the endpoint we tell the server to use when it needs to fetch data.
  /// If the server is also running in an emulator on the same host, it should use 127.0.0.1.
  static String get exportUrlForServer {
    switch (fireChoice) {
      case FireChoice.emulator:
        return 'http://127.0.0.1:5002/one-of-us-net/us-central1/export';
      case FireChoice.prod:
      default:
        return 'https://export.one-of-us.net';
    }
  }

  static String get writeFunctionsUrl {
    switch (fireChoice) {
      case FireChoice.emulator:
        return 'http://$_emulatorHost:5002/one-of-us-net/us-central1';
      case FireChoice.prod:
      default:
        return 'https://us-central1-one-of-us-net.cloudfunctions.net';
    }
  }

  static String get signInUrl {
    switch (fireChoice) {
      case FireChoice.emulator:
        return 'http://$_emulatorHost:5001/nerdster/us-central1/signin';
      case FireChoice.prod:
      default:
        return 'https://signin.nerdster.org/signin';
    }
  }
}
