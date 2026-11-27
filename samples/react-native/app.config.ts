/// <reference types="node" />
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import type { ConfigContext, ExpoConfig } from 'expo/config';

/**
 * The React Native sample. Against the conformance fake server on this Mac by default
 * (`node conformance/server/server.mjs --port 4747`); against a real Harkstar when
 * `harkstar.local.json` here says so — ignored by git, like the Firebase files:
 *
 *   { "apiKey": "pk_live_…", "endpoint": "https://ingest…", "bundleId": "com.example.app", "appleTeamId": "ABCDE12345" }
 *
 * HARKSTAR_FAKE_SERVER=1 keeps to the fake server even then — scripts/check-react-native.sh sets it.
 */
interface Local {
  apiKey?: string;
  endpoint?: string;
  bundleId?: string;
  appleTeamId?: string;
}

const localFile = path.join(__dirname, 'harkstar.local.json');
const local: Local = fs.existsSync(localFile) ? JSON.parse(fs.readFileSync(localFile, 'utf8')) : {};
const fake = process.env.HARKSTAR_FAKE_SERVER === '1' || !local.endpoint;
const bundleId = local.bundleId ?? 'com.harkstar.sample';

export default ({ config }: ConfigContext): ExpoConfig => ({
  ...config,
  name: 'Harkstar RN',
  slug: 'harkstar-sample-react-native',
  version: '1.0.0',
  orientation: 'portrait',
  icon: './assets/icon.png',
  // Deeplinks like harkstarrn://promo, which the sample's router — Harkstar.onDeeplink — takes. Not
  // the iOS sample's scheme: iOS gives a scheme to one app, and both may be on one Simulator.
  scheme: 'harkstarrn',
  ios: {
    bundleIdentifier: bundleId,
    appleTeamId: local.appleTeamId,
    googleServicesFile: './GoogleService-Info.plist',
  },
  android: {
    package: bundleId,
    googleServicesFile: './google-services.json',
  },
  plugins: [
    '@react-native-firebase/app',
    '@react-native-firebase/messaging',
    [
      'expo-build-properties',
      {
        // React Native Firebase brings Firebase through Swift Package Manager, which needs these.
        ios: { useFrameworks: 'dynamic' },
        // The Android library, until its first release: `./gradlew publishToMavenLocal` in kotlin/.
        android: { extraMavenRepos: [`file://${os.homedir()}/.m2/repository`] },
      },
    ],
    // Beside Harkstar, as in many Expo apps: its notification delegate and messaging service too.
    'expo-notifications',
    // Before Harkstar's: Expo applies the plugins' changes last first, so this one's comes after.
    ...(fake ? ['./plugins/withFakeServerOnAndroid'] : []),
    [
      '@harkstar/react-native',
      {
        apiKey: fake ? 'pk_live_sample' : local.apiKey,
        endpoint: fake ? 'http://localhost:4747' : local.endpoint,
        debug: true,
        flushInterval: 2,
      },
    ],
  ],
});
