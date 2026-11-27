import assert from 'node:assert/strict';
import { test } from 'node:test';
import { notificationToShow } from '../src/foreground.ts';

test('a notification message becomes what the library shows, with its image and channel', () => {
  const shown = notificationToShow({
    messageId: '0:17%abc',
    data: { harkstar: '1', campaign_id: 'cmp_1', deeplink: 'app://promo', count: 3 as unknown as string },
    notification: {
      title: 'Sale',
      body: 'Today only',
      android: { imageUrl: 'https://img.example/a.jpg', channelId: 'promo', color: '#ff0000' },
    },
  });
  assert.deepEqual(shown, {
    messageId: '0:17%abc',
    title: 'Sale',
    body: 'Today only',
    data: { harkstar: '1', campaign_id: 'cmp_1', deeplink: 'app://promo' },
    imageUrl: 'https://img.example/a.jpg',
    channelId: 'promo',
    color: '#ff0000',
  });
});

test('a data-only message, or one without an id, shows nothing', () => {
  assert.equal(notificationToShow({ messageId: '1', data: { harkstar: '1' } }), null);
  assert.equal(notificationToShow({ data: { harkstar: '1' }, notification: { title: 'x' } }), null);
});

test("the app's own messages — not marked as Harkstar's — are left to the app", () => {
  assert.equal(notificationToShow({ messageId: '3', data: { deeplink: 'app://x' }, notification: { title: 'Yours' } }), null);
  assert.equal(notificationToShow({ messageId: '4', data: { harkstar: '0' }, notification: { title: 'Yours' } }), null);
});

test('missing parts are null, not undefined, for the native side', () => {
  const shown = notificationToShow({ messageId: '2', data: { harkstar: '1' }, notification: {} });
  assert.deepEqual(shown, {
    messageId: '2',
    title: null,
    body: null,
    data: { harkstar: '1' },
    imageUrl: null,
    channelId: null,
    color: null,
  });
});
