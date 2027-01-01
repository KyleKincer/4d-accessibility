#import "Grid.h"
#import "Session.h"
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>

static NSUInteger checks;
static void Check(BOOL condition, const char *message) {
    ++checks;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
}
static NSMutableDictionary *Copy(id value) {
    return [NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:value options:0 error:nil] options:NSJSONReadingMutableContainers error:nil];
}
static NSDictionary *Descriptor(NSUInteger count) {
    NSMutableArray *rows = [NSMutableArray new], *columns = [NSMutableArray new];
    for (NSUInteger index = 0; index < count; index++) [rows addObject:[NSString stringWithFormat:@"row-%05lu", index]];
    for (NSUInteger index = 0; index < 24; index++) [columns addObject:@{@"id": [NSString stringWithFormat:@"column-%lu", index],
        @"label": [NSString stringWithFormat:@"Column %lu", index + 1], @"enabled": @YES, @"editable": @NO}];
    return @{@"generation": @"grid-a", @"order": @1, @"rows": rows, @"columns": columns, @"visible": @[], @"selected": @[]};
}
static NSDictionary *Page(NSDictionary *request, NSDictionary *descriptor) {
    NSMutableArray *rows = [NSMutableArray new];
    NSUInteger start = [request[@"row"] unsignedIntegerValue], column = [request[@"column"] unsignedIntegerValue];
    for (NSUInteger row = start; row < start + [request[@"rowCount"] unsignedIntegerValue]; row++) {
        NSMutableArray *cells = [NSMutableArray new];
        NSString *key = descriptor[@"rows"][row];
        for (NSUInteger c = column; c < column + [request[@"columnCount"] unsignedIntegerValue]; c++) {
            NSString *columnID = descriptor[@"columns"][c][@"id"];
            [cells addObject:@{@"column": columnID, @"value": [NSString stringWithFormat:@"%@ / %@", key, columnID], @"enabled": @YES, @"editable": @NO}];
        }
        [rows addObject:@{@"id": key, @"cells": cells}];
    }
    NSMutableDictionary *page = [request mutableCopy]; page[@"rows"] = rows;
    return page;
}
static NSDictionary *Snapshot(NSDictionary *descriptor, NSUInteger revision) {
    return @{@"version": @1, @"revision": @(revision), @"label": @"All rows", @"enabled": @YES, @"nodes": @[
        @{@"id": @"grid", @"role": @"table", @"label": @"Items", @"value": @"", @"visible": @YES, @"enabled": @YES, @"frame": @[@0, @0, @400, @300], @"grid": descriptor},
        @{@"id": @"button", @"role": @"button", @"label": @"Close", @"value": @"", @"visible": @YES, @"enabled": @YES, @"frame": @[@0, @310, @100, @30]}]};
}
static NSMutableDictionary *Outline(void) {
    NSMutableDictionary *grid = Copy(Descriptor(4));
    grid[@"rows"] = @[@"first", @"nested", @"leaf", @"later"];
    grid[@"selectionKnown"] = @NO; [grid removeObjectForKey:@"selected"];
    grid[@"actions"] = @{@"select": @NO, @"edit": @YES, @"reveal": @NO};
    grid[@"outline"] = Copy(@{
        @"first": @{@"parent": @"", @"level": @0, @"kind": @"group", @"label": @"Repeated", @"expanded": @YES, @"frame": @[@0, @0, @400, @24]},
        @"nested": @{@"parent": @"first", @"level": @1, @"kind": @"group", @"label": @"Nested", @"expanded": @YES, @"frame": @[@0, @24, @400, @24]},
        @"leaf": @{@"parent": @"nested", @"level": @2, @"kind": @"leaf"},
        @"later": @{@"parent": @"", @"level": @0, @"kind": @"group", @"label": @"Repeated", @"expanded": @NO, @"frame": @[@0, @72, @400, @24]}
    });
    return grid;
}
static void ProtectedTests(void) {
    NSMutableDictionary *grid = Copy(Descriptor(2));
    NSString *row = grid[@"rows"][0], *column = grid[@"columns"][0][@"id"];
    grid[@"focused"] = @{@"row": row, @"column": column, @"protected": @YES};
    Check(AXBValidateGrid(grid) == nil, "a protected open cell is accepted without its text");
    grid[@"focused"] = @{@"row": row, @"column": column, @"protected": @YES, @"value": @"marzipan"};
    Check(AXBValidateGrid(grid) != nil, "a protected open cell cannot carry its text");
    grid[@"focused"] = @{@"row": row, @"column": column, @"protected": @1};
    Check(AXBValidateGrid(grid) != nil, "cell protection must be a Boolean");
    NSDictionary *(^page)(NSDictionary *) = ^NSDictionary *(NSDictionary *cell) {
        NSMutableDictionary *full = [@{@"column": column, @"value": @"", @"enabled": @YES, @"editable": @NO, @"protected": @YES} mutableCopy];
        [full addEntriesFromDictionary:cell];
        return @{@"node": @"grid", @"generation": @"grid-a", @"order": @1, @"row": @0, @"column": @0, @"rows": @[@{@"id": row, @"cells": @[full]}]};
    };
    Check(AXBValidateGridPage(page(@{})) == nil, "a protected cell is accepted without its value");
    Check(AXBValidateGridPage(page(@{@"value": @"marzipan"})) != nil, "a protected cell cannot carry its value");
    Check(AXBValidateGridPage(page(@{@"value": @"\u2022\u2022\u2022"})) != nil, "a protected cell cannot carry a mark for each character");
    Check(AXBValidateGridPage(page(@{@"editable": @YES})) != nil, "a protected cell cannot offer editing");
}
static void ExpectedRowTests(void) {
    NSMutableDictionary *grid = Copy(Descriptor(4));
    grid[@"columns"] = [grid[@"columns"] subarrayWithRange:NSMakeRange(0, 3)];
    grid[@"actions"] = @{@"select": @YES, @"edit": @YES, @"reveal": @YES};
    NSString *first = grid[@"rows"][0], *second = grid[@"rows"][1];
    AXBSession *session = [[AXBSession alloc] initWithIdentifier:@"expected-rows" windowID:90];
    [session exchange:@{@"snapshot": Snapshot(grid, 1)} now:0];
    AXBGrid *model = [session gridForNode:@"grid"];
    [model cellForRow:first column:@"column-0" now:0];
    NSDictionary *request = [session exchange:@{@"snapshot": Snapshot(grid, 1)} now:0][@"gridRequests"][0];
    Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[second] now:0], "a row can be selected before its values are read");
    NSDictionary *action = [session exchange:@{@"snapshot": Snapshot(grid, 1)} now:0][@"action"];
    Check(action && !action[@"expectedRows"], "an action on a row nobody read names no values");
    NSMutableDictionary *page = Copy(Page(request, grid));
    NSMutableDictionary *secret = page[@"rows"][0][@"cells"][1];
    secret[@"value"] = @""; secret[@"protected"] = @YES;
    page[@"rows"][0][@"cells"][2][@"value"] = [@"" stringByPaddingToLength:5000 withString:@"long " startingAtIndex:0];
    [session exchange:@{@"snapshot": Snapshot(grid, 1), @"gridPages": @[page], @"receipt": @{@"id": action[@"id"], @"status": @"completed", @"message": @"done"}} now:0.1];
    Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[first] now:0.1], "a row read can be selected");
    action = [session exchange:@{@"snapshot": Snapshot(grid, 1)} now:0.1][@"action"];
    NSDictionary *cells = action[@"expectedRows"][first][@"cells"];
    Check([action[@"expectedRows"] count] == 1 && [cells[@"column-0"][@"value"] isEqual:page[@"rows"][0][@"cells"][0][@"value"]], "an action carries what was published for its row alone");
    Check(!cells[@"column-1"], "an action carries nothing of a password cell");
    Check([cells[@"column-2"][@"value"] length] == 1000, "an action carries the start of a long text");
    Check(!action[@"expectedRows"][first][@"edited"], "a row nobody edited is compared whole");
    NSDictionary *reply = [session exchange:@{@"snapshot": Snapshot(grid, 1), @"receipt": @{@"id": action[@"id"], @"status": @"rejected", @"message": @"moved"}} now:0.2];
    Check([reply[@"gridRequests"] count] == 1 && [reply[@"gridRequests"][0][@"row"] isEqual:@0], "a refused action has its row read again in the same exchange");
    Check([[model cellForRow:first column:@"column-0" now:0.2][@"value"] length], "the last values stay readable until then");
    [session exchange:@{@"snapshot": Snapshot(grid, 1), @"gridPages": @[page]} now:0.3];
    grid[@"focused"] = @{@"row": first, @"column": @"column-0", @"value": @"typed", @"selection": @[@0, @0]};
    [session exchange:@{@"snapshot": Snapshot(grid, 2)} now:0.4];
    [grid removeObjectForKey:@"focused"];
    reply = [session exchange:@{@"snapshot": Snapshot(grid, 3)} now:0.5];
    Check([reply[@"gridRequests"] count] == 1, "a row is read again when its editor closes");
    Check([[model publishedRow:first][@"edited"] isEqual:@[@"column-0"]], "a row typed into says which column until it is read again");
    [session exchange:@{@"snapshot": Snapshot(grid, 3), @"gridPages": @[page]} now:0.6];
    Check(![model publishedRow:first][@"edited"], "a row read since its edit is compared whole again");
    // Nobody asks for the row from here on, and a page is on its way when the edit ends.
    [model cellForRow:first column:@"column-0" now:2];
    Check([[session exchange:@{@"snapshot": Snapshot(grid, 3)} now:2][@"gridRequests"] count] == 1, "a stale page is asked for");
    grid[@"focused"] = @{@"row": first, @"column": @"column-0", @"value": @"typed", @"selection": @[@0, @0]};
    [session exchange:@{@"snapshot": Snapshot(grid, 4)} now:2.1];
    [model acceptPage:page now:2.1];
    Check(![[session exchange:@{@"snapshot": Snapshot(grid, 4)} now:2.15][@"gridRequests"] count], "a row is not read over and over while its editor is open");
    [model cellForRow:first column:@"column-0" now:2.7]; [model takeRequestsAtTime:2.7];
    [grid removeObjectForKey:@"focused"];
    [model noteEditOfRow:first column:@"column-0" ended:YES now:3];
    [model acceptPage:page now:3];
    Check([[model publishedRow:first][@"edited"] count] == 1, "a page asked for before an edit ended does not show it");
    reply = [session exchange:@{@"snapshot": Snapshot(grid, 5)} now:3];
    Check([reply[@"gridRequests"] count] == 1, "a page already on its way does not cancel reading an edited row again");
    [session exchange:@{@"snapshot": Snapshot(grid, 5), @"gridPages": @[page]} now:3.1];
    Check(![model publishedRow:first][@"edited"], "an edited row is compared whole again though no client read it");
    [model noteEditOfRow:first column:@"column-0" ended:YES now:3.8];
    [model takeRequestsAtTime:3.3]; [model acceptPage:page now:3.4];
    Check([[model publishedRow:first][@"edited"] count] == 1, "a row read before a menu's choice has settled still counts as edited");
    Check(![[model takeRequestsAtTime:3.7] count] && [[model takeRequestsAtTime:3.8] count] == 1, "it is read once more when the choice has settled");
    [model acceptPage:page now:3.9];
    Check(![model publishedRow:first][@"edited"] && ![[model takeRequestsAtTime:4] count], "and then no more");
    NSString *seen = page[@"rows"][0][@"cells"][0][@"value"];
    grid[@"order"] = @2; grid[@"columns"][0][@"label"] = @"Sorted";
    [session exchange:@{@"snapshot": Snapshot(grid, 6)} now:4.5];
    Check(![model cachedCellForRow:first column:@"column-0"] && [[model publishedRow:first][@"cells"][@"column-0"][@"value"] isEqual:seen],
          "after a new order, a row not read again still says what a client last saw");
    request = [model takeRequestsAtTime:4.5].firstObject;
    if (!request) { [model cellForRow:first column:@"column-0" now:4.5]; request = [model takeRequestsAtTime:4.5].firstObject; }
    page = Copy(Page(request, grid)); page[@"rows"][0][@"cells"][0][@"value"] = @"another record";
    [model acceptPage:page now:4.6];
    Check([[model publishedRow:first][@"cells"][@"column-0"][@"value"] isEqual:@"another record"], "what is read after a new order replaces it");
}
static void OutlineTests(void) {
    NSDictionary *valid = Outline();
    Check(AXBValidateGrid(valid) == nil, "nested outline accepts explicit unknown selection and repeated labels");
    Check(!AXBGridSelectionKnown(valid) && !AXBGridRowAllowsSelection(valid, @"leaf"), "unknown selection cannot permit complete selection mutations");
    Check(!AXBGridRowAllowsEditing(valid, @"first") && AXBGridRowAllowsEditing(valid, @"leaf"), "group labels have no backing editor while leaf permissions stay independent");
    for (NSDictionary *change in @[
        @{@"row": @"first", @"field": @"parent", @"value": @"leaf"},
        @{@"row": @"nested", @"field": @"parent", @"value": @"missing"},
        @{@"row": @"nested", @"field": @"level", @"value": @2},
        @{@"row": @"first", @"field": @"expanded", @"value": @NO},
        @{@"row": @"leaf", @"field": @"expanded", @"value": @NO},
        @{@"row": @"leaf", @"field": @"label", @"value": @"Backing data"},
        @{@"row": @"later", @"field": @"expanded", @"value": @0},
        @{@"row": @"later", @"field": @"frame", @"value": @[@0, @0, @400, @0]}
    ]) {
        NSMutableDictionary *grid = Copy(valid);
        grid[@"outline"][change[@"row"]][change[@"field"]] = change[@"value"];
        Check(AXBValidateGrid(grid) != nil, "malformed outline relationships and unknown group state reject");
    }
    NSMutableDictionary *grid = Copy(valid);
    [grid[@"outline"] removeObjectForKey:@"later"];
    Check(AXBValidateGrid(grid) != nil, "outline metadata must cover every disclosed row");
    grid = Copy(valid); grid[@"rows"] = @[@"first", @"later", @"nested", @"leaf"];
    Check(AXBValidateGrid(grid) != nil, "outline subtrees cannot resume after another root");
    grid = Copy(valid); grid[@"selected"] = @[];
    Check(AXBValidateGrid(grid) != nil, "unknown selection cannot masquerade as an empty selection");
    grid = Copy(valid); grid[@"actions"][@"select"] = @YES;
    Check(AXBValidateGrid(grid) != nil, "unknown selection cannot advertise selection actions");
    grid = Copy(valid); grid[@"selectionKnown"] = @0;
    Check(AXBValidateGrid(grid) != nil, "selection knowledge must be a Boolean");
    grid = Copy(valid); grid[@"visible"] = @[@"first"]; grid[@"frames"] = @{@"first": @{@"column-1": @[@0, @0, @400, @24]}};
    Check(AXBValidateGrid(grid) != nil, "group geometry cannot expose a secondary backing cell");
    grid = Copy(valid); grid[@"focused"] = @{@"row": @"first", @"column": @"column-0", @"value": @"Leaf editor"};
    Check(AXBValidateGrid(grid) != nil, "a group cannot expose a first-leaf editor");
    grid = Copy(Descriptor(1)); grid[@"selectionKnown"] = @NO; [grid removeObjectForKey:@"selected"];
    Check(AXBValidateGrid(grid) != nil, "flat grids retain their complete selection contract");
    grid = Copy(valid); grid[@"outline"][@"later"][@"expanded"] = @YES;
    Check(AXBValidateGrid(grid) == nil && AXBValidateGridChange(valid, grid) != nil, "loaded empty expanded groups are valid and disclosure changes require a new order");
    grid[@"order"] = @2;
    Check(AXBValidateGridChange(valid, grid) == nil, "disclosure changes preserve group identity with a new order");
    grid = Copy(valid); grid[@"order"] = @2; grid[@"outline"][@"later"] = @{@"parent": @"", @"level": @0, @"kind": @"leaf"};
    Check(AXBValidateGrid(grid) == nil && AXBValidateGridChange(valid, grid) != nil, "retained row identities cannot change group semantics");
    grid[@"generation"] = @"replacement";
    Check(AXBValidateGridChange(valid, grid) == nil, "a replacement generation can change row semantics");
    AXBGrid *model = [[AXBGrid alloc] initWithNode:@"grid" descriptor:valid];
    Check([[model disclosedChildrenOfRow:@"first"] isEqual:@[@"nested"]] && [[model disclosedChildrenOfRow:@"nested"] isEqual:@[@"leaf"]],
        "model indexes direct disclosed children in native order");
    Check([[model cellForRow:@"first" column:@"column-0" now:0][@"value"] isEqual:@"Repeated"] &&
        ![model cellForRow:@"first" column:@"column-1" now:0] && [model takeRequestsAtTime:0].count == 0,
        "group labels read immediately without backing cells or cache requests");
    [model cellForRow:@"leaf" column:@"column-0" now:0];
    NSDictionary *request = [model takeRequestsAtTime:0].firstObject;
    NSMutableDictionary *page = Copy(Page(request, valid));
    for (NSMutableDictionary *row in page[@"rows"]) if (AXBGridRowIsGroup(valid, row[@"id"]))
        for (NSUInteger c = 0; c < [row[@"cells"] count]; c++) row[@"cells"][c][@"value"] = c == 0 ? valid[@"outline"][row[@"id"]][@"label"] : @"";
    Check([model acceptPage:page now:0], "mixed group and leaf pages accept only explicit label slots for groups");
    grid = Copy(valid); grid[@"outline"][@"first"][@"frame"] = @[@0, @100, @400, @24];
    Check(AXBValidateGridChange(valid, grid) == nil, "group geometry changes do not require a new logical order");
    [model update:grid];
    Check(model.cachedPageCount == 1 && [model cellForRow:@"leaf" column:@"column-0" now:0], "group movement preserves the leaf page cache");
    page[@"rows"][0][@"cells"][0][@"value"] = @"First leaf data";
    Check(![model acceptPage:page now:0], "a mixed page cannot leak a first-leaf value through a group");
    page[@"rows"][0][@"cells"][0][@"value"] = @"Repeated";
    page[@"rows"][0][@"cells"][0][@"editable"] = @YES;
    Check(![model acceptPage:page now:0], "group page slots cannot acquire an editor");
    AXBSession *session = [[AXBSession alloc] initWithIdentifier:@"unknown-outline-selection" windowID:88];
    [session exchange:@{@"snapshot": Snapshot(valid, 1)} now:0];
    Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[@"first"] now:0], "session rejects unknown outline selection independently of AX setters");
}
static void OutlineDisclosureTests(void) {
    NSMutableDictionary *grid = Outline();
    Check(!AXBGridRowAllowsDisclosure(grid, @"first"), "omitted disclosure capability remains read-only");
    grid[@"actions"] = @{@"disclose": @YES};
    Check(AXBValidateGrid(grid) == nil && AXBGridRowAllowsDisclosure(grid, @"first") &&
        !AXBGridRowAllowsDisclosure(grid, @"leaf"), "disclosure capability permits only groups independently of editing and selection");
    NSDictionary *guard = AXBGridGroupActionState(grid, @"first");
    Check(guard.count == 5 && !guard[@"frame"] && [guard[@"label"] isEqual:@"Repeated"] &&
        !AXBGridGroupActionState(grid, @"leaf"), "group action identity contains exact semantics without translated geometry");
    NSMutableDictionary *bad = Copy(grid); bad[@"actions"][@"disclose"] = @1;
    Check(AXBValidateGrid(bad) != nil, "disclosure capability rejects a numeric truth value");
    bad = Copy(Descriptor(1)); bad[@"actions"] = @{@"disclose": @YES};
    Check(AXBValidateGrid(bad) != nil, "flat grids cannot advertise disclosure");
    bad[@"actions"] = @{@"disclose": @NO};
    Check(AXBValidateGrid(bad) != nil, "a flat grid cannot silently retain an outline-only capability");
    AXBSession *session = [[AXBSession alloc] initWithIdentifier:@"outline-disclosure" windowID:89];
    [session exchange:@{@"snapshot": Snapshot(grid, 1)} now:0];
    for (id desired in @[@1, @"true", NSNull.null, @[]])
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridSetExpanded" value:@{@"row": @"first", @"expanded": desired} now:0],
            "disclosure requests require an actual Boolean");
    for (NSString *row in @[@"leaf", @"missing", @""])
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridSetExpanded" value:@{@"row": row, @"expanded": @NO} now:0],
            "disclosure requests reject leaves and unavailable targets");
    Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSetExpanded" value:@{@"row": @"first", @"expanded": @NO,
        @"generation": @"forged", @"expectedGroup": @{@"label": @"forged"}, @"backingRow": @999, @"callback": @"forged"} now:0],
        "a permitted disclosure request queues without backing coordinates");
    NSDictionary *action = [session exchange:@{@"snapshot": Snapshot(grid, 2)} now:0.1][@"action"];
    Check([action[@"operation"] isEqual:@"gridSetExpanded"] && [action[@"value"][@"generation"] isEqual:grid[@"generation"]] &&
        [action[@"value"][@"expectedGroup"] isEqual:guard] && [action[@"value"] count] == 4,
        "session overwrites forged guards and strips callback and backing-coordinate input");
    [session exchange:@{@"snapshot": Snapshot(grid, 3), @"receipt": @{@"id": action[@"id"], @"status": @"completed", @"message": @"confirmed"}} now:0.2];
    Check([session enqueueNode:@"grid" revision:@3 operation:@"gridSetExpanded" value:@{@"row": @"first", @"expanded": @YES} now:0.2],
        "an already-expanded request can reach host idempotence without toggling");
    NSMutableDictionary *moved = Copy(grid); moved[@"outline"][@"first"][@"frame"] = @[@20, @20, @400, @24];
    NSDictionary *reply = [session exchange:@{@"snapshot": Snapshot(moved, 4)} now:0.3];
    Check(!reply[@"action"] && [reply[@"result"][@"status"] isEqual:@"rejected"], "predispatch disclosure retains the strict complete table guard");
    Check([session enqueueNode:@"grid" revision:@4 operation:@"gridSetExpanded" value:@{@"row": @"first", @"expanded": @NO} now:0.3],
        "current geometry admits a new disclosure request");
    moved[@"generation"] = @"controller-replaced";
    reply = [session exchange:@{@"snapshot": Snapshot(moved, 5)} now:0.4];
    Check(!reply[@"action"] && [reply[@"result"][@"status"] isEqual:@"rejected"], "controller generation replacement rejects queued disclosure");
    moved[@"disabled"] = @[@"first"];
    [session exchange:@{@"snapshot": Snapshot(moved, 6)} now:0.5];
    Check(![session enqueueNode:@"grid" revision:@6 operation:@"gridSetExpanded" value:@{@"row": @"first", @"expanded": @NO} now:0.5],
        "disabled groups cannot receive disclosure");
    moved[@"disabled"] = @[]; moved[@"actions"] = @{@"disclose": @NO};
    [session exchange:@{@"snapshot": Snapshot(moved, 7)} now:0.6];
    Check(![session enqueueNode:@"grid" revision:@7 operation:@"gridSetExpanded" value:@{@"row": @"first", @"expanded": @NO} now:0.6],
        "removed disclosure capability cannot receive an action");
}
int main(void) {
    @autoreleasepool {
        OutlineTests();
    ProtectedTests();
        ExpectedRowTests();
        OutlineDisclosureTests();
        NSMutableDictionary *clickGrid = Copy(Descriptor(2));
        NSString *row0 = clickGrid[@"rows"][0], *row1 = clickGrid[@"rows"][1];
        clickGrid[@"selectionMode"] = @"multiple";
        clickGrid[@"actions"] = @{@"select": @YES, @"edit": @NO, @"reveal": @YES};
        clickGrid[@"columns"][0][@"selectionTarget"] = @YES;
        clickGrid[@"visible"] = @[row0, row1];
        clickGrid[@"frames"] = @{row0: @{@"column-0": @[@0, @0, @100, @24]}, row1: @{@"column-0": @[@0, @24, @100, @24]}};
        AXBSession *clickSession = [[AXBSession alloc] initWithIdentifier:@"selection-click" windowID:71];
        [clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 1)} now:0];
        Check([clickSession enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[row0, row1] now:0], "native selection captures its complete desired key set");
        NSString *clickAction = [clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 1)} now:0][@"action"][@"id"];
        NSDictionary *firstClick = @{@"action": clickAction, @"point": @[@10, @10], @"serial": @1};
        NSDictionary *secondClick = @{@"action": clickAction, @"point": @[@10, @34], @"serial": @2};
        Check([[clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 1), @"controlInput": firstClick} now:0][@"controlInput"] isEqual:firstClick], "first native selection click dispatches once");
        Check([[clickSession controlInputNode:firstClick][@"target"][@"row"] isEqual:row0], "native selection point identifies the exact requested row");
        Check(![[clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 1), @"controlInput": secondClick} now:0][@"ok"] boolValue], "selection cannot advance before native acknowledgement");
        [clickSession finishControlInput:firstClick accepted:YES];
        clickGrid[@"selected"] = @[row0];
        Check([[clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 2), @"controlInput": secondClick} now:0][@"controlInput"] isEqual:secondClick], "acknowledged selection can dispatch the next distinct step");
        Check(![clickSession controlInputNode:firstClick] && [[clickSession controlInputNode:secondClick][@"target"][@"row"] isEqual:row1], "an old step cannot act after a newer selection step");
        [clickSession finishControlInput:firstClick accepted:YES];
        Check(![clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 2)} now:0][@"controlInputResult"], "an old acknowledgement cannot finish the next step");
        [clickSession finishControlInput:secondClick accepted:YES];
        Check([[clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 2)} now:0][@"controlInputResult"][@"serial"] isEqual:@2], "native acknowledgement identifies its selection step");
        clickGrid[@"selected"] = @[row0, row1];
        NSDictionary *redundantClick = @{@"action": clickAction, @"point": @[@10, @34], @"serial": @3};
        [clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 3), @"controlInput": redundantClick} now:0];
        Check(![clickSession controlInputNode:redundantClick], "a satisfied desired selection cannot receive another toggle");
        for (id serial in @[@0, @(-1), @YES, @1.5, @10001])
            Check(AXBValidateEnvelope(@{@"snapshot": Snapshot(clickGrid, 3), @"controlInput": @{@"action": clickAction, @"point": @[@10, @10], @"serial": serial}}) != nil, "selection serial rejects malformed and unbounded values");
        clickGrid[@"selected"] = @[row1];
        clickGrid[@"selectionMode"] = @"single";
        clickSession = [[AXBSession alloc] initWithIdentifier:@"single-selection-clear" windowID:72];
        [clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 1)} now:0];
        Check([clickSession enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[] now:0], "single-selection list accepts clearing its selected row");
        clickAction = [clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 1)} now:0][@"action"][@"id"];
        NSDictionary *clearClick = @{@"action": clickAction, @"point": @[@10, @34], @"serial": @1};
        [clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 1), @"controlInput": clearClick} now:0];
        Check([[clickSession controlInputNode:clearClick][@"toggleSelection"] boolValue], "clearing single selection uses the native command-click toggle");
        clickGrid[@"generation"] = @"replacement-list";
        [clickSession exchange:@{@"snapshot": Snapshot(clickGrid, 2)} now:0];
        Check(![clickSession controlInputNode:clearClick], "replacing the grid retires an in-flight selection click");
        NSDictionary *descriptor = Descriptor(50000);
        NSMutableDictionary *locatorGrid = Copy(Descriptor(2));
        locatorGrid[@"columns"][0][@"automationKey"] = @"Description";
        Check(AXBValidateGrid(locatorGrid) == nil, "grid columns accept an optional readable locator key");
        locatorGrid[@"columns"][1][@"automationKey"] = @"Description";
        Check(AXBValidateGrid(locatorGrid) != nil, "duplicate public column keys are rejected");
        locatorGrid[@"columns"][1][@"automationKey"] = @"";
        Check(AXBValidateGrid(locatorGrid) != nil, "empty public column keys are rejected");
        NSMutableDictionary *headerGrid = Copy(Descriptor(0));
        NSMutableDictionary *header = [@{@"visible": @YES, @"enabled": @YES, @"press": @YES, @"sortable": @YES, @"sort": @"ascending"} mutableCopy];
        headerGrid[@"columns"][0][@"header"] = header;
        headerGrid[@"headers"] = @{@"column-0": @[@0, @0, @120, @24]};
        headerGrid[@"headerHeight"] = @24;
        Check(AXBValidateGrid(headerGrid) == nil, "empty grids retain their actionable sort headers");
        header[@"sort"] = @"guessed";
        Check(AXBValidateGrid(headerGrid) != nil, "header sort direction must be a known displayed state");
        header[@"sort"] = @"ascending";
        header[@"press"] = @1;
        Check(AXBValidateGrid(headerGrid) != nil, "header capabilities require real booleans");
        header[@"press"] = @YES;
        AXBSession *headerSession = [[AXBSession alloc] initWithIdentifier:@"header-test" windowID:20];
        NSDictionary *headerSnapshot = Snapshot(headerGrid, 1);
        Check([[headerSession exchange:@{@"snapshot": headerSnapshot} now:0][@"ok"] boolValue], "empty header snapshot publishes");
        Check([headerSession enqueueNode:@"grid" revision:@1 operation:@"gridHeaderPress" value:@{@"column": @"column-0"} now:0], "sort header activation requires no row or editable cell");
        NSDictionary *headerAction = [headerSession exchange:@{@"snapshot": headerSnapshot} now:0][@"action"];
        Check([headerAction[@"value"][@"expectedHeader"] isEqual:header], "header request captures its displayed state");
        NSDictionary *headerInput = @{@"action": headerAction[@"id"], @"point": @[@60, @12]};
        Check([[headerSession exchange:@{@"snapshot": headerSnapshot, @"controlInput": headerInput} now:0][@"controlInput"] isEqual:headerInput] && [headerSession controlInputNode:headerInput] != nil, "native header click stays inside its own header");
        Check(![headerSession exchange:@{@"snapshot": headerSnapshot, @"controlInput": headerInput} now:0][@"controlInput"], "header activation dispatches once");
        NSMutableDictionary *hiddenHeaderGrid = Copy(headerGrid);
        hiddenHeaderGrid[@"order"] = @2;
        hiddenHeaderGrid[@"columns"][0][@"header"][@"visible"] = @NO;
        Check([[headerSession exchange:@{@"snapshot": Snapshot(hiddenHeaderGrid, 2)} now:0][@"ok"] boolValue] && ![headerSession controlInputNode:headerInput], "hidden header cancels native input before delivery");
        [headerSession invalidate];
        headerSession = [[AXBSession alloc] initWithIdentifier:@"header-reveal-disabled" windowID:21];
        headerGrid[@"actions"] = @{@"select": @NO, @"edit": @NO, @"reveal": @NO};
        [headerSession exchange:@{@"snapshot": Snapshot(headerGrid, 1)} now:0];
        Check(![headerSession enqueueNode:@"grid" revision:@1 operation:@"gridHeaderReveal" value:@{@"column": @"column-0"} now:0], "header reveal rejects a grid without reveal capability");
        Check([headerSession enqueueNode:@"grid" revision:@1 operation:@"gridHeaderPress" value:@{@"column": @"column-0"} now:0], "disabling reveal preserves independent header activation");
        [headerSession invalidate];
        headerSession = [[AXBSession alloc] initWithIdentifier:@"header-reveal-enabled" windowID:22];
        headerGrid[@"actions"] = @{@"select": @NO, @"edit": @NO, @"reveal": @YES};
        [headerSession exchange:@{@"snapshot": Snapshot(headerGrid, 1)} now:0];
        Check([headerSession enqueueNode:@"grid" revision:@1 operation:@"gridHeaderReveal" value:@{@"column": @"column-0"} now:0], "header reveal accepts an explicit reveal capability");
        [headerSession invalidate];
        NSMutableDictionary *geometry = Copy(Descriptor(2));
        NSMutableArray *columnExtents = [NSMutableArray new];
        for (NSUInteger column = 0; column < 24; column++) [columnExtents addObject:@[@(column * 120), @120]];
        geometry[@"layout"] = @{@"rows": @[@[@(-2000000), @24], @[@2000000, @37]], @"columns": columnExtents};
        Check(AXBValidateGrid(geometry) == nil, "real offscreen layout supports large coordinates and variable row heights");
        NSMutableDictionary *badGeometry = Copy(geometry);
        [badGeometry[@"layout"][@"rows"] removeLastObject];
        Check(AXBValidateGrid(badGeometry) != nil, "layout must cover every logical row");
        badGeometry = Copy(geometry); badGeometry[@"layout"][@"columns"][0][1] = @0;
        Check(AXBValidateGrid(badGeometry) != nil, "zero-sized logical cells cannot masquerade as navigable layout");
        badGeometry = Copy(geometry); badGeometry[@"layout"][@"rows"][0][0] = @YES;
        Check(AXBValidateGrid(badGeometry) != nil, "layout coordinates reject booleans");
        badGeometry = Copy(geometry); badGeometry[@"layout"][@"rows"][0][0] = @1000000001;
        Check(AXBValidateGrid(badGeometry) != nil, "logical geometry retains a finite size bound");
        // Rows of one height: two numbers describe every row, however many there are.
        NSMutableDictionary *uniform = Copy(geometry);
        uniform[@"layout"] = [@{@"uniformRows": @[@(-2000), @18], @"columns": columnExtents} mutableCopy];
        Check(AXBValidateGrid(uniform) == nil, "uniform rows describe every logical row with one origin and height");
        badGeometry = Copy(uniform); badGeometry[@"layout"][@"rows"] = geometry[@"layout"][@"rows"];
        Check(AXBValidateGrid(badGeometry) != nil, "uniform rows cannot also list rows");
        NSMutableDictionary *mixed = Copy(uniform);
        mixed[@"layout"][@"shownRows"] = @{@"first": @1, @"extents": @[@[@10, @40], @[@50, @18]]};
        NSMutableDictionary *one = Copy(mixed);
        one[@"layout"][@"shownRows"] = @{@"first": @1, @"extents": @[@[@10, @40]]};
        Check(AXBValidateGrid(one) == nil, "rows on screen may give their own heights");
        Check([AXBGridUniformRow(mixed[@"layout"], 1) isEqual:@[@10, @40]] && [AXBGridUniformRow(mixed[@"layout"], 2) isEqual:@[@50, @18]] &&
              [AXBGridUniformRow(mixed[@"layout"], 0) isEqual:@[@(-8), @18]] && [AXBGridUniformRow(mixed[@"layout"], 3) isEqual:@[@68, @18]],
              "rows on screen are exact, and the others follow from them without overlapping");
        mixed[@"layout"][@"shownRows"] = @{@"first": @([uniform[@"rows"] count] - 1), @"extents": @[@[@10, @40], @[@50, @18]]};
        Check(AXBValidateGrid(mixed) != nil, "rows on screen must be among the rows");
        mixed[@"layout"][@"shownRows"] = @{@"first": @1, @"extents": @[@[@10, @0]]};
        Check(AXBValidateGrid(mixed) != nil, "a row on screen must have a height");
        badGeometry = Copy(uniform); badGeometry[@"layout"][@"uniformRows"] = @[@0, @0];
        Check(AXBValidateGrid(badGeometry) != nil, "uniform rows need a positive height");
        badGeometry = Copy(uniform); badGeometry[@"layout"][@"uniformRows"] = @[@0];
        Check(AXBValidateGrid(badGeometry) != nil, "uniform rows are exactly an origin and a height");
        badGeometry = Copy(uniform); badGeometry[@"layout"][@"uniformRows"] = @[@0, @YES];
        Check(AXBValidateGrid(badGeometry) != nil, "uniform rows reject booleans");
        badGeometry = Copy(uniform); badGeometry[@"layout"][@"uniformRows"] = @[@999999000, @1000];
        Check(AXBValidateGrid(badGeometry) != nil, "uniform rows keep the last row within the coordinate bound");
        {
            NSMutableDictionary *compact = Copy(Descriptor(2)); [compact removeObjectForKey:@"rows"]; compact[@"rowCount"] = @2000;
            [compact removeObjectForKey:@"visible"]; [compact removeObjectForKey:@"selected"]; [compact removeObjectForKey:@"frames"];
            compact[@"selected"] = @[@"1500"]; compact[@"visible"] = @[];
            NSDictionary *envelope = @{@"snapshot": @{@"nodes": @[@{@"id": @"grid", @"grid": compact}], @"changed": @[@{@"id": @"grid", @"grid": compact}]}};
            NSDictionary *expanded = AXBExpandGridRows(envelope);
            NSArray *rows = expanded[@"snapshot"][@"nodes"][0][@"grid"][@"rows"];
            Check(rows.count == 2000 && [rows[0] isEqual:@"1"] && [rows[1999] isEqual:@"2000"] && !expanded[@"snapshot"][@"nodes"][0][@"grid"][@"rowCount"],
                  "a positional row count expands to the keys 1 to N");
            Check(AXBValidateGrid(expanded[@"snapshot"][@"nodes"][0][@"grid"]) == nil, "an expanded positional grid validates");
            Check(expanded[@"snapshot"][@"changed"][0][@"grid"][@"rows"] == rows, "changed nodes expand too, sharing one key array per count");
            Check(AXBValidateGrid(compact) != nil, "an unexpanded row count is rejected");
            NSMutableDictionary *both = Copy(compact); both[@"rows"] = @[@"1"];
            Check(AXBExpandGridRows(@{@"snapshot": @{@"nodes": @[@{@"id": @"g", @"grid": both}]}})[@"snapshot"][@"nodes"][0][@"grid"][@"rowCount"] != nil, "a row count beside explicit rows is left to be rejected");
            NSMutableDictionary *negative = Copy(compact); negative[@"rowCount"] = @(-1);
            Check(AXBValidateGrid(AXBExpandGridRows(@{@"snapshot": @{@"nodes": @[@{@"id": @"g", @"grid": negative}]}})[@"snapshot"][@"nodes"][0][@"grid"]) != nil, "a negative row count is rejected");
            Check(AXBExpandGridRows(@{@"snapshot": @{@"unchanged": @YES}}) != nil, "an envelope without nodes passes through");
            NSMutableDictionary *huge = Copy(compact); huge[@"rowCount"] = @600000;
            NSDictionary *twice = AXBExpandGridRows(@{@"snapshot": @{@"nodes": @[@{@"id": @"a", @"grid": huge}, @{@"id": @"b", @"grid": huge}]}});
            Check(twice[@"snapshot"][@"nodes"][0][@"grid"][@"rows"] && twice[@"snapshot"][@"nodes"][1][@"grid"][@"rowCount"] &&
                  AXBValidateGrid(twice[@"snapshot"][@"nodes"][1][@"grid"]) != nil, "expanded rows are bounded across an envelope's nodes");
        }
        AXBSession *session = [[AXBSession alloc] initWithIdentifier:@"grid-test" windowID:1];
        NSDictionary *snapshot = Snapshot(descriptor, 1);
        Check([[session exchange:@{@"snapshot": snapshot} now:0][@"ok"] boolValue], "50,000 logical rows fit independently of the ordinary node budget");
        AXBGrid *grid = [session gridForNode:@"grid"];
        Check(grid.active && [grid.descriptor[@"rows"] count] == 50000 && grid.cachedPageCount == 0, "complete order needs no cell-value allocation");
        Check([grid indexOfRow:@"row-49999"] == 49999 && [grid indexOfColumn:@"column-23"] == 23, "last offscreen row and column remain addressable");
        Check(![grid cachedCellForRow:@"row-49999" column:@"column-23"] && ![grid takeRequestsAtTime:1].count, "cache-only inspection never requests a missing page");
        Check([grid cellForRow:@"row-49999" column:@"column-23" now:1] == nil, "unloaded cell is unknown rather than an empty value");
        (void)[grid cellForRow:@"row-49998" column:@"column-22" now:1];
        (void)[grid cellForRow:@"row-25000" column:@"column-8" now:1];
        (void)[grid cellForRow:@"row-00000" column:@"column-0" now:1];
        Check([session enqueueNode:@"button" revision:@1 operation:@"press" value:nil now:1], "read requests do not occupy action queue");
        NSDictionary *reply = [session exchange:@{@"snapshot": snapshot} now:1];
        NSArray *requests = reply[@"gridRequests"];
        Check(requests.count == 3 && reply[@"action"] != nil, "deduplicated beginning middle and end pages accompany the normal action");
        NSMutableArray *pages = [NSMutableArray new];
        for (NSDictionary *request in requests) [pages addObject:Page(request, descriptor)];
        NSDictionary *receipt = @{@"id": reply[@"action"][@"id"], @"status": @"completed", @"message": @""};
        Check([[session exchange:@{@"snapshot": snapshot, @"gridPages": pages, @"receipt": receipt} now:1.1][@"ok"] boolValue], "page values publish without fabricating a new form revision");
        Check([[grid cellForRow:@"row-49999" column:@"column-23" now:1.2][@"value"] isEqual:@"row-49999 / column-23"], "far cell reads its own stable key and column");
        Check(grid.cachedPageCount == 3 && [grid takeRequestsAtTime:1.2].count == 0, "current pages do not cause redundant requests");
        Check([[grid cachedCellForRow:@"row-49999" column:@"column-23"][@"value"] isEqual:@"row-49999 / column-23"] && ![grid takeRequestsAtTime:2].count, "cache-only inspection reads a loaded value without scheduling refresh");
        (void)[grid cellForRow:@"row-49999" column:@"column-23" now:2];
        Check([grid takeRequestsAtTime:2].count == 1, "stale cached values request refresh while remaining readable");

        // A host that asks whether a client wants values reads its database for a client, not for
        // the bridge's own warming of the cells on screen.
        {
            NSMutableDictionary *first = [descriptor mutableCopy]; first[@"values"] = @1;
            AXBGrid *held = [[AXBGrid alloc] initWithNode:@"grid" descriptor:first];
            NSDictionary *(^answer)(NSDictionary *, NSNumber *, NSDictionary *) = ^(NSDictionary *request, NSNumber *serial, NSDictionary *from) {
                NSMutableDictionary *page = [Page(request, from) mutableCopy]; page[@"values"] = serial; return (NSDictionary *)page;
            };
            Check(![held admitClientRequests], "no client has asked yet");
            AXBWithoutClientReads(^{ (void)[held cellForRow:@"row-00000" column:@"column-0" now:0]; });
            Check(![held admitClientRequests], "warming visible cells is not a client's request");
            NSArray *warm = [held takeRequestsAtTime:0];
            Check(warm.count == 1 && [held acceptPage:answer(warm[0], @1, first) now:0], "warming still reads its page");
            (void)[held cellForRow:@"row-00000" column:@"column-0" now:0.4];
            Check(![held admitClientRequests] && !held.hasQueuedRequests, "a value read under half a second ago is current for a client");
            (void)[held cellForRow:@"row-00000" column:@"column-0" now:1];
            Check([held takeRequestsAtTime:1].count == 0 && held.hasQueuedRequests, "a client's request the host does not know of yet waits");
            Check([held admitClientRequests], "a client's request for an old value is reported");
            NSArray *asked = [held takeRequestsAtTime:1];
            Check(asked.count == 1, "a reported request is taken");
            Check(![held admitClientRequests], "a request that was taken is not reported again");
            NSMutableDictionary *second = [first mutableCopy]; second[@"values"] = @2;
            [held update:second];
            Check([held cachedCellForRow:@"row-00000" column:@"column-0"] != nil, "rows read again keep their earlier values readable");
            Check([held acceptPage:answer(asked[0], @1, first) now:1], "a page of the earlier read is accepted");
            AXBWithoutClientReads(^{ (void)[held cellForRow:@"row-00000" column:@"column-0" now:1.1]; });
            NSArray *again = [held takeRequestsAtTime:1.1];
            Check(again.count == 1, "a page of the earlier read is due again at once");
            Check([held acceptPage:answer(again[0], @2, second) now:1.2] && !held.cacheSnapshot[@"pages"][0][@"values"], "the later page is stored without its serial");
            AXBWithoutClientReads(^{ (void)[held cellForRow:@"row-00000" column:@"column-0" now:1.3]; });
            Check(!held.hasQueuedRequests, "a page of the current read is current");
            // Warming by the form's last change leaves a current page alone however old it is, but not
            // one whose rows were read again since; neither is a client's request.
            NSMutableDictionary *third = [second mutableCopy]; third[@"values"] = @3;
            AXBWithoutClientReads(^{ [held warmRow:@"row-00000" column:@"column-0" since:1 now:20]; });
            Check(!held.hasQueuedRequests, "a page read since the form last changed is not warmed again");
            [held update:third];
            AXBWithoutClientReads(^{ [held warmRow:@"row-00000" column:@"column-0" since:1 now:20]; });
            Check(held.hasQueuedRequests && ![held admitClientRequests], "rows read again are warmed again, and not for a client");
            Check([held takeRequestsAtTime:20].count == 1, "the warmed page is taken");
            // A client polling one cell asks again while the host describes the form. The host already
            // knows of that request, so it is taken; one for another page still waits.
            AXBGrid *polled = [[AXBGrid alloc] initWithNode:@"grid" descriptor:first];
            (void)[polled cellForRow:@"row-00000" column:@"column-0" now:0];
            Check([polled admitClientRequests], "a polling client's first request is reported");
            (void)[polled cellForRow:@"row-00000" column:@"column-0" now:0.01];
            (void)[polled cellForRow:@"row-00020" column:@"column-0" now:0.02];
            NSArray *taken = [polled takeRequestsAtTime:0.03];
            Check(taken.count == 1 && [taken[0][@"row"] isEqual:@0], "asking again for a reported request does not hold it back");
            Check(polled.hasQueuedRequests && [polled admitClientRequests] && [polled takeRequestsAtTime:0.04].count == 1, "a request for another page is reported before it is taken");
            // The host is told of a request, but its description is refused and takes nothing. The next
            // one must be told again, or it would answer from rows it has not read again.
            for (NSNumber *repeats in @[@YES, @NO]) {
                AXBSession *missed = [[AXBSession alloc] initWithIdentifier:@"missed-test" windowID:1];
                [missed exchange:@{@"snapshot": Snapshot(first, 1)} now:0];
                AXBGrid *grid = [missed gridForNode:@"grid"];
                (void)[grid cellForRow:@"row-00000" column:@"column-0" now:0.1];
                Check([missed admitClientGridRequests], "a request is reported to the description that will be refused");
                if (repeats.boolValue) (void)[grid cellForRow:@"row-00000" column:@"column-0" now:0.11];
                Check(![[missed exchange:@{@"snapshot": @{}} now:0.2][@"ok"] boolValue] && grid.hasQueuedRequests, "a refused description takes no request");
                Check([missed admitClientGridRequests], repeats.boolValue ? "a request asked again during a refused description is reported to the next" :
                      "a request not asked again during a refused description is reported to the next");
                if (repeats.boolValue) (void)[grid cellForRow:@"row-00000" column:@"column-0" now:0.31];
                Check([[missed exchange:@{@"snapshot": Snapshot(first, 2)} now:0.4][@"gridRequests"] count] == 1, repeats.boolValue ?
                      "the next description takes the request, asked again or not" : "the next description takes the request");
                Check(![missed admitClientGridRequests], "the request is not reported once taken");
            }
            // A page read before the client asked arrives after its request is reported: the same
            // exchange still takes the request, as the page holds the earlier values.
            for (NSNumber *repeats in @[@YES, @NO]) {
                AXBSession *late = [[AXBSession alloc] initWithIdentifier:@"late-test" windowID:1];
                [late exchange:@{@"snapshot": Snapshot(first, 1)} now:0];
                AXBGrid *grid = [late gridForNode:@"grid"];
                (void)[grid cellForRow:@"row-00000" column:@"column-0" now:0.1];
                (void)[late admitClientGridRequests];
                NSDictionary *earlier = [late exchange:@{@"snapshot": Snapshot(first, 2)} now:0.2][@"gridRequests"][0];
                (void)[grid cellForRow:@"row-00000" column:@"column-0" now:3.5];
                Check([late admitClientGridRequests], "a request made after an unanswered one expired is reported");
                if (repeats.boolValue) (void)[grid cellForRow:@"row-00000" column:@"column-0" now:3.51];
                NSDictionary *reply = [late exchange:@{@"snapshot": Snapshot(second, 3), @"gridPages": @[answer(earlier, @1, first)]} now:3.6];
                Check([reply[@"ok"] boolValue] && [grid cachedCellForRow:@"row-00000" column:@"column-0"], "the earlier page is accepted and readable");
                Check([reply[@"gridRequests"] count] == 1, repeats.boolValue ? "an earlier page does not answer a reported request asked again" :
                      "an earlier page does not answer a reported request");
                Check([[late exchange:@{@"snapshot": Snapshot(second, 4), @"gridPages": @[answer(earlier, @2, second)]} now:3.7][@"ok"] boolValue] &&
                      !grid.hasQueuedRequests, "the page of the current read answers it");
            }
            // An action queued on the grid still runs once the rows have been read again.
            AXBSession *acting = [[AXBSession alloc] initWithIdentifier:@"values-test" windowID:1];
            second[@"actions"] = @{@"select": @YES}; first[@"actions"] = @{@"select": @YES};
            [acting exchange:@{@"snapshot": Snapshot(first, 1)} now:0];
            Check([acting enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[@"row-00000"] now:0], "a selection is queued on the grid");
            NSDictionary *acted = [acting exchange:@{@"snapshot": Snapshot(second, 2)} now:0.2];
            Check(acted[@"action"] && !acted[@"result"], "rows read again do not void a queued action");
            second[@"values"] = @-1;
            Check(AXBValidateGrid(second) != nil, "an invalid value serial is rejected");
        }

        NSMutableDictionary *invalidPage = Copy(pages[0]);
        invalidPage[@"rows"][0][@"id"] = @"different-record";
        Check(![[session exchange:@{@"snapshot": snapshot, @"gridPages": @[invalidPage]} now:2][@"ok"] boolValue], "wrong row identity rejects a page atomically");
        Check([[grid cellForRow:@"row-49999" column:@"column-23" now:2][@"value"] isEqual:@"row-49999 / column-23"], "rejected page cannot damage the prior cache");
        NSMutableDictionary *changed = Copy(descriptor);
        [changed[@"rows"] exchangeObjectAtIndex:0 withObjectAtIndex:49999];
        Check(![[session exchange:@{@"snapshot": Snapshot(changed, 2)} now:2][@"ok"] boolValue], "reordering requires a new grid order");
        changed[@"order"] = @2;
        Check([[session exchange:@{@"snapshot": Snapshot(changed, 2), @"gridPages": pages} now:2][@"ok"] boolValue], "stale in-flight pages are ignored after a legitimate sort");
        Check([session gridForNode:@"grid"] == grid && [grid indexOfRow:@"row-49999"] == 0 && grid.cachedPageCount == 0, "stable row survives reorder while positional value cache retires");
        changed[@"order"] = @1;
        Check(![[session exchange:@{@"snapshot": Snapshot(changed, 3)} now:3][@"ok"] boolValue], "grid order cannot go backwards");
        changed[@"generation"] = @"replacement";
        Check([[session exchange:@{@"snapshot": Snapshot(changed, 3)} now:3][@"ok"] boolValue], "replacement can start an independent order sequence");
        Check(!grid.active && [grid indexOfRow:@"row-49999"] == NSNotFound, "retained old grid cannot act on replacement data");
        grid = [session gridForNode:@"grid"];
        Check(grid.active && [grid takeRequestsAtTime:3].count == 0, "replacement has an independent request queue");

        // An eager AX client can ask for many cells. Bound work in flight and
        // cache allocation, while preserving access to the complete order.
        for (NSUInteger batch = 0; batch < 40; batch++) {
            NSString *key = changed[@"rows"][batch * 16];
            (void)[grid cellForRow:key column:@"column-0" now:10 + batch];
            for (NSDictionary *request in [grid takeRequestsAtTime:10 + batch]) Check([grid acceptPage:Page(request, changed) now:10 + batch], "requested cache page accepted");
        }
        Check(grid.cachedPageCount == 32 && [grid indexOfRow:@"row-49999"] == 0, "eviction bounds values without dropping logical row identity");
        for (NSUInteger index = 1000; index < 2000; index += 16) (void)[grid cellForRow:changed[@"rows"][index] column:@"column-0" now:100];
        Check([grid takeRequestsAtTime:100].count == 8, "burst reads request at most eight pages");
        for (NSUInteger index = 3000; index < 4000; index += 16) (void)[grid cellForRow:changed[@"rows"][index] column:@"column-0" now:100];
        Check([grid takeRequestsAtTime:100].count == 0, "outstanding requests also count against the work bound");
        (void)[grid cellForRow:changed[@"rows"][3000] column:@"column-0" now:104];
        Check([grid takeRequestsAtTime:104].count == 1, "lost page response can retry after bounded expiry");

        std::vector<std::thread> threads;
        for (NSUInteger n = 0; n < 8; n++) threads.emplace_back([grid, changed, n] {
            @autoreleasepool { for (NSUInteger i = 0; i < 100; i++) (void)[grid cellForRow:changed[@"rows"][n * 100 + i] column:@"column-1" now:200]; }
        });
        for (auto &thread : threads) thread.join();
        Check([grid takeRequestsAtTime:200].count <= 8, "concurrent readers retain the same bounded request queue");
        [session invalidate];
        Check(!grid.active && [grid takeRequestsAtTime:300].count == 0 && [grid cellForRow:@"row-00000" column:@"column-0" now:300] == nil, "session closure retires retained values and requests");

        changed = Copy(Descriptor(19));
        changed[@"actions"] = @{@"select": @YES, @"reveal": @YES, @"edit": @YES};
        changed[@"columns"][0][@"editable"] = @YES;
        session = [[AXBSession alloc] initWithIdentifier:@"grid-actions" windowID:2];
        snapshot = Snapshot(changed, 1);
        Check([[session exchange:@{@"snapshot": snapshot} now:0][@"ok"] boolValue], "grid action capabilities accepted");
        grid = [session gridForNode:@"grid"];
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridEdit" value:@{@"row": @"row-00000", @"column": @"column-0"} now:1], "uncached edit capability cannot authorize entry");
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridReveal" value:@{@"row": @"missing", @"column": @"column-0"} now:1], "unknown row cannot be revealed");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridReveal" value:@{@"row": @"row-00018", @"column": @"column-23"} now:1], "real reveal may target an uncached offscreen cell");
        reply = [session exchange:@{@"snapshot": snapshot} now:1];
        receipt = @{@"id": reply[@"action"][@"id"], @"status": @"completed", @"message": @""};
        Check([[session exchange:@{@"snapshot": snapshot, @"receipt": receipt} now:1.1][@"ok"] boolValue], "reveal still requires the provider's completion receipt");
        requests = [grid takeRequestsAtTime:1.1];
        // The attempted edit already requested this page; it may have been
        // handed to the provider with the reveal reply.
        NSDictionary *request = requests.count ? requests[0] : reply[@"gridRequests"][0];
        NSMutableDictionary *editablePage = Copy(Page(request, changed));
        editablePage[@"rows"][0][@"cells"][0][@"editable"] = @YES;
        Check([[session exchange:@{@"snapshot": snapshot, @"gridPages": @[editablePage]} now:1.2][@"ok"] boolValue], "live provider publishes an editable cell");
        NSMutableDictionary *edit = [@{@"row": @"row-00000", @"column": @"column-0", @"text": @"New value"} mutableCopy];
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSetValue" value:edit now:1.3], "known enterable cell accepts real-editor request");
        edit[@"text"] = @"Changed behind queue";
        reply = [session exchange:@{@"snapshot": snapshot} now:1.4];
        Check([reply[@"action"][@"value"][@"text"] isEqual:@"New value"] && [reply[@"action"][@"value"][@"expectedValue"] isEqual:@"row-00000 / column-0"], "queued edit owns immutable text and supplies live-value precondition");
        receipt = @{@"id": reply[@"action"][@"id"], @"status": @"rejected", @"message": @"Existing validation rejected entry"};
        Check([[session exchange:@{@"snapshot": snapshot, @"receipt": receipt} now:1.5][@"ok"] boolValue], "existing validation can reject an accepted editor request");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridEdit" value:edit now:1.6], "new cell editor action can queue after rejection");
        editablePage[@"rows"][0][@"cells"][0][@"value"] = @"Updated by another UI event";
        reply = [session exchange:@{@"snapshot": snapshot, @"gridPages": @[editablePage]} now:1.7];
        Check(reply[@"action"] == nil && [reply[@"result"][@"status"] isEqual:@"rejected"], "changed cached cell rejects an edit before dispatch");
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[@"row-00000", @"row-00000"] now:2], "logical selection rejects duplicate identities");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[@"row-00018"] now:2], "selection is not limited to the viewport");
        [session invalidate];

        // Typed controls never accept text-editor operations, and a retained
        // checkbox state cannot toggle a value changed before dispatch.
        NSMutableDictionary *widgetPage = Copy(editablePage);
        NSMutableDictionary *widget = widgetPage[@"rows"][0][@"cells"][0];
        widget[@"role"] = @"checkbox"; widget[@"checked"] = @2; widget[@"label"] = @"Approved";
        Check(AXBValidateGridPage(widgetPage) == nil, "mixed checkbox page accepts a typed state");
        for (id invalid in @[@YES, @(-1), @3, @0.5, @"1", NSNull.null]) {
            widget[@"checked"] = invalid;
            Check(AXBValidateGridPage(widgetPage) != nil, "checkbox state rejects nonintegral and out-of-range data");
        }
        widget[@"checked"] = @2;
        widget[@"focusable"] = @1;
        Check(AXBValidateGridPage(widgetPage) != nil, "cell focus capability rejects a numeric stand-in for a boolean");
        widget[@"focusable"] = @NO;
        session = [[AXBSession alloc] initWithIdentifier:@"grid-widgets" windowID:9];
        NSMutableDictionary *widgetGeometry = Copy(changed);
        widgetGeometry[@"visible"] = @[@"row-00000"];
        widgetGeometry[@"frames"] = @{@"row-00000": @{@"column-0": @[@10, @20, @100, @28]}};
        snapshot = Snapshot(widgetGeometry, 1);
        Check([[session exchange:@{@"snapshot": snapshot, @"gridPages": @[widgetPage]} now:0][@"ok"] boolValue], "typed checkbox enters the live cache");
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridEdit" value:edit now:0.1], "a non-focusable checkbox cannot activate through a focus request");
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridSetValue" value:edit now:0.1], "checkbox rejects string assignment through the text editor");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridPress" value:edit now:0.1], "checkbox accepts its native activation");
        reply = [session exchange:@{@"snapshot": snapshot} now:0.2];
        Check([reply[@"action"][@"value"][@"expectedCell"][@"checked"] isEqual:@2], "checkbox action carries its exact observed state");
        NSString *widgetAction = reply[@"action"][@"id"];
        for (id point in @[@[@YES, @30], @[@20], @[@20, NSNull.null], @"20,30"])
            Check(AXBValidateEnvelope(@{@"snapshot": snapshot, @"controlInput": @{@"action": widgetAction, @"point": point}}) != nil, "native grid point rejects malformed coordinates");
        Check(![[session exchange:@{@"snapshot": snapshot, @"controlInput": @{@"action": widgetAction}} now:0.2][@"ok"] boolValue], "grid activation requires its own cell point");
        NSDictionary *outsideInput = @{@"action": widgetAction, @"point": @[@110, @30]};
        Check([[session exchange:@{@"snapshot": snapshot, @"controlInput": outsideInput} now:0.2][@"ok"] boolValue] && ![session controlInputNode:outsideInput], "a point outside its clipped cell rejects input without disabling the session");
        [session finishControlInput:outsideInput accepted:NO];
        Check(![[session exchange:@{@"snapshot": snapshot} now:0.2][@"controlInputResult"][@"accepted"] boolValue], "out-of-bounds native input has an explicit failed acknowledgement");
        [session exchange:@{@"snapshot": snapshot, @"receipt": @{@"id": widgetAction, @"status": @"rejected", @"message": @"moved"}} now:0.2];
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridPress" value:edit now:0.2], "a rejected point leaves subsequent actions available");
        reply = [session exchange:@{@"snapshot": snapshot} now:0.2]; widgetAction = reply[@"action"][@"id"];
        NSDictionary *widgetInput = @{@"action": widgetAction, @"point": @[@21, @34]};
        NSDictionary *widgetEnvelope = @{@"snapshot": snapshot, @"controlInput": widgetInput};
        Check([[session exchange:widgetEnvelope now:0.2][@"controlInput"] isEqual:widgetInput], "grid activation requests a single native click");
        Check([session controlInputNode:widgetInput][@"target"] != nil, "native click identifies its exact live grid cell");
        Check(![session exchange:widgetEnvelope now:0.2][@"controlInput"], "grid input replay cannot duplicate activation");
        Check(![[session exchange:@{@"snapshot": snapshot, @"controlInput": @{@"action": widgetAction, @"point": @[@22, @34]}} now:0.2][@"ok"] boolValue], "input replay cannot move its click to another point");
        [session finishControlInput:widgetInput accepted:YES];
        Check([[session exchange:widgetEnvelope now:0.2][@"controlInputResult"][@"accepted"] boolValue] && ![session controlInputNode:widgetInput], "native completion acknowledges once and prevents reinjection");
        receipt = @{@"id": reply[@"action"][@"id"], @"status": @"completed", @"message": @"changed"};
        (void)[session exchange:@{@"snapshot": snapshot, @"receipt": receipt} now:0.3];
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridPress" value:edit now:0.4], "second checkbox request queues independently");
        widget[@"checked"] = @1;
        reply = [session exchange:@{@"snapshot": snapshot, @"gridPages": @[widgetPage]} now:0.5];
        Check(!reply[@"action"] && [reply[@"result"][@"status"] isEqual:@"rejected"], "changed checkbox state rejects an undelivered toggle");
        widget[@"role"] = @"popup";
        [widget removeObjectForKey:@"focusable"];
        Check(AXBValidateGridPage(widgetPage) != nil, "popup cannot carry a checkbox state");
        [widget removeObjectForKey:@"checked"];
        Check([[session exchange:@{@"snapshot": snapshot, @"gridPages": @[widgetPage]} now:0.6][@"ok"] boolValue], "popup typed page publishes");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridEdit" value:edit now:0.7], "popup can receive focus without a text selection");
        [session invalidate];
        session = [[AXBSession alloc] initWithIdentifier:@"grid-widget-race" windowID:10];
        [session exchange:@{@"snapshot": snapshot, @"gridPages": @[widgetPage]} now:0];
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridPress" value:edit now:0.1], "popup can request guarded native input");
        widgetAction = [session exchange:@{@"snapshot": snapshot} now:0.2][@"action"][@"id"];
        widgetInput = @{@"action": widgetAction, @"point": @[@50, @34]};
        [session exchange:@{@"snapshot": snapshot, @"controlInput": widgetInput} now:0.2];
        widget[@"value"] = @"Changed before the mouse event";
        [session exchange:@{@"snapshot": snapshot, @"gridPages": @[widgetPage]} now:0.3];
        Check(![session controlInputNode:widgetInput], "cell value changes after host dispatch still cancel native input");
        [session invalidate];
        session = [[AXBSession alloc] initWithIdentifier:@"grid-widget-tracking" windowID:11];
        [session exchange:@{@"snapshot": snapshot, @"gridPages": @[widgetPage]} now:0];
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridPress" value:edit now:0.1], "popup tracking fixture queues activation");
        widgetAction = [session exchange:@{@"snapshot": snapshot} now:0.2][@"action"][@"id"];
        widgetInput = @{@"action": widgetAction, @"point": @[@50, @34]};
        [session exchange:@{@"snapshot": snapshot, @"controlInput": widgetInput} now:0.2];
        [session noteMenuForControlInput:@"unrelated"];
        Check(![session exchange:@{@"snapshot": snapshot} now:0.3][@"controlInputResult"], "an unrelated menu cannot acknowledge pending input");
        [session noteMenuForControlInput:widgetAction];
        reply = [session exchange:@{@"snapshot": snapshot} now:5];
        Check([reply[@"controlInputResult"][@"accepted"] boolValue] && [reply[@"controlInputResult"][@"menuOpened"] boolValue], "verified menu opening is acknowledged while mouse tracking is still active");
        [session finishControlInput:widgetInput accepted:NO];
        Check([[session exchange:@{@"snapshot": snapshot} now:6][@"controlInputResult"] isEqual:reply[@"controlInputResult"]], "a later tracking return cannot overwrite the observed menu opening");
        [session invalidate];
        widget[@"role"] = @"unsupported";
        Check(AXBValidateGridPage(widgetPage) != nil, "unknown cell role cannot silently become a text editor");

        // Selection and editing are independent native row capabilities.
        NSMutableDictionary *rowStates = Copy(changed);
        rowStates[@"unselectable"] = @[@"row-00000"];
        rowStates[@"uneditable"] = @[];
        Check(AXBValidateGrid(rowStates) == nil, "independent row editing capability validates");
        Check(AXBGridRowAllowsEditing(rowStates, @"row-00000"), "unselectable row permits an explicitly available editor");
        session = [[AXBSession alloc] initWithIdentifier:@"row-states" windowID:8];
        snapshot = Snapshot(rowStates, 1);
        Check([[session exchange:@{@"snapshot": snapshot, @"gridPages": @[editablePage]} now:0][@"ok"] boolValue], "row capability fixture publishes");
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[@"row-00000"] now:0.1], "unselectable row cannot be highlighted");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSetValue" value:@{@"row": @"row-00000", @"column": @"column-0", @"text": @"Allowed"} now:0.2], "same unselectable row can accept a real editor request");
        rowStates[@"uneditable"] = @[@"row-00000"];
        reply = [session exchange:@{@"snapshot": Snapshot(rowStates, 2)} now:0.3];
        Check(reply[@"action"] == nil && [reply[@"result"][@"status"] isEqual:@"rejected"], "row becoming noneditable cancels queued input before dispatch");
        Check(![session enqueueNode:@"grid" revision:@2 operation:@"gridEdit" value:edit now:0.4], "noneditable row rejects a new editor request");
        [session invalidate];
        rowStates[@"uneditable"] = @[]; rowStates[@"disabled"] = @[@"row-00000"];
        Check(!AXBGridRowAllowsEditing(rowStates, @"row-00000"), "disabled row always blocks editing");
        [rowStates removeObjectForKey:@"disabled"]; [rowStates removeObjectForKey:@"uneditable"];
        Check(!AXBGridRowAllowsEditing(rowStates, @"row-00000"), "legacy providers retain their existing nonselectable editor guard");
        rowStates[@"uneditable"] = @[@"row-00000"];
        rowStates[@"unselectable"] = @[]; rowStates[@"disabled"] = @[@"row-00000"];
        Check(AXBGridRowAllowsSelection(rowStates, @"row-00000"), "native disabled row remains selectable independently of its cells");
        rowStates[@"unselectable"] = @[@"row-00000"];
        Check(!AXBGridRowAllowsSelection(rowStates, @"row-00000"), "native unselectable flag independently prevents new selection");
        rowStates[@"selected"] = @[@"row-00000"];
        session = [[AXBSession alloc] initWithIdentifier:@"retained-restricted-selection" windowID:9];
        Check([[session exchange:@{@"snapshot": Snapshot(rowStates, 1)} now:0][@"ok"] boolValue], "already selected restricted row publishes");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSelect" value:@[@"row-00000", @"row-00001"] now:0.1], "multi-selection can retain a restricted row while adding another");
        [session invalidate];
        rowStates[@"uneditable"] = @[@"unknown"];
        Check(AXBValidateGrid(rowStates) != nil, "row capability cannot name an absent row");

        session = [[AXBSession alloc] initWithIdentifier:@"grid-unicode" windowID:3];
        snapshot = Snapshot(changed, 1);
        (void)[session exchange:@{@"snapshot": snapshot, @"gridPages": @[editablePage]} now:0];
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSetValue" value:@{@"row": @"row-00000", @"column": @"column-0", @"text": @"A🎸"} now:0.1], "grid Unicode uses the same real-editor action");
        reply = [session exchange:@{@"snapshot": snapshot} now:0.2];
        NSDictionary *input = @{@"action": reply[@"action"][@"id"], @"serial": @2, @"text": @"🎸"};
        Check(![session canPostEditorInput:input], "grid keyboard input requires actual cell focus");
        changed[@"focused"] = @{@"row": @"row-00000", @"column": @"column-0"};
        snapshot = Snapshot(changed, 2);
        Check([[session exchange:@{@"snapshot": snapshot, @"editorInput": input} now:0.3][@"editorInput"] isEqual:input], "focused grid accepts a complete supplementary character at its exact text position");
        NSMutableDictionary *wrong = Copy(changed);
        wrong[@"focused"][@"row"] = @"row-00001";
        Check(![[session exchange:@{@"snapshot": Snapshot(wrong, 3), @"editorInput": input} now:0.4][@"ok"] boolValue], "moving to another grid row prevents late Unicode input");
        wrong = Copy(changed); wrong[@"uneditable"] = @[@"row-00000"];
        Check(![[session exchange:@{@"snapshot": Snapshot(wrong, 3), @"editorInput": input} now:0.4][@"ok"] boolValue], "row restriction added after editor dispatch rejects delayed Unicode input");
        wrong = Copy(changed); wrong[@"generation"] = @"replacement";
        Check(![[session exchange:@{@"snapshot": Snapshot(wrong, 3), @"editorInput": input} now:0.4][@"ok"] boolValue], "rebound grid cannot receive an old editor event with reused row keys");
        Check(![session canPostEditorInput:@{@"action": input[@"action"], @"serial": @1, @"text": @"🎸"}], "character found elsewhere in requested text cannot authorize the wrong position");
        [session invalidate];

        // Undo/Redo updates the live editor before the background page cache.
        // A cache refresh must preserve actions on the unchanged editor, while
        // still rejecting newly restricted cells and changed editor contents.
        for (NSString *transition in @[@"value", @"permission", @"editor"]) {
            session = [[AXBSession alloc] initWithIdentifier:@"grid-editor-cache" windowID:4];
            changed[@"focused"] = @{@"row": @"row-00000", @"column": @"column-0", @"value": @"A🎸B", @"selection": @[@1, @2]};
            snapshot = Snapshot(changed, 1);
            (void)[session exchange:@{@"snapshot": snapshot, @"gridPages": @[editablePage]} now:0];
            Check([session enqueueNode:@"grid" revision:@1 operation:@"gridSetSelection" value:@{@"row": @"row-00000", @"column": @"column-0", @"selection": @[@0, @1]} now:0.1], "live editor selection queues before a cell cache refresh");
            NSMutableDictionary *refreshed = Copy(editablePage);
            refreshed[@"rows"][0][@"cells"][0][@"value"] = @"Refreshed backing value";
            if ([transition isEqual:@"permission"]) refreshed[@"rows"][0][@"cells"][0][@"editable"] = @NO;
            wrong = Copy(changed);
            if ([transition isEqual:@"editor"]) wrong[@"focused"][@"value"] = @"B🎸B";
            reply = [session exchange:@{@"snapshot": Snapshot(wrong, 2), @"gridPages": @[refreshed]} now:0.2];
            Check((reply[@"action"] != nil) == [transition isEqual:@"value"], "backing cache text may refresh only when the exact editor and editing permissions remain unchanged");
            [session invalidate];
        }

        session = [[AXBSession alloc] initWithIdentifier:@"grid-selection" windowID:4];
        changed[@"focused"] = @{@"row": @"row-00000", @"column": @"column-0", @"value": @"A🎸B", @"selection": @[@1, @2]};
        snapshot = Snapshot(changed, 1);
        Check([[session exchange:@{@"snapshot": snapshot, @"gridPages": @[editablePage]} now:0][@"ok"] boolValue], "live grid editor publishes UTF-16 text and selection");
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridSetSelection" value:@{@"row": @"row-00000", @"column": @"column-0", @"selection": @[@2, @0]} now:0.1], "grid selection cannot split a surrogate pair");
        Check(![session enqueueNode:@"grid" revision:@1 operation:@"gridReplaceSelection" value:@{@"row": @"row-00001", @"column": @"column-0", @"text": @"x"} now:0.1], "partial replacement cannot target another row's editor");
        Check([session enqueueNode:@"grid" revision:@1 operation:@"gridReplaceSelection" value:@{@"row": @"row-00000", @"column": @"column-0", @"text": @"🎹"} now:0.1], "focused editor accepts Unicode selection replacement");
        reply = [session exchange:@{@"snapshot": snapshot} now:0.2];
        Check([reply[@"action"][@"value"][@"expectedValue"] isEqual:@"A🎸B"] && [reply[@"action"][@"value"][@"expectedEditor"][@"selection"] isEqual:@[@1, @2]], "partial replacement guards live text and selection rather than committed data");
        input = @{@"action": reply[@"action"][@"id"], @"serial": @1, @"text": @"🎹"};
        Check([session canPostEditorInput:input], "selection replacement authorizes its exact supplementary character");
        [session invalidate];

        for (id value in @[NSNull.null, @"bad", @1, @YES, @[], @{}]) {
            Check(AXBValidateGrid(value) != nil && AXBValidateGridPage(value) != nil, "malformed model or page shape rejects");
            for (NSString *field in @[@"generation", @"order", @"rows", @"columns", @"selected", @"visible"]) {
                NSMutableDictionary *bad = Copy(Descriptor(2)); bad[field] = value; (void)AXBValidateGrid(bad);
            }
        }
        printf("PASS: %lu logical-grid checks, 50,000 rows, 24 columns, concurrent readers\n", checks);
    }
}
