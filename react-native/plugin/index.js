// The Expo config plugin: writes Harkstar's settings where the native libraries read them as the app
// starts — Info.plist's `Harkstar` dictionary and AndroidManifest's `com.harkstar.sdk.*` metadata — so
// the library starts before JavaScript, with no native code in the app.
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
  withXcodeProject,
} = expoConfigPlugins();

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

function check(props) {
  const apiKey = typeof props?.apiKey === 'string' ? props.apiKey.trim() : '';
  if (!apiKey) {
    throw new Error('@harkstar/react-native: the config plugin needs your publishable key: ["@harkstar/react-native", { "apiKey": "pk_live_…" }]');
  }
  // Anyone can read a key out of an app: a secret key never goes in one.
  if (apiKey.startsWith('sk_')) {
    throw new Error('@harkstar/react-native: "apiKey" is a secret key (sk_…). An app takes a publishable key (pk_…).');
  }
  return { ...props, apiKey };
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

/** The extension's two files, in ios/HarkstarNotificationService. */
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
    if (project.pbxTargetByName(EXTENSION)) return config;
    const bundleId = `${config.ios?.bundleIdentifier}.${EXTENSION}`;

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

    const team = config.ios?.appleTeamId;
    const settings = project.pbxXCBuildConfigurationSection();
    for (const key of Object.keys(settings)) {
      const build = settings[key].buildSettings;
      if (!build || build.PRODUCT_NAME !== `"${EXTENSION}"`) continue;
      build.INFOPLIST_FILE = `${EXTENSION}/Info.plist`;
      build.IPHONEOS_DEPLOYMENT_TARGET = '15.1';
      build.SWIFT_VERSION = '5.0';
      build.TARGETED_DEVICE_FAMILY = '"1,2"';
      build.CODE_SIGN_STYLE = 'Automatic';
      // The App Store wants an extension's version to be its app's.
      build.MARKETING_VERSION = config.version ?? '1.0.0';
      build.CURRENT_PROJECT_VERSION = config.ios?.buildNumber ?? '1';
      if (team) build.DEVELOPMENT_TEAM = team;
    }
    if (team) project.addTargetAttribute('DevelopmentTeam', team, target);
    return config;
  });
}

/** The extension's pod: the iOS library's extension class, from this package. */
function withExtensionPod(config) {
  return withDangerousMod(config, [
    'ios',
    (config) => {
      const ios = config.modRequest.platformProjectRoot;
      const podfile = path.join(ios, 'Podfile');
      const contents = fs.readFileSync(podfile, 'utf8');
      if (contents.includes(`target '${EXTENSION}'`)) return config;
      const packageRoot = path.dirname(
        require.resolve('@harkstar/react-native/package.json', { paths: [config.modRequest.projectRoot] }),
      );
      const block = `
# Added by the @harkstar/react-native config plugin: images in notifications.
target '${EXTENSION}' do
  use_frameworks! :linkage => podfile_properties['ios.useFrameworks'].to_sym if podfile_properties['ios.useFrameworks']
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
  if (checked.notificationServiceExtension !== false) config = withNotificationServiceExtension(config);
  return config;
}

module.exports = createRunOncePlugin(withHarkstar, pkg.name, pkg.version);
