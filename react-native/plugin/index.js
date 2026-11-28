// The Expo config plugin: writes Harkstar's settings where the native libraries read them as the app
// starts — Info.plist's `Harkstar` dictionary and AndroidManifest's `com.harkstar.sdk.*` metadata — so
// the library starts before JavaScript, with no native code in the app. On Android it also adds one
// line to MainActivity's onNewIntent, which React Native's activity otherwise keeps to itself: the
// tap on a notification that brings the app back arrives there.
//
//   "plugins": [["@harkstar/react-native", { "apiKey": "pk_live_…" }]]
//
// Options: apiKey (required, a publishable key), endpoint, debug, flushAt, flushInterval (seconds),
// maxQueueSize, requestTimeout (seconds), and notificationServiceExtension (default true): the iOS
// target that adds a notification's image, which iOS shows only through such an extension.
const fs = require('node:fs');
const path = require('node:path');
// Expo's, from the app: found beside this package once installed, and from the app being built when
// the package is linked from elsewhere (as the repository's sample links it).
function expoConfigPlugins() {
  try {
    return require('expo/config-plugins');
  } catch {
    return require(require.resolve('expo/config-plugins', { paths: [process.cwd()] }));
  }
}

const {
  AndroidConfig,
  createRunOncePlugin,
  withAndroidManifest,
  withDangerousMod,
  withEntitlementsPlist,
  withInfoPlist,
  withMainActivity,
  withXcodeProject,
} = expoConfigPlugins();
const { forwardNewIntents } = require('./mainActivity');

// The extension's target, folder and Podfile target: one name — not the pod's module's,
// HarkstarNotificationService, which the target's own module would then shadow in its import.
const EXTENSION = 'HarkstarNotificationServiceExtension';
const pkg = require('../package.json');

