import {
  getMessaging,
  getToken,
  onMessage,
  onTokenRefresh,
} from '@react-native-firebase/messaging';
import { AppState, Platform } from 'react-native';
import { type DeeplinkHandler, Deeplinks } from './deeplinks';
import Native from './NativeHarkstar';
import { showAsForegroundMessage } from './showForeground';

export type { DeeplinkHandler } from './deeplinks';

/** Event properties and traits: what JSON can say. */
export type Properties = Record<string, unknown>;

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
    Native.track(event, properties);
  },

  /** Records a screen being shown. */
  screen(name: string, properties: Properties = {}): void {
    Native.screen(name, properties);
  },

  /** Says who is using the app: on sign-in, and at every launch while signed in. */
  identify(userId: string, traits: Properties = {}, userHash?: string): void {
    Native.identify(userId, traits, userHash ?? null);
  },

  /** On sign-out: the device is no one's until the next `identify`. */
  reset(): void {
    Native.reset();
  },

  /** Sends what is queued now. */
  flush(): void {
    Native.flush();
  },

  /** Stops collecting and sending, and remembers that across launches. */
  optOut(): void {
    Native.optOut();
  },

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

// The push token. React Native Firebase owns Firebase in a React Native app, so the token comes from
// it: on iOS the native library is built without Firebase, which cannot be shared; on Android the
// library fetches the token too, and this adds React Native Firebase's refreshes.
const messaging = getMessaging();
let warnedNoToken = false;

// Installation-id registration (React Native Firebase's `register`) turns Firebase's token off, and
// Harkstar sends to tokens: such an app cannot receive Harkstar's notifications yet.
function tokenApiDisabled(error: unknown): boolean {
  return (error as { code?: string } | null)?.code === 'messaging/token-api-disabled';
}
function warnNoToken(error: unknown): void {
  if (warnedNoToken) return;
  warnedNoToken = true;
  console.warn(`[Harkstar] Firebase issues no FCM token in this app, so Harkstar's notifications cannot reach it: ${String(error)}`);
}
function reportToken(attempt = 0): void {
  getToken(messaging)
    .then((token) => {
      if (token) Native.setPushToken(token);
    })
    .catch((error: unknown) => {
      if (tokenApiDisabled(error)) {
        warnNoToken(error);
        return;
      }
      // Usually no APNs token yet, early in a launch: tried again, a little later each time.
      if (attempt < 6) setTimeout(() => reportToken(attempt + 1), 1000 * 2 ** attempt);
    });
}
reportToken();
try {
  onTokenRefresh(messaging, (token) => Native.setPushToken(token));
} catch (error) {
  // Never thrown from an import: the app would not start.
  if (tokenApiDisabled(error)) warnNoToken(error);
  else console.warn(`[Harkstar] could not follow token refreshes: ${String(error)}`);
}
// As the native libraries do: the token is asked for again each time the app comes back.
AppState.addEventListener('change', (state) => {
  if (state === 'active') reportToken();
});

// Android: a notification arriving while the app is open reaches React Native Firebase's service, and
// then here; the library shows it, as its own service would have. iOS shows it natively.
if (Platform.OS === 'android') {
  onMessage(messaging, async (message) => showAsForegroundMessage(message));
}
