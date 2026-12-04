import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:harkstar_flutter/harkstar_flutter.dart';
import 'package:harkstar_flutter/src/foreground.dart';
import 'package:harkstar_flutter/src/values.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('calls reach the native library as they were made', () {
    final calls = <MethodCall>[];
    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('harkstar_flutter'),
        (call) async {
          calls.add(call);
          return null;
        },
      );
    });

    test('track, identify and the rest', () async {
      Harkstar.track('purchase', {'amount': 12, 'ratio': 12.5, 'plan': null, 'ok': true});
      Harkstar.identify('user_42', traits: {'plan': 'pro'}, userHash: 'abc');
      Harkstar.screen('Home');
      Harkstar.reset();
      Harkstar.flush();
      Harkstar.optOut();
      Harkstar.optIn();
      Harkstar.setShowForegroundNotifications(false);
      await pumpEventQueue();
      expect(calls.map((c) => c.method), [
        'track', 'identify', 'screen', 'reset', 'flush', 'optOut', 'optIn', 'setShowForegroundNotifications',
      ]);
      expect(calls[0].arguments, {
        'event': 'purchase',
        'properties': {'amount': 12, 'ratio': 12.5, 'plan': null, 'ok': true},
      });
      expect(calls[1].arguments, {'userId': 'user_42', 'traits': {'plan': 'pro'}, 'userHash': 'abc'});
      expect(calls[7].arguments, {'show': false});
    });

    test("anonymousId is the native library's answer, and null when it fails", () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('harkstar_flutter'),
        (call) async => call.method == 'anonymousId' ? 'anon-123' : null,
      );
      expect(await Harkstar.anonymousId(), 'anon-123');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('harkstar_flutter'),
        (call) async => throw PlatformException(code: 'boom'),
      );
      expect(await Harkstar.anonymousId(), isNull);
    });

    test('a call that fails natively does not throw at the caller', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('harkstar_flutter'),
        (call) async => throw PlatformException(code: 'boom'),
      );
      Harkstar.track('anything');
      await pumpEventQueue();
    });
  });

  group('values cross the channel as their types', () {
    test('whole numbers stay whole, decimals decimal, null null', () {
      expect(channelValues({'a': 12, 'b': 12.5, 'c': null, 'd': true, 'e': 'x'}),
          {'a': 12, 'b': 12.5, 'c': null, 'd': true, 'e': 'x'});
    });

    test('a DateTime becomes ISO 8601 in UTC; nested maps and lists are walked', () {
      final at = DateTime.utc(2026, 11, 28, 10, 30);
      expect(channelValues({'at': at, 'nested': {'list': [1, at, Uri.parse('x:y')]}}), {
        'at': '2026-11-28T10:30:00.000Z',
        'nested': {'list': [1, '2026-11-28T10:30:00.000Z', 'x:y']},
      });
    });
  });

  group('a message FlutterFire delivered while the app was open', () {
    Map<String, Object?>? show({String? id = 'm1', Map<String, dynamic>? data, bool notification = true}) =>
        notificationToShow(
          messageId: id,
          data: data ?? {'harkstar': '1', 'deeplink': 'app://x', 'count': 3},
          title: 'Hi',
          body: 'There',
          imageUrl: 'https://img',
          hasNotification: notification,
        );

    test("Harkstar's is shown, with only its string data", () {
      expect(show(), {
        'messageId': 'm1',
        'title': 'Hi',
        'body': 'There',
        'data': {'harkstar': '1', 'deeplink': 'app://x'},
        'imageUrl': 'https://img',
        'channelId': null,
        'color': null,
      });
    });

    test("the app's own, a data-only one, or one without an id, is not", () {
      expect(show(data: {'deeplink': 'app://x'}), isNull);
      expect(show(notification: false), isNull);
      expect(show(id: null), isNull);
    });
  });

  // Not committed, but compiled and published: a package without them builds no iOS app.
  test("the iOS library's sources are in the package (scripts/sync-flutter.sh)", () {
    for (final file in ['HarkstarCore/Engine.swift', 'Harkstar/Harkstar.swift']) {
      expect(File('ios/harkstar_flutter/Sources/harkstar_flutter/native/$file').existsSync(), isTrue,
          reason: 'run scripts/sync-flutter.sh first');
    }
  });

  test('the version is the same in pubspec.yaml, Dart and Swift', () {
    final pubspec = RegExp(r'^version:\s*(\S+)', multiLine: true)
        .firstMatch(File('pubspec.yaml').readAsStringSync())!
        .group(1);
    final swift = RegExp(r'let harkstarFlutterVersion = "([^"]+)"')
        .firstMatch(File('ios/harkstar_flutter/Sources/harkstar_flutter/HarkstarFlutterPlugin.swift')
            .readAsStringSync())!
        .group(1);
    expect(Harkstar.version, pubspec);
    expect(swift, pubspec);
  });
}
