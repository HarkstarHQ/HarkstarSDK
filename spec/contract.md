# The client library contract

Every Harkstar client library — Android, iOS, React Native, Flutter and Kotlin Multiplatform — does
the same things in the same way. This document is what they are built and tested against. Where a
rule is a choice rather than something the server requires, it is listed under
[Decisions](decisions.md) with the reasoning, so it can be changed in one place.

The key words **must**, **must not**, **should** and **may** are used as in RFC 2119.

The server's API reference is published at <https://harkstar.com/docs/api>. This document does not
repeat it; it says how a library uses it.

## 1. What a library does

1. Records events the app tracks, and who the user is.
2. Keeps them on the device until the server has confirmed them, through crashes, restarts and
   hours offline.
3. Sends them in batches, and retries what can be retried — without ever creating a duplicate.
4. Registers the device for push notifications, and keeps that registration current.
5. Reports when a notification is opened, and ties what the person does next to the campaign that
   brought them.

## 2. Prerequisites and configuration

**Firebase Messaging, set up in the app.** Harkstar sends notifications through Firebase Cloud
Messaging, with the app's own Firebase project, on Android and iOS alike. Before adding a Harkstar
library, the app follows Firebase's guide for its platform:

- Android — https://firebase.google.com/docs/cloud-messaging/android/client
- iOS — https://firebase.google.com/docs/cloud-messaging/ios/client
- React Native — https://rnfirebase.io/messaging/usage
- Flutter — https://firebase.google.com/docs/cloud-messaging/flutter/client

The library does not repeat that setup, and does not bundle Firebase: it declares Firebase Messaging
as a dependency with a wide version range, so the app's own copy is the one used.

**Platform minimums:** iOS 15; Android 7.0 (API 24), which current Firebase Messaging requires too.


| Setting | Required | Default |
|---|---|---|
| `apiKey` | yes | — a **publishable** key, `pk_live_…` |
| `endpoint` | no | `https://ingest.harkstar.com` |
| `flushAt` | no | 20 events |
| `flushInterval` | no | 10 seconds |
| `maxQueueSize` | no | 10,000 events |
| `requestTimeout` | no | 30 seconds |
| `debug` | no | off — when on, the library logs what it sends and every rejection |
| `startOptedOut` | no | off — when on, the library is opted out until the person chooses; see §10 |

A library **must** refuse to start with a key that begins `sk_`: a secret key in an app can be read
by anyone who unpacks it. The error says to create a publishable key under **API keys** in the
dashboard.

The key needs the `ingest:write` and `identify:write` scopes — what a publishable key gets unless
someone removes them. Without `identify:write`, every `identify` is rejected, so the device is never
registered for push; the library logs that loudly.

## 3. The public API

Names follow each platform's conventions; the behaviour is the same everywhere.

| Call | Does |
|---|---|
| `track(event, properties?)` | Records an event. |
| `screen(name, properties?)` | Records a screen view. |
| `identify(userId, traits?, userHash?)` | Says who signed in, and sets traits on them. See §7. |
| `reset()` | Signs the user out of this device. See §9. |
| `setPushToken(token)` | Hands the library the device's FCM token. The library gets it from Firebase itself; an app calls this only if it handles Firebase messages with its own code. |
| `installationIdRegistered(id)` | Firebase has registered the app by its installation id, and this is the id: for an app that registers with Firebase by its installation id and does the registering itself. Reported even when unchanged, once a process (§9). |
| `handleNotificationOpened(data, messageId)` | Called when a notification is tapped, with its FCM data map and FCM message id. The library notices taps itself; an app with its own Firebase handling calls this. See §8. |
| `flush()` | Sends what is queued now. |
| `optOut()` / `optIn()` | Stops and resumes all sending, for consent — but for the one message a `reset()` while opted out sends to unlink the device. See §10. |
| `onDeeplink` | A handler the app may set, given a tapped notification's deeplink to route itself. See §8. |
| `showForegroundNotifications` | Whether a notification arriving while the app is open is shown; on by default, settable at any time. See §8. |
| `anonymousId` | Gives the app this install's anonymous id, asynchronously: a callback, a promise or a future, as the platform does. See §7. |

There is **no `alias`**. An alias can merge two people, so the server accepts it only from a secret
key — from the app's backend, never from the app.

Event names beginning with `$` are reserved for the library. A `track` or `screen` from the app with
such a name is dropped and logged, not sent. So is an event whose name is over 128 characters, or an
`identify` whose user id is over 255 — the server would refuse them, and they are a bug in the app.

