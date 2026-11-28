import assert from 'node:assert/strict';
import { test } from 'node:test';
import { installationIdRegistration } from '../src/registration.ts';

// A hand-run clock: `run(ms)` fires what is due, in order.
function harness(answers: Array<'ok' | 'fail' | 'hang'>) {
  let now = 0;
  const timers: Array<{ at: number; run: () => void }> = [];
  const reported: string[] = [];
  let calls = 0;
  const registration = installationIdRegistration({
    register: () => {
      const answer = answers[calls++] ?? 'hang';
      if (answer === 'ok') return Promise.resolve();
      if (answer === 'fail') return Promise.reject(new Error('no APNs token yet'));
      return new Promise(() => {});
    },
    report: (id) => reported.push(id),
    schedule: (run, ms) => timers.push({ at: now + ms, run }),
  });
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  const run = async (ms: number) => {
    const until = now + ms;
    for (;;) {
      await settle();
      timers.sort((a, b) => a.at - b.at);
      const next = timers[0];
      if (!next || next.at > until) break;
      timers.shift();
      now = next.at;
      next.run();
    }
    now = until;
    await settle();
  };
  return { registration, reported, run, calls: () => calls };
}

test('a failure is tried again, a little later each time, and stops after six retries', async () => {
  const h = harness(Array(10).fill('fail'));
  h.registration.start();
  await h.run(200_000);
  assert.equal(h.calls(), 7);
});

test('start while under way does nothing; once registered, nothing more is registered', async () => {
  const h = harness(['fail', 'ok', 'ok']);
  h.registration.start();
  h.registration.start();
  await h.run(0);
  assert.equal(h.calls(), 1);
  await h.run(1_000);
  assert.equal(h.calls(), 2);
  h.registration.registered('fid-22-characters-long');
  h.registration.start();
  await h.run(100_000);
  assert.equal(h.calls(), 2);
  assert.deepEqual(h.reported, ['fid-22-characters-long']);
});

test('a register that never settles stops counting as under way after a minute', async () => {
  const h = harness(['hang', 'ok']);
  h.registration.start();
  await h.run(59_000);
  h.registration.start();
  assert.equal(h.calls(), 1, 'still under way');
  await h.run(2_000);
  h.registration.start();
  await h.run(0);
  assert.equal(h.calls(), 2, 'begun afresh after the minute');
});

test("a superseded attempt's late retries are dropped", async () => {
  // Fails, then hangs past the minute; a new start begins; the old chain's retry must not run.
  const h = harness(['fail', 'hang', 'fail', 'ok']);
  h.registration.start();
  await h.run(1_000); // retry 1 (hangs)
  await h.run(60_000); // watchdog lets go
  h.registration.start(); // call 3, fails, retries in 1s as call 4
  await h.run(1_000);
  assert.equal(h.calls(), 4);
  await h.run(100_000);
  assert.equal(h.calls(), 4, 'nothing left over from the first start');
});

test('an empty id from Firebase is not reported, and does not count as registered', async () => {
  const h = harness(['ok', 'ok']);
  h.registration.registered('');
  h.registration.registered(null);
  assert.deepEqual(h.reported, []);
  h.registration.start();
  await h.run(0);
  assert.equal(h.calls(), 1);
});
