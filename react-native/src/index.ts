import * as firebaseMessaging from '@react-native-firebase/messaging';
import {
  getMessaging,
  getToken,
  onMessage,
  onTokenRefresh,
} from '@react-native-firebase/messaging';
import { AppState, Platform } from 'react-native';
import { type DeeplinkHandler, Deeplinks } from './deeplinks';
import { type Properties, propertiesJson as json } from './json';
import Native from './NativeHarkstar';
import { showAsForegroundMessage } from './showForeground';
import { installationIdRegistration } from './registration';

export type { DeeplinkHandler } from './deeplinks';

export type { Properties } from './json';

const deeplinks = new Deeplinks();


/**
 * Harkstar for React Native: a bridge over the Android and iOS libraries, which do the work — the
 * queue, sending, sessions, notifications — and start natively, before JavaScript, from the settings
 * the Expo config plugin (or the app's Info.plist and AndroidManifest) gives them.
 *
 * Every call returns at once and never throws; a problem is logged by the native library.
 */
export const Harkstar = {
  /** The native libraries' version. */
  version: Native.libraryVersion(),

  /** Records an event: a purchase, a sign-up, anything. Names starting with `$` are the library's. */
  track(event: string, properties: Properties = {}): void {
    Native.track(event, json(properties));
  },

  /** Records a screen being shown. */
  screen(name: string, properties: Properties = {}): void {
    Native.screen(name, json(properties));
  },

  /** Says who is using the app: on sign-in, and at every launch while signed in. */
  identify(userId: string, traits: Properties = {}, userHash?: string): void {
    Native.identify(userId, json(traits), userHash ?? null);
  },

  /** On sign-out: the device is no one's until the next `identify`. */
  reset(): void {
    Native.reset();
  },

  /** Sends what is queued now. */
  flush(): void {
    Native.flush();
  },

  /**
   * This install's anonymous id — for your server to address the install while nobody is signed in
   * on it, a guest: mute its categories, send to it, export or erase what it did. Asked in order with
   * every other call, so right after `reset()` it is the new id. Nothing is sent: pass it to your own
   * server.
   */
  anonymousId(): Promise<string | null> {
    return Native.anonymousId();
  },

  /**
   * Stops collecting and sending, and remembers that across launches. The native library starts
   * before JavaScript runs, so to send nothing before the person has chosen, set the config plugin's
   * `startOptedOut` instead. One exception: a `reset()` while opted out sends one message carrying
   * only the push token, so the person signing out stops getting notifications on this device.
   */
  optOut(): void {
    Native.optOut();
  },

  /** Collects and sends again, and reports the device so its notifications work. Remembered across launches, over `startOptedOut`. */
  optIn(): void {
    Native.optIn();
  },

  /**
   * Whether a notification arriving while the app is open is shown; on by default. Switch it off on
   * the screens where a banner would be in the way — a chat, a checkout.
   */
  setShowForegroundNotifications(show: boolean): void {
    Native.setShowForegroundNotifications(show);
  },

  /**
   * Hands every tapped notification's deeplink to `handler` — your router — instead of the library
   * opening it. In React Native the library never opens a link itself: one from the tap that launched
   * the app arrives before any JavaScript runs, so it is held until a handler is added, and handed to
   * that one. Returns a function that removes the handler.
   */
  onDeeplink(handler: DeeplinkHandler): () => void {
    return deeplinks.add(handler);
  },
};

export default Harkstar;

// — wiring, once, when the package is first imported —

// Deeplinks: listen first, then take what native held, so none falls between the two.
Native.onDeeplink((url) => deeplinks.deliver(url));
for (const url of Native.takeDeeplinks()) deeplinks.deliver(url);

// The push token, and foreground messages, from React Native Firebase — which owns Firebase in a React
// Native app: on iOS the native library is built without Firebase, which cannot be shared; on Android
// the library fetches the token too, and this adds React Native Firebase's refreshes. Never thrown
// from an import: without Firebase set up the app should still start, and send its events.
try {
  wireFirebase();
} catch (error) {
  console.warn(`[Harkstar] React Native Firebase is not set up, so this app cannot receive Harkstar's notifications: ${String(error)}`);
}

// Installation-id registration — React Native Firebase 27 and later — looked up at run time: 26 has
// neither function, and is still supported.
type Registration = {
  register?: (messaging: unknown) => Promise<void>;
  onRegistered?: (messaging: unknown, next: (installationId: string) => void) => () => void;
};

function wireFirebase(): void {
  const messaging = getMessaging();
  let byInstallationId = false;
  // Registered by installation id: until then, tried again each time the app comes back — offline
  // at launch, or no APNs token yet, the first attempts can all fail.
  let registerAgain = (): void => {};

  // An app that registers with Firebase by its installation id (FirebaseMessagingInstallationIdEnabled,
  // firebase_messaging_installation_id_enabled) has no token: Firebase refuses the token calls, and
  // the installation id is reported in its place, once Firebase has registered it — reported earlier,
  // a send to it would fail and the server count the device dead.
  const tokenApiDisabled = (error: unknown): boolean =>
    (error as { code?: string } | null)?.code === 'messaging/token-api-disabled';
  const registerByInstallationId = (error: unknown): void => {
    if (byInstallationId) return;
    byInstallationId = true;
    const { register, onRegistered } = firebaseMessaging as unknown as Registration;
    if (typeof register !== 'function' || typeof onRegistered !== 'function') {
      console.warn(`[Harkstar] Firebase issues no FCM token in this app and this React Native Firebase cannot register by installation id, so Harkstar's notifications cannot reach it: ${String(error)}`);
      return;
    }
    const registration = installationIdRegistration({
      register: () => register(messaging),
      report: (installationId) => Native.installationIdRegistered(installationId),
      schedule: (run, ms) => {
        setTimeout(run, ms);
      },
    });
    onRegistered(messaging, registration.registered);
    registerAgain = registration.start;
    registration.start();
  };

  const reportToken = (attempt = 0): void => {
    if (byInstallationId) return;
    getToken(messaging)
      .then((token) => {
        if (token) Native.setPushToken(token);
      })
      .catch((error: unknown) => {
        if (tokenApiDisabled(error)) {
          registerByInstallationId(error);
          return;
        }
        // Usually no APNs token yet, early in a launch: tried again, a little later each time.
        if (attempt < 6) setTimeout(() => reportToken(attempt + 1), 1000 * 2 ** attempt);
      });
  };
  reportToken();
  try {
    onTokenRefresh(messaging, (token) => {
      if (!byInstallationId && token) Native.setPushToken(token);
    });
  } catch (error) {
    if (tokenApiDisabled(error)) registerByInstallationId(error);
    else console.warn(`[Harkstar] could not follow token refreshes: ${String(error)}`);
  }
  // As the native libraries do: the token is asked for again each time the app comes back.
  AppState.addEventListener('change', (state) => {
    if (state !== 'active') return;
    if (byInstallationId) registerAgain();
    else reportToken();
  });

  // Android: a notification arriving while the app is open reaches React Native Firebase's service,
  // and then here; the library shows it, if it is Harkstar's, as its own service would have. iOS
  // shows it natively.
  if (Platform.OS === 'android') {
    onMessage(messaging, async (message) => showAsForegroundMessage(message));
  }
}
