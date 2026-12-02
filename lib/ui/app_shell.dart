import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:oneofus_common/channel_factory.dart';
import 'package:oneofus_common/oou_signer.dart';
import 'package:oneofus_common/statement.dart';
import 'package:oneofus_common/statement_source.dart';
import 'package:oneofus_common/trust_statement.dart';
import 'package:oneofus_common/ui/qr_help.dart';

import '../core/config.dart';
import '../core/keys.dart';
import '../core/labeler.dart';
import '../core/share_service.dart';
import '../core/sign_in_service.dart';
import '../demotest/tester.dart';
import '../features/about_screen.dart';
import '../features/advanced_screen.dart';
import '../features/blocks_screen.dart';
import '../features/card_screen.dart';
import '../features/congratulations_screen.dart';
import '../features/delegates_screen.dart';
import '../features/dev_screen.dart';
import '../features/history_screen.dart';
import '../features/import_export_screen.dart';
import '../features/intro_screen.dart';
import '../features/notifications_screen.dart';
import '../features/people_screen.dart';
import '../features/replace/replace_flow.dart';
import '../features/welcome_screen.dart';
import '../ui/interpreter.dart';
import 'package:oneofus_common/keys.dart' show FedKey;
import 'app_typography.dart';
import 'dialogs/clear_statement_dialog.dart';
import 'dialogs/edit_statement_dialog.dart';
import 'dialogs/lgtm_dialog.dart';
import 'error_dialog.dart';
import 'identity_card_surface.dart';
import 'qr_scanner.dart';

class AppShell extends StatefulWidget {
  final bool isTesting;
  final FirebaseFirestore? firestore;
  const AppShell({super.key, this.isTesting = false, this.firestore});

  static AppShellState get instance => AppShellState.instance;

  @override
  State<AppShell> createState() => AppShellState();
}

// Padding to ensure the top content clears the status bar/notch nicely.
const double _topSafeAreaPadding = 20;

class AppShellState extends State<AppShell> with TickerProviderStateMixin {
  static AppShellState? _instance;
  static AppShellState get instance => _instance!;

  /// For callers outside the widget tree that must cope with there being no
  /// shell yet -- see oneofusWriteErrorFunc in main.dart.
  static AppShellState? get maybeInstance => _instance;

  final PageController _pageController = PageController();
  final GlobalKey<IdentityCardSurfaceState> _cardKey = GlobalKey();
  final Keys _keys = Keys();
  final _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSubscription;
  Uri? _lastProcessedLink;

  int _currentPageIndex = 0;
  bool _isLoading = true;
  bool _showCongrats = false;
  bool _hasKey = false;
  List<String> _notifications = [];
  // Initialize Dev Mode based on environment; secret tap (AboutScreen) allows override.
  late bool _isDevMode = Config.fireChoice != FireChoice.prod;
  bool _showLgtm = false;
  List<String> _orphanedDelegateDomains = [];
  final ValueNotifier<bool> isLoadingData = ValueNotifier(false);
  late AnimationController _refreshRotationController;
  int _devClickCount = 0;
  late final FirebaseFirestore _firestore;

  // Cloud libraries are shared between Nerdster and this app, but their requirements are 
  // different.
  // Nerdster: must be responsive, must be prepared for rapid fire writes such as dismiss, dismiss,
  // dismiss.
  // This app is not expecting anything rapid fire. 
  // The Nerdster does load data from lots of folks, and it's fine to keep writing to our own 
  // stream without refreshing in between.
  // This app's data is also just more important, critical.
  // For these reasons, we've been leaning to slow and careful in this app.
  // While we don't fully require that any write only succeed if all data we have (including our
  // vouches' data) be current, we do refresh all data after every write.
  // While the libraries support it, we don't want to use optimistic concurrency.
  // The backend enforces consistency on our own stream, and that's the final thing we rely on.
  // DEFER: The code isn't clean regarding this policy and should be cleaned up.
  // Options:
  // - UI level blocking spinner whenever we're loading data.
  // - UI level each "PUBLISH" button or similar is not enabled until the refresh is complete.
  // This is not clean as we're conceding that the user based his action before seeing refreshed
  // data.
  // Challenges:
  // - keymeid:// for sign in might trigger a write, and we can't and probably don't want to block
  // signing in. The video recordings are the only likely place where this might happen in
  // rapid-fire.
  // 
  // 
  // REP INVARIANT:
  // 1) When the app is responsive, [_source]'s cache holds the statements we
  //    believe are in the cloud. Everything we sign chains onto them.
  // 2) Nothing publishes while we're rebuilding that belief: [_loadAllData]
  //    clears the cache before refilling it, so writers await [_whenDataReady].
  //    Publishing during another publish IS allowed -- the channel serializes
  //    pushes per issuer and each injects its own statement, so the next chains
  //    onto it.
  //
  // On a failed write the channel clears its caches, so (1) is false until we
  // re-read: ChannelFactory.onWriteError is registered in main.dart and reloads.
  //
  // (Unrelated to the delegate-key rep invariant checked in [_loadAllData].)
  StatementChannel<TrustStatement> get _source => channelFactory.getChannel<TrustStatement>(kNativeUrl, 'statements');

  /// The refresh in flight, or null when none is running.
  Future<void>? _dataReady;

  String? _loadedIdentityToken;

  // Data State
  final ValueNotifier<List<TrustStatement>> myStatements = ValueNotifier([]);
  final ValueNotifier<Map<String, List<TrustStatement>>> peersStatements = ValueNotifier({});

  // Legacy getters (can refactor later or keep for internal use)
  List<TrustStatement> get _myStatements => myStatements.value;
  Map<String, List<TrustStatement>> get _peersStatements => peersStatements.value;

  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  @override
  void initState() {
    super.initState();
    _instance = this;
    TrustStatement.init();

    _firestore = channelFactory.firestoreFor(kNativeUrl) ?? FirebaseFirestore.instance;

    if (_isDevMode) {
      Tester.init(_source);
    }

    _pageController.addListener(() {
      if (_pageController.hasClients && _pageController.page != null) {
        final int page = _pageController.page!.round();
        if (page != _currentPageIndex) {
          setState(() {
            _currentPageIndex = page;
          });
        }
      }
    });

    _pulseController = AnimationController(vsync: this, duration: const Duration(seconds: 2));
    _refreshRotationController = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

    if (!widget.isTesting) {
      _pulseController.repeat(reverse: true);
    }
    _pulseAnimation = CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut);

