#import "Grid.h"
#include "Limits.h"
#import "Session.h"
#include <cmath>

static const NSUInteger RowBatch = 16, ColumnBatch = 8, PageLimit = 32, RequestLimit = 8;
static const NSUInteger ComparedText = 1000;
static const NSUInteger CacheByteLimit = 8 * 1024 * 1024;
static BOOL Text(id value, NSUInteger maximum, BOOL nonempty = NO) {
    return [value isKindOfClass:NSString.class] && [value length] <= maximum &&
        (!nonempty || [value length]) && [value dataUsingEncoding:NSUTF8StringEncoding] != nil;
}
static BOOL Bool(id value) { return value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID(); }
static BOOL Integer(id value, double minimum = 0) {
    return [value isKindOfClass:NSNumber.class] && !Bool(value) && std::isfinite([value doubleValue]) &&
        [value doubleValue] >= minimum && [value doubleValue] <= 9007199254740991.0 && floor([value doubleValue]) == [value doubleValue];
}
static BOOL Keys(id value, NSMutableSet *known) {
    if (![value isKindOfClass:NSArray.class]) return NO;
    for (id key in value) {
        if (!Text(key, 256, YES) || [known containsObject:key]) return NO;
        [known addObject:key];
    }
    return YES;
}
static BOOL Frame(id frame, double maximum = 100000) {
    if (![frame isKindOfClass:NSArray.class] || [frame count] != 4) return NO;
    for (id part in frame) if (![part isKindOfClass:NSNumber.class] || Bool(part) || !std::isfinite([part doubleValue]) || fabs([part doubleValue]) > maximum) return NO;
    return [frame[2] doubleValue] > 0 && [frame[3] doubleValue] > 0;
}
BOOL AXBGridRowAllowsEditing(NSDictionary *descriptor, NSString *row) {
    if (AXBGridRowIsGroup(descriptor, row)) return NO;
    // Older providers treated nonselectable rows as noneditable. New native
    // providers report the two independently, including single-click editors.
    NSArray *blocked = descriptor[@"uneditable"] ?: descriptor[@"unselectable"];
    return ![descriptor[@"disabled"] containsObject:row] && ![blocked containsObject:row];
}
BOOL AXBGridRowAllowsSelection(NSDictionary *descriptor, NSString *row) {
    if (!AXBGridSelectionKnown(descriptor)) return NO;
    // Native 4D can highlight a disabled row. Only its cells are disabled.
    // Keep the older provider contract when independent row states are absent.
    return ![descriptor[@"unselectable"] containsObject:row] &&
        (descriptor[@"uneditable"] || ![descriptor[@"disabled"] containsObject:row]);
}
NSArray *AXBGridUniformRow(NSDictionary *layout, NSUInteger row) {
    double top = [layout[@"uniformRows"][0] doubleValue], height = [layout[@"uniformRows"][1] doubleValue];
    NSArray *extents = layout[@"shownRows"][@"extents"];
    if (!extents.count) return @[@(top + height * row), @(height)];
    NSUInteger first = [layout[@"shownRows"][@"first"] unsignedIntegerValue], after = first + extents.count;
    if (row >= first && row < after) return extents[row - first];
    if (row < first) return @[@([extents[0][0] doubleValue] - height * (first - row)), @(height)];
    return @[@([extents.lastObject[0] doubleValue] + [extents.lastObject[1] doubleValue] + height * (row - after)), @(height)];
}
BOOL AXBGridSelectionKnown(NSDictionary *descriptor) {
    return !descriptor[@"selectionKnown"] || [descriptor[@"selectionKnown"] boolValue];
}
BOOL AXBGridRowIsGroup(NSDictionary *descriptor, NSString *row) {
    return [descriptor[@"outline"][row][@"kind"] isEqual:@"group"];
}
BOOL AXBGridRowAllowsDisclosure(NSDictionary *descriptor, NSString *row) {
    return AXBGridRowIsGroup(descriptor, row) && [descriptor[@"actions"][@"disclose"] boolValue] &&
        ![descriptor[@"disabled"] containsObject:row];
}
NSDictionary *AXBGridGroupActionState(NSDictionary *descriptor, NSString *row) {
    if (!AXBGridRowIsGroup(descriptor, row)) return nil;
    NSDictionary *group = descriptor[@"outline"][row];
    // Geometry is translated when publishing a nested form. The host checks
    // this semantic identity against its current local capture instead.
    return @{@"parent": group[@"parent"], @"level": group[@"level"], @"kind": group[@"kind"],
        @"label": group[@"label"], @"expanded": group[@"expanded"]};
}
// Rows expanded from counts in one envelope, across its nodes: the most keys explicit rows could
// have carried within the payload limit, so a few bytes of counts cannot cost more memory.
static const NSUInteger ExpandedRowLimit = 1000000;
// One shared array per row count, for the few counts a window's grids have at once.
static NSMutableDictionary<NSNumber *, NSArray *> *PositionalCache;
static NSObject *PositionalLock = [NSObject new];
static NSArray *PositionalKeys(NSUInteger count) {
    @synchronized(PositionalLock) {
        if (!PositionalCache) PositionalCache = [NSMutableDictionary new];
        NSArray *keys = PositionalCache[@(count)];
        if (!keys) {
            NSMutableArray *built = [NSMutableArray arrayWithCapacity:count];
            for (NSUInteger i = 1; i <= count; i++) [built addObject:[NSString stringWithFormat:@"%lu", (unsigned long)i]];
            // Few counts are live at once; a host cycling through counts keeps at most 16, and no
            // more keys together than one envelope can carry.
            NSUInteger held = count;
            for (NSNumber *other in PositionalCache) held += other.unsignedIntegerValue;
            if (PositionalCache.count >= 16 || held > ExpandedRowLimit) [PositionalCache removeAllObjects];
            keys = PositionalCache[@(count)] = [built copy];
        }
        return keys;
    }
}
// The shared array for a count if one was built, without building one.
static NSArray *ExistingPositionalKeys(NSUInteger count) { @synchronized(PositionalLock) { return PositionalCache[@(count)]; } }
static id ExpandNodes(id nodes, NSUInteger *budget) {
    if (![nodes isKindOfClass:NSArray.class]) return nodes;
    NSMutableArray *result = nil;
    NSUInteger index = 0;
    for (id node in nodes) {
        NSDictionary *grid = [node isKindOfClass:NSDictionary.class] ? node[@"grid"] : nil;
        id count = [grid isKindOfClass:NSDictionary.class] ? grid[@"rowCount"] : nil;
        // An invalid count, or one beside explicit rows, is left for validation to reject.
        if (count && !grid[@"rows"] && Integer(count) && [count unsignedIntegerValue] <= *budget) {
            *budget -= [count unsignedIntegerValue];
            NSMutableDictionary *expanded = [grid mutableCopy];
            [expanded removeObjectForKey:@"rowCount"];
            expanded[@"rows"] = PositionalKeys([count unsignedIntegerValue]);
            NSMutableDictionary *copy = [node mutableCopy];
            copy[@"grid"] = [expanded copy];
            if (!result) result = [nodes mutableCopy];
            result[index] = [copy copy];
        }
        index++;
    }
    return result ? [result copy] : nodes;
}
id AXBExpandGridRows(id envelope) {
    NSDictionary *snapshot = [envelope isKindOfClass:NSDictionary.class] ? envelope[@"snapshot"] : nil;
    if (![snapshot isKindOfClass:NSDictionary.class]) return envelope;
    NSUInteger budget = ExpandedRowLimit;
    id nodes = ExpandNodes(snapshot[@"nodes"], &budget), changed = ExpandNodes(snapshot[@"changed"], &budget);
    if (nodes == snapshot[@"nodes"] && changed == snapshot[@"changed"]) return envelope;
    NSMutableDictionary *next = [snapshot mutableCopy];
    if (nodes) next[@"nodes"] = nodes;
    if (changed) next[@"changed"] = changed;
    NSMutableDictionary *result = [envelope mutableCopy];
    result[@"snapshot"] = [next copy];
    return [result copy];
}
NSString *AXBValidateGrid(id descriptor) {
    if (![descriptor isKindOfClass:NSDictionary.class]) return @"grid must be an object";
    if (!Text(descriptor[@"generation"], 128, YES) || !Integer(descriptor[@"order"], 1)) return @"invalid grid generation or order";
    NSMutableSet *rows = [NSMutableSet new], *columns = [NSMutableSet new], *locators = [NSMutableSet new];
    if (descriptor[@"rowCount"]) return @"positional row count was not expanded";
    NSArray *positional = [descriptor[@"rows"] isKindOfClass:NSArray.class] && [descriptor[@"rows"] count] ? ExistingPositionalKeys([descriptor[@"rows"] count]) : nil;
    if (positional && descriptor[@"rows"] == positional) [rows addObjectsFromArray:positional];  // built here: unique by construction
    else if (!Keys(descriptor[@"rows"], rows)) return @"invalid grid row identities";
    NSArray *definitions = descriptor[@"columns"];
    if (![definitions isKindOfClass:NSArray.class]) return @"invalid grid columns";
    for (id column in definitions) {
        if (![column isKindOfClass:NSDictionary.class] || !Text(column[@"id"], 256, YES) ||
            !Text(column[@"label"], 512) || !Bool(column[@"enabled"]) || !Bool(column[@"editable"]) ||
            [columns containsObject:column[@"id"]]) return @"invalid grid column";
        [columns addObject:column[@"id"]];
        if (column[@"automationKey"] && !Text(column[@"automationKey"], 256, YES)) return @"invalid grid column automation key";
        if (column[@"selectionTarget"] && !Bool(column[@"selectionTarget"])) return @"invalid grid selection target";
        NSString *locator = column[@"automationKey"] ?: column[@"id"];
        if ([locators containsObject:locator]) return @"duplicate grid column automation key";
        [locators addObject:locator];
        id header = column[@"header"];
        if (header && (![header isKindOfClass:NSDictionary.class] || !Bool(header[@"visible"]) ||
            !Bool(header[@"enabled"]) || !Bool(header[@"press"]) || !Bool(header[@"sortable"]) ||
            ![@[@"none", @"ascending", @"descending"] containsObject:header[@"sort"] ?: @""])) return @"invalid grid header";
    }
    if (descriptor[@"selectionKnown"] && !Bool(descriptor[@"selectionKnown"])) return @"invalid grid selection knowledge";
    if (!AXBGridSelectionKnown(descriptor)) {
        if (!descriptor[@"outline"] || descriptor[@"selected"] ||
            ([descriptor[@"actions"] isKindOfClass:NSDictionary.class] && [descriptor[@"actions"][@"select"] boolValue]))
            return @"unknown outline selection must omit selected rows and selection actions";
    }
    for (NSString *name in @[@"selected", @"visible"]) {
        if ([name isEqual:@"selected"] && !AXBGridSelectionKnown(descriptor)) continue;
        NSMutableSet *subset = [NSMutableSet new];
        if (!Keys(descriptor[name], subset) || ![subset isSubsetOfSet:rows]) return @"invalid grid row subset";
    }
    if (descriptor[@"outline"]) {
        NSDictionary *outline = descriptor[@"outline"];
        if (![outline isKindOfClass:NSDictionary.class] || outline.count != rows.count) return @"incomplete outline rows";
        if (rows.count && !definitions.count) return @"outline rows require a label column";
        NSMutableArray *ancestors = [NSMutableArray new];
        for (NSString *key in descriptor[@"rows"]) {
            NSDictionary *item = outline[key];
            if (![item isKindOfClass:NSDictionary.class] || !Text(item[@"parent"], 256) ||
                !Integer(item[@"level"]) || [item[@"level"] unsignedIntegerValue] > 31 ||
                ![@[@"group", @"leaf"] containsObject:item[@"kind"] ?: @""])
                return @"invalid outline row";
            NSUInteger level = [item[@"level"] unsignedIntegerValue];
            if (level > ancestors.count) return @"outline rows must be in disclosed preorder";
            if (level == 0) {
                if ([item[@"parent"] length]) return @"outline root cannot have a parent";
            } else {
                NSString *parent = ancestors[level - 1];
                if (![parent isEqual:item[@"parent"]] || ![outline[parent][@"kind"] isEqual:@"group"] ||
                    ![outline[parent][@"expanded"] boolValue]) return @"outline parent must be disclosed and expanded";
            }
            if ([item[@"kind"] isEqual:@"group"]) {
                if (!Text(item[@"label"], 512) || !Bool(item[@"expanded"]) || !Frame(item[@"frame"], 1000000000)) return @"invalid outline group state";
            } else if (item[@"expanded"] || item[@"label"] || item[@"frame"]) return @"outline leaf cannot contain group state";
            while (ancestors.count > level) [ancestors removeLastObject];
            [ancestors addObject:key];
        }
    }
    for (NSString *name in @[@"disabled", @"unselectable", @"uneditable"]) if (descriptor[name]) {
        NSMutableSet *subset = [NSMutableSet new];
        if (!Keys(descriptor[name], subset) || ![subset isSubsetOfSet:rows]) return @"invalid grid row capability";
    }
    if (descriptor[@"frames"]) {
        if (![descriptor[@"frames"] isKindOfClass:NSDictionary.class]) return @"invalid grid geometry";
        for (NSString *key in descriptor[@"frames"]) {
            id cells = descriptor[@"frames"][key];
            if (![descriptor[@"visible"] containsObject:key] || ![cells isKindOfClass:NSDictionary.class]) return @"invalid grid row geometry";
            for (NSString *column in cells) {
                if (![columns containsObject:column] || !Frame(cells[column])) return @"invalid grid cell geometry";
                if (AXBGridRowIsGroup(descriptor, key) && ![column isEqual:definitions.firstObject[@"id"]]) return @"outline group geometry must use its label column";
            }
        }
    }
    if (descriptor[@"headers"]) {
        if (![descriptor[@"headers"] isKindOfClass:NSDictionary.class]) return @"invalid grid header geometry";
        for (NSString *column in descriptor[@"headers"]) if (![columns containsObject:column] || !Frame(descriptor[@"headers"][column])) return @"invalid grid header frame";
    }
    if (descriptor[@"headerHeight"] && (!Integer(descriptor[@"headerHeight"]) || [descriptor[@"headerHeight"] doubleValue] > 100000)) return @"invalid grid header height";
    // Layout bounds remain available outside the viewport. VoiceOver skips
    // zero-sized cells when navigating to an offscreen row. Store independent
    // row/column extents rather than one rectangle per logical cell.
    if (descriptor[@"layout"]) {
        id layout = descriptor[@"layout"];
        if (![layout isKindOfClass:NSDictionary.class]) return @"invalid grid layout";
        // Rows of one height may come as uniformRows, [top, height]: row i is at top + i * height.
        id uniform = layout[@"uniformRows"];
        if (uniform) {
            if (layout[@"rows"] || ![uniform isKindOfClass:NSArray.class] || [uniform count] != 2) return @"invalid uniform grid rows";
            for (id number in uniform) if (![number isKindOfClass:NSNumber.class] || Bool(number) || !std::isfinite([number doubleValue]) || fabs([number doubleValue]) > 1000000000) return @"invalid grid layout coordinate";
            if ([uniform[1] doubleValue] <= 0) return @"invalid grid layout size";
            if (fabs([uniform[0] doubleValue] + [uniform[1] doubleValue] * [descriptor[@"rows"] count]) > 1000000000) return @"invalid grid layout coordinate";
        }
        // Of rows of several heights, those on screen: their index from 0 and each one's [top, height].
        id shown = layout[@"shownRows"];
        if (shown) {
            if (!uniform || ![shown isKindOfClass:NSDictionary.class] || !Integer(shown[@"first"]) || ![shown[@"extents"] isKindOfClass:NSArray.class] ||
                [shown[@"first"] unsignedIntegerValue] + [shown[@"extents"] count] > [descriptor[@"rows"] count]) return @"invalid shown grid rows";
            for (id extent in shown[@"extents"]) {
                if (![extent isKindOfClass:NSArray.class] || [extent count] != 2) return @"invalid shown grid rows";
                for (id number in extent) if (![number isKindOfClass:NSNumber.class] || Bool(number) || !std::isfinite([number doubleValue]) || fabs([number doubleValue]) > 1000000000) return @"invalid shown grid rows";
                if ([extent[1] doubleValue] <= 0) return @"invalid shown grid rows";
            }
        }
        for (NSString *axis in uniform ? @[@"columns"] : @[@"rows", @"columns"]) {
            id extents = layout[axis];
            if (![extents isKindOfClass:NSArray.class] || [extents count] != [descriptor[axis] count]) return @"incomplete grid layout";
            for (id extent in extents) {
                if (![extent isKindOfClass:NSArray.class] || [extent count] != 2) return @"invalid grid layout extent";
                for (id number in extent) if (![number isKindOfClass:NSNumber.class] || Bool(number) || !std::isfinite([number doubleValue]) || fabs([number doubleValue]) > 1000000000) return @"invalid grid layout coordinate";
                if ([extent[1] doubleValue] <= 0) return @"invalid grid layout size";
            }
        }
    }
    if (descriptor[@"actions"]) {
        if (![descriptor[@"actions"] isKindOfClass:NSDictionary.class]) return @"invalid grid capabilities";
        for (NSString *operation in descriptor[@"actions"]) if (![@[@"select", @"reveal", @"edit", @"disclose"] containsObject:operation] || !Bool(descriptor[@"actions"][operation])) return @"invalid grid capability";
        if (descriptor[@"actions"][@"disclose"] && !descriptor[@"outline"]) return @"disclosure requires an outline";
    }
    if (descriptor[@"values"] && !Integer(descriptor[@"values"])) return @"invalid grid value serial";
    if (descriptor[@"selectionMode"] && ![@[@"none", @"single", @"multiple"] containsObject:descriptor[@"selectionMode"]]) return @"invalid grid selection mode";
    if (descriptor[@"focused"]) {
        id focused = descriptor[@"focused"];
        if (![focused isKindOfClass:NSDictionary.class] || ![rows containsObject:focused[@"row"]] || ![columns containsObject:focused[@"column"]]) return @"invalid focused grid cell";
        if (AXBGridRowIsGroup(descriptor, focused[@"row"])) return @"outline groups cannot expose a backing editor";
        if (focused[@"protected"] && !Bool(focused[@"protected"])) return @"invalid focused grid cell";
        if ([focused[@"protected"] boolValue] && (focused[@"value"] || focused[@"selection"])) return @"a protected grid editor must omit its text";
        if (focused[@"value"] && !Text(focused[@"value"], AXBLimits::text)) return @"invalid grid editor text";
        if (focused[@"selection"]) {
            id range = focused[@"selection"];
            if (!focused[@"value"] || ![range isKindOfClass:NSArray.class] || [range count] != 2 || !Integer(range[0]) || !Integer(range[1]) ||
                !AXBTextRangeValid(focused[@"value"], NSMakeRange([range[0] unsignedIntegerValue], [range[1] unsignedIntegerValue]))) return @"invalid grid editor selection";
        }
    }
    return nil;
}
NSString *AXBValidateGridPage(id page) {
    if (![page isKindOfClass:NSDictionary.class] || !Text(page[@"node"], 128, YES) ||
        !Text(page[@"generation"], 128, YES) || !Integer(page[@"order"], 1) ||
        !Integer(page[@"row"]) || !Integer(page[@"column"])) return @"invalid grid page identity";
    NSArray *rows = page[@"rows"];
    if (![rows isKindOfClass:NSArray.class] || rows.count > RowBatch) return @"invalid grid page rows";
    for (id row in rows) {
        if (![row isKindOfClass:NSDictionary.class] || !Text(row[@"id"], 256, YES) ||
            ![row[@"cells"] isKindOfClass:NSArray.class] || [row[@"cells"] count] > ColumnBatch) return @"invalid grid page row";
        for (id cell in row[@"cells"]) {
            if (![cell isKindOfClass:NSDictionary.class] || !Text(cell[@"column"], 256, YES) ||
                !Text(cell[@"value"], AXBLimits::text) || !Bool(cell[@"enabled"]) || !Bool(cell[@"editable"])) return @"invalid grid cell";
            if (cell[@"role"] && ![@[@"text", @"checkbox", @"popup", @"button"] containsObject:cell[@"role"]]) return @"invalid grid cell role";
            if (cell[@"label"] && !Text(cell[@"label"], 512)) return @"invalid grid cell label";
            if (cell[@"unread"] && !Bool(cell[@"unread"])) return @"invalid grid cell reading";
            if ([cell[@"unread"] boolValue] && ([cell[@"value"] length] || cell[@"checked"])) return @"an unread grid cell must omit its value";
            if (cell[@"protected"] && !Bool(cell[@"protected"])) return @"invalid grid cell protection";
            if ([cell[@"protected"] boolValue] && ([cell[@"value"] length] || [cell[@"editable"] boolValue] || cell[@"checked"])) return @"a protected grid cell must omit its value";
            if (cell[@"focusable"] && !Bool(cell[@"focusable"])) return @"invalid grid cell focus capability";
            if ([cell[@"role"] isEqual:@"checkbox"]) {
                if (!Integer(cell[@"checked"]) || [cell[@"checked"] integerValue] > 2) return @"invalid grid checkbox state";
            } else if (cell[@"checked"]) return @"checkbox state requires a checkbox cell";
        }
    }
    return nil;
}
NSString *AXBValidateGridChange(NSDictionary *previous, NSDictionary *next) {
    if (![previous[@"generation"] isEqual:next[@"generation"]]) return nil;
    NSComparisonResult order = [next[@"order"] compare:previous[@"order"]];
    if (order == NSOrderedAscending) return @"grid order cannot go backwards";
    BOOL outlineChanged = [previous[@"outline"] count] != [next[@"outline"] count];
    for (NSString *key in previous[@"outline"]) {
        NSDictionary *before = previous[@"outline"][key], *after = next[@"outline"][key];
        for (NSString *field in @[@"parent", @"level", @"kind", @"label", @"expanded"])
            if ((before[field] || after[field]) && ![before[field] isEqual:after[field]]) outlineChanged = YES;
    }
    if (order == NSOrderedSame && (![previous[@"rows"] isEqual:next[@"rows"]] || ![previous[@"columns"] isEqual:next[@"columns"]] || outlineChanged))
        return @"grid order must change when rows, columns or outline state change";
    if ((previous[@"outline"] != nil) != (next[@"outline"] != nil)) return @"changing grid family requires a new generation";
    for (NSString *key in previous[@"outline"]) {
        NSDictionary *before = previous[@"outline"][key], *after = next[@"outline"][key];
        if (after && (![before[@"kind"] isEqual:after[@"kind"]] || ![before[@"parent"] isEqual:after[@"parent"]]))
            return @"changing outline identity requires a new row key or generation";
    }
    return nil;
}
NSString *AXBValidateGridPageForDescriptor(NSDictionary *page, NSDictionary *descriptor) {
    NSString *error = AXBValidateGridPage(page);
    if (error) return error;
    if (!descriptor || ![descriptor[@"generation"] isEqual:page[@"generation"]] || ![descriptor[@"order"] isEqual:page[@"order"]]) return nil;
    NSUInteger start = [page[@"row"] unsignedIntegerValue], column = [page[@"column"] unsignedIntegerValue];
    NSArray *rows = descriptor[@"rows"], *columns = descriptor[@"columns"];
    if (start >= rows.count || column >= columns.count || start % RowBatch || column % ColumnBatch) return @"invalid grid page range";
    if ([page[@"rows"] count] != MIN(RowBatch, rows.count - start)) return @"incomplete grid page rows";
    NSUInteger index = start;
    for (NSDictionary *row in page[@"rows"]) {
        if (![row[@"id"] isEqual:rows[index++]] || [row[@"cells"] count] != MIN(ColumnBatch, columns.count - column)) return @"grid page row no longer matches";
        NSUInteger c = column;
        for (NSDictionary *cell in row[@"cells"]) {
            if (![cell[@"column"] isEqual:columns[c][@"id"]]) return @"grid page column no longer matches";
            if (AXBGridRowIsGroup(descriptor, row[@"id"])) {
                NSString *label = c == 0 ? descriptor[@"outline"][row[@"id"]][@"label"] : @"";
                if ([cell[@"editable"] boolValue] || ![cell[@"value"] isEqual:label] ||
                    (cell[@"role"] && ![cell[@"role"] isEqual:@"text"])) return @"outline groups cannot expose backing cells";
            }
            c++;
        }
    }
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:page options:0 error:nil];
    return !bytes || bytes.length > CacheByteLimit ? @"grid page exceeds cache capacity" : nil;
}