const SETTINGS = [
  // [option, Info.plist key, AndroidManifest name]
  ['endpoint', 'Endpoint', 'ENDPOINT'],
  ['debug', 'Debug', 'DEBUG'],
  ['flushAt', 'FlushAt', 'FLUSH_AT'],
  ['flushInterval', 'FlushInterval', 'FLUSH_INTERVAL'],
  ['maxQueueSize', 'MaxQueueSize', 'MAX_QUEUE_SIZE'],
  ['requestTimeout', 'RequestTimeout', 'REQUEST_TIMEOUT'],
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
  if (checked.debug !== undefined && typeof checked.debug !== 'boolean') fail('"debug" should be true or false.');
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

function withHarkstarIos(config, props) {
  config = withInfoPlist(config, (config) => {
    const settings = { APIKey: props.apiKey };
    for (const [option, key] of SETTINGS) {
      if (props[option] !== undefined) settings[key] = props[option];
    }
    config.modResults.Harkstar = settings;
    // Notifications that reach a suspended app, as Firebase's guide asks.
    const modes = config.modResults.UIBackgroundModes ?? [];
    if (!modes.includes('remote-notification')) config.modResults.UIBackgroundModes = [...modes, 'remote-notification'];
    return config;
  });
  // The Push Notifications capability. Xcode's archive for the App Store makes it `production`.
  return withEntitlementsPlist(config, (config) => {
    if (!config.modResults['aps-environment']) config.modResults['aps-environment'] = 'development';
    return config;
  });
}

function withHarkstarAndroid(config, props) {
  config = withMainActivity(config, (config) => {
    config.modResults.contents = forwardNewIntents(config.modResults.contents, config.modResults.language);
    return config;
  });
  return withAndroidManifest(config, (config) => {
    const application = AndroidConfig.Manifest.getMainApplicationOrThrow(config.modResults);
    const set = (name, value) =>
      AndroidConfig.Manifest.addMetaDataItemToMainApplication(application, `com.harkstar.sdk.${name}`, String(value));
    set('API_KEY', props.apiKey);
    for (const [option, , name] of SETTINGS) {
      if (props[option] !== undefined) set(name, props[option]);
      else AndroidConfig.Manifest.removeMetaDataItemFromMainApplication(application, `com.harkstar.sdk.${name}`);
    }
    return config;
  });
}

// — the iOS notification service extension, for images —

const EXTENSION_SWIFT = `import HarkstarNotificationService

// Adds a Harkstar notification's image (iOS shows one only through an extension like this). Written by
// the @harkstar/react-native config plugin.
class NotificationService: HarkstarNotificationService {}
`;

const EXTENSION_PLIST = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>$(DEVELOPMENT_LANGUAGE)</string>
  <key>CFBundleDisplayName</key><string>${EXTENSION}</string>
  <key>CFBundleExecutable</key><string>$(EXECUTABLE_NAME)</string>
  <key>CFBundleIdentifier</key><string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$(PRODUCT_NAME)</string>
  <key>CFBundlePackageType</key><string>$(PRODUCT_BUNDLE_PACKAGE_TYPE)</string>
  <key>CFBundleShortVersionString</key><string>$(MARKETING_VERSION)</string>
  <key>CFBundleVersion</key><string>$(CURRENT_PROJECT_VERSION)</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.usernotifications.service</string>
    <key>NSExtensionPrincipalClass</key><string>$(PRODUCT_MODULE_NAME).NotificationService</string>
  </dict>
</dict>
</plist>
`;

/** The extension's two files, in ios/HarkstarNotificationServiceExtension. */
function withExtensionFiles(config) {
  return withDangerousMod(config, [
    'ios',
    (config) => {
      const folder = path.join(config.modRequest.platformProjectRoot, EXTENSION);
      fs.mkdirSync(folder, { recursive: true });
      fs.writeFileSync(path.join(folder, 'NotificationService.swift'), EXTENSION_SWIFT);
      fs.writeFileSync(path.join(folder, 'Info.plist'), EXTENSION_PLIST);
      return config;
    },
  ]);
}

/** The target, embedded in the app, with the app's version, team and deployment target. */
function withExtensionTarget(config) {
  return withXcodeProject(config, (config) => {
    const project = config.modResults;
    const bundleId = `${config.ios?.bundleIdentifier}.${EXTENSION}`;
    warnOfOtherExtensions(project, config.modRequest.platformProjectRoot);
    const existing = project.pbxTargetByName(EXTENSION);
    if (existing) {
      // Made on an earlier prebuild: its settings follow the app's as they are now.
      applyExtensionSettings(project, config, bundleId);
      const team = config.ios?.appleTeamId;
      const uuid = project.findTargetKey(EXTENSION);
      if (team && uuid) project.addTargetAttribute('DevelopmentTeam', team, { uuid });
      return config;
    }

    const group = project.addPbxGroup(['NotificationService.swift', 'Info.plist'], EXTENSION, EXTENSION);
    const groups = project.hash.project.objects.PBXGroup;
    for (const key of Object.keys(groups)) {
      // The project's main group: no name and no path.
      if (typeof groups[key] === 'object' && groups[key].name === undefined && groups[key].path === undefined) {
        project.addToPbxGroup(group.uuid, key);
      }
    }
    // The xcode library adds to these sections without creating them.
    const objects = project.hash.project.objects;
    objects.PBXTargetDependency = objects.PBXTargetDependency ?? {};
    objects.PBXContainerItemProxy = objects.PBXContainerItemProxy ?? {};

    const target = project.addTarget(EXTENSION, 'app_extension', EXTENSION, bundleId);
    project.addBuildPhase(['NotificationService.swift'], 'PBXSourcesBuildPhase', 'Sources', target.uuid);
    project.addBuildPhase([], 'PBXResourcesBuildPhase', 'Resources', target.uuid);
    project.addBuildPhase([], 'PBXFrameworksBuildPhase', 'Frameworks', target.uuid);

    applyExtensionSettings(project, config, bundleId);
    const team = config.ios?.appleTeamId;
    if (team) project.addTargetAttribute('DevelopmentTeam', team, target);
    return config;
  });
}

/**
 * The extension's settings, from the app's: on every prebuild, not only the one that made the target —
 * a version, build number, bundle id or team changed since must reach the extension too, or the App
 * Store refuses the pair.
 */
function applyExtensionSettings(project, config, bundleId) {
  const team = config.ios?.appleTeamId;
  const settings = project.pbxXCBuildConfigurationSection();
  for (const key of Object.keys(settings)) {
    const build = settings[key].buildSettings;
    if (!build || (build.PRODUCT_NAME !== `"${EXTENSION}"` && build.PRODUCT_NAME !== EXTENSION)) continue;
    build.INFOPLIST_FILE = `${EXTENSION}/Info.plist`;
    build.IPHONEOS_DEPLOYMENT_TARGET = '15.1';
    build.SWIFT_VERSION = '5.0';
    build.TARGETED_DEVICE_FAMILY = '"1,2"';
    build.CODE_SIGN_STYLE = 'Automatic';
    build.PRODUCT_BUNDLE_IDENTIFIER = `"${bundleId}"`;
    // The App Store wants an extension's version to be its app's.
    build.MARKETING_VERSION = config.version ?? '1.0.0';
    build.CURRENT_PROJECT_VERSION = config.ios?.buildNumber ?? '1';
    if (team) build.DEVELOPMENT_TEAM = team;
    else delete build.DEVELOPMENT_TEAM;
  }
}

/**
 * iOS runs one notification service extension per notification: another one already in the app — a
 * plugin's for another service — would race this one for each notification. Found by what it is — an
 * app extension whose Info.plist names the notification service point — not by its name. Said, not
 * undone.
 */
function warnOfOtherExtensions(project, iosRoot) {
  const targets = project.pbxNativeTargetSection();
  for (const key of Object.keys(targets)) {
    const target = targets[key];
    if (typeof target !== 'object' || !String(target.productType ?? '').includes('app-extension')) continue;
    const name = String(target.name ?? '').replace(/"/g, '');
    if (name === EXTENSION) continue;
    const plist = extensionInfoPlist(project, target, iosRoot);
    if (plist && plist.includes('com.apple.usernotifications.service')) {
      console.warn(`@harkstar/react-native: this app already has a notification service extension, "${name}". iOS runs only one per notification, so Harkstar's images may not show. Set "notificationServiceExtension": false to leave yours alone, or have yours subclass HarkstarNotificationService.`);
    }
  }
}

