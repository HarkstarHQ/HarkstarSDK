// MainActivity, edited so a notification tap that brings the app back reaches the library: React
// Native's activity hands that intent to React Native alone, which drops it while JavaScript is
// still loading — after Android killed the app and kept its screen in recents, the common case.
// Kept apart from the config plugin, and free of Expo, so it can be tested on its own.

const CALL = 'HarkstarReactNative.onNewIntent(';
const IMPORT = 'com.harkstar.reactnative.HarkstarReactNative';
const NOTE = 'Added by @harkstar/react-native: notification taps that bring the app back.';

function fail(message) {
  throw new Error(`@harkstar/react-native: ${message}`);
}

/** Adds `import name` after the package line, unless the file already imports it. */
function withImport(src, name, semicolon) {
  if (new RegExp(`^import\\s+${name.replace(/\./g, '\\.')}\\s*;?\\s*$`, 'm').test(src)) return src;
  const line = `import ${name}${semicolon ? ';' : ''}`;
  const match = /^package\s+[\w.]+\s*;?[ \t]*$/m.exec(src);
  if (!match) fail('could not find the package line in MainActivity.');
  const end = match.index + match[0].length;
  return `${src.slice(0, end)}\n${line}${src.slice(end)}`;
}

/**
 * MainActivity's source, passing `onNewIntent`'s intent to the library. Declarations are matched
 * only at the start of a line, so one quoted in a comment is not edited. `language` is "kt" or
 * "java", as Expo reports it. The same source again leaves it unchanged; an `onNewIntent` already
 * there gets the call added to it. Anything else it cannot edit safely is an error, not a skip: a
 * skip would bring back taps that go uncounted, with nothing to say so.
 */
function forwardNewIntents(src, language) {
  // A line from before the activity was passed too (2026-11-28) — `onNewIntent(intent)` — gets it,
  // or the project no longer compiles.
  src = src.replace(/HarkstarReactNative\.onNewIntent\((\w+)\)/g, `${CALL}this, $1)`);
  if (src.includes(CALL)) return src;
  const kotlin = language === 'kt';
  if (!kotlin && language !== 'java') fail(`MainActivity is in an unknown language: ${language}.`);

  let out;
  if (kotlin) {
    const existing = /^[ \t]*(?:\w+[ \t]+)*override[ \t]+fun[ \t]+onNewIntent\s*\(\s*(\w+)\s*:\s*Intent\??\s*\)\s*(?::\s*Unit\s*)?\{/m.exec(src);
    if (existing) {
      const at = existing.index + existing[0].length;
      out = `${src.slice(0, at)}\n    // ${NOTE}\n    ${CALL}this, ${existing[1]})${src.slice(at)}`;
    } else if (/^[ \t]*(?:\w+[ \t]+)*fun[ \t]+onNewIntent\b/m.test(src)) {
      fail(`MainActivity's onNewIntent is not one this plugin can add to. Add ${CALL}this, intent) to it yourself.`);
    } else {
      out = insertInClass(src, `
  // ${NOTE}
  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    ${CALL}this, intent)
  }
`);
    }
  } else {
    const existing = /^[ \t]*(?:[\w@]+[ \t]+)*void[ \t]+onNewIntent\s*\(\s*(?:final\s+)?Intent\s+(\w+)\s*\)\s*\{/m.exec(src);
    if (existing) {
      const at = existing.index + existing[0].length;
      out = `${src.slice(0, at)}\n    // ${NOTE}\n    ${CALL}this, ${existing[1]});${src.slice(at)}`;
    } else if (/^[ \t]*(?:[\w@]+[ \t]+)*void[ \t]+onNewIntent\b/m.test(src)) {
      fail(`MainActivity's onNewIntent is not one this plugin can add to. Add ${CALL}this, intent); to it yourself.`);
    } else {
      out = insertInClass(src, `
  // ${NOTE}
  @Override
  public void onNewIntent(Intent intent) {
    super.onNewIntent(intent);
    ${CALL}this, intent);
  }
`);
    }
  }
  out = withImport(out, 'android.content.Intent', !kotlin);
  return withImport(out, IMPORT, !kotlin);
}

/** [method] as the first member of the class MainActivity. */
function insertInClass(src, method) {
  const opening = /^[ \t]*(?:\w+[ \t]+)*class[ \t]+MainActivity\b[^{]*\{/m.exec(src);
  if (!opening) fail(`could not find the class MainActivity. Add ${CALL}this, intent) to its onNewIntent yourself.`);
  const at = opening.index + opening[0].length;
  return `${src.slice(0, at)}${method}${src.slice(at)}`;
}

module.exports = { forwardNewIntents };
