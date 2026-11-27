/** The parts of React Native Firebase's `RemoteMessage` read here. */
export interface ForegroundMessage {
  messageId?: string;
  data?: Record<string, unknown>;
  notification?: {
    title?: string;
    body?: string;
    android?: { imageUrl?: string; channelId?: string; color?: string };
  };
}

/** What the Android library's `showNotification` takes. */
export interface NotificationToShow {
  messageId: string;
  title: string | null;
  body: string | null;
  data: Record<string, string>;
  imageUrl: string | null;
  channelId: string | null;
  color: string | null;
}

/**
 * On Android, a notification that arrives while the app is open reaches React Native Firebase's
 * messaging service, not the library's — Android delivers to one — and then JavaScript, through
 * `onMessage`. This says what the library should show for it: only a message the server marked as
 * Harkstar's (`harkstar: "1"`) — the app's own are the app's to show or not — and nothing for a
 * data-only one, as the library's own service shows none either.
 */
export function notificationToShow(message: ForegroundMessage): NotificationToShow | null {
  const notification = message.notification;
  if (!notification || !message.messageId || message.data?.harkstar !== '1') return null;
  const data: Record<string, string> = {};
  for (const [key, value] of Object.entries(message.data ?? {})) {
    // FCM's data map is strings on the wire; anything else came from elsewhere.
    if (typeof value === 'string') data[key] = value;
  }
  return {
    messageId: message.messageId,
    title: notification.title ?? null,
    body: notification.body ?? null,
    data,
    imageUrl: notification.android?.imageUrl ?? null,
    channelId: notification.android?.channelId ?? null,
    color: notification.android?.color ?? null,
  };
}
