import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createRequire } from 'node:module';

const { forwardNewIntents } = createRequire(import.meta.url)('../plugin/mainActivity.js');

// Expo SDK 58's MainActivity, as `expo prebuild` writes it (comments trimmed).
const EXPO = `package com.example.app

import android.os.Build
import android.os.Bundle

import com.facebook.react.ReactActivity
import com.facebook.react.ReactActivityDelegate
import com.facebook.react.defaults.DefaultNewArchitectureEntryPoint.fabricEnabled
import com.facebook.react.defaults.DefaultReactActivityDelegate

import expo.modules.ReactActivityDelegateWrapper

class MainActivity : ReactActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    setTheme(R.style.AppTheme);
    super.onCreate(null)
  }

  override fun getMainComponentName(): String = "main"
}
`;

test("Expo's MainActivity gets an onNewIntent that passes the intent on, after React Native's", () => {
  const out = forwardNewIntents(EXPO, 'kt');
  assert.match(out, /override fun onNewIntent\(intent: Intent\) \{\n {4}super\.onNewIntent\(intent\)\n {4}HarkstarReactNative\.onNewIntent\(this, intent\)\n {2}\}/);
  assert.match(out, /^import android\.content\.Intent$/m);
  assert.match(out, /^import com\.harkstar\.reactnative\.HarkstarReactNative$/m);
  assert.ok(out.indexOf('package com.example.app') < out.indexOf('import android.content.Intent'));
  assert.ok(out.includes('override fun getMainComponentName(): String = "main"'), 'the rest is kept');
});

test('a line from before the activity was passed gets it, or the project would not compile', () => {
  const old = forwardNewIntents(EXPO, 'kt').replace('HarkstarReactNative.onNewIntent(this, intent)', 'HarkstarReactNative.onNewIntent(intent)');
  const out = forwardNewIntents(old, 'kt');
  assert.match(out, /HarkstarReactNative\.onNewIntent\(this, intent\)/);
  assert.equal(out.match(/HarkstarReactNative\.onNewIntent\(/g)?.length, 1);
});

test('a second prebuild, without --clean, changes nothing', () => {
  const once = forwardNewIntents(EXPO, 'kt');
  assert.equal(forwardNewIntents(once, 'kt'), once);
});

test("an onNewIntent another plugin added gets the call, rather than a second one that wouldn't compile", () => {
  const src = EXPO.replace(
    'class MainActivity : ReactActivity() {',
    'import android.content.Intent\nclass MainActivity : ReactActivity() {\n  override fun onNewIntent(newIntent: Intent?) {\n    super.onNewIntent(newIntent)\n    Other.handle(newIntent)\n  }\n',
  );
  const out = forwardNewIntents(src, 'kt');
  assert.equal(out.match(/fun onNewIntent/g)?.length, 1);
  assert.match(out, /override fun onNewIntent\(newIntent: Intent\?\) \{[\s\S]*HarkstarReactNative\.onNewIntent\(this, newIntent\)[\s\S]*Other\.handle\(newIntent\)/);
  assert.equal(out.match(/^import android\.content\.Intent$/gm)?.length, 1, 'no second import');
});

test('an onNewIntent it cannot add to is an error, not a silent skip', () => {
  const src = EXPO.replace('class MainActivity : ReactActivity() {', 'class MainActivity : ReactActivity() {\n  override fun onNewIntent(intent: Intent) = route(intent)\n');
  assert.throws(() => forwardNewIntents(src, 'kt'), /onNewIntent/);
});

test('an onNewIntent quoted in a comment is not edited', () => {
  const src = EXPO.replace(
    'class MainActivity : ReactActivity() {',
    '// No need for override fun onNewIntent(intent: Intent) { route(intent) } here.\nclass MainActivity : ReactActivity() {',
  );
  const out = forwardNewIntents(src, 'kt');
  assert.ok(out.includes('// No need for override fun onNewIntent(intent: Intent) { route(intent) } here.\n'), 'the comment is left as it was');
  assert.match(out, /override fun onNewIntent\(intent: Intent\) \{\n {4}super\.onNewIntent\(intent\)\n {4}HarkstarReactNative/);
});

test('no class MainActivity is an error', () => {
  assert.throws(() => forwardNewIntents('package a\n\nclass Main : ReactActivity() {\n}\n', 'kt'), /MainActivity/);
});

test('a Java MainActivity gets the same', () => {
  const src = `package com.example.app;

import com.facebook.react.ReactActivity;

public class MainActivity extends ReactActivity {
  @Override
  protected String getMainComponentName() {
    return "main";
  }
}
`;
  const out = forwardNewIntents(src, 'java');
  assert.match(out, /@Override\n {2}public void onNewIntent\(Intent intent\) \{\n {4}super\.onNewIntent\(intent\);\n {4}HarkstarReactNative\.onNewIntent\(this, intent\);\n {2}\}/);
  assert.match(out, /^import android\.content\.Intent;$/m);
  assert.match(out, /^import com\.harkstar\.reactnative\.HarkstarReactNative;$/m);
  assert.equal(forwardNewIntents(out, 'java'), out);
});
