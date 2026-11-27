#import <HarkstarSpec/HarkstarSpec.h>

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

#if __has_include(<HarkstarReactNative/HarkstarReactNative-Swift.h>)
#import <HarkstarReactNative/HarkstarReactNative-Swift.h>
#else
#import "HarkstarReactNative-Swift.h"
#endif

/// The React Native module `Harkstar`: the iOS library, started natively as launch finishes, and its
/// calls for JavaScript. Declared here, not in a header: a public header would put React Native's C++
/// into the pod's Swift module. React Native finds the class by its name (package.json's
/// codegenConfig).
@interface HarkstarModule : NativeHarkstarSpecBase <NativeHarkstarSpec>
+ (void)start;
@end

// Deeplinks of tapped notifications, held until JavaScript takes them: the tap that launched the app
// arrives before any JavaScript runs. Touched on the main thread and JavaScript's, so under a lock.
static NSMutableArray<NSString *> *held;
static BOOL listening;
static __weak HarkstarModule *live;
static BOOL warnedHeld;

/// Starts the library as launch finishes — before JavaScript, and before iOS hands over the tap that
/// launched the app, so that tap is counted as in a native app. Registered as this file loads, in the
/// module the app's TurboModule provider names, so the linker never drops it. (Not +load:
/// RCT_EXPORT_MODULE defines that.)
__attribute__((constructor)) static void HarkstarObserveLaunch(void)
{
  held = [NSMutableArray new];
  // queue:nil runs the block as the notice is posted, during launch — not on a later turn.
  [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *notification) {
                                                  [HarkstarModule start];
                                                }];
}

/// JavaScript has one kind of number. A whole one is sent as an integer — `12` in JavaScript is what a
/// native app means by `12`, not `12.0` — so the same event has the same property types from every
/// platform; a fractional one stays a double, and a boolean a boolean.
static id HarkstarValue(id value)
{
  if ([value isKindOfClass:NSDictionary.class]) {
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithCapacity:[value count]];
    [value enumerateKeysAndObjectsUsingBlock:^(id key, id item, BOOL *stop) {
      result[key] = HarkstarValue(item);
    }];
    return result;
  }
  if ([value isKindOfClass:NSArray.class]) {
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[value count]];
    for (id item in value) [result addObject:HarkstarValue(item)];
    return result;
  }
  if ([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID()) {
    double number = [value doubleValue];
    // Whole, and within the range a double holds exactly (2^53).
    if (number == floor(number) && fabs(number) <= 9007199254740992.0) return @((long long)number);
  }
  return value;
}

@implementation HarkstarModule

RCT_EXPORT_MODULE(Harkstar)

/// The settings are the `Harkstar` dictionary in Info.plist, which the Expo config plugin writes.
+ (void)start
{
  NSDictionary *settings = [NSBundle.mainBundle objectForInfoDictionaryKey:@"Harkstar"];
  NSString *apiKey = [settings isKindOfClass:NSDictionary.class] ? settings[@"APIKey"] : nil;
  if (![apiKey isKindOfClass:NSString.class] || apiKey.length == 0) {
    NSLog(@"[Harkstar] not started: Info.plist has no Harkstar > APIKey. Add the @harkstar/react-native "
          @"config plugin with your publishable key, or the dictionary by hand.");
    return;
  }
  NSString *endpoint = [settings[@"Endpoint"] isKindOfClass:NSString.class] ? settings[@"Endpoint"]
                                                                            : @"https://ingest.harkstar.com";
  [Harkstar setLibraryName:@"harkstar-react-native" version:HARKSTAR_REACT_NATIVE_VERSION];
  // React Native Firebase's and expo-notifications' delegates sit after the library's, and show nothing
  // unless the app's JavaScript says so: Harkstar's notifications are shown as the library decides.
  Harkstar.decidesForegroundPresentation = YES;
  [Harkstar initializeWithApiKey:apiKey
                        endpoint:endpoint
                         flushAt:[self integer:settings[@"FlushAt"] or:20]
                   flushInterval:[self integer:settings[@"FlushInterval"] or:10]
                    maxQueueSize:[self integer:settings[@"MaxQueueSize"] or:10000]
                  requestTimeout:[self integer:settings[@"RequestTimeout"] or:30]
                           debug:[settings[@"Debug"] respondsToSelector:@selector(boolValue)] && [settings[@"Debug"] boolValue]
               autoNotifications:YES];
  // In React Native the app's router takes the link: the library never opens it itself.
  Harkstar.onDeeplink = ^(NSURL *url) {
    [HarkstarModule receive:url.absoluteString];
  };
}

+ (NSInteger)integer:(id)value or:(NSInteger)fallback
{
  return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : fallback;
}

+ (void)receive:(NSString *)url
{
  HarkstarModule *module = nil;
  @synchronized(held) {
    module = listening ? live : nil;
    if (module == nil) {
      [held addObject:url];
      if (!warnedHeld) {
        warnedHeld = YES;
        NSLog(@"[Harkstar] a notification's deeplink is held for JavaScript: import @harkstar/react-native "
              @"and add Harkstar.onDeeplink(...) to route it.");
      }
    }
  }
  [module emitOnDeeplink:url];
}

- (NSArray<NSString *> *)takeDeeplinks
{
  @synchronized(held) {
    NSArray<NSString *> *links = [held copy];
    [held removeAllObjects];
    listening = YES;
    live = self;
    return links;
  }
}

- (void)invalidate
{
  @synchronized(held) {
    if (live == self) {
      listening = NO;
      live = nil;
    }
  }
}

- (void)track:(NSString *)event properties:(NSDictionary *)properties
{
  [Harkstar trackEvent:event properties:HarkstarValue(properties ?: @{})];
}

- (void)screen:(NSString *)name properties:(NSDictionary *)properties
{
  [Harkstar screen:name properties:HarkstarValue(properties ?: @{})];
}

- (void)identify:(NSString *)userId traits:(NSDictionary *)traits userHash:(NSString *)userHash
{
  [Harkstar identify:userId traits:HarkstarValue(traits ?: @{}) userHash:userHash];
}

- (void)reset { [Harkstar reset]; }
- (void)flush { [Harkstar flush]; }
- (void)optOut { [Harkstar optOut]; }
- (void)optIn { [Harkstar optIn]; }

- (void)setPushToken:(NSString *)token { [Harkstar setPushToken:token]; }

- (void)setShowForegroundNotifications:(BOOL)show { Harkstar.showForegroundNotifications = show; }

/// Android's: on iOS the library shows notifications while the app is open itself.
- (void)showNotification:(NSDictionary *)message {}

- (NSString *)libraryVersion { return HARKSTAR_REACT_NATIVE_VERSION; }

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeHarkstarSpecJSI>(params);
}

@end
