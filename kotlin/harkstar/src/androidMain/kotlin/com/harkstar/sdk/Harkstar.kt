package com.harkstar.sdk

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.core.app.OnNewIntentProvider
import androidx.core.util.Consumer
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import com.google.android.gms.tasks.Task
import com.google.firebase.installations.FirebaseInstallations
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import kotlin.concurrent.thread
import java.util.Collections
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.WeakHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.random.Random

/** Receives [Harkstar.anonymousId]'s answer, on the main thread. */
public fun interface AnonymousIdCallback {
    /**
     * This install's anonymous id; `null` when the library is not running — a process it does not
     * run in, a start that failed, or a call dropped because too many were waiting for [Harkstar.initialize].
     */
    public fun onAnonymousId(anonymousId: String?)
}

/** Where a tapped notification's deeplink goes, when the app handles it itself. */
public fun interface DeeplinkHandler {
    public fun open(link: Uri)
}

/**
 * Harkstar for Android.
 *
 * ```
 * class App : Application() {
 *     override fun onCreate() {
 *         super.onCreate()
 *         Harkstar.initialize(this, apiKey = "pk_live_…")
 *     }
 * }
 * ```
 *
 * Firebase Messaging must be set up in the app first, from Firebase's own guide. The library then
 * picks up the push token, and notices notification taps, by itself.
 *
 * Every call returns at once, safe from any thread, and never throws for a failure inside the
 * library — that is logged instead. Its time is taken when it is made; the work runs on one serial
 * background queue, in call order — the order [Engine] requires.
 */
public object Harkstar {
    public const val VERSION: String = "0.2.0"

    // Harkstar's ingest address; an app can set another with `endpoint` — a self-hosted or staging server.
    private const val DEFAULT_ENDPOINT = "https://ingest.harkstar.com"
    private const val TAG = "Harkstar"

    // Calls waiting to run, at most: reached only by calls made before initialize, which wait for it.
    private const val MAX_WAITING = 10_000

    // The library's own failures are logged, never thrown into the app.
    private val crashGuard = CoroutineExceptionHandler { _, e -> warn("internal error: $e") }

    // One queue for everything the engine does: calls, lifecycle, the ticker, Firebase callbacks.
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val serial = Dispatchers.IO.limitedParallelism(1)
    private val scope = CoroutineScope(SupervisorJob() + serial + crashGuard)

    private val log = object : Log {
        override fun debug(message: String) = Harkstar.debug(message)
        override fun warn(message: String) = Harkstar.warn(message)
    }

    // Every call, in the order made, waiting here for the engine if it does not exist yet.
    private val calls = CallQueue(MAX_WAITING, log)

    private val initialized = AtomicBoolean(false)

    // In a process other than the app's main one: every call is ignored (see initialize).
    @Volatile private var inactive = false

    @Volatile private var debug = false

    private lateinit var app: Application

    /**
     * Where a tapped notification's deeplink goes. Unset, the library opens it with an `ACTION_VIEW`
     * intent limited to the app's own package — so a link the app does not handle goes nowhere.
     */
    @JvmStatic
    @Volatile
    public var onDeeplink: DeeplinkHandler? = null

    /**
     * Whether a notification that arrives while the app is open is shown. On by default, so it
     * looks as it would in the background. Can be switched at any time — off while a chat or a
     * checkout is on screen, say — and applies to the next notification that arrives. One not
     * shown is not counted as opened, and is not shown later. With the app in the background,
     * Firebase shows notifications itself and this has no effect.
     */
    @JvmStatic
    @Volatile
    public var showForegroundNotifications: Boolean = true

    @Volatile
    private var library: Pair<String, String> = "harkstar-android" to VERSION

    /**
     * For a library built on this one, in a framework where Firebase's messages are not only
     * Harkstar's — React Native's, beside React Native Firebase. On, the library acts only on
     * messages the server marked as Harkstar's (`harkstar: "1"`, contract §8) — the taps it notices
     * and the notifications [showNotification] shows; the app's own are left to the app. Off — the
     * default, and what a native app wants — every Firebase notification is the library's to count.
     * Set before [initialize]; not for apps.
     */
    @JvmStatic
    @Volatile
    public var sharesFirebaseWithApp: Boolean = false

