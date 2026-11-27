import assert from 'node:assert/strict';
import { test } from 'node:test';
import { notificationToShow } from '../src/foreground.ts';

test('a notification message becomes what the library shows, with its image and channel', () => {
  const shown = notificationToShow({
    messageId: '0:17%abc',
    data: { campaign_id: 'cmp_1', deeplink: 'app://promo', count: 3 as unknown as string },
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
    data: { campaign_id: 'cmp_1', deeplink: 'app://promo' },
    imageUrl: 'https://img.example/a.jpg',
    channelId: 'promo',
    color: '#ff0000',
  });
});

test('a data-only message, or one without an id, shows nothing', () => {
  assert.equal(notificationToShow({ messageId: '1', data: { a: 'b' } }), null);
  assert.equal(notificationToShow({ notification: { title: 'x' } }), null);
});

test('missing parts are null, not undefined, for the native side', () => {
  const shown = notificationToShow({ messageId: '2', notification: {} });
  assert.deepEqual(shown, {
    messageId: '2',
    title: null,
    body: null,
    data: {},
    imageUrl: null,
    channelId: null,
    color: null,
  });
});
