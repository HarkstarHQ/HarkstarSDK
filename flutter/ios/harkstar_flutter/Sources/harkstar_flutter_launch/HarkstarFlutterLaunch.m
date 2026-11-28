#import "HarkstarFlutterLaunch.h"

#import <UIKit/UIKit.h>

/// Starts the iOS library as launch finishes — before iOS hands over the tap that launched the app,
/// and before Flutter registers its plugins, which an app with scenes does only after launch. The
/// plugin is found by name: it depends on this target, not the other way round.
__attribute__((constructor)) static void HarkstarFlutterObserveLaunch(void)
{
  // queue:nil runs the block as the notice is posted, during launch — not on a later turn.
  [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *notification) {
                                                  Class plugin = NSClassFromString(@"HarkstarFlutterPlugin");
                                                  SEL start = NSSelectorFromString(@"startAtLaunch");
                                                  if ([plugin respondsToSelector:start]) {
                                                    ((void (*)(id, SEL))[plugin methodForSelector:start])(plugin, start);
                                                  }
                                                }];
}

void HarkstarFlutterLaunchLinked(void) {}
