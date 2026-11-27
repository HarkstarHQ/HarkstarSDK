import assert from 'node:assert/strict';
import { test } from 'node:test';
import { propertiesJson } from '../src/json.ts';

test('nulls, integers and decimals are written as they are', () => {
  assert.equal(propertiesJson({ plan: null, amount: 12, ratio: 12.5, ok: true }), '{"plan":null,"amount":12,"ratio":12.5,"ok":true}');
});

test('half an emoji — text cut mid-character — becomes U+FFFD, not an escape iOS refuses', () => {
  const cut = '😀😀'.slice(0, 3); // one whole emoji, then half of one
  const json = propertiesJson({ title: cut, nested: { also: '\udc00x' } });
  assert.doesNotMatch(json, /\\ud[89a-f]/i);
  assert.deepEqual(JSON.parse(json), { title: '😀�', nested: { also: '�x' } });
});

test('what JSON cannot say leaves the properties out, with a warning', () => {
  const warn = console.warn;
  console.warn = () => {};
  try {
    const cyclic: Record<string, unknown> = {};
    cyclic.self = cyclic;
    assert.equal(propertiesJson(cyclic), '{}');
    assert.equal(propertiesJson({ big: 10n }), '{}');
  } finally {
    console.warn = warn;
  }
});

test('nothing is no properties', () => {
  assert.equal(propertiesJson(undefined), '{}');
});
