// Failures and slowdowns found by reading the whole bridge after the dying-window crash. Each case
// runs in a process of its own (StabilityTests CASE), since several of them end the process.
#import <Cocoa/Cocoa.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "Bridge.h"
#import "BridgePrivate.h"
#import "NativeLayout.h"
#import "Activation.h"
#import "DrawnText.h"
#import "FormCatalog.h"
#import "GenericForms.h"
#import "Grid.h"
#import "InternalTable.h"
#import "InternalForms.h"
#if __has_include("WatchRetry.h")
#include "WatchRetry.h"
#endif

extern "C" CTLineRef AXBTestHostLine(CFAttributedStringRef text);
static void Fail(const char *message) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
static void Check(BOOL condition, const char *message) { if (!condition) Fail(message); }
static NSTimeInterval Now(void) { return NSProcessInfo.processInfo.systemUptime; }
static void Pump(NSTimeInterval seconds = 0.05) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    do { @autoreleasepool { [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:end]; } } while (end.timeIntervalSinceNow > 0);
}
static void Until(BOOL (^ready)(void), NSTimeInterval seconds = 5) {
    NSTimeInterval end = Now() + seconds;
    while (!ready() && Now() < end) Pump(0.01);
}
static NSWindow *Make(NSString *title) {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(150, 200, 900, 700) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                     backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.title = title;
    [window orderFront:nil];
    return window;
}
static NSDictionary *Parse(NSString *json) { return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]; }
static NSString *Open(NSWindow *window, NSInteger windowID) {
    NSDictionary *result = Parse(AXBOpen(windowID, 1, (__bridge void *)window));
    Check([result[@"ok"] boolValue], "session opens");
    return result[@"session"];
}
static NSDictionary *Exchange(NSWindow *window, NSInteger windowID, NSString *session, NSDictionary *envelope) {
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:envelope options:0 error:nil];
    NSString *reply = AXBExchange(windowID, 1, (__bridge void *)window, session, [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding]);
    NSDictionary *result = Parse(reply);
    if (![result[@"ok"] boolValue]) Fail(reply.UTF8String);
    return result;
}
static NSDictionary *Snapshot(NSArray *nodes) { return @{@"version": @1, @"revision": @1, @"label": @"Form", @"enabled": @YES, @"nodes": nodes}; }
static AXBWindowView *BridgeView(NSView *root) {
    if ([root isKindOfClass:AXBWindowView.class]) return (AXBWindowView *)root;
    for (NSView *view in root.subviews) if (AXBWindowView *found = BridgeView(view)) return found;
    return nil;
}
// Draw in a view as 4D does, into a bitmap of its own.
static void DrawingIn(CGFloat y, dispatch_block_t draw) {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, 400, 100, 8, 0, space, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:bitmap flipped:NO];
    CGContextTranslateCTM(bitmap, 0, y);
    draw();
    [NSGraphicsContext restoreGraphicsState];
    CGContextRelease(bitmap);
}
// Pop-up cells at distinct places in a view, as in a list box's column.
static NSTimeInterval PaintPopups(NSView *view, NSUInteger first, NSUInteger count) {
    __block NSTimeInterval took = 0;
    DrawingIn(0, ^{
        NSPopUpButtonCell *cell = [[NSPopUpButtonCell alloc] initTextCell:@"Open" pullsDown:NO];
        NSTimeInterval began = Now();
        for (NSUInteger i = first; i < first + count; i++) @autoreleasepool {
            // One transform for all, so only the horizontal middle tells their places apart.
            [cell drawWithFrame:NSMakeRect(1000 + i * 90, 1000, 80, 22) inView:view];
        }
        took = Now() - began;
    });
    return took;
}

