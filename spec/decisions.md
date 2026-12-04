# Decisions

The [contract](contract.md) states what every library does. Most of it follows from what the server
requires. These parts do not — they are choices, made once here so that five libraries make them
the same way. Each says what was chosen, why, and what changing it would cost.

## How long a campaign stays attached to what the person does next

**Chosen:** from the moment a notification is opened until the session ends (30 minutes or more in
the background), another campaign's notification is opened, or `reset()`.

**Why:** the server counts a campaign's conversions as the events carrying its tag within the
project's attribution window — 7 days by default, configurable per project, and unknown to the
app. The app has to pick its own rule. The session is what a person means by "I tapped the
notification and then bought it". A longer rule credits the campaign with purchases made days later
for other reasons; the per-campaign holdout lift, which compares people who received it with people
held back over the whole window, measures those without any tag.

**Changing it:** a fixed duration (say 24 hours) is one constant in every library.

## Whether old events are sent or dropped

**Chosen:** events are kept and sent for up to 7 days; older ones are dropped.

**Why:** a phone offline for two days should not lose two days of what its user did. Two costs of
sending late are accepted:

- the server discards a repeated `message_id` only within 24 hours, so an event whose first send
  got through but whose answer was lost, and which is retried more than 24 hours later, is stored
  twice — rare, because it needs a lost answer followed by a day offline;
- the server replaces a timestamp more than 24 hours away from its own clock with the time it
  arrived, keeping the original in `context.$original_timestamp` and marking the event
  `context.$clock_skew_clamped`.

**Changing it:** a shorter limit trades lost events for fewer edge cases.

## Batching

**Chosen:** flush at 20 events or every 10 seconds, at most 100 events a request, at most 10,000
queued.

**Why:** a phone pays for every radio wake-up, so sending each event alone drains the battery; but
a dashboard nobody sees update feels broken, and 10 seconds is short enough to watch the
event debugger fill while testing. 100 a request keeps a retry on a poor connection cheap. 10,000
covers days offline for an ordinary app without letting a runaway loop fill the disk.

## Backoff

**Chosen:** 1 second, doubling to 5 minutes, ±20% jitter. `Retry-After`, when present, is a minimum:
the library waits that long plus up to 20% more, and never more than an hour.

**Why:** the server says how long to wait when it is rate limiting or shedding load, and thousands of
phones retrying in step after an outage is what jitter prevents — including phones that were all
told the same `Retry-After`. The hour cap keeps a mistaken or hostile answer from parking a device's
events for days.

## When sending stops altogether

**Chosen:** a 401 or 403 stops sending until the app restarts, keeping the queue; a 402 waits an
hour. Neither is remembered across a restart: a relaunch tries once more.

**Why:** a revoked key or a suspended project will not fix itself within a session, and retrying
would only add load. Keeping the queue means that if the key was rotated and the app updated, or the
account was settled, nothing is lost.

## What `platform` says

**Chosen:** the operating system — `ios`, `android` or `web` — whichever library sent it. Which
library is in `context.library`.

**Why:** campaigns and segments ask "people on iOS", not "people whose app is written in Flutter".
The framework is for debugging, so it goes where debugging looks.

## Sessions

**Chosen:** a new session after 30 minutes in the background, on first launch and on `reset()`.

**Why:** 30 minutes is what most analytics products use, so session counts can be compared with
what a customer already knows.

## A secret key in an app

**Chosen:** a library refuses to start with a key that begins `sk_`.

**Why:** anyone can unpack an app and read its key, and a secret key can be granted the power to
send notifications to every user a customer has. The server cannot tell an app's request from a
server's, so this is the one place to stop it.

## Identifying someone else without signing out

**Chosen:** `identify` with a different user id resets first — new anonymous id, new session, the
token moved — and then identifies.

**Why:** the server links an anonymous id to whoever identified on it last, and reads that link to
attribute the device's anonymous events. Re-identifying the same anonymous id as someone else would
move everything the first person did before signing in over to the second. An app that forgets to
call `reset()` on logout should not cost its first user their history.

