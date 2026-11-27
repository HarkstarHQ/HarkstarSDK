import Harkstar from '@harkstar/react-native';
// The sample's checks only: what React Native Firebase's onMessage hands the library on Android.
import { showAsForegroundMessage } from '@harkstar/react-native/src/showForeground';
import { getMessaging, requestPermission } from '@react-native-firebase/messaging';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useState } from 'react';
import { Button, PermissionsAndroid, Platform, ScrollView, StyleSheet, Switch, Text, View } from 'react-native';

/**
 * The React Native sample: sign in, buy, sign out, and see notifications arrive, open, and their
 * deeplinks reach the app's router — `Harkstar.onDeeplink`, as a React Navigation or Expo Router app
 * would use it. The texts with a testID are what the UI tests read.
 */
let testNotifications = 0;

export default function App() {
  const [signedIn, setSignedIn] = useState<string | null>(null);
  const [lastLink, setLastLink] = useState('no deeplink yet');
  const [showInForeground, setShowInForeground] = useState(true);

  // The router: every tapped notification's link, the one that launched the app included.
  useEffect(() => Harkstar.onDeeplink((url) => setLastLink(`routed ${url}`)), []);

  const askPermission = async () => {
    if (Platform.OS === 'android' && Platform.Version >= 33) {
      await PermissionsAndroid.request(PermissionsAndroid.PERMISSIONS.POST_NOTIFICATIONS);
    } else {
      await requestPermission(getMessaging());
    }
  };

  return (
    <ScrollView contentContainerStyle={styles.page}>
      <Text style={styles.title}>Harkstar {Harkstar.version}</Text>

      <Text style={styles.section}>Who</Text>
      <Text testID="who">{signedIn ? `Signed in as ${signedIn}` : 'Signed out'}</Text>
      <Button
        testID="signIn"
        title="Sign in as alice"
        onPress={() => {
          Harkstar.identify('alice', { plan: 'pro', email: 'alice@example.com' });
          setSignedIn('alice');
        }}
      />
      <Button
        testID="signOut"
        title="Sign out"
        onPress={() => {
          Harkstar.reset();
          setSignedIn(null);
        }}
      />

      <Text style={styles.section}>Events</Text>
      <Button testID="buy" title="Buy" onPress={() => Harkstar.track('purchase', { amount: 12, currency: 'BDT' })} />
      <Button testID="flush" title="Send now" onPress={() => Harkstar.flush()} />

      <Text style={styles.section}>Notifications</Text>
      <Button testID="askPermission" title="Ask permission to notify" onPress={askPermission} />
      <View style={styles.row}>
        <Text>Show while the app is open</Text>
        <Switch
          testID="showForeground"
          value={showInForeground}
          onValueChange={(value) => {
            setShowInForeground(value);
            Harkstar.setShowForegroundNotifications(value);
          }}
        />
      </View>
      {Platform.OS === 'android' && (
        // Android: a notification as React Native Firebase delivers one while the app is open — what
        // scripts/check-react-native.sh taps, since it cannot make Firebase send one.
        <Button
          testID="showTest"
          title="Show a test notification"
          onPress={() => {
            const n = (testNotifications += 1);
            showAsForegroundMessage({
              messageId: `test-${Date.now()}-${n}`,
              data: { harkstar: '1', campaign_id: 'cmp_sample', deeplink: `harkstarrn://promo?campaign_id=cmp_sample&tap=test${n}` },
              notification: { title: 'Harkstar test', body: `Test ${n}` },
            });
          }}
        />
      )}
      <Text testID="lastLink">{lastLink}</Text>
      <StatusBar style="auto" />
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  page: { padding: 24, paddingTop: 72, gap: 8 },
  title: { fontSize: 28, fontWeight: '700' },
  section: { marginTop: 16, fontSize: 13, color: '#666', textTransform: 'uppercase' },
  row: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between' },
});