## 4. The wire

### Request

```
POST {endpoint}/v1/ingest
Authorization: Bearer pk_live_…
Content-Type: application/json
Content-Encoding: gzip            (when the body is over 1 KB — see §4.4)

{"batch": [ {event}, {event}, … ]}
```

At most **100 events** per request (the server takes up to 500; smaller batches keep a retry cheap
on a poor connection). The body may be at most 4 MB before compression, which 100 events of at most
32 KB each always fit. The library **must not** follow redirects.

### An event

All field names are **snake_case**. A camelCase name is not translated: `userId` is ignored, and an
event with only `userId` is rejected for having no identity.

```jsonc
{
  "type": "track",                         // track | screen | identify
  "event": "add_to_cart",                  // track and screen only
  "message_id": "6f1c…",                   // UUID, made when the call happened; see §5
  "timestamp": "2026-11-10T08:00:00.123Z", // when the call happened, UTC, with an offset
  "anonymous_id": "b3a9…",                 // always
  "user_id": "user_123",                   // when someone is signed in
  "user_hash": "9f86d0…",                  // when the app was given one; see §7
  "properties": { "sku": "X1", "price": 12.5 },
  "traits": { "email": "a@example.com" },  // identify only
  "context": { … }                         // see §4.3
}
```

| Field | Rule |
|---|---|
| `type` | `track`, `screen` or `identify`. Never `alias`. The server stores a screen like a track named after the screen. |
| `event` | Required for `track` and `screen`. At most 128 characters, counted as user-perceived characters (a Bengali conjunct or an emoji with modifiers is one). **Must not** be `$identify` or `$alias`, which are refused. |
| `message_id` | A UUID made when the app made the call, kept with the event until it is confirmed. |
| `timestamp` | ISO-8601 with `Z` or an offset. A time without one is refused. |
| `anonymous_id` | A UUID for this install, made on first launch and kept until `reset()`. At most 255 characters. |
| `user_id` | A string. At most 255 characters, counted as Unicode code points. |
| `properties`, `traits` | Objects. Values may be strings, numbers, booleans, arrays and objects. `traits` only on `identify`. |
| — | One event **must** be at most 32 KB as JSON. A larger one is refused on its own; the library drops it before sending and logs why. |

**Every field is fixed when the call is made** — `user_id`, `anonymous_id`, `user_hash`, the context
— and never rewritten at sending. An event tracked before `reset()` is sent as the person who was
signed in, even if it leaves the device afterwards.

### 4.3 Context

Every event carries the same context, gathered by the library — except the unlink a `reset()` while
opted out sends, which carries only `library` and `push_token` (§10):

| Key | Example | Notes |
|---|---|---|
| `platform` | `"ios"` | The operating system: `ios`, `android` or `web` — also from React Native and Flutter. |
| `library` | `{"name": "harkstar-flutter", "version": "1.0.0"}` | Which library, so a bug can be traced to a release. |
| `app_version` | `"3.1.0"` | The app's version string. |
| `os_version` | `"18.1"` | |
| `device_model` | `"iPhone16,2"` | |
| `locale` | `"bn-BD"` | |
| `timezone` | `"Asia/Dhaka"` | An **IANA zone name**. Never an offset like `+06:00`: the server drops those, and the device falls back to the project's zone. |
| `session_id` | `"2c7e…"` | See §6. |
| `campaign_id` | `"cmp_5e1…"` | Only while a campaign is active; see §8. |
| `push_token` | `"fT2…"` | **On `identify` only.** See §9. |

The set is fixed. A library **must not** add a key per value (an id as a key name, for instance):
the server learns every key it sees, and a project that sees too many new names in an hour stops
learning them.

### 4.4 Compression

A body over 1 KB **must** be sent gzip-compressed, with `Content-Encoding: gzip`. Batches are mostly
repeated keys and compress several times over, which matters to a phone on a cellular connection.
No other encoding is accepted.

## 5. Delivery

### The queue

- Every call puts its event in a **persistent queue** on the device, with its `message_id`,
  `timestamp` and every other field already set. Calls are queued in the order they are made. The
  write **may** happen behind the call, on a serial background queue — a disk write on the main
  thread is not required — but an event **must** be durable before it is sent.
- **The time is the time of the call, never the time of sending.** The server decides which device
  owns a push token by the time the device reported it; an identify stamped when it was finally sent
  could arrive dated after a later sign-out and give the token back to the person who left.
