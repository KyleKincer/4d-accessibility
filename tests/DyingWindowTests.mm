// A 4D window can lose its last reference on one of 4D's own threads while a view, NSApp.windows
// or a notification still leads to it. These cases put a window in that state and run the bridge's
// own code against it. Without AXBLive each ends the process in weak_register_no_lock, as in
// production; run one case per process: DyingWindowTests CASE.
#import <Cocoa/Cocoa.h>
#import "Bridge.h"
#import "BridgePrivate.h"
#import "NativeLayout.h"
#import "Activation.h"
#import "MessageDialogs.h"
#import <QuartzCore/QuartzCore.h>
#if __has_include("LightAnswers.h")
#import "LightAnswers.h"
#endif
#import <objc/runtime.h>

static void Fail(const char *message) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
static void Check(BOOL condition, const char *message) { if (!condition) Fail(message); }
static void Pump(NSTimeInterval seconds = 0.05) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    do { @autoreleasepool { [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:end]; } } while (end.timeIntervalSinceNow > 0);
}

// Runs a block as the window is deallocated: it can be reached, and cannot be kept.
@interface DyingWindow : NSWindow
@property(nonatomic, copy) void (^whileDying)(NSWindow *window);
@end
// The window the application says has the keyboard, dying or not.
static __unsafe_unretained NSWindow *KeyWindow;
@implementation DyingWindow
- (BOOL)isVisible { return KeyWindow == self || super.isVisible; }
- (void)dealloc {
    void (^block)(NSWindow *) = _whileDying;
    _whileDying = nil;
    if (block) block(self);
}
@end

template <typename W> static W *Make(NSString *title) {
    W *window = [[W alloc] initWithContentRect:NSMakeRect(150, 200, 400, 200) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                       backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.title = title;
    return window;
}
static void PaintTabs(NSView *view) {
    @autoreleasepool {
        NSSegmentedCell *cell = [NSSegmentedCell new];
        cell.segmentCount = 3;
        for (NSInteger i = 0; i < 3; i++) { [cell setWidth:50 forSegment:i]; [cell setLabel:@"Tab" forSegment:i]; }
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef bitmap = CGBitmapContextCreate(NULL, 400, 100, 8, 0, space, kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(space);
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:bitmap flipped:NO];
        CGContextTranslateCTM(bitmap, 0, 20);
        [cell drawWithFrame:NSMakeRect(20, 0, 180, 24) inView:view];
        [NSGraphicsContext restoreGraphicsState];
        CGContextRelease(bitmap);
    }
}
static NSDictionary *Snapshot(NSInteger revision, NSString *value) {
    return @{@"version": @1, @"revision": @(revision), @"label": @"Dialog", @"enabled": @YES, @"nodes": @[
        @{@"id": @"ok", @"objectName": @"ok", @"role": @"button", @"label": @"OK", @"value": @"", @"frame": @[@20, @20, @80, @24], @"enabled": @YES, @"visible": @YES, @"focused": @NO, @"actions": @[@"press"]},
        @{@"id": @"note", @"objectName": @"note", @"role": @"text", @"label": @"Rate", @"value": value, @"frame": @[@20, @60, @200, @20], @"enabled": @YES, @"visible": @YES, @"focused": @NO, @"actions": @[]}]};
}
static NSDictionary *Parse(NSString *json) { return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]; }
static NSString *Open(NSWindow *window, NSInteger windowID) {
    NSDictionary *result = Parse(AXBOpen(windowID, 1, (__bridge void *)window));
    Check([result[@"ok"] boolValue], "session opens");
    return result[@"session"];
}
static void Describe(NSWindow *window, NSInteger windowID, NSString *session, NSInteger revision, NSString *value) {
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:@{@"snapshot": Snapshot(revision, value)} options:0 error:nil];
    NSString *reply = AXBExchange(windowID, 1, (__bridge void *)window, session, [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding]);
    if (![Parse(reply)[@"ok"] boolValue]) Fail(reply.UTF8String);
}
static AXBWindowView *BridgeView(NSView *root);
static AXBWindowView *Published(NSWindow *window) {
    for (int i = 0; i < 100 && BridgeView(window.contentView).nodes.count != 2; i++) Pump();
    return BridgeView(window.contentView);
}
static AXBWindowView *BridgeView(NSView *root) {
    if ([root isKindOfClass:AXBWindowView.class]) return (AXBWindowView *)root;
    for (NSView *view in root.subviews) if (AXBWindowView *found = BridgeView(view)) return found;
    return nil;
}
// The view a drawing thread still holds, in a window whose last reference goes.
static NSView *Dying(void (^whileDying)(NSWindow *window), void (^prepare)(DyingWindow *window) = nil) {
    __block NSView *kept;
    __block BOOL ran = NO;
    @autoreleasepool {
        DyingWindow *window = Make<DyingWindow>(@"Dialog");
        kept = window.contentView;
        if (prepare) prepare(window);
        window.whileDying = ^(NSWindow *dying) { ran = YES; whileDying(dying); };
    }
    for (int i = 0; i < 40 && !ran; i++) Pump();
    // AppKit itself sometimes keeps a window that was on screen for good: a plain window, with no
    // bridge in the process, in 6 of 90 runs. Nothing was tested then; the driver runs the case again.
    if (!ran) { fprintf(stderr, "AppKit kept the window\n"); exit(75); }
    return kept;
}