// Dormant, as in every 4D without an assistive technology: no draw may pay for the ones before it.
static void DrawsCase(void) {
    NSWindow *window = Make(@"Draws");
    AXBLayoutObserve(window);
    PaintPopups(window.contentView, 0, 2000); // Warm AppKit's own caches.
    // The same draws, with nothing pending and with the list full, alternately; the fastest of each.
    NSTimeInterval empty = DBL_MAX, full = DBL_MAX;
    for (int i = 0; i < 30; i++) {
        AXBLayoutObserve(window); // Drains what is pending.
        empty = MIN(empty, PaintPopups(window.contentView, 600, 20));
        PaintPopups(window.contentView, 0, 512);
        full = MIN(full, PaintPopups(window.contentView, 600, 20));
    }
    double added = (full - empty) / 20 * 1e6;
    printf("a draw takes %.0f us, and %.0f us more with 512 pending\n", empty / 20 * 1e6, added);
    Check(added < 20, "a full list of pending paints does not slow drawing");
}
// Attaching to a window drains every pending paint on the main thread, and a tab reads them back.
static void LayoutsCase(void) {
    NSWindow *window = Make(@"Layouts");
    AXBLayoutObserve(window);
    PaintPopups(window.contentView, 0, 512);
    NSTimeInterval began = Now();
    AXBLayoutObserve(window);
    NSTimeInterval attach = Now() - began;
    NSString *request = @"{\"frame\":[1,2,30,20],\"count\":1}";
    began = Now();
    for (int i = 0; i < 20; i++) (void)AXBReadNativeLayout((__bridge void *)window, request);
    NSTimeInterval read = (Now() - began) / 20;
    printf("attaching with 512 paints: %.1f ms; reading a layout: %.2f ms\n", attach * 1000, read * 1000);
    Check(read < 0.0003, "reading a layout does not compare every pair of paints");
}
// 4D runs these outside the plugin's own guard.
static void RequestCase(void) {
    NSWindow *window = Make(@"Request");
    AXBLayoutObserve(window);
    unichar half = 0xD83D;
    NSString *cut = [NSString stringWithCharacters:&half length:1];
    Check([Parse(AXBReadNativeLayout((__bridge void *)window, cut))[@"error"] isEqual:@"invalidLayoutRequest"], "half a character is an invalid request");
    AXBFormCatalogSetProjectForTesting(NSTemporaryDirectory());
    Check(![Parse(AXBFormCatalogMetadataJSON(0, cut))[@"found"] boolValue], "half a character names no form");
}
// Only what a window supplies is replaced: the settable path is the element's own.
@interface AXBSettableElement : AXBInternalFormElement
@end
@implementation AXBSettableElement
- (BOOL)isAccessibilityElement { return YES; }
- (BOOL)isAccessibilityEnabled { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityTextFieldRole; }
@end
// An accessibility client may ask whether anything is settable.
static void SettableCase(void) {
    // Every write is refused in an inactive application, before the elements are asked.
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), imp_implementationWithBlock(^BOOL(id app) { (void)app; return YES; }));
    Check(NSApp.isActive && AXBActionsAllowed(), "writes are allowed");
    NSWindow *window = Make(@"Settable");
    NSString *session = Open(window, 81);
    NSDictionary *(^node)(NSString *, NSString *, NSString *) = ^(NSString *identifier, NSString *role, NSString *parent) {
        NSMutableDictionary *result = [@{@"id": identifier, @"objectName": identifier, @"role": role, @"label": identifier, @"value": @"", @"frame": @[@20, @20, @200, @24],
            @"enabled": @YES, @"visible": @YES, @"focused": @NO, @"actions": @[]} mutableCopy];
        if (parent) [result addEntriesFromDictionary:@{@"parent": parent, @"index": @0, @"selected": @NO}];
        return result;
    };
    Exchange(window, 81, session, @{@"snapshot": Snapshot(@[node(@"table", @"table", nil), node(@"row", @"row", @"table")])});
    Until(^{ return (BOOL)(BridgeView(window.contentView).nodes.count == 2); });
    NSMutableArray *elements = [BridgeView(window.contentView).nodes mutableCopy];
    Check(elements.count == 2, "the form is published");
    // A table 4D draws, with its row and cell.
    AXBInternalTable *table = [AXBInternalTable new];
    CALayer *layer = [CALayer layer];
    table.layer = layer;
    [table updateWithModel:@{@"columns": @[@{@"header": @"Rate", @"x": @0, @"width": @100}],
                             @"rows": @[@{@"cells": @[@"Ground"], @"area": [NSValue valueWithRect:NSMakeRect(0, 0, 100, 20)], @"selected": @NO}]}];
    Check(table.accessibilityRows.count == 1, "the drawn table has its row");
    [elements addObjectsFromArray:@[table, table.accessibilityRows.firstObject, [table accessibilityCellForColumn:0 row:0]]];
    // A text box 4D draws, as in its Request window, in each state it can have.
    AXBInternalFormOverlay *overlay = [AXBInternalFormOverlay new];
    AXBSettableElement *field = [AXBSettableElement new];
    field.owner = overlay; field.layer = layer; field.editable = YES;
    [elements addObject:field];
    for (id element in elements)
        for (NSString *attribute in @[NSAccessibilityFocusedAttribute, NSAccessibilityValueAttribute, NSAccessibilitySelectedAttribute,
                                      NSAccessibilityDisclosingAttribute, NSAccessibilitySelectedRowsAttribute,
                                      NSAccessibilitySelectedTextAttribute, NSAccessibilitySelectedTextRangeAttribute]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            (void)[element accessibilityIsAttributeSettable:attribute];
#pragma clang diagnostic pop
        }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Check([field accessibilityIsAttributeSettable:NSAccessibilityValueAttribute] && [field accessibilityIsAttributeSettable:NSAccessibilityFocusedAttribute], "a drawn text box can be written");
    Check(![field accessibilityIsAttributeSettable:NSAccessibilitySelectedTextAttribute], "its selection cannot");
