// A small accessibility client for test_fast_entry_fixture.py.
//   watch PID            observes focus and value changes, and prints what it reads on each as JSON lines
//   poll PID             reads the focused element, and the one that had the focus before it, without a
//                        pause, and prints each value once
//   wheel X Y LINES      turns the mouse wheel there
//   type GAP KEY TEXT [KEY TEXT ...]
//                        types each TEXT with GAP ms between the keys, then the key with code KEY.
//                        Prints how long that took, how many keys were sent, and how many of them
//                        macOS passed on, so that a test can tell keys lost on the way from others
#import <ApplicationServices/ApplicationServices.h>
#import <Cocoa/Cocoa.h>
#include <unistd.h>

static const int64_t Mark = 0x46454354; // Marks the keys sent from here.
static AXUIElementRef Before; // The element that had the focus last.

static id Read(AXUIElementRef element, NSString *name) {
    CFTypeRef value = NULL;
    return AXUIElementCopyAttributeValue(element, (__bridge CFStringRef)name, &value) == kAXErrorSuccess ? CFBridgingRelease(value) : nil;
}
static double Now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
static void Say(NSString *what, AXUIElementRef element, double at) {
    NSMutableDictionary *line = [@{@"what": what, @"at": @(at)} mutableCopy];
    // The value before the identifier: it is what can change.
    id value = Read(element, @"AXValue"), complete = Read(element, @"AXBValueComplete");
    line[@"id"] = Read(element, @"AXIdentifier") ?: @"";
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) line[@"value"] = value;
    if (complete) line[@"complete"] = complete;
    // A row whose identifier has only its place on screen says which one it is.
    CFTypeRef range = (__bridge CFTypeRef)Read(element, @"AXRowIndexRange");
    CFRange row = {-1, 0};
    if (range && CFGetTypeID(range) == AXValueGetTypeID() && AXValueGetValue((AXValueRef)range, kAXValueTypeCFRange, &row)) line[@"row"] = @(row.location + 1);
    if (Read(element, @"AXSubrole")) line[@"subrole"] = Read(element, @"AXSubrole");
    line[@"read"] = @(Now());
    NSData *data = [NSJSONSerialization dataWithJSONObject:line options:0 error:nil];
    printf("%s\n", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    fflush(stdout);
}
static void Changed(AXObserverRef observer, AXUIElementRef element, CFStringRef name, void *context) {
    (void)observer; (void)context;
    double at = Now();
    if (CFEqual(name, kAXValueChangedNotification)) { Say(@"value", element, at); return; }
    if (Before) { Say(@"left", Before, at); CFRelease(Before); }
    Before = (AXUIElementRef)CFRetain(element);
    Say(@"focus", element, at);
}
static void Key(CGKeyCode code, UniChar character, useconds_t hold) {
    for (int down = 1; down >= 0; down--) {
        CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, down);
        if (character) CGEventKeyboardSetUnicodeString(event, 1, &character);
        CGEventSetFlags(event, 0);
        CGEventSetIntegerValueField(event, kCGEventSourceUserData, Mark);
        CGEventPost(kCGHIDEventTap, event);
        CFRelease(event);
        if (down) usleep(hold);
    }
}

// Counts this process's own keys as macOS hands them to the application in front.
static _Atomic int Passed;
static CGEventRef Pass(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *context) {
    (void)proxy; (void)context;
    if (type == kCGEventKeyDown && CGEventGetIntegerValueField(event, kCGEventSourceUserData) == Mark) Passed++;
    return event;
}
static void Count(void) {
    CFMachPortRef tap = CGEventTapCreate(kCGAnnotatedSessionEventTap, kCGTailAppendEventTap, kCGEventTapOptionListenOnly, CGEventMaskBit(kCGEventKeyDown), Pass, NULL);
    if (!tap) return;
    [NSThread detachNewThreadWithBlock:^{
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(NULL, tap, 0), kCFRunLoopDefaultMode);
        CFRunLoopRun();
    }];
    usleep(50000);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc >= 5 && argc % 2 && !strcmp(argv[1], "type")) {
            useconds_t gap = (useconds_t)atoi(argv[2]) * 1000, hold = MIN(gap / 3, 15000u);
            Count();
            double from = Now();
            int sent = 0;
            for (int at = 3; at < argc; at += 2) {
                NSString *text = @(argv[at + 1]);
                for (NSUInteger i = 0; i < text.length; i++) { Key(0, [text characterAtIndex:i], hold); usleep(gap - hold); }
                Key((CGKeyCode)atoi(argv[at]), 0, hold); usleep(gap - hold);
                sent += (int)text.length + 1;
            }
            double took = Now() - from;
            // Events of a process that has ended can be lost.
            for (int i = 0; i < 100 && Passed < sent; i++) usleep(10000);
            printf("%.0f %d %d\n", took, sent, Passed);
            return 0;
        }
        if (argc == 5 && !strcmp(argv[1], "wheel")) {
            CGPoint at = CGPointMake(atof(argv[2]), atof(argv[3]));
            CGEventRef move = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, at, kCGMouseButtonLeft), wheel = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, atoi(argv[4]));
            CGEventPost(kCGHIDEventTap, move); usleep(50000);
            CGEventPost(kCGHIDEventTap, wheel);
            CFRelease(move); CFRelease(wheel);
            return 0;
        }
        if (argc == 3 && !strcmp(argv[1], "poll")) {
            AXUIElementRef application = AXUIElementCreateApplication(atoi(argv[2]));
            NSMutableSet<NSString *> *seen = [NSMutableSet new];
            NSMutableArray *held = [NSMutableArray new];
            for (;;) @autoreleasepool {
                id focus = Read(application, @"AXFocusedUIElement");
                if (focus && ![focus isEqual:held.firstObject]) [held insertObject:focus atIndex:0];
                if (held.count > 3) [held removeLastObject];
                for (id element in held) {
                    AXUIElementRef of = (__bridge AXUIElementRef)element;
                    id value = Read(of, @"AXValue");
                    if (![value isKindOfClass:NSString.class]) continue;
                    NSDictionary *line = @{@"id": Read(of, @"AXIdentifier") ?: @"", @"value": value};
                    NSString *key = [NSString stringWithFormat:@"%@\n%@", line[@"id"], value];
                    if ([seen containsObject:key]) continue;
                    [seen addObject:key];
                    printf("%s\n", [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:line options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
                    fflush(stdout);
                }
            }
        }
        if (argc != 3 || strcmp(argv[1], "watch")) return 2;
        pid_t pid = atoi(argv[2]);
        AXUIElementRef application = AXUIElementCreateApplication(pid);
        while ([Read(application, @"AXBLightAnswers") intValue] != 1) usleep(100000);
        AXObserverRef observer = NULL;
        if (AXObserverCreate(pid, Changed, &observer)) return 1;
        for (id name in @[(__bridge id)kAXFocusedUIElementChangedNotification, (__bridge id)kAXValueChangedNotification])
            if (AXObserverAddNotification(observer, application, (__bridge CFStringRef)name, NULL)) return 1;
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopDefaultMode);
        printf("{\"what\":\"ready\"}\n"); fflush(stdout);
        CFRunLoopRun();
    }
}
