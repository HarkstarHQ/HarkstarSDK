import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:harkstar_flutter/harkstar_flutter.dart';

/// The Flutter sample: sign in, buy, sign out, and see notifications arrive, open, and their
/// deeplinks reach the app's router — `Harkstar.deeplinks`, as a go_router app would use it. The
/// widgets with a semantics identifier are what the UI tests read: the same as the React Native
/// sample's testIDs, so one set of iOS UI tests (samples/react-native/e2e) drives both.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  runApp(const SampleApp());
}

class SampleApp extends StatefulWidget {
  const SampleApp({super.key});

  @override
  State<SampleApp> createState() => _SampleAppState();
}

class _SampleAppState extends State<SampleApp> {
  String? signedIn;
  String lastLink = 'no deeplink yet';
  bool showInForeground = true;
  int testNotifications = 0;

  @override
  void initState() {
    super.initState();
    // The router: every tapped notification's link, the one that launched the app included.
    Harkstar.deeplinks.listen((link) => setState(() => lastLink = 'routed $link'));
  }

  Future<void> askPermission() => FirebaseMessaging.instance.requestPermission();

  /// Android: a Harkstar message shown as the package shows one that arrives while the app is open —
  /// what scripts/check-flutter.sh taps, since it cannot make Firebase send one.
  void showTest() {
    final n = testNotifications += 1;
    // The checks' entry, not an app's: in an app the package's native receiver hears the message from
    // Firebase and shows it, with no Dart.
    // ignore: invalid_use_of_visible_for_testing_member
    Harkstar.showForegroundMessage(RemoteMessage(
      messageId: 'test-${DateTime.now().millisecondsSinceEpoch}-$n',
      data: {
        'harkstar': '1',
        'campaign_id': 'cmp_sample',
        'deeplink': 'harkstarflutter://promo?campaign_id=cmp_sample&tap=test$n',
      },
      notification: RemoteNotification(title: 'Harkstar test', body: 'Test $n'),
    ));
  }

  /// One accessibility element, named `id`: the identifier merged into the control's own node — a
  /// button stays a button, a switch a switch — which the UI tests look up by type and name.
  Widget labelled(String id, Widget child) => MergeSemantics(child: Semantics(identifier: id, child: child));

  @override
  Widget build(BuildContext context) {
    const section = TextStyle(fontSize: 13, color: Colors.black54);
    return MaterialApp(
      title: 'Harkstar Flutter',
      home: Scaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text('Harkstar ${Harkstar.version}', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              const Text('WHO', style: section),
              labelled('who', Text(signedIn != null ? 'Signed in as $signedIn' : 'Signed out')),
              labelled(
                'signIn',
                TextButton(
                  onPressed: () {
                    Harkstar.identify('alice', traits: {'plan': 'pro', 'email': 'alice@example.com'});
                    setState(() => signedIn = 'alice');
                  },
                  child: const Text('Sign in as alice'),
                ),
              ),
              labelled(
                'signOut',
                TextButton(
                  onPressed: () {
                    Harkstar.reset();
                    setState(() => signedIn = null);
                  },
                  child: const Text('Sign out'),
                ),
              ),
              const SizedBox(height: 16),
              const Text('EVENTS', style: section),
              labelled('buy', TextButton(
                onPressed: () => Harkstar.track('purchase', {'amount': 12, 'currency': 'BDT'}),
                child: const Text('Buy'),
              )),
              labelled('flush', TextButton(onPressed: Harkstar.flush, child: const Text('Send now'))),
              const SizedBox(height: 16),
              const Text('NOTIFICATIONS', style: section),
              labelled('askPermission', TextButton(onPressed: askPermission, child: const Text('Ask permission to notify'))),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Show while the app is open'),
                  labelled(
                    'showForeground',
                    Switch(
                      value: showInForeground,
                      onChanged: (value) {
                        setState(() => showInForeground = value);
                        Harkstar.setShowForegroundNotifications(value);
                      },
                    ),
                  ),
                ],
              ),
              if (defaultTargetPlatform == TargetPlatform.android)
                labelled('showTest', TextButton(onPressed: showTest, child: const Text('Show a test notification'))),
              labelled('lastLink', Text(lastLink)),
            ],
          ),
        ),
      ),
    );
  }
}
