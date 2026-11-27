import { type ForegroundMessage, notificationToShow } from './foreground';
import Native from './NativeHarkstar';

/**
 * Android: shows a message React Native Firebase delivered while the app is open, as the library's
 * own messaging service would have — what `onMessage` runs (index.ts). Also imported by the
 * repository's sample, whose checks cannot make Firebase send a message; not the library's API, and
 * not exported from the package's entry.
 */
export function showAsForegroundMessage(message: ForegroundMessage): void {
  const notification = notificationToShow(message);
  if (notification) Native.showNotification({ ...notification });
}
