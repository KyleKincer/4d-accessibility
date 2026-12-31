// The light answers when a project closes while its forms are read, and when an exception meets
// them. No 4D is needed. Each case runs in a process of its own (LightAnswersTests CASE), since the
// failures end the process.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "Activation.h"
#import "DrawnText.h"
#import "FormCatalog.h"
#import "LightAnswers.h"
#include <stdexcept>

static void Fail(const char *message) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
static void Check(BOOL condition, const char *message) { if (!condition) Fail(message); }
static void Pump(NSTimeInterval seconds = 0.05) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    do { @autoreleasepool { [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:end]; } } while (end.timeIntervalSinceNow > 0);
}
static void Until(BOOL (^ready)(void), NSTimeInterval seconds = 5) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!ready() && end.timeIntervalSinceNow > 0) Pump(0.01);
}

// A form object's layer that raises when the bridge reads its name.
static BOOL Raising;
static NSUInteger Raised, Reads;
@interface RaisingLayer : CALayer
@end
@implementation RaisingLayer
- (NSString *)name {
    Reads++;
    if (Raising) { Raised++; [NSException raise:NSInternalInconsistencyException format:@"synthetic"]; }
    return super.name;
}
@end

// A window showing a form, as 4D draws one: a named layer for each object.
static NSWindow *Shown;
static NSView *Form(NSArray<NSArray *> *objects) {
    Shown = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 400, 300) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    Shown.releasedWhenClosed = NO;
    Shown.level = NSStatusWindowLevel;
    [Shown orderFrontRegardless];
    NSView *view = [[NSView alloc] initWithFrame:Shown.contentView.bounds];
    view.wantsLayer = YES;
    [Shown.contentView addSubview:view];
    CALayer *context = [CALayer layer];
    context.name = @"formContext"; context.frame = view.layer.bounds;
    [view.layer addSublayer:context];
    for (NSArray *object in objects) {
        CALayer *layer = [RaisingLayer layer];
        layer.name = object[0]; layer.frame = NSMakeRect(20, [object[1] doubleValue], 200, 60);
        [context addSublayer:layer];
        AXBDrawnTextRecordForTesting(layer, @[object[2]]);
    }
    Pump(0.2);
    return view;
}
static id At(CGFloat y) { return AXBLightElementAtPoint([Shown convertPointToScreen:NSMakePoint(120, y)]); }