## Event names starting with `$`

**Chosen:** a `track` or `screen` from the app with a `$` name is dropped and logged.

**Why:** the server gives those names meaning — `$notification_opened` counts as an open — and
refuses two of them outright. An app sending one by hand would either be refused or inflate the open
rate. The library is the only sender.

## Turning sending back on

**Chosen:** `optIn()` sends the identify a start would.

**Why:** while opted out nothing reaches the server, including a new push token — but for the unlink
a `reset()` sends (below). Reporting the device the moment consent returns means its notifications
work again without waiting for the next launch.

## Starting opted out

**Chosen:** a `startOptedOut` setting, off by default. On, the library behaves as opted out until the
person makes a choice; the choice is stored as in or out, and the setting decides only while there is
none.

**Why:** in a consent-first jurisdiction nothing may leave the device before the person agrees, and
calling `optOut()` after starting is too late — on React Native and Flutter always, since the library
starts before the app's code runs. The setting is not stored as a choice so that it stays the app's
to change: an app that drops it in an update starts sending for people who never chose, and one
that adds it stops sending for them, while a person who said yes or no keeps their answer. A recorded
opt-in is kept even when it changed nothing, so turning the setting on later does not silence
someone who already agreed.

## Signing out while opted out

**Chosen:** a sign-out while opted out — `reset()`, or `identify()` with someone else's id —
changes the state as it always does — no user, no hash, a new anonymous id and session — and sends
exactly one message: a signed-out identify under the new anonymous id carrying only the push token
and the library. It is sent only if a signed-in identify has been queued since the last sign-out and
a push token is known. It is held in the store and retried until the server confirms it; a later
sign-out replaces it, `optOut()` leaves it, and `optIn()` drops it, since the identify `optIn()`
sends does the same and more. And when `optOut()` discards a sign-out's identify that was queued
while sending but not yet delivered, from such a device, the same unlink is held in its place, under
that identify's anonymous id, with its token and time. It is the one exception to "nothing is sent
while opted out".

**Why:** a sign-out must stop the previous person's notifications on a shared phone. The server
unlinks a device only through a signed-out identify under a **new** anonymous id carrying the push
token — that takes the token off the previous person's device record; one under the old id, still
linked, is ignored. Until it is sent the server keeps the device as the previous person's, and their
campaign notifications go on arriving for whoever holds the phone now — which waiting for an
`optIn()` that may never come would allow indefinitely. The message carries no personal data beyond
the push token unlinking needs: no traits, no device details — not even the platform — no session,
no events; the library's name and version are there so a bug can be traced to a release. Nothing is
sent when nobody was ever reported signed in — a device started opted out on which the app signed
someone in only while opted out — because the server holds no link to undo, and sending would report
a push token from a person who never consented. A signed-in `identify` queued but never delivered still
counts: the library cannot tell cheaply, and an unlink with nothing to unlink is harmless.

The switch to someone else uses the new anonymous id §7 already gives it, and has to: the server
ignores a signed-out report under an id still linked to someone, and the old id is linked to the
person leaving. Under the fresh id the report moves the token, and the `optIn()` identify that later
names the new person links that same id to them. A sign-out discarded by `optOut()` keeps its own
anonymous id and time for the same reasons: the id is fresh, and the time is the sign-out's, after
the leaving person's last report.

## Known limitation: two token reports dated the same instant

The server orders push-token reports by the event's time, capped at when it arrived. Two reports of
one token from different anonymous ids, dated the same instant, are decided by the order the server
happens to process them. That needs the same timestamp on a sign-in and the following sign-out:
a phone clock running far ahead (both capped to the moment the batch arrived), or both events over a
day old (both moved to the moment they arrived). Libraries make it rarer by flushing before
`reset()`; closing it entirely would need the server to break ties by order within a request.

## Deeplinks the app routes itself

**Chosen:** every library has an `onDeeplink` handler. Set, it receives the link and the library
opens nothing; unset, the library opens the link within the app.