    _keys.addListener(_initIdentityAndLoadData);
    _initIdentityAndLoadData();

    if (!widget.isTesting) {
      _initDeepLinks();
    }
  }

  @override
  void dispose() {
    _keys.removeListener(_initIdentityAndLoadData);
    _linkSubscription?.cancel();
    _pulseController.dispose();
    _refreshRotationController.dispose();
    isLoadingData.dispose();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _initIdentityAndLoadData() async {
    try {
      final found = await _keys.load();
      final newToken = found ? _keys.identityToken : null;

      if (!mounted) return;

      if (found && newToken != _loadedIdentityToken) {
        _loadedIdentityToken = newToken;
        setState(() => _hasKey = found);
        // Keep _isLoading = true; loadAllData() owns that transition.
        await loadAllData();
      } else {
        setState(() {
          _hasKey = found;
          // Only clear the loading screen if no data fetch is already in progress.
          if (!isLoadingData.value) _isLoading = false;
        });
      }
    } catch (e, stackTrace) {
      if (mounted) {
        isLoadingData.value = false;
        setState(() => _isLoading = false);
        ErrorDialog.show(context, "Identity Error", e, stackTrace);
      }
    }
  }

  bool _isRefreshing = false;

  /// True from the moment a publish starts until its follow-up refresh is done.
  /// push() waits for the network (optimisticWrites: false), and [_loadAllData] only
  /// starts the refresh icon spinning once it runs, so without this the app sits idle
  /// through a whole write round-trip after the user tapped PUBLISH.
  bool _isPublishing = false;

  /// Refresh everything, publishing the attempt as [_dataReady] while it runs.
  ///
  /// A wrapper, not a flag inside the body: the future has to exist before the
  /// body's first `await`, or the gap this closes is still open. Concurrent
  /// callers join the running refresh rather than starting a second one.
  Future<void> loadAllData() {
    final Future<void>? running = _dataReady;
    if (running != null) return running;
    final Future<void> run = _loadAllData().whenComplete(() {
      if (identical(_dataReady, _dataReadyToken)) _dataReady = null;
    });
    _dataReadyToken = run;
    _dataReady = run;
    return run;
  }

  /// So a finishing refresh only clears itself.
  Future<void>? _dataReadyToken;

  /// Wait for any refresh in flight, per rep invariant (2). Does NOT start one:
  /// if none is running the cache is already good.
  Future<void> _whenDataReady() async {
    final Future<void>? running = _dataReady;
    if (running != null) await running;
  }

  Future<void> _loadAllData() async {
    final String? myToken = _keys.identityToken;
    if (myToken == null) return;

    assert(mounted);

    // Only show the full-screen loader if we have absolutely no data yet.
    // If we're already displaying things, just set _isRefreshing.
    final bool showFullLoader = _myStatements.isEmpty && !_isRefreshing;
    if (showFullLoader) {
      isLoadingData.value = true;
      setState(() => _isLoading = true);
    } else {
      setState(() => _isRefreshing = true);
    }
    _refreshRotationController.repeat();

    await channelFactory.clearCache();

    try {
      // Fetch statements authored by the current user
      final Map<String, List<TrustStatement>> myStatementsMap = await _source.fetch({
        myToken: null,
      });
      // The source returns unmodifiable lists, so we must copy them before modification.
      final List<TrustStatement> newMyStatements = List.from(myStatementsMap[myToken] ?? []);

      newMyStatements.removeWhere((s) => s.verb == TrustVerb.clear);

      // Rep invariant: every local delegate key must have an active delegate statement.
      final List<String> orphaned = [];
      for (final entry in _keys.delegates.entries) {
        final domain = entry.key;
        final token = getToken(await (await entry.value.publicKey).json);
        final hasStatement = newMyStatements.any(
          (s) => s.verb == TrustVerb.delegate && s.domain == domain && s.subjectToken == token,
        );
        if (!hasStatement) orphaned.add(domain);
      }

      // Identify direct contacts (identities trusted by the user)
      final Set<String> directContacts = newMyStatements
          .where((s) => s.verb == TrustVerb.trust)
          .map((s) => s.subjectToken)
          .toSet();

      directContacts.remove(myToken);

      // Group contacts by their declared endpoint so federated keys are fetched
      // from the correct domain (e.g. karennet.net rather than one-of-us.net).
      final Map<String, Set<String>> tokensByEndpoint = {};
      for (final token in directContacts) {
        final stmt = newMyStatements
            .where((s) => s.verb == TrustVerb.trust && s.subjectToken == token)
            .firstOrNull;
        final endpointUrl = (stmt?.endpoint?['url'] as String?) ?? kNativeUrl;
        tokensByEndpoint.putIfAbsent(endpointUrl, () => {}).add(token);
      }

      final fetchResults = await Future.wait(tokensByEndpoint.entries.map((entry) {
        final keysToFetch = {for (final token in entry.value) token: null};
        return channelFactory.getChannel<TrustStatement>(entry.key, 'statements').fetch(keysToFetch);
      }));
      final Map<String, List<TrustStatement>> newPeersStatements = {};
      for (final fetched in fetchResults) {
        newPeersStatements.addAll(fetched.map((key, value) {
          final mutableList = List<TrustStatement>.from(value);
          mutableList.removeWhere((s) => s.verb == TrustVerb.clear);
          return MapEntry(key, mutableList);
        }));
      }

      if (mounted) {
        // Calculate notifications
        final List<String> activeNotifications = [];

        // 1. No vouches
        final myVouches = newMyStatements.where((s) => s.verb == TrustVerb.trust).toList();
        if (myVouches.isEmpty) {
          activeNotifications.add('''You're the only one in your network.
You should vouch for a capable human.
(This is why your card calls you "Me".)''');
        }

        // 2. Unrequited vouches
        bool hasUnrequited = false;
        for (final vouch in myVouches) {
          final peerStmts = newPeersStatements[vouch.subjectToken] ?? [];
          final vouchedBack = peerStmts.any(
            (s) => s.subjectToken == myToken && s.verb == TrustVerb.trust,
          );
          if (!vouchedBack) {
            hasUnrequited = true;
            break;
          }
        }
        if (hasUnrequited) {
          activeNotifications.add(
            '''Some folks you've vouched for haven't vouched for you.
You can see who those are by looking for the confirmation check mark to the right of their names on the PEOPLE screen.''',
          );
        }

        setState(() {
          // Update internal and public state
          myStatements.value = newMyStatements;
          peersStatements.value = newPeersStatements;
          _notifications = activeNotifications;
          _orphanedDelegateDomains = orphaned;

          assert(() {
            Statement.validateOrderTypes(_myStatements);
            for (final list in _peersStatements.values) {
              Statement.validateOrderTypes(list);
            }
            return true;
          }());
          _isLoading = false;
          _isRefreshing = false;
        });
        isLoadingData.value = false;
        _refreshRotationController.stop();
        _refreshRotationController.reset();
      }
    } catch (e) {
      if (mounted) {
        isLoadingData.value = false;
        _refreshRotationController.stop();
        _refreshRotationController.reset();
        setState(() {
          _isLoading = false;
          _isRefreshing = false;
        });
      }
    }
  }

  Future<void> editStatement(TrustStatement s, {TrustVerb? lockedVerb}) async {
    await _showEditStatementDialog(
      context: context,
      statement: s,
      existingStatement: s,
      publicKeyJson: s.subject,
      lockedVerb: lockedVerb,
    );
    loadAllData();
  }

  Future<void> clearStatement(TrustStatement s) async {
    await _showClearStatementDialog(context: context, statement: s, publicKeyJson: s.subject);
    loadAllData();
  }

  Future<void> scan(TrustVerb targetVerb, {bool allowSignIn = true}) async {
    await _onScanPressed(targetVerb: targetVerb, allowSignIn: allowSignIn);
    loadAllData();
  }

  void _initDeepLinks() {
    // Attach stream listener synchronously to avoid missing early events.
    _linkSubscription = _appLinks.uriLinkStream.listen((uri) {
      debugPrint('DEEPLINK: received from uriLinkStream: $uri');
      if (mounted) {
        _handleIncomingLink(uri);
      }
    });

    // Cold start: get the link that launched the app.
    // On iOS, AppLinksSceneDelegate (in AppDelegate.swift) forwards the URL
    // from scene(_:willConnectTo:options:) to the app_links plugin singleton,
    // so getInitialLink() returns the correct value here.
    _appLinks.getInitialLink().then((initialLink) {
      debugPrint('DEEPLINK: getInitialLink: $initialLink');
      if (initialLink != null && mounted) {
        _handleIncomingLink(initialLink);
      }
    }).catchError((e) {
      debugPrint('DEEPLINK: getInitialLink error: $e');
    });
  }

  Future<void> _executeSignIn(String data) async {
    debugPrint('_executeSignIn: data=$data');
    try {
      // 1. Ensure we are on the Card Screen (Page 0) so the user sees the animation
      if (mounted && _pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
      // 2. Wait a brief moment for the UI to settle/render/focus
      await Future.delayed(const Duration(milliseconds: 500));

      // A sign-in arrives as a deep link, so it can land mid-refresh
      // DEFER: Revisit after addressing comments near the rep-invariant doc.
      await _whenDataReady();
      if (!mounted) return;

      final success = await SignInService.signIn(
        data,
        context,
        firestore: _firestore,
        myStatements: _myStatements,
        channel: _source,
        onSending: () => _cardKey.currentState?.throwQr(),
        onBeforePublish: _showLgtm
            ? (statement) async {
                final Map<String, List<TrustStatement>> combined = {_keys.identityToken!: _myStatements};
                combined.addAll(_peersStatements);
                final labeler = Labeler(combined, _keys.identityToken!);
                final interpreter = OneOfUsInterpreter(labeler);
                final spec = _keys.identityToken!;
                final uri = Uri.parse(Config.exportUrl).replace(queryParameters: {'spec': spec});
                final result = await showModalBottomSheet<bool>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  barrierColor: Colors.black45,
                  builder: (context) => LgtmDialog(statement: statement, interpreter: interpreter, uri: uri),
                );
                return result == true;
              }
            : null,
        onAfterPublish: _showLgtm
            ? (statement) async {
                if (!mounted) return;
                final Map<String, List<TrustStatement>> combined = {_keys.identityToken!: _myStatements};
                combined.addAll(_peersStatements);
                final labeler = Labeler(combined, _keys.identityToken!);
                final interpreter = OneOfUsInterpreter(labeler);
                final spec = _keys.identityToken!;
                final uri = Uri.parse(Config.exportUrl).replace(queryParameters: {'spec': spec});
                await showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  barrierColor: Colors.black45,
                  builder: (context) => LgtmPublishedDialog(statement: statement, interpreter: interpreter, uri: uri),
                );
              }
            : null,
      );
      if (success && mounted) {
        loadAllData();
      }
    } catch (e, st) {
      debugPrint('_executeSignIn error: $e\n$st');
      if (mounted) ErrorDialog.show(context, 'Sign-in failed', e, st);
    }
  }

  void _handleIncomingLink(Uri uri) async {
    // Deduplicate identical links fired in rapid succession (e.g. from both init and stream)
    if (_lastProcessedLink == uri) return;
    _lastProcessedLink = uri;
    
    // Clear dedupe state after a short delay so the link could be processed again eventually if needed
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _lastProcessedLink == uri) {
        _lastProcessedLink = null;
      }
    });

    // Wait for the app to finish its initial loading sequence (keys + cloud data)
    // to ensure we have the identity token and latest trust statements.
    while (_isLoading && mounted) {
      await Future.delayed(const Duration(milliseconds: 200));
    }

    if (!mounted) return;

    // Sign-in links are allowed even without an identity key (that's the whole point).
    // New paths: 'signin' (no hyphen). Legacy: 'sign-in'.
    // FILMING ONLY: keymeid://deletekey?domain=<d>. Compiled out unless
    // Config.filmTools; see Config.filmTools for why it exists.
    final isDeleteKey = Config.filmTools && uri.scheme == 'keymeid' && uri.host == 'deletekey';
    if (isDeleteKey) {
      await _handleDeleteKey(uri);
      return;
    }

    // FILMING ONLY: keymeid://importkey — load a keyring pushed to the app's own
    // external files dir. Keeps private keys out of the URL.
    final isImportKey = Config.filmTools && uri.scheme == 'keymeid' && uri.host == 'importkey';
    if (isImportKey) {
      await _handleImportKey();
      return;
    }

    // FILMING ONLY: keymeid://exportkey — write the keyring to the same file
    // importkey reads, for adb pull. The other half of importkey.
    final isExportKey = Config.filmTools && uri.scheme == 'keymeid' && uri.host == 'exportkey';
    if (isExportKey) {
      await _handleExportKey();
      return;
    }

    final isSignIn = (uri.scheme == 'keymeid' && (uri.host == 'signin' || (uri.host != 'vouch' && uri.host != 'block' && uri.host != 'clear' && uri.host != 'deletekey' && uri.host != 'importkey' && uri.host != 'exportkey'))) ||
        uri.path.contains('sign-in') || uri.path.contains('/signin');
    if (!_hasKey && !isSignIn) return;

    debugPrint('DEEPLINK: processing $uri (hasKey=$_hasKey, isSignIn=$isSignIn)');

    if (uri.scheme == 'keymeid') {
      final host = uri.host;

      if (host == 'vouch' && uri.fragment.isNotEmpty) {
        // keymeid://vouch#<base64key> — existing, unchanged
        await _handleKeyFragment(uri.fragment, TrustVerb.trust, 'vouch');

      } else if (host == 'block' && uri.fragment.isNotEmpty) {
        // keymeid://block#<base64key> — NEW
        await _handleKeyFragment(uri.fragment, TrustVerb.block, 'block');

      } else if (host == 'clear' && uri.fragment.isNotEmpty) {
        // keymeid://clear#<base64key> — NEW
        await _handleKeyFragment(uri.fragment, TrustVerb.clear, 'clear');

      } else if (host == 'signin' && uri.fragment.isNotEmpty) {
        // keymeid://signin#<base64session> — NEW fragment-based sign-in
        try {
          final data = utf8.decode(base64Url.decode(uri.fragment));
          await _executeSignIn(data);
        } catch (e) {
          debugPrint('Error parsing keymeid signin# link: $e');
        }

      } else {
        // Legacy: keymeid://signin?parameters=<base64> or keymeid://?parameters=<base64>
        final dataBase64 = uri.queryParameters['parameters'];
        if (dataBase64 != null) {
          try {
            final data = utf8.decode(base64Url.decode(dataBase64));
            await _executeSignIn(data);
          } catch (e, st) {
            debugPrint('DEEPLINK: error parsing legacy keymeid parameters: $e\n$st');
          }
        }
      }

    } else {
      // https:// universal links
      final path = uri.path;

      if ((path.contains('sign-in') || path.contains('/signin')) && uri.fragment.isEmpty) {
        // Legacy: https://one-of-us.net/sign-in?parameters=<base64>
        final dataParam = uri.queryParameters['data'];
        final paramsParam = uri.queryParameters['parameters'];
        if (paramsParam != null) {
          try {
            final data = utf8.decode(base64Url.decode(paramsParam));
            await _executeSignIn(data);
          } catch (e, st) {
            debugPrint('DEEPLINK: error parsing https sign-in parameters: $e\n$st');
          }
        } else if (dataParam != null) {
          await _executeSignIn(dataParam);
        }

      } else if (path.contains('/signin') && uri.fragment.isNotEmpty) {
        // NEW: https://one-of-us.net/signin#<base64session>
        try {
          final data = utf8.decode(base64Url.decode(uri.fragment));
          await _executeSignIn(data);
        } catch (e) {
          debugPrint('Error parsing signin# link: $e');
        }

      } else if (path.contains('vouch') && uri.fragment.isNotEmpty) {
        // Existing: https://one-of-us.net/vouch#<base64key>
        await _handleKeyFragment(uri.fragment, TrustVerb.trust, 'vouch');

      } else if (path.contains('/block') && uri.fragment.isNotEmpty) {
        // NEW: https://one-of-us.net/block#<base64key>
        await _handleKeyFragment(uri.fragment, TrustVerb.block, 'block');

      } else if (path.contains('/clear') && uri.fragment.isNotEmpty) {
        // NEW: https://one-of-us.net/clear#<base64key>
        await _handleKeyFragment(uri.fragment, TrustVerb.clear, 'clear');
      }
    }
  }

  /// Decode a base64Url fragment to a FedKey and trigger the appropriate scan handler.
  /// FILMING ONLY. Replaces this device's keys with a set pushed onto it, so a
  /// shoot can start from a known identity instead of whatever the device
  /// happens to hold.
  ///
  /// NOT TESTED, NOT IN USE. Written for a demo-fixture generator that has since
  /// been dropped; the demo identity is now created on a real phone instead.
  /// Left here because the reset problem it solves may come back. Treat as
  /// unverified.
  ///
  ///   adb push keys.json /sdcard/Android/data/net.oneofus.app/files/filmkey.json
  ///   adb shell am start -a android.intent.action.VIEW -d "keymeid://importkey"
  ///
  /// The file is read from the app's own external files directory, which adb can
  /// write without any storage permission — and the private keys never appear in
  /// a URL, a log, or a shell history. Format is the same JSON the
  /// IMPORT / EXPORT screen accepts. Only reachable when [Config.filmTools] is
  /// compiled in.
  Future<void> _handleImportKey() async {
    try {
      final Directory? dir = await getExternalStorageDirectory();
      if (dir == null) {
        debugPrint('IMPORTKEY: no external storage dir');
        return;
      }
      final File f = File('${dir.path}/filmkey.json');
      if (!await f.exists()) {
        debugPrint('IMPORTKEY: not found: ${f.path}');
        return;
      }
      await Keys().importKeys(await f.readAsString());
      debugPrint('IMPORTKEY: imported keys from ${f.path}');
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('IMPORTKEY: $e');
    }
  }

  /// FILMING ONLY. Writes the keyring to the app's own external files directory
  /// so a take can be undone.
  ///
  ///   adb shell am start -a android.intent.action.VIEW -d "keymeid://exportkey"
  ///   adb pull /sdcard/Android/data/net.oneofus.app/files/filmkey.json
  ///
  /// The exact counterpart of [_handleImportKey], down to the filename: what
  /// this writes is what that reads, and it is the same JSON the IMPORT/EXPORT
  /// screen produces and accepts ([Keys.getAllKeyJsons]).
  ///
  /// WHY. The `close_account` take clears a delegation, and clearing a
  /// delegation whose private key this phone holds also deletes that key — a
  /// separate act, and a permanent one. The published statement can be put back
  /// (the statement streams are append-only, so rewinding the head undoes an
  /// appended `clear`), but until now the key could not, so re-running the take
  /// cost a reshoot of sign-in — which mints a DIFFERENT delegate, orphaning
  /// every rating the old one signed. Exported first and imported after, the
  /// same key comes back, with the same token, and those ratings are its own
  /// again.
  ///
  /// Private keys go to a file, never into a URL, a log, or shell history. The
  /// app's external files directory is adb-writable and adb-readable with no
  /// storage permission, which is what makes this scriptable at all. Only
  /// reachable when [Config.filmTools] is compiled in, so a shipped build has no
  /// way to do this.
  Future<void> _handleExportKey() async {
    try {
      final Directory? dir = await getExternalStorageDirectory();
      if (dir == null) {
        debugPrint('EXPORTKEY: no external storage dir');
        return;
      }
      final Map<String, dynamic> all = await Keys().getAllKeyJsons();
      final File f = File('${dir.path}/filmkey.json');
      await f.writeAsString(const JsonEncoder.withIndent('  ').convert(all));
      debugPrint('EXPORTKEY: wrote ${all.length} key(s) to ${f.path}');
    } catch (e) {
      debugPrint('EXPORTKEY: $e');
    }
  }

  /// FILMING ONLY. Deletes one service's delegate key from secure storage so the
  /// next sign-in prompts "Create Delegate Key?" again.
  ///
  ///   keymeid://deletekey?domain=nerdster.org   one service
  ///   keymeid://deletekey?domain=all            every delegate, identity kept
  ///
  /// Only reachable when [Config.filmTools] is compiled in. It never touches the
  /// identity key, and it publishes nothing — this is local state only, so
  /// anything already published stays published.
  Future<void> _handleDeleteKey(Uri uri) async {
    final String? domain = uri.queryParameters['domain'];
    if (domain == null || domain.isEmpty) {
      debugPrint('DELETEKEY: no ?domain= given');
      return;
    }
    try {
      if (domain == 'all') {
        for (final d in Keys().delegates.keys.toList()) {
          await Keys().removeDelegate(d);
          debugPrint('DELETEKEY: removed delegate for $d');
        }
      } else {
        await Keys().removeDelegate(domain);
        debugPrint('DELETEKEY: removed delegate for $domain');
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('DELETEKEY: $e');
    }
  }

  Future<void> _handleKeyFragment(String fragment, TrustVerb verb, String debugVerb) async {
    try {
      final jsonStr = utf8.decode(base64Url.decode(fragment));
      final dynamic json = jsonDecode(jsonStr);
      if (json is Map<String, dynamic>) {
        final fedKey = FedKey.fromPayload(json);
        if (fedKey != null && mounted) await _handlePublicKeyScan(fedKey, targetVerb: verb);
      }
    } catch (e) {
      debugPrint('Error parsing $debugVerb link: $e');
    }
  }

  Future<void> _onScanPressed({
    TrustVerb targetVerb = TrustVerb.trust,
    bool allowSignIn = true,
  }) async {
    String title;
    String instruction;

    switch (targetVerb) {
      case TrustVerb.delegate:
        title = 'Scan Key QR';
        instruction = 'Scan a delegate key to state that it represents you.';
        break;
      case TrustVerb.block:
        title = 'Scan key QR';
        instruction = 'Scan the key to block.';
        break;
      case TrustVerb.trust:
      default:
        title = allowSignIn ? 'Scan Key or Sign-in Parameters' : 'Scan Key';
        instruction = allowSignIn
            ? '''Scan a person's identity key to vouch for them, or 
scan a service's sign-in parameters to identify yourself and sign in.'''
            : 'Scan a person\'s identity key to vouch for them.';
        break;
    }

    final scanned = await QrScanner.scan(
      context,
      title: title,
      instruction: instruction,
      validator: (data) async {
        try {
          final json = jsonDecode(data);
          if (json is! Map<String, dynamic>) return false;
          if (allowSignIn && await SignInService.validateSignIn(data)) return true;
          return FedKey.fromPayload(json) != null;
        } catch (_) {
          return false;
        }
      },
    );

    if (scanned != null && mounted) {
      try {
        final Map<String, dynamic> json = jsonDecode(scanned);

        if (allowSignIn && await SignInService.validateSignIn(scanned)) {
          await _executeSignIn(scanned);
        } else {
          final fedKey = FedKey.fromPayload(json);
          if (fedKey != null) await _handlePublicKeyScan(fedKey, targetVerb: targetVerb);
        }
      } catch (e, st) {
        if (mounted) {
          ErrorDialog.show(context, 'Invalid Scan Data', e, st);
        }
      }
    }
  }

  Future<void> _handlePublicKeyScan(
    FedKey fedKey, {
    TrustVerb targetVerb = TrustVerb.trust,
  }) async {
    try {
      final String subjectToken = getToken(fedKey.pubKeyJson);

      if (!mounted) return;

      if (_keys.isIdentityToken(subjectToken)) {
        await showDialog(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text("That's you"),
            content: Text("Don't ${targetVerb.label} yourself."),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('OKAY')),
            ],
          ),
        );
        return;
      }

      // Check if I have already issued a statement for this subject
      final TrustStatement? existing = _myStatements
          .where((s) => s.subjectToken == subjectToken)
          .firstOrNull;

      // Clear requires an existing statement to clear. If none exists, inform the user.
      if (targetVerb == TrustVerb.clear) {
        if (existing == null) {
          if (mounted) {
            await showDialog(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Nothing to clear'),
                content: const Text('You have no existing trust or block statement for this identity.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK')),
                ],
              ),
            );
          }
          return;
        }
        await _showClearStatementDialog(
          context: context,
          statement: existing,
          publicKeyJson: fedKey.pubKeyJson,
        );
        return;
      }

      final TrustStatement template;
      if (existing != null && existing.verb == targetVerb) {
        template = existing;
      } else {
        final myPubKeyJson = await _keys.getIdentityPublicKeyJson();
        final json = TrustStatement.make(
          myPubKeyJson!,
          fedKey.pubKeyJson,
          targetVerb,
          endpoint: fedKey.endpoint,
        );
        template = TrustStatement(Jsonish(json));
      }

      await _showEditStatementDialog(
        context: context,
        statement: template,
        existingStatement: existing,
        publicKeyJson: fedKey.pubKeyJson,
        isNewScan: true,
        // If we are initiating a Block or Delegate scan, we lock the verb.
        // If Trust, EditStatementDialog logic permits switch to Block if no conflict.
        lockedVerb: targetVerb == TrustVerb.trust ? null : targetVerb,
      );
    } catch (e, st) {
      if (mounted) {
        ErrorDialog.show(context, 'Error Parsing Scanned Key', e, st);
      }
    }
  }

  Future<void> _showEditStatementDialog({
    required BuildContext context,
    required TrustStatement statement,
    required Map<String, dynamic> publicKeyJson,
    TrustStatement? existingStatement,
    bool isNewScan = false,
    TrustVerb? lockedVerb,
  }) async {
    final published = await showDialog<TrustStatement>(
      context: context,
      builder: (context) => EditStatementDialog(
        proposedStatement: statement,
        existingStatement: existingStatement,
        isNewScan: isNewScan,
        onSubmit: (s) => _pushTrustStatement(s, announce: false),
      ),
    );
    // Announced here rather than inside the push. The dialog stays on screen
    // for as long as its onSubmit is running and only closes once it returns,
    // so a snackbar fired from in there lands UNDERNEATH the dialog it is
    // reporting on, with that dialog's spinner still turning -- which reads as
    // the app claiming success while it is visibly still working.
    if (published != null && mounted) _showSuccessSnackBar(published);
  }

  Future<void> _showClearStatementDialog({
    required BuildContext context,
    required TrustStatement statement,
    required Map<String, dynamic> publicKeyJson,
  }) async {
    final myPubKeyJson = await _keys.getIdentityPublicKeyJson();
    if (!mounted) return;

    TrustStatement? published;
    await showDialog(
      context: context,
      builder: (context) => ClearStatementDialog(
        statement: statement,
        onSubmit: () async {
          final json = TrustStatement.make(
            myPubKeyJson!,
            publicKeyJson,
            TrustVerb.clear,
            domain: statement.domain,
          );

          final cleared = TrustStatement(Jsonish(json));
          await _pushTrustStatement(cleared, announce: false);
          published = cleared;
        },
      ),
    );
    if (published != null && mounted) _showSuccessSnackBar(published!);
  }

  /// `announce` is false where a dialog is on screen while this runs; that
  /// dialog's own code says so once it has closed.
  Future<void> _pushTrustStatement(TrustStatement statement, {bool announce = true}) async {
    bool confirmed = true;

    if (_showLgtm) {
      // Build interpreter for LGTM dialog
      final Map<String, List<TrustStatement>> combined = {_keys.identityToken!: _myStatements};
      combined.addAll(_peersStatements);
      final labeler = Labeler(combined, _keys.identityToken!);
      final interpreter = OneOfUsInterpreter(labeler);
      // Show LGTM confirmation
      final spec = _keys.identityToken!;
      final uri = Uri.parse(Config.exportUrl).replace(queryParameters: {'spec': spec});
      final result = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black45,
        builder: (context) => LgtmDialog(statement: statement, interpreter: interpreter, uri: uri),
      );
      confirmed = result == true;
    }

    if (!confirmed) {
      throw Exception('UserCancelled');
    }

    final publicKeyJson = statement[statement.verb.label];
    final token = getToken(publicKeyJson);
    final isMyDelegate = _keys.isDelegateToken(token);
    final isRevoking = (statement.verb == TrustVerb.delegate && statement.revokeAt != null);
    final isClearing = (statement.verb == TrustVerb.clear);

    if (isMyDelegate && (isRevoking || isClearing)) {
      final bool proceed = await _confirmDeleteDelegate(isRevoking);
      if (!proceed) return;
    }

    try {
      if (mounted) setState(() => _isPublishing = true);
      _refreshRotationController.repeat();

      final published = await _executePush(statement, isMyDelegate, isRevoking, isClearing, token);

      if (mounted && _showLgtm) {
        final Map<String, List<TrustStatement>> combined = {_keys.identityToken!: _myStatements};
        combined.addAll(_peersStatements);
        final labeler = Labeler(combined, _keys.identityToken!);
        final interpreter = OneOfUsInterpreter(labeler);
        final spec = _keys.identityToken!;
        final uri = Uri.parse(Config.exportUrl).replace(queryParameters: {'spec': spec});
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          barrierColor: Colors.black45,
          builder: (context) => LgtmPublishedDialog(statement: published, interpreter: interpreter, uri: uri),
        );
      }

      if (mounted) {
        // Reload first, announce second. The write is already committed by the
        // time _executePush returns -- this app's ChannelFactory is built with
        // optimisticWrites: false, so push() does not return until the write has
        // landed -- so this ordering is about what the screen says, not about
        // what is true.
        await loadAllData();
        if (announce && mounted) _showSuccessSnackBar(statement);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error pushing statement: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isPublishing = false);
      } else {
        _isPublishing = false;
      }
      // A refresh in flight owns the rotation and stops it itself -- ours to stop only
      // when the write threw before [loadAllData] ran, or when onWriteError's reload
      // has not started one.
      if (!_isRefreshing && !isLoadingData.value) {
        _refreshRotationController.stop();
        _refreshRotationController.reset();
      }
    }
  }

  Future<bool> _confirmDeleteDelegate(bool isRevoking) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Remove Local Key?'),
            content: Text(
              'You are ${isRevoking ? "revoking" : "clearing"} a delegate authorization '
              'for which you have the private key stored on this device.\n\n'
              'If you proceed, this key will be PERMANENTLY deleted from your local keyring after the network statement is published.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('CANCEL'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  isRevoking ? 'REVOKE & DELETE' : 'CLEAR & DELETE',
                  style: AppTypography.label.copyWith(color: Colors.red),
                ),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<TrustStatement> _executePush(
    TrustStatement statement,
    bool isMyDelegate,
    bool isRevoking,
    bool isClearing,
    String token,
  ) async {
    await _whenDataReady();   // rep invariant (2)

    final identity = _keys.identity!; // Checked in caller
    final signer = await OouSigner.make(identity);

    final mutableJson = Map<String, dynamic>.from(statement.json);
    final published = await _source.push(mutableJson, signer);

    if (isMyDelegate && (isRevoking || isClearing)) {
      await _keys.removeDelegateByToken(token);
    }
    return published;
  }

  void _showSuccessSnackBar(TrustStatement statement) {
    // Determine label and color
    final (String label, Color color) = switch (statement.verb) {
      TrustVerb.trust => ('Trusted', const Color(0xFF00897B)),
      TrustVerb.block => ('Blocked', Colors.red),
      TrustVerb.clear => ('Cleared', Colors.orange),
      TrustVerb.replace => ('Updated ID History', Colors.green),
      TrustVerb.delegate =>
        statement.revokeAt == null
            ? ('Delegated', const Color(0xFF0288D1))
            : ('Revoked', Colors.blueGrey),
    };

    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$label: Success'), backgroundColor: color));
  }

  Widget _buildRepInvariantViolationScreen() {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 64, color: Colors.red),
              const SizedBox(height: 16),
              const Text(
                'Unregistered Delegate Key',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              const Text(
                'The following local delegate keys have no active delegate statement in ONE-OF-US.NET. '
                'Claim each key to register it, or delete it to start fresh.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              for (final domain in _orphanedDelegateDomains) ...[
                Text(domain, style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    OutlinedButton(
                      onPressed: () => _claimDelegate(domain),
                      child: const Text('CLAIM'),
                    ),
                    const SizedBox(width: 16),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                      onPressed: () => _deleteOrphanedDelegate(domain),
                      child: const Text('DELETE'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              TextButton.icon(
                icon: const Icon(Icons.refresh),
                label: const Text('Refresh'),
                onPressed: loadAllData,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _claimDelegate(String domain) async {
    try {
      final keyPair = _keys.delegates[domain]!;
      final identityPubKeyJson = await (await _keys.identity!.publicKey).json;
      final delegatePubKeyJson = await (await keyPair.publicKey).json;
      final statementJson = TrustStatement.make(
        identityPubKeyJson,
        delegatePubKeyJson,
        TrustVerb.delegate,
        domain: domain,
      );
      await _pushTrustStatement(TrustStatement(Jsonish(statementJson)));
    } catch (e) {
      if (mounted && e.toString() != 'Exception: UserCancelled') {
        ErrorDialog.show(context, 'Claim Failed', e);
      }
    }
  }

  Future<void> _deleteOrphanedDelegate(String domain) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Delegate Key?'),
        content: Text('This will permanently delete the local delegate key for $domain. You can create a new one next time you sign in.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('CANCEL')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('DELETE'),
          ),
        ],
      ),
    ) ?? false;
    if (!confirmed) return;
    await _keys.removeDelegate(domain);
    await loadAllData();
  }

  void _handleDevClick() {
    _devClickCount++;
    if (_devClickCount >= 3 && !_isDevMode) {
      if (Tester.writer == null) {
        Tester.init(_source);
      }
      setState(() {
        _isDevMode = true;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Developer Mode Enabled')));
    }
  }

  List<Widget> get _pages {
    return [
      CardScreen(cardKey: _cardKey),
      const PeopleScreen(),
      const DelegatesScreen(),
      const ImportExportScreen(),
      AdvancedScreen(
        onShowBlocks: () => _showBlocksModal(context),
        onShowEquivalents: () => _showEquivalentsModal(context),
        onReplaceKey: () => _showReplaceKeyDialog(context),
        showLgtm: _showLgtm,
        onLgtmChanged: (v) => setState(() => _showLgtm = v),
      ),
      IntroScreen(
        onShowWelcome: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => CongratulationsScreen(onContinue: () => Navigator.pop(context)),
            ),
          );
        },
      ),
      if (_notifications.isNotEmpty) NotificationsScreen(notifications: _notifications),
      AboutScreen(onDevClick: _handleDevClick),
      if (_isDevMode) DevScreen(onRefresh: loadAllData),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final myToken = _keys.identityToken;
    if (!_hasKey || myToken == null) {
      return WelcomeScreen(
        firestore: _firestore,
        onIdentityCreated: () => setState(() => _showCongrats = true),
      );
    }

    if (_showCongrats) {
      return CongratulationsScreen(onContinue: () => setState(() => _showCongrats = false));
    }

    if (_orphanedDelegateDomains.isNotEmpty) {
      return _buildRepInvariantViolationScreen();
    }

    final pages = _pages;

    return Scaffold(
      backgroundColor: const Color(0xFFF2F0EF),
      body: OrientationBuilder(
        builder: (context, orientation) {
          final bool isLandscape = orientation == Orientation.landscape;

          return Stack(
            children: [
              PageView(
                controller: _pageController,
                physics: const BouncingScrollPhysics(),
                onPageChanged: (index) => setState(() => _currentPageIndex = index),
                children: pages,
              ),

              if (!isLandscape || _currentPageIndex != 0) ...[
                // Global Header Row
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, _topSafeAreaPadding, 24, 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          _currentPageIndex == 0
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Image.asset(
                                      'assets/oneofus_1024.png',
                                      height: 32,
                                      errorBuilder: (context, _, __) => const Icon(
                                        Icons.shield_rounded,
                                        size: 32,
                                        color: Color(0xFF00897B),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      'ONE-OF-US.NET',
                                      style: AppTypography.header.copyWith(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        fontFamily: 'serif',
                                      ),
                                    ),
                                  ],
                                )
                              : const SizedBox.shrink(),

                          Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              if (_currentPageIndex != 0) ...[
                                GestureDetector(
                                  onTap: () => _pageController.animateToPage(
                                    0,
                                    duration: const Duration(milliseconds: 500),
                                    curve: Curves.easeInOut,
                                  ),
                                  child: const SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: Icon(
                                      Icons.badge_outlined,
                                      color: Color(0xFF37474F),
                                      size: 24,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              GestureDetector(
                                onTap: (_isRefreshing || _isPublishing || isLoadingData.value)
                                    ? null
                                    : loadAllData,
                                child: SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: RotationTransition(
                                    turns: _refreshRotationController,
                                    child: const Icon(
                                      Icons.refresh_rounded,
                                      color: Color(0xFF00897B),
                                      size: 24,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              GestureDetector(
                                onTap: () {
                                  if (_notifications.isNotEmpty) {
                                    final index = pages.indexWhere((p) => p is NotificationsScreen);
                                    if (index != -1) {
                                      _pageController.animateToPage(
                                        index,
                                        duration: const Duration(milliseconds: 500),
                                        curve: Curves.easeInOut,
                                      );
                                    }
                                  }
                                },
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: Center(
                                    child: _notifications.isNotEmpty
                                        ? AnimatedBuilder(
                                            animation: _pulseAnimation,
                                            builder: (context, child) {
                                              return Container(
                                                width: 10,
                                                height: 10,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: Colors.redAccent.withValues(
                                                    alpha: 0.3 + (0.7 * _pulseAnimation.value),
                                                  ),
                                                ),
                                              );
                                            },
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],

              if (!isLandscape && _currentPageIndex == 0) ...[
                Positioned(
                  bottom: 30,
                  left: 30,
                  right: 30,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        onPressed: () => _showShareMenu(context),
                        icon: const Icon(Icons.share, size: 32, color: Color(0xFF37474F)),
                      ),
                      IconButton(
                        onPressed: () => _showManagementHub(context),
                        icon: const Icon(Icons.menu_rounded, size: 36, color: Color(0xFF37474F)),
                      ),
                    ],
                  ),
                ),

                Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 50),
                    child: SizedBox(
                      height: 72,
                      width: 72,
                      child: FloatingActionButton(
                        onPressed: _onScanPressed,
                        backgroundColor: const Color(0xFF37474F),
                        foregroundColor: Colors.white,
                        shape: const CircleBorder(),
                        elevation: 6,
                        child: const Icon(Icons.qr_code_scanner_rounded, size: 32),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  void _showShareMenu(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.share_rounded),
                title: const Text('Share Invitation Link'),
                subtitle: const Text('A message with a link to vouch for you'),
                onTap: () {
                  Navigator.pop(context);
                  ShareService.shareIdentityPackage();
                },
              ),
              ListTile(
                leading: const Icon(Icons.campaign_rounded),
                title: const Text('Promote your identity'),
                subtitle: const Text('A link for your email signature, posts, ...'),
                onTap: () {
                  Navigator.pop(context);
                  ShareService.promoteIdentity();
                },
              ),
              ListTile(
                leading: const Icon(Icons.qr_code_rounded),
                title: const Text('Help someone get the app'),
                subtitle: const Text('QR code for ${ShareService.homeUrl}'),
                onTap: () {
                  Navigator.pop(context);
                  ShareService.showQrDialog(
                      context, ShareService.homeUrl, 'Scan with your camera to get the app');
                },
              ),
              ListTile(
                leading: const Icon(Icons.help_outline),
                title: const Text('Why can\'t a camera scan my card?'),
                onTap: () {
                  Navigator.pop(context);
                  QrHelpButton.show(context,
                      what: 'The QR code on your card',
                      holds: 'your identity key and where your statements are hosted',
                      extra: 'If the person scanning doesn\'t have an identity app yet, choose "Help '
                          'someone get the app" from the share menu. Their camera can open that '
                          'QR code.');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showBlocksModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 1.0,
        minChildSize: 0.9,
        maxChildSize: 1.0,
        expand: false,
        builder: (context, scrollController) => Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            Expanded(child: BlocksScreen(scrollController: scrollController)),
          ],
        ),
      ),
    );
  }

  void _showEquivalentsModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
      ),
      builder: (modalContext) => StatefulBuilder(
        builder: (context, setModalState) {
          return DraggableScrollableSheet(
            initialChildSize: 1.0,
            minChildSize: 0.9,
            maxChildSize: 1.0,
            expand: false,
            builder: (context, scrollController) => Column(
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade200,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Expanded(
                  child: HistoryScreen(
                    scrollController: scrollController,
                    onClaimKey: () {
                      Navigator.pop(context); // Close modal
                      _showReplaceKeyDialog(context, claimMode: true);
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showReplaceKeyDialog(BuildContext context, {bool claimMode = false}) {
    final identityToken = _keys.identityToken;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ReplaceFlow(
          firestore: _firestore,
          initialOldIdentityToken: claimMode ? null : identityToken,
          claimMode: claimMode,
        ),
      ),
    ).then((_) => loadAllData()); // Refresh after flow completes
  }

  void _showManagementHub(BuildContext context) {
    void jumpTo(bool Function(Widget) predicate) {
      final index = _pages.indexWhere(predicate);
      if (index != -1) {
        _pageController.jumpToPage(index);
      }
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Material(
        color: Colors.white,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(40)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade200,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 32),
            _HubTile(
              icon: Icons.credit_card_outlined,
              title: 'CARD',
              onTap: () => jumpTo((w) => w is CardScreen),
            ),
            _HubTile(
              icon: Icons.people_outline,
              title: 'PEOPLE',
              onTap: () => jumpTo((w) => w is PeopleScreen),
            ),
            _HubTile(
              icon: Icons.shield_moon_outlined,
              title: 'SERVICES',
              onTap: () => jumpTo((w) => w is DelegatesScreen),
            ),
            _HubTile(
              icon: Icons.vpn_key_outlined,
              title: 'IMPORT / EXPORT',
              onTap: () => jumpTo((w) => w is ImportExportScreen),
            ),
            _HubTile(
              icon: Icons.settings_accessibility_rounded,
              title: 'ADVANCED',
              onTap: () => jumpTo((w) => w is AdvancedScreen),
            ),
            _HubTile(
              icon: Icons.menu_book_rounded,
              title: 'INTRO',
              onTap: () => jumpTo((w) => w is IntroScreen),
            ),
            if (_notifications.isNotEmpty)
              _HubTile(
                icon: Icons.notifications_none,
                title: 'NOTIFICATIONS',
                onTap: () => jumpTo((w) => w is NotificationsScreen),
              ),
            _HubTile(
              icon: Icons.help_outline_rounded,
              title: 'ABOUT',
              onTap: () => jumpTo((w) => w is AboutScreen),
            ),
            if (_isDevMode)
              _HubTile(
                icon: Icons.bug_report_outlined,
                title: 'DEV',
                onTap: () => jumpTo((w) => w is DevScreen),
              ),
          ],
          ),
        ),
      ),
    );
  }
}

class _HubTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  const _HubTile({required this.icon, required this.title, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, color: const Color(0xFF00897B), size: 28),
      title: Text(title, style: AppTypography.header),
      onTap: () {
        Navigator.pop(context);
        onTap();
      },
    );
  }
}
