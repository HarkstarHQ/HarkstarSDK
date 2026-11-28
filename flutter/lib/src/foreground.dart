/// What the Android library's `showNotification` takes, for a message FlutterFire delivered while the
/// app was open.
///
/// On Android a notification that arrives while the app is open reaches FlutterFire's messaging
/// service, not the library's — Android delivers to one — and then Dart, through
/// `FirebaseMessaging.onMessage`. Shown only when the server marked it as Harkstar's
/// (`harkstar: "1"`): the app's own are the app's to show or not. A data-only message shows nothing,
/// as the library's own service shows none either.
Map<String, Object?>? notificationToShow({
  required String? messageId,
  required Map<String, dynamic> data,
  required String? title,
  required String? body,
  String? imageUrl,
  String? channelId,
  String? color,
  required bool hasNotification,
}) {
  if (!hasNotification || messageId == null || data['harkstar'] != '1') return null;
  return {
    'messageId': messageId,
    'title': title,
    'body': body,
    // FCM's data map is strings on the wire; anything else came from elsewhere.
    'data': {
      for (final entry in data.entries)
        if (entry.value is String) entry.key: entry.value as String,
    },
    'imageUrl': imageUrl,
    'channelId': channelId,
    'color': color,
  };
}
