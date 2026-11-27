// The Android emulator reaches this Mac at 10.0.2.2, not localhost: the fake server's address there.
const { AndroidConfig, withAndroidManifest } = require('expo/config-plugins');

module.exports = (config) =>
  withAndroidManifest(config, (config) => {
    const application = AndroidConfig.Manifest.getMainApplicationOrThrow(config.modResults);
    AndroidConfig.Manifest.addMetaDataItemToMainApplication(application, 'com.harkstar.sdk.ENDPOINT', 'http://10.0.2.2:4747');
    // Plain http to the fake server.
    application.$['android:usesCleartextTraffic'] = 'true';
    return config;
  });
