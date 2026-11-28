// The config plugin's options: checked at build time, and where each is written for the native
// libraries — Info.plist's `Harkstar` dictionary and AndroidManifest's `com.harkstar.sdk.*` metadata.
// Apart from the plugin, which needs Expo, so it can be tested without it.
const SETTINGS = [
  // [option, Info.plist key, AndroidManifest name]
  ['endpoint', 'Endpoint', 'ENDPOINT'],
  ['debug', 'Debug', 'DEBUG'],
  ['flushAt', 'FlushAt', 'FLUSH_AT'],
  ['flushInterval', 'FlushInterval', 'FLUSH_INTERVAL'],
  ['maxQueueSize', 'MaxQueueSize', 'MAX_QUEUE_SIZE'],
  ['requestTimeout', 'RequestTimeout', 'REQUEST_TIMEOUT'],
  ['startOptedOut', 'StartOptedOut', 'START_OPTED_OUT'],
];

// Each option as the native libraries read it — checked here, at build time, where a mistake is a
// clear error rather than a setting silently replaced by its default on the phone.
const INTEGERS = { flushAt: 1, flushInterval: 1, maxQueueSize: 1, requestTimeout: 1 };

function fail(message) {
  throw new Error(`@harkstar/react-native: ${message}`);
}

function check(props) {
  const apiKey = typeof props?.apiKey === 'string' ? props.apiKey.trim() : '';
  if (!apiKey) fail('the config plugin needs your publishable key: ["@harkstar/react-native", { "apiKey": "pk_live_…" }]');
  // Anyone can read a key out of an app: a secret key never goes in one.
  if (apiKey.startsWith('sk_')) fail('"apiKey" is a secret key (sk_…). An app takes a publishable key (pk_…).');
  if (!apiKey.startsWith('pk_')) fail('"apiKey" should be a publishable key, starting pk_ — copy it from your project\'s settings.');
  const checked = { ...props, apiKey };
  // Unset — undefined or null, as an app.config.js with an unset variable gives — is the default.
  for (const key of Object.keys(checked)) if (checked[key] === null) delete checked[key];
  if (checked.endpoint !== undefined) {
    if (typeof checked.endpoint !== 'string' || !/^https?:\/\/\S+$/.test(checked.endpoint.trim())) {
      fail(`"endpoint" should be an http(s) address, like https://ingest.harkstar.com — not ${JSON.stringify(checked.endpoint)}.`);
    }
    checked.endpoint = checked.endpoint.trim();
  }
  for (const key of ['debug', 'startOptedOut']) {
    if (checked[key] !== undefined && typeof checked[key] !== 'boolean') fail(`"${key}" should be true or false.`);
  }
  for (const [key, least] of Object.entries(INTEGERS)) {
    const value = checked[key];
    if (value !== undefined && !(Number.isInteger(value) && value >= least)) {
      fail(`"${key}" should be a whole number, at least ${least} — not ${JSON.stringify(value)}.`);
    }
  }
  if (checked.notificationServiceExtension !== undefined && typeof checked.notificationServiceExtension !== 'boolean') {
    fail('"notificationServiceExtension" should be true or false.');
  }
  return checked;
}

module.exports = { SETTINGS, check };
