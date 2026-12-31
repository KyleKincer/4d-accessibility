// Tests this project's own AppKit windows. No external application is controlled.
// Requires an unlocked interactive desktop. This is not the external AX client.
#import <Cocoa/Cocoa.h>
#import "Bridge.h"
#import "BridgePrivate.h"
#import "NativeLayout.h"
#import "DrawnText.h"
#import "MessageDialogs.h"
#import "ProgressWindows.h"
#import "QueryEditor.h"
#import "QuickReport.h"
#import "OrderByEditor.h"
#import "FormulaEditor.h"
#import "GenericForms.h"
#import "FormCatalog.h"
#import "Activation.h"
#import "LightAnswers.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <cstdio>
#include <cstdlib>
#include <thread>

#undef NSAccessibilityPostNotificationWithUserInfo
#undef NSAccessibilityPostNotification
static NSMutableArray<NSDictionary *> *Announcements, *TextEdits;
static NSMutableArray<NSDictionary *> *Posts;
void AXBTestPostNotification(id element, NSAccessibilityNotificationName notification) {
    if (Posts) [Posts addObject:@{@"element": element ?: NSNull.null, @"notification": notification}];
    NSAccessibilityPostNotification(element, notification);
}
void AXBTestPostNotificationWithUserInfo(id element, NSAccessibilityNotificationName notification, NSDictionary *userInfo) {
    if (Posts) [Posts addObject:@{@"element": element ?: NSNull.null, @"notification": notification, @"info": userInfo ?: @{}}];
    if ([notification isEqual:NSAccessibilityAnnouncementRequestedNotification] && Announcements)
        [Announcements addObject:@{@"element": element, @"info": userInfo ?: @{}}];
    if ([notification isEqual:NSAccessibilityValueChangedNotification] && userInfo[@"AXTextChangeValues"] && TextEdits)
        [TextEdits addObject:@{@"element": element, @"info": userInfo}];
    NSAccessibilityPostNotificationWithUserInfo(element, notification, userInfo);
}

@interface AXBGridNode (ValueNotificationTests)
- (void)scheduleValueNotifications;
- (void)drainValueNotificationsAtTime:(NSTimeInterval)now;
@end

static void Check(BOOL condition, const char *message) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
    printf("PASS: %s\n", message);
}
static void Pump(void) {
    NSEvent *event;
    while ((event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantPast inMode:NSDefaultRunLoopMode dequeue:YES]))
        [NSApp sendEvent:event];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    [NSApp updateWindows];
}
static NSDictionary *Exchange(NSWindow *window, NSInteger windowID, NSInteger process, NSString *session, NSDictionary *snapshot, NSDictionary *receipt = nil, NSDictionary *input = nil, NSDictionary *controlInput = nil, NSArray *pages = nil) {
    NSMutableDictionary *envelope = [@{@"snapshot": snapshot} mutableCopy];
    if (receipt) envelope[@"receipt"] = receipt;
    if (input) envelope[@"editorInput"] = input;
    if (controlInput) envelope[@"controlInput"] = controlInput;
    if (pages) envelope[@"gridPages"] = pages;
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:envelope options:0 error:nil];
    NSString *reply = AXBExchange(windowID, process, (__bridge void *)window, session, [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding]);
    return [NSJSONSerialization JSONObjectWithData:[reply dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}
static NSDictionary *OpenResult(NSWindow *window, NSInteger windowID, NSInteger process) {
    NSString *reply = AXBOpen(windowID, process, (__bridge void *)window);
    return [NSJSONSerialization JSONObjectWithData:[reply dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}
static NSString *Open(NSWindow *window, NSInteger windowID, NSInteger process = 1) {
    NSDictionary *result = OpenResult(window, windowID, process);
    if (![result[@"ok"] boolValue]) { fprintf(stderr, "Native session allocation failed: %s\n", result.description.UTF8String); exit(1); }
    return result[@"session"];
}
static NSWindow *Window(NSString *title) {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(150, 200, 400, 200) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.title = title;
    [window orderFront:nil];
    return window;
}
static NSAccessibilityElement *Provider(NSWindow *window) {
    for (NSView *view in window.contentView.subviews) {
        id child = view.accessibilityChildren.firstObject;
        if ([[child accessibilityIdentifier] hasPrefix:@"axb/"]) return child;
    }
    return nil;
}
static NSDictionary *Focus(void *window) {
    NSString *json = AXBNativeFocus(window);
    return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}
static void StableIdentifierTest(void) {
    NSWindow *first = Window(@"AXB stable locators first"), *second = Window(@"AXB stable locators second");
    [NSApp activateIgnoringOtherApps:YES]; [first makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(first, 9020), *other = Open(second, 9021);
    NSMutableDictionary *button = [@{@"id": @"route-first", @"automationPath": @[@"Search/É%"], @"role": @"button",
        @"label": @"Search", @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @20, @120, @30]} mutableCopy];
    NSMutableDictionary *column = [@{@"id": @"internal-column", @"automationKey": @"Description", @"label": @"Description",
        @"enabled": @YES, @"editable": @NO} mutableCopy];
    NSMutableDictionary *grid = [@{@"generation": @"first-binding", @"order": @1, @"rows": @[@"line/1", @"line%2"],
        @"columns": @[column], @"visible": @[], @"selected": @[], @"actions": @{@"select": @YES, @"reveal": @YES}} mutableCopy];
    NSMutableDictionary *tableData = [@{@"id": @"route-table", @"automationPath": @[@"Details", @"Items"], @"role": @"table",
        @"label": @"Items", @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @60, @300, @120], @"grid": grid} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"automationKey": @"records.main", @"label": @"Records",
        @"enabled": @YES, @"nodes": @[button, tableData]} mutableCopy];
    Check([Exchange(first, 9020, 1, session, snapshot)[@"ok"] boolValue] &&
        [Exchange(second, 9021, 1, other, snapshot)[@"ok"] boolValue], "two windows accept the same logical screen locators"); Pump();
    id root = Provider(first), otherRoot = Provider(second), retained = [root accessibilityChildren][0];
    NSString *rootID = [root accessibilityIdentifier], *buttonID = [retained accessibilityIdentifier];
    Check([rootID isEqual:@"axb/records.main"] && [rootID isEqual:[otherRoot accessibilityIdentifier]], "root locator repeats within separately owned windows");
    Check([buttonID isEqual:@"axb/records.main/Search%2F%C3%89%25"] &&
        [buttonID isEqual:[[otherRoot accessibilityChildren][0] accessibilityIdentifier]], "ordinary locators are readable, escaped and independent of window UUIDs");
    Check([retained accessibilityPerformPress], "selected live window dispatches its located control");
    NSDictionary *action = Exchange(first, 9020, 1, session, snapshot)[@"action"];
    Check([action[@"node"] isEqual:@"route-first"] && !Exchange(second, 9021, 1, other, snapshot)[@"action"], "stable locator does not replace the session-specific action route");
    Exchange(first, 9020, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}); Pump();
    AXBGridNode *table = [root accessibilityChildren][1];
    id row = table.accessibilityRows[0], cell = [table accessibilityCellForColumn:0 row:0], header = [table headerForColumn:@"internal-column"];
    Check([[row accessibilityIdentifier] isEqual:@"axb/records.main/Details/Items/row/line%2F1"], "grid row locator uses its key rather than visible position");
    Check([[cell accessibilityIdentifier] isEqual:@"axb/records.main/Details/Items/cell/line%2F1/Description"], "grid cell locator includes the row key and column name");
    Check([[header accessibilityIdentifier] isEqual:@"axb/records.main/Details/Items/header/Description"], "grid headers and cells have distinct locators");
    grid[@"rows"] = @[@"line%2", @"line/1"]; grid[@"order"] = @2; snapshot[@"revision"] = @2;
    Exchange(first, 9020, 1, session, snapshot); Pump();
    Check(table.accessibilityRows[1] == row && [table accessibilityCellForColumn:0 row:1] == cell,
        "sorting preserves row handles and public locators for the same record");
    // A description that found the form unchanged sends only the revision the session holds.
    Check([Exchange(first, 9020, 1, session, @{@"version": @1, @"revision": @2, @"unchanged": @YES})[@"ok"] boolValue] &&
          [[root accessibilityChildren] count] == 2 && table.accessibilityRows[1] == row, "an unchanged form is exchanged by its revision alone");
    Check(![Exchange(first, 9020, 1, session, @{@"version": @1, @"revision": @1, @"unchanged": @YES})[@"ok"] boolValue] &&
          ![Exchange(first, 9020, 1, session, @{@"version": @1, @"revision": @2, @"unchanged": @YES, @"nodes": @[]})[@"ok"] boolValue],
          "an unchanged form must name the session's revision and nothing else");
    column[@"automationKey"] = @"Renamed"; grid[@"order"] = @3; snapshot[@"revision"] = @3;
    Exchange(first, 9020, 1, session, snapshot); Pump();
    Check(![cell isAccessibilityElement] && ![header isAccessibilityElement] &&
        [[[table accessibilityCellForColumn:0 row:1] accessibilityIdentifier] hasSuffix:@"/Renamed"], "column locator changes retire retained cells and headers");
    column[@"automationKey"] = @"Description"; grid[@"generation"] = @"replacement-binding"; grid[@"order"] = @1; snapshot[@"revision"] = @4;
    Exchange(first, 9020, 1, session, snapshot); Pump();
    id replacementRow = table.accessibilityRows[1];
    Check(replacementRow != row && [[replacementRow accessibilityIdentifier] isEqual:[row accessibilityIdentifier]] &&
        ![row accessibilityPerformPress], "rebinding can repeat a locator while retiring its former row handle");
    // Resolve only the cell. Reading a header or AXEnabled would materialize
    // the column and hide the independent cell-registry retirement case.
    id headerlessCell = [table accessibilityCellForColumn:0 row:1];
    NSString *headerlessID = [headerlessCell accessibilityIdentifier];
    column[@"automationKey"] = @"HeaderlessRename"; grid[@"order"] = @2; snapshot[@"revision"] = @5;
    Check([Exchange(first, 9020, 1, session, snapshot)[@"ok"] boolValue], "headerless column rename publishes a new snapshot revision"); Pump();
    id renamedCell = [table accessibilityCellForColumn:0 row:1];
    Check(renamedCell != headerlessCell && ![headerlessCell isAccessibilityElement] &&
        [[headerlessCell accessibilityIdentifier] isEqual:headerlessID] &&
        [[renamedCell accessibilityIdentifier] hasSuffix:@"/HeaderlessRename"],
        "column locator changes retire cells even when no column or header was requested");
    button[@"id"] = @"route-replacement"; snapshot[@"revision"] = @6;
    Exchange(first, 9020, 1, session, snapshot); Pump();
    id replacement = [Provider(first) accessibilityChildren][0];
    Check(replacement != retained && [[replacement accessibilityIdentifier] isEqual:buttonID] && ![retained accessibilityPerformPress],
        "replacement internal routes do not resurrect retained ordinary handles");
    snapshot[@"automationKey"] = @"renamed.screen"; snapshot[@"revision"] = @7;
    Exchange(first, 9020, 1, session, snapshot);
    Check(![replacement accessibilityPerformPress], "screen renaming blocks old actions even before the queued native refresh"); Pump();
    AXBDetach(session, 1); Pump();
    snapshot[@"automationKey"] = @"records.main"; snapshot[@"revision"] = @1; button[@"id"] = @"route-reopened";
    NSString *reopened = Open(first, 9020);
    Check(![reopened isEqual:session] && [Exchange(first, 9020, 1, reopened, snapshot)[@"ok"] boolValue], "reopening allocates an independent internal session"); Pump();
    Check([[Provider(first) accessibilityIdentifier] isEqual:rootID] &&
        [[[Provider(first) accessibilityChildren][0] accessibilityIdentifier] isEqual:buttonID] && ![retained accessibilityPerformPress],
        "reopening repeats public locators and keeps closed references retired");
    Check(![Exchange(first, 9020, 1, session, snapshot)[@"ok"] boolValue], "old session cannot route through a reopened stable screen");
    [first close]; [second close]; Pump();
}
static void OutlineSemanticsTest(void) {
    NSWindow *window = Window(@"AXB outline semantics");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9040);
    NSMutableDictionary *grid = [@{@"generation": @"outline-first", @"order": @1, @"rows": @[@"group", @"leaf", @"later"],
        @"columns": @[@{@"id": @"a", @"label": @"Item", @"enabled": @YES, @"editable": @YES},
                       @{@"id": @"b", @"label": @"Value", @"enabled": @YES, @"editable": @YES}],
        @"visible": @[@"group", @"leaf", @"later"], @"selected": @[@"later"],
        @"actions": @{@"select": @YES, @"edit": @YES, @"reveal": @NO},
        @"outline": @{
            @"group": @{@"parent": @"", @"level": @0, @"kind": @"group", @"label": @"Repeated", @"expanded": @YES, @"frame": @[@10, @20, @300, @24]},
            @"leaf": @{@"parent": @"group", @"level": @1, @"kind": @"leaf"},
            @"later": @{@"parent": @"", @"level": @0, @"kind": @"group", @"label": @"Repeated", @"expanded": @NO, @"frame": @[@10, @68, @300, @24]}},
        @"frames": @{@"group": @{@"a": @[@10, @20, @300, @24]}, @"later": @{@"a": @[@10, @68, @300, @24]},
                     @"leaf": @{@"a": @[@10, @44, @150, @24], @"b": @[@160, @44, @150, @24]}}} mutableCopy];
    NSMutableDictionary *data = [@{@"id": @"grid", @"role": @"table", @"label": @"Groups", @"value": @"", @"visible": @YES,
        @"enabled": @YES, @"frame": @[@10, @20, @300, @140], @"grid": grid} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Outline", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Check([Exchange(window, 9040, 1, session, snapshot)[@"ok"] boolValue], "native outline accepts authoritative selection"); Pump();
    AXBGridNode *outline = Provider(window).accessibilityChildren.firstObject;
    id group = outline.accessibilityRows[0], cell = [outline accessibilityCellForColumn:0 row:0], content = [cell accessibilityChildren][0];
    Check([outline.accessibilityRole isEqual:NSAccessibilityOutlineRole] && [outline.accessibilityRoleDescription isEqual:@"outline"], "native outline role and description agree");
    Check(AXBAttributeIsSettable(outline, NSAccessibilitySelectedRowsAttribute), "known outline selection advertises its permitted setter");
    Check([[content accessibilityRole] isEqual:NSAccessibilityStaticTextRole] && !AXBAttributeIsSettable(content, NSAccessibilityValueAttribute), "editable leaf columns cannot turn group labels into editors");
    Check([group accessibilityDisclosedRows][0] == outline.accessibilityRows[1], "native outline discloses the indexed direct child");
    NSDictionary *frames = grid[@"frames"];
    grid[@"columns"] = [[grid[@"columns"] reverseObjectEnumerator] allObjects];
    grid[@"frames"] = @{@"group": @{@"b": @[@10, @20, @300, @24]}, @"later": @{@"b": @[@10, @68, @300, @24]}, @"leaf": frames[@"leaf"]};
    grid[@"order"] = @2; snapshot[@"revision"] = @2;
    Check([Exchange(window, 9040, 1, session, snapshot)[@"ok"] boolValue], "outline columns can reorder with new label-cell geometry"); Pump();
    Check(![cell isAccessibilityElement] && ![content isAccessibilityElement], "reordering away from the label column retires the group cell and content");
    grid[@"columns"] = [[grid[@"columns"] reverseObjectEnumerator] allObjects]; grid[@"frames"] = frames;
    grid[@"order"] = @3; snapshot[@"revision"] = @3;
    Exchange(window, 9040, 1, session, snapshot); Pump();
    Check([outline accessibilityCellForColumn:0 row:0] != cell && ![cell isAccessibilityElement], "reordering back cannot resurrect the old group cell");
    [grid removeObjectForKey:@"outline"]; grid[@"generation"] = @"flat-replacement"; snapshot[@"revision"] = @4;
    Check([Exchange(window, 9040, 1, session, snapshot)[@"ok"] boolValue], "new generation accepts a flat replacement"); Pump();
    AXBGridNode *flat = Provider(window).accessibilityChildren.firstObject;
    Check(flat != outline && !outline.isAccessibilityElement && [flat.accessibilityRole isEqual:NSAccessibilityTableRole], "table replacement retires the retained outline root");
    [window close]; Pump();
}
static void OutlineDisclosureTest(void) {
    Announcements = [NSMutableArray new];
    NSWindow *window = Window(@"AXB outline disclosure");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9041);
    NSMutableDictionary *groupData = [@{@"parent": @"", @"level": @0, @"kind": @"group", @"label": @"Group", @"expanded": @NO,
        @"frame": @[@10, @20, @300, @24]} mutableCopy];
    NSMutableDictionary *grid = [@{@"generation": @"disclosure-first", @"order": @1, @"rows": @[@"group", @"leaf"],
        @"columns": @[@{@"id": @"item", @"label": @"Item", @"enabled": @YES, @"editable": @NO}],
        @"visible": @[@"group", @"leaf"], @"selectionKnown": @NO,
        @"actions": @{@"disclose": @YES},
        @"outline": @{@"group": groupData, @"leaf": @{@"parent": @"", @"level": @0, @"kind": @"leaf"}},
        @"frames": @{@"group": @{@"item": @[@10, @20, @300, @24]}, @"leaf": @{@"item": @[@10, @44, @300, @24]}}} mutableCopy];
    NSMutableDictionary *data = [@{@"id": @"grid", @"role": @"table", @"label": @"Groups", @"value": @"", @"visible": @YES,
        @"enabled": @YES, @"frame": @[@10, @20, @300, @140], @"grid": grid} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Disclosure", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Check([Exchange(window, 9041, 1, session, snapshot)[@"ok"] boolValue], "native disclosure accepts its independent outline capability"); Pump();
    AXBGridNode *outline = Provider(window).accessibilityChildren.firstObject;
    id group = outline.accessibilityRows[0], leaf = outline.accessibilityRows[1];
    id cell = [outline accessibilityCellForColumn:0 row:0], content = [cell accessibilityChildren][0];
    Check([[content accessibilityRole] isEqual:NSAccessibilityDisclosureTriangleRole] && [[content accessibilityLabel] isEqual:@"Group"] &&
        [[content accessibilityValue] isEqual:@NO] && [[cell accessibilityValue] isEqual:@"Group"],
        "interactive group child exposes a labeled Boolean disclosure control while its cell retains the caption");
    Check(AXBAttributeIsSettable(group, NSAccessibilityDisclosingAttribute) && !AXBAttributeIsSettable(leaf, NSAccessibilityDisclosingAttribute),
        "external mutability routing permits live group disclosure and omits leaves");
    Check([group isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] && [cell isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] &&
        [content isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] && ![leaf isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)],
        "group row, cell and disclosure child permit disclosure without leaf selection");
    Check(!AXBAttributeIsSettable(content, NSAccessibilityValueAttribute) && !AXBAttributeIsSettable(content, NSAccessibilityFocusedAttribute) &&
        !AXBAttributeIsSettable(group, NSAccessibilitySelectedAttribute), "disclosure cannot enable group editing, keyboard focus or unknown selection");
    Check([content accessibilityPerformPress] && [[content accessibilityValue] isEqual:@NO], "disclosure-child activation queues intent without optimistically changing its value");
    NSDictionary *action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Check(outline.owner.actionFeedback[@"control"] == content && [outline.owner.actionFeedback[@"id"] isEqual:action[@"id"]],
        "disclosure feedback belongs to the retained control and its exact queued action");
    Check(Announcements.count == 0, "queued disclosure cannot announce an optimistic state");
    Check([action[@"operation"] isEqual:@"gridSetExpanded"] && [action[@"value"][@"expanded"] boolValue] && !action[@"value"][@"expectedGroup"][@"frame"],
        "native press resolves the desired state and semantic guard from the refreshed group");
    groupData[@"expanded"] = @YES; grid[@"order"] = @2; snapshot[@"revision"] = @2;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    Check(outline.owner.actionFeedback != nil, "disclosure publication cannot announce success before its host receipt");
    Check(Announcements.count == 0, "published state alone produces no disclosure success announcement");
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check([cell accessibilityChildren][0] == content && [[content accessibilityValue] isEqual:@YES], "expansion retains the disclosure child and updates its Boolean from application state");
    Check(outline.owner.actionFeedback == nil, "confirmed disclosure consumes feedback exactly once");
    Check(Announcements.count == 1 && Announcements[0][@"element"] == window &&
        [Announcements[0][@"info"][NSAccessibilityAnnouncementKey] isEqual:@"Group: expanded"],
        "confirmed expansion posts the exact caption and state to its owning window once");
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(outline.owner.actionFeedback == nil, "disclosure receipt replay cannot recreate feedback");
    Check(Announcements.count == 1, "receipt replay produces no additional disclosure announcement");
    [group setAccessibilityDisclosed:NO];
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"gridSetExpanded"] && [action[@"value"][@"expanded"] isEqual:@NO],
        "group setter requests the explicit Boolean instead of toggling");
    groupData[@"expanded"] = @NO; grid[@"order"] = @3; snapshot[@"revision"] = @3;
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(Announcements.count == 2 && [Announcements[1][@"info"][NSAccessibilityAnnouncementKey] isEqual:@"Group: collapsed"],
        "confirmed row-setter collapse announces the authoritative collapsed state");
    [group setAccessibilityDisclosed:NO];
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Check(action && outline.owner.actionFeedback == nil, "idempotent disclosure retains host validation without creating speech feedback");
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"already collapsed"}); Pump();
    Check(Announcements.count == 2, "idempotent completion cannot repeat the collapsed announcement");
    grid[@"disabled"] = @[@"group"]; snapshot[@"revision"] = @4;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    Check(!AXBAttributeIsSettable(group, NSAccessibilityDisclosingAttribute) && ![content accessibilityPerformPress] && [cell accessibilityChildren][0] == content &&
        [content isAccessibilityElement] && ![content isAccessibilityEnabled],
        "disabled group disclosure rejects through both native entry paths");
    grid[@"disabled"] = @[]; snapshot[@"revision"] = @5;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    Check([cell accessibilityChildren][0] == content && [content isAccessibilityEnabled], "reenabling a group keeps the same disclosure representation");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [content accessibilityPerformAction:NSAccessibilityPressAction];
#pragma clang diagnostic pop
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"gridSetExpanded"] && [action[@"value"][@"expanded"] isEqual:@YES], "legacy disclosure press routes through the same guarded intent");
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"cancelled"}); Pump();
    Check(outline.owner.actionFeedback == nil && Announcements.count == 2, "rejected disclosure produces no success announcement");
    Check([content accessibilityPerformPress], "disclosure accepts an intent before delayed state publication");
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(outline.owner.actionFeedback != nil && Announcements.count == 2, "receipt before state waits without announcing the old value");
    groupData[@"expanded"] = @YES; grid[@"order"] = @4; snapshot[@"revision"] = @6;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    Check(outline.owner.actionFeedback == nil && Announcements.count == 3 &&
        [Announcements[2][@"info"][NSAccessibilityAnnouncementKey] isEqual:@"Group: expanded"],
        "delayed state consumes the retained exact receipt and announces once");
    Check([content accessibilityPerformPress], "disclosure accepts an intent before its feedback expires");
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    NSMutableDictionary *expired = [outline.owner.actionFeedback mutableCopy]; expired[@"deadline"] = @0;
    outline.owner.actionFeedback = expired;
    groupData[@"expanded"] = @NO; grid[@"order"] = @5; snapshot[@"revision"] = @7;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    Check(outline.owner.actionFeedback == nil && Announcements.count == 3, "state arriving after the feedback deadline cannot announce an expired request");
    Check([content accessibilityPerformPress], "disclosure accepts an intent before a newer accepted action");
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(outline.owner.actionFeedback != nil, "confirmed disclosure retains feedback while its state is unchanged");
    [group setAccessibilityDisclosed:NO];
    NSDictionary *newer = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Check(newer && ![newer[@"id"] isEqual:action[@"id"]] && outline.owner.actionFeedback == nil,
        "a newer accepted action cancels the older disclosure feedback");
    Exchange(window, 9041, 1, session, snapshot, @{@"id": newer[@"id"], @"status": @"completed", @"message": @"unchanged"}); Pump();
    Check(Announcements.count == 3, "newer idempotent completion cannot revive an older announcement");
    Check([content accessibilityPerformPress], "disclosure accepts an intent before its caption changes");
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    groupData[@"label"] = @"Renamed"; groupData[@"expanded"] = @YES; grid[@"order"] = @6; snapshot[@"revision"] = @8;
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(outline.owner.actionFeedback == nil && Announcements.count == 3, "changed captions cancel disclosure feedback without speaking a replacement target");
    Check([content accessibilityPerformPress], "disclosure accepts an intent before capability retirement");
    action = Exchange(window, 9041, 1, session, snapshot)[@"action"];
    Exchange(window, 9041, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(outline.owner.actionFeedback != nil, "confirmed disclosure awaits state before capability retirement");
    grid[@"actions"] = @{@"disclose": @NO}; snapshot[@"revision"] = @9;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    Check(outline.owner.actionFeedback == nil && Announcements.count == 3, "capability retirement cancels confirmed feedback without announcing success");
    grid[@"actions"] = @{@"disclose": @YES}; snapshot[@"revision"] = @10;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    Check(![content isAccessibilityElement] && ![content accessibilityPerformPress],
        "capability revoke and restore permanently retire the old child without an intervening children query");
    content = [cell accessibilityChildren][0];
    grid[@"actions"] = @{@"disclose": @NO}; snapshot[@"revision"] = @11;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    id text = [cell accessibilityChildren][0];
    Check(text != content && [[text accessibilityRole] isEqual:NSAccessibilityStaticTextRole] && ![content isAccessibilityElement] && ![content accessibilityPerformPress],
        "capability removal without generation replacement retires the disclosure child and restores read-only text");
    grid[@"generation"] = @"controller-removed"; snapshot[@"revision"] = @12;
    Exchange(window, 9041, 1, session, snapshot); Pump();
    [group setAccessibilityDisclosed:YES];
    Check(![group isAccessibilityElement] && !AXBAttributeIsSettable(group, NSAccessibilityDisclosingAttribute) && ![content accessibilityPerformPress] &&
        !Exchange(window, 9041, 1, session, snapshot)[@"action"], "controller removal retires retained group, cell and disclosure actions");
    [window close]; Pump();
    Announcements = nil;
}
static void RefreshDelayTest(void) {
    NSWindow *window = Window(@"AXB delayed accessibility refresh");
    NSString *session = Open(window, 9001);
    NSMutableDictionary *button = [@{@"id": @"submit", @"role": @"button", @"label": @"Submit", @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @20, @120, @30]} mutableCopy];
    NSMutableDictionary *status = [button mutableCopy]; status[@"id"] = @"status"; status[@"role"] = @"text";
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Refresh test", @"enabled": @YES, @"nodes": @[button, status]} mutableCopy];
    Exchange(window, 9001, 1, session, snapshot); Pump();
    id element = Provider(window).accessibilityChildren.firstObject;
    status[@"value"] = @"Background update"; snapshot[@"revision"] = @2;
    Exchange(window, 9001, 1, session, snapshot);
    // Deliberately do not pump the queued AppKit refresh before the AX request.
    Check([element accessibilityPerformPress], "unchanged control accepts an action before an unrelated native refresh");
    NSDictionary *action = Exchange(window, 9001, 1, session, snapshot)[@"action"];
    Check([action[@"revision"] isEqual:@2], "delayed native element dispatches against the checked current snapshot");
    Exchange(window, 9001, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}); Pump();
    button[@"label"] = @"Delete"; snapshot[@"revision"] = @3;
    Exchange(window, 9001, 1, session, snapshot);
    Check(![element accessibilityPerformPress], "changed control rejects an action before its native refresh");
    [window close]; Pump();
}
static void GridRefreshDelayTest(void) {
    NSWindow *window = Window(@"AXB delayed grid refresh");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9005);
    NSMutableDictionary *grid = [@{@"generation": @"first", @"order": @1,
        @"rows": @[@"first", @"last"], @"columns": @[@{@"id": @"name", @"label": @"Name", @"enabled": @YES, @"editable": @NO}],
        @"visible": @[], @"selected": @[@"last"], @"disabled": @[], @"unselectable": @[], @"uneditable": @[],
        @"actions": @{@"select": @YES, @"reveal": @YES}} mutableCopy];
    NSMutableDictionary *data = [@{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"",
        @"visible": @YES, @"enabled": @YES, @"frame": @[@10, @20, @300, @140], @"grid": grid} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Grid refresh", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Check([Exchange(window, 9005, 1, session, snapshot)[@"ok"] boolValue], "delayed grid snapshot accepted"); Pump();
    AXBGridNode *table = Provider(window).accessibilityChildren.firstObject;
    id first = table.accessibilityRows[0], last = table.accessibilityRows[1];
    id cell = [table accessibilityCellForColumn:0 row:0];
    grid[@"unselectable"] = @[@"last"]; snapshot[@"revision"] = @2;
    Exchange(window, 9005, 1, session, snapshot);
    // No run-loop pump: grid getters already see the new model, while the
    // AppKit tree has not published the matching form revision yet.
    [first setAccessibilitySelected:YES];
    NSDictionary *action = Exchange(window, 9005, 1, session, snapshot)[@"action"];
    Check([action[@"value"] isEqual:@[@"last", @"first"]] && [action[@"revision"] isEqual:@2], "row setter preserves restricted selection before the queued native refresh");
    Exchange(window, 9005, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}); Pump();
    grid[@"selected"] = @[@"first"]; snapshot[@"revision"] = @3;
    Exchange(window, 9005, 1, session, snapshot);
    Check([cell accessibilityPerformPress], "cell activation accepts the current grid before its queued native refresh");
    action = Exchange(window, 9005, 1, session, snapshot)[@"action"];
    Check([action[@"value"] isEqual:@[@"first"]] && [action[@"revision"] isEqual:@3], "cell activation uses the synchronized revision");
    Exchange(window, 9005, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}); Pump();
    grid[@"unselectable"] = @[]; snapshot[@"revision"] = @4;
    Exchange(window, 9005, 1, session, snapshot);
    [table setAccessibilitySelectedRows:@[last]];
    action = Exchange(window, 9005, 1, session, snapshot)[@"action"];
    Check([action[@"value"] isEqual:@[@"last"]] && [action[@"revision"] isEqual:@4], "table selection validates live row objects after synchronizing");
    Exchange(window, 9005, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}); Pump();
    grid[@"generation"] = @"replacement"; snapshot[@"revision"] = @5;
    Exchange(window, 9005, 1, session, snapshot);
    [first setAccessibilitySelected:YES]; [table setAccessibilitySelectedRows:@[last]];
    Check(![first accessibilityPerformPress] && ![cell accessibilityPerformPress] && !Exchange(window, 9005, 1, session, snapshot)[@"action"], "synchronizing a replacement cannot revive retained rows or cells with reused keys");
    id replacement = table.accessibilityRows[0];
    grid[@"unselectable"] = @[@"first"]; grid[@"selected"] = @[]; snapshot[@"revision"] = @6;
    Exchange(window, 9005, 1, session, snapshot);
    Check(![replacement accessibilityPerformPress], "a restriction arriving before native refresh still prevents selection");
    [window close]; Pump();
}
@interface AXBStepperTestView : NSView
@property(nonatomic) NSUInteger presses;
@property(nonatomic) NSUInteger releases;
@property(nonatomic) NSPoint lastPoint;
@property(nonatomic) NSEventModifierFlags lastFlags;
@end
@implementation AXBStepperTestView
- (BOOL)isFlipped { return YES; }
- (void)mouseDown:(NSEvent *)event { self.presses++; self.lastFlags = event.modifierFlags; self.lastPoint = [self convertPoint:event.locationInWindow fromView:nil];
    if (self.menu) [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidBeginTrackingNotification object:self.menu]; }
