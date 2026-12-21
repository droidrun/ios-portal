#import "EventSynth.h"
#import <UIKit/UIKit.h>
#import <XCTest/XCTest.h>

// Private XCTest classes, looked up at runtime so nothing links against them.
@protocol SDPointerEventPath <NSObject>
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (instancetype)initForTextInput;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
- (void)typeText:(NSString *)text atOffset:(double)offset typingSpeed:(NSUInteger)speed shouldRedact:(BOOL)redact;
- (void)typeKey:(NSString *)key modifiers:(NSUInteger)modifiers atOffset:(double)offset;
@end

@protocol SDEventRecord <NSObject>
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(UIInterfaceOrientation)orientation;
- (void)addPointerEventPath:(id)path;
@end

@protocol SDEventSynthesizer <NSObject>
- (void)synthesizeEvent:(id)record completion:(void (^)(BOOL result, NSError *_Nullable error))completion;
@end

@interface XCUIDevice (SDPrivate)
- (id<SDEventSynthesizer>)eventSynthesizer;
@end

static NSError *SDError(NSString *message) {
    return [NSError errorWithDomain:@"EventSynth" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation EventSynth

+ (BOOL)available {
    return NSClassFromString(@"XCPointerEventPath") && NSClassFromString(@"XCSynthesizedEventRecord") &&
           [XCUIDevice.sharedDevice respondsToSelector:@selector(eventSynthesizer)];
}

+ (void)perform:(id)path name:(NSString *)name completion:(void (^)(NSError *_Nullable))completion {
    id<SDEventRecord> record = [[NSClassFromString(@"XCSynthesizedEventRecord") alloc] initWithName:name
                                                                            interfaceOrientation:UIInterfaceOrientationPortrait];
    [record addPointerEventPath:path];
    id<SDEventSynthesizer> synthesizer = [XCUIDevice.sharedDevice eventSynthesizer];
    [synthesizer synthesizeEvent:record completion:^(BOOL result, NSError *_Nullable error) {
        completion(result || error == nil ? nil : (error ?: SDError(@"The event was not delivered")));
    }];
}

+ (void)touchPath:(NSArray<NSArray<NSNumber *> *> *)points completion:(void (^)(NSError *_Nullable))completion {
    if (![self available]) return completion(SDError(@"This XCTest can't synthesize events"));
    if (points.count == 0) return completion(SDError(@"No points"));
    NSArray<NSNumber *> *first = points.firstObject;
    id<SDPointerEventPath> path = [[NSClassFromString(@"XCPointerEventPath") alloc]
        initForTouchAtPoint:CGPointMake(first[0].doubleValue, first[1].doubleValue) offset:first[2].doubleValue];
    for (NSUInteger i = 1; i < points.count; i++) {
        NSArray<NSNumber *> *p = points[i];
        [path moveToPoint:CGPointMake(p[0].doubleValue, p[1].doubleValue) atOffset:p[2].doubleValue];
    }
    [path liftUpAtOffset:points.lastObject[2].doubleValue];
    [self perform:path name:@"touch" completion:completion];
}

+ (void)typeText:(NSString *)text completion:(void (^)(NSError *_Nullable))completion {
    if (![self available]) return completion(SDError(@"This XCTest can't synthesize events"));
    id<SDPointerEventPath> path = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTextInput];
    [path typeText:text atOffset:0 typingSpeed:60 shouldRedact:YES];
    [self perform:path name:@"type" completion:completion];
}

+ (void)typeKey:(NSString *)key modifiers:(NSUInteger)modifiers completion:(void (^)(NSError *_Nullable))completion {
    if (![self available]) return completion(SDError(@"This XCTest can't synthesize events"));
    id<SDPointerEventPath> path = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTextInput];
    [path typeKey:key modifiers:modifiers atOffset:0];
    [self perform:path name:@"key" completion:completion];
}

@end
