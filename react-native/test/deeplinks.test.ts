import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Deeplinks } from '../src/deeplinks.ts';

test('a link with no handler waits for the first one, and goes to it once', () => {
  const links = new Deeplinks();
  links.deliver('app://launch');
  const seen: string[] = [];
  links.add((url) => seen.push(url));
  assert.deepEqual(seen, ['app://launch']);
  assert.deepEqual(links.pending, []);
  const later: string[] = [];
  links.add((url) => later.push(url));
  assert.deepEqual(later, [], 'a second handler does not get a link the first already had');
});

test('every handler gets each link that arrives while it is set', () => {
  const links = new Deeplinks();
  const a: string[] = [];
  const b: string[] = [];
  links.add((url) => a.push(url));
  const removeB = links.add((url) => b.push(url));
  links.deliver('app://one');
  removeB();
  links.deliver('app://two');
  assert.deepEqual(a, ['app://one', 'app://two']);
  assert.deepEqual(b, ['app://one']);
});

test('after the last handler is removed, links wait again', () => {
  const links = new Deeplinks();
  const remove = links.add(() => {});
  remove();
  links.deliver('app://later');
  assert.deepEqual(links.pending, ['app://later']);
});

test('a handler that throws does not stop the others', () => {
  const links = new Deeplinks();
  const warn = console.warn;
  console.warn = () => {};
  try {
    const seen: string[] = [];
    links.add(() => {
      throw new Error('router not ready');
    });
    links.add((url) => seen.push(url));
    links.deliver('app://x');
    assert.deepEqual(seen, ['app://x']);
  } finally {
    console.warn = warn;
  }
});