**Why:** in React Native and Flutter a link opened by the native layer arrives as a fresh URL to the
whole app — at best a second navigation, at worst a cold restart that loses where the person was.
Their routers need the link handed to them. A native app with simple links needs nothing, so opening
the link stays the default.

**Changing it:** making the handler required would remove the default; every app would write it.

**In React Native and Flutter** (decided 2026-11-27, building the React Native library): the library
never opens a link. The native layer holds every link, with no time limit, until the app's handler
asks for it; from then on each goes straight to the handler. The handler is the only way a link
reaches the app.

**Why:** the tap that launched the app arrives before any JavaScript or Dart runs, so "unset" cannot
be told apart from "not set yet". Opening it natively would race the router's own start — the link
lost, or followed twice — and a time limit after which the library opens it anyway would misfire on a
slow start. Held, the link that brought the person in reaches the router whenever it mounts.

**Changing it:** offering "the library opens it" here would need a setting read at native start —
the Expo config plugin's — and a proof that a link opened natively during launch reaches the
framework's own link handling (`Linking.getInitialURL()`, say) on both platforms.

## React Native on Android: one line in MainActivity

**Chosen** (2026-11-28, found by real pushes): the app's `MainActivity.onNewIntent` calls
`HarkstarReactNative.onNewIntent(this, intent)` — the activity too, since 2026-11-28 (below: who sent a
tap). The Expo config plugin adds it, and adds `this` to a line from before; an app without Expo adds
it by hand.

**Why:** a tap on a notification Firebase showed while the app was in the background brings the app
back through `onNewIntent` — whether it was still running, or killed by Android with its screen kept
in recents, when Android makes the screen again with the intent it first had and hands the tap over
before JavaScript has loaded. React Native's `ReactActivity` passes that intent to React Native and
not to `super`, so the library's listener never hears it, and React Native drops it while it has no
JavaScript running. Nothing inside React Native — a module, an activity listener — exists yet at that
moment. `MainActivity` is the one place every such tap passes through. Calling `setIntent` there
instead would also do, but changes what `getIntent()` returns to the rest of the app.

**Changing it:** needs React Native to pass `onNewIntent` on to `super`, or to hold the intents it
receives before JavaScript runs. The plugin refuses a `MainActivity` it cannot edit safely rather than
skipping it, since a skip brings the uncounted taps back with nothing to say so.

## Which notifications are Harkstar's

**Chosen** (2026-11-27): the server marks every message it sends, `harkstar: "1"` in its data. A
library that shares Firebase with the app's own messages — React Native's, Flutter's — acts only on
marked ones: their display while the app is open, their taps, their deeplinks. A native library,
which is the app's Firebase handling, acts on every Firebase notification, as before.

**Why:** in React Native, React Native Firebase stays the app's channel for its own messages, and
the library sees them all. Without a mark it would show the app's own notifications while the app is
open — twice, for an app that shows its own — and route their links. `campaign_id` cannot be the
mark: one-off sends carry none.

**Changing it:** a message from a server before the mark is the app's, to such a library: it is not
shown while the app is open, counted or routed. Removing the mark would need another way to tell.

## Notifications while the app is open

**Chosen:** shown by default, as in the background; the app can switch that off and on at any time.

**Why:** a notification that vanishes because the app happened to be open looks like a failure. But
a person reading a chat or paying does not want a banner over it, and turning push handling off
altogether to hide one would lose the opens. A switch the app flips around those screens is the
smallest thing that covers it.

