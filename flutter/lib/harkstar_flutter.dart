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
  static const String version = '0.2.0';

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

  /// This install's anonymous id — for your server to address the install while nobody is signed in
  /// on it, a guest: mute its categories, send to it, export or erase what it did. Asked in order with
  /// every other call, so right after [reset] it is the new id. `null` only if the native library is
  /// not running. Nothing is sent: pass it to your own server.
  static Future<String?> anonymousId() async {
    _wire();
    try {
      return await _channel.invokeMethod<String>('anonymousId');
    } catch (error) {
      debugPrint('[Harkstar] anonymousId failed: $error');
      return null;
    }
  }

  /// Stops recording and sending, and drops what is queued — for a person who said no. Remembered
  /// across launches. The native library starts before any Dart runs, so to send nothing before the
  /// person has chosen, set `StartOptedOut` (Info.plist) and `com.harkstar.sdk.START_OPTED_OUT`
  /// (AndroidManifest) instead. One exception: a [reset] while opted out sends one message carrying
  /// only the push token, so the person signing out stops getting notifications on this device.
  static void optOut() => _call('optOut');

  /// Records and sends again, and reports the device so its notifications work. Remembered across
  /// launches, over `StartOptedOut`.
  static void optIn() => _call('optIn');

  /// Whether Harkstar's notifications show while the app is open. On by default; off — in a chat
  /// screen, say — they arrive, but nothing shows, and one not shown then is never shown.
  static void setShowForegroundNotifications(bool show) =>
      _call('setShowForegroundNotifications', {'show': show});

  /// The deeplinks of Harkstar's notifications the person taps — the app's router opens them; the
  /// library does not. A link that comes while nothing listens — the tap that launched the app comes
  /// before any Dart runs — is held natively, and handed to the next listener. Listen for the app's
  /// whole life, in the router or the app's root.
  static Stream<Uri> get deeplinks {
    _wire();
    return _links;
  }

  // Broadcast, and let go of natively when the last listener cancels — so links are held again then
  // rather than sent to nobody (review, 2026-11-28).
  static final Stream<Uri> _links = _deeplinks
      .receiveBroadcastStream()
      .map((link) => Uri.tryParse(link as String))
      .where((link) => link != null)
      .cast<Uri>();

  static void _call(String method, [Map<String, Object?>? arguments]) {
    _wire();
    _channel.invokeMethod<void>(method, arguments).catchError((Object error) {
      debugPrint('[Harkstar] $method failed: $error');
    });
  }

  // — The push token, on Android —
  //
  // FlutterFire's messaging service receives Firebase's messages — Android delivers to one — so the
  // library's own is removed (AndroidManifest), and with it the token refreshes it heard: they are
  // handed over from here. So is the token itself, which the library fetches natively at start — but
  // an app that sets Firebase up from Dart alone (DefaultFirebaseOptions, no google-services.json) has
  // no Firebase then (review, 2026-11-28). A notification arriving while the app is open is shown
  // natively (HarkstarMessageReceiver); on iOS the library links Firebase and does all of it itself.
  // Wired on the first call once Firebase is set up; tried again on later calls until it is.

  static bool _wired = false;

  static void _wire() {
    if (_wired || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (Firebase.apps.isEmpty) return;
    _wired = true;
    void hand(String? token) {
      if (token != null && token.isNotEmpty) _channel.invokeMethod<void>('setPushToken', {'token': token});
    }

    // An unchanged token is not reported again natively. In installation-id mode Firebase issues no
    // token and both err: the library registers by installation id natively. Deprecated in FlutterFire
    // 17 for that mode, and still how a token app gets its token — on 16 the only way.
    // ignore: deprecated_member_use
    FirebaseMessaging.instance.getToken().then(hand, onError: (Object _) {});
    // ignore: deprecated_member_use
    FirebaseMessaging.instance.onTokenRefresh.listen(hand, onError: (Object _) {});
  }

  /// Android: shows a message as the package does one that arrives while the app is open, if it is
  /// Harkstar's — what HarkstarMessageReceiver does natively. For the repository's sample, whose
  /// checks cannot make Firebase send a message. Not for apps.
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