- (void)mouseUp:(NSEvent *)event { (void)event; self.releases++; }
@end
static void SingleSelectionRowTest(void) {
    // A row's selected setter in a single-selection grid requests only that row.
    NSWindow *window = Window(@"AXB single selection rows");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9042);
    NSMutableDictionary *grid = [@{@"generation": @"single", @"order": @1, @"rows": @[@"g", @"l"],
        @"columns": @[@{@"id": @"item", @"label": @"Item", @"enabled": @YES, @"editable": @NO, @"selectionTarget": @YES}],
        @"visible": @[@"g", @"l"], @"selected": @[@"g"], @"selectionMode": @"single",
        @"actions": @{@"disclose": @YES, @"select": @YES},
        @"outline": @{@"g": @{@"parent": @"", @"level": @0, @"kind": @"group", @"label": @"Guitars", @"expanded": @NO, @"frame": @[@10, @20, @300, @18]},
                      @"l": @{@"parent": @"", @"level": @0, @"kind": @"leaf"}},
        @"frames": @{@"g": @{@"item": @[@10, @20, @300, @18]}, @"l": @{@"item": @[@10, @38, @300, @18]}}} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"List", @"enabled": @YES, @"nodes": @[
        @{@"id": @"grid", @"role": @"table", @"label": @"Catalog", @"value": @"", @"visible": @YES, @"enabled": @YES,
          @"frame": @[@10, @20, @300, @140], @"grid": grid}]} mutableCopy];
    Check([Exchange(window, 9042, 1, session, snapshot)[@"ok"] boolValue], "single-selection outline accepted"); Pump();
    AXBGridNode *outline = Provider(window).accessibilityChildren.firstObject;
    [outline.accessibilityRows[1] setAccessibilitySelected:YES];
    NSDictionary *action = Exchange(window, 9042, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"gridSelect"] && [action[@"value"] isEqual:@[@"l"]], "selecting a row of a single-selection grid requests only that row");
    [window close]; Pump();
}
static void SplitterTest(void) {
    // A splitter is adjusted by the host through 4D's own splitter handling.
    NSWindow *window = Window(@"AXB splitter");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9043);
    NSDictionary *splitter = @{@"id": @"split", @"role": @"splitter", @"label": @"Divider", @"value": @100, @"enabled": @YES, @"visible": @YES,
        @"focusable": @NO, @"adjustable": @YES, @"vertical": @YES, @"step": @10, @"min": @0, @"max": @520, @"frame": @[@100, @20, @6, @200]};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Panes", @"enabled": @YES, @"nodes": @[splitter]} mutableCopy];
    Check([Exchange(window, 9043, 1, session, snapshot)[@"ok"] boolValue], "a splitter node is accepted"); Pump();
    id node = Provider(window).accessibilityChildren.firstObject;
    Check([[node accessibilityRole] isEqual:NSAccessibilitySplitterRole] && [node accessibilityOrientation] == NSAccessibilityOrientationVertical &&
          [[node accessibilityValue] isEqual:@100] && [[node accessibilityLabel] isEqual:@"Divider"], "a vertical splitter reports its role, orientation and position");
    Check([node isAccessibilitySelectorAllowed:@selector(accessibilityPerformIncrement)] && [node isAccessibilitySelectorAllowed:@selector(accessibilityPerformDecrement)],
          "a splitter can be adjusted in both directions");
    Check([node accessibilityPerformIncrement], "an increment is accepted");
    NSDictionary *action = Exchange(window, 9043, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"increment"], "the increment reaches the host");
    Check(![Exchange(window, 9043, 1, session, snapshot, nil, nil, @{@"action": action[@"id"]})[@"ok"] boolValue], "a splitter takes no native pointer input");
    Exchange(window, 9043, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"Splitter moved"}); Pump();
    Check(AXBAttributeIsSettable(node, NSAccessibilityValueAttribute), "VoiceOver can write a splitter's position");
    [node setAccessibilityValue:@126];
    action = Exchange(window, 9043, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"setValue"] && [action[@"value"] isEqual:@126], "a written position reaches the host as the requested position");
    Exchange(window, 9043, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"Splitter moved"}); Pump();
    NSMutableDictionary *invalid = [splitter mutableCopy]; [invalid removeObjectForKey:@"vertical"]; snapshot[@"nodes"] = @[invalid]; snapshot[@"revision"] = @2;
    Check(![Exchange(window, 9043, 1, session, snapshot)[@"ok"] boolValue], "a splitter without an orientation is rejected");
    [window close]; Pump();
}
// Like 4D's picture popup palette: mouse-down runs a menu of one item whose
// view draws every cell, and the item's tag is the chosen cell.
@interface AXBPicturePaletteTestView : NSView
@property(nonatomic) NSInteger picked;
@property(nonatomic) NSUInteger opened;
@end
@implementation AXBPicturePaletteTestView
- (BOOL)isFlipped { return YES; }
- (void)mouseDown:(NSEvent *)event {
    self.opened++;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"" action:@selector(pick:) keyEquivalent:@""];
    item.target = self;
    item.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 96, 32)];
    [menu addItem:item];
    [menu popUpMenuPositioningItem:nil atLocation:[self convertPoint:event.locationInWindow fromView:nil] inView:self];
}
- (void)pick:(NSMenuItem *)item { self.picked = item.tag; }
@end
static void PicturePopupTest(void) {
    NSWindow *window = Window(@"AXB picture popup");
    AXBPicturePaletteTestView *canvas = [[AXBPicturePaletteTestView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:canvas];
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9044);
    NSDictionary *popup = @{@"id": @"color", @"role": @"popup", @"label": @"Color", @"value": @"Blue", @"enabled": @YES, @"visible": @YES,
        @"choices": @[@"Blue", @"Purple", @"Violet"], @"choice": @1, @"frame": @[@20, @20, @32, @32]};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Pictures", @"enabled": @YES, @"nodes": @[popup]} mutableCopy];
    Check([Exchange(window, 9044, 1, session, snapshot)[@"ok"] boolValue], "a picture popup with choices is accepted"); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject;
    Check([[node accessibilityRole] isEqual:NSAccessibilityPopUpButtonRole] && [[node accessibilityValue] isEqual:@"Blue"] &&
          [node isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)], "a picture popup is a popup button showing its chosen cell");
    Check(![node queue:@"choose" value:@0] && ![node queue:@"choose" value:@4] && ![node queue:@"choose" value:@1.5], "only one of its cells can be chosen");
    // Pressing it offers the labeled cells in a native menu; choosing one asks the host for that cell.
    AXBWindowView *owner = node.owner;
    __block NSArray *titles = nil;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
        NSMenu *menu = notification.object;
        if (menu != owner.choiceMenu) return;
        titles = [menu.itemArray valueForKey:@"title"];
        CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ [menu performActionForItemAtIndex:2]; [menu cancelTracking]; });
        CFRunLoopWakeUp(CFRunLoopGetMain());
    }];
    Check([node accessibilityPerformPress], "pressing a picture popup offers its choices"); Pump(); Pump();
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    Check([titles isEqual:@[@"Blue", @"Purple", @"Violet"]] && !owner.choiceMenu, "the choice menu lists every cell's label and closes after a choice");
    NSDictionary *action = Exchange(window, 9044, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"choose"] && [action[@"value"] isEqual:@3], "the chosen cell reaches the host");
    Check(![Exchange(window, 9044, 1, session, snapshot, nil, nil, @{@"action": action[@"id"], @"point": @[@36, @36], @"choice": @2})[@"ok"] boolValue],
          "native input for a different cell is rejected");
    NSDictionary *input = @{@"action": action[@"id"], @"point": @[@36, @36], @"choice": @3};
    Exchange(window, 9044, 1, session, snapshot, nil, nil, input); Pump(); Pump();
    Check(canvas.opened == 1 && canvas.picked == 3, "the control's own click opens its palette and the plugin chooses that cell");
    Check([Exchange(window, 9044, 1, session, snapshot, nil, nil, input)[@"controlInputResult"][@"accepted"] boolValue], "the palette choice has an exact acknowledgement");
    Exchange(window, 9044, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"Choice confirmed"}); Pump();
    NSMutableDictionary *invalid = [popup mutableCopy]; invalid[@"choice"] = @4; snapshot[@"nodes"] = @[invalid]; snapshot[@"revision"] = @2;
    Check(![Exchange(window, 9044, 1, session, snapshot)[@"ok"] boolValue], "a chosen cell outside its choices is rejected");
    [window close]; Pump();
}
static void PictureEditTest(void) {
    // An editable picture offers its standard edit actions as custom actions.
    NSWindow *window = Window(@"AXB editable picture");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9045);
    NSDictionary *photo = @{@"id": @"photo", @"role": @"image", @"label": @"Photo", @"value": @"No picture", @"enabled": @YES, @"visible": @YES,
        @"pictureActions": @[@"paste"], @"frame": @[@20, @20, @120, @80]};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Pictures", @"enabled": @YES, @"nodes": @[photo]} mutableCopy];
    Check([Exchange(window, 9045, 1, session, snapshot)[@"ok"] boolValue], "an editable picture is accepted"); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject;
    NSArray *actions = node.accessibilityCustomActions;
    Check([[node accessibilityRole] isEqual:NSAccessibilityImageRole] && [[actions valueForKey:@"name"] isEqual:@[@"Paste"]],
          "an empty editable picture offers only Paste");
    Check(![node queue:@"pictureEdit" value:@"cut"] && ![node queue:@"pictureEdit" value:@"print"], "only an offered edit can be requested");
    Check([actions.firstObject handler](), "performing Paste is accepted");
    NSDictionary *action = Exchange(window, 9045, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"pictureEdit"] && [action[@"value"] isEqual:@"paste"], "the requested edit reaches the host");
    Exchange(window, 9045, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"Picture edited"}); Pump();
    NSMutableDictionary *full = [photo mutableCopy]; full[@"value"] = @""; full[@"pictureActions"] = @[@"cut", @"copy", @"paste", @"clear"];
    snapshot[@"nodes"] = @[full]; snapshot[@"revision"] = @2;
    Exchange(window, 9045, 1, session, snapshot); Pump();
    Check([[node.accessibilityCustomActions valueForKey:@"name"] isEqual:@[@"Cut", @"Copy", @"Paste", @"Clear"]], "a picture with content offers every edit");
    NSMutableDictionary *invalid = [photo mutableCopy]; invalid[@"role"] = @"button"; snapshot[@"nodes"] = @[invalid]; snapshot[@"revision"] = @3;
    Check(![Exchange(window, 9045, 1, session, snapshot)[@"ok"] boolValue], "picture actions on another role are rejected");
    [window close]; Pump();
}
static void ButtonMenuTest(void) {
    // A button's own pop-up menu: Show Menu requests the click the host places, on the
    // arrow of a separated menu, and the plugin delivers it as an ordinary click.
    NSWindow *window = Window(@"AXB button menu");
    AXBStepperTestView *canvas = [[AXBStepperTestView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:canvas];
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9046);
    NSMutableDictionary *search = [@{@"id": @"search", @"role": @"button", @"label": @"Search", @"value": @"", @"enabled": @YES, @"visible": @YES,
        @"menu": @"separated", @"frame": @[@20, @20, @160, @24]} mutableCopy];
    NSDictionary *plain = @{@"id": @"plain", @"role": @"button", @"label": @"Plain", @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @60, @160, @24]};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Button menus", @"enabled": @YES, @"nodes": @[search, plain]} mutableCopy];
    Check([Exchange(window, 9046, 1, session, snapshot)[@"ok"] boolValue], "a button with a pop-up menu is accepted"); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject, *other = Provider(window).accessibilityChildren.lastObject;
    Check([node isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)] && [node isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] &&
          ![other isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)], "only a button with a pop-up menu offers Show Menu beside Press");
    Check(![node queue:@"showMenu" value:@"x"] && ![other queue:@"showMenu" value:nil], "Show Menu takes no value and needs the button's menu");
    Check([node accessibilityPerformShowMenu], "Show Menu is accepted");
    NSDictionary *action = Exchange(window, 9046, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"showMenu"] && [action[@"node"] isEqual:@"search"], "Show Menu reaches the host for that button");
    NSDictionary *outside = @{@"action": action[@"id"], @"point": @[@200, @35]};
    Exchange(window, 9046, 1, session, snapshot, nil, nil, outside); Pump(); Pump();
    Check(canvas.presses == 0, "a click outside the button is never delivered");
    Exchange(window, 9046, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"outside"}); Pump();
    Check([node accessibilityPerformShowMenu], "Show Menu can be requested again");
    action = Exchange(window, 9046, 1, session, snapshot)[@"action"];
    NSDictionary *arrow = @{@"action": action[@"id"], @"point": @[@175, @39]};
    Exchange(window, 9046, 1, session, snapshot, nil, nil, arrow); Pump(); Pump();
    Check(canvas.presses == 1 && canvas.releases == 1 && canvas.lastPoint.x == 175 && canvas.lastPoint.y == 39,
          "the menu's click is one ordinary mouse pair at the arrow the host placed");
    Check([Exchange(window, 9046, 1, session, snapshot, nil, nil, arrow)[@"controlInputResult"][@"accepted"] boolValue], "the menu's click has an exact acknowledgement");
    Exchange(window, 9046, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"dispatched"}); Pump();
    NSMutableDictionary *invalid = [search mutableCopy]; invalid[@"menu"] = @"dropdown"; snapshot[@"nodes"] = @[invalid, plain]; snapshot[@"revision"] = @2;
    Check(![Exchange(window, 9046, 1, session, snapshot)[@"ok"] boolValue], "an unknown menu placement is rejected");
    invalid[@"menu"] = @"linked"; invalid[@"role"] = @"checkbox"; invalid[@"value"] = @NO;
    Check(![Exchange(window, 9046, 1, session, snapshot)[@"ok"] boolValue], "a menu on another role is rejected");
    [window close]; Pump();
}
static void SelectionInputTest(void) {
    NSWindow *window = Window(@"AXB native row selection");
    AXBStepperTestView *canvas = [[AXBStepperTestView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:canvas];
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9026);
    NSMutableDictionary *grid = [@{@"generation": @"row-click", @"order": @1, @"rows": @[@"one", @"two"],
        @"columns": @[@{@"id": @"name", @"label": @"Name", @"enabled": @YES, @"editable": @NO, @"selectionTarget": @YES}],
        @"visible": @[@"one", @"two"], @"selected": @[], @"selectionMode": @"multiple",
        @"frames": @{@"one": @{@"name": @[@10, @30, @200, @24]}, @"two": @{@"name": @[@10, @54, @200, @24]}},
        @"actions": @{@"select": @YES, @"reveal": @YES, @"edit": @NO}} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Native selection", @"enabled": @YES,
        @"nodes": @[@{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"", @"visible": @YES,
            @"enabled": @YES, @"frame": @[@10, @20, @300, @140], @"grid": grid}]} mutableCopy];
    Exchange(window, 9026, 1, session, snapshot); Pump();
    AXBGridNode *table = Provider(window).accessibilityChildren.firstObject;
    [table setAccessibilitySelectedRows:[table accessibilityRows]];
    NSDictionary *action = Exchange(window, 9026, 1, session, snapshot)[@"action"];
    NSDictionary *first = @{@"action": action[@"id"], @"serial": @1, @"point": @[@30, @42]};
    Exchange(window, 9026, 1, session, snapshot, nil, nil, first); Pump(); Pump();
    Check(canvas.presses == 1 && canvas.releases == 1 && (canvas.lastFlags & NSEventModifierFlagCommand), "multiple row selection dispatches a complete native command-click");
    Check([Exchange(window, 9026, 1, session, snapshot)[@"controlInputResult"][@"serial"] isEqual:@1], "first native selection click has its own acknowledgement");
    grid[@"selected"] = @[@"one"]; snapshot[@"revision"] = @2;
    NSDictionary *second = @{@"action": action[@"id"], @"serial": @2, @"point": @[@30, @66]};
    Exchange(window, 9026, 1, session, snapshot, nil, nil, second); Pump(); Pump();
    Check(canvas.presses == 2 && canvas.releases == 2, "a second selection step delivers one additional mouse pair");
    Exchange(window, 9026, 1, session, snapshot, nil, nil, second); Pump();
    Check(canvas.presses == 2, "replaying a selection step cannot toggle the row twice");
    grid[@"selected"] = @[@"one", @"two"]; snapshot[@"revision"] = @3;
    Exchange(window, 9026, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    grid[@"selectionMode"] = @"single"; grid[@"selected"] = @[@"one"]; snapshot[@"revision"] = @4;
    Exchange(window, 9026, 1, session, snapshot); Pump();
    [table setAccessibilitySelectedRows:@[[table accessibilityRows][1]]];
    action = Exchange(window, 9026, 1, session, snapshot)[@"action"];
    NSDictionary *single = @{@"action": action[@"id"], @"serial": @1, @"point": @[@30, @66]};
    Exchange(window, 9026, 1, session, snapshot, nil, nil, single); Pump(); Pump();
    Check(canvas.presses == 3 && !(canvas.lastFlags & NSEventModifierFlagCommand), "single row selection uses the normal unmodified click");
    [window close]; Pump();
}
static void ButtonInputTest(void) {
    NSWindow *window = Window(@"AXB guarded button delivery");
    AXBStepperTestView *canvas = [[AXBStepperTestView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:canvas];
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9025);
    NSMutableDictionary *button = [@{@"id": @"remember", @"role": @"button", @"label": @"Remember",
        @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @20, @120, @30]} mutableCopy];
    NSDictionary *caption = @{@"id": @"caption", @"role": @"text", @"label": @"Remember caption",
        @"value": @"Remember", @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @25, @100, @20]};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Button input", @"enabled": @YES, @"nodes": @[button, caption]} mutableCopy];
    Exchange(window, 9025, 1, session, snapshot); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject;
    NSPoint middle = NSMakePoint(NSMidX([node accessibilityFrame]), NSMidY([node accessibilityFrame]));
    Check([Provider(window) accessibilityHitTest:middle] == node, "static caption hit resolves to its overlapping button");
    Check([node accessibilityPerformPress], "ordinary button accepts an accessibility activation");
    NSDictionary *action = Exchange(window, 9025, 1, session, snapshot)[@"action"];
    NSDictionary *input = @{@"action": action[@"id"], @"point": @[@50, @35]};
    Exchange(window, 9025, 1, session, snapshot, nil, nil, input); Pump(); Pump();
    Check(canvas.presses == 1 && canvas.releases == 1 && canvas.lastPoint.x == 50 && canvas.lastPoint.y == 35, "ordinary button receives one complete native mouse pair at the verified point");
    Check([Exchange(window, 9025, 1, session, snapshot, nil, nil, input)[@"controlInputResult"][@"accepted"] boolValue], "ordinary button dispatch has an exact acknowledgement"); Pump();
    Check(canvas.presses == 1, "replaying an ordinary button request cannot repeat its handler");
    Exchange(window, 9025, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"dispatched"}); Pump();
    Check([node accessibilityPerformPress], "ordinary button can request a subsequent activation");
    action = Exchange(window, 9025, 1, session, snapshot)[@"action"];
    input = @{@"action": action[@"id"], @"point": @[@50, @35]};
    Exchange(window, 9025, 1, session, snapshot, nil, nil, input);
    button[@"enabled"] = @NO; snapshot[@"revision"] = @2;
    Exchange(window, 9025, 1, session, snapshot); Pump();
    Check(canvas.presses == 1 && ![Exchange(window, 9025, 1, session, snapshot)[@"controlInputResult"][@"accepted"] boolValue], "disabling a button before native dispatch prevents its handler");
    [window close]; Pump();
}
static CALayer *MessageLayer(CALayer *form, NSString *name, NSRect frame, NSArray<NSString *> *texts) {
    CALayer *layer = [CALayer layer];
    layer.name = name; layer.frame = frame;
    [form addSublayer:layer];
    if (texts) AXBDrawnTextRecordForTesting(layer, texts);
    return layer;
}
// A scroll bar as 4D draws one in a list: a dark track with a light thumb, narrower than the bar,
// from rows first to last of its image, counted from the top.
static CALayer *ScrollerLayer(CALayer *list, NSRect frame, int first, int last) {
    CALayer *scroller = MessageLayer(list, @"vertical_scrollbar", frame, nil);
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    int width = (int)NSWidth(frame), height = (int)NSHeight(frame);
    CGContextRef bar = CGBitmapContextCreate(NULL, width, height, 8, 0, rgb, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(bar, 0.18, 0.18, 0.18, 1); CGContextFillRect(bar, CGRectMake(0, 0, width, height));
    CGContextSetRGBFillColor(bar, 0.4, 0.4, 0.4, 1); CGContextFillRect(bar, CGRectMake(4, height - 1 - last, width - 8, last - first + 1));
    CGImageRef track = CGBitmapContextCreateImage(bar);
    scroller.contents = (__bridge id)track;
    CGImageRelease(track); CGContextRelease(bar); CGColorSpaceRelease(rgb);
    return scroller;
}
static NSArray *MessageChildren(NSView *form) {
    for (NSView *view in form.subviews) if (![view isKindOfClass:AXBWindowView.class] && view.accessibilityChildren.count) return view.accessibilityChildren;
    return @[];
}
static id MessageElement(NSView *form, NSString *name) {
    for (id element in MessageChildren(form)) if ([[element accessibilityIdentifier] isEqual:[@"axb/message/" stringByAppendingString:name]]) return element;
    return nil;
}
static void MessageDialogsTest(void) {
    // A standard 4D message is an internal form whose objects are named layers.
    AXBMessagesEnableForTesting();
    NSWindow *window = Window(@"AXB standard message");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSView *form = [[NSView alloc] initWithFrame:window.contentView.bounds];
    form.wantsLayer = YES;
    [window.contentView addSubview:form];
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
    [form.layer addSublayer:context];
    MessageLayer(context, @"main", NSMakeRect(20, 100, 360, 40), @[@"Delete the selected order?"]);
    MessageLayer(context, @"comment", NSMakeRect(20, 60, 360, 30), nil);
    CALayer *cancel = MessageLayer(context, @"cancel", NSMakeRect(200, 10, 80, 30), @[@"Keep"]);
    CALayer *ok = MessageLayer(context, @"ok", NSMakeRect(290, 10, 90, 30), @[@"Delete"]);
    MessageLayer(context, @"icon", NSMakeRect(10, 100, 40, 40), nil);
    Check(AXBMessagesRefreshWindow(window), "a window whose form objects are standard message layers is published");
    NSArray *children = MessageChildren(form);
    Check(children.count == 3, "message text and both buttons are published; empty and decorative layers are not");
    id main = MessageElement(form, @"main"), keep = MessageElement(form, @"cancel"), remove = MessageElement(form, @"ok");
    Check([[main accessibilityRole] isEqual:NSAccessibilityStaticTextRole] && [[main accessibilityValue] isEqual:@"Delete the selected order?"],
          "the message is static text with its drawn value");
    Check([[keep accessibilityRole] isEqual:NSAccessibilityButtonRole] && [[keep accessibilityLabel] isEqual:@"Keep"] &&
          [[remove accessibilityLabel] isEqual:@"Delete"] && [children indexOfObject:keep] < [children indexOfObject:remove],
          "buttons carry their drawn titles in reading order");
    Check(NSApp.accessibilityApplicationFocusedUIElement == remove, "focus starts on the default button");
    NSRect frame = [remove accessibilityFrame];
    NSPoint expected = [window convertPointFromScreen:NSMakePoint(NSMidX(frame), NSMidY(frame))];
    Check([remove accessibilityPerformPress], "a button press is accepted");
    // 4D discards input queued before its modal loop starts; a press right after publication waits.
    Check([NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:0.2] inMode:NSDefaultRunLoopMode dequeue:NO] == nil,
          "a press right after the window is published is held until it settles");
    NSEvent *down = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSEvent *up = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    Check(down && up && down.window == window && fabs(down.locationInWindow.x - expected.x) < 2 && fabs(down.locationInWindow.y - expected.y) < 2,
          "the press is an ordinary click at the button's center");
    Check(![main accessibilityPerformPress] && ![main isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)], "message text is not actionable");
    AXBDrawnTextRecordForTesting(ok, @[@"Remove"]);
    AXBMessagesRefreshWindow(window);
    Check([[MessageElement(form, @"ok") accessibilityLabel] isEqual:@"Remove"], "redrawn text updates the published title");
    cancel.hidden = YES;
    AXBMessagesRefreshWindow(window);
    Check(!MessageElement(form, @"cancel"), "a hidden button leaves the tree");
    CALayer *box = MessageLayer(context, @"box", NSMakeRect(20, 50, 360, 24), @[@"Default"]);
    AXBMessagesRefreshWindow(window);
    id field = MessageElement(form, @"box");
    Check([[field accessibilityRole] isEqual:NSAccessibilityTextFieldRole] && [[field accessibilityValue] isEqual:@"Default"] &&
          [field isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)], "a Request field is an editable text field");
    Check(NSApp.accessibilityApplicationFocusedUIElement == field, "a Request field drawn after the buttons takes the initial focus");
    Check(NSEqualRanges([field accessibilitySelectedTextRange], NSMakeRange(0, 7)), "the Request answer starts selected, as 4D shows it");
    TextEdits = [NSMutableArray new];
    AXBDrawnTextRecordForTesting(box, @[@"L"]);
    AXBMessagesRefreshWindow(window);
    AXBDrawnTextRecordForTesting(box, @[@"La"]);
    AXBMessagesRefreshWindow(window);
    NSDictionary *first = TextEdits.firstObject[@"info"], *second = TextEdits.lastObject[@"info"];
    Check(TextEdits.count == 2 && TextEdits.firstObject[@"element"] == field && [first[@"AXTextStateChangeType"] isEqual:@1] &&
          [first[@"AXTextChangeValues"] isEqual:(@[@{@"AXTextEditType": @1, @"AXTextChangeValue": @"Default"}, @{@"AXTextEditType": @3, @"AXTextChangeValue": @"L"}])],
          "replacing the selected answer is announced as its removal and the typed character");
    Check([second[@"AXTextChangeValues"] isEqual:(@[@{@"AXTextEditType": @3, @"AXTextChangeValue": @"a"}])] &&
          NSEqualRanges([field accessibilitySelectedTextRange], NSMakeRange(2, 0)) && [field accessibilityNumberOfCharacters] == 2,
          "each typed character is announced and the caret follows it");
    AXBDrawnTextRecordForTesting(box, @[@"L"]);
    AXBMessagesRefreshWindow(window);
    Check([TextEdits.lastObject[@"info"][@"AXTextChangeValues"] isEqual:(@[@{@"AXTextEditType": @1, @"AXTextChangeValue": @"a"}])] &&
          NSEqualRanges([field accessibilitySelectedTextRange], NSMakeRange(1, 0)), "a deletion is announced with the removed text");
    [box removeFromSuperlayer];
    box = MessageLayer(context, @"box", NSMakeRect(20, 50, 360, 24), @[@"Lo"]);
    AXBMessagesRefreshWindow(window);
    Check(MessageElement(form, @"box") == field && [[field accessibilityValue] isEqual:@"Lo"] &&
          [TextEdits.lastObject[@"info"][@"AXTextChangeValues"] isEqual:(@[@{@"AXTextEditType": @3, @"AXTextChangeValue": @"o"}])],
          "a replaced field layer keeps its element, so focus and typing echo continue");
    AXBDrawnTextRecordForTesting(box, nil);
    AXBMessagesRefreshWindow(window);
    Check(MessageElement(form, @"box") == field && [[field accessibilityValue] isEqual:@""] &&
          [TextEdits.lastObject[@"info"][@"AXTextChangeValues"] isEqual:(@[@{@"AXTextEditType": @1, @"AXTextChangeValue": @"Lo"}])],
          "deleting the whole answer leaves an empty, still-published field");
    TextEdits = nil;
    MessageLayer(context, @"customButton", NSMakeRect(20, 10, 80, 30), @[@"Other"]);
    Check(!AXBMessagesRefreshWindow(window) && MessageChildren(form).count == 0, "any other object name leaves the window untouched");
    Check(NSApp.accessibilityApplicationFocusedUIElement != field, "an unpublished message window releases the application focus");
    [window close]; Pump();
    // An empty default answer is still an editable field, and closing returns focus to AppKit.
    NSWindow *request = Window(@"AXB standard request");
    [request makeKeyAndOrderFront:nil]; Pump();
    NSView *requestForm = [[NSView alloc] initWithFrame:request.contentView.bounds];
    requestForm.wantsLayer = YES;
    [request.contentView addSubview:requestForm];
    CALayer *requestContext = [CALayer layer]; requestContext.name = @"formContext"; requestContext.frame = requestForm.layer.bounds;
    [requestForm.layer addSublayer:requestContext];
    MessageLayer(requestContext, @"main", NSMakeRect(20, 100, 360, 40), @[@"Name?"]);
    MessageLayer(requestContext, @"box", NSMakeRect(20, 60, 360, 24), @[]);
    MessageLayer(requestContext, @"ok", NSMakeRect(290, 10, 90, 30), @[@"OK"]);
    Check(AXBMessagesRefreshWindow(request), "a Request with an empty default answer is published");
    id empty = MessageElement(requestForm, @"box");
    Check(empty && [[empty accessibilityValue] isEqual:@""] && NSApp.accessibilityApplicationFocusedUIElement == empty, "an empty Request field is published and focused");
    [request close]; Pump();
    Check(NSApp.accessibilityApplicationFocusedUIElement != empty, "closing a message window releases its focus override");
    // Text follows an image only while that image lives; a new image at a reused address has none.
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, 4, 4, 8, 16, space, kCGImageAlphaPremultipliedLast);
    uintptr_t freed = 0;
    @autoreleasepool {
        CGImageRef image = CGBitmapContextCreateImage(bitmap);
        AXBDrawnTextRecordImageForTesting(image, @[@"Old"]);
        Check([AXBDrawnTextForImageForTesting(image) isEqual:@[@"Old"]], "drawn text follows its image");
        freed = (uintptr_t)image;
        CGImageRelease(image);
    }
    BOOL clean = YES;
    for (int i = 0; i < 64; i++) {
        CGImageRef image = CGBitmapContextCreateImage(bitmap);
        clean = clean && AXBDrawnTextForImageForTesting(image) == nil;
        BOOL reused = (uintptr_t)image == freed;
        CGImageRelease(image);
        if (reused) break;
    }
    CGContextRelease(bitmap); CGColorSpaceRelease(space);
    Check(clean, "a freed image's text never attaches to a later image");
}
static id FindElement(NSArray *elements, NSString *identifier) {
    for (id element in elements) {
        if ([[element accessibilityIdentifier] isEqual:identifier]) return element;
        // A list holds its lines.
        if ([[element accessibilityRole] isEqual:NSAccessibilityListRole]) { id found = FindElement([element accessibilityChildren], identifier); if (found) return found; }
    }
    return nil;
}
static id ProgressElement(NSView *form, NSString *identifier) {
    for (NSView *view in form.subviews) { id found = FindElement(view.accessibilityChildren, identifier); if (found) return found; }
    return nil;
}
static NSArray *ProgressChildren(NSView *form) {
    for (NSView *view in form.subviews) if (view.accessibilityChildren.count) return view.accessibilityChildren;
    return @[];
}
static CALayer *Child(CALayer *context, NSString *name) {
    for (CALayer *layer in context.sublayers) if ([layer.name isEqual:name]) return layer;
    return nil;
}
// One progress of 4D's Progress component: a subform whose form context holds its objects.
static CALayer *ProgressLayers(CALayer *window, NSRect frame, NSString *title, NSString *message, NSString *value, BOOL stop) {
    CALayer *subform = MessageLayer(window, @"Subform1", frame, nil);
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = subform.bounds;
    [subform addSublayer:context];
    MessageLayer(context, @"Picture3", NSMakeRect(0, 0, 400, 68), nil);
    MessageLayer(context, @"ThermoProgress", NSMakeRect(56, 20, 333, 23), nil);
    MessageLayer(context, @"Message1", NSMakeRect(50, 23, 355, 48), title ? @[title] : nil);
    MessageLayer(context, @"Message2", NSMakeRect(50, -12, 355, 44), message ? @[message] : nil);
    MessageLayer(context, @"ProgressValue", NSMakeRect(7, -162, 211, 48), @[value]);
    if (stop) MessageLayer(context, @"StopButton", NSMakeRect(366, 22, 28, 28), nil);
    return context;
}
static void ProgressWindowsTest(void) {
    AXBProgressEnableForTesting();
    NSWindow *window = Window(@"AXB progress");
    [window orderFront:nil]; Pump();
    NSView *form = [[NSView alloc] initWithFrame:window.contentView.bounds];
    form.wantsLayer = YES;
    [window.contentView addSubview:form];
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
    [form.layer addSublayer:context];
    CALayer *first = ProgressLayers(context, NSMakeRect(0, 100, 400, 68), @"Importing orders", @"Order 3 of 10", @"0.3", YES);
    CALayer *second = ProgressLayers(context, NSMakeRect(0, 32, 400, 68), @"Waiting for server", nil, @"-1", NO);
    Check(AXBProgressRefreshWindow(window), "a window holding Progress component forms is published");
    NSArray *children = ProgressChildren(form);
    id bar = ProgressElement(form, @"axb/progress/1/progress"), message = ProgressElement(form, @"axb/progress/1/message");
    id stop = ProgressElement(form, @"axb/progress/1/stop"), waiting = ProgressElement(form, @"axb/progress/2/progress");
    Check(children.count == 4 && children[0] == bar && children[1] == message && children[2] == stop && children[3] == waiting,
          "each progress is published top to bottom: indicator, message, then Stop; empty messages and absent buttons are not");
    Check([[bar accessibilityRole] isEqual:NSAccessibilityProgressIndicatorRole] && [[bar accessibilityLabel] isEqual:@"Importing orders"] &&
          [[bar accessibilityValue] isEqual:@30] && [[bar accessibilityMinValue] isEqual:@0] && [[bar accessibilityMaxValue] isEqual:@100],
          "the indicator is labelled with the title and reports the stored progress as a percentage");
    Check([[message accessibilityRole] isEqual:NSAccessibilityStaticTextRole] && [[message accessibilityValue] isEqual:@"Order 3 of 10"], "the message is static text");
    Check([[stop accessibilityRole] isEqual:NSAccessibilityButtonRole] && [[stop accessibilityLabel] isEqual:@"Stop"] &&
          [stop isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] && ![bar accessibilityPerformPress], "Stop is a button; the indicator is not actionable");
    NSRect barFrame = [bar accessibilityFrame], messageFrame = [message accessibilityFrame];
    Check(NSMaxY(barFrame) > NSMaxY(messageFrame) && NSMinX(barFrame) <= NSMinX(messageFrame),
          "the indicator's frame includes its title, so it reads before the message overlapping its bar");
    Check([[waiting accessibilityLabel] isEqual:@"Waiting for server"] && [waiting accessibilityValue] == nil && [waiting accessibilityMaxValue] == nil,
          "an indeterminate progress has no value");
    NSRect frame = [stop accessibilityFrame];
    NSPoint expected = [window convertPointFromScreen:NSMakePoint(NSMidX(frame), NSMidY(frame))];
    Check([stop accessibilityPerformPress], "a Stop press is accepted");
    NSEvent *down = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSEvent *up = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    Check(down && up && down.window == window && fabs(down.locationInWindow.x - expected.x) < 2 && fabs(down.locationInWindow.y - expected.y) < 2,
          "the press is an ordinary click at the Stop button's center");
    Posts = [NSMutableArray new];
    AXBDrawnTextRecordForTesting(Child(first, @"ProgressValue"), @[@"0,75"]);
    AXBDrawnTextRecordForTesting(Child(first, @"Message2"), @[@"Order 8 of 10"]);
    AXBProgressRefreshWindow(window);
    BOOL announced = NO;
    for (NSDictionary *post in Posts) announced |= post[@"element"] == bar && [post[@"notification"] isEqual:NSAccessibilityValueChangedNotification];
    Check([[bar accessibilityValue] isEqual:@75] && [[message accessibilityValue] isEqual:@"Order 8 of 10"] && announced,
          "a redrawn progress, with either decimal separator, updates and announces its value");
    Posts = nil;
    [first.superlayer removeFromSuperlayer];
    AXBProgressRefreshWindow(window);
    Check(ProgressChildren(form).count == 1 && ProgressElement(form, @"axb/progress/1/progress") == waiting &&
          [[waiting accessibilityLabel] isEqual:@"Waiting for server"],
          "a finished progress leaves the tree; the others keep their elements and take its position");
    MessageLayer(context, @"main", NSMakeRect(20, 10, 80, 30), @[@"Other"]);
    [second.superlayer removeFromSuperlayer];
    Check(!AXBProgressRefreshWindow(window) && ProgressChildren(form).count == 0, "a window without progress forms is left untouched");
    [window close]; Pump();
}
static id QueryElement(NSView *form, NSString *key) {
    return ProgressElement(form, [@"axb/query/" stringByAppendingString:key]);
}
// One criterion line: a subform whose form context holds the line form's objects.
static CALayer *QueryLine(CALayer *window, NSString *name, NSRect frame, NSString *field, NSString *comparison, NSString *value, BOOL conjunction) {
    CALayer *subform = MessageLayer(window, name, frame, nil);
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = subform.bounds;
    [subform addSublayer:context];
    if (conjunction) MessageLayer(context, @"operator", NSMakeRect(-10, 6, 90, 39), @[@"And"]);
    MessageLayer(context, @"target", NSMakeRect(65, -4, 264, 48), @[field]);
    MessageLayer(context, @"b.field", NSMakeRect(304, 13, 28, 28), nil);
    MessageLayer(context, @"popup.0", NSMakeRect(322, 7, 188, 39), @[comparison]);
    MessageLayer(context, @"box.1", NSMakeRect(495, -3, 308, 46), @[value]);
    MessageLayer(context, @"old_value", NSMakeRect(-10, -75, 182, 48), @[@"0"]);
    MessageLayer(context, @"delete", NSMakeRect(780, 13, 28, 28), nil);
    MessageLayer(context, @"add", NSMakeRect(799, 13, 28, 28), nil);
    return context;
}
static void QueryEditorTest(void) {
    // 4D's Query editor is a form of its internal runtime component, drawn as named layers.
    AXBQueryEditorEnableForTesting();
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 300, 840, 160) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO; window.title = @"AXB Query editor";
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSView *form = [[NSView alloc] initWithFrame:window.contentView.bounds];
    form.wantsLayer = YES;
    [window.contentView addSubview:form];
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
    [form.layer addSublayer:context];
    MessageLayer(context, @"top.button.action", NSMakeRect(-6, 133, 50, 35), nil);
    MessageLayer(context, @"top.button.destination", NSMakeRect(33, 133, 190, 35), @[@"Create new selection"]);
    MessageLayer(context, @"Text", NSMakeRect(14, 103, 66, 16), @[@"Find:"]);
    MessageLayer(context, @"Text1", NSMakeRect(984, -110, 551, 96), @[@"A note left in the form"]);
    CALayer *second = QueryLine(context, @"queryLine2", NSMakeRect(10, 50, 822, 36), @"[Orders]Amount", @"is strictly greater than", @"Number", YES).superlayer;
    CALayer *first = QueryLine(context, @"queryLine1", NSMakeRect(10, 86, 822, 36), @"[Orders]Customer", @"starts with", @"Customer 3", NO);
    MessageLayer(context, @"bottom.b.cancel", NSMakeRect(635, 15, 90, 30), @[@"Cancel"]);
    MessageLayer(context, @"bottom.b.query", NSMakeRect(735, 15, 90, 30), @[@"Query"]);
    Check(AXBQueryEditorRefreshWindow(window), "a window holding the Query editor's form is published");
    NSArray *keys = [ProgressChildren(form) valueForKey:@"accessibilityIdentifier"];
    NSArray *expected = @[@"axb/query/options", @"axb/query/destination", @"axb/query/line1/target", @"axb/query/line1/popup.0", @"axb/query/line1/box.1",
        @"axb/query/line1/delete", @"axb/query/line1/add", @"axb/query/line2/operator", @"axb/query/line2/target", @"axb/query/line2/popup.0",
        @"axb/query/line2/box.1", @"axb/query/line2/delete", @"axb/query/line2/add", @"axb/query/cancel", @"axb/query/query"];
    Check([keys isEqual:expected], "each criterion is published top to bottom between the editor's top buttons and Cancel and Query; notes and copies are not");
    id field = QueryElement(form, @"line1/target"), comparison = QueryElement(form, @"line1/popup.0"), value = QueryElement(form, @"line1/box.1");
    Check([[field accessibilityRole] isEqual:NSAccessibilityPopUpButtonRole] && [[field accessibilityLabel] isEqual:@"Field"] &&
          [[field accessibilityValue] isEqual:@"[Orders]Customer"], "a criterion's field is a pop-up button showing the field");
    Check([[comparison accessibilityLabel] isEqual:@"Comparison"] && [[comparison accessibilityValue] isEqual:@"starts with"] &&
          [comparison isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)], "its comparison is a pop-up button that opens 4D's menu");
    Check([[value accessibilityRole] isEqual:NSAccessibilityTextFieldRole] && [[value accessibilityValue] isEqual:@"Customer 3"] &&
          [value isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] && [value isAccessibilitySelectorAllowed:@selector(setAccessibilityFocused:)],
          "its value is an editable text field");
    id empty = QueryElement(form, @"line2/box.1");
    Check([[empty accessibilityValue] isEqual:@""] && [[empty accessibilityPlaceholderValue] isEqual:@"Number"], "an empty value's drawn placeholder is its placeholder, not its value");
    Check([[QueryElement(form, @"line2/operator") accessibilityValue] isEqual:@"And"] && [[QueryElement(form, @"line1/add") accessibilityLabel] isEqual:@"Add line"] &&
          [[QueryElement(form, @"options") accessibilityLabel] isEqual:@"Query options"], "the conjunction and the icon buttons are labelled");
    // Pressing the field clicks its arrow, which opens the field list.
    CALayer *arrow = nil;
    for (CALayer *layer in first.sublayers) if ([layer.name isEqual:@"b.field"]) arrow = layer;
    NSRect arrowFrame = [arrow.superlayer convertRect:NSInsetRect(arrow.frame, 5, 5) toLayer:form.layer];
    NSPoint expectedPoint = [form convertPoint:NSMakePoint(NSMidX(arrowFrame), NSMidY(arrowFrame)) toView:nil];
    Check([field accessibilityPerformPress], "pressing the field is accepted");
    NSEvent *down = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    Check(down && fabs(down.locationInWindow.x - expectedPoint.x) < 2 && fabs(down.locationInWindow.y - expectedPoint.y) < 2,
          "the press is an ordinary click on the field's arrow");
    // The field list: one layer drawn with every item.
    // 4D opens it just below the field it chooses for.
    NSRect fieldFrame = [field accessibilityFrame];
    NSWindow *chooser = [[NSWindow alloc] initWithContentRect:NSMakeRect(NSMinX(fieldFrame) + 10, NSMinY(fieldFrame) - 241, 231, 241) styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered defer:NO];
    chooser.releasedWhenClosed = NO;
    [chooser orderFront:nil]; Pump();
    NSView *listForm = [[NSView alloc] initWithFrame:chooser.contentView.bounds];
    listForm.wantsLayer = YES;
    [chooser.contentView addSubview:listForm];
    CALayer *listContext = [CALayer layer]; listContext.name = @"formContext"; listContext.frame = listForm.layer.bounds;
    [listForm.layer addSublayer:listContext];
    CALayer *list = MessageLayer(listContext, @"table.list", NSMakeRect(-5, -4, 240, 250), @[@"[Orders]", @"Amount", @"Customer", @"id"]);
    AXBDrawnTextRecordOriginsForTesting(list, @[[NSValue valueWithPoint:NSMakePoint(39, 18.5)], [NSValue valueWithPoint:NSMakePoint(54, 36.5)],
        [NSValue valueWithPoint:NSMakePoint(54, 54.5)], [NSValue valueWithPoint:NSMakePoint(54, 72.5)]]);
    MessageLayer(listContext, @"b.done", NSMakeRect(381, 184, 77, 32), @[@"Return"]);
    // A table longer than the list: its scroll bar's thumb is at the top.
    ScrollerLayer(list, NSMakeRect(220, 5, 15, 240), 2, 120);
    Check(AXBQueryEditorRefreshWindow(chooser), "the field list is published");
    NSArray *children = ProgressChildren(listForm), *rows = [children subarrayWithRange:NSMakeRange(0, MIN(children.count, 4))];
    id bar = children.lastObject;
    Check(children.count == 5 && [[bar accessibilityRole] isEqual:NSAccessibilityScrollBarRole] && [[bar accessibilityLabel] isEqual:@"Fields"] && [[bar accessibilityValue] isEqual:@0] &&
          [bar isAccessibilitySelectorAllowed:@selector(accessibilityPerformIncrement)] && [[[rows[1] accessibilityCustomActions] valueForKey:@"name"] isEqual:@[@"Scroll down"]] &&
          [rows[1] accessibilityParent] != bar, "the list's scroll bar follows its fields, which stay the window's own and offer to scroll down");
    Check([[rows valueForKey:@"accessibilityLabel"] isEqual:(@[@"[Orders]", @"Amount", @"Customer", @"id"])] &&
          [[rows.firstObject accessibilityRole] isEqual:NSAccessibilityButtonRole], "each item of the list is a button, in the list's order");
    NSRect top = [rows[0] accessibilityFrame], next = [rows[1] accessibilityFrame];
    Check(fabs(NSHeight(top) - 18) < 0.5 && fabs(NSMinY(top) - NSMaxY(next)) < 0.5 && NSMinY(top) > NSMinY(next),
          "each item covers its own line, one line height apart, the first at the top");
    Check(NSApp.accessibilityApplicationFocusedUIElement == rows[2], "the list starts on the field the criterion shows");
    NSPoint rowCenter = [chooser convertPointFromScreen:NSMakePoint(NSMidX([rows[1] accessibilityFrame]), NSMidY([rows[1] accessibilityFrame]))];
    Check([rows[1] accessibilityPerformPress], "pressing an item is accepted");
    down = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    Check(down && down.window == chooser && fabs(down.locationInWindow.y - rowCenter.y) < 2, "the press is an ordinary click on that item's line");
    [chooser close]; Pump();
    Check(NSApp.accessibilityApplicationFocusedUIElement != rows[2] && NSApp.accessibilityApplicationFocusedUIElement == field,
          "closing the list returns focus from it to the criterion's field it chose for");
    [second removeFromSuperlayer];
    AXBQueryEditorRefreshWindow(window);
    Check(!QueryElement(form, @"line2/operator") && QueryElement(form, @"line1/target") == field, "a removed criterion leaves the tree; the others keep their elements");
    [first.superlayer removeFromSuperlayer];
    Check(!AXBQueryEditorRefreshWindow(window) && ProgressChildren(form).count == 0, "a window without criteria is left untouched");
    [window close]; Pump();
}
static CALayer *ReportSubform(CALayer *parent, NSString *name, NSRect frame) {
    CALayer *subform = MessageLayer(parent, name, frame, nil);
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = subform.bounds;
    [subform addSublayer:context];
    return context;
}
static void QuickReportTest(void) {
    // 4D's Quick Report editor: a toolbar, the report area, a status line, and its panels and sheet.
    AXBQuickReportEnableForTesting();
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 200, 1060, 498) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO; window.title = @"AXB Quick Report";
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSView *form = [[NSView alloc] initWithFrame:window.contentView.bounds];
    form.wantsLayer = YES;
    [window.contentView addSubview:form];
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
    [form.layer addSublayer:context];
    MessageLayer(context, @"status.records", NSMakeRect(5, 2, 1048, 15), @[@"Number of records: 5"]);
    CALayer *report = ReportSubform(context, @"myQR", NSMakeRect(0, 20, 1060, 386));
    // The sheet: each column's title in a header button HIToolbox draws, then the row titles left
    // of the divider and the cells' texts, by baseline from the top left.
    CALayer *area = MessageLayer(report, @"nqr", NSMakeRect(-5, -5, 1070, 396),
                                 @[@"[Orders]Customer", @"[Orders]Amount", @"Customer", @"Amount", @"Title", @"Format", @"Grand Total", @"###,##0.00"]);
    AXBDrawnTextRecordOriginsForTesting(area, @[[NSValue valueWithPoint:NSMakePoint(84, 19.5)], [NSValue valueWithPoint:NSMakePoint(212, 19.5)],
        [NSValue valueWithPoint:NSMakePoint(85, 54)], [NSValue valueWithPoint:NSMakePoint(213, 54)], [NSValue valueWithPoint:NSMakePoint(7, 54)],
        [NSValue valueWithPoint:NSMakePoint(7, 84)], [NSValue valueWithPoint:NSMakePoint(7, 114)], [NSValue valueWithPoint:NSMakePoint(213, 84)]]);
    AXBDrawnTextRecordThemedForTesting(area, [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 2)]);
    AXBDrawnTextRecordThemedBoxesForTesting(area, @{@0: [NSValue valueWithRect:NSMakeRect(84, 6, 124, 27)], @1: [NSValue valueWithRect:NSMakeRect(212, 6, 124, 27)]});
    MessageLayer(context, @"plus.line", NSMakeRect(77, 20, 2, 386), nil).hidden = YES;
    for (NSArray *button in @[@[@"toolbar.opened.new", @"New", @11], @[@"toolbar.opened.destination", @"Destination", @210], @[@"toolbar.opened.run", @"Execute", @358],
                              @[@"toolbar.opened.fields", @"Fields", @976]])
        MessageLayer(context, button[0], NSMakeRect([button[2] doubleValue], 415, 64, 61), @[button[1]]);
    CALayer *panel = ReportSubform(context, @"tool.destination", NSMakeRect(0, 303, 1060, 103));
    MessageLayer(panel, @"Text", NSMakeRect(10, 69, 164, 23), @[@"Destination"]);
    MessageLayer(panel, @"file", NSMakeRect(170, 16, 69, 76), @[@"File"]);
    MessageLayer(panel, @"printer", NSMakeRect(243, 16, 69, 76), @[@"Print"]);
    MessageLayer(panel, @"html", NSMakeRect(316, 16, 69, 76), @[@"HTML"]);
    MessageLayer(panel, @"select", NSMakeRect(244, 17, 67, 74), nil);
    MessageLayer(panel, @"close", NSMakeRect(1035, 78, 30, 30), nil);
    MessageLayer(panel, @"left", NSMakeRect(0, -93, 83, 44), @[@"0"]);
    Check(AXBQuickReportRefreshWindow(window), "a window holding the Quick Report editor's form is published");
    id run = ProgressElement(form, @"axb/report/run"), file = ProgressElement(form, @"axb/report/destination/file"), print = ProgressElement(form, @"axb/report/destination/printer");
    Check([[run accessibilityRole] isEqual:NSAccessibilityButtonRole] && [[run accessibilityLabel] isEqual:@"Execute"], "toolbar buttons are published by their drawn titles");
    Check([[file accessibilityRole] isEqual:NSAccessibilityRadioButtonRole] && [[file accessibilityValue] isEqual:@NO] && [[print accessibilityValue] isEqual:@YES],
          "the destinations are radio buttons; the framed one is chosen");
    Check([[ProgressElement(form, @"axb/report/destination/close") accessibilityLabel] isEqual:@"Close"] && !ProgressElement(form, @"axb/report/destination/left"),
          "the panel's Close is labelled and its objects parked outside it are not published");
    id table = ProgressElement(form, @"axb/report/table");
    NSMutableArray *cells = [NSMutableArray new];
    for (id row in [table accessibilityRows]) [cells addObject:[[row accessibilityChildren] valueForKey:@"accessibilityValue"]];
    Check([[table accessibilityRole] isEqual:NSAccessibilityTableRole] && [[table accessibilityLabel] isEqual:@"Report"] &&
          [[[table accessibilityColumnHeaderUIElements] valueForKey:@"accessibilityValue"] isEqual:(@[@"Row", @"[Orders]Customer", @"[Orders]Amount"])] &&
          [cells isEqual:(@[@[@"Title", @"Customer", @"Amount"], @[@"Format", @"", @"###,##0.00"], @[@"Grand Total", @"", @""]])],
          "the report's sheet is a table: its row titles, then a column per header button, and each cell's drawn text");
    NSArray *sheetRows = [table accessibilityRows];
    id titleRow = sheetRows[0], formatRow = sheetRows[1];
    id title = [titleRow accessibilityChildren][0], format = [formatRow accessibilityChildren][2];
    id header = [table accessibilityColumnHeaderUIElements][1];
    Check(![title isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] && [format isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] &&
          [format isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)] && [header isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)],
          "a report column's cells can be written; every cell and column title has Show Menu");
    // The sheet reads where the pointer is: Show Menu moves it to a secondary click on the cell,
    // and puts it back.
    NSPoint pointer = NSEvent.mouseLocation;
    NSRect cellFrame = [format accessibilityFrame];
    Check([format accessibilityPerformShowMenu], "a cell's Show Menu is accepted");
    NSEvent *secondary = [NSApp nextEventMatchingMask:NSEventMaskRightMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSPoint moved = NSEvent.mouseLocation;
    [NSApp nextEventMatchingMask:NSEventMaskRightMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSPoint target = [window convertPointToScreen:secondary.locationInWindow];
    Check(secondary && NSPointInRect(target, cellFrame) && fabs(moved.x - target.x) < 1 && fabs(moved.y - target.y) < 1,
          "Show Menu is a secondary click on the cell, with the pointer there");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    Check(fabs(NSEvent.mouseLocation.x - pointer.x) < 1 && fabs(NSEvent.mouseLocation.y - pointer.y) < 1, "the pointer goes back afterwards");
    // Writing a cell edits it in place: a double click, Command-A, the text, then Tab.
    [format setAccessibilityValue:@"0.00"];
    NSMutableArray *typed = [NSMutableArray new];
    NSInteger clicks = 0;
    for (NSEvent *event; (event = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskKeyDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5]
                                                    inMode:NSDefaultRunLoopMode dequeue:YES]);) {
        if (event.type == NSEventTypeLeftMouseDown) clicks = event.clickCount;
        else [typed addObject:event.modifierFlags & NSEventModifierFlagCommand ? [@"cmd-" stringByAppendingString:event.characters] : event.characters];
    }
    [NSApp discardEventsMatchingMask:NSEventMaskAny beforeEvent:nil];
    Check(clicks == 2 && [typed isEqual:(@[@"cmd-a", @"0", @".", @"0", @"0", @"\t"])], "writing a cell double-clicks it, selects its text, types the value and ends with Tab");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    Check([[ProgressElement(form, @"axb/report/status") accessibilityValue] isEqual:@"Number of records: 5"], "the record count is published");
    // The Fields sheet is modal: only it is published while it is open.
    CALayer *sheet = ReportSubform(context, @"settings.dial", NSMakeRect(260, 25, 540, 448));
    CALayer *fields = MessageLayer(sheet, @"field.list", NSMakeRect(6, 68, 249, 330), @[@"id", @"Customer"]);
    AXBDrawnTextRecordOriginsForTesting(fields, @[[NSValue valueWithPoint:NSMakePoint(24, 20)], [NSValue valueWithPoint:NSMakePoint(24, 38)]]);
    MessageLayer(sheet, @"b.remove.one", NSMakeRect(253, 270, 34, 40), nil);
    MessageLayer(sheet, @"ok", NSMakeRect(451, 34, 85, 32), @[@"OK"]);
    AXBQuickReportRefreshWindow(window);
    NSArray *keys = [ProgressChildren(form) valueForKey:@"accessibilityIdentifier"];
    id available = ProgressElement(form, @"axb/report/sheet/fields");
    Check([keys isEqual:(@[@"axb/report/sheet/fields", @"axb/report/sheet/b.remove.one", @"axb/report/sheet/ok"])] &&
          [[[available accessibilityChildren] valueForKey:@"accessibilityIdentifier"] isEqual:(@[@"axb/report/sheet/field/id", @"axb/report/sheet/field/Customer"])],
          "while the Fields sheet is open, only its list of fields and its buttons are published");
    id field = ProgressElement(form, @"axb/report/sheet/field/Customer");
    Check([[ProgressElement(form, @"axb/report/sheet/b.remove.one") accessibilityLabel] isEqual:@"Remove column"], "the sheet's arrow buttons are labelled");
    Check([field accessibilityPerformPress], "pressing an available field is accepted");
    NSEvent *first = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSEvent *second = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    Check(first.clickCount == 1 && second.clickCount == 2 && NSEqualPoints(first.locationInWindow, second.locationInWindow),
          "the press is an ordinary double click on that field's line, which adds it");
    [sheet.superlayer removeFromSuperlayer];
    [report.superlayer removeFromSuperlayer];
    Check(!AXBQuickReportRefreshWindow(window) && ProgressChildren(form).count == 0, "a window without the report area is left untouched");
    [window close]; Pump();
}
static void OrderByEditorTest(void) {
    // 4D's Order By editor: the available fields, the ordered ones with their direction
    // triangles, the buttons that move them, and Sort.
    AXBOrderByEditorEnableForTesting();
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 200, 580, 360) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO; window.title = @"AXB Order by";
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSView *form = [[NSView alloc] initWithFrame:window.contentView.bounds];
    form.wantsLayer = YES;
    [window.contentView addSubview:form];
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
    [form.layer addSublayer:context];
    MessageLayer(context, @"tFields.title", NSMakeRect(10, 324, 170, 16), @[@"Available Fields"]);
    CALayer *fields = MessageLayer(context, @"tFields", NSMakeRect(5, 51, 268, 270), @[@"id", @"Customer"]);
    AXBDrawnTextRecordOriginsForTesting(fields, @[[NSValue valueWithPoint:NSMakePoint(23, 18.5)], [NSValue valueWithPoint:NSMakePoint(23, 36.5)]]);
    CALayer *ordered = MessageLayer(context, @"tSortedFields", NSMakeRect(307, 76, 268, 245), @[@"[Orders]Customer", @"[Orders]Amount"]);
    AXBDrawnTextRecordOriginsForTesting(ordered, @[[NSValue valueWithPoint:NSMakePoint(7, 18.5)], [NSValue valueWithPoint:NSMakePoint(7, 36.5)]]);
    MessageLayer(ordered, @"vertical_scrollbar", NSMakeRect(248, 5, 15, 235), nil);
    // A dark list whose first line ends with a light triangle pointing down, its second up.
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef paint = CGBitmapContextCreate(NULL, 268, 245, 8, 0, rgb, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(paint, 0.15, 0.15, 0.15, 1); CGContextFillRect(paint, CGRectMake(0, 0, 268, 245));
    CGContextSetRGBFillColor(paint, 1, 1, 1, 1);
    for (int row = 0; row < 7; row++) {
        CGContextFillRect(paint, CGRectMake(232 + row, 245 - 9 - row - 1, 12 - 2 * row, 1));  // down: narrows as it descends
        CGContextFillRect(paint, CGRectMake(238 - row, 245 - 27 - row - 1, 2 * row + 1, 1));  // up: widens as it descends
    }
    CGImageRef image = CGBitmapContextCreateImage(paint);
    ordered.contents = (__bridge id)image;
    CGImageRelease(image); CGContextRelease(paint); CGColorSpaceRelease(rgb);
    for (NSString *name in @[@"bOne", @"bRemoveOne", @"bRemoveAll"]) MessageLayer(context, name, NSMakeRect(273, 211 - 34 * [@[@"bOne", @"bRemoveOne", @"bRemoveAll"] indexOfObject:name], 34, 40), nil);
    MessageLayer(context, @"bCancel", NSMakeRect(353, 9, 106, 32), @[@"Cancel"]);
    MessageLayer(context, @"bOK", NSMakeRect(469, 9, 106, 32), @[@"Sort"]);
    Check(AXBOrderByEditorRefreshWindow(window), "a window holding the Order By editor's form is published");
    id customer = ProgressElement(form, @"axb/order/field/Customer");
    Check([[customer accessibilityRole] isEqual:NSAccessibilityButtonRole] && [[ProgressElement(form, @"axb/order/fields.title") accessibilityValue] isEqual:@"Available Fields"],
          "the available fields are buttons, under their caption");
    Check([[ProgressElement(form, @"axb/order/bOne") accessibilityLabel] isEqual:@"Add field"] && [[ProgressElement(form, @"axb/order/bRemoveOne") accessibilityLabel] isEqual:@"Remove field"] &&
          [[ProgressElement(form, @"axb/order/bRemoveAll") accessibilityLabel] isEqual:@"Remove all fields"] && [[ProgressElement(form, @"axb/order/bOK") accessibilityLabel] isEqual:@"Sort"],
          "the arrow buttons are labelled, and Sort by its title");
    id down = ProgressElement(form, @"axb/order/order/[Orders]Customer/descending"), up = ProgressElement(form, @"axb/order/order/[Orders]Amount/descending");
    id available = ProgressElement(form, @"axb/order/fields"), ordering = ProgressElement(form, @"axb/order/order");
    Check([[available accessibilityLabel] isEqual:@"Available Fields"] && [customer accessibilityParent] == available && [down accessibilityParent] == ordering &&
          [[ordering accessibilityRole] isEqual:NSAccessibilityListRole], "each list holds its lines, named by its caption; the ordered list holds each line's direction");
    Check(ProgressElement(form, @"axb/order/order/[Orders]Customer") && [[down accessibilityRole] isEqual:NSAccessibilityCheckBoxRole] &&
          [[down accessibilityLabel] isEqual:@"Descending"] && [[down accessibilityValue] isEqual:@YES] && [[up accessibilityValue] isEqual:@NO],
          "each ordered field is followed by its direction: Descending, checked where its triangle points down");
    NSRect triangle = [down accessibilityFrame], line = [ProgressElement(form, @"axb/order/order/[Orders]Customer") accessibilityFrame];
    Check(NSMinX(triangle) > NSMidX(line) && NSMinY(triangle) >= NSMinY(line) - 0.5 && NSMaxY(triangle) <= NSMaxY(line) + 0.5, "the direction covers the triangle at its line's end");
    Check([customer accessibilityPerformPress], "pressing an available field is accepted");
    NSEvent *first = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSEvent *second = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    Check(first.clickCount == 1 && second.clickCount == 2, "the press is a double click on the field, which orders by it");
    [ordered removeFromSuperlayer];
    Check(!AXBOrderByEditorRefreshWindow(window) && ProgressChildren(form).count == 0, "a window without the ordered list is left untouched");
    [window close]; Pump();
}
// A form view that records the scroll-wheel events it receives.
@interface AXBScrollRecorderView : NSView
@property(nonatomic, strong) NSMutableArray<NSEvent *> *scrolls;
@end
@implementation AXBScrollRecorderView
- (void)scrollWheel:(NSEvent *)event { if (!self.scrolls) self.scrolls = [NSMutableArray new]; [self.scrolls addObject:event]; }
@end
static void FormulaEditorTest(void) {
    // 4D's formula editor: its lists of fields, operators and commands, the menus that choose
    // what they show, the formula and its buttons.
    AXBFormulaEditorEnableForTesting();
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 200, 660, 350) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO; window.title = @"AXB Formula Editor";
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    AXBScrollRecorderView *form = [[AXBScrollRecorderView alloc] initWithFrame:window.contentView.bounds];
    form.wantsLayer = YES;
    [window.contentView addSubview:form];
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
    [form.layer addSublayer:context];
    MessageLayer(context, @"helpString", NSMakeRect(20, 307, 602, 13), @[@"Choose below the elements which will enable you to build your formula"]);
    MessageLayer(context, @"_ope_filter", NSMakeRect(30, 262, 206, 46), @[@"Master Table"]);
    MessageLayer(context, @"_ope_theme", NSMakeRect(249, 263, 198, 46), @[@"String Operators"]);
    MessageLayer(context, @"_ope_routine", NSMakeRect(467, 263, 184, 46), @[@"Commands by Themes"]);
    // Each list is one image on a light background: the lines' baselines are 18 points apart,
    // the first 18.5 points from the top, and each line's middle 184.5 points less its baseline
    // above the image's bottom.
    CGImageRef (^paint)(void (^)(CGContextRef)) = ^CGImageRef(void (^draw)(CGContextRef)) {
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        CGContextRef bitmap = CGBitmapContextCreate(NULL, 216, 180, 8, 0, rgb, kCGImageAlphaPremultipliedLast);
        CGContextSetRGBFillColor(bitmap, 0.92, 0.92, 0.92, 1); CGContextFillRect(bitmap, CGRectMake(0, 0, 216, 180));
        CGContextSetRGBFillColor(bitmap, 0.2, 0.2, 0.2, 1);
        draw(bitmap);
        CGImageRef image = CGBitmapContextCreateImage(bitmap);
        CGContextRelease(bitmap); CGColorSpaceRelease(rgb);
        return image;
    };
    // Fields, each after its type's icon, which is larger than a chevron.
    CALayer *fields = MessageLayer(context, @"lh_champ", NSMakeRect(15, 91, 216, 180), @[@"id", @"Customer"]);
    AXBDrawnTextRecordOriginsForTesting(fields, @[[NSValue valueWithPoint:NSMakePoint(23, 18.5)], [NSValue valueWithPoint:NSMakePoint(23, 36.5)]]);
    CGImageRef image = paint(^(CGContextRef c) { for (CGFloat middle : {166.0, 148.0}) CGContextFillRect(c, CGRectMake(5, middle - 7, 15, 14)); });
    fields.contents = (__bridge id)image; CGImageRelease(image);
    // An operator after its icon, :=, two dots and two bars as small as a chevron.
    CALayer *operators = MessageLayer(context, @"LH_Operateur", NSMakeRect(234, 91, 216, 180), @[@"Assignment"]);
    AXBDrawnTextRecordOriginsForTesting(operators, @[[NSValue valueWithPoint:NSMakePoint(22, 18.5)]]);
    image = paint(^(CGContextRef c) {
        for (CGFloat y : {163.0, 168.0}) { CGContextFillRect(c, CGRectMake(7, y, 2, 2)); CGContextFillRect(c, CGRectMake(11, y, 6, 2)); }
    });
    operators.contents = (__bridge id)image; CGImageRelease(image);
    // Themes of commands, each a chevron then an icon: Boolean expanded, its chevron pointing
    // down, with its command False below; Math collapsed, its chevron pointing right, and
    // selected: 4D fills its line with the accent color, inset from the list's edge.
    CALayer *commands = MessageLayer(context, @"LH_EnCm", NSMakeRect(445, 91, 216, 180), @[@"Boolean", @"False", @"Math"]);
    AXBDrawnTextRecordOriginsForTesting(commands, @[[NSValue valueWithPoint:NSMakePoint(39, 18.5)], [NSValue valueWithPoint:NSMakePoint(54, 36.5)], [NSValue valueWithPoint:NSMakePoint(39, 54.5)]]);
    image = paint(^(CGContextRef c) {
        // Down: its middle column lowest.
        for (int i = 0; i < 9; i++) CGContextFillRect(c, CGRectMake(9 + i, 168 - (4 - abs(i - 4)), 1, 1.5));
        CGContextSetRGBFillColor(c, 0.04, 0.52, 1, 1); CGContextFillRect(c, CGRectMake(3, 121, 210, 18));
        // Right: its middle row furthest right.
        CGContextSetRGBFillColor(c, 0.6, 0.6, 0.6, 1);
        for (int i = 0; i < 9; i++) CGContextFillRect(c, CGRectMake(11 + (4 - abs(i - 4)), 126 + i, 1.5, 1));
        CGContextSetRGBFillColor(c, 0.2, 0.2, 0.2, 1);
        for (CGFloat middle : {166.0, 130.0}) CGContextFillRect(c, CGRectMake(22, middle - 7, 14, 14));
    });
    commands.contents = (__bridge id)image; CGImageRelease(image);
    // Its scroll bar, with its thumb at the top.
    ScrollerLayer(commands, NSMakeRect(181, 5, 15, 170), 2, 119);
    MessageLayer(context, @"vFormula", NSMakeRect(10, 36, 654, 49), @[@"[Orders]Amount"]);
    for (NSString *name in @[@"bLoad", @"bSave", @"bCancel", @"bOK"])
        MessageLayer(context, name, NSMakeRect(15 + 100 * [@[@"bLoad", @"bSave", @"bCancel", @"bOK"] indexOfObject:name], 15, 90, 32), @[[@{@"bLoad": @"Load...", @"bSave": @"Save...", @"bCancel": @"Cancel", @"bOK": @"OK"} objectForKey:name]]);
    Check(AXBFormulaEditorRefreshWindow(window), "a window holding the formula editor's form is published");
    id tables = ProgressElement(form, @"axb/formula/fields/show"), customer = ProgressElement(form, @"axb/formula/fields/item/Customer");
    Check([[tables accessibilityRole] isEqual:NSAccessibilityPopUpButtonRole] && [[tables accessibilityLabel] isEqual:@"Tables"] && [[tables accessibilityValue] isEqual:@"Master Table"] &&
          [[ProgressElement(form, @"axb/formula/commands/show") accessibilityLabel] isEqual:@"Order of commands"], "each list's menu is a pop-up button, labelled by what it chooses");
    Check([[customer accessibilityRole] isEqual:NSAccessibilityButtonRole] && [[customer accessibilityLabel] isEqual:@"Customer"] &&
          [[ProgressElement(form, @"axb/formula/operators/item/Assignment") accessibilityRole] isEqual:NSAccessibilityButtonRole],
          "fields after their type icons, and operators after theirs, such as :=, are buttons");
    id fieldList = ProgressElement(form, @"axb/formula/fields/list"), commandList = ProgressElement(form, @"axb/formula/commands/list");
    Check([[fieldList accessibilityRole] isEqual:NSAccessibilityListRole] && [[fieldList accessibilityLabel] isEqual:@"Fields"] &&
          [[[fieldList accessibilityChildren] valueForKey:@"accessibilityIdentifier"] isEqual:@[@"axb/formula/fields/item/id", @"axb/formula/fields/item/Customer"]] &&
          [customer accessibilityParent] == fieldList && ![ProgressChildren(form) containsObject:customer], "each list holds its lines, so they read one list at a time");
    id boolean = ProgressElement(form, @"axb/formula/commands/group/Boolean"), math = ProgressElement(form, @"axb/formula/commands/group/Math");
    Check([[boolean accessibilityRole] isEqual:NSAccessibilityDisclosureTriangleRole] && [[boolean accessibilityValue] isEqual:@YES] && [[math accessibilityValue] isEqual:@NO] &&
          [[ProgressElement(form, @"axb/formula/commands/item/False") accessibilityRole] isEqual:NSAccessibilityButtonRole],
          "a theme is a disclosure triangle, expanded where its chevron points down, and its command a button");
    NSArray *keys = [ProgressChildren(form) valueForKey:@"accessibilityIdentifier"], *themes = [[commandList accessibilityChildren] valueForKey:@"accessibilityIdentifier"];
    Check([themes isEqual:@[@"axb/formula/commands/group/Boolean", @"axb/formula/commands/item/False", @"axb/formula/commands/group/Math"]] &&
          [keys indexOfObject:@"axb/formula/formula"] > [keys indexOfObject:@"axb/formula/commands/list"] && [keys.lastObject isEqual:@"axb/formula/bOK"],
          "the lists read in order, each after its menu, then the formula, then the buttons");
    // The page actions are named the way AppKit's scroll areas name theirs, with the older interface.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Check([[commandList accessibilityActionNames] isEqual:@[@"AXScrollDownByPage", @"AXScrollUpByPage"]] &&
          [[[commandList accessibilityCustomActions] valueForKey:@"name"] isEqual:@[@"Scroll down"]] && [[[customer accessibilityCustomActions] valueForKey:@"name"] isEqual:@[]] &&
          [[[boolean accessibilityCustomActions] valueForKey:@"name"] isEqual:@[@"Scroll down"]],
          "a list whose scroll bar shows more lines below offers to scroll down, on itself and its lines; one without more lines offers nothing");
    [commandList accessibilityPerformAction:@"AXScrollDownByPage"];
