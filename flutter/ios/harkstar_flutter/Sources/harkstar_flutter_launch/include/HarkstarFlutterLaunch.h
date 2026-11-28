#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Called by the plugin as it registers, so the linker keeps this file — and the launch observer it
/// registers as it loads. Does nothing else.
void HarkstarFlutterLaunchLinked(void);

NS_ASSUME_NONNULL_END