function extensionInfoPlist(project, target, iosRoot) {
  const list = project.pbxXCConfigurationList()[target.buildConfigurationList];
  const settings = project.pbxXCBuildConfigurationSection();
  for (const config of list?.buildConfigurations ?? []) {
    const file = settings[config.value]?.buildSettings?.INFOPLIST_FILE;
    if (!file) continue;
    try {
      return fs.readFileSync(path.join(iosRoot, String(file).replace(/"/g, '')), 'utf8');
    } catch {
      return null;
    }
  }
  return null;
}

/** The extension's pod: the iOS library's extension class, from this package. */
function withExtensionPod(config) {
  return withDangerousMod(config, [
    'ios',
    (config) => {
      const ios = config.modRequest.platformProjectRoot;
      const podfile = path.join(ios, 'Podfile');
      // Written whole each time: an earlier prebuild's block, from an earlier version of this plugin, is
      // replaced rather than kept.
      const contents = fs
        .readFileSync(podfile, 'utf8')
        .replace(new RegExp(`\\n# Added by the @harkstar/react-native config plugin[^\\n]*\\ntarget '${EXTENSION}' do[\\s\\S]*?\\nend\\n`), '\n');
      const packageRoot = path.dirname(
        require.resolve('@harkstar/react-native/package.json', { paths: [config.modRequest.projectRoot] }),
      );
      const block = `
# Added by the @harkstar/react-native config plugin: images in notifications.
target '${EXTENSION}' do
  # The app target's linkage, set as Expo's Podfile sets it: an extension and its app must agree.
  use_frameworks! :linkage => podfile_properties['ios.useFrameworks'].to_sym if podfile_properties['ios.useFrameworks']
  use_frameworks! :linkage => ENV['USE_FRAMEWORKS'].to_sym if ENV['USE_FRAMEWORKS']
  pod 'HarkstarReactNativeNotificationService', :path => '${path.relative(ios, packageRoot)}'
end
`;
      fs.writeFileSync(podfile, contents + block);
      return config;
    },
  ]);
}

/** EAS Build signs each target it knows of: it is told of this one. */
function withExtensionForEas(config) {
  const bundleId = `${config.ios?.bundleIdentifier}.${EXTENSION}`;
  config.extra = config.extra ?? {};
  config.extra.eas = config.extra.eas ?? {};
  config.extra.eas.build = config.extra.eas.build ?? {};
  config.extra.eas.build.experimental = config.extra.eas.build.experimental ?? {};
  config.extra.eas.build.experimental.ios = config.extra.eas.build.experimental.ios ?? {};
  const extensions = config.extra.eas.build.experimental.ios.appExtensions ?? [];
  if (!extensions.some((e) => e.targetName === EXTENSION)) {
    extensions.push({ targetName: EXTENSION, bundleIdentifier: bundleId });
  }
  config.extra.eas.build.experimental.ios.appExtensions = extensions;
  return config;
}

function withNotificationServiceExtension(config) {
  config = withExtensionForEas(config);
  config = withExtensionFiles(config);
  config = withExtensionTarget(config);
  config = withExtensionPod(config);
  return config;
}

function withHarkstar(config, props) {
  const checked = check(props);
  config = withHarkstarIos(config, checked);
  config = withHarkstarAndroid(config, checked);
  if (checked.notificationServiceExtension !== false) {
    config = withNotificationServiceExtension(config);
  } else {
    config = withXcodeProject(config, (config) => {
      if (config.modResults.pbxTargetByName(EXTENSION)) {
        console.warn(`@harkstar/react-native: "notificationServiceExtension" is false, but ${EXTENSION} is still in the iOS project from an earlier prebuild: run \`npx expo prebuild --clean\` to remove it.`);
      }
      return config;
    });
  }
  return config;
}

module.exports = createRunOncePlugin(withHarkstar, pkg.name, pkg.version);