#pragma clang diagnostic pop
    for (int i = 0; i < 30 && !form.scrolls.count; i++) Pump();
    NSEvent *wheel = form.scrolls.firstObject;
    NSPoint over = [form convertPoint:wheel.locationInWindow fromView:nil];
    Check(wheel.type == NSEventTypeScrollWheel && wheel.hasPreciseScrollingDeltas && fabs(wheel.scrollingDeltaY + 36) < 0.5 && NSPointInRect(over, NSMakeRect(445, 91, 216, 180)),
          "scrolling down a page is a wheel event over the list, a page of its whole lines but one");
    id field = ProgressElement(form, @"axb/formula/formula");
    NSRect box = [field accessibilityFrame], layer = [window convertRectToScreen:[form convertRect:NSMakeRect(10, 36, 654, 49) toView:nil]];
    Check([[field accessibilityRole] isEqual:NSAccessibilityTextFieldRole] && [[field accessibilityLabel] isEqual:@"Formula"] && [[field accessibilityValue] isEqual:@"[Orders]Amount"] &&
          [field isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)], "the formula is an editable text field holding its text");
    Check(fabs(NSMinX(box) - NSMinX(layer) - 8) < 0.5 && fabs(NSMaxX(layer) - NSMaxX(box) - 22) < 0.5 && fabs(NSMinY(box) - NSMinY(layer) - 21) < 0.5 && fabs(NSHeight(box) - 21) < 0.5,
          "the formula covers its box within its layer's margins");
    Check([[ProgressElement(form, @"axb/formula/bOK") accessibilityLabel] isEqual:@"OK"] && [[ProgressElement(form, @"axb/formula/help") accessibilityValue] hasPrefix:@"Choose below"],
          "the buttons by their titles, and the help line as text");
    Check([customer accessibilityPerformPress], "pressing a field is accepted");
    NSEvent *first = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSEvent *second = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    Check(first.clickCount == 1 && second.clickCount == 2, "the press is a double click on the field, which inserts it");
    Check([math accessibilityPerformPress], "pressing a theme is accepted");
    NSEvent *click = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSEvent *extra = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:0.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSPoint at = [form convertPoint:click.locationInWindow fromView:nil];
    Check(click.clickCount == 1 && !extra && fabs(at.x - (445 + 13)) < 1 && fabs(at.y - (91 + 180 - 54.5 - 4.5 + 9)) < 1.5, "the press is one click on its chevron, which toggles it");
    [commands removeFromSuperlayer];
    Check(!AXBFormulaEditorRefreshWindow(window) && ProgressChildren(form).count == 0, "a window without the commands is left untouched");
    [window close]; Pump();
}
static void GenericIntegratedFormTest(void) {
    // A form with the bridge's area is left to its area, even while 4D draws its objects before
    // the area's view exists, so the window is not published twice over.
    NSDictionary *buttons = @{@"btnOne": @{@"type": @"button", @"text": @"One", @"width": @90, @"height": @24},
                              @"btnTwo": @{@"type": @"button", @"text": @"Two", @"width": @90, @"height": @24},
                              @"btnThree": @{@"type": @"button", @"text": @"Three", @"width": @90, @"height": @24}};
    NSMutableDictionary *integrated = [buttons mutableCopy];
    integrated[@"AXBArea"] = @{@"type": @"plugin", @"pluginAreaKind": @"%AXB Area", @"width": @10, @"height": @10};
    for (NSDictionary *objects in @[buttons, integrated]) {
        AXBGenericFormsEnableForTesting(@{@"Plain": @{@"pages": @[[NSNull null], @{@"objects": objects}]}});
        NSWindow *window = Window(@"AXB integrated form");
        [window makeKeyAndOrderFront:nil]; Pump();
        NSView *form = [[NSView alloc] initWithFrame:window.contentView.bounds];
        form.wantsLayer = YES;
        [window.contentView addSubview:form];
        CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
        [form.layer addSublayer:context];
        MessageLayer(context, @"btnOne", NSMakeRect(15, 20, 100, 34), @[@"One"]);
        MessageLayer(context, @"btnTwo", NSMakeRect(115, 20, 100, 34), @[@"Two"]);
        MessageLayer(context, @"btnThree", NSMakeRect(215, 20, 100, 34), @[@"Three"]);
        BOOL published = AXBGenericFormsRefreshWindow(window);
        if (objects == buttons) Check(published && ProgressChildren(form).count == 3, "a form's three buttons are published without the bridge's area");
        else Check(!published && ProgressChildren(form).count == 0, "the same form holding the bridge's area is left to its area, before the area's view exists");
        [window close]; Pump();
    }
}
static void ComponentArchiveTest(void) {
    // A component's forms are read from its archive, deflated or stored; other entries are not forms.
    NSString *path = NSProcessInfo.processInfo.environment[@"AXB_TEST_COMPONENT_ARCHIVE"];
    if (!path) return;
    NSDictionary *forms = AXBGenericFormsArchivedFormsForTesting(path);
    Check([[forms.allKeys sortedArrayUsingSelector:@selector(compare:)] isEqual:(@[@"Picker", @"Plain"])] &&
          [forms[@"Picker"][@"go"][@"text"] isEqual:@"Go"] && [forms[@"Plain"][@"note"][@"type"] isEqual:@"text"],
          "a component archive's form definitions are read, deflated or stored, and nothing else");
}
// 4D's form view as the window's text-input client: its selection's first rectangle is where
// its keyboard focus is.
@interface AXBTestTextClient : NSView <NSTextInputClient>
@property(nonatomic) NSRect caret;
@end
@implementation AXBTestTextClient
- (BOOL)acceptsFirstResponder { return YES; }
- (void)insertText:(id)string replacementRange:(NSRange)range { (void)string; (void)range; }
- (void)doCommandBySelector:(SEL)selector { (void)selector; }
- (void)setMarkedText:(id)string selectedRange:(NSRange)selected replacementRange:(NSRange)range { (void)string; (void)selected; (void)range; }
- (void)unmarkText {}
- (NSRange)selectedRange { return NSMakeRange(0, 0); }
- (NSRange)markedRange { return NSMakeRange(NSNotFound, 0); }
- (BOOL)hasMarkedText { return NO; }
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual { (void)range; (void)actual; return nil; }
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText { return @[]; }
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual { (void)range; (void)actual; return self.caret; }
- (NSUInteger)characterIndexForPoint:(NSPoint)point { (void)point; return 0; }
@end