// The production stack: another window's queued refresh drains a paint made in a closing window.
static void PaintCase(void) {
    NSWindow *open = Make<NSWindow>(@"Main");
    [open orderFront:nil];
    NSString *session = Open(open, 71);
    Describe(open, 71, session, 1, @"$5"); Pump();
    AXBWindowView *view = Published(open);
    Check(view.nodes.count == 2, "the open window is published");
    __block BOOL reached = NO;
    Dying(^(NSWindow *window) {
        NSView *canvas = window.contentView;
        PaintTabs(canvas);
        Check(canvas.window == window, "the dying window is still its view's window");
        reached = YES;
        [view refresh];
    });
    Check(reached, "the refresh met the dying window");
    Describe(open, 71, session, 2, @"$6"); Pump();
    Check(view.nodes.count == 2 && view.live, "the open window is still published");
}
// The last reference goes on another thread while the main thread is busy, as when a 4D process
// lets go of a window. Reports whether AppKit left the window waiting for the main thread to
// deallocate it: until then every queued refresh can meet it, not only one that races.
static void OffMainCase(void) {
    NSWindow *open = Make<NSWindow>(@"Main");
    [open orderFront:nil];
    NSString *session = Open(open, 73);
    Describe(open, 73, session, 1, @"$5"); Pump();
    AXBWindowView *view = Published(open);
    __block BOOL deallocated = NO, onMain = NO;
    __block CFTypeRef last;
    NSView *canvas;
    @autoreleasepool {
        DyingWindow *window = Make<DyingWindow>(@"Dialog");
        canvas = window.contentView;
        PaintTabs(canvas);
        window.whileDying = ^(NSWindow *dying) { (void)dying; deallocated = YES; onMain = NSThread.isMainThread; };
        last = CFBridgingRetain(window);
    }
    dispatch_semaphore_t released = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool { CFRelease(last); } dispatch_semaphore_signal(released); }];
    dispatch_semaphore_wait(released, DISPATCH_TIME_FOREVER);
    BOOL waiting = !deallocated;
    fprintf(stderr, "off-main release: window %s, its view's window is %s\n", waiting ? "still allocated" : "already deallocated", canvas.window ? "set" : "nil");
    [view refresh];
    Pump(0.2);
    fprintf(stderr, "deallocated: %s, on the main thread: %s\n", deallocated ? "yes" : "no", onMain ? "yes" : "no");
    Check(view.nodes.count == 2, "the open window is still published");
}
static void ObserveCase(void) { Dying(^(NSWindow *window) { AXBLayoutObserve(window); AXBLayoutForget(window); }); }
// The refreshed window is itself the one going away, with everything its accessibility answers.
static void RefreshCase(void) {
    __block AXBWindowView *view;
    Dying(^(NSWindow *window) {
        Check(view.window == window, "the bridge's view is still in the dying window");
        Check(!view.liveWindow, "a dying window is not handed out");
        [view refresh];
        [view refreshNativeRoot];
        [view refreshComboPopup];
        Check(![view.element accessibilityWindow] && ![view.nodes.firstObject accessibilityWindow] && ![view.nodes.firstObject accessibilityTopLevelUIElement],
              "accessibility never answers with a dying window");
        [view invalidate];
    }, ^(DyingWindow *window) {
        [window orderFront:nil];
        NSString *session = Open(window, 72);
        Describe(window, 72, session, 1, @"$5"); Pump();
        view = Published(window);
        Check(view.nodes.count == 2, "the closing window was published");
        [window orderOut:nil]; Pump();
    });
}
// Dormant, in every 4D process: the wake sentinel's table is keyed by each window that updates.
static void SentinelCase(void) {
    Dying(^(NSWindow *window) { [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidUpdateNotification object:window]; });
}