#pragma clang diagnostic pop
}
// A form archive nobody checked: an entry with no form name, and a width that is null.
static void ArchiveCase(void) {
    NSDictionary *forms = AXBGenericFormsArchivedFormsForTesting(@(getenv("AXB_TEST_MALFORMED_ARCHIVE")));
    Check(forms.count == 1 && forms[@"Real"], "only the named form is read");
    Check(![forms[@"Real"][@"go"][@"width"] isKindOfClass:NSNull.class], "a null property is absent");
}
// An exception in main-thread work must cost that work, not the application.
static void ExceptionCase(void) {
    __block BOOL later = NO;
    AXBRunOnMain(^{ [NSException raise:NSInvalidArgumentException format:@"synthetic"]; });
    AXBRunOnMain(^{ later = YES; });
    Until(^{ return later; });
    Check(later, "work after the failed block still runs");
}
static void NamesCase(void) {
    uint64_t before = 0, latest = 0;
    AXBNoteObjectChange(@"first");
    (void)AXBObjectsChangedSince(0, 256, &before);
    for (int i = 0; i < 200000; i++) @autoreleasepool { AXBNoteObjectChange([NSString stringWithFormat:@"generated %d", i]); }
    Check(!AXBObjectsChangedSince(before, 256, &latest), "too many changes describe the whole form");
    AXBNoteObjectChange(@"one more");
    Check([AXBObjectsChangedSince(latest, 256, &latest) isEqual:@[@"one more"]], "a change after that is named");
    NSTimeInterval began = Now();
    for (int i = 0; i < 100; i++) (void)AXBObjectsChangedSince(latest, 256, &latest);
    double each = (Now() - began) / 100 * 1000;
    printf("asking what changed after 200,000 names: %.2f ms\n", each);
    Check(each < 2, "asking what changed does not grow with every name ever seen");
}
// Closing a database while the main thread is busy, then opening another, must leave the new one working.
static void ReopenCase(void) {
    NSWindow *window = Make(@"Reopen");
    dispatch_semaphore_t reopened = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool { AXBShutdown(); AXBInitialize(); } dispatch_semaphore_signal(reopened); }];
    // Hold the main thread until the shutdown has given up waiting for it.
    dispatch_semaphore_wait(reopened, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    Pump(0.5);
    AXBLayoutObserve(window);
    DrawingIn(20, ^{
        NSSegmentedCell *cell = [NSSegmentedCell new];
        cell.segmentCount = 2;
        for (NSInteger i = 0; i < 2; i++) { [cell setWidth:50 forSegment:i]; [cell setLabel:@"Tab" forSegment:i]; }
        [cell drawWithFrame:NSMakeRect(20, 0, 120, 24) inView:window.contentView];
    });
    NSString *reply = AXBReadNativeLayout((__bridge void *)window, @"{\"frame\":[20,20,120,24],\"count\":2}");
    if (![Parse(reply)[@"ok"] boolValue]) Fail(reply.UTF8String);
}
// Work a closed database left waiting for an assistive technology must not run in the next one.
static void PendingCase(void) {
    __block BOOL old = NO, current = NO;
    AXBWhenActive(^{ old = YES; });
    dispatch_semaphore_t reopened = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool { AXBShutdown(); AXBInitialize(); AXBWhenActive(^{ current = YES; }); } dispatch_semaphore_signal(reopened); }];
    dispatch_semaphore_wait(reopened, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    AXBActivationNoteRequest();
    Until(^{ return current; });
    Check(current, "the open database's work runs");
    Check(!old, "the closed database's work does not");
}
#ifdef AXB_HAS_DELIVER
// Opening another project while the last one's cleanup waits must not keep the other's forms.
static void ProjectCase(void) {
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *(^project)(NSString *, NSString *) = ^(NSString *name, NSString *form) {
        NSString *path = [folder stringByAppendingPathComponent:name], *at = [path stringByAppendingPathComponent:[@"Sources/Forms/" stringByAppendingString:form]];
        [NSFileManager.defaultManager createDirectoryAtPath:at withIntermediateDirectories:YES attributes:nil error:nil];
        [@"{\"pages\":[null,{\"objects\":{\"go\":{\"type\":\"button\"}}}]}" writeToFile:[at stringByAppendingPathComponent:@"form.4DForm"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return path;
    };
    NSString *first = project(@"First/Project", @"Alpha"), *second = project(@"Second/Project", @"Beta");
    CFAttributedStringRef text = CFAttributedStringCreate(NULL, CFSTR("x"), NULL);
    CFRelease(AXBTestHostLine(text)); CFRelease(text);
    AXBGenericFormsInitialize(first);
    Until(^{ return [AXBGenericFormsNamesForTesting() containsObject:@"Alpha"]; });
    Check([AXBGenericFormsNamesForTesting() containsObject:@"Alpha"], "the first project's forms are read");
    AXBGenericFormsInitialize(second);
    Until(^{ return [AXBGenericFormsNamesForTesting() containsObject:@"Beta"]; });
    Check([AXBGenericFormsNamesForTesting() isEqual:@[@"Beta"]], "only the open project's forms are used");
    // Closed and opened again before the main thread came round: the last one opened counts.
    AXBGenericFormsInitialize(first); AXBGenericFormsInitialize(second);
    Pump(1);
    Check([AXBGenericFormsNamesForTesting() isEqual:@[@"Beta"]], "the last project opened keeps its forms");
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}
#else
static void ProjectCase(void) { Fail("no reset between projects"); }
#endif
// Many redraws while the main thread is busy need one pass over the layers they touched.
static void RedrawsCase(void) {
    CFAttributedStringRef text = CFAttributedStringCreate(NULL, CFSTR("x"), NULL);
    CFRelease(AXBTestHostLine(text)); CFRelease(text); // Keeps the host image linked.
    Check(AXBDrawnTextAvailable(), "the test host's drawing is observed");
    CALayer *layer = [CALayer layer], *other = [CALayer layer];
    layer.name = @"rates"; other.name = @"rates";
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, 8, 8, 8, 0, space, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGImageRef first = CGBitmapContextCreateImage(bitmap), second = CGBitmapContextCreateImage(bitmap);
    AXBDrawnTextRecordImageForTesting(first, @[@"Ground"]); AXBDrawnTextRecordImageForTesting(second, @[@"Air"]);
    __block NSUInteger calls = 0;
    NSMutableSet *seen = [NSMutableSet new];
    AXBDrawnTextSetObserver(@"test", [NSSet setWithObject:@"rates"], ^(CALayer *changed) { calls++; [seen addObject:[NSValue valueWithNonretainedObject:changed]]; });
    dispatch_sync(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        for (int i = 0; i < 5000; i++) @autoreleasepool { layer.contents = (__bridge id)(i % 2 ? first : second); }
        other.contents = (__bridge id)first;
    });
    Pump(0.5);
    printf("observer calls for 5,001 redraws of two layers: %lu\n", (unsigned long)calls);
    Check(seen.count == 2 && calls == 2, "each redrawn layer is reported once");
    layer.contents = (__bridge id)first; Pump(0.2);
    Check(calls == 3, "a redraw after the pass is reported too");
}

// An idle form whose list box shows more pages than one exchange carries must go quiet.
static void GridCase(void) {
    NSWindow *window = Make(@"Grid");
    NSString *session = Open(window, 82);
    NSMutableArray *rows = [NSMutableArray new], *columns = [NSMutableArray new];
    NSMutableDictionary *frames = [NSMutableDictionary new];
    for (int c = 0; c < 24; c++) [columns addObject:@{@"id": [NSString stringWithFormat:@"c%d", c], @"label": @"Column", @"enabled": @YES, @"editable": @NO}];
    for (int r = 0; r < 64; r++) {
        NSString *row = [NSString stringWithFormat:@"r%d", r];
        [rows addObject:row];
        NSMutableDictionary *cells = [NSMutableDictionary new];
        for (int c = 0; c < 24; c++) cells[columns[c][@"id"]] = @[@(20 + c * 30), @(20 + r * 10), @30, @10];
        frames[row] = cells;
    }
    NSDictionary *grid = @{@"generation": @"one", @"order": @1, @"rows": rows, @"columns": columns, @"visible": rows, @"frames": frames,
        @"selected": @[], @"disabled": @[], @"actions": @{@"select": @YES, @"reveal": @YES}};
    NSDictionary *snapshot = Snapshot(@[@{@"id": @"list", @"role": @"table", @"label": @"List", @"value": @"", @"visible": @YES, @"enabled": @YES,
        @"frame": @[@20, @20, @800, @660], @"grid": grid}]);
    NSArray *pages = @[];
    NSUInteger last = 0, exchanges = 0;
    NSTimeInterval began = Now();
    NSMutableSet *loaded = [NSMutableSet new];
    while (Now() - began < 12) {
        Pump(0.3); // What a form on a loaded machine takes between descriptions.
        // A description that read pages asks for another, which delivers them.
        if (!pages.count && !AXBRefreshDue(session)) continue;
        exchanges++;
        last = (NSUInteger)(Now() - began);
        NSDictionary *reply = Exchange(window, 82, session, @{@"snapshot": snapshot, @"gridPages": pages});
        NSMutableArray *read = [NSMutableArray new];
        for (NSDictionary *request in reply[@"gridRequests"]) {
            NSMutableArray *values = [NSMutableArray new];
            for (NSUInteger r = 0; r < [request[@"rowCount"] unsignedIntegerValue]; r++) {
                NSString *row = rows[[request[@"row"] unsignedIntegerValue] + r];
                NSMutableArray *cells = [NSMutableArray new];
                for (NSUInteger c = 0; c < [request[@"columnCount"] unsignedIntegerValue]; c++)
                    [cells addObject:@{@"column": columns[[request[@"column"] unsignedIntegerValue] + c][@"id"], @"value": row, @"enabled": @YES, @"editable": @NO}];
                [values addObject:@{@"id": row, @"cells": cells}];
            }
            [read addObject:@{@"node": @"list", @"generation": @"one", @"order": @1, @"row": request[@"row"], @"column": request[@"column"], @"rows": values}];
            [loaded addObject:@[request[@"row"], request[@"column"]]];
        }
        pages = read;
    }
    printf("exchanges in 12 s: %lu, the last after %lu s; pages read: %lu of 12\n", (unsigned long)exchanges, (unsigned long)last, (unsigned long)loaded.count);
    Check(loaded.count == 12, "every visible page is read");
    Check(last < 8, "an unchanged form stops being described");
    // A change reads the visible pages again.
    [loaded removeAllObjects];
    AXBNoteChange(AXBChangeSignificant);
    for (int i = 0; i < 12; i++) {
        Pump(0.3);
        if (!AXBRefreshDue(session)) continue;
        for (NSDictionary *request in Exchange(window, 82, session, @{@"snapshot": snapshot, @"gridPages": @[]})[@"gridRequests"]) [loaded addObject:@[request[@"row"], request[@"column"]]];
    }
    Check(loaded.count > 0, "a change reads the visible values again");
}

// A press the bridge delivers can open a dialog, whose modal loop then runs inside that delivery.
// The dialog's own form must attach while it is open, not once it closes.
static void DescribedWhileModal(void (^deliver)(dispatch_block_t), NSInteger windowID) {
    NSWindow *dialog = Make(@"Modal");
    __block BOOL finished = NO, attached = NO;
    deliver(^{
        NSString *session = Open(dialog, windowID);
        Exchange(dialog, windowID, session, @{@"snapshot": Snapshot(@[@{@"id": @"ok", @"objectName": @"ok", @"role": @"button", @"label": @"OK", @"value": @"", @"frame": @[@20, @20, @80, @24],
            @"enabled": @YES, @"visible": @YES, @"focused": @NO, @"actions": @[@"press"]}])});
        NSTimeInterval end = Now() + 2;
        while (Now() < end && !attached) {
            [NSRunLoop.mainRunLoop runMode:NSModalPanelRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            attached = BridgeView(dialog.contentView).nodes.count == 1;
        }
        finished = YES;
    });
    Until(^{ return finished; });
    Check(attached, "the dialog is described while it is open");
}
static void ModalCase(void) {
    DescribedWhileModal(^(dispatch_block_t block) { dispatch_async(dispatch_get_main_queue(), block); }, 83);
#ifdef AXB_HAS_DELIVER
    // The bridge's own input delivery, with work already queued behind it.
    DescribedWhileModal(^(dispatch_block_t block) { AXBDeliverOnMain(block); }, 84);
    __block BOOL drained = NO, finished = NO, behind = NO;
    AXBDeliverOnMain(^{
        NSTimeInterval end = Now() + 2;
        while (Now() < end && !(drained && behind)) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        finished = YES;
    });
    AXBRunOnMain(^{ behind = YES; });
    dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
    Until(^{ return finished; });
    Check(drained && behind, "input that runs a modal loop holds up neither the main queue nor queued blocks");
#endif
}

// A window whose content view 4D replaces is still open: its session must not go.
static void ReplacedCase(void) {
    NSWindow *window = Make(@"Replaced");
    NSString *session = Open(window, 85);
    Exchange(window, 85, session, @{@"snapshot": Snapshot(@[])});
    Until(^{ return (BOOL)(BridgeView(window.contentView) != nil); });
    window.contentView = [NSView new];
#ifdef AXB_HAS_DELIVER
    AXBDetachWithoutWindow();
#endif
    Pump(0.1);
    Check(AXBWindowHasSession((__bridge void *)window), "an open window keeps its session");
    Exchange(window, 85, session, @{@"snapshot": Snapshot(@[])});
    Until(^{ return (BOOL)(BridgeView(window.contentView) != nil); });
    Check(BridgeView(window.contentView) != nil, "the form is described in the new content view");
}
// 4D can release a window without closing it: no notification says so.
static void GoneCase(void) {
    for (int i = 0; i < 100; i++) @autoreleasepool {
        NSWindow *window = Make(@"Gone");
        NSDictionary *result = nil;
        for (int attempt = 0; attempt < 3 && ![result[@"ok"] boolValue]; attempt++) { result = Parse(AXBOpen(200 + i, 1, (__bridge void *)window)); Pump(0.01); }
        if (![result[@"ok"] boolValue]) { printf("window %d: %s\n", i + 1, [result[@"error"] UTF8String]); Fail("a new window can still be described"); }
        Exchange(window, 200 + i, result[@"session"], @{@"snapshot": Snapshot(@[])});
        Until(^{ return (BOOL)(BridgeView(window.contentView) != nil); });
        [window orderOut:nil];
        window = nil;
    }
}

static void RetryCase(void) {
#if __has_include("WatchRetry.h")
    AXBWatchRetry plain;
    int asked = 0;
    for (double t = 0; t < 60; t += 0.3) asked += plain.shouldAsk(t);
    Check(asked == 6, "a window that never attaches is asked a few times");
    plain.renew();
    Check(plain.shouldAsk(61), "and again once it comes forward");
    // Each start fails at once: attach, then lose the session by the next pass.
    AXBWatchRetry failing;
    asked = 0;
    for (double t = 1; t < 601; t += 0.6) {
        if (failing.shouldAsk(t)) { asked++; failing.sawSession(t + 0.3); }
        failing.renew(); // Its error window takes the focus and gives it back every time.
    }
    printf("restarts of a failing form in 10 minutes: %d\n", asked);
    Check(asked > 8 && asked < 20, "a failing form's restarts slow to one a minute");
    // Forms changing in place under one window, each lasting a while.
    AXBWatchRetry healthy;
    for (double t = 1; t < 100; t += 5) {
        Check(healthy.shouldAsk(t), "the next form in the window attaches at once");
        for (double s = 0.3; s < 4.8; s += 0.3) healthy.sawSession(t + s);
    }
    // A form with an area of its own: the area goes first, then the watcher may start it.
    AXBAreaFirst area;
    Check(area.wait(1, 10) && area.wait(1, 10.6), "the watcher leaves a form to its area at first");
    Check(!area.wait(1, 11.1) && !area.wait(1, 11.4), "but not once the area has had its chance");
    Check(area.wait(2, 11.4), "each window has its own head start");
    Check(area.wait(1, 30), "a later form in the same window has one too");
    area.started(1);
    Check(area.wait(1, 32), "even when it follows the last one at once");
#else
    Fail("the watcher has no retry limit for a failing form");
#endif
}

// A press on a cell must not depend on whether its value happens to be loaded: on an editable cell it
// opens the editor, on any other it selects the row. Before the value is loaded, neither is certain.
static void PressCase(void) {
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), imp_implementationWithBlock(^BOOL(id app) { (void)app; return YES; }));
    NSWindow *window = Make(@"Cell press");
    NSString *session = Open(window, 61);
    NSDictionary *grid = @{@"generation": @"g", @"order": @1, @"rows": @[@"first", @"last"],
        @"columns": @[@{@"id": @"name", @"label": @"Name", @"enabled": @YES, @"editable": @YES}, @{@"id": @"total", @"label": @"Total", @"enabled": @YES, @"editable": @NO}],
        @"visible": @[], @"selected": @[], @"disabled": @[], @"unselectable": @[], @"uneditable": @[], @"actions": @{@"select": @YES, @"reveal": @YES, @"edit": @YES}};
    NSDictionary *snapshot = Snapshot(@[@{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"", @"visible": @YES, @"enabled": @YES,
        @"frame": @[@10, @20, @300, @140], @"grid": grid}]);
    Exchange(window, 61, session, @{@"snapshot": snapshot});
    Until(^BOOL { return BridgeView(window.contentView).nodes.count > 0; });
    AXBGridNode *table = (AXBGridNode *)BridgeView(window.contentView).nodes.firstObject;
    Check([table isAccessibilityEnabled], "the list accepts actions");
    id name = [table accessibilityCellForColumn:0 row:0], total = [table accessibilityCellForColumn:1 row:0], last = [table accessibilityCellForColumn:0 row:1];
    SEL press = @selector(accessibilityPerformPress);
    // A read-only column's cell selects its row, loaded or not.
    Check([total isAccessibilitySelectorAllowed:press] && [total accessibilityPerformPress], "a read-only cell can be pressed before its value is loaded");
    NSDictionary *action = Exchange(window, 61, session, @{@"snapshot": snapshot})[@"action"];
    Check([action[@"operation"] isEqual:@"gridSelect"] && [action[@"value"] isEqual:@[@"first"]], "that press selects the row");
    Exchange(window, 61, session, @{@"snapshot": snapshot, @"receipt": @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}});
    // AppKit ignores a NO from the press and answers the client with success. Its own handling of a
    // client's press turns this exception into the error the client gets.
    for (id element in @[name, [name accessibilityChildren].firstObject]) {
        Check([element isAccessibilitySelectorAllowed:press], "AppKit asks an editable column's cell to press before its value is loaded");
        NSException *refusal;
        @try { (void)[element accessibilityPerformPress]; } @catch (NSException *exception) { refusal = exception; }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        Check([refusal.name isEqual:NSAccessibilityException] && [refusal.userInfo[NSAccessibilityErrorCodeExceptionInfo] intValue] == kAXErrorFailure,
              "that press is refused with an accessibility error");
#pragma clang diagnostic pop
    }
    Check(!Exchange(window, 61, session, @{@"snapshot": snapshot})[@"action"], "the refused press runs nothing");
    NSMutableArray *rows = [NSMutableArray new];
    for (NSString *key in grid[@"rows"]) [rows addObject:@{@"id": key, @"cells": @[
        @{@"column": @"name", @"value": key, @"enabled": @YES, @"editable": @([key isEqual:@"first"])},
        @{@"column": @"total", @"value": @"1", @"enabled": @YES, @"editable": @NO}]}];
    Exchange(window, 61, session, @{@"snapshot": snapshot, @"gridPages": @[@{@"node": @"items", @"generation": @"g", @"order": @1, @"row": @0, @"column": @0, @"rows": rows}]});
    Check([name isAccessibilitySelectorAllowed:press] && [name accessibilityPerformPress], "an editable cell can be pressed once its value is loaded");
    action = Exchange(window, 61, session, @{@"snapshot": snapshot})[@"action"];
    Check([action[@"operation"] isEqual:@"gridEdit"] && [action[@"value"][@"row"] isEqual:@"first"], "that press opens its editor");
    Exchange(window, 61, session, @{@"snapshot": snapshot, @"receipt": @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}});
    Check([last accessibilityPerformPress], "a loaded cell that cannot be edited can be pressed");
    action = Exchange(window, 61, session, @{@"snapshot": snapshot})[@"action"];
    Check([action[@"operation"] isEqual:@"gridSelect"] && [action[@"value"] isEqual:@[@"last"]], "that press selects its row");
    [window close]; Pump();
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *name = argc > 1 ? @(argv[1]) : @"";
        NSDictionary<NSString *, dispatch_block_t> *cases = @{
            @"draws": ^{ DrawsCase(); }, @"layouts": ^{ LayoutsCase(); }, @"request": ^{ RequestCase(); }, @"settable": ^{ SettableCase(); },
            @"archive": ^{ ArchiveCase(); }, @"exception": ^{ ExceptionCase(); }, @"names": ^{ NamesCase(); }, @"reopen": ^{ ReopenCase(); },
            @"redraws": ^{ RedrawsCase(); }, @"grid": ^{ GridCase(); }, @"press": ^{ PressCase(); }, @"modal": ^{ ModalCase(); }, @"retry": ^{ RetryCase(); }, @"gone": ^{ GoneCase(); }, @"pending": ^{ PendingCase(); }, @"replaced": ^{ ReplacedCase(); }, @"project": ^{ ProjectCase(); }};
        if (!cases[name]) Fail("usage: StabilityTests CASE");
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
        [NSApp finishLaunching];
        // Time the bridge's share of a draw, not AppKit's: that takes milliseconds and varies more.
        if ([name isEqual:@"draws"]) {
            Method popup = class_getInstanceMethod(NSPopUpButtonCell.class, @selector(drawWithFrame:inView:));
            class_replaceMethod(NSPopUpButtonCell.class, @selector(drawWithFrame:inView:),
                imp_implementationWithBlock(^(NSCell *cell, NSRect frame, NSView *view) { (void)cell; (void)frame; (void)view; }), method_getTypeEncoding(popup));
        }
        AXBInitialize(); Pump();
        if (![@[@"draws", @"pending"] containsObject:name]) { AXBActivationSetActiveForTesting(YES); Pump(); }
        cases[name]();
        AXBShutdown(); Pump();
        printf("PASS: %s\n", name.UTF8String);
    }
    return 0;
}
