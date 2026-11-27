import type { CodegenTypes, TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';

/**
 * The native module: a thin layer over the Android and iOS libraries, which do the work. The library
 * starts natively, before JavaScript, from the app's Info.plist and AndroidManifest — so nothing here
 * starts it.
 */
export interface Spec extends TurboModule {
  track(event: string, properties: CodegenTypes.UnsafeObject): void;
  screen(name: string, properties: CodegenTypes.UnsafeObject): void;
  identify(userId: string, traits: CodegenTypes.UnsafeObject, userHash: string | null): void;
  reset(): void;
  flush(): void;
  optOut(): void;
  optIn(): void;
  setPushToken(token: string): void;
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
}

export default TurboModuleRegistry.getEnforcing<Spec>('Harkstar');