    /** Whether a message with [data] is this library's to act on (see [sharesFirebaseWithApp]). */
    internal fun accepts(data: Map<String, String>): Boolean =
        !sharesFirebaseWithApp || data[MARKER] == "1"

    private const val MARKER = "harkstar"

    /**
     * For a library built on this one — React Native's, Flutter's: the name and version its events
     * report as `context.library` (contract §5), in place of `harkstar-android`. Called before
     * [initialize]; not for apps.
     */
    @JvmStatic
    public fun setLibrary(name: String, version: String) {
        library = name to version
    }

    /**
     * Starts the library. Call once, in `Application.onCreate`. Times are in seconds.
     *
     * @param startOptedOut for consent first: until the person chooses — [optIn] or [optOut] — the
     *   library behaves as opted out, and sends and queues nothing, not even the device's details at
     *   start. Their choice is saved and wins over this setting at every later launch.
     * @throws SecretKeyException for a secret key (`sk_…`): anyone can read a key out of an app.
     */
    @JvmStatic
    @JvmOverloads
    public fun initialize(
        context: Context,
        apiKey: String,
        endpoint: String = DEFAULT_ENDPOINT,
        flushAt: Int = 20,
        flushInterval: Int = 10,
        maxQueueSize: Int = 10_000,
        requestTimeout: Int = 30,
        debug: Boolean = false,
        startOptedOut: Boolean = false,
    ) {
        if (apiKey.trim().startsWith("sk_")) throw SecretKeyException()
        val application = context.applicationContext as Application
        // Application.onCreate runs in every process of an app: one engine per store, in the main one.
        if (!isMainProcess(application)) {
            inactive = true
            // Asked before this, they were queued for an engine this process will never have.
            answerWaiting()
            return
        }
        if (!initialized.compareAndSet(false, true)) return
        this.debug = debug
        app = application

        val config = Configuration(
            apiKey = apiKey.trim(),
            endpoint = endpoint.trimEnd('/'),
            flushAt = flushAt.coerceAtLeast(1),
            flushIntervalSeconds = flushInterval.coerceAtLeast(1),
            maxQueueSize = maxQueueSize.coerceAtLeast(1),
            requestTimeoutSeconds = requestTimeout.coerceAtLeast(1),
            startOptedOut = startOptedOut,
        )
        scope.launch {
            val created = try {
                Engine(
                    config = config,
                    device = AndroidDevice(app),
                    library = library,
                    transport = UrlConnectionTransport(),
                    // Under noBackupFilesDir: excluded from Auto Backup and device-to-device transfer,
                    // so a restored phone does not share this one's identity (contract §10).
                    storage = FileStorage(File(app.noBackupFilesDir, "harkstar")),
                    clock = object : Clock {
                        override fun nowMillis() = System.currentTimeMillis()
                    },
                    ids = object : Ids {
                        override fun uuid() = UUID.randomUUID().toString()
                    },
                    random = object : Randomness {
                        override fun nextDouble() = Random.nextDouble()
                    },
                    log = log,
                )
            } catch (e: Throwable) {
                inactive = true
                calls.close()
                // The calls just discarded included any waiting for the anonymous id.
                answerWaiting()
                warn("could not start, so nothing will be sent: $e")
                return@launch
            }
            // The process starting is not the app starting: a push can wake it in the background.
            // The start proper is the first time the app comes to the foreground (contract §7).
            created.start(inBackground = true)
            launch {
                while (isActive) {
                    delay(1_000)
                    guarded { created.tick() }
                }
            }
            calls.run(created)
        }

        app.registerActivityLifecycleCallbacks(TapDetector)
        onMain {
            ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
                override fun onStart(owner: LifecycleOwner) {
                    submit { foreground() }
                    // Not registered yet — offline as it started, say: tried again each time the app
                    // comes back, as on iOS (second review, 2026-11-28).
                    if (!registrationSettled && registersByInstallationId()) registerByInstallationId()
                }
                override fun onStop(owner: LifecycleOwner) {
                    submit { background() }
                }
            })
        }
        fetchPushToken()
    }

    // — the public API: contract §3 —

    @JvmStatic
    @JvmOverloads
    public fun track(event: String, properties: Map<String, Any?> = emptyMap()) {
        val snapshot = snapshot(properties) ?: return
        submit { at -> track(event, snapshot, at) }
    }

    @JvmStatic
    @JvmOverloads
    public fun screen(name: String, properties: Map<String, Any?> = emptyMap()) {
        val snapshot = snapshot(properties) ?: return
        submit { at -> screen(name, snapshot, at) }
    }

    /**
     * Says who signed in. With identity verification on, pass the `userHash` your server computed for
     * this user — freshly fetched at each launch, as the integration guide explains.
     */
    @JvmStatic
    @JvmOverloads
    public fun identify(userId: String, traits: Map<String, Any?> = emptyMap(), userHash: String? = null) {
        val snapshot = snapshot(traits) ?: return
        submit { at -> identify(userId, snapshot, userHash, at) }
    }

    /** Signs the user out of this device: their notifications stop arriving on it. */
    @JvmStatic
    public fun reset() {
        submit { at -> reset(at) }
    }

    /**
     * Hands the library the FCM token. It gets the token from Firebase itself; call this only if the
     * app has its own `FirebaseMessagingService` and has removed the library's.
     */
    @JvmStatic
    public fun setPushToken(token: String) {
        submit { at -> setPushToken(token, at) }
    }

    /**
     * Firebase has registered the app by its installation id, and this is the id. The library does
     * this itself; call it only from Firebase's own handling — a bridge's, or an app's own
     * `FirebaseMessagingService.onRegistered`. Unlike [setPushToken], reported even when unchanged,
     * once a process: the server may have asked FCM about the id before Firebase had registered it
     * again.
     */
    @JvmStatic
    public fun installationIdRegistered(installationId: String) {
        submit { at -> installationIdRegistered(installationId, at) }
    }

    /**
     * Reports a notification being opened. The library notices taps itself; call this only if the app
     * handles notifications with its own code. Returns the notification's deeplink, if any.
     */
    @JvmStatic
    public fun handleNotificationOpened(data: Map<String, String>, messageId: String?): String? {
        val snapshot = data.toMap()
        submit { at -> handleNotificationOpened(snapshot, messageId, at) }
        return snapshot["deeplink"]
    }

    /**
     * Shows a notification that arrived while the app is open, as the library's own messaging service
     * does — for code whose own `FirebaseMessagingService` receives Firebase's messages instead: an
     * app's, or a bridge's, such as the React Native library, where React Native Firebase's service
     * receives them. Its image is fetched within the library's limits; its tap is counted, and its
     * deeplink opened or handed to [onDeeplink]. Does nothing while [showForegroundNotifications] is
     * off, as a notification not shown then is never shown. Called on the main thread, it shows the
     * notification from a thread of its own, since fetching the image can take seconds.
     */
    @JvmStatic
    @JvmOverloads
    public fun showNotification(
        context: Context,
        messageId: String,
        title: String?,
        body: String?,
        data: Map<String, String>,
        imageUrl: String? = null,
        channelId: String? = null,
        color: String? = null,
    ) {
        if (!showForegroundNotifications || !accepts(data)) return
        val app = context.applicationContext
        val snapshot = data.toMap()
        val show = {
            try {
                Notifications.show(
                    context = app,
                    title = title,
                    body = body,
                    channelId = channelId,
                    color = color,
                    image = imageUrl,
                    data = snapshot,
                    messageId = messageId,
                )
            } catch (e: Exception) {
                warn("could not show a notification: $e")
            }
        }
        // Fetching the image takes up to five seconds: never on the main thread.
        if (Looper.myLooper() == Looper.getMainLooper()) thread(name = "harkstar-notification") { show() } else show()
    }

    /**
     * For an activity the library cannot hear `onNewIntent` from — one that does not pass it on to
     * `super` (React Native's `ReactActivity`, on the New Architecture), or that is not a
     * `ComponentActivity` (Flutter's `FlutterActivity`, a plain `Activity`): called from its
     * `onNewIntent`, with itself and the intent a notification tap brings the running app back with.
     * The tap is counted and its deeplink opened or handed to [onDeeplink]. Other taps the library
     * notices by itself, and one handed to it twice is counted once.
     *
     * Call it from `onNewIntent` itself: on Android 15 and later the library asks [activity] who sent
     * the intent, which Android answers only there, and counts the tap only if the app sent it — as a
     * notification's tap is; any other app could send the same extras (contract §8).
     */
    @JvmStatic
    @androidx.annotation.MainThread
    public fun handleNewIntent(activity: Activity, intent: Intent?) {
        if (!initialized.get()) return
        TapDetector.check(intent, launchedBy = null, newIntentOf = activity)
    }

    /** Sends what is queued now. */
    @JvmStatic
    public fun flush() {
        submit { flush() }
    }

    /**
     * This install's anonymous id, given to [callback] on the main thread — for the app's server to
     * address the install while nobody is signed in on it, a guest: mute its categories, send to it,
     * export or erase what it did. Asked in order with every other call, so right after [reset] it is
     * the new id, and before [initialize] it waits for it. `null` when the library is not running: a
     * process it does not run in, a start that failed, or a call dropped because too many were
     * waiting for [initialize]. Nothing is sent: pass it to your own server.
     */
    @JvmStatic
    public fun anonymousId(callback: AnonymousIdCallback) {
        val waiter = IdWaiter(callback)
        if (inactive) return waiter.answer(null)
        idWaiters.add(waiter)
        val queued = submit { waiter.answer(this.anonymousId()) }
        // Dropped — too many calls waiting for `initialize` — or the library stopped meanwhile: it
        // is answered `null` rather than never (review, 2026-12-04).
        if (!queued || inactive) waiter.answer(null)
    }

    /**
     * One `anonymousId` call, answered exactly once, always posted to the main thread — by the
     * engine, or `null` by whatever stops it from ever running.
     */
    private class IdWaiter(private val callback: AnonymousIdCallback) {
        private val answered = AtomicBoolean(false)

        fun answer(id: String?) {
            if (!answered.compareAndSet(false, true)) return
            idWaiters.remove(this)
            Handler(Looper.getMainLooper()).post { callback.onAnonymousId(id) }
        }
    }

    private val idWaiters = java.util.concurrent.ConcurrentLinkedQueue<IdWaiter>()

    /** Answers `null` to every `anonymousId` still waiting: the library will not run them. */
    private fun answerWaiting() {
        generateSequence { idWaiters.poll() }.toList().forEach { it.answer(null) }
    }

    /**
     * Stops all sending and discards what is queued, until [optIn]. Remembered across launches. To
     * send nothing before the person has chosen, start with `startOptedOut` rather than calling this
     * after [initialize]. One exception: a [reset] while opted out sends one message carrying only the
     * push token, so the person signing out stops getting notifications on this device.
     */
    @JvmStatic
    public fun optOut() {
        submit { optOut() }
    }

    /**
     * Resumes sending, and reports the device again — signed in or out, as the app last left it —
     * so its notifications work. Remembered across launches, over `startOptedOut`.
     */
    @JvmStatic
    public fun optIn() {
        submit { at -> optIn(at) }
    }

    // — internals —

    /**
     * The app's properties as JSON, converted on the caller's thread — a copy all the way down, so a
     * map the app changes afterwards cannot change, or break, what was queued.
     */
    private fun snapshot(values: Map<String, Any?>): Map<String, Any?>? = try {
        toJsonObject(values)
    } catch (e: Exception) {
        warn("dropped a call whose properties could not be read: $e")
        null
    }

    /** Takes the time now, on the caller's thread; queues [block] to run in call order. */
    /** Whether the call was queued. */
    private fun submit(block: suspend Engine.(at: Long) -> Unit): Boolean {
        if (inactive) return false
        val at = System.currentTimeMillis()
        val queued = calls.submit { it.block(at) }
        if (!queued && !inactive) {
            warn("too many calls waiting — has Harkstar.initialize been called? A call was dropped")
        }
        return queued
    }

    private suspend fun guarded(block: suspend () -> Unit) {
        try {
            block()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            warn("internal error: $e")
        }
    }

    /**
     * A tap the library noticed itself. The activity it opened is seen on every resume, and again when
     * it is recreated, so the deeplink is followed only the first time the open is counted.
     */
    internal fun opened(data: Map<String, String>, messageId: String) {
        submit { at ->
            val first = !alreadyOpened(messageId)
            val link = data["deeplink"]?.let(Uri::parse)
            // Handed over now, while the person is looking at the app — not after the open has been
            // sent, which can take as long as the request timeout, by when they may have left.
            if (first && link != null) {
                onMain {
                    val handler = onDeeplink
                    try {
                        if (handler != null) handler.open(link) else openInApp(link)
                    } catch (e: Exception) {
                        warn("could not open $link: $e")
                    }
                }
            }
            handleNotificationOpened(data, messageId, at)
        }
    }

    /**
     * Opens [link] in the app — only in an activity any other app could open itself: exported, and
     * asking no permission. The link comes from the extras the app was opened with, which any other
     * app on the phone can set; the library starts the activity as the app, so opening a private or
     * permission-protected one would hand another app a way in that Android otherwise refuses it.
     */
    private fun openInApp(link: Uri) {
        val intent = Intent(Intent.ACTION_VIEW, link).setPackage(app.packageName)
        // The app's own activities, which it always sees: package visibility does not come into it.
        @SuppressLint("QueryPermissionsNeeded")
        @Suppress("DEPRECATION")
        val target = app.packageManager.queryIntentActivities(intent, 0)
            .firstOrNull { it.activityInfo.exported && it.activityInfo.permission == null }
            ?.activityInfo
        if (target == null) {
            warn("no activity open to other apps opens $link; set Harkstar.onDeeplink to handle it")
            return
        }
        // SINGLE_TOP: when the link's activity is the one already showing — a single-activity app —
        // it is handed the link in onNewIntent, rather than a second copy of it opening on top.
        app.startActivity(
            intent.setClassName(target.packageName, target.name)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        )
    }

    private fun fetchPushToken() {
        if (registersByInstallationId()) {
            registerByInstallationId()
            return
        }
        try {
            FirebaseMessaging.getInstance().token
                .addOnSuccessListener { token -> if (!token.isNullOrEmpty()) setPushToken(token) }
                .addOnFailureListener { e -> warn("could not get the push token from Firebase: $e") }
        } catch (e: IllegalStateException) {
            // A bridge's app may set Firebase up from its own code, after this start — a Flutter app
            // from Dart alone — and its bridge hands the token over then (review, 2026-11-28).
            if (sharesFirebaseWithApp) {
                debug("Firebase is not set up yet; the bridge hands the push token over once it is")
                return
            }
            warn(
                "Firebase is not set up in this app, so it cannot receive Harkstar's notifications. " +
                    "Set up Firebase Messaging first: https://firebase.google.com/docs/cloud-messaging/android/client",
            )
        }
    }

    /**
     * Whether the app registers with Firebase by its installation id rather than a token: its manifest
     * says so (`firebase_messaging_installation_id_enabled`, firebase-messaging 25.1 and later). Then
     * Firebase refuses the token calls, and the installation id is what a message is sent to.
     */
    private fun registersByInstallationId(): Boolean = try {
        @Suppress("DEPRECATION")
        app.packageManager.getApplicationInfo(app.packageName, PackageManager.GET_META_DATA)
            .metaData?.getBoolean("firebase_messaging_installation_id_enabled", false) == true
    } catch (e: Exception) {
        false
    }

    /**
     * Registers the app with Firebase by its installation id, and reports that id once Firebase has
     * registered it — reported earlier, a send to it would fail and the server count the device dead.
     * Firebase's `register()` is asked for by name: the library builds against an older Firebase,
     * whose apps it still supports, and which has none.
     */
    // On the main thread: Firebase calls its listeners there.
    @Volatile private var registeringByInstallationId = false
    /** Registered — or never possible, with a Firebase too old: either way, not tried again. */
    @Volatile private var registrationSettled = false
    private var registration = 0

    private fun registerByInstallationId() {
        if (registeringByInstallationId || registrationSettled) return
        try {
            val messaging = FirebaseMessaging.getInstance()
            @Suppress("UNCHECKED_CAST")
            val registered = messaging.javaClass.getMethod("register").invoke(messaging) as Task<Void>
            registeringByInstallationId = true
            val this_ = ++registration
            // Firebase never answering would leave it under way for good, and never tried again: after
            // a minute it no longer counts as under way.
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (registration == this_) registeringByInstallationId = false
            }, 60_000)
            registered
                .addOnSuccessListener {
                    registeringByInstallationId = false
                    registrationSettled = true
                    FirebaseInstallations.getInstance().id
                        .addOnSuccessListener { id -> if (!id.isNullOrEmpty()) installationIdRegistered(id) }
                        .addOnFailureListener { e -> warn("could not read the installation id from Firebase: $e") }
                }
                .addOnFailureListener { e ->
                    if (registration == this_) registeringByInstallationId = false
                    warn("could not register this app with Firebase: $e")
                }
        } catch (e: NoSuchMethodException) {
            registrationSettled = true
            warn(
                "This app's manifest asks Firebase to register by installation id, but its Firebase " +
                    "Messaging is older than 25.1, which cannot: Harkstar's notifications cannot reach it.",
            )
        } catch (e: Exception) {
            warn("could not register this app with Firebase: $e")
        }
    }

    internal fun debug(message: String) {
        if (debug) android.util.Log.d(TAG, message)
    }

    internal fun warn(message: String) {
        android.util.Log.w(TAG, message)
    }

    private fun onMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else Handler(Looper.getMainLooper()).post(block)
    }

    private fun isMainProcess(app: Application): Boolean {
        val current = if (Build.VERSION.SDK_INT >= 28) {
            Application.getProcessName()
        } else {
            try {
                File("/proc/self/cmdline").readText().trimEnd('\u0000').trim()
            } catch (e: Exception) {
                null
            }
        }
        // The application's own process name: the package name, unless the app set another.
        return current.isNullOrEmpty() || current == app.applicationInfo.processName
    }

    /** What every event says about the phone, read for each one (contract §4.3). */
    private class AndroidDevice(context: Context) : Device {
        override val platform = "android"
        override val appVersion: String = try {
            context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: ""
        } catch (e: PackageManager.NameNotFoundException) {
            ""
        }
        override val osVersion: String = Build.VERSION.RELEASE ?: ""
        override val model: String = Build.MODEL ?: ""
        override val locale: String get() = Locale.getDefault().toLanguageTag()

        // An IANA zone name, never an offset (contract §4.3).
        override val timezone: String get() = TimeZone.getDefault().id
    }

    /**
     * Notices an app opened by a notification tap Firebase displayed, by the extras the activity was
     * started with: when it is created, when it resumes, and when a running activity is handed a new
     * intent (`singleTop` and `singleTask` activities). The engine counts an open once by its message
     * id, so seeing the same intent more than once is safe.
     *
     * Any app can start an app's launcher activity with any extras, forged notification ones too. On
     * Android 14 and later an activity knows who started it, and a tap counts only if the app itself
     * did — Firebase's notification is the app's own `PendingIntent`. On Android 15 and later the
     * same holds for an intent handed to a running activity, asked inside `onNewIntent` — the only
     * place Android answers. Before 14, and for a new intent seen only as the activity resumes (a
     * plain `Activity` that just calls `setIntent`), there is no telling; the integration guide says
     * so. A refused tap stays refused wherever its intent turns up next.
     *
     * Also reports the app as in the foreground when an activity is created — earlier than
     * `ProcessLifecycleOwner` does — so that a launch's first events, made in the activity's
     * `onCreate`, are in the new session (contract §6).
     *
     * The library's own notifications go through [NotificationOpenActivity] instead.
     */
    private object TapDetector : Application.ActivityLifecycleCallbacks {
        private val listeners = WeakHashMap<Activity, Consumer<Intent>>()

        // The intent each activity was created with: one it holds later was handed to it in
        // onNewIntent — and passed on with setIntent — and, as it resumes, Android says nothing of
        // who sent that.
        private val launchIntents = WeakHashMap<Activity, Intent?>()

        // Activities created and not yet started: one that closes before starting — a router, a
        // trampoline — while the app is in the background never brings it to the foreground.
        private val notStarted = WeakHashMap<Activity, Boolean>()

        // Taps refused as sent by another app — a launch it started (Android 14 and later), or an
        // intent it handed an activity (15 and later). Kept two ways, on the main thread:
        // - the intents themselves, weakly and by identity: one may yet be an activity's own as it
        //   resumes — set by the app, or by FlutterFire — where Android no longer says who sent it.
        //   However many arrive, none is forgotten while an activity still holds it (review 2).
        // - their message ids, the last few: a router activity, refused, starts the next with the
        //   same extras in a new intent, which the app itself sends (review 2).
        private val refusedIntents: MutableSet<Intent> = Collections.newSetFromMap(WeakHashMap())
        private val refusedIds = LinkedHashSet<String>()

        private fun refuse(intent: Intent, messageId: String, why: String) {
            refusedIntents += intent
            refusedIds += messageId
            if (refusedIds.size > 100) refusedIds.remove(refusedIds.first())
            debug(why)
        }

        /**
         * A tap noticed in [intent]. With [launchedBy] set, [intent] is that activity's launch intent,
         * and on Android 14 and later counts only if the app itself started the activity. With
         * [newIntentOf] set, [intent] was just handed to that activity's `onNewIntent`, and on Android
         * 15 and later counts only if the app itself sent it — a notification's tap is sent as the app
         * (measured 2026-11-28: Firebase's and the library's alike), anything else as itself, or as no
         * one.
         */
        fun check(intent: Intent?, launchedBy: Activity?, newIntentOf: Activity? = null) {
            try {
                val extras = intent?.extras ?: return
                // Only an intent from a notification tap is read further; reading any extra unparcels
                // them all (before Android 13), which can throw for an app's own types — caught below.
                val messageId = extras.getString("google.message_id") ?: return
                if (intent in refusedIntents || messageId in refusedIds) return
                if (launchedBy != null && Build.VERSION.SDK_INT >= 34 &&
                    launchedBy.launchedFromUid != android.os.Process.myUid()
                ) {
                    refuse(intent, messageId, "ignored a notification tap another app started this app with")
                    return
                }
                if (newIntentOf != null && Build.VERSION.SDK_INT >= 35 && !sentByThisApp(newIntentOf)) {
                    refuse(intent, messageId, "ignored a notification tap another app brought this app back with")
                    return
                }
                val strings = HashMap<String, String>()
                for (key in extras.keySet()) {
                    @Suppress("DEPRECATION")
                    (extras.get(key) as? String)?.let { strings[key] = it }
                }
                strings["google.message_id"] = messageId
                NotificationTap.parse(strings)?.let { (data, id) -> if (accepts(data)) opened(data, id) }
            } catch (e: Exception) {
                warn("could not read a notification tap: $e")
            }
        }

        /**
         * Whether the intent [activity] is being handed in `onNewIntent` was sent by this app. Asked
         * outside `onNewIntent` Android cannot say: then not refused — as a plain `Activity`'s taps,
         * seen only as it resumes, are counted (decided by the owner 2026-11-28; the guide says so).
         */
        @androidx.annotation.RequiresApi(35)
        private fun sentByThisApp(activity: Activity): Boolean = try {
            activity.currentCaller.uid == android.os.Process.myUid()
        } catch (e: IllegalStateException) {
            true
        }

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
            submit { foreground() }
            notStarted[activity] = true
            launchIntents[activity] = activity.intent
            check(activity.intent, launchedBy = activity)
            if (activity is OnNewIntentProvider) {
                val listener = Consumer<Intent> { check(it, launchedBy = null, newIntentOf = activity) }
                activity.addOnNewIntentListener(listener)
                listeners[activity] = listener
            }
        }

        override fun onActivityResumed(activity: Activity) {
            val intent = activity.intent
            check(intent, launchedBy = activity.takeIf { intent === launchIntents[activity] })
        }

        override fun onActivityStarted(activity: Activity) {
            notStarted.remove(activity)
        }

        override fun onActivityDestroyed(activity: Activity) {
            launchIntents.remove(activity)
            val neverStarted = notStarted.remove(activity) != null
            val inForeground = ProcessLifecycleOwner.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
            if (neverStarted && !inForeground) submit { background() }
            val listener = listeners.remove(activity) ?: return
            (activity as? OnNewIntentProvider)?.removeOnNewIntentListener(listener)
        }

        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivityStopped(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
    }
}
