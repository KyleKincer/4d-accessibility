// A small accessibility client for test_fast_entry_fixture.py.
//   watch PID            observes focus and value changes, and prints what it reads on each as JSON lines
//   type GAP KEY TEXT    types TEXT with GAP ms between the keys, then the key with code KEY
#import <ApplicationServices/ApplicationServices.h>
#import <Cocoa/Cocoa.h>
#include <unistd.h>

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
        CGEventPost(kCGHIDEventTap, event);
        CFRelease(event);
        if (down) usleep(hold);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 5 && !strcmp(argv[1], "type")) {
            useconds_t gap = (useconds_t)atoi(argv[2]) * 1000, hold = MIN(gap / 3, 15000u);
            double from = Now();
            NSString *text = @(argv[4]);
            for (NSUInteger i = 0; i < text.length; i++) { Key(0, [text characterAtIndex:i], hold); usleep(gap - hold); }
            Key((CGKeyCode)atoi(argv[3]), 0, hold);
            printf("%.0f\n", Now() - from);
            return 0;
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