#if __has_include("LightAnswers.h")
// Dormant, a client asks what has the focus while 4D lets go of the window that had it.
static void LightCase(void) {
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(keyWindow)), imp_implementationWithBlock(^NSWindow *(id app) { (void)app; return KeyWindow; }));
    Dying(^(NSWindow *window) {
        KeyWindow = window;
        @autoreleasepool { Check(AXBLightFocusedElement() == nil, "a dying window is not described"); }
        KeyWindow = nil;
    }, ^(DyingWindow *window) {
        NSView *view = [[NSView alloc] initWithFrame:window.contentView.bounds];
        view.wantsLayer = YES;
        [window.contentView addSubview:view];
        CALayer *form = [CALayer layer];
        form.name = @"formContext"; form.frame = view.layer.bounds;
        [view.layer addSublayer:form];
        for (NSString *name in @[@"main", @"ok"]) {
            CALayer *layer = [CALayer layer];
            layer.name = name; layer.frame = NSMakeRect(20, 20, 80, 24);
            [form addSublayer:layer];
        }
        KeyWindow = window;
        Check([[AXBLightFocusedElement() accessibilityIdentifier] isEqual:@"axb/message/ok"], "the window is described while it is open");
        KeyWindow = nil;
    });
}
#else
static void LightCase(void) { Fail("no light answers"); }
#endif

// Dialogs opened, drawn and closed beside a window that stays open, as in production: each last
// reference goes on another thread, at a random moment around the main thread's queued refreshes.
// Nothing here calls the bridge's refresh; its own main-queue blocks meet the dying windows.
static void ChurnCase(int rounds) {
    NSWindow *open = Make<NSWindow>(@"Main");
    [open orderFront:nil];
    NSString *session = Open(open, 1);
    dispatch_queue_t worker = dispatch_queue_create("last reference", DISPATCH_QUEUE_SERIAL);
    NSMutableArray *canvases = [NSMutableArray new];
    int handed = 0;
    for (int round = 0; round < rounds; round++) {
        __block CFTypeRef last;
        @autoreleasepool {
            NSInteger identifier = 100 + round;
            NSWindow *window = Make<NSWindow>(@"Dialog");
            [window orderFront:nil];
            NSString *child = Open(window, identifier);
            Describe(window, identifier, child, 1, @"$1");
            Pump(0.003);
            [canvases addObject:window.contentView];
            if (canvases.count > 4) [canvases removeObjectAtIndex:0];
            PaintTabs(window.contentView);
            [window close];
            // Closing read that paint. One made after it waits for the next refresh of any window.
            PaintTabs(window.contentView);
            last = CFBridgingRetain(window);
        }
        // AppKit keeps a window that was on screen for a few more passes of the run loop.
        for (int i = 0; i < 200 && CFGetRetainCount(last) > 1; i++) Pump(0.002);
        if (CFGetRetainCount(last) == 1) handed++;
        Describe(open, 1, session, round + 1, @(round).stringValue);
        useconds_t delay = arc4random_uniform(300);
        dispatch_async(worker, ^{ usleep(delay); CFRelease(last); });
        usleep(arc4random_uniform(300));
        Pump(0.003);
    }
    dispatch_sync(worker, ^{});
    [canvases removeAllObjects];
    Pump(0.2);
    fprintf(stderr, "last references dropped off the main thread: %d of %d\n", handed, rounds);
    Check(handed > rounds / 2, "the churn drops last references off the main thread");
    Check(Published(open).nodes.count == 2, "the window that stayed open is still published");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *name = argc > 1 ? @(argv[1]) : @"";
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
        [NSApp finishLaunching];
        AXBInitialize(); Pump();
        if ([name isEqual:@"sentinel"]) SentinelCase();
        else if ([name isEqual:@"light"]) LightCase();
        else {
            AXBActivationSetActiveForTesting(YES); Pump();
            if ([name isEqual:@"paint"]) PaintCase();
            else if ([name isEqual:@"offmain"]) OffMainCase();
            else if ([name isEqual:@"observe"]) ObserveCase();
            else if ([name isEqual:@"refresh"]) RefreshCase();
            else if ([name isEqual:@"churn"]) ChurnCase(argc > 2 ? atoi(argv[2]) : 40);
            else Fail("usage: DyingWindowTests paint|offmain|observe|refresh|sentinel|light|churn [ROUNDS]");
        }
        AXBShutdown(); Pump();
        printf("PASS: %s\n", name.UTF8String);
    }
    return 0;
}