// Main thread only: AppKit serves accessibility clients there, as the bridge refreshes there.
static NSUInteger OwnReads;
void AXBWithoutClientReads(void (^block)(void)) {
    OwnReads++;
    @try { block(); } @finally { OwnReads--; }
}

@implementation AXBGrid {
    NSString *_nodeID;
    NSDictionary *_descriptor;
    NSDictionary *_rowIndexes, *_columnIndexes, *_outlineChildren;
    NSMutableDictionary *_pages, *_requested;
    NSMutableArray *_recent;
    NSMutableOrderedSet *_queued;
    NSMutableSet *_asked;  // Queued keys a client asked for that the host does not know of yet.
    NSMutableSet *_admitted;  // Queued keys the host was told of, until it takes them: asking again does not hold them back.
    NSMutableSet *_expired;  // Queued keys of a row to read again: a page already on its way does not answer them.
    NSMutableDictionary *_edits;  // Row: when a cell of it was last open or edited, and which columns.
    NSDictionary *_pastPages, *_pastDescriptor;  // What clients had before the order last changed.
    BOOL _admits;
    NSUInteger _cacheBytes;
    NSUInteger _cacheSerial;
    BOOL _active;
}
- (instancetype)initWithNode:(NSString *)nodeID descriptor:(NSDictionary *)descriptor {
    if (AXBValidateGrid(descriptor)) return nil;
    if ((self = [super init])) {
        _nodeID = [nodeID copy]; _active = YES;
        _pages = [NSMutableDictionary new]; _requested = [NSMutableDictionary new];
        _recent = [NSMutableArray new]; _queued = [NSMutableOrderedSet new]; _asked = [NSMutableSet new]; _admitted = [NSMutableSet new]; _edits = [NSMutableDictionary new]; _expired = [NSMutableSet new];
        [self update:descriptor];
    }
    return self;
}
- (NSString *)nodeID { return _nodeID; }
- (BOOL)active { @synchronized(self) { return _active; } }
- (NSDictionary *)descriptor { @synchronized(self) { return _descriptor; } }
- (NSUInteger)cachedPageCount { @synchronized(self) { return _pages.count; } }
- (NSDictionary *)cacheSnapshot {
    @synchronized(self) {
        NSMutableArray *pages = [NSMutableArray new];
        for (NSDictionary *entry in _pages.allValues) [pages addObject:entry[@"page"]];
        return @{@"serial": @(_cacheSerial), @"pages": pages};
    }
}
- (void)update:(NSDictionary *)descriptor {
    @synchronized(self) {
        if (!_active) return;
        BOOL changed = ![_descriptor[@"generation"] isEqual:descriptor[@"generation"]] || ![_descriptor[@"order"] isEqual:descriptor[@"order"]];
        if (changed) {
            // No longer readable, but still what a client last saw of a row not read again yet.
            if (_pages.count) { _pastPages = [_pages copy]; _pastDescriptor = _descriptor; }
            [_pages removeAllObjects]; [_requested removeAllObjects]; [_recent removeAllObjects]; [_queued removeAllObjects]; [_asked removeAllObjects]; [_admitted removeAllObjects]; [_edits removeAllObjects]; [_expired removeAllObjects]; _cacheBytes = 0;
            _cacheSerial++;
        } else if (descriptor[@"values"] && ![_descriptor[@"values"] isEqual:descriptor[@"values"]]) {
            // The host read the rows again: its pages stay readable, but are due to be read again.
            for (id key in _pages.allKeys) {
                NSMutableDictionary *entry = [_pages[key] mutableCopy]; entry[@"time"] = @(-DBL_MAX);
                _pages[key] = [entry copy];
            }
        }
        if (![_descriptor[@"rows"] isEqual:descriptor[@"rows"]]) {
            NSMutableDictionary *indexes = [NSMutableDictionary new];
            [descriptor[@"rows"] enumerateObjectsUsingBlock:^(NSString *key, NSUInteger index, BOOL *stop) { (void)stop; indexes[key] = @(index); }];
            _rowIndexes = indexes;
        }
        if (![_descriptor[@"rows"] isEqual:descriptor[@"rows"]] || ![_descriptor[@"generation"] isEqual:descriptor[@"generation"]]) {
            NSMutableDictionary *children = [NSMutableDictionary new];
            for (NSString *key in descriptor[@"rows"]) {
                NSString *parent = descriptor[@"outline"][key][@"parent"];
                if (!parent.length) continue;
                if (!children[parent]) children[parent] = [NSMutableArray new];
                [children[parent] addObject:key];
            }
            for (NSString *parent in [children.allKeys copy]) children[parent] = [children[parent] copy];
            _outlineChildren = children;
        }
        if (![_descriptor[@"columns"] isEqual:descriptor[@"columns"]]) {
            NSMutableDictionary *indexes = [NSMutableDictionary new];
            [descriptor[@"columns"] enumerateObjectsUsingBlock:^(NSDictionary *column, NSUInteger index, BOOL *stop) { (void)stop; indexes[column[@"id"]] = @(index); }];
            _columnIndexes = indexes;
        }
        _descriptor = descriptor;
    }
}
- (NSUInteger)indexOfRow:(NSString *)key { @synchronized(self) { return _active && _rowIndexes[key] ? [_rowIndexes[key] unsignedIntegerValue] : NSNotFound; } }
- (NSUInteger)indexOfColumn:(NSString *)key { @synchronized(self) { return _active && _columnIndexes[key] ? [_columnIndexes[key] unsignedIntegerValue] : NSNotFound; } }
- (NSArray<NSString *> *)disclosedChildrenOfRow:(NSString *)key { @synchronized(self) { return _active ? _outlineChildren[key] ?: @[] : @[]; } }
- (NSArray *)pageKeyForRow:(NSUInteger)row column:(NSUInteger)column { return @[@(row / RowBatch * RowBatch), @(column / ColumnBatch * ColumnBatch)]; }
- (void)expireRequestsAtTime:(NSTimeInterval)now {
    for (id key in [_requested.allKeys copy]) if (now - [_requested[key] doubleValue] > 3) [_requested removeObjectForKey:key];
}
- (NSDictionary *)cachedCellForRow:(NSString *)row column:(NSString *)column {
    @synchronized(self) {
        NSUInteger r = [self indexOfRow:row], c = [self indexOfColumn:column];
        if (r == NSNotFound || c == NSNotFound) return nil;
        if (AXBGridRowIsGroup(_descriptor, row)) return c == 0 ?
            @{@"column": column, @"value": _descriptor[@"outline"][row][@"label"], @"enabled": @YES, @"editable": @NO} : nil;
        NSArray *key = [self pageKeyForRow:r column:c];
        return _pages[key][@"page"][@"rows"][r - [key[0] unsignedIntegerValue]][@"cells"][c - [key[1] unsignedIntegerValue]];
    }
}
- (NSDictionary *)cellForRow:(NSString *)row column:(NSString *)column now:(NSTimeInterval)now {
    @synchronized(self) {
        NSUInteger r = [self indexOfRow:row], c = [self indexOfColumn:column];
        if (r == NSNotFound || c == NSNotFound) return nil;
        if (AXBGridRowIsGroup(_descriptor, row)) return c == 0 ?
            @{@"column": column, @"value": _descriptor[@"outline"][row][@"label"], @"enabled": @YES, @"editable": @NO} : nil;
        [self expireRequestsAtTime:now];
        NSArray *key = [self pageKeyForRow:r column:c];
        NSDictionary *cached = _pages[key];
        if (!cached || now - [cached[@"time"] doubleValue] > 0.5) {
            if (!_requested[key] || now - [_requested[key] doubleValue] > 3) {
                if (_queued.count + _requested.count < RequestLimit) {
                    [_queued addObject:key];
                    if ((!NSThread.isMainThread || !OwnReads) && ![_admitted containsObject:key]) [_asked addObject:key];
                }
            }
        }
        if (!cached) return nil;
        [_recent removeObject:key]; [_recent addObject:key];
        return cached[@"page"][@"rows"][r - [key[0] unsignedIntegerValue]][@"cells"][c - [key[1] unsignedIntegerValue]];
    }
}
- (void)warmRow:(NSString *)row column:(NSString *)column since:(NSTimeInterval)time now:(NSTimeInterval)now {
    @synchronized(self) {
        NSUInteger r = [self indexOfRow:row], c = [self indexOfColumn:column];
        if (r == NSNotFound || c == NSNotFound) return;
        NSArray *key = [self pageKeyForRow:r column:c];
        NSDictionary *cached = _pages[key];
        if (cached && [cached[@"time"] doubleValue] >= time) { [_recent removeObject:key]; [_recent addObject:key]; }
        else (void)[self cellForRow:row column:column now:now];
    }
}
- (NSArray *)takeRequestsAtTime:(NSTimeInterval)now {
    @synchronized(self) {
        if (!_active) return @[];
        [self readEditedRowsAgainAtTime:now];
        NSMutableArray *result = [NSMutableArray new];
        NSMutableOrderedSet *kept = [NSMutableOrderedSet new];
        for (NSArray *key in _queued) {
            if (_admits && [_asked containsObject:key]) { [kept addObject:key]; continue; }
            [result addObject:@{@"node": _nodeID, @"generation": _descriptor[@"generation"], @"order": _descriptor[@"order"],
                @"row": key[0], @"column": key[1], @"rowCount": @(MIN(RowBatch, [_descriptor[@"rows"] count] - [key[0] unsignedIntegerValue])),
                @"columnCount": @(MIN(ColumnBatch, [_descriptor[@"columns"] count] - [key[1] unsignedIntegerValue]))}];
            _requested[key] = @(now);
        }
        _queued = kept;
        [_expired removeAllObjects];
        [_admitted removeAllObjects];
        return result;
    }
}
- (BOOL)hasQueuedRequests { @synchronized(self) { return _active && _queued.count > 0; } }
- (BOOL)admitClientRequests {
    @synchronized(self) {
        _admits = YES;
        // A description that failed took nothing: what it was told of is reported again.
        [_admitted unionSet:_asked];
        [_asked removeAllObjects];
        return _active && _admitted.count > 0;
    }
}
- (BOOL)acceptPage:(NSDictionary *)page now:(NSTimeInterval)now {
    if (AXBValidateGridPage(page)) return NO;
    @synchronized(self) {
        if (!_active || ![_nodeID isEqual:page[@"node"]] || ![_descriptor[@"generation"] isEqual:page[@"generation"]] ||
            ![_descriptor[@"order"] isEqual:page[@"order"]]) return YES;
        if (AXBValidateGridPageForDescriptor(page, _descriptor)) return NO;
        NSUInteger start = [page[@"row"] unsignedIntegerValue], column = [page[@"column"] unsignedIntegerValue];
        NSData *bytes = [NSJSONSerialization dataWithJSONObject:page options:0 error:nil];
        if (!bytes || bytes.length > CacheByteLimit) return NO;
        // Retain an immutable copy even when a test/embedded caller owns a
        // mutable page. Session callers already provide immutable JSON.
        page = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
        // A page read before the rows were read again is shown until its replacement arrives.
        BOOL outdated = _descriptor[@"values"] && page[@"values"] && ![page[@"values"] isEqual:_descriptor[@"values"]];
        if (page[@"values"]) { NSMutableDictionary *plain = [page mutableCopy]; [plain removeObjectForKey:@"values"]; page = [plain copy]; }
        NSArray *key = [self pageKeyForRow:start column:column];
        if (![_pages[key][@"page"] isEqual:page]) _cacheSerial++;
        _cacheBytes -= [_pages[key][@"bytes"] unsignedIntegerValue];
        _pages[key] = @{@"page": page, @"time": @(outdated ? -DBL_MAX : now), @"asked": _requested[key] ?: @0, @"bytes": @(bytes.length)};
        _cacheBytes += bytes.length;
        [_requested removeObjectForKey:key];
        // A client's request made since the host read this page still needs a fresh read.
        if (![_asked containsObject:key] && ![_admitted containsObject:key] && ![_expired containsObject:key]) [_queued removeObject:key];
        [_recent removeObject:key]; [_recent addObject:key];
        while (_pages.count > PageLimit || _cacheBytes > CacheByteLimit) {
            id oldest = _recent.firstObject;
            _cacheBytes -= [_pages[oldest][@"bytes"] unsignedIntegerValue];
            [_pages removeObjectForKey:oldest]; [_recent removeObjectAtIndex:0];
        }
        return YES;
    }
}
- (NSArray *)pageKeysForRow:(NSUInteger)r columns:(NSUInteger)count {
    NSMutableArray *keys = [NSMutableArray new];
    for (NSUInteger c = 0; c < count; c += ColumnBatch) [keys addObject:[self pageKeyForRow:r column:c]];
    return keys;
}
- (NSDictionary *)publishedRow:(NSString *)row {
    @synchronized(self) {
        if (AXBGridRowIsGroup(_descriptor, row)) return nil;
        NSUInteger r = [self indexOfRow:row];
        NSDictionary *edit = _edits[row];
        NSMutableDictionary *cells = [NSMutableDictionary new];
        BOOL edited = NO;
        if (r == NSNotFound) return nil;
        NSDictionary *pages = _pages;
        NSArray *keys = [self pageKeysForRow:r columns:[_descriptor[@"columns"] count]];
        BOOL read = NO;
        for (NSArray *key in keys) if (pages[key]) read = YES;
        if (!read && _pastPages) {
            NSArray *rows = _pastDescriptor[@"rows"];
            // Nearly always the same place: keys that are places keep it.
            if (r >= rows.count || ![rows[r] isEqual:row]) r = [rows indexOfObject:row];
            if (r == NSNotFound) return nil;
            pages = _pastPages;
            keys = [self pageKeysForRow:r columns:[_pastDescriptor[@"columns"] count]];
        }
        for (NSArray *key in keys) {
            if (!pages[key]) continue;
            if (edit && [pages[key][@"asked"] doubleValue] < [edit[@"at"] doubleValue]) edited = YES;
            for (NSDictionary *cell in pages[key][@"page"][@"rows"][r - [key[0] unsignedIntegerValue]][@"cells"]) {
                if ([cell[@"protected"] boolValue] || [cell[@"unread"] boolValue] || [cell[@"role"] isEqual:@"button"]) continue;
                NSString *value = cell[@"value"] ?: @"";
                // The start of a long text tells the row, without sending all of it back.
                if (value.length > ComparedText) value = [value substringToIndex:[value rangeOfComposedCharacterSequenceAtIndex:ComparedText].location];
                NSMutableDictionary *given = [@{@"value": value} mutableCopy];
                if (cell[@"checked"]) given[@"checked"] = cell[@"checked"];
                cells[cell[@"column"]] = given;
            }
        }
        if (!cells.count) return nil;
        return edited ? @{@"cells": cells, @"edited": [edit[@"columns"] allObjects]} : @{@"cells": cells};
    }
}
- (void)expireRow:(NSString *)row {
    @synchronized(self) {
        NSUInteger r = [self indexOfRow:row];
        if (r == NSNotFound) return;
        for (NSArray *key in [self pageKeysForRow:r columns:[_descriptor[@"columns"] count]]) {
            NSMutableDictionary *entry = [_pages[key] mutableCopy]; entry[@"time"] = @(-DBL_MAX);
            if (entry) _pages[key] = [entry copy];
            [_requested removeObjectForKey:key];
            [_queued addObject:key];
            [_expired addObject:key]; [_asked removeObject:key];
        }
    }
}
// An edited row is compared whole again only once it was read after the edit, whether or not a client
// asks. Its note goes then.
- (void)readEditedRowsAgainAtTime:(NSTimeInterval)now {
    for (NSString *row in _edits.allKeys) {
        if (![_edits[row][@"ended"] boolValue]) continue;  // Still open: its text changes with every key.
        NSTimeInterval at = [_edits[row][@"at"] doubleValue];
        NSUInteger r = [self indexOfRow:row];
        BOOL waiting = now < at;
        if (!waiting && r != NSNotFound) for (NSArray *key in [self pageKeysForRow:r columns:[_descriptor[@"columns"] count]]) {
            if (_requested[key]) waiting = YES;
            else if (_pages[key] && [_pages[key][@"asked"] doubleValue] < at) { waiting = YES; [_queued addObject:key]; [_asked removeObject:key]; }
        }
        if (!waiting) [_edits removeObjectForKey:row];
    }
}
- (void)noteEditOfRow:(NSString *)row column:(NSString *)column ended:(BOOL)ended now:(NSTimeInterval)now {
    @synchronized(self) {
        if (!_active || [self indexOfRow:row] == NSNotFound) return;
        NSSet *columns = _edits[row][@"columns"] ?: [NSSet set];
        _edits[row] = @{@"at": @(now), @"columns": [columns setByAddingObject:column], @"ended": @(ended)};
        if (ended) [self expireRow:row];
    }
}
- (void)invalidate {
    @synchronized(self) {
        _active = NO; _pastPages = nil; _pastDescriptor = nil; [_edits removeAllObjects]; [_expired removeAllObjects]; [_pages removeAllObjects]; [_queued removeAllObjects]; [_asked removeAllObjects]; [_admitted removeAllObjects]; [_requested removeAllObjects]; [_recent removeAllObjects];
        _descriptor = nil; _rowIndexes = nil; _columnIndexes = nil; _outlineChildren = nil; _cacheBytes = 0;
    }
}
@end
