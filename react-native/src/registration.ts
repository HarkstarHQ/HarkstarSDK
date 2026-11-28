/**
 * Registering with Firebase by installation id, and reporting the id once Firebase has registered
 * it. Kept apart from React Native Firebase so it can be tested: what it needs is passed in.
 *
 * - `start` registers unless registered already, or under way. It needs the APNs token on iOS:
 *   until there is one it fails, and is tried again a little later each time — and `start` is
 *   called again whenever the app comes back.
 * - A `register()` that never settles would leave it under way for good: after a minute it no longer
 *   counts as under way, and the next `start` begins afresh. Attempts left over from before are
 *   dropped (second review, 2026-11-28).
 * - `registered` is Firebase's notice that it has registered the app, with the id: reported every
 *   time — the native library reports it once a process even when unchanged, and drops the rest.
 */
export interface RegistrationDeps {
  register: () => Promise<unknown>;
  report: (installationId: string) => void;
  schedule: (run: () => void, ms: number) => void;
}

export interface Registration {
  start: () => void;
  registered: (installationId: string | null | undefined) => void;
}

const retries = 6;
const watchdogMs = 60_000;

export function installationIdRegistration({ register, report, schedule }: RegistrationDeps): Registration {
  let done = false;
  let underWay = false;
  let generation = 0;

  const attempt = (n: number, mine: number): void => {
    if (mine !== generation || done) return;
    register().then(
      () => {
        if (mine === generation) underWay = false;
      },
      () => {
        if (mine !== generation) return;
        if (n < retries) schedule(() => attempt(n + 1, mine), 1000 * 2 ** n);
        else underWay = false;
      },
    );
  };

  return {
    start: () => {
      if (done || underWay) return;
      underWay = true;
      const mine = ++generation;
      schedule(() => {
        if (mine === generation) underWay = false;
      }, watchdogMs);
      attempt(0, mine);
    },
    registered: (installationId) => {
      if (!installationId) return;
      done = true;
      underWay = false;
      report(installationId);
    },
  };
}