- The queue holds at most `maxQueueSize` events. When it is full, the **oldest** event is dropped,
  and the library logs how many it has dropped.
- Events older than 7 days are dropped rather than sent; see [Decisions](decisions.md).

### When to send

A flush starts when any of these happens, and only one runs at a time:

- `flushAt` events are queued;
- `flushInterval` has passed since the last flush, and something is queued;
- the app goes to the background — on iOS inside a background task, so it gets the time to finish;
- the app comes to the foreground for the first time after being launched (§7);
- the app calls `flush()`;
- after `identify`, `reset()`, a new push token, or a notification being opened (§7–§9).

A flush takes up to 100 of the oldest events, sends them, and acts on the answer. It does not
remove anything from the queue until the server has answered, and then removes **those events, by
`message_id`** — not "the first 100": the queue may have changed while the request was out (a full
queue drops its oldest, which may be events being sent). A request with no answer within
`requestTimeout` is treated as no answer.

### What the answer means

| Status | Meaning | The library |
|---|---|---|
| **202** | Received. `accepted` may be 0: every event was a duplicate of one already received, which is a retry working as designed. | Removes the whole batch. Logs any per-event rejections or warnings in `results`. |
| **422** | Every event in the batch was rejected | Removes the batch and logs each rejection. Sending it again would get the same answer. |
| **400**, **415** | The request itself was wrong | Removes the batch and logs it: this is a bug in the library. |
| **413** | The body was too large | Splits the batch in half and sends each half. A single event that is still too large is dropped. |
| **401** | The key is wrong, revoked or expired | **Stops sending** until the app restarts, keeps the queue, and logs the error loudly. |
| **403** | The project is suspended, or the key lacks a scope it needs | Stops sending until the app restarts, keeps the queue. |
| **402** | The organization is over its quota on a plan that blocks | Waits an hour, keeps the queue. |
| **429** | Rate limited, or the server is shedding load | Retries after `Retry-After`. |
| **408**, **5xx**, no answer | Transient | Retries with backoff — after `Retry-After` when there is one. |
| **anything else** — a 404, a redirect, a 200 | Not Harkstar answering: a proxy, a misconfigured endpoint, a deploy in progress | Keeps the batch and retries with backoff, and logs it. Deleting events on an answer the server never gives would lose them on every phone at once. |

Every error body has the same shape: `{"error": {"code", "message", "details"}}`. The library
switches on `code`, never on `message`. A per-event rejection in `results` names the field:
`{"index": 3, "status": "rejected", "errors": {"user_hash": ["…"]}}`.

### Retrying

- A retry sends **the same events with the same `message_id`s**. The server discards a
  `message_id` it has already received in the last 24 hours, so a retry whose first attempt actually
  got through does not duplicate.
- Backoff: 1 s, doubling to at most 5 minutes, ±20% jitter.
- `Retry-After` is a **minimum**: wait that long plus up to 20% more, so a crowd of phones told the
  same number does not come back in the same second. A `Retry-After` over one hour is treated as one
  hour.
- A batch keeps its place at the head of the queue while it is retried: events are delivered in
  the order they happened.

## 6. Sessions

A session ends after 30 minutes or more with the app in the background — **including when the app
is killed in the meantime**. So the library stores when the app last went to the background, and
compares it with now when someone next uses the app: when it comes back to the foreground or starts
(§7), or when a notification is opened — whichever the library hears of first. A platform may
report a tap before it counts the app as in the foreground; the new session starts with the open,
and the app coming to the foreground a moment later does not end it again.

An event made after 30 minutes away with the app still in the background — by a background task,
with nobody using the app — no longer carries the campaign, whose session is over, and starts no
session of its own: it keeps the last session's id, and the next session starts when someone uses
the app. A platform reports the app as in the foreground as early as it can — on Android, when its
first activity is created — so the events an app makes from its first screen on belong to the new
session. Those made before, at the process's start (in `Application.onCreate`), are still the
background's.

A new session also starts on first launch and on `reset()`. Its id is a new UUID, sent as
`context.session_id`.

## 7. Identity