**On iOS, in React Native** (found 2026-11-27): the notification delegates after the library's are
React Native Firebase's and `expo-notifications'`, and both answer "show nothing" unless the app's
JavaScript configures them — so "shown by default" would quietly not hold. There the library's own
answer stands for Harkstar's notifications (the switch, as everywhere); those delegates still hear
each one arrive. In a native app the app's own delegate decides, as before.

## Flutter: the iOS library inside the package, under its own name

**Chosen** (2026-11-28): the Flutter package is `harkstar_flutter`, and on iOS it compiles the iOS
library's sources (copied in) into its own one module, with Firebase from FlutterFire's — the same
files through Swift Package Manager and CocoaPods. It starts the library as launch finishes, from a
small Objective-C observer, not from Flutter's plugin registration.

**Why:**
- **The name.** A Flutter plugin's Swift module carries its pub name. Named `harkstar`, the app built
  a module `harkstar` beside the iOS library's `Harkstar`, and on macOS's case-insensitive disk the
  build failed (the spike, 2026-11-28). The owner chose `harkstar_flutter`.
- **Inside, not beside.** Depending on the iOS library's own Swift package would tie each package
  release to a tag of this repository and work for Swift Package Manager only; copied sources serve
  CocoaPods too, as React Native's pod does. Unlike React Native's, the module links Firebase:
  FlutterFire's Swift package and pods share it (checked in the spike), so the library takes the
  push token and registers by installation id itself, as in a native app.
- **The start.** In an app with scenes — Flutter 3.44's template is one — Flutter registers plugins
  only after launch has finished, too late for the delegate the tap that launched the app is handed
  to. An observer of the launch notice, registered as the package loads, starts the library during
  launch, as React Native's does.

**On Android** the package is as React Native's: the library's messaging service removed (FlutterFire's
and the library's tie for Firebase's messages), the token fetched natively and handed over from Dart,
but notifications that arrive while the app is open are heard natively, from Firebase's message
broadcast — every receiver gets it, as FlutterFire's own does — not from Dart's `onMessage`, which
needed Dart wired after Firebase was set up and is handed to every engine listening, a background
handler's too (review, 2026-11-28). Taps that bring the app back need no line in `MainActivity`,
unlike React Native's: the plugin hears the activity's new intents and hands them to the library.
Not left to the activity: `FlutterActivity` keeps a new intent from `getIntent()`, and FlutterFire
sets it only for a message it has in its own store — a tap on a Firebase notification it does not
know went uncounted (found by the check, 2026-11-28). A notification the library showed itself is
counted through its own activity either way.

## Who sent a tap that brings the app back

**Chosen** (2026-11-28): on Android 15 and later, a notification tap handed to an activity in
`onNewIntent` counts only if the app itself sent the intent. The library asks the activity
(`getCurrentCaller()`), which Android answers only inside `onNewIntent` — so every way a new intent
reaches the library carries the activity: its own listener on a `ComponentActivity`,
`Harkstar.handleNewIntent(activity, intent)`, React Native's `HarkstarReactNative.onNewIntent(activity,
intent)`, and Flutter's plugin, which hears the activity's new intents itself. A tap refused there is
remembered, so it is not counted when the same intent is the activity's own as it resumes (set by the
app, or by FlutterFire). Below Android 15 nothing changes.

**Why:** any app on the phone can bring another to the front with a notification's extras, and an
open counted from them is a lie in the campaign's results. Measured on Android 17: a tap on a
notification Firebase showed, and on one the library showed, is sent as the app (its uid); one sent
with `adb shell am start` — standing in for another app — as no one (uid −1). So the rule drops no
real tap. A launch was already checked the same way from Android 14 (`launchedFromUid`).

**The gap, decided by the owner:** a plain `android.app.Activity` that only calls `setIntent` in
`onNewIntent` has its taps noticed as it resumes, where Android no longer says who sent them. They are
counted, not dropped — losing every such app's real taps would be worse than an inflated count, and
nothing is sent or leaked by one. Its guide says how to be checked: `handleNewIntent` from
`onNewIntent`.

## `anonymousId` is asynchronous

The anonymous id lives in the library's store, which is read off the main thread when the library
starts, and it changes at `reset()`, which is applied in order with every other call. A synchronous
property could answer before the store is read, or answer the old id just after a `reset()` the app
has already made. Asking in order, like every other call, cannot. The cost is a callback, a promise
or a future where an app might have wanted a plain value; apps ask for it once per sign-in or
sign-out, to send it to their own server, never in a hot path (added for 0.2.0, with guest campaigns
on the server: ADR-0039 in the Harkstar repository).
