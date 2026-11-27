# Firebase's registration by installation id (firebase-messaging 25.1 and later), which the library
# calls by name — it builds against an older Firebase — so that shrinking an app does not remove it.
-keep class com.google.firebase.messaging.FirebaseMessaging {
    public com.google.android.gms.tasks.Task register();
}
-keep class com.harkstar.sdk.HarkstarMessagingService {
    public void onRegistered(java.lang.String);
}