static NSString *Folder;
static NSString *Project(NSString *form) {
    NSString *project = [Folder stringByAppendingPathComponent:[form stringByAppendingString:@"/Project"]];
    NSString *at = [project stringByAppendingPathComponent:[@"Sources/Forms/" stringByAppendingString:form]];
    [NSFileManager.defaultManager createDirectoryAtPath:at withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *text = @"{\"pages\":[null,{\"objects\":{\"go\":{\"type\":\"button\",\"width\":200,\"height\":60},\"line\":{\"type\":\"input\",\"width\":200,\"height\":60}}}]}";
    [text writeToFile:[at stringByAppendingPathComponent:@"form.4DForm"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return project;
}
static void Open(NSString *project) { AXBLightEnableForTesting(); AXBFormCatalogSetProjectForTesting(project); }
// In the order the plugin closes a database.
static void Close(void) { AXBFormCatalogShutdown(); AXBLightShutdown(); }
static void Buttons(void) { Form(@[@[@"go", @100, @"Go"], @[@"line", @200, @"Hopper"]]); }
static NSString *Named(void) { return [At(130) accessibilityIdentifier]; }

// Both projects have a form with the same objects, so only the index tells whose form is shown.
static void ReopenCase(void) {
    Buttons();
    dispatch_semaphore_t loading = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0), done = dispatch_semaphore_create(0);
    AXBLightDuringLoadForTesting(^{
        dispatch_semaphore_signal(loading);
        dispatch_semaphore_wait(go, DISPATCH_TIME_FOREVER);
        dispatch_semaphore_signal(done);
    });
    Open(Project(@"Alpha")); Pump();
    Check(!Named(), "there is no answer while the forms are read");
    Check(!dispatch_semaphore_wait(loading, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), "the first project's load is under way");
    Close();
    AXBLightDuringLoadForTesting(nil);
    Open(Project(@"Beta")); Pump();
    Check(!Named(), "nor in the next project, whose forms are not read yet");
    dispatch_semaphore_signal(go);
    Check(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), "the first project's load goes on");
    NSMutableSet *seen = [NSMutableSet new];
    Until(^BOOL { NSString *name = Named(); if (name) [seen addObject:name]; return NO; }, 1);
    printf("named after reopening: %s\n", [[seen.allObjects componentsJoinedByString:@", "] UTF8String]);
    Check([seen isEqual:[NSSet setWithObject:@"axb/Beta/go"]], "only the open project's form is named");
    // Another project whose forms are not asked about before it opens, with an index at hand.
    AXBFormCatalogSetProjectForTesting(Project(@"Gamma"));
    Check(!Named(), "an index of the project before is not used");
    Until(^BOOL { return Named() != nil; });
    Check([Named() isEqual:@"axb/Gamma/go"], "the project's own is");
}
// The plugin turns the answers on before it knows the project.
static void EarlyCase(void) {
    Buttons();
    AXBLightEnableForTesting(); Pump();
    for (int i = 0; i < 20; i++) { (void)Named(); Pump(0.02); }
    AXBFormCatalogSetProjectForTesting(Project(@"Alpha"));
    Until(^BOOL { return [Named() isEqual:@"axb/Alpha/go"]; });
    Check([Named() isEqual:@"axb/Alpha/go"], "a question before the project is known does not leave its forms unnamed");
}
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static id Offered(void) { return [NSApp accessibilityAttributeValue:@"AXBLightAnswers"]; }
#pragma clang diagnostic pop
static void LoadCase(void (^raise)(void)) {
    Buttons();
    __block int loads = 0;
    AXBLightDuringLoadForTesting(^{ loads++; raise(); });
    Open(Project(@"Alpha")); Pump();
    Check([Offered() isEqual:@0], "answers are offered while the forms are read");
    for (int i = 0; i < 50; i++) { Check(!Named(), "a load that failed gives no answer"); (void)Offered(); Pump(0.01); }
    printf("loads after 50 questions: %d\n", loads);
    Check(loads == 1, "it is not tried again for each question");
    Check(!Offered(), "a client is told not to count on answers");
    AXBLightDuringLoadForTesting(nil);
    Close(); Open(Project(@"Beta")); Pump();
    Until(^BOOL { return [Offered() isEqual:@1]; });
    Check([Named() isEqual:@"axb/Beta/go"], "the next project is read");
}
// AppKit asks the application this, by a method it does not declare, when a client starts observing.
@interface NSApplication (Observing)
- (BOOL)accessibilitySupportsNotifications;
@end
static void WatchCase(void) {
    Form(@[@[@"main", @200, @"Delete it?"], @[@"ok", @100, @"Delete"]]);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(keyWindow)), imp_implementationWithBlock(^NSWindow *(id app) { (void)app; return Shown; }));
    Open(Project(@"Alpha")); Pump();
    Check([[AXBLightFocusedElement() accessibilityIdentifier] isEqual:@"axb/message/ok"], "the message's button has the focus");
    (void)[NSApp accessibilitySupportsNotifications];
    Pump(0.3);
    Raising = YES; Pump(1.5); Raising = NO;
    printf("failed checks in 1.5 s: %lu\n", (unsigned long)Raised);
    Check(Raised > 0, "the focus was being checked");
    Check(Raised <= 3, "checks that keep failing stop");
    (void)[NSApp accessibilitySupportsNotifications]; Pump(0.1);
    Raising = YES; Pump(0.5); Raising = NO;
    Check(Raised <= 3, "and are not started again in this project");
    Check([[AXBLightFocusedElement() accessibilityIdentifier] isEqual:@"axb/message/ok"], "a question is still answered");
}
// How often the form is read while one key is handed to the application, before any timer can fire.
static NSUInteger ReadsFor(unsigned short code, NSString *text) {
    NSEvent *key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:Shown.windowNumber
                                     context:nil characters:text charactersIgnoringModifiers:text isARepeat:NO keyCode:code];
    NSUInteger before = Reads;
    [NSApp sendEvent:key];
    return Reads - before;
}
// The keys that end an entry are checked at once, only while a client observes, and no others are.
static void KeysCase(void) {
    Form(@[@[@"main", @200, @"Delete it?"], @[@"ok", @100, @"Delete"]]);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(keyWindow)), imp_implementationWithBlock(^NSWindow *(id app) { (void)app; return Shown; }));
    Open(Project(@"Alpha")); Pump();
    Check(ReadsFor(48, @"\t") == 0 && ReadsFor(36, @"\r") == 0, "without an observer no key is acted on");
    (void)[NSApp accessibilitySupportsNotifications]; Pump(0.3);
    Check(ReadsFor(0, @"a") == 0, "with one, an ordinary key is not");
    for (NSArray *key in @[@[@48, @"\t"], @[@36, @"\r"], @[@76, @"\x03"]]) {
        Check(ReadsFor([key[0] unsignedShortValue], key[1]) > 0, "Tab, Return and Enter are");
        Pump(0.3); // The checks right after it are done.
        Check(ReadsFor(0, @"a") == 0, "and the next entry's keys are not");
    }
    Close(); Pump();
    Check(ReadsFor(48, @"\t") == 0, "nor is any after the answers are turned off");
}
static void HeldCase(void) {
    Buttons();
    Open(Project(@"Alpha")); Pump();
    Until(^BOOL { return Named() != nil; });
    id line = At(230);
    Check([[line accessibilityValue] isEqual:@"Hopper"], "a field has its drawn text");
    Pump(0.05);
    Raising = YES;
    Check([line accessibilityValue] == nil, "a value that cannot be read is not the last one");
    Check(![line isAccessibilityFocused], "nor is the focus claimed");
    Raising = NO; Pump(0.05);
    Check([[line accessibilityValue] isEqual:@"Hopper"], "it is read again when asked for later");
}
// A client may ask whether anything is settable.
static void SettableCase(void) {
    Buttons();
    Open(Project(@"Alpha")); Pump();
    Until(^BOOL { return Named() != nil; });
    NSArray *elements = @[At(130), At(230)];
    [Shown close];
    Form(@[@[@"main", @200, @"Name?"], @[@"box", @150, @"Ada"], @[@"ok", @20, @"OK"]]);
    elements = [elements arrayByAddingObjectsFromArray:@[At(50), At(170)]];
    Check([[elements.lastObject accessibilityIdentifier] isEqual:@"axb/message/box"], "a Request window's field answers");
    // AppKit decides by the setters an element allows, or asks the element itself where it answers.
    // The bridge's own elements do, and that once went round without end.
    Check(![elements.lastObject respondsToSelector:NSSelectorFromString(@"accessibilityIsAttributeSettable:")], "a light answer leaves the question to AppKit");
    for (id element in elements)
        for (NSString *setter in @[@"setAccessibilityFocused:", @"setAccessibilityValue:", @"setAccessibilitySelected:", @"setAccessibilityDisclosed:", @"setAccessibilitySelectedRows:",
                                   @"setAccessibilityEnabled:", @"setAccessibilitySelectedText:", @"setAccessibilitySelectedTextRange:"])
            if ([element isAccessibilitySelectorAllowed:NSSelectorFromString(setter)]) {
                fprintf(stderr, "%s of %s\n", setter.UTF8String, [[element accessibilityIdentifier] UTF8String]);
                Fail("nothing of a light answer is settable");
            }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *name = argc > 1 ? @(argv[1]) : @"";
        NSDictionary<NSString *, dispatch_block_t> *cases = @{
            @"reopen": ^{ ReopenCase(); }, @"early": ^{ EarlyCase(); },
            @"load": ^{ LoadCase(^{ [NSException raise:NSInvalidArgumentException format:@"synthetic"]; }); },
            @"load-cpp": ^{ LoadCase(^{ throw std::length_error("synthetic"); }); },
            @"watch": ^{ WatchCase(); }, @"keys": ^{ KeysCase(); }, @"held": ^{ HeldCase(); }, @"settable": ^{ SettableCase(); }};
        if (!cases[name]) Fail("usage: LightAnswersTests CASE");
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
        [NSApp finishLaunching];
        AXBActivationSetActiveForTesting(NO);
        Folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        cases[name]();
        [NSFileManager.defaultManager removeItemAtPath:Folder error:nil];
        printf("PASS: %s\n", name.UTF8String);
    }
    return 0;
}