// 4D's form view keeps its form record, whose focus handle leads to the focused object's name.
struct AXBTestName { char reserved[0x10]; const unichar *characters; int32_t length; };
struct AXBTestObject { char reserved[0x28]; struct AXBTestName *name; };
struct AXBTestRecord { char reserved[0x260]; struct AXBTestObject **focus; };
@interface XMacNSView_saisierec : NSView
@property(nonatomic) struct AXBTestRecord *record;
@end
@implementation XMacNSView_saisierec
- (NSInteger)tag { return '4DVW'; }
- (void *)z { return self.record; }
@end

static void GenericFormsTest(void) {
    // An application form with no bridge session, described by its definition and drawn layers.
    NSDictionary *definition = @{@"pages": @[[NSNull null], @{@"objects": @{
        @"labelName": @{@"type": @"text", @"text": @"Name:", @"width": @60, @"height": @17},
        @"inputName": @{@"type": @"input", @"placeholder": @"Full name", @"width": @200, @"height": @18},
        @"checkActive": @{@"type": @"checkbox", @"text": @"Active", @"style": @"custom", @"width": @120, @"height": @20},
        @"btnHelp": @{@"type": @"button", @"tooltip": @"Help", @"width": @24, @"height": @24},
        @"Button1": @{@"type": @"button", @"width": @24, @"height": @24},
        @"pbNextPage": @{@"type": @"pictureButton", @"picture": @"/RESOURCES/Buttons/Next.png", @"width": @24, @"height": @24},
        @"btnEscape": @{@"type": @"button", @"display": @NO, @"width": @10, @"height": @10},
        @"btnSave": @{@"type": @"button", @"text": @"Save", @"width": @90, @"height": @24},
        @"line": @{@"type": @"line"},
        @"tabPages": @{@"type": @"tab", @"width": @200, @"height": @24},
        @"listOrders": @{@"type": @"listbox", @"width": @262, @"height": @96, @"columns": @[@{@"header": @{@"text": @"Customer"}, @"width": @160},
                                                                                         @{@"header": @{@"text": @"Amount"}, @"width": @80}]}}}]};
    NSMutableDictionary *withSubform = [definition mutableCopy];
    NSMutableDictionary *objects = [definition[@"pages"][1][@"objects"] mutableCopy];
    objects[@"search"] = @{@"type": @"subform", @"detailForm": @"SearchBox", @"width": @110, @"height": @26};
    withSubform[@"pages"] = @[[NSNull null], @{@"objects": objects}];
    AXBGenericFormsEnableForTesting(@{@"Customer": withSubform, @"Other": @{@"pages": @[@{@"objects": @{@"btnSave": @{@"type": @"button"}}}]},
                                      @"SearchBox": @{@"pages": @[[NSNull null], @{@"objects": @{@"btnGo": @{@"type": @"button", @"text": @"Go", @"width": @36, @"height": @24}}}]}});
    NSWindow *window = Window(@"AXB generic form");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSView *form = [[NSView alloc] initWithFrame:window.contentView.bounds];
    form.wantsLayer = YES;
    [window.contentView addSubview:form];
    CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = form.layer.bounds;
    [form.layer addSublayer:context];
    CGFloat top = NSHeight(form.bounds);
    // Layers as 4D draws them: an input's margin is 10 points leading and top, 23 trailing and bottom.
    MessageLayer(context, @"labelName", NSMakeRect(20, top - 50 - 17, 60, 17), @[@"Name:"]);
    CALayer *input = MessageLayer(context, @"inputName", NSMakeRect(80, top - 48 - 18 - 23, 233, 51), @[@"Ada"]);
    MessageLayer(context, @"checkActive", NSMakeRect(17, top - 112 - 22, 125, 24), @[@"Active"]);
    MessageLayer(context, @"btnSave", NSMakeRect(15, top - 150 - 29, 100, 34), @[@"Save"]);
    MessageLayer(context, @"btnHelp", NSMakeRect(115, top - 150 - 29, 34, 34), nil);
    MessageLayer(context, @"Button1", NSMakeRect(145, top - 150 - 29, 34, 34), nil);
    MessageLayer(context, @"pbNextPage", NSMakeRect(175, top - 150 - 29, 34, 34), nil);
    MessageLayer(context, @"btnEscape", NSMakeRect(205, top - 150 - 29, 20, 20), nil);
    MessageLayer(context, @"line", NSMakeRect(0, 10, 400, 1), nil);
    Check(AXBGenericFormsRefreshWindow(window), "a window whose objects match one form of the project is published");
    NSArray *keys = [ProgressChildren(form) valueForKey:@"accessibilityIdentifier"];
    Check([keys isEqual:(@[@"axb/form/labelName", @"axb/form/inputName", @"axb/form/checkActive", @"axb/form/btnSave", @"axb/form/btnHelp", @"axb/form/pbNextPage"])],
          "its labelled objects are published in reading order; decorations, an invisible button and one with 4D's default name are not");
    Check([[ProgressElement(form, @"axb/form/pbNextPage") accessibilityLabel] isEqual:@"Next Page"], "a picture button without a title or help tip is named by its object name");
    id field = ProgressElement(form, @"axb/form/inputName");
    Check([[field accessibilityRole] isEqual:NSAccessibilityTextFieldRole] && [[field accessibilityLabel] isEqual:@"Name"] &&
          [[field accessibilityValue] isEqual:@"Ada"] && [field isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)],
          "an input is an editable text field labelled by its caption");
    NSRect frame = [field accessibilityFrame];
    NSRect expected = [window convertRectToScreen:[form convertRect:NSMakeRect(90, top - 48 - 18, 200, 18) toView:nil]];
    Check(fabs(NSMinX(frame) - NSMinX(expected)) < 0.5 && fabs(NSMinY(frame) - NSMinY(expected)) < 0.5 && fabs(NSWidth(frame) - 200) < 0.5,
          "its frame is the object's own, within the layer's uneven margin");
    id active = ProgressElement(form, @"axb/form/checkActive");
    Check([[active accessibilityRole] isEqual:NSAccessibilityCheckBoxRole] && [active accessibilityValue] == nil,
          "a checkbox whose state is drawn in a custom style reports no value");
    Check([[ProgressElement(form, @"axb/form/btnHelp") accessibilityLabel] isEqual:@"Help"], "an untitled button is labelled by its help tip");
    // A label the definition stores on an object ("axb") names it before its title, help tip,
    // caption or object name, and publishes an object 4D's default name would leave unnamed.
    NSMutableDictionary *labelled = [objects mutableCopy];
    labelled[@"Button1"] = @{@"type": @"button", @"width": @24, @"height": @24, @"axb": @{@"label": @"Refresh orders"}};
    labelled[@"inputName"] = @{@"type": @"input", @"placeholder": @"Full name", @"width": @200, @"height": @18, @"axb": @{@"label": @"Customer name"}};
    labelled[@"btnSave"] = @{@"type": @"button", @"text": @"Save", @"width": @90, @"height": @24, @"axb": @{@"label": @"Save customer"}};
    labelled[@"checkActive"] = @{@"type": @"checkbox", @"text": @"Active", @"style": @"custom", @"width": @120, @"height": @20, @"axb": @{@"label": @"Active customer", @"protected": @YES}};
    NSDictionary *others = @{@"Other": @{@"pages": @[@{@"objects": @{@"btnSave": @{@"type": @"button"}}}]},
                             @"SearchBox": @{@"pages": @[[NSNull null], @{@"objects": @{@"btnGo": @{@"type": @"button", @"text": @"Go", @"width": @36, @"height": @24}}}]}};
    NSMutableDictionary *definitions = [others mutableCopy];
    definitions[@"Customer"] = @{@"pages": @[[NSNull null], @{@"objects": labelled}]};
    AXBGenericFormsEnableForTesting(definitions);
    AXBGenericFormsRefreshWindow(window);
    Check([[ProgressElement(form, @"axb/form/Button1") accessibilityLabel] isEqual:@"Refresh orders"] &&
          [[ProgressElement(form, @"axb/form/inputName") accessibilityLabel] isEqual:@"Customer name"] &&
          [[ProgressElement(form, @"axb/form/btnSave") accessibilityLabel] isEqual:@"Save customer"] &&
          [[ProgressElement(form, @"axb/form/checkActive") accessibilityLabel] isEqual:@"Active customer"],
          "a label stored on the object in its definition names it before anything drawn or inferred");
    definitions[@"Customer"] = withSubform;
    AXBGenericFormsEnableForTesting(definitions);
    AXBGenericFormsRefreshWindow(window);
    Check([[ProgressElement(form, @"axb/form/inputName") accessibilityLabel] isEqual:@"Name"] && ProgressElement(form, @"axb/form/Button1") == nil,
          "without a stored label, the drawn and inferred names return");
    // A page subform: its own form's objects take its place, under its name.
    CALayer *subform = MessageLayer(context, @"search", NSMakeRect(300, top - 12 - 26, 110, 26), nil);
    CALayer *inner = [CALayer layer]; inner.name = @"formContext"; inner.frame = subform.bounds;
    [subform addSublayer:inner];
    MessageLayer(inner, @"btnGo", NSMakeRect(69, -5, 46, 34), @[@"Go"]);
    AXBGenericFormsRefreshWindow(window);
    id go = ProgressElement(form, @"axb/form/search/btnGo");
    Check([[go accessibilityRole] isEqual:NSAccessibilityButtonRole] && [[go accessibilityLabel] isEqual:@"Go"] &&
          [[ProgressChildren(form) valueForKey:@"accessibilityIdentifier"] indexOfObject:@"axb/form/search/btnGo"] == 0,
          "a page subform's own objects are published in its place, under its name");
    [subform removeFromSuperlayer];
    // A list box: its cells drawn in one layer, rebuilt into rows by baseline and columns by span.
    CALayer *list = MessageLayer(context, @"listOrders", NSMakeRect(250, top - 40 - 96 - 10, 282, 116), @[@"Ada", @"10", @"Grace", @"20"]);
    AXBDrawnTextRecordOriginsForTesting(list, @[[NSValue valueWithPoint:NSMakePoint(13, 42)], [NSValue valueWithPoint:NSMakePoint(173, 42)],
        [NSValue valueWithPoint:NSMakePoint(13, 62)], [NSValue valueWithPoint:NSMakePoint(173, 62)]]);
    AXBGenericFormsRefreshWindow(window);
    id table = ProgressElement(form, @"axb/form/listOrders");
    NSArray *rows = [table accessibilityRows];
    NSMutableArray *cells = [NSMutableArray new];
    for (id row in rows) [cells addObject:[[row accessibilityChildren] valueForKey:@"accessibilityValue"]];
    Check([[table accessibilityRole] isEqual:NSAccessibilityTableRole] && [[[table accessibilityColumnHeaderUIElements] valueForKey:@"accessibilityValue"] isEqual:(@[@"Customer", @"Amount"])] &&
          [cells isEqual:(@[@[@"Ada", @"10"], @[@"Grace", @"20"]])], "a list box is a table of its visible rows, with each text in its column and the column titles");
    Check([[table accessibilityLabel] isEqual:@"Orders"], "a list box without a caption is named by the words of its object name");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Check([[table accessibilityActionNames] isEqual:@[]] && [[table accessibilityCustomActions] count] == 0, "a list box without a scroll bar offers no scrolling");
    // Longer than its box: its scroll bar's thumb is at the top, beside its rows.
    ScrollerLayer(list, NSMakeRect(262, 26, 15, 64), 2, 30);
    Check([[table accessibilityActionNames] isEqual:(@[@"AXScrollDownByPage", @"AXScrollUpByPage"])] &&
          [[[table accessibilityCustomActions] valueForKey:@"name"] isEqual:@[@"Scroll down"]] &&
          [[[(NSAccessibilityElement *)[[table accessibilityRows] firstObject] accessibilityCustomActions] valueForKey:@"name"] isEqual:@[@"Scroll down"]] &&
          [[[(NSAccessibilityElement *)[[(NSAccessibilityElement *)[[table accessibilityRows] firstObject] accessibilityChildren] firstObject] accessibilityCustomActions]
             valueForKey:@"name"] isEqual:@[@"Scroll down"]],
          "a list box whose scroll bar shows more rows below offers to scroll a page down, on itself, its rows and its cells");
#pragma clang diagnostic pop
    [Child(list, @"vertical_scrollbar") removeFromSuperlayer];
    NSDictionary *names = @{@"listboxShippingRegions": @"Shipping Regions", @"lb_open_sessions": @"Open sessions", @"TargetLB": @"Target",
                            @"lbReturnsInfo": @"Returns Info", @"stockItems": @"Stock Items", @"List Box1": [NSNull null], @"lbx2": [NSNull null], @"Bulb": @"Bulb"};
    BOOL named = YES;
    for (NSString *name in names) named &= [names[name] isEqual:NSNull.null] ? AXBGenericFormsObjectNameForTesting(name, NO) == nil : [AXBGenericFormsObjectNameForTesting(name, NO) isEqual:names[name]];
    Check(named, "a list prefix or suffix is not part of the name, and 4D's default names name nothing");
    NSDictionary *buttons = @{@"AddSessionBtn": @"Add Session", @"btn_Halt": @"Halt", @"pbNextPageBtn": @"Next Page", @"bCogButton": @"Cog", @"PDFBtn": @"PDF",
                              @"hbClose": @"Close", @"btn_CopyReport1_ToClipboard": @"Copy Report 1 To Clipboard", @"Button": [NSNull null], @"Button1": [NSNull null],
                              @"Picture Button": [NSNull null], @"InvisibleButton": [NSNull null], @"btnOK": [NSNull null]};
    for (NSString *name in buttons) named &= [buttons[name] isEqual:NSNull.null] ? AXBGenericFormsObjectNameForTesting(name, YES) == nil : [AXBGenericFormsObjectNameForTesting(name, YES) isEqual:buttons[name]];
    Check(named && [AXBGenericFormsPictureNameForTesting(@"/RESOURCES/Images/library/Cog_Icon.png") isEqual:@"Cog"] &&
          [AXBGenericFormsPictureNameForTesting(@"path:/RESOURCES/Buttons/PlusBtn@2x.png") isEqual:@"Plus"] && AXBGenericFormsPictureNameForTesting(@"/RESOURCES/b.png") == nil,
          "a button prefix or suffix is not part of a button's name, and its picture file names it last");
    id grace = rows[1];
    NSRect second = [grace accessibilityFrame], firstRow = [rows[0] accessibilityFrame];
    Check(fabs(NSHeight(second) - 20) < 0.5 && fabs(NSMinY(firstRow) - NSMaxY(second)) < 0.5 && [[[grace accessibilityChildren][0] accessibilityChildren].firstObject accessibilityValue],
          "each row covers its own line, and each cell holds its text");
    [table setAccessibilitySelectedRows:@[grace]];
    NSEvent *click = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    NSPoint center = [window convertPointFromScreen:NSMakePoint(NSMidX(second), NSMidY(second))];
    Check(click && fabs(click.locationInWindow.y - center.y) < 2, "selecting a row is an ordinary click on it");
    [table setAccessibilitySelectedRows:@[grace]];
    Check([NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:0.8] inMode:NSDefaultRunLoopMode dequeue:YES] == nil,
          "asking again for the row just asked for does not click it again");
    // Titles 4D draws with HIToolbox name the columns, even ones the application renamed; other
    // readers of the layer's text do not see them.
    AXBDrawnTextRecordForTesting(list, @[@"Client", @"Total", @"Ada", @"10"]);
    AXBDrawnTextRecordOriginsForTesting(list, @[[NSValue valueWithPoint:NSMakePoint(13, 21)], [NSValue valueWithPoint:NSMakePoint(173, 21)],
        [NSValue valueWithPoint:NSMakePoint(13, 42)], [NSValue valueWithPoint:NSMakePoint(173, 42)]]);
    AXBDrawnTextRecordThemedForTesting(list, [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 2)]);
    AXBGenericFormsRefreshWindow(window);
    table = ProgressElement(form, @"axb/form/listOrders");
    cells = [NSMutableArray new];
    for (id row in [table accessibilityRows]) [cells addObject:[[row accessibilityChildren] valueForKey:@"accessibilityValue"]];
    Check([[[table accessibilityColumnHeaderUIElements] valueForKey:@"accessibilityValue"] isEqual:(@[@"Client", @"Total"])] && [cells isEqual:(@[@[@"Ada", @"10"]])] &&
          [AXBDrawnTextForLayer(list) isEqual:(@[@"Ada", @"10"])] && [AXBDrawnTextWithThemedForLayer(list) count] == 4 && [AXBDrawnTextOriginsForLayer(list) count] == 2,
          "column titles drawn by HIToolbox name the columns; only callers asking for themed text see them");
    // Two titles side by side in what looked like one column: its separator was not found.
    AXBDrawnTextRecordForTesting(list, @[@"Client", @"Since", @"Total", @"Ada", @"2019", @"10"]);
    AXBDrawnTextRecordOriginsForTesting(list, @[[NSValue valueWithPoint:NSMakePoint(13, 21)], [NSValue valueWithPoint:NSMakePoint(90, 21)],
        [NSValue valueWithPoint:NSMakePoint(173, 21)], [NSValue valueWithPoint:NSMakePoint(13, 42)], [NSValue valueWithPoint:NSMakePoint(92, 42)],
        [NSValue valueWithPoint:NSMakePoint(173, 42)]]);
    AXBDrawnTextRecordThemedForTesting(list, [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 3)]);
    AXBGenericFormsRefreshWindow(window);
    table = ProgressElement(form, @"axb/form/listOrders");
    cells = [NSMutableArray new];
    for (id row in [table accessibilityRows]) [cells addObject:[[row accessibilityChildren] valueForKey:@"accessibilityValue"]];
    Check([[[table accessibilityColumnHeaderUIElements] valueForKey:@"accessibilityValue"] isEqual:(@[@"Client", @"Since", @"Total"])] &&
          [cells isEqual:(@[@[@"Ada", @"2019", @"10"]])], "two titles drawn side by side in one column are two columns");
    AXBDrawnTextRecordThemedForTesting(list, nil);
    [list removeFromSuperlayer];
    // A tab control: HIToolbox draws each label in its segment's box, and the chosen segment lighter.
    CALayer *tabs = MessageLayer(context, @"tabPages", NSMakeRect(190, 60, 200, 24), @[@"Details", @"Notes"]);
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef paint = CGBitmapContextCreate(NULL, 200, 24, 8, 0, gray, kCGImageAlphaNone);
    CGContextSetGrayFillColor(paint, 0.86, 1); CGContextFillRect(paint, CGRectMake(0, 0, 200, 24));
    CGContextSetGrayFillColor(paint, 1, 1); CGContextFillRect(paint, CGRectMake(0, 0, 100, 24));
    CGImageRef track = CGBitmapContextCreateImage(paint);
    tabs.contents = (__bridge id)track;
    CGImageRelease(track); CGContextRelease(paint); CGColorSpaceRelease(gray);
    AXBDrawnTextRecordForTesting(tabs, @[@"Details", @"Notes"]);
    AXBDrawnTextRecordOriginsForTesting(tabs, @[[NSValue valueWithPoint:NSMakePoint(0, 12)], [NSValue valueWithPoint:NSMakePoint(100, 12)]]);
    AXBDrawnTextRecordThemedBoxesForTesting(tabs, @{@0: [NSValue valueWithRect:NSMakeRect(0, 0, 100, 24)], @1: [NSValue valueWithRect:NSMakeRect(100, 0, 100, 24)]});
    AXBGenericFormsRefreshWindow(window);
    id details = ProgressElement(form, @"axb/form/tabPages/Details"), notes = ProgressElement(form, @"axb/form/tabPages/Notes");
    NSRect notesFrame = [notes accessibilityFrame];
    NSRect segment = [window convertRectToScreen:[form convertRect:NSMakeRect(290, 60, 100, 24) toView:nil]];
    Check([[details accessibilityRole] isEqual:NSAccessibilityRadioButtonRole] && [[details accessibilityLabel] isEqual:@"Details"] &&
          [[details accessibilityValue] isEqual:@1] && [[notes accessibilityValue] isEqual:@0] && NSEqualRects(NSIntegralRect(notesFrame), NSIntegralRect(segment)),
          "a tab control's tabs are radio buttons named by their drawn labels, each its segment, the lighter one chosen");
    [notes accessibilityPerformPress];
    click = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.5] inMode:NSDefaultRunLoopMode dequeue:YES];
    [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:[NSDate dateWithTimeIntervalSinceNow:1] inMode:NSDefaultRunLoopMode dequeue:YES];
    center = [window convertPointFromScreen:NSMakePoint(NSMidX(segment), NSMidY(segment))];
    Check(click && fabs(click.locationInWindow.x - center.x) < 2 && fabs(click.locationInWindow.y - center.y) < 2, "pressing a tab is an ordinary click on its segment");
    [tabs removeFromSuperlayer];
    AXBDrawnTextRecordForTesting(input, @[@"Ada Lovelace"]);
    AXBGenericFormsRefreshWindow(window);
    Check(ProgressElement(form, @"axb/form/inputName") == field && [[field accessibilityValue] isEqual:@"Ada Lovelace"], "a redrawn value updates the same element");
    // 4D draws its keyboard focus ring, translucent in the accent color, in the field's margin.
    NSColor *accent = [NSColor.controlAccentColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    // A list box whose form hides its focus ring: 4D's text-input client places its focus at the
    // list box's top left corner.
    CALayer *focusList = MessageLayer(context, @"listOrders", NSMakeRect(110, 20, 272, 106), @[]);
    AXBTestTextClient *client = [[AXBTestTextClient alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
    [form addSubview:client];
    [window makeFirstResponder:client];
    AXBGenericFormsRefreshWindow(window);
    id listElement = ProgressElement(form, @"axb/form/listOrders");
    NSRect listFrame = [listElement accessibilityFrame];
    client.caret = NSMakeRect(NSMinX(listFrame), NSMaxY(listFrame), 1, 0);
    NSApp.accessibilityApplicationFocusedUIElement = nil;
    AXBGenericFormsRefreshWindow(window);
    Check(listElement && NSApp.accessibilityApplicationFocusedUIElement == listElement, "the object at 4D's text-input focus becomes the focused element, without a ring");
    NSRect formFrame = [window convertRectToScreen:[form convertRect:form.bounds toView:nil]];
    client.caret = NSMakeRect(NSMinX(formFrame), NSMaxY(formFrame), 1, 0);
    AXBGenericFormsRefreshWindow(window);
    Check(NSApp.accessibilityApplicationFocusedUIElement == listElement, "focus at the form's own corner, on a control without a caret, changes nothing");
    // A button has neither a ring nor a caret; 4D's form record names it.
    XMacNSView_saisierec *saisie = [[XMacNSView_saisierec alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
    [window.contentView addSubview:saisie];
    static const unichar save[] = {'b', 't', 'n', 'S', 'a', 'v', 'e'}, ghost[] = {'b', 't', 'n', 'G', 'h', 'o', 's', 't'};
    struct AXBTestName name = {{0}, save, 7};
    struct AXBTestObject object = {{0}, &name};
    struct AXBTestObject *handle = &object;
    struct AXBTestRecord record = {{0}, &handle};
    saisie.record = &record;
    AXBGenericFormsRefreshWindow(window);
    id saveElement = ProgressElement(form, @"axb/form/btnSave");
    Check(saveElement && NSApp.accessibilityApplicationFocusedUIElement == saveElement, "the object 4D's form record names as focused becomes the focused element");
    name = (struct AXBTestName){{0}, ghost, 8};
    client.caret = NSMakeRect(NSMinX(listFrame), NSMaxY(listFrame), 1, 0);
    AXBGenericFormsRefreshWindow(window);
    Check(NSApp.accessibilityApplicationFocusedUIElement == listElement, "a name that is none of the window's objects is not used, and the caret decides");
    record.focus = NULL;
    client.caret = NSMakeRect(NSMinX(formFrame), NSMaxY(formFrame), 1, 0);
    name = (struct AXBTestName){{0}, save, 7};
    AXBGenericFormsRefreshWindow(window);
    Check(NSApp.accessibilityApplicationFocusedUIElement == listElement, "a record without a focused object changes nothing");
    [saisie removeFromSuperview];
    [window makeFirstResponder:nil];
    [client removeFromSuperview];
    [focusList removeFromSuperlayer];
    AXBGenericFormsRefreshWindow(window);
    if (accent.saturationComponent >= 0.3) {
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        CGContextRef paint = CGBitmapContextCreate(NULL, 233, 51, 8, 0, rgb, kCGImageAlphaPremultipliedLast);
        CGContextSetRGBFillColor(paint, accent.redComponent, accent.greenComponent, accent.blueComponent, 0.5);
        CGContextFillRect(paint, CGRectMake(6, 51 - 10, 208, 4)); // just above the field, from the image's bottom
        CGImageRef ring = CGBitmapContextCreateImage(paint);
        input.contents = (__bridge id)ring;
        CGImageRelease(ring); CGContextRelease(paint); CGColorSpaceRelease(rgb);
        AXBDrawnTextRecordForTesting(input, @[@"Ada Lovelace"]);
        NSApp.accessibilityApplicationFocusedUIElement = nil;
        AXBGenericFormsRefreshWindow(window);
        Check(NSApp.accessibilityApplicationFocusedUIElement == field && [field isAccessibilityFocused],
              "the field 4D draws with its focus ring becomes the application's focused element");
        input.contents = nil;
        AXBGenericFormsRefreshWindow(window);
        Check(NSApp.accessibilityApplicationFocusedUIElement == field, "a redraw without the ring leaves the focused element until another object gains it");
    }
    // A form with a bridge session is the bridge's.
    NSView *bridge = [[AXBWindowView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)];
    [window.contentView addSubview:bridge];
    Check(!AXBGenericFormsRefreshWindow(window) && ProgressChildren(form).count == 0, "a window with a bridge session is left to it");
    [bridge removeFromSuperview];
    Check(AXBGenericFormsRefreshWindow(window), "the form is published again once the session has gone");
    for (CALayer *layer in [context.sublayers copy]) if (![layer.name isEqual:@"btnSave"]) [layer removeFromSuperlayer];
    Check(!AXBGenericFormsRefreshWindow(window) && ProgressChildren(form).count == 0, "too few objects to identify a form leave the window untouched");
    [window close]; Pump();
}
static AXBWindowView *BridgeView(NSWindow *window) {
    NSMutableArray<NSView *> *pending = [NSMutableArray arrayWithObject:window.contentView];
    while (pending.count) {
        NSView *view = pending.lastObject; [pending removeLastObject];
        if ([view isKindOfClass:AXBWindowView.class]) return (AXBWindowView *)view;
        [pending addObjectsFromArray:view.subviews];
    }
    return nil;
}
static NSSet<NSString *> *ExposedIDs(NSWindow *window) {
    NSMutableSet *ids = [NSMutableSet new];
    for (AXBNode *node in BridgeView(window).nodes) if (node.isAccessibilityElement) [ids addObject:node.data[@"id"]];
    return ids;
}
static void ParkedControlsTest(void) {
    // 4D forms park shortcut-only buttons, their legends and state fields beyond a fixed window.
    NSWindow *window = Window(@"AXB parked controls");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9032);
    NSDictionary *(^node)(NSString *, NSString *, NSArray *, BOOL) = ^NSDictionary *(NSString *identifier, NSString *role, NSArray *frame, BOOL focused) {
        // Automatically discovered controls are revealable; that does not make a parked control reachable.
        return @{@"id": identifier, @"role": role, @"label": identifier, @"value": @"", @"editable": @([role isEqual:@"textfield"]),
                 @"focusable": @([role isEqual:@"textfield"]), @"focused": @(focused), @"enabled": @YES, @"visible": @YES, @"revealable": @YES, @"frame": frame};
    };
    NSMutableArray *nodes = [@[node(@"inside", @"button", @[@20, @20, @100, @24], NO), node(@"edge", @"button", @[@390, @20, @30, @20], NO),
        node(@"parked", @"button", @[@600, @20, @22, @11], NO), node(@"legend", @"text", @[@630, @20, @150, @11], NO),
        node(@"below", @"textfield", @[@20, @400, @150, @17], NO), node(@"search", @"textfield", @[@600, @60, @2, @12], YES)] mutableCopy];
    // A subform row that scrolled below the window has a longer navigation path and stays readable.
    NSMutableDictionary *row = [node(@"row", @"textfield", @[@20, @420, @150, @17], NO) mutableCopy];
    row[@"navigation"] = @[@100, @20, @320, @0];
    [nodes addObject:row];
    NSSet *all = [NSSet setWithArray:@[@"inside", @"edge", @"parked", @"legend", @"below", @"search", @"row"]];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Customers", @"enabled": @YES, @"nodes": nodes} mutableCopy];
    Check([Exchange(window, 9032, 1, session, snapshot)[@"ok"] boolValue], "parked-control snapshot accepted"); Pump();
    Check([ExposedIDs(window) isEqual:all], "without the application option every visible control stays exposed");
    snapshot[@"omitOutsideWindow"] = @YES; snapshot[@"revision"] = @2;
    Check([Exchange(window, 9032, 1, session, snapshot)[@"ok"] boolValue], "fixed-window option accepted"); Pump();
    Check([ExposedIDs(window) isEqual:[NSSet setWithArray:@[@"inside", @"edge", @"search", @"row"]]],
          "with the option, root-form controls wholly outside the window are omitted; partly visible, focused and subform controls remain");
    AXBNode *parked = nil;
    for (AXBNode *candidate in BridgeView(window).nodes) if ([candidate.data[@"id"] isEqual:@"parked"]) parked = candidate;
    Check(parked && ![parked accessibilityPerformPress] && ![Provider(window).accessibilityChildren containsObject:parked],
          "a parked button is neither listed nor pressable through accessibility");
    nodes[5] = node(@"search", @"textfield", @[@600, @60, @2, @12], NO); snapshot[@"revision"] = @3;
    Exchange(window, 9032, 1, session, snapshot); Pump();
    Check(![ExposedIDs(window) containsObject:@"search"], "a parked field leaves the tree when it loses focus");
    snapshot[@"omitOutsideWindow"] = @"yes"; snapshot[@"revision"] = @4;
    Check(![Exchange(window, 9032, 1, session, snapshot)[@"ok"] boolValue], "a non-Boolean fixed-window option is rejected");
    [snapshot removeObjectForKey:@"omitOutsideWindow"]; snapshot[@"revision"] = @5;
    Exchange(window, 9032, 1, session, snapshot); Pump();
    Check([ExposedIDs(window) isEqual:all], "removing the option restores every visible control");
    [window close]; Pump();
}
static void FocusAfterLayoutTest(void) {
    // A host mode change can make the focused field editable in the same refresh
    // that replaces it. VoiceOver follows the new focus only when the layout change
    // names it and the focus change follows the layout change.
    NSWindow *window = Window(@"AXB focus after layout");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9031);
    NSMutableDictionary *note = [@{@"id": @"note", @"role": @"textfield", @"label": @"Latest note", @"value": @"Note",
        @"editable": @NO, @"focusable": @YES, @"focused": @YES, @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @20, @200, @60]} mutableCopy];
    NSDictionary *search = @{@"id": @"search", @"role": @"textfield", @"label": @"Quick search", @"value": @"",
        @"editable": @YES, @"focusable": @YES, @"focused": @NO, @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @100, @200, @24]};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Notes", @"enabled": @YES, @"nodes": @[note, search]} mutableCopy];
    Check([Exchange(window, 9031, 1, session, snapshot)[@"ok"] boolValue], "read-only focused note accepted"); Pump();
    id readOnly = NSApp.accessibilityApplicationFocusedUIElement;
    Check([[readOnly accessibilityIdentifier] hasSuffix:@"/note"] && ![readOnly isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)],
          "the read-only note owns application focus before the mode change");
    Posts = [NSMutableArray new];
    note[@"editable"] = @YES; snapshot[@"revision"] = @2;
    Check([Exchange(window, 9031, 1, session, snapshot)[@"ok"] boolValue], "editable note accepted"); Pump();
    id editable = NSApp.accessibilityApplicationFocusedUIElement;
    NSArray *posts = Posts; Posts = nil;
    NSUInteger focus = [posts indexOfObjectPassingTest:^BOOL(NSDictionary *post, NSUInteger, BOOL *) {
        return [post[@"notification"] isEqual:NSAccessibilityFocusedUIElementChangedNotification] && post[@"element"] == editable; }];
    NSUInteger layout = [posts indexOfObjectPassingTest:^BOOL(NSDictionary *post, NSUInteger, BOOL *) {
        return [post[@"notification"] isEqual:NSAccessibilityLayoutChangedNotification] && post[@"element"] == window; }];
    Check(editable != readOnly && [[editable accessibilityIdentifier] hasSuffix:@"/note"] &&
          [editable isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)], "the replacement editable note owns application focus");
    Check(focus != NSNotFound && layout != NSNotFound, "replacing the focused note posts both focus and layout changes");
    Check(layout < focus, "focus is announced after the layout change that replaced the focused note");
    Check([posts[layout][@"info"][NSAccessibilityUIElementsKey] isEqual:@[editable]], "the layout change names the newly focused note");
    Posts = [NSMutableArray new];
    note[@"value"] = @"Edited"; snapshot[@"revision"] = @3;
    Exchange(window, 9031, 1, session, snapshot); Pump();
    posts = Posts; Posts = nil;
    Check(![posts indexesOfObjectsPassingTest:^BOOL(NSDictionary *post, NSUInteger, BOOL *) {
        return [post[@"notification"] isEqual:NSAccessibilityLayoutChangedNotification] || [post[@"notification"] isEqual:NSAccessibilityFocusedUIElementChangedNotification]; }].count,
          "an ordinary value change moves neither layout nor focus");
    [window close]; Pump();
}
static void ProtectedCellTest(void) {
    NSWindow *window = Window(@"AXB protected grid cell");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9033);
    NSMutableDictionary *grid = [@{@"generation": @"protected", @"order": @1, @"rows": @[@"one"],
        @"columns": @[@{@"id": @"code", @"label": @"Code", @"enabled": @YES, @"editable": @YES}],
        @"visible": @[@"one"], @"selected": @[], @"frames": @{@"one": @{@"code": @[@10, @30, @200, @28]}},
        @"actions": @{@"select": @YES, @"reveal": @YES, @"edit": @YES}} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Protected cell", @"enabled": @YES} mutableCopy];
    __block NSUInteger revision = 0;
    void (^publish)(NSDictionary *, NSDictionary *) = ^(NSDictionary *focused, NSDictionary *cell) {
        if (focused) grid[@"focused"] = focused; else [grid removeObjectForKey:@"focused"];
        snapshot[@"revision"] = @(++revision);
        snapshot[@"nodes"] = @[@{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"", @"visible": @YES, @"enabled": @YES,
                                 @"frame": @[@10, @20, @300, @140], @"grid": [grid copy]}];
        NSDictionary *page = @{@"node": @"items", @"generation": @"protected", @"order": @1, @"row": @0, @"column": @0, @"rows": @[@{@"id": @"one", @"cells": @[cell]}]};
        Check([Exchange(window, 9033, 1, session, snapshot, nil, nil, nil, @[page])[@"ok"] boolValue], "protected grid snapshot accepted"); Pump();
    };
    NSDictionary *hidden = @{@"column": @"code", @"value": @"", @"enabled": @YES, @"editable": @NO, @"protected": @YES};
    publish(nil, hidden);
    AXBGridNode *table = Provider(window).accessibilityChildren.firstObject;
    id cell = [table accessibilityCellForColumn:0 row:0], text = [cell accessibilityChildren][0];
    for (NSDictionary *focused in @[@{}, @{@"row": @"one", @"column": @"code", @"protected": @YES}]) {
        publish(focused.count ? focused : nil, hidden);
        Check([[text accessibilityRole] isEqual:NSAccessibilityTextFieldRole] && [[text accessibilitySubrole] isEqual:NSAccessibilitySecureTextFieldSubrole], "a protected cell is a secure field, closed and open");
        Check([[cell accessibilityValue] isEqual:@""] && [[text accessibilityValue] isEqual:@""] && [text accessibilityNumberOfCharacters] == 0 &&
              ![text accessibilitySelectedText].length && NSEqualRanges([text accessibilitySelectedTextRange], NSMakeRange(0, 0)), "a protected cell gives no text, length or selection");
        Check(!AXBAttributeIsSettable(text, NSAccessibilityValueAttribute) && !AXBAttributeIsSettable(text, NSAccessibilitySelectedTextRangeAttribute), "a protected cell offers no editing");
    }
    grid[@"generation"] = @"readonly"; grid[@"columns"] = @[@{@"id": @"code", @"label": @"Code", @"enabled": @YES, @"editable": @NO}];
    snapshot[@"revision"] = @(++revision); [grid removeObjectForKey:@"focused"];
    void (^publishReadOnly)(NSDictionary *) = ^(NSDictionary *focused) {
        if (focused) grid[@"focused"] = focused;
        snapshot[@"revision"] = @(++revision);
        snapshot[@"nodes"] = @[@{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"", @"visible": @YES, @"enabled": @YES,
                                 @"frame": @[@10, @20, @300, @140], @"grid": [grid copy]}];
        NSDictionary *page = @{@"node": @"items", @"generation": @"readonly", @"order": @1, @"row": @0, @"column": @0, @"rows": @[@{@"id": @"one", @"cells": @[hidden]}]};
        Check([Exchange(window, 9033, 1, session, snapshot, nil, nil, nil, @[page])[@"ok"] boolValue], "read-only grid snapshot accepted"); Pump();
    };
    publishReadOnly(nil);
    table = Provider(window).accessibilityChildren.firstObject;
    text = [[table accessibilityCellForColumn:0 row:0] accessibilityChildren][0];
    Check([[text accessibilityRole] isEqual:NSAccessibilityStaticTextRole], "a closed cell of a read-only column is static text");
    publishReadOnly(@{@"row": @"one", @"column": @"code", @"protected": @YES});
    text = [[table accessibilityCellForColumn:0 row:0] accessibilityChildren][0];
    Check([[text accessibilityRole] isEqual:NSAccessibilityTextFieldRole] && [[text accessibilitySubrole] isEqual:NSAccessibilitySecureTextFieldSubrole] && [[text accessibilityValue] isEqual:@""] &&
          !AXBAttributeIsSettable(text, NSAccessibilityValueAttribute), "a protected cell opened in a read-only column is a secure field, still not editable by a client");
    Check([cell isAccessibilityFocused], "an open protected cell still has the focus");
    // The cell can stop being a password's before its page is read again: the last page still counts.
    publish(@{@"row": @"one", @"column": @"code", @"value": @"marzipan", @"selection": @[@0, @3]}, hidden);
    Check([[text accessibilityValue] isEqual:@""] && ![text accessibilitySelectedText].length, "a cell last read as protected withholds its editor's text");
    publish(@{@"row": @"one", @"column": @"code", @"value": @"Plain", @"selection": @[@0, @3]}, @{@"column": @"code", @"value": @"Plain", @"enabled": @YES, @"editable": @YES});
    Check([[text accessibilityValue] isEqual:@"Plain"] && [[text accessibilitySelectedText] isEqual:@"Pla"] && ![text accessibilitySubrole], "an ordinary cell keeps its text and selection");
    [window close]; Pump();
}
static void GridControlsTest(void) {
    NSWindow *window = Window(@"AXB typed grid controls");
    AXBStepperTestView *canvas = [[AXBStepperTestView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:canvas];
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9012);
    NSDictionary *grid = @{@"generation": @"controls", @"order": @1, @"rows": @[@"one"],
        @"columns": @[@{@"id": @"check", @"label": @"Approved", @"enabled": @YES, @"editable": @YES}],
        @"visible": @[@"one"], @"selected": @[], @"disabled": @[], @"uneditable": @[], @"unselectable": @[],
        @"frames": @{@"one": @{@"check": @[@10, @30, @200, @28]}},
        @"actions": @{@"select": @YES, @"reveal": @YES, @"edit": @YES}};
    NSDictionary *snapshot = @{@"version": @1, @"revision": @1, @"label": @"Typed controls", @"enabled": @YES,
        @"nodes": @[@{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"", @"visible": @YES,
            @"enabled": @YES, @"frame": @[@10, @20, @300, @140], @"grid": grid}]};
    NSMutableDictionary *value = [@{@"column": @"check", @"value": @"2", @"role": @"checkbox", @"checked": @2,
        @"label": @"Approved", @"enabled": @YES, @"editable": @YES} mutableCopy];
    NSDictionary *page = @{@"node": @"items", @"generation": @"controls", @"order": @1, @"row": @0, @"column": @0,
        @"rows": @[@{@"id": @"one", @"cells": @[value]}]};
    Check([Exchange(window, 9012, 1, session, snapshot, nil, nil, nil, @[page])[@"ok"] boolValue], "typed grid snapshot and values accepted"); Pump();
    AXBGridNode *table = Provider(window).accessibilityChildren.firstObject;
    id cell = [table accessibilityCellForColumn:0 row:0];
    id checkbox = [cell accessibilityChildren][0];
    Check([[checkbox accessibilityRole] isEqual:NSAccessibilityCheckBoxRole] && [[checkbox accessibilityValue] isEqual:@2], "grid checkbox exposes its native role and mixed value");
    Check(!AXBAttributeIsSettable(checkbox, NSAccessibilityValueAttribute) && ![checkbox isKindOfClass:AXBTextNode.class], "grid checkbox cannot expose string assignment or text-range APIs");
    Check([checkbox accessibilityPerformPress], "grid checkbox dispatches an activation");
    NSDictionary *action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"gridPress"] && [action[@"value"][@"expectedCell"][@"checked"] isEqual:@2], "native checkbox activation preserves its observed value");
    Check(table.owner.actionFeedback[@"control"] == checkbox && [table.owner.actionFeedback[@"id"] isEqual:action[@"id"]], "grid checkbox feedback belongs to its exact live control and request");
    NSDictionary *input = @{@"action": action[@"id"], @"point": @[@21, @44]};
    Exchange(window, 9012, 1, session, snapshot, nil, nil, input); Pump(); Pump();
    if (canvas.presses != 1 || canvas.releases != 1 || canvas.lastPoint.x != 21 || canvas.lastPoint.y != 44)
        fprintf(stderr, "Grid input diagnostic: active=%d key=%d presses=%lu releases=%lu point=%.1f,%.1f\n", NSApp.isActive, window.isKeyWindow, (unsigned long)canvas.presses, (unsigned long)canvas.releases, canvas.lastPoint.x, canvas.lastPoint.y);
    Check(canvas.presses == 1 && canvas.releases == 1 && canvas.lastPoint.x == 21 && canvas.lastPoint.y == 44, "grid control receives exactly one native mouse pair at its checked point");
    Check([Exchange(window, 9012, 1, session, snapshot, nil, nil, input)[@"controlInputResult"][@"accepted"] boolValue], "grid mouse delivery has an exact acknowledgement"); Pump();
    Check(canvas.presses == 1, "grid input replay cannot repeat the native click");
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(table.owner.actionFeedback != nil, "grid checkbox receipt waits for its updated value page");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [cell accessibilityPerformAction:NSAccessibilityScrollToVisibleAction];
#pragma clang diagnostic pop
    NSDictionary *reveal = Exchange(window, 9012, 1, session, snapshot)[@"action"]; Pump();
    Check([reveal[@"operation"] isEqual:@"gridReveal"] && table.owner.actionFeedback != nil,
        "same-cell automatic reveal preserves confirmed checkbox feedback while its page loads");
    Exchange(window, 9012, 1, session, snapshot, @{@"id": reveal[@"id"], @"status": @"completed", @"message": @"revealed"}); Pump();
    Check(table.owner.actionFeedback != nil, "later reveal receipt cannot erase confirmed checkbox feedback");
    value[@"checked"] = @1; value[@"value"] = @"1";
    Exchange(window, 9012, 1, session, snapshot, nil, nil, nil, @[page]); Pump();
    Check([[checkbox accessibilityValue] isEqual:@1] && table.owner.actionFeedback == nil, "published checkbox state consumes confirmed feedback once");
    Exchange(window, 9012, 1, session, snapshot, @{@"id": reveal[@"id"], @"status": @"completed", @"message": @"revealed"}, nil, nil, @[page]); Pump();
    Check(table.owner.actionFeedback == nil, "grid checkbox receipt replay cannot repeat feedback");
    Check([checkbox accessibilityPerformPress], "grid checkbox accepts activation before an unrelated selection");
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    [table setAccessibilitySelectedRows:@[[table accessibilityRows][0]]];
    NSDictionary *selection = Exchange(window, 9012, 1, session, snapshot)[@"action"]; Pump();
    Check([selection[@"operation"] isEqual:@"gridSelect"] && table.owner.actionFeedback == nil,
        "unrelated selection cancels delayed checkbox feedback");
    Exchange(window, 9012, 1, session, snapshot, @{@"id": selection[@"id"], @"status": @"completed", @"message": @"selected"}); Pump();
    Check([checkbox accessibilityPerformPress], "grid checkbox accepts a separately rejected request");
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"validation rejected"}); Pump();
    Check(table.owner.actionFeedback == nil, "rejected grid activation clears feedback without announcing success");
    Check([checkbox accessibilityPerformPress], "grid checkbox accepts a request whose value arrives late");
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    NSMutableDictionary *expired = [table.owner.actionFeedback mutableCopy];
    expired[@"deadline"] = @(NSProcessInfo.processInfo.systemUptime-1); table.owner.actionFeedback = expired;
    value[@"checked"] = @2; value[@"value"] = @"2";
    Exchange(window, 9012, 1, session, snapshot, nil, nil, nil, @[page]); Pump();
    Check(table.owner.actionFeedback == nil, "late checkbox value publication cannot keep expired feedback alive");
    Check([checkbox accessibilityPerformPress], "grid checkbox accepts a request before its role retires");
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    value[@"role"] = @"text"; [value removeObjectForKey:@"checked"];
    Exchange(window, 9012, 1, session, snapshot, nil, nil, nil, @[page]); Pump();
    (void)[cell accessibilityChildren];
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(![checkbox isAccessibilityElement] && table.owner.actionFeedback == nil, "retired grid checkbox cannot announce a replacement control's result");
    value[@"role"] = @"checkbox";
    value[@"checked"] = @2; value[@"value"] = @"2";
    value[@"enabled"] = @NO; value[@"editable"] = @NO;
    Exchange(window, 9012, 1, session, snapshot, nil, nil, nil, @[page]); Pump();
    checkbox = [cell accessibilityChildren][0];
    Check(![checkbox isAccessibilityEnabled] && ![checkbox accessibilityPerformPress] && [[checkbox accessibilityValue] isEqual:@2], "disabled cell retains readable mixed state without an activation");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (@available(macOS 26.0, *)) {
        Check([[checkbox accessibilityActionNames] containsObject:NSAccessibilityScrollToVisibleAction], "a disabled grid widget can still be revealed for reading");
        [checkbox accessibilityPerformAction:NSAccessibilityScrollToVisibleAction];
        NSDictionary *reveal = Exchange(window, 9012, 1, session, snapshot)[@"action"];
        Check([reveal[@"operation"] isEqual:@"gridReveal"] && [reveal[@"value"][@"row"] isEqual:@"one"], "widget reveal targets its cell without activation or editing");
        Exchange(window, 9012, 1, session, snapshot, @{@"id": reveal[@"id"], @"status": @"completed", @"message": @"revealed"}); Pump();
    }