- **`anonymous_id`** is made on first launch and stored. It changes only on `reset()`.
- **`anonymousId`** hands the app the id, so its server can address the install while nobody is
  signed in on it — a guest, to the server: mute a guest's categories, send to one, export or erase
  what they did. It is asked **in order with every other call**: the answer is the id as it is once
  the calls made before it have been applied, so asking right after `reset()` gives the new id, and
  asking before the library has started waits for it, as every call does. It is never `null` while
  the library runs — an opted-out install still has its id — and is delivered on the main thread.
  It is `null` where the library will not run: a secondary process on Android, a start that failed,
  or a call dropped because too many were waiting for `initialize`. Otherwise it waits as every call
  does — for `initialize`, and on iOS for the first unlock after a restart, while the store is
  locked — and is then answered. It is not sent anywhere: the app passes it to its own server, which
  uses it only while nobody is signed in on the install; once someone has, the server names them by
  `user_id`, and Harkstar refuses the install's id (`409 install_signed_in`).
- **`identify(userId, traits?, userHash?)`** stores the user id and sends an `identify` event with
  the traits, the device's context and its push token if it has one. From then on **every** event
  carries `user_id` — and `user_hash`, if there is one — until `reset()`.
- **Identifying a different user** without `reset()` first resets — §9 — and then identifies. The
  events this device sent anonymously belong to the person who was signed in; carried over to the
  next person, they would be credited to the wrong one.
- **At every app start** the library sends an `identify` for the stored user, or a signed-out one
  (§9) if there is none, with the device's current context. That is what keeps the device's
  timezone, app version and push token current on the server: a person who travels is held to their
  own night for quiet hours.
- **A start is the app coming to the foreground** for the first time since it was launched — not
  the process starting. Android starts an app's process to deliver a push, and iOS to deliver a
  silent one or a background fetch; a campaign sent to a million phones would otherwise set off a
  million identifies within seconds. A launch in the background loads the library's state and does
  nothing else: no identify, and no change to the session clock (§6).
- **While someone is signed in, the app calls `identify` at every launch.** The library's own
  store is not backed up (§10) while the app's sign-in may be; after a restore onto a new phone, the
  app knows who is signed in and the library does not, and only this tells it.

### Identity verification

A project may require proof that the app's user is who it says. Then the app's own server computes

```
user_hash = hex( HMAC-SHA256( key = project secret as text, message = user_id ) )
```

and hands it to the app with the signed-in user; the app passes it to `identify`. With verification
on, an event that names a user and has no valid `user_hash` is rejected — per event, in `results`:
a 422 if every event in the batch was, a 202 otherwise. The library:

- stores the hash next to the user id, and sends it as **`user_hash` on every event that carries
  `user_id`** — not only on identify;
- keeps the stored hash when `identify` is called again for the same user without one, and drops it
  when the user changes;
- never computes it, and never holds the secret.

A project can replace its secret, and the old one keeps working for 7 days. So the app **should**
pass a freshly fetched hash to `identify` at each launch, rather than relying on the stored one
indefinitely; the library's integration guide says so.

## 8. Notifications

A Harkstar notification arrives through Firebase Cloud Messaging, on both platforms. Its **data
map** — flat string keys and values, as FCM delivers it on Android and iOS alike — carries:

| Key | Meaning |
|---|---|
| `campaign_id` | The campaign's tag, `cmp_…`. Absent on one-off messages a server sent directly. |
| `deeplink` | Where to take the user, if anywhere. It carries `campaign_id` as a query parameter too. |
| `harkstar` | `"1"` on every message the server sends, campaigns and one-offs alike. |

**Whose message it is.** A native library is an app's Firebase handling, and treats every Firebase
notification as its own to count and show. A library that shares Firebase with the app's own
messages — React Native's, beside React Native Firebase; Flutter's, beside `firebase_messaging` —
acts only on messages marked `harkstar: "1"`: their display while the app is open, their taps and
their deeplinks. The app's own notifications are left to the app.

`handleNotificationOpened` takes that map, and the FCM message id — which is not in the map:
Android's `RemoteMessage.getMessageId()` (or `google.message_id` in a launch intent's extras), iOS's
`gcm.message_id`, and the `messageId` of the React Native and Flutter Firebase plugins. When a
notification with a `campaign_id` is opened, the library:

1. sends `track` with `event: "$notification_opened"` and `context.campaign_id` set to the tag;
2. makes the tag the **active campaign**: every following event carries it as `context.campaign_id`
   until the session ends, another notification is opened, or `reset()` is called (see
   [Decisions](decisions.md));
3. hands the deeplink to the app, at once — not after the open is sent.

