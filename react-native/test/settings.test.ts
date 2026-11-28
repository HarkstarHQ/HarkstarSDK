import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createRequire } from 'node:module';

const { SETTINGS, check } = createRequire(import.meta.url)('../plugin/settings.js');

test('startOptedOut is written where both native libraries read it', () => {
  assert.deepEqual(
    SETTINGS.find((setting: string[]) => setting[0] === 'startOptedOut'),
    ['startOptedOut', 'StartOptedOut', 'START_OPTED_OUT'],
  );
});

test('startOptedOut must be true or false, and is left out when unset', () => {
  assert.equal(check({ apiKey: 'pk_live_x', startOptedOut: true }).startOptedOut, true);
  assert.equal(check({ apiKey: 'pk_live_x', startOptedOut: null }).startOptedOut, undefined);
  assert.equal('startOptedOut' in check({ apiKey: 'pk_live_x' }), false);
  assert.throws(() => check({ apiKey: 'pk_live_x', startOptedOut: 'yes' }), /"startOptedOut" should be true or false/);
});

test('a secret key is refused at build time', () => {
  assert.throws(() => check({ apiKey: 'sk_live_x' }), /secret key/);
});
