/// Harkstar for Flutter: events, identity and push notifications, over the native Android and iOS
/// libraries.
///
/// The native libraries start themselves as the app's process starts — before any Dart runs — from
/// the settings in `AndroidManifest.xml` and `Info.plist`, so the tap that launched the app is
/// counted. Dart calls them:
///
/// ```dart
/// Harkstar.deeplinks.listen((link) => router.go(link.toString()));
/// Harkstar.identify('user_42', traits: {'plan': 'pro'});
/// Harkstar.track('purchase', {'amount': 12, 'currency': 'BDT'});
/// ```
library;

import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'src/foreground.dart';
import 'src/values.dart';

/// Harkstar's calls. Each returns at once; the native library queues, batches and sends.
abstract final class Harkstar {
  /// This package's version — what its events report in `context.library`.
  static const String version = '0.1.0';

  static const MethodChannel _channel = MethodChannel('harkstar_flutter');
  static const EventChannel _deeplinks = EventChannel('harkstar_flutter/deeplinks');

  /// Records an event: a purchase, a sign-up, anything. Names starting with `$` are the library's.
  static void track(String event, [Map<String, Object?> properties = const {}]) =>
      _call('track', {'event': event, 'properties': channelValues(properties)});

  /// Records a screen the person saw.
  static void screen(String name, [Map<String, Object?> properties = const {}]) =>
      _call('screen', {'name': name, 'properties': channelValues(properties)});

  /// Says who signed in, and sets traits on them. `userHash` is the app server's HMAC of the user
  /// id, for a project that verifies identities.
  static void identify(String userId, {Map<String, Object?> traits = const {}, String? userHash}) =>
      _call('identify', {'userId': userId, 'traits': channelValues(traits), 'userHash': userHash});

  /// Signs the person out of this device: what follows is anonymous, and their campaigns no longer
  /// reach it.
  static void reset() => _call('reset');

  /// Sends what is queued now.
  static void flush() => _call('flush');

  /// Stops recording and sending, and drops what is queued — for a person who said no.
  static void optOut() => _call('optOut');

  /// Records and sends again.
  static void optIn() => _call('optIn');

  /// Whether Harkstar's notifications show while the app is open. On by default; off — in a chat
  /// screen, say — they arrive and are counted, but nothing shows.
  static void setShowForegroundNotifications(bool show) =>
      _call('setShowForegroundNotifications', {'show': show});

  /// The deeplinks of Harkstar's notifications the person taps — the app's router opens them; the
  /// library does not. A link from the tap that launched the app is held until the first listener,
  /// so listen early, in `main` or the first screen.
  static Stream<Uri> get deeplinks {
    _wire();
    return _links;
  }

  static final Stream<Uri> _links = _deeplinks
      .receiveBroadcastStream()
      .map((link) => Uri.tryParse(link as String))
      .where((link) => link != null)
      .cast<Uri>()
      .asBroadcastStream();

  static void _call(String method, [Map<String, Object?>? arguments]) {
    _wire();
    _channel.invokeMethod<void>(method, arguments).catchError((Object error) {
      debugPrint('[Harkstar] $method failed: $error');
    });
  }

  // — Firebase, on Android —
  //
  // FlutterFire's messaging service receives Firebase's messages — Android delivers to one — so the
  // library's own is removed (AndroidManifest). What it would have done is done here: a token that
  // changes is handed over, and a Harkstar notification that arrives while the app is open is shown
  // as it would have been. On iOS the library links Firebase and does both itself. Wired on the first
  // call, once Firebase is set up; tried again on later calls until it is.

  static bool _wired = false;

  static void _wire() {
    if (_wired || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (Firebase.apps.isEmpty) return;
    _wired = true;
    // In installation-id mode Firebase issues no token, and the stream errs: the library registers
    // by installation id natively.
    // Deprecated in FlutterFire 17 for installation-id mode, and still how a token app hears of a new
    // token — on 16 the only way.
    // ignore: deprecated_member_use
    FirebaseMessaging.instance.onTokenRefresh.listen(
      (token) {
        if (token.isNotEmpty) _channel.invokeMethod<void>('setPushToken', {'token': token});
      },
      onError: (Object _) {},
    );
    FirebaseMessaging.onMessage.listen(showForegroundMessage);
  }

  /// Android: shows a message FlutterFire delivered while the app was open, if it is Harkstar's, as
  /// the library's own messaging service would have. What the package does with `onMessage`; public
  /// for the repository's sample, whose checks cannot make Firebase send a message. Not for apps.
  @visibleForTesting
  static Future<void> showForegroundMessage(RemoteMessage message) async {
    final notification = message.notification;
    final shown = notificationToShow(
      messageId: message.messageId,
      data: message.data,
      title: notification?.title,
      body: notification?.body,
      imageUrl: notification?.android?.imageUrl,
      channelId: notification?.android?.channelId,
      color: notification?.android?.color,
      hasNotification: notification != null,
    );
    if (shown != null) await _channel.invokeMethod<void>('showNotification', shown);
  }
}
