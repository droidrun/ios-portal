#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Touches and keystrokes synthesized through XCTest's event pipeline, the way WebDriverAgent does it.
/// They reach whatever app is in front, without needing to know which one it is. Call on the main thread.
@interface EventSynth : NSObject

/// Whether this Xcode's XCTest has the event classes used here.
+ (BOOL)available;

/// One finger: down at the first point, moving through the rest, up at the last. Each point is [x, y, seconds].
+ (void)touchPath:(NSArray<NSArray<NSNumber *> *> *)points completion:(void (^)(NSError *_Nullable error))completion;

/// Types into the focused text field.
+ (void)typeText:(NSString *)text completion:(void (^)(NSError *_Nullable error))completion;

/// A hardware key (an XCUIKeyboardKey value or a single character) with XCUIKeyModifierFlags.
+ (void)typeKey:(NSString *)key modifiers:(NSUInteger)modifiers completion:(void (^)(NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