**Where the deeplink goes.** Every library has an `onDeeplink` handler the app may set. Set, the
library hands it the link and does nothing more: the app routes it — which a React Native or Flutter
app needs, since a link opened by the native layer bypasses its own navigator. Unset, the library
opens the link itself, limited to the app — never in another app — and each library's guide says
exactly how. **In React Native and Flutter the library never opens a link:** every link goes to the
app's handler, and one that arrives before the app has set it — the tap that launched the app comes
before any JavaScript or Dart runs — is held until it does (see decisions). Either way the link is
**untrusted input**: the app checks it as it would any URL from
outside, since what a notification carries is whatever a campaign was given.

A notification with no `campaign_id` sends nothing and changes no active campaign — though, like the app coming back, its open ends a session already over (§6).

An open counts **once**. A tap that launches the app from cold — arriving as the launch intent on
Android, or the launch options on iOS — is an open like any other, and is not counted again when the
activity or scene is recreated. The library remembers the FCM message ids of its recent opens — in
its store, so a relaunch remembers them too — and ignores a repeat. Two notifications from the same
campaign are two opens.

The library connects to Firebase Messaging itself: it receives the token and its refreshes, and
notices when a notification is opened, with no code from the app. An app that already handles
Firebase messages with its own code — its own messaging service on Android, its own notification
delegate on iOS — forwards them instead, through `setPushToken` and `handleNotificationOpened`. How
each library connects, how a notification is shown while the app is in the foreground, and who asks
for permission is that library's design, documented with it. What it reports is this contract.

**While the app is open**, a Harkstar notification is shown as it would be in the background —
unless the app has switched `showForegroundNotifications` off, which it may do at any time (while a
chat or a checkout is on screen, say). One not shown is not opened, counted, or shown later. With the
app in the background the operating system shows notifications, and the switch has no effect.

A library that shows a notification itself, in the foreground, shows its image too, so that it
looks as Firebase shows it in the background — within the library's own limits on fetching it,
which its guide states (Android: https only, five seconds, a megabyte). On iOS, images in notifications need a notification service
extension; the iOS library ships one the app adds as a target.

## 9. Push tokens, and signing out

The server records a device only from an `identify`, and **a push token belongs to whichever device
reported it last**, by the event's time. So:

- **The token, or the installation id.** An app can register with Firebase by its installation id
  rather than an FCM token (`firebase_messaging_installation_id_enabled`,
  `FirebaseMessagingInstallationIdEnabled`); Firebase then refuses it a token. The library follows
  the app's Firebase: it registers the app, and once Firebase has registered it, the installation id
  is the `push_token` — never earlier, or a send to it fails and the server counts the device dead.
  Everything below holds for either, with one exception: **once Firebase has registered the app by
  its installation id, the id is reported even if unchanged — once a process.** The identify sent
  as the app starts carries the stored id before Firebase has registered it again, and an id that
  had died (FCM forgets an app unused for 270 days) may be checked by the server then and found
  dead still; the report after registering is how the server learns to ask again.
  (`installationIdRegistered(id)`, for an app or bridge that does Firebase's registration itself.)
- **When the token arrives or changes** — FCM issues it after start, and rotates it — the library
  stores it and sends an `identify` carrying `context.push_token`: for the signed-in user if there
  is one, otherwise signed out. A token the same as the stored one is not reported again.
- **A signed-out identify** is an `identify` with `anonymous_id` and no `user_id`. It records the
  device without linking it to anyone.
- **`reset()`**:
  1. sends what is queued first, in requests of its own — those events happened under the person
     who is leaving. If they cannot get through, `reset()` carries on: the events stay queued, still
     carrying that person's ids, and are sent when the server can be reached;
  2. clears the user id, the user hash and the active campaign;
  3. makes a new `anonymous_id` and a new session;
  4. sends a **signed-out identify under the new `anonymous_id`**, carrying the push token and the
     device's context.

  Steps 2–4 change the library's state **at once, before step 1 waits on the network**, and the
  sign-out's identify is marked to start a new request, so that whichever flush sends the leaving
  person's events — this one, or one already under way — sends them with nothing that came after. A call the
  app makes just after `reset()` — without waiting for it, which on every platform it may — runs
  against the signed-out state: a `track` there must not go out as the person who left. Step 1
  loses nothing by coming after: the queued events already carry the leaving person's ids. The same
  holds for `identify` with someone else's id (§7): the new person is signed in before anything is sent.

  Step 4 is what stops the previous person's notifications reaching this phone: the token moves to
  the new, unlinked device. Without it, they keep arriving. And the new id is what makes it work —
  a signed-out report for a device that still belongs to someone is ignored. Opted out, step 1 has
  nothing to send and step 4 is the unlink of §10.

Notifications go only to devices linked to a person. A device nobody has signed in on receives
none — including campaigns sent to everyone.

## 10. Storage and privacy

- **One store.** The anonymous id, user id, user hash, push token, session and queue live in one
  store, and are cleared together when the app is uninstalled. An anonymous id kept somewhere that
  survives a reinstall — the iOS Keychain, for instance — while the user id does not, leaves a device
  linked to a person nobody is signed in as.
- **Not backed up.** The store is excluded from device backups and restores: Android Auto Backup,
  and iCloud and device-to-device migration on iOS. Restored onto a second phone, two phones would
  share one device record and its push token would flip between them. In practice: on Android, a
  file under `noBackupFilesDir` — the library cannot rely on the app's backup rules; on iOS, a file
  marked `isExcludedFromBackup`, not `UserDefaults`, which cannot be excluded; and the React Native
  and Flutter libraries keep it in the native libraries' store, not `AsyncStorage` or
  `shared_preferences`, which are backed up.
- `optOut()` stops all sending, discards the queue, and persists the choice across launches.
  `optIn()` resumes, and sends the identify a start would, so the device's push registration is
  current again.
- **Opted out** means nothing is queued and nothing is sent: no event, no identify at start, no push
  token — with the one exception below. Calls still change the device's state — `identify` stores
  the user, a new token is stored, and `reset()` clears the user and hash and makes a new anonymous
  id and session (§9) — so the identify `optIn()` sends describes the device as the app last left it.
- **The one exception: a sign-out while opted out sends one unlink.** The server may still have the
  device linked to the person signing out, and goes on sending them notifications on a phone someone
  else may now use, until it hears otherwise. So, if the library has sent — queued for sending — a
  signed-in identify since the last sign-out, and knows a push token (or the installation id it
  registers by), a sign-out while opted out — `reset()`, or `identify` with someone else's id, which
  signs the first person out the same way (§7) — sends a **signed-out identify under the new
  `anonymous_id`** carrying
  nothing but `context.push_token` and `context.library`: no traits, no `user_id` or `user_hash`,
  no platform, app version, OS version, model, locale, timezone or session. It moves
  the token off the previous person's device (§9). With no token known, or nobody ever reported
  signed in — a device started with `startOptedOut` where the app signed someone in only while opted
  out — it sends nothing: the server has no link to undo.
  - It is held in the store until the server confirms it, and retried as any request is (§5),
    across launches; it is the only thing sent while opted out, on its own, and it is not subject
    to the 7-day rule — the server dates a report that old by when it arrived, which still moves
    the token.
  - At most one is held: a further sign-out replaces it with one under the newest anonymous id.
    `optOut()` again does not discard it. An `identify` with the same id as the signed-in person's
    is no sign-out, and sends nothing.
  - `optIn()` drops one still held: its identify, under the same anonymous id and with the push
    token, does the unlinking, and more. The person signed in while opted out is reported by it.
  - **A sign-out made while sending survives an `optOut()`.** If `optOut()` discards the queue while
    a sign-out's identify from such a device is still in it, undelivered, the library holds an unlink
    in its place: under that identify's anonymous id, with its push token and time. A sign-out
    already delivered leaves nothing to send.
- **`startOptedOut`**, for consent first: with no choice recorded, the library behaves as opted out
  from the first moment — before anything is queued or sent at the first start. The person's choice
  is recorded as made: `optIn()` records in, even when the library was already sending, and
  `optOut()` records out. A recorded choice wins over the setting at every later launch; the
  setting itself is never recorded as a choice, so an app that turns it off later starts sending
  for people who never chose. Opted out by the setting, a queue left from before is discarded.
- **Nothing is sent before the app could have decided.** A native library sends nothing while the
  app's launch is still running — on iOS, until `didFinishLaunching` has returned — so an `optOut()`
  made just after starting is heard first. The React Native and Flutter libraries start natively,
  before any JavaScript or Dart runs, which can call `optOut()` only after the start's identify has
  gone: there, `startOptedOut` is the way to send nothing before the person has chosen.
- The library collects only the context in §4.3. No advertising identifiers, no location.
- Anonymous ids are random per install and kept private: a `track` with no `user_id` is attributed
  by the device's anonymous id.

## 11. Testing

Every library passes the scenarios in [`../conformance/scenarios`](../conformance/scenarios)
against the fake server in [`../conformance/server`](../conformance/server), in CI. A scenario says
what the app calls, what the server answers, and what the library must send. See
[`../conformance/README.md`](../conformance/README.md).