#pragma clang diagnostic pop
    value[@"enabled"] = @YES; value[@"editable"] = @YES; value[@"role"] = @"popup"; value[@"value"] = @"Allowed"; [value removeObjectForKey:@"checked"];
    Exchange(window, 9012, 1, session, snapshot, nil, nil, nil, @[page]); Pump();
    id popup = [cell accessibilityChildren][0];
    Check(![checkbox isAccessibilityElement] && ![checkbox accessibilityPerformPress] && popup != checkbox, "a changed cell role retires its retained control child");
    Check([[popup accessibilityRole] isEqual:NSAccessibilityPopUpButtonRole] && [[popup accessibilityValue] isEqual:@"Allowed"] && [popup accessibilityPerformShowMenu], "grid popup exposes its displayed label and ShowMenu action");
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    NSMenu *menu = [NSMenu new];
    menu.accessibilityParent = window; canvas.menu = menu;
    input = @{@"action": action[@"id"], @"point": @[@50, @44]};
    Exchange(window, 9012, 1, session, snapshot, nil, nil, input); Pump();
    Check(menu.accessibilityParent == popup && [popup accessibilityChildren][0] == menu, "native click adopts its menu beneath the exact popup without prior keyboard focus");
    Check([Exchange(window, 9012, 1, session, snapshot)[@"controlInputResult"][@"menuOpened"] boolValue], "popup completion proves that its native menu actually opened");
    [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidEndTrackingNotification object:menu];
    Check(menu.accessibilityParent == window && [[popup accessibilityChildren] count] == 0, "menu dismissal restores native ownership and removes the popup child");
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"requested"}); Pump();
    Check([popup accessibilityPerformShowMenu], "popup can reopen after dismissal");
    [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidBeginTrackingNotification object:menu];
    Check(menu.accessibilityParent == window, "an unrelated menu cannot be adopted before the popup action is delivered");
    [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidEndTrackingNotification object:menu];
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"cancelled"}); Pump();
    Check([popup accessibilityPerformShowMenu], "popup can request a subsequent native menu");
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    NSButtonCell *nativeOwner = [NSButtonCell new]; menu.accessibilityParent = nativeOwner;
    input = @{@"action": action[@"id"], @"point": @[@50, @44]};
    Exchange(window, 9012, 1, session, snapshot, nil, nil, input); Pump();
    Check(menu.accessibilityParent == nativeOwner, "existing native popup ownership is preserved");
    [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidEndTrackingNotification object:menu];
    Exchange(window, 9012, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"cancelled"}); Pump();
    Check([popup accessibilityPerformShowMenu], "popup accepts a request before a later role replacement");
    action = Exchange(window, 9012, 1, session, snapshot)[@"action"];
    menu.accessibilityParent = window; canvas.menu = menu;
    input = @{@"action": action[@"id"], @"point": @[@50, @44]};
    Exchange(window, 9012, 1, session, snapshot, nil, nil, input); Pump();
    Check(menu.accessibilityParent == popup, "second delivered popup request restores its menu relationship");
    value[@"role"] = @"text"; value[@"value"] = @"Editable text";
    Exchange(window, 9012, 1, session, snapshot, nil, nil, nil, @[page]); Pump();
    id text = [cell accessibilityChildren][0];
    Check(menu.accessibilityParent == window, "retiring a popup during menu tracking restores native ownership");
    [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidEndTrackingNotification object:menu];
    Check([text isKindOfClass:AXBTextNode.class] && ![popup isAccessibilityElement] && ![popup accessibilityPerformShowMenu], "native text behavior resumes only through a new child when the cell changes type");
    [window close]; Pump();
}
static void AdjustableTest(void) {
    NSWindow *window = Window(@"AXB guarded stepper delivery");
    AXBStepperTestView *canvas = [[AXBStepperTestView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:canvas];
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9004);
    NSMutableDictionary *data = [@{@"id": @"stepper", @"role": @"stepper", @"label": @"Quantity", @"value": @4,
        @"min": @0, @"max": @10, @"step": @2, @"adjustable": @YES, @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @20, @14, @22]} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Adjustable test", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Check([Exchange(window, 9004, 1, session, snapshot)[@"ok"] boolValue], "native stepper snapshot accepted"); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject;
    Check([node.accessibilityRole isEqual:NSAccessibilityIncrementorRole] && [node.accessibilityValue isEqual:@4] && [node.accessibilityMaxValue isEqual:@10], "native stepper exposes role, numeric value and actual bounds");
    Check([node isAccessibilitySelectorAllowed:@selector(accessibilityPerformIncrement)] && !AXBAttributeIsSettable(node, NSAccessibilityValueAttribute), "stepper advertises normal increment without a data-assignment setter");
    Check([node accessibilityPerformIncrement], "native stepper accepts an increment request");
    NSDictionary *action = Exchange(window, 9004, 1, session, snapshot)[@"action"];
    NSDictionary *input = @{@"action": action[@"id"]};
    Exchange(window, 9004, 1, session, snapshot, nil, nil, input); Pump(); Pump();
    Check(canvas.presses == 1 && canvas.releases == 1 && canvas.lastPoint.x == 26 && canvas.lastPoint.y == 27, "stepper delivers one complete mouse pair inside its upper arrow");
    Check([Exchange(window, 9004, 1, session, snapshot, nil, nil, input)[@"controlInputResult"][@"accepted"] boolValue], "native pointer completion acknowledges the exact request"); Pump();
    Check(canvas.presses == 1, "replaying native input cannot repeat a stepper activation");
    Exchange(window, 9004, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check([node accessibilityPerformDecrement], "native stepper accepts an independent decrement");
    action = Exchange(window, 9004, 1, session, snapshot)[@"action"]; input = @{@"action": action[@"id"]};
    Exchange(window, 9004, 1, session, snapshot, nil, nil, input);
    data[@"value"] = @6; snapshot[@"revision"] = @2;
    Exchange(window, 9004, 1, session, snapshot); Pump();
    Check(canvas.presses == 1 && ![Exchange(window, 9004, 1, session, snapshot)[@"controlInputResult"][@"accepted"] boolValue], "changed stepper state before native dispatch prevents any mouse input");
    Exchange(window, 9004, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"changed"}); Pump();
    NSButton *covering = [[NSButton alloc] initWithFrame:NSMakeRect(20, 20, 30, 22)];
    covering.title = @"Cover"; [canvas addSubview:covering];
    Check([node accessibilityPerformIncrement], "stepper request can be queued before checking native overlap");
    action = Exchange(window, 9004, 1, session, snapshot)[@"action"]; input = @{@"action": action[@"id"]};
    Exchange(window, 9004, 1, session, snapshot, nil, nil, input); Pump();
    Check(canvas.presses == 1 && ![Exchange(window, 9004, 1, session, snapshot)[@"controlInputResult"][@"accepted"] boolValue], "a native control covering the stepper prevents mouse delivery");
    Exchange(window, 9004, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"covered"});
    [covering removeFromSuperview]; Pump();
    data[@"role"] = @"slider"; snapshot[@"revision"] = @3;
    Exchange(window, 9004, 1, session, snapshot); Pump();
    AXBNode *slider = Provider(window).accessibilityChildren.firstObject;
    Check([slider.accessibilityRole isEqual:NSAccessibilitySliderRole] && [slider.accessibilityMinValue isEqual:@0] && ![node isAccessibilityElement], "slider has native range semantics and retires the prior role");
    Check([slider accessibilityPerformIncrement] && slider.owner.actionFeedback != nil, "slider retains feedback until its host confirms the adjustment");
    action = Exchange(window, 9004, 1, session, snapshot)[@"action"];
    data[@"value"] = @8; data[@"focused"] = @YES; snapshot[@"revision"] = @4;
    Exchange(window, 9004, 1, session, snapshot); Pump();
    Check(slider.owner.actionFeedback != nil, "an intermediate slider value cannot announce completion");
    Exchange(window, 9004, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    Check(slider.owner.actionFeedback == nil, "focused slider consumes confirmed feedback exactly once");
    data[@"adjustable"] = @NO; snapshot[@"revision"] = @5;
    Exchange(window, 9004, 1, session, snapshot); Pump();
    Check(![slider accessibilityPerformIncrement] && ![slider isAccessibilitySelectorAllowed:@selector(accessibilityPerformDecrement)], "read-only slider rejects and hides adjustment actions");
    [window close]; Pump();
}
static void ProgressAdjustmentTest(void) {
    NSWindow *window = Window(@"AXB controller progress");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9005);
    NSMutableDictionary *data = [@{@"id": @"progress", @"role": @"slider", @"label": @"Temperature", @"value": @5,
        @"min": @0, @"max": @10, @"step": @1, @"adjustment": @"callback", @"vertical": @NO,
        @"adjustable": @YES, @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @20, @100, @20]} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Progress test", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Exchange(window, 9005, 1, session, snapshot); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject;
    Check(node.accessibilityOrientation == NSAccessibilityOrientationHorizontal, "interactive progress exposes horizontal orientation");
    Check([node accessibilityPerformIncrement], "controller progress queues increment");
    NSDictionary *action = Exchange(window, 9005, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"increment"], "controller receives the requested operation");
    Exchange(window, 9005, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}); Pump();
    data[@"vertical"] = @YES; snapshot[@"revision"] = @2;
    Exchange(window, 9005, 1, session, snapshot); Pump();
    Check(node.accessibilityOrientation == NSAccessibilityOrientationVertical, "interactive progress exposes vertical orientation");
    [window close]; Pump();
}
static void CheckboxFeedbackTest(void) {
    NSWindow *window = Window(@"AXB asynchronous checkbox feedback");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9003);
    NSMutableDictionary *data = [@{@"id": @"mixed", @"role": @"checkbox", @"label": @"Selection", @"value": @2,
        @"focusable": @NO, @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @20, @200, @24]} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Checkbox feedback", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Exchange(window, 9003, 1, session, snapshot); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject;
    Check([node.accessibilityValue isEqual:@2], "native checkbox exposes mixed as AXValue 2");
    Check([node accessibilityPerformPress] && node.owner.actionFeedback != nil, "unfocusable checkbox retains feedback for its queued action");
    NSDictionary *action = Exchange(window, 9003, 1, session, snapshot)[@"action"];
    Check([node.owner.actionFeedback[@"id"] isEqual:action[@"id"]], "checkbox feedback identifies the exact delivered action");
    data[@"value"] = @NO; snapshot[@"revision"] = @2;
    Exchange(window, 9003, 1, session, snapshot); Pump();
    Check(node.owner.actionFeedback != nil, "value publication alone cannot announce a successful completion");
    NSDictionary *receipt = @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"};
    Exchange(window, 9003, 1, session, snapshot, receipt); Pump();
    Check(node.owner.actionFeedback == nil, "confirmed checkbox feedback is consumed once");
    Exchange(window, 9003, 1, session, snapshot, receipt); Pump();
    Check(node.owner.actionFeedback == nil, "replaying a receipt cannot recreate checkbox speech");
    Check([node accessibilityPerformPress], "checkbox accepts another independent activation");
    action = Exchange(window, 9003, 1, session, snapshot)[@"action"];
    Exchange(window, 9003, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"not changed"}); Pump();
    Check(node.owner.actionFeedback == nil, "a rejected action discards success feedback");
    data[@"focusable"] = @YES; snapshot[@"revision"] = @3;
    Exchange(window, 9003, 1, session, snapshot); Pump();
    Check([node accessibilityPerformPress] && node.owner.actionFeedback == nil, "focusable checkbox keeps standard focus and value notifications");
    [window close]; Pump();
}
static void ComboPopupTest(void) {
    NSWindow *window = Window(@"AXB native combo ownership");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9002);
    NSMutableDictionary *data = [@{@"id": @"choice", @"role": @"textfield", @"combo": @YES, @"editable": @YES, @"focusable": @YES, @"focused": @YES, @"label": @"Choice", @"value": @"First", @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @20, @200, @28]} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Combo ownership", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Exchange(window, 9002, 1, session, snapshot); Pump();
    id combo = Provider(window).accessibilityChildren.firstObject;
    NSRect field = [combo accessibilityFrame];
    NSWindow *popup = [[NSWindow alloc] initWithContentRect:NSMakeRect(NSMinX(field) + 400, NSMinY(field) - 80, NSWidth(field), 80) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    popup.releasedWhenClosed = NO;
    popup.level = NSFloatingWindowLevel;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:popup.contentView.bounds];
    NSTableView *table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    [table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"choice"]];
    scroll.documentView = table; popup.contentView = scroll;
    id nativeParent = table.accessibilityParent;
    NSArray *windowChildren = popup.accessibilityChildren;
    [popup orderFront:nil]; Pump();
    Check(![combo isAccessibilityExpanded], "unrelated floating table cannot expand a combo");
    [popup setFrameOrigin:NSMakePoint(NSMinX(field), NSMinY(field) - 80)]; Pump();
    Check([combo isAccessibilityExpanded] && [[combo accessibilityLinkedUIElements] isEqual:@[table]], "combo expansion links the uniquely anchored native choice table");
    Check(table.accessibilityParent == nativeParent && scroll.accessibilityParent == combo && !popup.isAccessibilityElement && popup.accessibilityChildren.count == 0,
        "combo adopts the native popup without replacing its table provider");
    [popup setFrameOrigin:NSMakePoint(NSMinX(field), NSMaxY(field))]; Pump();
    Check([combo isAccessibilityExpanded], "combo can expose a popup placed above the field");
    data[@"focused"] = @NO; snapshot[@"revision"] = @2;
    Exchange(window, 9002, 1, session, snapshot); Pump();
    Check(![combo isAccessibilityExpanded], "losing combo focus retires the native popup relationship");
    Check(scroll.accessibilityParent != combo && popup.isAccessibilityElement && [popup.accessibilityChildren isEqual:windowChildren], "popup adoption restores native parentage and window visibility");
    Check(![combo accessibilityPerformCancel] && ![combo accessibilityPerformConfirm], "closed combo cannot cancel or submit its containing form");
    [popup close]; [window close]; Pump();
}
static void LogicalFrameTest(void) {
    NSWindow *window = Window(@"AXB offscreen ordinary control");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9006);
    NSMutableDictionary *data = [@{@"id": @"offscreen", @"role": @"text", @"label": @"Last label", @"value": @"Last label",
        @"enabled": @YES, @"visible": @YES, @"revealable": @YES, @"frame": @[@10, @300, @120, @30], @"clip": @[@0, @0, @200, @100]} mutableCopy];
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Scrollable form", @"enabled": @YES, @"nodes": @[data]} mutableCopy];
    Check([Exchange(window, 9006, 1, session, snapshot)[@"ok"] boolValue], "offscreen ordinary snapshot accepted"); Pump();
    AXBNode *node = Provider(window).accessibilityChildren.firstObject;
    Check(node.isAccessibilityElement && NSWidth(node.accessibilityFrame) == 120 && NSHeight(node.accessibilityFrame) == 30, "offscreen label retains logical size and navigation membership");
    Check(NSIsEmptyRect(node.hitFrame), "fully clipped label has no screen-position hit region");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (@available(macOS 26.0, *)) {
        Check([[node accessibilityActionNames] isEqual:@[NSAccessibilityScrollToVisibleAction]], "static label enumerates its standard reveal action without editor actions");
        [node accessibilityPerformAction:NSAccessibilityScrollToVisibleAction];
        NSDictionary *action = Exchange(window, 9006, 1, session, snapshot)[@"action"];
        Check([action[@"operation"] isEqual:@"reveal"], "standard native reveal delegates to its owning form");
        Exchange(window, 9006, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"revealed"}); Pump();
    }
