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

/// Properties and traits, from the JSON text JavaScript sends: a null stays NSNull, 12 an integer and
/// 12.5 a double — NSJSONSerialization types its numbers as they were written, and the library sends
/// each as its type says. Anything but a JSON object is no properties.
static NSDictionary *HarkstarJSON(NSString *json)
{
  NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
  NSError *error = nil;
  id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
  if (![parsed isKindOfClass:NSDictionary.class]) {
    NSLog(@"[Harkstar] properties could not be read, and were left out: %@", error.localizedDescription ?: @"not a JSON object");
    return @{};
  }
  return parsed;
}

@implementation HarkstarModule

RCT_EXPORT_MODULE(Harkstar)

/// The settings are the `Harkstar` dictionary in Info.plist, which the Expo config plugin writes.
+ (void)start
{
  // Firebase's messages here are not only Harkstar's: the library acts only on the server-marked ones,
  // and for those its own answer on showing them while the app is open stands — React Native
  // Firebase's and expo-notifications' delegates show nothing unless JavaScript says so. Set first,
  // so it holds however the library ends up started.
  Harkstar.sharesFirebaseWithApp = YES;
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
  [Harkstar initializeWithApiKey:apiKey
                        endpoint:endpoint
                         flushAt:[self integer:settings[@"FlushAt"] or:20]
                   flushInterval:[self integer:settings[@"FlushInterval"] or:10]
                    maxQueueSize:[self integer:settings[@"MaxQueueSize"] or:10000]
                  requestTimeout:[self integer:settings[@"RequestTimeout"] or:30]
                           debug:[self flag:settings[@"Debug"]]
                   startOptedOut:[self flag:settings[@"StartOptedOut"]]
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

+ (BOOL)flag:(id)value
{
  return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}

+ (void)receive:(NSString *)url
{
  // Emitted under the lock, so a reload's invalidate — which takes it to let the module go — cannot
  // tear the module down between choosing it and emitting through it. Emitting only queues the event
  // for JavaScript; it does not wait for it.
  @synchronized(held) {
    HarkstarModule *module = listening ? live : nil;
    if (module != nil) {
      [module emitOnDeeplink:url];
      return;
    }
    [held addObject:url];
    if (!warnedHeld) {
      warnedHeld = YES;
      NSLog(@"[Harkstar] a notification's deeplink is held for JavaScript: import @harkstar/react-native "
            @"and add Harkstar.onDeeplink(...) to route it.");
    }
  }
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

- (void)track:(NSString *)event propertiesJson:(NSString *)propertiesJson
{
  [Harkstar trackEvent:event properties:HarkstarJSON(propertiesJson)];
}

- (void)screen:(NSString *)name propertiesJson:(NSString *)propertiesJson
{
  [Harkstar screen:name properties:HarkstarJSON(propertiesJson)];
}

- (void)identify:(NSString *)userId traitsJson:(NSString *)traitsJson userHash:(NSString *)userHash
{
  [Harkstar identify:userId traits:HarkstarJSON(traitsJson) userHash:userHash];
}

- (void)reset { [Harkstar reset]; }
- (void)flush { [Harkstar flush]; }
- (void)optOut { [Harkstar optOut]; }
- (void)optIn { [Harkstar optIn]; }

- (void)setPushToken:(NSString *)token { [Harkstar setPushToken:token]; }
- (void)installationIdRegistered:(NSString *)installationId { [Harkstar installationIdRegistered:installationId]; }

- (void)setShowForegroundNotifications:(BOOL)show { Harkstar.showForegroundNotifications = show; }

/// Android's: on iOS the library shows notifications while the app is open itself.
- (void)showNotification:(NSDictionary *)message {}

- (NSString *)libraryVersion { return HARKSTAR_REACT_NATIVE_VERSION; }

- (void)anonymousId:(RCTPromiseResolveBlock)resolve reject:(RCTPromiseRejectBlock)reject
{
  // `nil` when the library is not running: resolved as JavaScript's null, never left pending.
  [Harkstar anonymousIdWithCompletion:^(NSString * _Nullable anonymousId) { resolve(anonymousId); }];
}

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeHarkstarSpecJSI>(params);
}

@end
