# Releasing

All four libraries are released together, at one version number: Android to Maven Central, iOS by
this repository's tag (Swift Package Manager), React Native to npm and Flutter to pub.dev.

Pushing a tag `vX.Y.Z` is what releases them. The tag releases iOS on the spot, and starts
[`.github/workflows/release.yml`](.github/workflows/release.yml), which publishes the other three.

**A version is released once.** Maven Central, npm and pub.dev never accept the same version twice,
and nothing published to them can be taken back. A fix after a release is always a new number.

## A release, step by step

From an up-to-date `main` with a clean working tree:

```sh
scripts/version.sh set 0.1.1     # writes the version everywhere it appears
```

Then:

1. Add a `## 0.1.1` entry at the top of [`CHANGELOG.md`](CHANGELOG.md) and of
   [`flutter/CHANGELOG.md`](flutter/CHANGELOG.md). `scripts/version.sh` checks both are there.
   If the release changes a library's public API — a new call, a renamed parameter, a new default —
   update that platform's **Library reference** page in the Harkstar repository
   (`web/src/site/docs/content/<platform>/reference.md`), then check every public name is on it,
   from the Harkstar repository's `web/` with this one checked out beside it:
   ```sh
   npm run check:reference
   ```
2. Commit, and push `main`.
3. Run the dry run. It runs every check and every registry's own dry run, and uploads nothing:
   ```sh
   scripts/release.sh
   ```
4. Run the release. It runs the checks again, then creates the signed tag and pushes it:
   ```sh
   RELEASE_CONFIRM=0.1.1 scripts/release.sh --tag
   ```
   The version is typed out on purpose. The tag is public, and iOS released, as soon as it is pushed.
5. On GitHub, open **Actions → Release**. The `verify` job runs the checks a third time. Each
   publishing job then waits for approval (**Review deployments → `release` → Approve and deploy**):
   1. **maven:** uploads and signs, then waits until apps can download it. That usually takes 10–30
      minutes, and at most 90.
   2. **npm** and **pub:** they start once maven is green, because both bridges depend on the
      Android library at the same version.
6. Check each registry:
   - Android: `https://repo1.maven.org/maven2/com/harkstar/harkstar/0.1.1/` lists the files.
   - npm: `npm view @harkstar/react-native dist-tags` shows `latest: '0.1.1'`.
   - pub.dev: `https://pub.dev/packages/harkstar_flutter` shows 0.1.1.
   - iOS: adding the package at 0.1.1 in Xcode resolves.
7. In the server repository, update the version the site's guides name
   (`web/src/site/docs/content/`), and deploy the site.

A pre-release, such as `1.0.0-rc.1`, goes to npm under `next`, never `latest`.

## If something fails

**Re-run, don't re-tag.** Each publishing job first asks its registry whether the version is
already there, and skips if it is. So **Re-run failed jobs** finishes a release that stopped
part-way, without publishing anything twice.

**The tag may be moved only if nothing was published.** That means `verify` failed, or no
publishing job ran. Fix it on `main`, then:

```sh
git push origin main
git push origin :refs/tags/v0.1.1     # delete the tag on GitHub
git tag -d v0.1.1                     # and here
RELEASE_CONFIRM=0.1.1 scripts/release.sh --tag
```

Anyone who resolved the Swift package in between has to resolve it again. Once any registry has
the version, release the fix as the next number instead.

What 0.1.0's release ran into (2026-12-02), and what was done:

| Symptom | Cause | Fix |
|---|---|---|
| `verify` cancelled after 15 minutes, "not acquired by Runner" | macOS runners short of capacity | The release runs on Linux now |
| `verify` failed with every test passing | Node 22 prints its test summary as TAP (`# pass 28`) outside a terminal | `release.sh` reads both formats |
| `verify` failed: "1 checked-in file is modified in git" | The newest Flutter rewrote `analysis_options.yaml` during the checks | The release pins the Flutter it was checked with, in `release.yml` |
| A publishing job failed the moment it appeared for approval | The environment's `v*` rule was a branch rule | It must be a **Tag** rule |
| GitHub showed the tag as Unverified | The tag was not signed | `release.sh` signs it (`git tag -s`) |
| `npm install` got an empty package | Trusted publishing was set up before the package existed, and npm published a placeholder, `0.0.0-stage`, as `latest` | `npm dist-tag add @harkstar/react-native@0.1.0 latest`, and the placeholder deprecated |

When a pub.dev dry run fails, `release.sh` prints what changed in the working tree, so a tool that
rewrote a file says which one.

## Tags, in plain git

`release.sh --tag` does this for you. For reference:

| Command | What it does |
|---|---|
| `git tag -s v0.1.1 -m "Harkstar 0.1.1"` | Creates a signed tag on the current commit. `-s` signs it with the key in `user.signingkey`. |
| `git push origin v0.1.1` | Pushes that one tag. A normal `git push` does not send tags. |
| `git tag` | Lists the tags here. |
| `git ls-remote --tags origin` | Lists the tags on GitHub. |
| `git show v0.1.1` | Shows a tag and its commit. |
| `git push origin :refs/tags/v0.1.1` | Deletes a tag on GitHub. |
| `git tag -d v0.1.1` | Deletes a tag here. |

Never use `git push --tags`. It pushes every tag you have locally, and any `v*` among them starts a
release.

## The setup, done once (2026-12-02)

This is a record of the setup, for when a piece of it has to be renewed or moved.

- **GitHub:** the `release` environment, under **Settings → Environments**.
  - Its required reviewer is the owner, with "Prevent self-review" off.
  - It has a **Tag** rule, `v*`.
  - Its secrets are `MAVEN_CENTRAL_USERNAME` and `MAVEN_CENTRAL_PASSWORD` (a Central Portal user
    token, not the login), `SIGNING_KEY` (the armoured private key) and `SIGNING_KEY_PASSWORD`.
- **Maven Central:** the `com.harkstar` namespace, verified by a DNS TXT record on harkstar.com.
- **Signing key:** `Rabbi Hossain <rabbi@harkstar.com>`, RSA 4096, fingerprint
  `DCEF FB3F 5F64 C17F 38AC D2E2 FFBD 4B9F 7482 3358`.
  - It is on keys.openpgp.org.
  - It expires 2035-12-01. To extend it: `gpg --quick-set-expire <fingerprint> 3y`, re-upload it,
    and update `SIGNING_KEY`.
  - Its backup and revocation certificate are in Bitwarden.
- **npm:** `@harkstar/react-native` publishes by trusted publishing, so there is no token.
  - The trusted publisher is GitHub Actions: `HarkstarHQ/HarkstarSDK`, `release.yml`, environment
    `release`, with **Allow npm publish** on.
  - Publishing access is "require two-factor authentication and disallow tokens".
  - The workflow's npm job needs `id-token: write` and npm 11.5.1 or later.
- **pub.dev:** `harkstar_flutter` belongs to the verified publisher `harkstar.com`.
  - Automated publishing is on: `HarkstarHQ/HarkstarSDK`, tag pattern `v{{version}}`, push events
    on, environment `release`.
- **The first versions** on npm and pub.dev were published by hand from the tag. Neither registry
  lets CI create a package. Every version since is published by the workflow.