#pragma clang diagnostic pop
    data[@"frame"] = @[@10, @80, @120, @30]; snapshot[@"revision"] = @2;
    Exchange(window, 9006, 1, session, snapshot); Pump();
    Check(NSHeight(node.accessibilityFrame) == 30 && NSHeight(node.hitFrame) == 20, "partly clipped control has separate logical and visible rectangles");
    data[@"enabled"] = @NO; snapshot[@"revision"] = @3;
    Exchange(window, 9006, 1, session, snapshot); Pump();
    Check(!node.isAccessibilityEnabled && [node queue:@"reveal" value:nil], "disabled control can be revealed without enabling input");
    NSDictionary *reveal = Exchange(window, 9006, 1, session, snapshot)[@"action"];
    Exchange(window, 9006, 1, session, snapshot, @{@"id": reveal[@"id"], @"status": @"completed", @"message": @"revealed"}); Pump();
    data[@"visible"] = @NO; snapshot[@"revision"] = @4;
    Exchange(window, 9006, 1, session, snapshot); Pump();
    Check(!node.isAccessibilityElement && ![node queue:@"reveal" value:nil], "hidden controls cannot be revealed through a retained reference");
    [window close]; Pump();
}
static void NavigationOrderTest(void) {
    NSWindow *window = Window(@"AXB stable form reading order");
    NSString *session = Open(window, 9007);
    NSMutableDictionary *child = [@{@"id": @"child", @"role": @"text", @"label": @"Child", @"value": @"Child",
        @"enabled": @YES, @"visible": @YES, @"revealable": @YES, @"frame": @[@10, @600, @120, @30], @"navigation": @[@20, @20, @600, @10]} mutableCopy];
    NSDictionary *button = @{@"id": @"button", @"role": @"button", @"label": @"After child", @"value": @"",
        @"enabled": @YES, @"visible": @YES, @"frame": @[@20, @280, @120, @30], @"navigation": @[@280, @20]};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Form", @"enabled": @YES, @"nodes": @[button, child]} mutableCopy];
    Exchange(window, 9007, 1, session, snapshot); Pump();
    id provider = Provider(window);
    NSArray *before = [provider accessibilityChildrenInNavigationOrder];
    Check(before.count == 2 && [[before.firstObject accessibilityLabel] isEqual:@"Child"], "linear reading order keeps an offscreen child before its following form control");
    child[@"frame"] = @[@10, @20, @120, @30]; snapshot[@"revision"] = @2;
    Exchange(window, 9007, 1, session, snapshot); Pump();
    Check([[provider accessibilityChildrenInNavigationOrder] isEqual:before], "revealing a child does not reorder linear navigation");
    Check([[NSSet setWithArray:[provider accessibilityChildrenInNavigationOrder]] isEqual:[NSSet setWithArray:[provider accessibilityChildren]]], "navigation order contains exactly the accessible children");
    [window close]; Pump();
}
static void SessionLifetimeTest(void) {
    for (NSUInteger i = 0; i < 100; i++) {
        @autoreleasepool {
            NSWindow *transient = Window(@"AXB closes during initialization");
            Open(transient, 9099);
            [transient close];
            Pump();
        }
    }
    Check(YES, "100 windows closing before the first main-thread attachment release their sessions");
    NSWindow *window = Window(@"AXB session lifetime");
    NSDictionary *snapshot = @{@"version": @1, @"revision": @1, @"label": @"Session lifetime", @"enabled": @YES, @"nodes": @[]};
    NSString *oldest = nil;
    for (NSUInteger i = 0; i < 9000; i++) {
        @autoreleasepool {
            NSString *identifier = Open(window, 9100);
            if (!oldest) oldest = identifier;
            NSDictionary *reply = Exchange(window, 9100, 1, identifier, snapshot);
            if (![reply[@"ok"] boolValue]) { fprintf(stderr, "FAIL: form opening %lu: %s\n", i+1, reply.description.UTF8String); exit(1); }
            AXBDetach(identifier, 1);
        }
        if (i % 128 == 0) Pump();
    }
    Pump();
    Check(YES, "9000 form lifetimes work without restarting or retaining closed identities");
    Check(![Exchange(window, 9100, 1, oldest, snapshot)[@"ok"] boolValue], "the oldest closed token still rejects replay after 9000 lifetimes");
    Check(![Exchange(window, 9100, 1, NSUUID.UUID.UUIDString, snapshot)[@"ok"] boolValue], "a caller-generated UUID cannot allocate a session through exchange");
    NSString *current = Open(window, 9100); Pump();
    Check(Provider(window).accessibilityChildren.count == 0, "allocation alone exposes no empty accessibility group");
    Check(![OpenResult(window, 9100, 2)[@"ok"] boolValue], "another process cannot allocate a second session for the same window");
    AXBDetach(current, 2);
    Check([Exchange(window, 9100, 1, current, snapshot)[@"ok"] boolValue], "another process cannot detach the current allocation");
    AXBDetach(oldest, 1);
    Check([Exchange(window, 9100, 1, current, snapshot)[@"ok"] boolValue], "a delayed old detach cannot remove the new window session");
    AXBDetach(current, 1); Pump();
    NSString *unpublished = Open(window, 9100); Pump();
    [window close]; Pump();
    Check(![Exchange(window, 9100, 1, unpublished, snapshot)[@"ok"] boolValue], "window closure retires an allocation that never published a snapshot");
}
static void GridHeaderTest(void) {
    NSWindow *window = Window(@"AXB native grid headers");
    AXBStepperTestView *canvas = [[AXBStepperTestView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:canvas];
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9021);
    NSMutableDictionary *headerData = [@{@"visible": @YES, @"enabled": @YES, @"press": @YES, @"sortable": @YES, @"sort": @"none"} mutableCopy];
    NSDictionary *column = @{@"id": @"amount", @"label": @"Amount", @"enabled": @YES, @"editable": @NO, @"header": headerData};
    NSMutableDictionary *grid = [@{@"generation": @"header-test", @"order": @1, @"rows": @[], @"columns": @[column],
        @"selected": @[], @"visible": @[], @"frames": @{}, @"headers": @{@"amount": @[@10, @20, @200, @22]},
        @"headerHeight": @22, @"layout": @{@"rows": @[], @"columns": @[@[@10, @200]]},
        @"actions": @{@"select": @NO, @"edit": @NO, @"reveal": @YES}} mutableCopy];
    NSDictionary *node = @{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"", @"enabled": @YES,
        @"visible": @YES, @"frame": @[@10, @20, @300, @140], @"grid": grid};
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"Headers", @"enabled": @YES, @"nodes": @[node]} mutableCopy];
    Check([Exchange(window, 9021, 1, session, snapshot)[@"ok"] boolValue], "empty native grid retains header metadata"); Pump();
    AXBGridNode *table = Provider(window).accessibilityChildren.firstObject;
    id header = [table accessibilityColumnHeaderUIElements].firstObject;
    Check([[header accessibilityRole] isEqual:NSAccessibilityButtonRole] && [[header accessibilitySubrole] isEqual:NSAccessibilitySortButtonSubrole], "sortable headers expose native sort-button semantics");
    Check([header accessibilitySortDirection] == NSAccessibilitySortDirectionUnknown, "an unsorted header does not invent an order");
    Check([header accessibilityPerformPress], "headers activate without a data row or editable column");
    NSDictionary *action = Exchange(window, 9021, 1, session, snapshot)[@"action"];
    Check([action[@"operation"] isEqual:@"gridHeaderPress"] && [action[@"value"][@"column"] isEqual:@"amount"] && !action[@"value"][@"row"], "header requests carry column identity independently of rows");
    NSDictionary *input = @{@"action": action[@"id"], @"point": @[@50, @31]};
    Exchange(window, 9021, 1, session, snapshot, nil, nil, input); Pump(); Pump();
    Check(canvas.presses == 1 && canvas.releases == 1, "header dispatch produces exactly one native mouse pair");
    Check([Exchange(window, 9021, 1, session, snapshot, nil, nil, input)[@"controlInputResult"][@"accepted"] boolValue], "header mouse input confirms delivery"); Pump();
    Check(canvas.presses == 1, "replayed header input cannot activate twice");
    Exchange(window, 9021, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"completed", @"message": @"activated"}); Pump();
    headerData[@"sort"] = @"ascending"; grid[@"order"] = @2; snapshot[@"revision"] = @2;
    Exchange(window, 9021, 1, session, snapshot); Pump();
    Check([table accessibilityColumnHeaderUIElements].firstObject == header && [header accessibilitySortDirection] == NSAccessibilitySortDirectionAscending, "sort indication changes without replacing the header");
    Check([header accessibilityPerformPress], "a sorted header accepts another activation");
    action = Exchange(window, 9021, 1, session, snapshot)[@"action"];
    input = @{@"action": action[@"id"], @"point": @[@50, @31]};
    headerData[@"enabled"] = @NO; grid[@"order"] = @3; snapshot[@"revision"] = @3;
    Exchange(window, 9021, 1, session, snapshot, nil, nil, input); Pump();
    Check(canvas.presses == 1 && ![header isAccessibilityEnabled] && ![header accessibilityPerformPress], "disabling a header cancels delayed input without clicking");
    Exchange(window, 9021, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"disabled"}); Pump();
    headerData[@"enabled"] = @YES; grid[@"headers"] = @{}; grid[@"layout"] = @{@"rows": @[], @"columns": @[@[@800, @200]]}; grid[@"order"] = @4; snapshot[@"revision"] = @4;
    Exchange(window, 9021, 1, session, snapshot); Pump();
    Check(!NSIsEmptyRect([header accessibilityFrame]), "offscreen empty-grid headers keep their logical bounds");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (@available(macOS 26.0, *)) {
        Check([[header accessibilityActionNames] containsObject:NSAccessibilityScrollToVisibleAction], "offscreen headers expose standard reveal");
        [header accessibilityPerformAction:NSAccessibilityScrollToVisibleAction];
        action = Exchange(window, 9021, 1, session, snapshot)[@"action"];
        Check([action[@"operation"] isEqual:@"gridHeaderReveal"] && !action[@"value"][@"row"], "header reveal does not require or select a row");
        Exchange(window, 9021, 1, session, snapshot, @{@"id": action[@"id"], @"status": @"rejected", @"message": @"not visible"}); Pump();
        grid[@"actions"] = @{@"select": @NO, @"edit": @NO, @"reveal": @NO};
        grid[@"order"] = @5; snapshot[@"revision"] = @5;
        Exchange(window, 9021, 1, session, snapshot); Pump();
        Check(![[header accessibilityActionNames] containsObject:NSAccessibilityScrollToVisibleAction], "headers omit reveal when the grid cannot reveal");
        [header accessibilityPerformAction:NSAccessibilityScrollToVisibleAction];
        Check(!Exchange(window, 9021, 1, session, snapshot)[@"action"], "unsupported header reveal never enters the action queue");
    }
#pragma clang diagnostic pop
    headerData[@"visible"] = @NO; grid[@"headerHeight"] = @0; grid[@"order"] = @6; snapshot[@"revision"] = @6;
    Exchange(window, 9021, 1, session, snapshot); Pump();
    Check([[table accessibilityColumnHeaderUIElements] count] == 0 && ![header isAccessibilityElement] && ![header accessibilityPerformPress], "hidden headers retire their actions and relationships");
    [window close]; Pump();
}

static void GridValueNotificationTest(void) {
    NSWindow *window = Window(@"AXB settled grid values");
    NSString *session = Open(window, 9030);
    NSDictionary *grid = @{@"generation": @"settled", @"order": @1, @"rows": @[@"one"],
        @"columns": @[@{@"id": @"label", @"label": @"Label", @"enabled": @YES, @"editable": @NO}],
        @"visible": @[], @"selected": @[], @"frames": @{}, @"layout": @{@"rows": @[@[@20, @28]], @"columns": @[@[@10, @200]]},
        @"actions": @{@"select": @NO, @"reveal": @NO, @"edit": @NO}};
    NSDictionary *snapshot = @{@"version": @1, @"revision": @1, @"label": @"Settled values", @"enabled": @YES,
        @"nodes": @[@{@"id": @"items", @"role": @"table", @"label": @"Items", @"value": @"", @"visible": @YES,
            @"enabled": @YES, @"frame": @[@10, @20, @300, @140], @"grid": grid}]};
    Check([Exchange(window, 9030, 1, session, snapshot)[@"ok"] boolValue], "settled-value fixture publishes"); Pump();
    AXBGridNode *table = Provider(window).accessibilityChildren.firstObject;
    id cell = [table accessibilityCellForColumn:0 row:0];
    Check([[cell accessibilityValue] isEqual:@"Loading"], "settled-value fixture starts with an actual cold cell");
    NSMutableDictionary *value = [@{@"column": @"label", @"value": @"A", @"enabled": @YES, @"editable": @NO} mutableCopy];
    NSDictionary *page = @{@"node": @"items", @"generation": @"settled", @"order": @1, @"row": @0, @"column": @0,
        @"rows": @[@{@"id": @"one", @"cells": @[value]}]};
    Exchange(window, 9030, 1, session, snapshot, nil, nil, nil, @[page]); Pump();
    NSMapTable *pending = [table valueForKey:@"pendingValueNotifications"];
    Check(pending.count == 1 && [[cell accessibilityValue] isEqual:@"A"], "arrival keeps one pending notification while exposing its value immediately");
    value[@"value"] = @"B";
    Exchange(window, 9030, 1, session, snapshot, nil, nil, nil, @[page]);
    [table drainValueNotificationsAtTime:NSProcessInfo.processInfo.systemUptime + 2];
    Check([pending objectForKey:cell] && ![pending objectForKey:cell][@"deadline"], "model arrival ahead of native publication retains a dormant notification");
    Pump(); pending = [table valueForKey:@"pendingValueNotifications"];
    Check([pending objectForKey:cell][@"deadline"] && [[cell accessibilityValue] isEqual:@"B"], "native publication reactivates the latest pending value");
    value[@"value"] = @"A";
    Exchange(window, 9030, 1, session, snapshot, nil, nil, nil, @[page]);
    [table drainValueNotificationsAtTime:NSProcessInfo.processInfo.systemUptime + 2];
    Check([pending objectForKey:cell] && ![pending objectForKey:cell][@"deadline"], "a second model change makes the pending notification dormant");
    value[@"value"] = @"B";
    Exchange(window, 9030, 1, session, snapshot, nil, nil, nil, @[page]);
    Pump(); pending = [table valueForKey:@"pendingValueNotifications"];
    Check([pending objectForKey:cell][@"deadline"] && [[cell accessibilityValue] isEqual:@"B"], "returning to the published value reactivates a dormant notification");
    [table drainValueNotificationsAtTime:NSProcessInfo.processInfo.systemUptime + 2];
    Check(pending.count == 0, "the latest settled value consumes its notification once");
    NSMapTable *dead = [NSMapTable weakToStrongObjectsMapTable];
    __weak NSObject *gone;
    @autoreleasepool {
        NSObject *key = [NSObject new]; gone = key;
        [dead setObject:@{@"deadline": @0} forKey:key];
    }
    Check(!gone, "notification scheduler fixture has a genuinely deallocated weak key");
    [table setValue:dead forKey:@"pendingValueNotifications"];
    [table setValue:@NO forKey:@"valueNotificationScheduled"];
    [table scheduleValueNotifications];
    Check(dead.count == 0 && ![[table valueForKey:@"valueNotificationScheduled"] boolValue], "dead weak keys cannot retain a notification drain or schedule a loop");
    [window close]; Pump();
}

static NSData *PaintCell(NSView *view, NSCell *cell, CGFloat anchorY = 20) {
    NSData *pixels;
    @autoreleasepool {
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:400 pixelsHigh:100
            bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
        CGContextTranslateCTM(NSGraphicsContext.currentContext.CGContext, 0, anchorY);
        [cell drawWithFrame:NSMakeRect(20, 0, 180, 24) inView:view];
        pixels = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        [NSGraphicsContext restoreGraphicsState];
    }
    return pixels;
}
static NSSegmentedCell *TabCell(void) {
    NSSegmentedCell *cell = [NSSegmentedCell new];
    cell.segmentCount = 3;
    [cell setWidth:40 forSegment:0]; [cell setWidth:80 forSegment:1]; [cell setWidth:50 forSegment:2];
    [cell setLabel:@"One" forSegment:0]; [cell setLabel:@"Longer" forSegment:1]; [cell setLabel:@"Last" forSegment:2];
    [cell setSelected:YES forSegment:0];
    return cell;
}
static NSData *PaintTabs(NSView *view) { return PaintCell(view, TabCell()); }
static NSData *PaintPopup(NSView *view) {
    NSPopUpButtonCell *cell = [[NSPopUpButtonCell alloc] initTextCell:@"" pullsDown:NO];
    [cell addItemsWithTitles:@[@"First", @"Last"]];
    [cell selectItemAtIndex:1];
    return PaintCell(view, cell);
}
static NSDictionary *TabLayout(NSWindow *window, NSString *request = @"{\"frame\":[20,20,180,24],\"count\":3}") {
    return [NSJSONSerialization JSONObjectWithData:[AXBReadNativeLayout((__bridge void *)window, request) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}
static void NativeTabLayoutTest(void) {
    NSWindow *window = Window(@"AXB native tab layout");
    IMP original = method_getImplementation(class_getInstanceMethod(NSSegmentedCell.class, @selector(drawWithFrame:inView:)));
    IMP originalPopup = method_getImplementation(class_getInstanceMethod(NSPopUpButtonCell.class, @selector(drawWithFrame:inView:)));
    NSData *baseline = PaintTabs(window.contentView);
    NSData *popupBaseline = PaintPopup(window.contentView);
    AXBLayoutInitialize();
    IMP observed = method_getImplementation(class_getInstanceMethod(NSSegmentedCell.class, @selector(drawWithFrame:inView:)));
    NSData *candidate = PaintTabs(window.contentView);
    Check([baseline isEqual:candidate], "tab observation preserves every rendered pixel");
    Check([TabLayout(window)[@"error"] isEqual:@"inactiveLayoutWindow"], "painting does not register an inactive native window");
    AXBLayoutObserve(window);
    NSDictionary *layout = TabLayout(window);
    Check([layout[@"ok"] boolValue] && [layout[@"segments"] count] == 3, "first paint survives later bridge registration");
    Check([layout[@"segments"][0][@"selected"] boolValue] && ![layout[@"segments"][1][@"selected"] boolValue], "captured native state preserves actual selection");
    Check([layout[@"segments"][1][@"frame"][2] doubleValue] > [layout[@"segments"][0][@"frame"][2] doubleValue], "captured native frames preserve unequal widths");
    NSSegmentedCell *reused = TabCell();
    PaintCell(window.contentView, reused);
    NSUInteger beforeReuse = [TabLayout(window)[@"serial"] unsignedIntegerValue];
    // NSActionCell can remember the canvas it last drew in. That canvas is
    // not an owning NSControl and must not suppress the next capture.
    reused.controlView = window.contentView;
    [reused setSelected:YES forSegment:2];
    PaintCell(window.contentView, reused);
    layout = TabLayout(window);
    Check([layout[@"serial"] unsignedIntegerValue] > beforeReuse && [layout[@"segments"][2][@"selected"] boolValue], "reused canvas cells publish their actual later paint");
    NSUInteger beforeQueued = [layout[@"serial"] unsignedIntegerValue];
    [reused setSelected:YES forSegment:1]; PaintCell(window.contentView, reused);
    [reused setSelected:YES forSegment:2]; PaintCell(window.contentView, reused);
    layout = TabLayout(window);
    Check([layout[@"serial"] unsignedIntegerValue] == beforeQueued+1 && [layout[@"segments"][2][@"selected"] boolValue], "queued paints at one anchor keep only the latest actual state");
    NSPopUpButtonCell *manyPopups = [[NSPopUpButtonCell alloc] initTextCell:@"" pullsDown:NO];
    [manyPopups addItemsWithTitles:@[@"Grid choice"]];
    for (NSInteger i = 0; i < 600; ++i) PaintCell(window.contentView, manyPopups, 30+i);
    Check([TabLayout(window)[@"kind"] isEqual:@"tabs"], "popup paint traffic cannot evict a tab strip's geometry");
    NSString *firstOwner = @"{\"frame\":[20,20,180,24],\"count\":3,\"owner\":\"first\"}";
    NSString *secondOwner = @"{\"frame\":[20,20,180,24],\"count\":3,\"owner\":\"second\"}";
    Check([TabLayout(window, firstOwner)[@"ok"] boolValue], "first control claims its actual native layout");
    Check([TabLayout(window, secondOwner)[@"error"] isEqual:@"nativeTabLayoutPending"], "a new control cannot reuse the previous control's paint");
    PaintTabs(window.contentView);
    Check([TabLayout(window, secondOwner)[@"ok"] boolValue], "fresh painting allows the replacement control to claim its geometry");
    Check([TabLayout(window, firstOwner)[@"error"] isEqual:@"nativeTabLayoutPending"], "returning to an earlier control also requires its actual repaint");
    Check([popupBaseline isEqual:PaintPopup(window.contentView)], "popup observation preserves every rendered pixel");
    layout = TabLayout(window);
    Check([layout[@"ok"] boolValue] && [layout[@"kind"] isEqual:@"popup"] && [layout[@"label"] isEqual:@"Last"], "native popup painting replaces the prior segmented presentation");
    PaintTabs(window.contentView);
    Check([TabLayout(window)[@"kind"] isEqual:@"tabs"], "returning native tabs replace the popup layout");
    NSString *restartOwner = @"{\"frame\":[20,20,180,24],\"count\":3,\"owner\":\"beforeRestart\",\"signature\":\"sameLabels\"}";
    NSString *restartedOwner = @"{\"frame\":[20,20,180,24],\"count\":3,\"owner\":\"afterRestart\",\"signature\":\"sameLabels\"}";
    Check([TabLayout(window, restartOwner)[@"ok"] boolValue], "restart fixture claims its painted source");
    Check([TabLayout(window, @"{\"operation\":\"restart\"}")[@"ok"] boolValue], "active window can prepare an intentional registration restart");
    AXBLayoutForget(window);
    Check([TabLayout(window, restartedOwner)[@"error"] isEqual:@"inactiveLayoutWindow"], "prepared restart grants no access before the replacement registration");
    AXBLayoutObserve(window);
    Check([TabLayout(window, @"{\"frame\":[20,20,180,24],\"count\":3,\"owner\":\"changed\",\"signature\":\"newLabels\"}")[@"error"] isEqual:@"nativeTabLayoutPending"], "restart cannot reuse geometry for changed source labels");
    Check([TabLayout(window, @"{\"frame\":[10,20,200,24],\"count\":3,\"owner\":\"changedFrame\",\"signature\":\"sameLabels\"}")[@"error"] isEqual:@"nativeTabLayoutPending"], "restart cannot reuse geometry for changed dimensions at the same anchor");
    Check([TabLayout(window, restartedOwner)[@"ok"] boolValue], "intentional restart reuses unchanged painted geometry without forcing native redraw");
    Check([TabLayout(window, @"{\"frame\":[20,20,180,24],\"count\":3,\"owner\":\"afterRestart\",\"signature\":\"newLabels\"}")[@"error"] isEqual:@"nativeTabLayoutPending"], "source changes on the same owner wait for real painting");
    Check([TabLayout(window, restartOwner)[@"error"] isEqual:@"nativeTabLayoutPending"], "restart transfers a paint claim only once");
    for (NSString *request in @[@"[]", @"{\"frame\":[0,0,0,20],\"count\":3}", @"{\"frame\":[20,20,180,24],\"count\":3.5}", @"{\"frame\":[20,20,180],\"count\":3}",
        @"{\"frame\":[true,20,180,24],\"count\":3}", @"{\"frame\":[20,20,180,24],\"count\":true}"])
        Check([TabLayout(window, request)[@"error"] isEqual:@"invalidLayoutRequest"], "invalid native tab requests fail closed");
    Check([TabLayout(window, @"{\"frame\":[20,60,180,24],\"count\":3}")[@"error"] isEqual:@"nativeTabLayoutPending"], "unpainted geometry is not invented");
    AXBLayoutForget(window);
    Check([TabLayout(window)[@"error"] isEqual:@"inactiveLayoutWindow"], "detached window cannot retain a readable layout");
    AXBLayoutShutdown();
    Check(method_getImplementation(class_getInstanceMethod(NSSegmentedCell.class, @selector(drawWithFrame:inView:))) == original, "shutdown restores the original public drawing method");
    Check(method_getImplementation(class_getInstanceMethod(NSPopUpButtonCell.class, @selector(drawWithFrame:inView:))) == originalPopup, "shutdown restores native popup drawing too");
    AXBLayoutInitialize();
    Check(method_getImplementation(class_getInstanceMethod(NSSegmentedCell.class, @selector(drawWithFrame:inView:))) == observed, "database reopen reuses its drawing observer without stacking wrappers");
    AXBLayoutObserve(window);
    Check([TabLayout(window)[@"error"] isEqual:@"nativeTabLayoutPending"], "database reopen cannot inherit a previous layout");
    PaintTabs(window.contentView);
    Check([TabLayout(window)[@"ok"] boolValue], "new painting works after database reopen");
    NSDictionary *workerRead;
    std::thread reader([&] { @autoreleasepool { workerRead = TabLayout(window); } }); reader.join();
    Check([workerRead[@"error"] isEqual:@"notMainThread"], "worker layout reads reject without touching AppKit windows");
    AXBLayoutForget(window); AXBLayoutObserve(window);
    NSSegmentedControl *native = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(20, 20, 180, 24)];
    NSSegmentedCell *nativeCell = TabCell();
    native.cell = nativeCell; nativeCell.controlView = native;
    PaintCell(window.contentView, nativeCell);
    Check([TabLayout(window)[@"error"] isEqual:@"nativeTabLayoutPending"], "a real AppKit control keeps its native tree without a duplicate captured layout");
    NSView *replacedCanvas = [[NSView alloc] initWithFrame:window.contentView.bounds];
    [window.contentView addSubview:replacedCanvas];
    PaintTabs(replacedCanvas);
    Check([TabLayout(window)[@"ok"] boolValue], "paint belongs to its live canvas in the registered window");
    [replacedCanvas removeFromSuperview];
    Check([TabLayout(window)[@"error"] isEqual:@"nativeTabLayoutPending"], "a detached canvas cannot supply geometry to its replacement");
    // A second plugin can wrap our drawing observer and keep it after close.
    // Reopening must preserve both observers without collecting twice.
    Method draw = class_getInstanceMethod(NSSegmentedCell.class, @selector(drawWithFrame:inView:));
    Method popup = class_getInstanceMethod(NSPopUpButtonCell.class, @selector(drawWithFrame:inView:));
    IMP chained = method_getImplementation(draw), chainedPopup = method_getImplementation(popup);
    __block NSInteger laterDraws = 0, laterPopups = 0;
    IMP later = imp_implementationWithBlock(^(id cell, NSRect frame, NSView *view) {
        ++laterDraws; ((void (*)(id, SEL, NSRect, NSView *))chained)(cell, @selector(drawWithFrame:inView:), frame, view);
    });
    IMP laterPopup = imp_implementationWithBlock(^(id cell, NSRect frame, NSView *view) {
        ++laterPopups; ((void (*)(id, SEL, NSRect, NSView *))chainedPopup)(cell, @selector(drawWithFrame:inView:), frame, view);
    });
    method_setImplementation(draw, later); method_setImplementation(popup, laterPopup);
    AXBLayoutShutdown();
    Check(method_getImplementation(draw) == later && method_getImplementation(popup) == laterPopup, "closing preserves a later plugin's drawing observers");
    Check([baseline isEqual:PaintTabs(window.contentView)] && [popupBaseline isEqual:PaintPopup(window.contentView)], "inactive chained observers preserve native rendering");
    AXBLayoutInitialize(); AXBLayoutObserve(window);
    NSInteger priorDraws = laterDraws, priorPopups = laterPopups;
    PaintTabs(window.contentView); NSUInteger tabSerial = [TabLayout(window)[@"serial"] unsignedIntegerValue];
    PaintPopup(window.contentView); NSUInteger popupSerial = [TabLayout(window)[@"serial"] unsignedIntegerValue];
    Check(laterDraws == priorDraws+1 && laterPopups == priorPopups+1 && popupSerial == tabSerial+1, "reopen chains other observers once and captures each layout once");
    AXBLayoutShutdown();
    Check(method_getImplementation(draw) == later && method_getImplementation(popup) == laterPopup, "second shutdown preserves the other plugin too");
    method_setImplementation(draw, original); method_setImplementation(popup, originalPopup);
    imp_removeBlock(later); imp_removeBlock(laterPopup);
    [window close]; Pump();
}

static void TabSemanticsTest(void) {
    NSWindow *window = Window(@"AXB tab semantics");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9030);
    NSDictionary *group = @{@"id": @"tabs", @"role": @"tabgroup", @"label": @"Sections", @"value": @"", @"enabled": @YES,
        @"visible": @YES, @"frame": @[@10, @20, @300, @30]};
    NSDictionary *tab = @{@"id": @"first", @"parent": @"tabs", @"role": @"tab", @"label": @"First", @"value": @YES, @"enabled": @YES,
        @"visible": @YES, @"frame": @[@10, @20, @100, @30]};
    NSDictionary *snapshot = @{@"version": @1, @"revision": @1, @"label": @"Tab semantics", @"enabled": @YES, @"nodes": @[group, tab]};
    Check([Exchange(window, 9030, 1, session, snapshot)[@"ok"] boolValue], "native tab semantics snapshot accepted"); Pump();
    id tabs = Provider(window).accessibilityChildren.firstObject, child = [tabs accessibilityTabs][0];
    Check([[child accessibilityRole] isEqual:NSAccessibilityRadioButtonRole] && [[child accessibilitySubrole] isEqual:NSAccessibilityTabButtonSubrole], "tab uses Apple's radio role and tab-button subrole");
    Check([[tabs accessibilitySelectedChildren] isEqual:@[child]] && [tabs accessibilityValue] == child && [child accessibilityParent] == tabs, "selected tab and containment relationships agree");
    NSMutableDictionary *unselected = [tab mutableCopy]; unselected[@"value"] = @NO;
    NSMutableDictionary *updated = [snapshot mutableCopy]; updated[@"revision"] = @2; updated[@"nodes"] = @[group, unselected];
    Exchange(window, 9030, 1, session, updated); Pump();
    Check([child accessibilityPerformPress], "tab selection queues its original action");
    NSDictionary *action = Exchange(window, 9030, 1, session, updated)[@"action"];
    Exchange(window, 9030, 1, session, updated, @{@"id": action[@"id"], @"status": @"completed", @"message": @"dispatched"}); Pump();
    AXBWindowView *view = ((AXBNode *)child).owner;
    Check(view.actionFeedback != nil, "dispatch acknowledgement keeps tab feedback until selection is published");
    updated[@"revision"] = @3; updated[@"nodes"] = @[group, tab];
    Exchange(window, 9030, 1, session, updated); Pump();
    Check(view.actionFeedback == nil, "published selection consumes exact tab feedback once");
    Exchange(window, 9030, 1, session, updated); Pump();
    Check(view.actionFeedback == nil, "receipt replay does not repeat completed tab feedback");
    updated[@"revision"] = @4; updated[@"nodes"] = @[group, unselected];
    Exchange(window, 9030, 1, session, updated); Pump();
    Check([child accessibilityPerformPress], "vetoed selection can be requested without changing its native value");
    action = Exchange(window, 9030, 1, session, updated)[@"action"];
    Exchange(window, 9030, 1, session, updated, @{@"id": action[@"id"], @"status": @"completed", @"message": @"dispatched"}); Pump();
    NSMutableDictionary *expired = [view.actionFeedback mutableCopy]; expired[@"deadline"] = @0; view.actionFeedback = expired;
    Exchange(window, 9030, 1, session, updated); Pump();
    Check(view.actionFeedback == nil && ![[child accessibilityValue] boolValue], "unchanged tab selection expires without inventing a selected value");
    [window close]; Pump();
}

// A process starts dormant, wakes when a client reads a window's contents, and not when one
// reads only the window, as window managers do. Off never wakes.
// A project's folder with these forms: "Forms/Name" or "TableForms/1/Name".
static NSString *ProjectWithForms(NSDictionary<NSString *, NSDictionary *> *forms) {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    for (NSString *key in forms) {
        NSString *folder = [NSString stringWithFormat:@"%@/Project/Sources/%@", root, key];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        [[NSJSONSerialization dataWithJSONObject:forms[key] options:0 error:nil] writeToFile:[folder stringByAppendingPathComponent:@"form.4DForm"] atomically:YES];
    }
    return [root stringByAppendingPathComponent:@"Project/Test.4DProject"];
}

// 4D's records of a form, as far as focus needs them: its pages, the objects on each and the form
// a subform shows.
struct AXBTestEntry { struct AXBTestEntry **next; void *object; uint8_t kind; char reserved[23]; struct AXBTestName *name; };
static void *TestRecord(void *form, NSArray *entries, void **shown, struct AXBTestEntry ***handles) {
    char *pages = (char *)calloc(1, 0x200);
    char **held = (char **)calloc(1, sizeof *held); *held = pages;
    *(char ***)((char *)form + 0xa8) = held;
    struct AXBTestEntry **next = NULL;
    for (NSInteger i = (NSInteger)entries.count - 1; i >= 0; i--) {
        struct AXBTestEntry *entry = (struct AXBTestEntry *)calloc(1, sizeof *entry);
        NSString *text = entries[(NSUInteger)i];
        unichar *characters = (unichar *)calloc(text.length + 1, sizeof(unichar)); [text getCharacters:characters range:NSMakeRange(0, text.length)];
        struct AXBTestName *name = (struct AXBTestName *)calloc(1, sizeof *name); name->characters = characters; name->length = (int32_t)text.length;
        char *object = (char *)calloc(1, 0x400);
        entry->name = name; entry->object = object; entry->next = next; entry->kind = shown[i] ? 0x0b : 0;
        if (shown[i]) *(void **)(object + 0x2a0) = shown[i];
        next = (struct AXBTestEntry **)calloc(1, sizeof *next); *next = entry;
        handles[i] = next;
    }
    *(struct AXBTestEntry ***)(pages + 0x90) = next;
    return form;
}

