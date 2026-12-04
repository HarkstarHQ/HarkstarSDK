import type { CodegenTypes, TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';

/**
 * The native module: a thin layer over the Android and iOS libraries, which do the work. The library
 * starts natively, before JavaScript, from the app's Info.plist and AndroidManifest — so nothing here
 * starts it.
 */
export interface Spec extends TurboModule {
  // Properties and traits cross as JSON text, parsed natively: what JSON says arrives as it was said —
  // a null as null, 12 as an integer and 12.5 as a decimal — on both platforms alike, where React
  // Native's own conversion drops nulls on iOS and makes every number a double.
  track(event: string, propertiesJson: string): void;
  screen(name: string, propertiesJson: string): void;
  identify(userId: string, traitsJson: string, userHash: string | null): void;
  reset(): void;
  flush(): void;
  optOut(): void;
  optIn(): void;
  setPushToken(token: string): void;
  installationIdRegistered(installationId: string): void;
  setShowForegroundNotifications(show: boolean): void;
  /** Android: shows a notification that arrived while the app is open (see foreground.ts). */
  showNotification(message: CodegenTypes.UnsafeObject): void;
  /**
   * The deeplinks of taps held natively until JavaScript asked for them — the tap that launched the
   * app among them — handed over once; from then on each arrives as `onDeeplink`.
   */
  takeDeeplinks(): string[];
  readonly onDeeplink: CodegenTypes.EventEmitter<string>;
  libraryVersion(): string;
  /** This install's anonymous id, in call order; null only where the native library does not run. */
  anonymousId(): Promise<string | null>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('Harkstar');