// Two subforms show the same form, so the field with the focus is not told by its name.
static void LightFocusTest(NSWindow *window, NSView *view) {
    if (!window.isKeyWindow) { printf("SKIP: focus in subforms (the test window is not key)\n"); return; }
    struct AXBTestEntry **ones[1], **twos[1], **roots[2];
    void *none[1] = {NULL}, *one = calloc(1, 0x200), *two = calloc(1, 0x200);
    TestRecord(one, @[@"line"], none, ones); TestRecord(two, @[@"line"], none, twos);
    // The record the view keeps, and its form further in, at an offset its table gives.
    char *kept = (char *)calloc(1, 0x600);
    int64_t *table = (int64_t *)calloc(8, sizeof *table); table[1] = 0x360;
    *(int64_t **)kept = table + 4;
    void *shown[2] = {one, two};
    TestRecord(kept + 0x360, @[@"part", @"partTwo"], shown, roots);
    XMacNSView_saisierec *saisie = [[XMacNSView_saisierec alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
    saisie.record = (struct AXBTestRecord *)kept;
    [window.contentView addSubview:saisie];
    AXBTestTextClient *client = [[AXBTestTextClient alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
    [window.contentView addSubview:client]; [window makeFirstResponder:client];
    unsigned int version = AXBHostVersion();
    auto focused = [&](struct AXBTestEntry **handle) { *(struct AXBTestEntry ***)(kept + 0x260) = handle; usleep(30000); return (id)AXBLightFocusedElement(); };

    AXBHooksConfigure(0x2008);
    id first = focused(ones[0]);
    Check([[first accessibilityIdentifier] isEqual:@"axb/customer.main/part/line"] && [[first accessibilityValue] isEqual:@"Hopper"], "of two fields with one name, 4D's record tells which has the focus");
    id other = focused(twos[0]);
    Check([[other accessibilityIdentifier] isEqual:@"axb/customer.main/partTwo/line"] && [[other accessibilityValue] isEqual:@""], "moving to the same field of the other subform is a change of focus, also when it is empty");
    Check([[focused(ones[0]) accessibilityIdentifier] isEqual:@"axb/customer.main/part/line"], "and so is moving back");
    Check(focused(roots[0]) == nil, "a subform with the focus, none of its fields open, is not given as the focused element");

    // Another version of 4D: only the caret tells.
    AXBHooksConfigure(0x2100);
    NSRect (^line)(CGFloat) = ^NSRect(CGFloat x) { return [window convertRectToScreen:[view convertRect:NSMakeRect(x, NSHeight(view.bounds) - 200 - 5 - 18 - 3, 1, 24) toView:nil]]; };
    client.caret = line(150 + 60);
    Check([[focused(twos[0]) accessibilityIdentifier] isEqual:@"axb/customer.main/partTwo/line"], "without the record, a caret taller than its field tells which has the focus");
    client.caret = line(20 + 60);
    Check([[focused(ones[0]) accessibilityIdentifier] isEqual:@"axb/customer.main/part/line"], "in either subform");
    client.caret = NSMakeRect(0, 0, 1, 1);
    Check(focused(ones[0]) == nil, "and a caret in neither gives no answer, not a guess");
    AXBHooksConfigure(version);
    [client removeFromSuperview]; [saisie removeFromSuperview];
}

// A list whose first column has no title, drawn with a given set of lines between its titles.
static void LightColumnsTest(NSView *(^show)(NSWindow *), CGFloat height) {
    NSWindow *window = Window(@"AXB light columns");
    NSView *view = show(window);
    CALayer *context = view.layer.sublayers.lastObject;
    MessageLayer(context, @"cardsTitle", NSMakeRect(20, height - 27, 60, 17), @[@"Cards"]);
    CALayer *rows = MessageLayer(context, @"cardRows", NSMakeRect(15, height - 40 - 96 - 5, 310, 106), nil);
    auto draw = [&](NSArray<NSNumber *> *lines, NSArray<NSArray *> *titles) {
        CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
        CGContextRef paint = CGBitmapContextCreate(NULL, 310, 106, 8, 0, gray, kCGImageAlphaNone);
        CGContextSetGrayFillColor(paint, 0.95, 1); CGContextFillRect(paint, CGRectMake(0, 0, 310, 106));
        CGContextSetGrayFillColor(paint, 0.6, 1);
        for (NSNumber *x in lines) CGContextFillRect(paint, CGRectMake(x.doubleValue, 0, 1, 106));
        CGImageRef image = CGBitmapContextCreateImage(paint);
        rows.contents = (__bridge id)image;
        CGImageRelease(image); CGContextRelease(paint); CGColorSpaceRelease(gray);
        NSMutableArray *texts = [NSMutableArray new], *origins = [NSMutableArray new];
        NSMutableDictionary *boxes = [NSMutableDictionary new];
        for (NSArray *title in titles) {
            boxes[@(texts.count)] = [NSValue valueWithRect:NSMakeRect([title[1] doubleValue], 6, 30, 14)];
            [texts addObject:title[0]]; [origins addObject:[NSValue valueWithPoint:NSMakePoint([title[1] doubleValue], 13)]];
        }
        for (int row = 0; row < 3; row++) { [texts addObject:@"Ada"]; [origins addObject:[NSValue valueWithPoint:NSMakePoint(40, 36 + 20 * row)]]; }
        AXBDrawnTextRecordForTesting(rows, texts);
        AXBDrawnTextRecordOriginsForTesting(rows, origins);
        AXBDrawnTextRecordThemedBoxesForTesting(rows, boxes);
    };
    // The column named at a point of the second row; empty when only the list answers.
    NSString *(^column)(CGFloat) = ^NSString *(CGFloat x) {
        NSString *found = [AXBLightElementAtPoint([window convertPointToScreen:[view convertPoint:NSMakePoint(15 + x, height - 35 - 52) toView:nil]]) accessibilityIdentifier];
        return [found containsString:@"/cell/"] || [found containsString:@"/visible/"] ? found.lastPathComponent : @"";
    };
    NSArray *titles = @[@[@"Holder", @50], @[@"Kind", @130], @[@"Bank", @190]];
    unsigned int version = AXBHostVersion();
    AXBHooksConfigure(0x2100);
    draw(@[@31, @121, @181, @241], titles);
    Check([column(15) isEqual:@"gap"] && [column(60) isEqual:@"holder"] && [column(150) isEqual:@"kind"], "without 4D's record, columns drawn as they are defined are named");
    draw(@[@121, @181, @241], titles);
    Check(!column(15).length && !column(60).length && !column(150).length, "a line that was not found leaves every column unnamed, rather than one taken for its neighbour");
    draw(@[@31, @91, @181, @241], titles);
    Check(!column(60).length && !column(150).length, "as many lines in other places name none either");

    // The same list with 4D's record of its columns.
    struct AXBTestEntry **entries[1];
    void *none[1] = {NULL};
    char *kept = (char *)calloc(1, 0x600);
    int64_t *table = (int64_t *)calloc(8, sizeof *table); table[1] = 0x360;
    *(int64_t **)kept = table + 4;
    TestRecord(kept + 0x360, @[@"cardRows"], none, entries);
    char *object = (char *)(*entries[0])->object, *grid = (char *)calloc(1, 0x300), *node = (char *)calloc(1, 0x40), *pane = (char *)calloc(1, 0x400), *frame = (char *)calloc(1, 0x300);
    *(char **)(object + 0x240) = grid; *(char **)(grid + 0x230) = node; *(char **)(node + 0x18) = pane; *(char **)(pane + 0x2b8) = frame;
    *(uint16_t *)(pane + 0x3ae) = 1; *(uint16_t *)(pane + 0x3b0) = 1;
    *(double *)(frame + 0x90) = 17;
    auto record = [&](NSArray<NSArray *> *columns) {
        char **list = (char **)calloc(columns.count, sizeof *list);
        for (NSUInteger i = 0; i < columns.count; i++) {
            NSString *name = columns[i][0];
            unichar *characters = (unichar *)calloc(name.length + 1, sizeof(unichar)); [name getCharacters:characters range:NSMakeRange(0, name.length)];
            list[i] = (char *)calloc(1, 0x100);
            *(int16_t *)(list[i] + 0xc) = [columns[i][1] shortValue]; *(uint8_t *)(list[i] + 0x14) = [columns[i][2] boolValue];
            *(unichar **)(list[i] + 0x78) = characters; *(int32_t *)(list[i] + 0x80) = (int32_t)name.length;
        }
        *(char ***)(grid + 0x268) = list; *(char ***)(grid + 0x270) = list + columns.count;
        usleep(30000);
    };
    XMacNSView_saisierec *saisie = [[XMacNSView_saisierec alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
    saisie.record = (struct AXBTestRecord *)kept;
    [window.contentView addSubview:saisie];
    AXBHooksConfigure(0x2008);
    draw(@[@121, @181, @241], titles);
    record(@[@[@"gap", @25, @YES], @[@"holder", @90, @YES], @[@"kind", @60, @YES], @[@"bank", @60, @YES], @[@"", @0, @NO]]);
    Check([column(15) isEqual:@"gap"] && [column(60) isEqual:@"holder"] && [column(150) isEqual:@"kind"], "4D's record names every column, also where a line was not found");
    // The columns' edges are 25 and 115 points in from the list's own, which is 5 into its layer.
    Check([column(29) isEqual:@"gap"] && !column(30).length && [column(31) isEqual:@"holder"] && [column(119) isEqual:@"holder"] && !column(120).length && [column(121) isEqual:@"kind"],
          "a column is named up to its edges, and on an edge neither is");
    // What a point of the second column answers with, down from the list's titles.
    NSString *(^place)(CGFloat) = ^NSString *(CGFloat y) {
        NSString *found = [AXBLightElementAtPoint([window convertPointToScreen:[view convertPoint:NSMakePoint(15 + 60, height - 35 - 5 - y) toView:nil]]) accessibilityIdentifier];
        NSArray *parts = [found componentsSeparatedByString:@"/"];
        return [found containsString:@"/header/"] ? @"header" : [found containsString:@"/cell/"] ? parts[parts.count - 2] : @"";
    };
    Check([place(15) isEqual:@"header"] && !place(17).length && [place(19) isEqual:@"1"], "between the titles and the first row, neither is named");
    Check([place(35) isEqual:@"1"] && !place(37).length && [place(39) isEqual:@"2"], "nor is either row on the edge between two");
    record(@[@[@"gap", @25, @NO], @[@"kind", @60, @YES], @[@"holder", @140, @YES], @[@"bank", @60, @YES]]);
    draw(@[@66, @206, @266], @[@[@"Kind", @10], @[@"Holder", @100], @[@"Bank", @215]]);
    Check([column(15) isEqual:@"kind"] && [column(150) isEqual:@"holder"] && [column(230) isEqual:@"bank"], "a column hidden, moved or resized since is named as it is now");
    *(double *)(frame + 0x228) = 60;
    draw(@[@146, @206], @[@[@"Holder", @40], @[@"Bank", @155]]);
    usleep(30000);
    Check([column(15) isEqual:@"holder"] && [column(170) isEqual:@"bank"], "so is one scrolled sideways");
    *(double *)(frame + 0x88) = 60;
    usleep(30000);
    Check(!column(15).length && !column(170).length, "beside columns that do not scroll, none is named");
    *(double *)(frame + 0x228) = 0; *(double *)(frame + 0x88) = 0;
    draw(@[@31, @121, @181, @241], titles);
    usleep(30000);
    Check(!column(15).length && !column(60).length && !column(150).length, "where the drawn titles do not agree with the record, none is named");
    AXBHooksConfigure(version);
    [saisie removeFromSuperview];
    [window close];
}

static void LightAnswersTest(void) {
    AXBActivationSetActiveForTesting(NO);
    auto object = [](NSString *type, CGFloat left, CGFloat top, CGFloat width, CGFloat height, NSDictionary *more) {
        NSMutableDictionary *info = [@{@"type": type, @"left": @(left), @"top": @(top), @"width": @(width), @"height": @(height)} mutableCopy];
        [info addEntriesFromDictionary:more ?: @{}];
        return info;
    };
    NSDictionary *objects = @{
        @"back": object(@"rectangle", 0, 0, 400, 300, nil),
        @"labelName": object(@"text", 20, 50, 60, 17, @{@"text": @"Name:"}),
        @"inputName": object(@"input", 90, 50, 200, 18, @{@"placeholder": @"Full name"}),
        @"PasswordFld": object(@"input", 90, 80, 200, 18, nil),
        @"Code": object(@"input", 90, 110, 200, 18, nil),
        @"Button1": object(@"button", 20, 150, 24, 24, nil),
        @"btnEscape": object(@"button", 60, 150, 24, 24, @{@"display": @NO}),
        @"btn/Odd": object(@"button", 100, 150, 24, 24, @{@"axb": @{@"label": @"Odd one", @"automationKey": @"odd"}}),
        @"part": object(@"subform", 20, 200, 110, 40, @{@"detailForm": @"Part", @"axb": @{@"automationKey": @"part_key"}}),
        @"partTwo": object(@"subform", 150, 200, 110, 40, @{@"detailForm": @"Part"})};
    NSDictionary *form = @{@"axb": @{@"automationKey": @"customer.main"}, @"pages": @[@{@"objects": objects}]};
    NSDictionary *part = @{@"pages": @[@{@"objects": @{@"btnGo": object(@"button", 5, 5, 40, 24, @{@"text": @"Go"}), @"line": object(@"input", 50, 5, 50, 18, nil)}}]};
    NSDictionary *order = @{@"pages": @[@{@"objects": @{@"orderTitle": object(@"text", 20, 10, 60, 17, @{@"text": @"Order"}), @"lines": object(@"listbox", 20, 40, 300, 96, @{@"headerHeight": @"1em", @"columns": @[
        @{@"name": @"item", @"header": @{@"text": @"Item"}, @"width": @160}, @{@"name": @"ship", @"header": @{@"text": @"Ship"}, @"width": @60, @"controlType": @"checkbox", @"dataSourceTypeHint": @"boolean"},
        @{@"name": @"count", @"header": @{@"text": @"Count"}, @"width": @60}]})}}]};
    NSDictionary *cards = @{@"pages": @[@{@"objects": @{@"cardsTitle": object(@"text", 20, 10, 60, 17, @{@"text": @"Cards"}), @"cardRows": object(@"listbox", 20, 40, 300, 96, @{@"headerHeight": @"17px", @"columns": @[
        @{@"name": @"gap", @"width": @25}, @{@"name": @"holder", @"header": @{@"text": @"Holder"}, @"width": @90}, @{@"name": @"kind", @"header": @{@"text": @"Kind"}, @"width": @60}, @{@"name": @"bank", @"header": @{@"text": @"Bank"}, @"width": @60}]})}}]};
    // Forms with the same objects: two differ in a list's columns, the third in where it puts the list.
    auto pair = [&](CGFloat top, NSArray<NSString *> *titles, NSString *label) {
        NSMutableArray *columns = [NSMutableArray new];
        for (NSString *title in titles) [columns addObject:@{@"name": title.lowercaseString, @"header": @{@"text": title}, @"width": @100}];
        return @{@"pages": @[@{@"objects": @{@"pairText": object(@"input", 20, 20, 100, 17, @{@"axb": @{@"label": label}}), @"pairRows": object(@"listbox", 20, top, 300, 96, @{@"columns": columns})}}]};
    };
    // Two forms only their names tell apart.
    NSDictionary *twin = @{@"pages": @[@{@"objects": @{@"a": object(@"button", 10, 10, 50, 20, nil), @"b": object(@"button", 70, 10, 50, 20, nil), @"c": object(@"button", 130, 10, 50, 20, nil)}}]};
    NSString *project = ProjectWithForms(@{@"Forms/Customer": form, @"Forms/Part": part, @"Forms/Order": order, @"Forms/Cards": cards, @"Forms/PairShort": pair(60, @[@"Item"], @"Notes"), @"Forms/PairLong": pair(60, @[@"Item", @"Ship"], @"Password"), @"Forms/PairLow": pair(90, @[@"Item"], @"Notes"), @"Forms/TwinOne": twin, @"TableForms/1/TwinTwo": twin});
    AXBFormCatalogSetProjectForTesting(project);
    AXBLightLoadIndexForTesting();

    NSView *(^show)(NSWindow *) = ^NSView *(NSWindow *window) {
        [window setContentSize:NSMakeSize(400, 300)];
        [NSApp activateIgnoringOtherApps:YES]; window.level = NSStatusWindowLevel; [window makeKeyAndOrderFront:nil]; Pump();
        NSView *view = [[NSView alloc] initWithFrame:window.contentView.bounds];
        view.wantsLayer = YES;
        [window.contentView addSubview:view];
        CALayer *context = [CALayer layer]; context.name = @"formContext"; context.frame = view.layer.bounds;
        [view.layer addSublayer:context];
        return view;
    };
    NSWindow *window = Window(@"AXB light answers");
    NSView *view = show(window);
    CALayer *context = view.layer.sublayers.lastObject;
    CGFloat height = NSHeight(view.bounds);
    auto plain = [&](NSString *name, CGFloat x, CGFloat top, CGFloat w, CGFloat h, NSArray *texts) { return MessageLayer(context, name, NSMakeRect(x, height - top - h, w, h), texts); };
    auto field = [&](NSString *name, CGFloat x, CGFloat top, NSArray *texts) { return MessageLayer(context, name, NSMakeRect(x - 10, height - top - 18 - 23, 233, 51), texts); };
    plain(@"back", 0, 0, 400, 300, nil);
    plain(@"labelName", 20, 50, 60, 17, @[@"Name:"]);
    CALayer *name = field(@"inputName", 90, 50, @[@"Ada"]);
    field(@"PasswordFld", 90, 80, @[@"Password"]);
    CALayer *code = field(@"Code", 90, 110, @[@"1234"]);
    plain(@"Button1", 20, 150, 24, 24, nil);
    plain(@"btnEscape", 60, 150, 24, 24, nil);
    plain(@"btn/Odd", 100, 150, 24, 24, nil);
    CALayer *subform = plain(@"part", 20, 200, 110, 40, nil);
    CALayer *inner = [CALayer layer]; inner.name = @"formContext"; inner.frame = subform.bounds; [subform addSublayer:inner];
    MessageLayer(inner, @"btnGo", NSMakeRect(5, 40 - 5 - 24, 40, 24), @[@"Go"]);
    CALayer *second = plain(@"partTwo", 150, 200, 110, 40, nil);
    CALayer *secondInner = [CALayer layer]; secondInner.name = @"formContext"; secondInner.frame = second.bounds; [second addSublayer:secondInner];
    MessageLayer(secondInner, @"btnGo", NSMakeRect(5, 40 - 5 - 24, 40, 24), @[@"Go"]);
    MessageLayer(inner, @"line", NSMakeRect(40, 40 - 5 - 18 - 23, 83, 51), @[@"Hopper"]);
    MessageLayer(secondInner, @"line", NSMakeRect(40, 40 - 5 - 18 - 23, 83, 51), nil);
    id (^at)(CGFloat, CGFloat) = ^id(CGFloat x, CGFloat top) { return AXBLightElementAtPoint([window convertPointToScreen:[view convertPoint:NSMakePoint(x, height - top) toView:nil]]); };

    id input = at(150, 58);
    Check([[input accessibilityIdentifier] isEqual:@"axb/customer.main/inputName"] && [[input accessibilityRole] isEqual:NSAccessibilityTextFieldRole] &&
          [[input accessibilityLabel] isEqual:@"Name"] && [[input accessibilityValue] isEqual:@"Ada"], "a point on a field answers with its identifier, caption and drawn text");
    NSRect expected = [window convertRectToScreen:[view convertRect:NSMakeRect(90, height - 50 - 18, 200, 18) toView:nil]];
    Check(fabs(NSMinX([input accessibilityFrame]) - NSMinX(expected)) < 1 && fabs(NSMinY([input accessibilityFrame]) - NSMinY(expected)) < 1, "its frame is the object's own");
    Check(at(150, 58) == input, "the same object answers with the same element");
    Check([[at(30, 160) accessibilityIdentifier] isEqual:@"axb/customer.main/Button1"] && [[at(30, 160) accessibilityRole] isEqual:NSAccessibilityButtonRole],
          "a button nothing names still answers with its object's identifier");
    Check([[at(70, 160) accessibilityIdentifier] isEqual:@"axb/customer.main/btnEscape"], "so does a button that draws nothing");
    Check([[at(110, 160) accessibilityIdentifier] isEqual:@"axb/customer.main/odd"] && [[at(110, 160) accessibilityLabel] isEqual:@"Odd one"], "an object's automation key and stored label are used");
    Check([[at(40, 215) accessibilityIdentifier] isEqual:@"axb/customer.main/part/btnGo"] && [[at(40, 215) accessibilityLabel] isEqual:@"Go"], "an object in a subform is found through it, under the subform's object name");
    Check(at(350, 280) == nil, "an empty background has no answer");
    Check(AXBLightElementAtPoint(NSMakePoint(NSMidX(window.frame), NSMaxY(window.frame) - 5)) == nil, "nor has the title bar");
    id secret = at(150, 88);
    Check([[secret accessibilitySubrole] isEqual:NSAccessibilitySecureTextFieldSubrole] && [secret accessibilityValue] == nil, "a field named for a password is secure and has no value");
    id pin = at(150, 118);
    Check([[pin accessibilityValue] isEqual:@"1234"], "an ordinary field has its value");
    AXBDrawnTextRecordForTesting(code, @[@"****"]);
    Check([[at(150, 118) accessibilitySubrole] isEqual:NSAccessibilitySecureTextFieldSubrole] && [pin accessibilityValue] == nil, "a field that draws a password's marks becomes secure");
    AXBDrawnTextRecordForTesting(code, @[@"1234"]);
    Check([at(150, 118) accessibilityValue] == nil, "and stays so when it draws text again");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    id button = at(30, 160);
    Check(![[button accessibilityAttributeNames] containsObject:NSAccessibilityEnabledAttribute] && [button accessibilityAttributeValue:NSAccessibilityEnabledAttribute] == nil,
          "an enabled state that is not known is left out");
#pragma clang diagnostic pop
    for (id element in @[input, secret, button])
        Check([element accessibilityWindow] == nil && [element accessibilityTopLevelUIElement] == nil && [element accessibilityParent] == NSApp && [[element accessibilityChildren] count] == 0,
              "an answer leads to no window");
    Check(![input isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] && ![button isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)], "an answer only describes");
    AXBDrawnTextRecordForTesting(name, @[@"Grace"]);
    usleep(30000);
    Check([[input accessibilityValue] isEqual:@"Grace"], "an element held reads what is drawn now");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Check([[input accessibilityAttributeValue:@"AXBValueComplete"] isEqual:@NO], "a value known only from its drawing is not claimed whole");
#pragma clang diagnostic pop
    LightFocusTest(window, view);
    [window orderOut:nil]; Pump();
    usleep(30000);
    Check([[input accessibilityIdentifier] isEqual:@"axb/customer.main/inputName"] && [[input accessibilityValue] isEqual:@"Grace"], "an element held keeps its last facts once its window is gone");
    Check(!AXBActivationIsActive(), "none of these questions wakes the process");
    [window close];

    // Each of the forms with the same objects is told by its own columns or places, whichever came first.
    __block int pairs = 0;
    NSArray<id> *(^showPair)(CGFloat, NSArray<NSString *> *) = ^NSArray<id> *(CGFloat top, NSArray<NSString *> *titles) {
        NSWindow *pairWindow = Window([NSString stringWithFormat:@"AXB light pair %d", ++pairs]);
        NSView *pairView = show(pairWindow);
        CALayer *pairContext = pairView.layer.sublayers.lastObject;
        MessageLayer(pairContext, @"pairText", NSMakeRect(10, height - 20 - 17 - 23, 133, 50), @[@"text"]);
        CALayer *rows = MessageLayer(pairContext, @"pairRows", NSMakeRect(15, height - top - 96 - 5, 310, 106), [titles arrayByAddingObject:@"Pen"]);
        NSMutableArray *at = [NSMutableArray new];
        NSMutableDictionary *boxes = [NSMutableDictionary new];
        for (NSUInteger i = 0; i < titles.count; i++) {
            [at addObject:[NSValue valueWithPoint:NSMakePoint(8 + 100 * i, 16)]];
            boxes[@(i)] = [NSValue valueWithRect:NSMakeRect(8 + 100 * i, 7, 80, 18)];
        }
        [at addObject:[NSValue valueWithPoint:NSMakePoint(8, 42)]];
        AXBDrawnTextRecordOriginsForTesting(rows, at);
        AXBDrawnTextRecordThemedBoxesForTesting(rows, boxes);
        id (^point)(CGFloat, CGFloat) = ^id(CGFloat x, CGFloat y) { return AXBLightElementAtPoint([pairWindow convertPointToScreen:[pairView convertPoint:NSMakePoint(x, height - y) toView:nil]]) ?: NSNull.null; };
        NSArray *found = @[[point(150, top + 11) accessibilityIdentifier] ?: @"", [point(60, 28) accessibilitySubrole] ?: @""];
        [pairWindow close];
        return found;
    };
    NSArray *shorter = showPair(60, @[@"Item"]), *longer = showPair(60, @[@"Item", @"Ship"]), *lower = showPair(90, @[@"Item"]), *unknown = showPair(60, @[]);
    Check([shorter[0] hasPrefix:@"axb/PairShort/pairRows"] && [longer[0] isEqual:@"axb/PairLong/pairRows/header/ship"], "of forms with the same objects, the one whose columns the list draws is used");
    Check([lower[0] hasPrefix:@"axb/PairLow/pairRows"], "and the one that puts them where they are, also after another of them was shown");
    Check([unknown[0] hasPrefix:@"axb/form/pairRows"] && [unknown[1] isEqual:NSAccessibilitySecureTextFieldSubrole] && ![shorter[1] length], "where nothing tells them apart, neither is named, and a field that either protects is secure");

    LightColumnsTest(show, height);
    // A list box's tick boxes, as 4D draws them.
    NSWindow *orderWindow = Window(@"AXB light ticks");
    NSView *orderView = show(orderWindow);
    CALayer *orderContext = orderView.layer.sublayers.lastObject;
    MessageLayer(orderContext, @"orderTitle", NSMakeRect(20, height - 27, 60, 17), @[@"Order"]);
    CALayer *lines = MessageLayer(orderContext, @"lines", NSMakeRect(15, height - 40 - 96 - 5, 310, 106), @[@"Item", @"Ship", @"Count", @"Pen", @"1", @"Ink", @"1", @"Pad", @"1"]);
    NSMutableArray *origins = [NSMutableArray new];
    for (NSArray *at in @[@[@8, @21], @[@170, @21], @[@230, @21], @[@8, @42], @[@230, @42], @[@8, @62], @[@230, @62], @[@8, @82], @[@230, @82]])
        [origins addObject:[NSValue valueWithPoint:NSMakePoint([at[0] doubleValue], [at[1] doubleValue])]];
    AXBDrawnTextRecordOriginsForTesting(lines, origins);
    AXBDrawnTextRecordThemedForTesting(lines, [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 3)]);
    auto tick = [](CGFloat x, NSUInteger row, NSInteger state, BOOL enabled) { return @{@"area": [NSValue valueWithRect:NSMakeRect(x, 28 + 20 * row, 18, 18)], @"state": @(state), @"enabled": @(enabled)}; };
    AXBDrawnTicksRecordForTesting(lines, @[tick(187, 0, 0, YES), tick(187, 1, 1, YES), tick(187, 2, 2, NO)]);
    id (^cell)(CGFloat, NSUInteger) = ^id(CGFloat x, NSUInteger row) { return AXBLightElementAtPoint([orderWindow convertPointToScreen:[orderView convertPoint:NSMakePoint(15 + x, height - 35 - 37 - 20 * row) toView:nil]]); };
    id off = cell(196, 0), on = cell(196, 1), mixed = cell(196, 2);
    Check([[off accessibilityRole] isEqual:NSAccessibilityCheckBoxRole] && [[off accessibilityIdentifier] hasSuffix:@"/lines/visible/1/ship/checkbox"] && [[off accessibilityLabel] isEqual:@"Ship"],
          "a tick box in a list is a checkbox named by its column, in its cell");
    Check([[off accessibilityValue] isEqual:@0] && [[on accessibilityValue] isEqual:@1] && [[mixed accessibilityValue] isEqual:@2], "its value is what 4D drew: 0, 1, or 2 for mixed");
    id text = cell(240, 1);
    Check([[text accessibilityRole] isEqual:NSAccessibilityCellRole] && [[text accessibilityValue] isEqual:@"1"], "a cell whose text is 1 is not a tick box");
    Check([[text accessibilityIdentifier] hasSuffix:@"/lines/visible/2/count"], "rows are counted from below titles whose height is given in lines of text");
    AXBDrawnTicksRecordForTesting(lines, @[tick(187, 0, 1, YES), tick(187, 1, 1, YES)]);
    usleep(30000);
    Check([[off accessibilityValue] isEqual:@1], "an element held reads the state drawn now");
    Check([[mixed accessibilityRole] isEqual:NSAccessibilityCheckBoxRole] && [mixed accessibilityValue] == nil && [cell(196, 2) accessibilityValue] == nil, "a tick box that is not drawn has no value, not 0");
    AXBDrawnTicksRecordForTesting(lines, @[tick(172, 0, 1, YES), tick(195, 0, 0, YES)]);
    usleep(30000);
    Check([cell(196, 0) accessibilityValue] == nil, "nor does a cell where two are drawn");
    [orderWindow close];

    NSWindow *twinWindow = Window(@"AXB light twins");
    NSView *twinView = show(twinWindow);
    CALayer *twinContext = twinView.layer.sublayers.lastObject;
    for (NSArray *item in @[@[@"a", @10], @[@"b", @70], @[@"c", @130]]) MessageLayer(twinContext, item[0], NSMakeRect([item[1] doubleValue], height - 30, 50, 20), nil);
    id unnamed = AXBLightElementAtPoint([twinWindow convertPointToScreen:[twinView convertPoint:NSMakePoint(80, height - 20) toView:nil]]);
    Check([[unnamed accessibilityIdentifier] isEqual:@"axb/form/b"], "a form that cannot be told from another is not named");
    [twinWindow close];

    NSWindow *alert = Window(@"AXB light message");
    NSView *alertView = show(alert);
    CALayer *alertContext = alertView.layer.sublayers.lastObject;
    MessageLayer(alertContext, @"main", NSMakeRect(20, 100, 360, 40), @[@"Delete the selected order?"]);
    MessageLayer(alertContext, @"ok", NSMakeRect(300, 20, 80, 24), @[@"Delete"]);
    MessageLayer(alertContext, @"cancel", NSMakeRect(200, 20, 80, 24), @[@"Keep"]);
    id keep = AXBLightElementAtPoint([alert convertPointToScreen:[alertView convertPoint:NSMakePoint(240, 32) toView:nil]]);
    Check([[keep accessibilityIdentifier] isEqual:@"axb/message/cancel"] && [[keep accessibilityLabel] isEqual:@"Keep"] && [[keep accessibilityHelp] isEqual:@"Delete the selected order?"],
          "a message's button carries the message as its help");
    id focus = AXBLightFocusedElement();
    Check(!alert.isKeyWindow || ([[focus accessibilityIdentifier] isEqual:@"axb/message/ok"] && [[focus accessibilityHelp] isEqual:@"Delete the selected order?"]), "a message's focus is its default button");
    [alert close];
    [NSFileManager.defaultManager removeItemAtPath:[[project stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] error:nil];
    AXBFormCatalogShutdown();
    AXBActivationSetActiveForTesting(YES);
}

static void ActivationTest(void) {
    if ([NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.VoiceOver"].count || NSWorkspace.sharedWorkspace.switchControlEnabled) {
        printf("SKIP: activation (an assistive technology is on)\n");
        AXBActivationSetActiveForTesting(YES);
        return;
    }
    unsetenv("AXB_ACTIVATION");
    AXBActivationSetActiveForTesting(NO);
    __block int ran = 0;
    AXBWhenActive(^{ ran++; });
    AXBActivationInitialize();
    Check(!AXBActivationIsActive() && ran == 0, "a process starts dormant with nothing run");
    Check([AXBActivationDescription() isEqual:@"auto; dormant"], "dormant activation is described");
    NSWindow *window = Window(@"AXB activation");
    Pump();
    Check(AXBActivationSentinelCountForTesting() >= 1, "a dormant process watches its windows");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [window accessibilityAttributeValue:NSAccessibilityTitleAttribute];
    [window accessibilityAttributeValue:NSAccessibilityPositionAttribute];
    [window accessibilityAttributeValue:NSAccessibilitySizeAttribute];
    Pump();
    Check(!AXBActivationIsActive() && ran == 0, "reading a window's title and frame does not wake the process");
    // AppKit's own search for a pop-up menu's parent, as 4D opens one.
    SEL created = NSSelectorFromString(@"accessibilityPopUpMenuCreated:returningAccessibilityParent:");
    if ([window.contentView respondsToSelector:created]) {
        __unsafe_unretained id parent = nil;
        IMP open = [window.contentView methodForSelector:created];
        ((void (*)(id, SEL, id, void *))open)(window.contentView, created, [NSMenu new], &parent);
        Check(!AXBActivationIsActive(), "AppKit placing a pop-up menu does not wake the process");
    }
    [window accessibilityAttributeValue:NSAccessibilityChildrenAttribute];
#pragma clang diagnostic pop
    Check(AXBActivationIsActive(), "reading a window's contents wakes the process");
    Check(ran == 0, "activation does not run work inside the accessibility request");
    Pump();
    Check(ran == 1 && AXBActivationSentinelCountForTesting() == 0, "activation runs pending work once and removes the watchers");
    Check([AXBActivationDescription() isEqual:@"auto; active; accessibility client"], "active activation names its cause");
    AXBWhenActive(^{ ran++; });
    Check(ran == 2, "work registered while active runs at once");
    [window close];

    AXBActivationSetActiveForTesting(NO);
    setenv("AXB_ACTIVATION", "off", 1);
    AXBActivationInitialize();
    NSWindow *off = Window(@"AXB activation off");
    Pump();
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [off accessibilityAttributeValue:NSAccessibilityChildrenAttribute];
#pragma clang diagnostic pop
    AXBActivationNoteRequest();
    Pump();
    Check(!AXBActivationIsActive() && AXBActivationSentinelCountForTesting() == 0, "off never wakes and watches no window");
    Check([AXBActivationDescription() isEqual:@"off; dormant"], "off is described");
    [off close];

    setenv("AXB_ACTIVATION", "on", 1);
    AXBActivationInitialize();
    Check(AXBActivationIsActive() && [AXBActivationDescription() isEqual:@"on; active; configured"], "on starts active");
    unsetenv("AXB_ACTIVATION");

    // Changed objects are reported by name, from a count, while active.
    AXBActivationSetActiveForTesting(YES);
    uint64_t start = 0;
    (void)AXBObjectsChangedSince(UINT64_MAX, 10, &start);
    AXBNoteObjectChange(@"fieldName");
    AXBNoteObjectChange(@"buttonSave");
    AXBNoteObjectChange(@"fieldName");
    uint64_t latest = 0;
    NSArray *changed = AXBObjectsChangedSince(start, 10, &latest);
    Check([[NSSet setWithArray:changed] isEqual:[NSSet setWithArray:@[@"fieldName", @"buttonSave"]]] && latest == start + 3,
          "the objects changed since a count are reported once each, with the count now");
    Check(AXBObjectsChangedSince(latest, 10, &latest).count == 0, "nothing changed since the latest count");
    for (int i = 0; i < 5; i++) AXBNoteObjectChange([NSString stringWithFormat:@"item%d", i]);
    Check(AXBObjectsChangedSince(latest, 3, &latest) == nil, "more changes than the limit ask for a whole description");
    uint64_t structure = AXBStructureGeneration();
    AXBNoteStructureChange();
    Check(AXBStructureGeneration() == structure + 1, "a new page or record changes the whole form");

    // Drawing observation follows the 4D version unless a setting decides.
    unsetenv("AXB_HOOKS");
    AXBHooksConfigure(0xF0012008);
    Check(AXBHooksAllowed() && [AXBHooksDescription() hasPrefix:@"4D 20.8; "], "4D 20.8 is read from its version and allows observation");
    AXBHooksConfigure(0x2050);
    Check(AXBHooksAllowed() && [AXBHooksDescription() hasPrefix:@"4D 20 R5; "], "an R release of a validated version allows observation");
    AXBHooksConfigure(0x2100);
    Check(!AXBHooksAllowed(), "an unvalidated 4D version withholds observation");
    setenv("AXB_HOOKS", "on", 1);
    Check(AXBHooksAllowed(), "on allows observation on any version");
    setenv("AXB_HOOKS", "off", 1);
    AXBHooksConfigure(0x2008);
    Check(!AXBHooksAllowed(), "off withholds observation on a validated version");
    unsetenv("AXB_HOOKS");
    AXBHooksConfigure(0);
}

static void AllowActionsTest(void) {
    // Preference/env parsing and diagnostics.
    unsetenv("AXB_ALLOW_ACTIONS");
    AXBActionsSetAssistiveForTesting(-1);
    AXBActionsInitialize();
    Check(AXBActionsAllowed() && [AXBActionsDescription() isEqual:@"actions all"],
          "AllowActions defaults to all for backward compatibility");

    setenv("AXB_ALLOW_ACTIONS", "  OFF \n", 1);
    AXBActionsInitialize();
    Check(!AXBActionsAllowed() && [AXBActionsDescription() isEqual:@"actions off"],
          "AllowActions=off withholds all actions and trims/lowercases input");

    setenv("AXB_ALLOW_ACTIONS", "assistive-only", 1);
    AXBActionsInitialize();
    AXBActionsSetAssistiveForTesting(0);
    Check(!AXBActionsAllowed() && [AXBActionsDescription() isEqual:@"actions assistive-only; withheld"],
          "AllowActions=assistive-only withholds actions without VoiceOver or Switch Control");
    AXBActionsSetAssistiveForTesting(1);
    Check(AXBActionsAllowed() && [AXBActionsDescription() isEqual:@"actions assistive-only; allowed"],
          "AllowActions=assistive-only allows actions when an assistive technology is active");

    setenv("AXB_ALLOW_ACTIONS", "all", 1);
    AXBActionsInitialize();
    AXBActionsSetAssistiveForTesting(0);
    Check(AXBActionsAllowed() && [AXBActionsDescription() isEqual:@"actions all"],
          "AllowActions=all allows actions without an assistive technology");

    setenv("AXB_ALLOW_ACTIONS", "unrecognized-value", 1);
    AXBActionsInitialize();
    Check(AXBActionsAllowed() && [AXBActionsDescription() isEqual:@"actions all"],
          "unrecognized AllowActions values fall back to all");

    // Live AXBNode & AXBGridNode enforcement: off and assistive-only block mutations while
    // keeping read-only inspection and value/focus notifications functional.
    NSWindow *window = Window(@"AXB allowActions");
    [NSApp activateIgnoringOtherApps:YES]; [window makeKeyAndOrderFront:nil]; Pump();
    NSString *session = Open(window, 9091);
    NSDictionary *buttonData = @{@"id": @"save", @"role": @"button", @"label": @"Save", @"value": @"",
        @"enabled": @YES, @"visible": @YES, @"revealable": @YES, @"frame": @[@10, @10, @80, @24]};
    NSMutableDictionary *fieldData = [@{@"id": @"notes", @"role": @"textfield", @"label": @"Notes", @"value": @"Initial",
        @"editable": @YES, @"focusable": @YES, @"enabled": @YES, @"visible": @YES, @"frame": @[@100, @10, @120, @24]} mutableCopy];
    NSDictionary *popupData = @{@"id": @"palette", @"role": @"popup", @"label": @"Palette", @"value": @"Red",
        @"choices": @[@"Red", @"Blue"], @"choice": @1, @"enabled": @YES, @"visible": @YES, @"frame": @[@230, @10, @80, @24]};
    NSDictionary *pictureData = @{@"id": @"photo", @"role": @"image", @"label": @"Photo", @"value": @"",
        @"pictureActions": @[@"cut", @"copy", @"paste", @"clear"], @"enabled": @YES, @"visible": @YES, @"frame": @[@320, @10, @60, @24]};
    NSDictionary *gridData = @{
        @"id": @"orders", @"role": @"table", @"label": @"Orders", @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @50, @300, @120],
        @"grid": @{
            @"generation": @"aa", @"order": @1, @"headerHeight": @20,
            @"columns": @[@{@"id": @"col1", @"label": @"Item", @"enabled": @YES, @"editable": @YES,
                            @"header": @{@"visible": @YES, @"enabled": @YES, @"press": @YES, @"sortable": @YES, @"sort": @"none"}}],
            @"rows": @[@"r1", @"r2"], @"visible": @[@"r1", @"r2"], @"selected": @[@"r1"],
            @"disabled": @[], @"uneditable": @[], @"unselectable": @[],
            @"actions": @{@"select": @YES, @"edit": @YES, @"reveal": @YES, @"disclose": @YES},
            @"outline": @{
                @"r1": @{@"parent": @"", @"level": @0, @"kind": @"group", @"label": @"Group A", @"expanded": @YES, @"frame": @[@10, @70, @300, @20]},
                @"r2": @{@"parent": @"r1", @"level": @1, @"kind": @"leaf"},
            },
            @"headers": @{@"col1": @[@10, @50, @300, @20]},
            @"frames": @{@"r1": @{@"col1": @[@10, @70, @300, @20]}, @"r2": @{@"col1": @[@10, @90, @300, @20]}},
        },
    };
    NSDictionary *gridPage = @{
        @"node": @"orders", @"generation": @"aa", @"order": @1, @"row": @0, @"column": @0,
        @"rows": @[
            @{@"id": @"r1", @"cells": @[@{@"column": @"col1", @"value": @"Group A", @"editable": @NO, @"enabled": @YES}]},
            @{@"id": @"r2", @"cells": @[@{@"column": @"col1", @"value": @"Guitar", @"editable": @YES, @"enabled": @YES}]},
        ],
    };
    NSMutableDictionary *snapshot = [@{@"version": @1, @"revision": @1, @"label": @"AllowActions", @"enabled": @YES,
        @"nodes": @[buttonData, fieldData, popupData, pictureData, gridData]} mutableCopy];
    Check([Exchange(window, 9091, 1, session, snapshot, nil, nil, nil, @[gridPage])[@"ok"] boolValue],
          "AllowActions test snapshot accepted"); Pump();
    NSArray *children = Provider(window).accessibilityChildren;
    AXBNode *btn = children[0], *fld = children[1], *pop = children[2], *pic = children[3];
    AXBGridNode *grid = children[4];
    id row1 = [grid accessibilityRows][0], row2 = [grid accessibilityRows][1];
    id cell1 = [row1 accessibilityChildren][0], cell2 = [row2 accessibilityChildren][0];
    id disclosure = [cell1 accessibilityChildren].lastObject;
    id header = [grid accessibilityColumnHeaderUIElements].firstObject;

    // Mode: off
    setenv("AXB_ALLOW_ACTIONS", "off", 1);
    AXBActionsInitialize();
    id cell2Child = [cell2 accessibilityChildren].firstObject;
    Check([[btn accessibilityLabel] isEqual:@"Save"] && [btn isAccessibilityEnabled] &&
          [[fld accessibilityValue] isEqual:@"Initial"] && [fld isAccessibilityEnabled] &&
          [[cell2Child accessibilityValue] isEqual:@"Guitar"],
          "AllowActions=off preserves full read-only attributes and enabled state");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Check(![btn isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] &&
          [[btn accessibilityActionNames] isEqual:@[]] &&
          ![fld isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] &&
          ![fld isAccessibilitySelectorAllowed:@selector(setAccessibilityFocused:)] &&
          ![fld accessibilityIsAttributeSettable:NSAccessibilityValueAttribute] &&
          ![fld accessibilityIsAttributeSettable:NSAccessibilityFocusedAttribute] &&
          ![pop isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)] &&
          [[pic accessibilityCustomActions] count] == 0,
          "AllowActions=off hides all actions, custom actions and writable attributes on AXBNode");
    Check(![grid isAccessibilitySelectorAllowed:@selector(setAccessibilitySelectedRows:)] &&
          ![grid accessibilityIsAttributeSettable:NSAccessibilitySelectedRowsAttribute] &&
          ![row2 isAccessibilitySelectorAllowed:@selector(setAccessibilitySelected:)] &&
          ![row2 accessibilityIsAttributeSettable:NSAccessibilitySelectedAttribute] &&
          ![cell2 isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] &&
          [[cell2 accessibilityActionNames] isEqual:@[]] &&
          [[disclosure accessibilityActionNames] isEqual:@[]] &&
          [[header accessibilityActionNames] isEqual:@[]],
          "AllowActions=off hides all actions and writable attributes across AXBGridNode parts");
    Check(![btn accessibilityPerformPress] && ![pop accessibilityPerformPress] && ![pop accessibilityPerformShowMenu],
          "AllowActions=off refuses direct press and showMenu calls");
    [btn accessibilityPerformAction:NSAccessibilityScrollToVisibleAction];
    [fld setAccessibilityValue:@"Mutated"];
    [fld setAccessibilityFocused:YES];
    [grid setAccessibilitySelectedRows:@[row2]];
    [row2 setAccessibilitySelected:YES];
    [cell2 setAccessibilityValue:@"Changed"];
    Check(![cell2 accessibilityPerformPress] && ![disclosure accessibilityPerformPress] && ![header accessibilityPerformPress],
          "AllowActions=off refuses direct grid cell, disclosure and header presses");
#pragma clang diagnostic pop
    Check(Exchange(window, 9091, 1, session, snapshot)[@"action"] == nil,
          "AllowActions=off enqueues zero actions on the host session");

    // Passive host notifications still fire under AllowActions=off (AXObserver path).
    Posts = [NSMutableArray new];
    fieldData[@"value"] = @"Updated by user";
    snapshot[@"revision"] = @2;
    Exchange(window, 9091, 1, session, snapshot); Pump();
    BOOL valueNotified = NO;
    for (NSDictionary *post in Posts) valueNotified |= post[@"element"] == fld && [post[@"notification"] isEqual:NSAccessibilityValueChangedNotification];
    Check(valueNotified && [[fld accessibilityValue] isEqual:@"Updated by user"],
          "AllowActions=off preserves AX value-changed notifications and live reads");
    Posts = nil;

    // Mode: assistive-only (withheld -> allowed)
    setenv("AXB_ALLOW_ACTIONS", "assistive-only", 1);
    AXBActionsInitialize();
    AXBActionsSetAssistiveForTesting(0);
    Check(![btn isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] &&
          ![btn accessibilityPerformPress] &&
          Exchange(window, 9091, 1, session, snapshot)[@"action"] == nil,
          "AllowActions=assistive-only blocks actions when no assistive technology is running");
    AXBActionsSetAssistiveForTesting(1);
    Check([btn isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] &&
          [fld isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] &&
          [[pic accessibilityCustomActions] count] == 4 &&
          [btn accessibilityPerformPress],
          "AllowActions=assistive-only permits actions when VoiceOver or Switch Control is active");
    NSDictionary *allowedAction = Exchange(window, 9091, 1, session, snapshot)[@"action"];
    Check([allowedAction[@"node"] isEqual:@"save"] && [allowedAction[@"operation"] isEqual:@"press"],
          "AllowActions=assistive-only dispatches the press to the host once assistive technology is active");
    Exchange(window, 9091, 1, session, snapshot, @{@"id": allowedAction[@"id"], @"status": @"completed", @"message": @"done"}); Pump();

    // Mode: all (explicit) without assistive technology
    setenv("AXB_ALLOW_ACTIONS", "all", 1);
    AXBActionsInitialize();
    AXBActionsSetAssistiveForTesting(0);
    Check([btn isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] && [btn accessibilityPerformPress],
          "AllowActions=all permits actions without assistive technology");
    NSDictionary *allAction = Exchange(window, 9091, 1, session, snapshot)[@"action"];
    Check([allAction[@"node"] isEqual:@"save"], "AllowActions=all enqueues actions normally");
    [window close]; Pump();

    // Progress windows & internal overlay elements also respect AllowActions=off.
    AXBProgressEnableForTesting();
    NSWindow *progWin = Window(@"AXB progress allowActions");
    [progWin makeKeyAndOrderFront:nil]; Pump();
    NSView *progForm = [[NSView alloc] initWithFrame:progWin.contentView.bounds];
    progForm.wantsLayer = YES;
    [progWin.contentView addSubview:progForm];
    CALayer *progCtx = [CALayer layer]; progCtx.name = @"formContext"; progCtx.frame = progForm.layer.bounds;
    [progForm.layer addSublayer:progCtx];
    ProgressLayers(progCtx, NSMakeRect(0, 60, 400, 68), @"Working", @"Step 1", @"0.5", YES);
    Check(AXBProgressRefreshWindow(progWin), "progress test window published");
    id stopBtn = ProgressElement(progForm, @"axb/progress/1/stop");
    setenv("AXB_ALLOW_ACTIONS", "off", 1);
    AXBActionsInitialize();
    Check([[stopBtn accessibilityLabel] isEqual:@"Stop"] &&
          ![stopBtn isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)] &&
          ![stopBtn accessibilityPerformPress],
          "AllowActions=off keeps Progress Stop readable while blocking its press");
    setenv("AXB_ALLOW_ACTIONS", "all", 1);
    AXBActionsInitialize();
    Check([stopBtn isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)],
          "AllowActions=all restores Progress Stop press");
    [progWin close]; Pump();

    // Restore clean defaults for subsequent tests.
    AXBActionsSetAssistiveForTesting(-1);
    unsetenv("AXB_ALLOW_ACTIONS");
    AXBActionsInitialize();
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        ActivationTest();
        AllowActionsTest();
        StableIdentifierTest();
        OutlineSemanticsTest();
        OutlineDisclosureTest();
        SingleSelectionRowTest();
        SplitterTest();
        PicturePopupTest();
        PictureEditTest();
        NativeTabLayoutTest();
        TabSemanticsTest();
        SessionLifetimeTest();
        LogicalFrameTest();
        NavigationOrderTest();
        ProgressAdjustmentTest();
        RefreshDelayTest();
        GridRefreshDelayTest();
        GridControlsTest();
        ProtectedCellTest();
        GridHeaderTest();
        GridValueNotificationTest();
        CheckboxFeedbackTest();
        AdjustableTest();
        ButtonInputTest();
        ButtonMenuTest();
        MessageDialogsTest();
        ProgressWindowsTest();
        QueryEditorTest();
        QuickReportTest();
        OrderByEditorTest();
        FormulaEditorTest();
        GenericFormsTest();
        GenericIntegratedFormTest();
        ComponentArchiveTest();
        FocusAfterLayoutTest();
        ParkedControlsTest();
        SelectionInputTest();
        ComboPopupTest();
        LightAnswersTest();
        NSWindow *first = Window(@"AXB native test 1");
        NSString *session = Open(first, 101);
        unichar unmatchedSurrogate = 0xD83C;
        NSString *invalidUnicode = [[NSString alloc] initWithCharacters:&unmatchedSurrogate length:1];
        NSString *invalidReply = AXBExchange(101, 1, (__bridge void *)first, session, invalidUnicode);
        NSDictionary *invalidResult = [NSJSONSerialization JSONObjectWithData:[invalidReply dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        Check(![invalidResult[@"ok"] boolValue], "unpaired UTF-16 input rejects without crashing the host");
        NSDictionary *button = @{@"id": @"submit", @"role": @"button", @"label": @"Submit", @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @20, @120, @30]};
        NSDictionary *snapshot = @{@"version": @1, @"revision": @1, @"label": @"Native test", @"enabled": @YES, @"nodes": @[button]};
        Check([Exchange(first, 101, 1, session, snapshot)[@"ok"] boolValue], "initial native binding accepted");
        Pump();
        Check([Exchange(first, 101, 1, session, snapshot)[@"binding"] isEqual:@"attached"], "known NSWindow attached");
        NSAccessibilityElement *provider = Provider(first);
        Check(provider != nil, "provider added without replacing existing content view");
        id retainedButton = provider.accessibilityChildren.firstObject;
        Check([retainedButton isAccessibilityEnabled], "front window action enabled");
        Check(!NSIsEmptyRect([retainedButton accessibilityFrame]), "native coordinate conversion gives nonempty frame");
        Check([retainedButton accessibilityPerformPress], "native AX press queues action");
        Check(![retainedButton accessibilityPerformPress], "native duplicate press rejected while busy");
        NSDictionary *action = Exchange(first, 101, 1, session, snapshot)[@"action"];
        Check([action[@"node"] isEqual:@"submit"], "owning form receives intended action");
        Check(![Exchange(first, 101, 2, session, snapshot)[@"ok"] boolValue], "another 4D process cannot take session");
        Check(![Exchange(first, 102, 1, session, snapshot)[@"ok"] boolValue], "window reference mismatch rejected");
        NSDictionary *receipt = @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"};
        Check([Exchange(first, 101, 1, session, snapshot, receipt)[@"ok"] boolValue], "application completion accepted");

        NSMutableDictionary *disabledButton = [button mutableCopy]; disabledButton[@"enabled"] = @NO;
        NSMutableDictionary *disabled = [snapshot mutableCopy]; disabled[@"revision"] = @2; disabled[@"nodes"] = @[disabledButton];
        Check([Exchange(first, 101, 1, session, disabled)[@"ok"] boolValue], "disabled control published"); Pump();
        Check(![retainedButton isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)], "disabled button does not advertise AXPress");
        Check(![retainedButton accessibilityPerformPress], "disabled button cannot queue an action");
        NSMutableDictionary *enabled = [snapshot mutableCopy]; enabled[@"revision"] = @3;
        snapshot = enabled;
        Check([Exchange(first, 101, 1, session, snapshot)[@"ok"] boolValue], "control re-enabled"); Pump();

        NSWindow *second = Window(@"AXB native test 2");
        NSString *secondSession = Open(second, 102, 2);
        Check([Exchange(second, 102, 2, secondSession, snapshot)[@"ok"] boolValue], "second process has independent session");
        Pump();
        Check(![retainedButton isAccessibilityEnabled], "background 4D window action blocked");
        Check(![retainedButton accessibilityPerformPress], "background action cannot queue");
        [second close]; Pump(); [first orderFront:nil]; Pump();
        Check([retainedButton isAccessibilityEnabled], "parent re-enabled when covering window closes");

        NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 200, 100) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        [first beginSheet:sheet completionHandler:nil]; Pump();
        Check(![retainedButton isAccessibilityEnabled] && ![retainedButton accessibilityPerformPress], "sheet blocks parent actions");
        [first endSheet:sheet]; [sheet orderOut:nil]; Pump();

        NSMutableDictionary *removed = [snapshot mutableCopy]; removed[@"revision"] = @4; removed[@"nodes"] = @[];
        Check([Exchange(first, 101, 1, session, removed)[@"ok"] boolValue], "control removal published"); Pump();
        Check(provider.accessibilityChildren.count == 0 && ![retainedButton accessibilityPerformPress], "retained removed control cannot act");
        NSDictionary *tableData = @{@"id": @"lines", @"role": @"table", @"label": @"Lines", @"value": @"", @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @20, @300, @100]};
        NSDictionary *rowData = @{@"id": @"line-a", @"parent": @"lines", @"role": @"row", @"label": @"Line A", @"value": @"Line A", @"index": @0, @"selected": @NO, @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @20, @300, @20]};
        NSMutableDictionary *firstRow = [rowData mutableCopy]; firstRow[@"selected"] = @YES;
        NSMutableDictionary *collisionRow = [rowData mutableCopy]; collisionRow[@"id"] = @"line-a.summary"; collisionRow[@"index"] = @1; collisionRow[@"selected"] = @YES;
        NSMutableDictionary *tableSnapshot = [snapshot mutableCopy]; tableSnapshot[@"revision"] = @5; tableSnapshot[@"nodes"] = @[tableData, firstRow, collisionRow];
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"ok"] boolValue], "row-only table accepted"); Pump();
        id table = provider.accessibilityChildren.firstObject;
        id row = [table accessibilityRows].firstObject;
        Check([row accessibilityChildren].count == 1, "row-only table has a readable cell for screen-reader navigation");
        id retainedCell = [row accessibilityChildren].firstObject;
        Check([[retainedCell accessibilityRole] isEqual:NSAccessibilityCellRole] && [[retainedCell accessibilityValue] isEqual:@"Line A"], "summary cell contains only the permitted row value");
        Check([table accessibilityRowCount] == 2 && [table accessibilityColumnCount] == 1 && [table accessibilityCellForColumn:0 row:0] == retainedCell, "table exposes consistent row column and cell lookup");
        Check([table accessibilityCellForColumn:1 row:0] == nil && [table accessibilityCellForColumn:0 row:2] == nil, "table cell lookup rejects out-of-range indexes");
        Check(![[retainedCell accessibilityIdentifier] isEqual:[[table accessibilityRows][1] accessibilityIdentifier]], "summary cell identity cannot collide with a real row key");
        Check(![retainedCell isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)], "summary cell never advertises text editing");
        Check(![retainedCell isAccessibilitySelectorAllowed:@selector(setAccessibilitySelected:)] && ![retainedCell isAccessibilitySelectorAllowed:@selector(setAccessibilityFocused:)], "summary cell does not advertise unsupported selection or focus setters");
        Check([table accessibilitySelectedRows].count == 2, "multiple selected rows precede cell activation");
        Check([retainedCell accessibilityPerformPress], "screen-reader cell activation queues selection");
        NSDictionary *cellAction = Exchange(first, 101, 1, session, tableSnapshot)[@"action"];
        Check([cellAction[@"node"] isEqual:@"lines"] && [cellAction[@"value"] isEqual:@[@"line-a"]], "cell activation selects its exact owning row");
        NSDictionary *cellReceipt = @{@"id": cellAction[@"id"], @"status": @"completed", @"message": @"selected"};
        firstRow[@"enabled"] = @NO; tableSnapshot[@"revision"] = @6;
        Check([Exchange(first, 101, 1, session, tableSnapshot, cellReceipt)[@"ok"] boolValue], "cell result and disabled row accepted"); Pump();
        Check(![retainedCell accessibilityPerformPress], "disabled row blocks retained summary cell");
        firstRow[@"enabled"] = @YES; firstRow[@"visible"] = @NO; tableSnapshot[@"revision"] = @7;
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"ok"] boolValue], "hidden row accepted"); Pump();
        Check(![retainedCell accessibilityPerformPress] && NSIsEmptyRect([retainedCell accessibilityFrame]), "hidden row blocks retained summary cell and frame");
        firstRow[@"visible"] = @YES; firstRow[@"value"] = @"Updated line"; tableSnapshot[@"revision"] = @8;
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"ok"] boolValue], "row update accepted"); Pump();
        Check([[retainedCell accessibilityValue] isEqual:@"Updated line"], "retained summary cell reads refreshed row value");
        NSWindow *cover = Window(@"Summary cell covering window"); Pump();
        Check(![retainedCell accessibilityPerformPress], "background window blocks retained summary cell");
        [cover close]; Pump(); [first orderFront:nil]; Pump();
        tableSnapshot[@"revision"] = @9; tableSnapshot[@"nodes"] = @[];
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"ok"] boolValue], "summary cell removal accepted"); Pump();
        Check(![retainedCell accessibilityPerformPress] && NSIsEmptyRect([retainedCell accessibilityFrame]), "retained summary cell cannot act after row removal");
        NSDictionary *labelData = @{@"id": @"label", @"role": @"text", @"label": @"Notes", @"value": @"Notes", @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @0, @100, @20]};
        NSMutableDictionary *textData = [@{@"id": @"notes", @"role": @"textfield", @"label": @"Notes", @"labelledBy": @"label", @"value": @"Zoë 🎸\rSecond line", @"selection": @[@0, @3], @"multiline": @YES, @"editable": @YES, @"focusable": @YES, @"enabled": @YES, @"visible": @YES, @"frame": @[@10, @20, @300, @100]} mutableCopy];
        tableSnapshot[@"revision"] = @10; tableSnapshot[@"nodes"] = @[labelData, textData];
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"ok"] boolValue], "text editor snapshot accepted"); Pump();
        id textNode = provider.accessibilityChildren[1];
        Check([[textNode accessibilityRole] isEqual:NSAccessibilityTextAreaRole] && [textNode accessibilityTitleUIElement] == provider.accessibilityChildren[0], "multiline role and label relationship are native AX semantics");
        Check([[textNode accessibilitySelectedText] isEqual:@"Zoë"] && NSEqualRanges([textNode accessibilitySelectedTextRange], NSMakeRange(0, 3)), "selection uses UTF-16 offsets without splitting Unicode values");
        Check([[textNode accessibilityStringForRange:NSMakeRange(4, 2)] isEqual:@"🎸"] && [textNode accessibilityStringForRange:NSMakeRange(NSUIntegerMax, 1)] == nil, "parameterized text read preserves emoji and rejects overflow");
        Check([textNode accessibilityStringForRange:NSMakeRange(4, 1)] == nil && [textNode accessibilityStringForRange:NSMakeRange(5, 1)] == nil, "text ranges cannot publish half of a supplementary character");
        Check([textNode accessibilityLineForIndex:7] == 1 && NSEqualRanges([textNode accessibilityRangeForLine:1], NSMakeRange(7, 11)), "multiline navigation exposes consistent line ranges");
        Check([textNode accessibilityRangeForLine:99].location == NSNotFound && [textNode accessibilityLineForIndex:99] == NSNotFound, "text navigation rejects nonexistent lines and indexes");
        textData[@"editable"] = @NO; tableSnapshot[@"revision"] = @11;
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"ok"] boolValue], "read-only state accepted"); Pump();
        id readOnlyText = provider.accessibilityChildren[1];
        Check(![readOnlyText isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] && ![readOnlyText isAccessibilitySelectorAllowed:@selector(setAccessibilitySelectedText:)], "read-only text does not advertise mutations");
        Check(readOnlyText != textNode && ![textNode isAccessibilityElement], "changing editor capabilities retires the old writable element");
        textData[@"editable"] = @YES; textData[@"multiline"] = @NO; textData[@"combo"] = @YES; textData[@"value"] = @"Guitar"; tableSnapshot[@"revision"] = @12;
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"ok"] boolValue], "combo snapshot accepted"); Pump();
        id combo = provider.accessibilityChildren[1];
        Check([[combo accessibilityRole] isEqual:NSAccessibilityComboBoxRole] && [combo isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)] &&
            [combo isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)], "combo advertises editable text and menu semantics");
        Check([combo accessibilityPerformShowMenu], "combo requests its native menu through the guarded action queue");
        Check([Exchange(first, 101, 1, session, tableSnapshot)[@"action"][@"operation"] isEqual:@"showMenu"], "combo dispatches a menu operation without assigning its value");
        [first close]; Pump();
        Check(![Exchange(first, 101, 1, session, removed)[@"ok"] boolValue], "closed form session cannot reopen");
        Check(![retainedButton accessibilityPerformPress], "retained reference safe after window closes");
        Check(![Focus((void *)1)[@"ok"] boolValue], "native focus rejects an unknown opaque window without dereferencing it");
        __block NSDictionary *backgroundFocus;
        dispatch_semaphore_t focusDone = dispatch_semaphore_create(0);
        NSThread *worker = [[NSThread alloc] initWithBlock:^{
            @autoreleasepool { backgroundFocus = Focus((__bridge void *)first); }
            dispatch_semaphore_signal(focusDone);
        }];
        [worker start];
        Check(dispatch_semaphore_wait(focusDone, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0, "native focus worker returns without waiting on the UI thread");
        Check([backgroundFocus[@"error"] isEqual:@"notMainThread"], "native focus never reads AppKit from a worker thread");
        NSWindow *editorWindow = Window(@"AXB native input focus test");
        NSTextView *editor = [[NSTextView alloc] initWithFrame:NSMakeRect(10, 10, 300, 150)];
        editor.string = @"Private editor value 🎸";
        [editorWindow.contentView addSubview:editor];
        [NSApp activateIgnoringOtherApps:YES];
        [editorWindow makeKeyAndOrderFront:nil];
        [editorWindow makeFirstResponder:editor];
        editor.selectedRange = NSMakeRange(21, 2);
        for (int i = 0; i < 40 && (!NSApp.isActive || !editorWindow.isKeyWindow); ++i) Pump();
        NSDictionary *focus = Focus((__bridge void *)editorWindow);
        if (![focus[@"ok"] boolValue] || ![focus[@"textInput"] boolValue])
            fprintf(stderr, "Focus diagnostic: active=%d key=%d responder=%s result=%s\n", NSApp.isActive, editorWindow.isKeyWindow, NSStringFromClass(editorWindow.firstResponder.class).UTF8String, focus.description.UTF8String);
        Check([focus[@"ok"] boolValue] && [focus[@"textInput"] boolValue], "native focus identifies an active public text input client");
        Check([focus[@"selection"] isEqual:@[@21, @2]] && [focus[@"caret"][3] doubleValue] > 0, "native focus returns real caret geometry and UTF-16 selection");
        Check(![[focus description] containsString:@"Private editor value"], "native focus does not disclose editor contents");
        NSString *inputSession = Open(editorWindow, 102);
        NSMutableDictionary *inputNode = [@{@"id": @"long-note", @"role": @"textfield", @"label": @"Long note", @"value": editor.string,
            @"selection": focus[@"selection"], @"frame": focus[@"frame"], @"multiline": @YES,
            @"editable": @YES, @"focusable": @YES, @"focused": @YES, @"enabled": @YES, @"visible": @YES} mutableCopy];
        NSMutableDictionary *inputSnapshot = [@{@"version": @1, @"revision": @1, @"label": @"Native input", @"enabled": @YES, @"nodes": @[inputNode]} mutableCopy];
        Check([Exchange(editorWindow, 102, 1, inputSession, inputSnapshot)[@"ok"] boolValue], "long-input native binding accepted"); Pump();
        id inputElement = Provider(editorWindow).accessibilityChildren.firstObject;
        NSString *longInput = [@"Native long note " stringByPaddingToLength:65000 withString:@"text " startingAtIndex:0];
        [inputElement setAccessibilityValue:longInput];
        NSDictionary *inputAction = Exchange(editorWindow, 102, 1, inputSession, inputSnapshot)[@"action"];
        Check(inputAction != nil, "native text replacement reaches its owning action queue");
        editor.selectedRange = NSMakeRange(0, editor.string.length);
        inputNode[@"selection"] = @[@0, @(editor.string.length)]; inputSnapshot[@"revision"] = @2;
        NSDictionary *nativeInput = @{@"action": inputAction[@"id"], @"serial": @1, @"mode": @"insert", @"text": longInput, @"selection": inputNode[@"selection"]};
        Check([Exchange(editorWindow, 102, 1, inputSession, inputSnapshot, nil, nativeInput)[@"ok"] boolValue], "validated long input accepted");
        Check(Exchange(editorWindow, 102, 1, inputSession, inputSnapshot)[@"editorInputResult"] == nil, "host polling before native dispatch sees no premature completion"); Pump();
        Check([editor.string isEqual:longInput], "native insertion reaches the real text input client");
        inputNode[@"value"] = editor.string; inputNode[@"selection"] = @[@(editor.selectedRange.location), @(editor.selectedRange.length)]; inputSnapshot[@"revision"] = @3;
        Check([Exchange(editorWindow, 102, 1, inputSession, inputSnapshot)[@"editorInputResult"][@"accepted"] boolValue], "native input acknowledgement follows actual insertion");
        receipt = @{@"id": inputAction[@"id"], @"status": @"completed", @"message": @"confirmed"};
        Check([Exchange(editorWindow, 102, 1, inputSession, inputSnapshot, receipt)[@"ok"] boolValue], "native insertion completes through a separate host receipt"); Pump();
        [inputElement setAccessibilityValue:@"must not enter a changed selection"];
        inputAction = Exchange(editorWindow, 102, 1, inputSession, inputSnapshot)[@"action"];
        nativeInput = @{@"action": inputAction[@"id"], @"serial": @1, @"mode": @"insert", @"text": @"must not enter a changed selection", @"selection": inputNode[@"selection"]};
        Check([Exchange(editorWindow, 102, 1, inputSession, inputSnapshot, nil, nativeInput)[@"ok"] boolValue], "selection-race test input accepted before scheduling");
        editor.selectedRange = NSMakeRange(0, 0); Pump();
        Check([editor.string isEqual:longInput], "a changed native selection cancels input before insertion");
        Check([Exchange(editorWindow, 102, 1, inputSession, inputSnapshot)[@"editorInputResult"][@"accepted"] isEqual:@NO], "cancelled native input explicitly reports failed delivery");
        NSWindow *focusCover = Window(@"AXB focus cover");
        [focusCover makeKeyAndOrderFront:nil]; Pump();
        Check([Focus((__bridge void *)editorWindow)[@"error"] isEqual:@"inactiveWindow"], "native focus rejects a window that no longer owns keyboard input");
        [focusCover close]; [editorWindow close]; Pump();
        AXBShutdown();
        NSWindow *reopenedWindow = Window(@"AXB reopened database");
        Check([OpenResult(reopenedWindow, 103, 1)[@"error"] isEqual:@"plugin stopped"], "shutdown rejects sessions until plugin initialization");
        Check(![inputElement isAccessibilityEnabled], "database close leaves old native elements disabled");
        AXBInitialize();
        NSDictionary *reopened = OpenResult(reopenedWindow, 103, 1);
        Check([reopened[@"ok"] boolValue], "plugin initialization allows the next database to create sessions");
        Check(![reopened[@"session"] isEqual:inputSession], "reopened database receives a new session identity");
        Check([Exchange(reopenedWindow, 103, 1, inputSession, inputSnapshot)[@"ok"] isEqual:@NO], "old database session cannot dispatch in the new database");
        AXBInitialize();
        Check([OpenResult(reopenedWindow, 103, 1)[@"error"] isEqual:@"window already has another session"], "repeated initialization preserves the active session owner");
        // A 4D help tip window: borderless, level 16, ignoring the mouse, its text field as content.
        NSWindow *(^tipWindow)(BOOL) = ^NSWindow *(BOOL text) {
            NSWindow *tip = [[NSWindow alloc] initWithContentRect:NSMakeRect(300, 300, 60, 18) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            tip.releasedWhenClosed = NO; tip.level = 16; tip.ignoresMouseEvents = YES;
            if (text) {
                NSTextField *field = [NSTextField labelWithString:@"Mode"]; field.frame = NSMakeRect(0, 0, 60, 18); tip.contentView = field;
            }
            return tip;
        };
        NSWindow *tip = tipWindow(YES), *other = tipWindow(NO);
        Check(AXBIsHelpTipWindow(tip) && !AXBIsHelpTipWindow(other) && !AXBIsHelpTipWindow(focusCover), "only a help tip's shape is recognized as one");
        [tip orderFrontRegardless]; [other orderFrontRegardless]; [tip update]; [other update]; Pump();
        Check(!tip.isAccessibilityElement && !tip.contentView.isAccessibilityElement && ![NSApp.accessibilityWindows containsObject:tip],
              "a shown help tip leaves the accessibility tree with its text");
        Check(other.isAccessibilityElement, "another borderless window stays accessible");
        [tip close]; [other close]; Pump();
        AXBShutdown();
        [reopenedWindow close]; Pump();
        // Native FormCatalog tests: .4DZ archive + inheritance + catalog.4DCatalog + tips.json + axb split + GenericForms suppression.
        const char *catalogEnv = getenv("AXB_TEST_CATALOG_ARCHIVE");
        if (catalogEnv && catalogEnv[0]) {
            AXBFormCatalogSetProjectForTesting(@(catalogEnv));
            NSString *raw = AXBFormCatalogMetadataJSON(4, @"DerivedInvoice");
            NSDictionary *meta = [NSJSONSerialization JSONObjectWithData:[raw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            Check([meta[@"ok"] boolValue] && [meta[@"found"] boolValue], "FormCatalog reads table form from .4DZ archive");
            Check([meta[@"options"][@"automationKey"] isEqual:@"invoices.derived"] && [meta[@"options"][@"label"] isEqual:@"Derived Invoice"],
                  "FormCatalog keeps derived form root options without inheriting base root options");
            Check([meta[@"controls"][@"BaseBtn"][@"label"] isEqual:@"Base action"], "FormCatalog inherits base control metadata via catalog table name");
            Check([meta[@"controls"][@"SubCont"][@"automationKey"] isEqual:@"sold_to"], "FormCatalog preserves subform container automationKey");
            Check([meta[@"controls"][@"LinesLB"][@"automationKey"] isEqual:@"lines_list"] && !meta[@"controls"][@"LinesLB"][@"grid"],
                  "FormCatalog splits axb.grid into grids while keeping automationKey in controls");
            Check([meta[@"grids"][@"LinesLB"][@"columns"][@"ColQty"][@"label"] isEqual:@"Quantity"] &&
                  [meta[@"grids"][@"LinesLB"][@"columns"][@"ColQty"][@"automationKey"] isEqual:@"qty"],
                  "FormCatalog merges column-level axb metadata into grids[name].columns");
            Check([meta[@"lists"][@"ListSub"][@"selection"] isEqual:@"single"] && [meta[@"lists"][@"ListSub"][@"enterable"] isEqual:@YES],
                  "FormCatalog extracts inherited list subform metadata");
            Check([meta[@"header"] isEqual:@24] && [meta[@"body"] isEqual:@48], "FormCatalog inherits markerHeader and markerBody");
            Check([meta[@"hints"][@"FindBtn"][@"tooltip"] isEqual:@"Find matching records"] && [meta[@"hints"][@"FindBtn"][@"display"] isEqual:@NO],
                  "FormCatalog resolves :/tips.json#/ tooltip references and invisible display flag");
            Check([meta[@"hints"][@"LinesLB"][@"selectedItemsSource"] isEqual:@"Form.selectedLines"],
                  "FormCatalog extracts listbox selectedItemsSource hint");
            NSString *missingRaw = AXBFormCatalogMetadataJSON(4, @"NoSuchForm");
            NSDictionary *missing = [NSJSONSerialization JSONObjectWithData:[missingRaw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            Check([missing[@"ok"] boolValue] && ![missing[@"found"] boolValue], "FormCatalog reports found:false for missing form");
            AXBFormCatalogShutdown();
        }
        AXBGenericFormsSetSuppressed(YES);
        Check(AXBGenericFormsIsSuppressed(), "GenericForms suppression toggles on");
        AXBGenericFormsSetSuppressed(NO);
        Check(!AXBGenericFormsIsSuppressed(), "GenericForms suppression toggles off");
        puts("PASS: native provider lifecycle tests");
    }
}
