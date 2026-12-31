#import "LightAnswers.h"
#import "Activation.h"
#import "DrawnText.h"
#import "FormCatalog.h"
#import "FormRecords.h"
#import "GenericForms.h"
#import "Identifiers.h"
#import "InternalForms.h"
#import "Live.h"
#import "MessageDialogs.h"
#include <algorithm>
#include <atomic>
#include <memory>
#include <objc/runtime.h>
#include <unordered_map>
#include <vector>

// Everything below runs on the main thread, except the index's loading.

static BOOL Enabled;
// The catalog's generation the index was read for, 0 without one, and the last one a load was
// started for: each project's forms are read once.
static uint64_t IndexOf, Started;
static uint64_t Unreadable; // The generation whose load failed: it is not tried again.

// Runs work that 4D or AppKit would not guard: an exception of either language that left it would
// end 4D. The work then has no result.
static BOOL Ran(void (NS_NOESCAPE ^work)(void)) {
    @try { work(); return YES; }
    @catch (NSException *exception) { NSLog(@"4D Accessibility: light answers: %@: %@", exception.name, exception.reason); }
    @catch (...) { NSLog(@"4D Accessibility: light answers: a C++ exception"); }
    return NO;
}

// MARK: The index of the project's forms

// Which forms hold each object name: enough to tell which form a window draws. The definitions
// themselves are read again when a form is first matched, so the index stays small.
struct AXBIndexEntry { uint64_t name; uint32_t form; };
static std::vector<AXBIndexEntry> Index; // Sorted by name.
static NSArray<NSString *> *IndexKeys;
static NSCache<NSString *, NSDictionary *> *Definitions;
static NSMutableDictionary<NSString *, NSDictionary *> *Matches; // By the names a form draws.
static NSMutableDictionary<NSString *, id> *RowForms; // By the form's name and the columns drawn.

static uint64_t NameHash(NSString *name) {
    uint64_t hash = 0xcbf29ce484222325ULL;
    for (const char *c = name.UTF8String; c && *c; c++) hash = (hash ^ (uint8_t)*c) * 0x100000001b3ULL;
    return hash;
}

struct AXBIndex { std::vector<AXBIndexEntry> entries; NSArray<NSString *> *keys; };
static dispatch_block_t DuringLoad; // Test support.

static std::shared_ptr<AXBIndex> BuildIndex(void) {
    auto built = std::make_shared<AXBIndex>();
    NSArray<NSString *> *keys = built->keys = AXBFormCatalogKeys();
    if (dispatch_block_t during = DuringLoad) during();
    std::vector<AXBIndexEntry> &index = built->entries;
    for (NSUInteger i = 0; i < keys.count; i++) @autoreleasepool {
        NSArray *pages = AXBFormCatalogDefinition(keys[i])[@"pages"];
        if (![pages isKindOfClass:NSArray.class]) continue;
        for (id page in pages) {
            NSDictionary *objects = [page isKindOfClass:NSDictionary.class] ? page[@"objects"] : nil;
            if (![objects isKindOfClass:NSDictionary.class]) continue;
            for (NSString *name in objects) index.push_back({NameHash(name), (uint32_t)i});
        }
    }
    std::sort(index.begin(), index.end(), [](const AXBIndexEntry &a, const AXBIndexEntry &b) { return a.name != b.name ? a.name < b.name : a.form < b.form; });
    index.erase(std::unique(index.begin(), index.end(), [](const AXBIndexEntry &a, const AXBIndexEntry &b) { return a.name == b.name && a.form == b.form; }), index.end());
    index.shrink_to_fit();
    return built;
}

static void DropIndex(void) {
    IndexOf = 0;
    Index = {}; IndexKeys = nil; Definitions = nil; Matches = nil; RowForms = nil;
}

// Keeps what a load read, unless the project it was read for has closed since. Reading takes the
// catalog's lock for each form, so a load can meet two projects: then its generation is past too.
static void KeepIndex(std::shared_ptr<AXBIndex> built, uint64_t project) {
    if (Started != project || AXBFormCatalogGeneration() != project) return;
    DropIndex();
    Index = std::move(built->entries);
    IndexKeys = built->keys;
    IndexOf = project;
}

// Whether the index is of the project that is open now.
static BOOL IndexCurrent(void) { return IndexOf == AXBFormCatalogGeneration(); }

static BOOL IndexReady(void) {
    if (IndexCurrent()) return YES;
    uint64_t project = AXBFormCatalogGeneration();
    if (IndexOf) DropIndex();
    if (Started == project) return NO;
    Started = project;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        __block std::shared_ptr<AXBIndex> built;
        BOOL read = Ran(^{ built = BuildIndex(); });
        std::shared_ptr<AXBIndex> index = built;
        AXBRunOnMain(^{ if (read) KeepIndex(index, project); else if (Started == project) Unreadable = project; });
    });
    return NO;
}

// A form as the answers use it: the name the bridge publishes it under, and its objects.
static NSDictionary *FormNamed(NSString *key) {
    if (!Definitions) { Definitions = [NSCache new]; Definitions.countLimit = 64; }
    NSDictionary *form = [Definitions objectForKey:key];
    if (form) return form;
    NSDictionary *definition = AXBFormCatalogDefinition(key);
    if (!definition) return nil;
    NSDictionary *options = [definition[@"axb"] isKindOfClass:NSDictionary.class] ? definition[@"axb"] : nil;
    NSString *stored = [options[@"automationKey"] isKindOfClass:NSString.class] && [options[@"automationKey"] length] ? options[@"automationKey"] : nil;
    form = @{@"name": stored ?: key.lastPathComponent, @"objects": AXBGenericFormsObjects(definition),
             @"header": [definition[@"markerHeader"] isKindOfClass:NSNumber.class] ? definition[@"markerHeader"] : @0,
             @"body": [definition[@"markerBody"] isKindOfClass:NSNumber.class] ? definition[@"markerBody"] : @0};
    [Definitions setObject:form forKey:key];
    return form;
}

// An object's own rectangle in its layer, as AXBGenericFormsObjectArea finds it, also where the
// window's size or code has made it larger or smaller than its definition: the margin 4D draws
// around an object depends on its type alone.
static NSRect ObjectRect(CALayer *layer, NSDictionary *info) {
    NSRect bounds = NSRectFromCGRect(layer.bounds);
    NSString *type = info[@"type"];
    CALayer *inner = [type isEqual:@"subform"] ? AXBInternalSubformContext(layer) : nil;
    if (inner) return NSRectFromCGRect(inner.frame);
    CGFloat wide = NSWidth(bounds) - [info[@"width"] doubleValue], high = NSHeight(bounds) - [info[@"height"] doubleValue];
    if (wide >= 0 && wide <= 34 && high >= 0 && high <= 34) return AXBGenericFormsObjectArea(layer, info);
    CGFloat before = 0, after = 0;
    if ([type isEqual:@"input"] || [type isEqual:@"combo"]) { before = 10; after = 23; }
    else if ([type isEqual:@"listbox"]) before = after = 5;
    if (NSWidth(bounds) <= before + after || NSHeight(bounds) <= before + after) return bounds;
    return NSMakeRect(NSMinX(bounds) + before, NSMinY(bounds) + after, NSWidth(bounds) - before - after, NSHeight(bounds) - before - after);
}

// How many of a form's drawn objects lie where a definition puts them.
static NSUInteger Placed(CALayer *context, NSDictionary<NSString *, NSDictionary *> *objects) {
    NSUInteger count = 0;
    CGFloat height = NSHeight(context.bounds);
    for (CALayer *layer in context.sublayers) {
        NSDictionary *info = layer.name ? objects[layer.name] : nil;
        if (!info) continue;
        NSRect area = NSOffsetRect(AXBGenericFormsObjectArea(layer, info), NSMinX(layer.frame), NSMinY(layer.frame));
        if (fabs(NSMinX(area) - [info[@"left"] doubleValue]) <= 1 && fabs(height - NSMaxY(area) - [info[@"top"] doubleValue]) <= 1 &&
            fabs(NSWidth(area) - [info[@"width"] doubleValue]) <= 1) count++;
    }
    return count;
}

// The titles HIToolbox drew in a list box's layer.
static NSArray<NSString *> *DrawnTitles(CALayer *layer) {
    NSArray<NSString *> *texts = AXBDrawnTextWithThemedForLayer(layer);
    NSMutableArray *titles = [NSMutableArray new];
    for (NSNumber *index in [AXBDrawnTextThemedBoxesForLayer(layer).allKeys sortedArrayUsingSelector:@selector(compare:)])
        if (index.unsignedIntegerValue < texts.count) [titles addObject:[texts[index.unsignedIntegerValue] stringByReplacingOccurrencesOfString:@" " withString:@""]];
    return titles;
}

// How well a definition's columns agree with the titles its list boxes draw.
static NSInteger Titled(CALayer *context, NSDictionary<NSString *, NSDictionary *> *objects) {
    NSInteger count = 0;
    for (CALayer *layer in context.sublayers) {
        NSDictionary *info = layer.name ? objects[layer.name] : nil;
        if (![info[@"type"] isEqual:@"listbox"]) continue;
        NSCountedSet *drawn = [NSCountedSet setWithArray:DrawnTitles(layer)];
        if (!drawn.count) continue;
        for (NSDictionary *column in info[@"columns"]) {
            NSString *title = [column[@"header"] stringByReplacingOccurrencesOfString:@" " withString:@""];
            if (!title.length || [column[@"hidden"] boolValue]) continue;
            if ([drawn countForObject:title]) { count++; [drawn removeObject:title]; } else count--;
        }
    }
    return count;
}

static BOOL NamesPassword(NSDictionary *info, NSString *name);

// What several definitions agree on, where nothing tells which of them is drawn.
static NSDictionary *Common(NSArray<NSDictionary *> *forms) {
    NSMutableDictionary *objects = [NSMutableDictionary new];
    [(NSDictionary *)forms.firstObject[@"objects"] enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSDictionary *info, BOOL *stop) {
        (void)stop;
        NSMutableDictionary *kept = [info mutableCopy];
        for (NSDictionary *form in forms) {
            NSDictionary *other = form[@"objects"][name];
            if (![other[@"type"] isEqual:info[@"type"]]) return;
            for (NSString *key in info) if (![other[key] isEqual:info[key]]) [kept removeObjectForKey:key];
            // A field that any of them protects may hold a password.
            if (NamesPassword(other, name)) kept[@"protected"] = @YES;
        }
        objects[name] = kept;
    }];
    return objects;
}

// The form a context draws: the one that defines its objects, and of several, the one that puts
// them where they are. Forms that only their names tell apart leave the name unknown, "form", as
// the bridge publishes a form it cannot name: a wrong name would be worse.
static NSDictionary *MatchContext(CALayer *context) {
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (CALayer *layer in context.sublayers) if (layer.name.length) [names addObject:layer.name];
    if (!names.count) return nil;
    NSString *signature = [names componentsJoinedByString:@"\n"];
    NSDictionary *known = Matches[signature];
    if ([known[@"several"] boolValue]) {
        // Forms with the same objects differ in where they put them, or in their lists' columns.
        NSMutableString *layout = [signature mutableCopy];
        for (CALayer *layer in context.sublayers) {
            if (!layer.name.length) continue;
            CGRect frame = layer.frame;
            [layout appendFormat:@"\n%d %d %d", (int)lround(CGRectGetMinX(frame)), (int)lround(CGRectGetHeight(context.bounds) - CGRectGetMaxY(frame)), (int)lround(CGRectGetWidth(frame))];
            if ([known[@"lists"] containsObject:layer.name]) [layout appendFormat:@" %@", [DrawnTitles(layer) componentsJoinedByString:@"\t"]];
        }
        signature = layout;
        known = Matches[signature];
    }
    if (known) return known;
    std::unordered_map<uint32_t, NSUInteger> votes;
    for (NSString *name in names) {
        uint64_t hash = NameHash(name);
        auto at = std::lower_bound(Index.begin(), Index.end(), hash, [](const AXBIndexEntry &entry, uint64_t value) { return entry.name < value; });
        for (; at != Index.end() && at->name == hash; ++at) votes[at->form]++;
    }
    NSUInteger top = 0;
    for (const auto &vote : votes) top = MAX(top, vote.second);
    NSDictionary *match = @{@"name": @"form", @"objects": @{}};
    // Code can add objects to a form as it runs, so not every one need be defined.
    if (top && top * 10 >= names.count * 8) {
        std::vector<uint32_t> tied;
        for (const auto &vote : votes) if (vote.second == top) tied.push_back(vote.first);
        std::sort(tied.begin(), tied.end());
        if (tied.size() <= 512) {
            NSMutableArray<NSDictionary *> *best = [NSMutableArray new];
            NSMutableSet<NSString *> *lists = [NSMutableSet new];
            NSInteger placed = NSIntegerMin;
            for (uint32_t form : tied) {
                NSDictionary *candidate = FormNamed(IndexKeys[form]);
                if (!candidate) continue;
                if (tied.size() > 1)
                    for (NSString *name in names) if ([candidate[@"objects"][name][@"type"] isEqual:@"listbox"]) [lists addObject:name];
                NSInteger count = tied.size() > 1 ? (NSInteger)Placed(context, candidate[@"objects"]) + Titled(context, candidate[@"objects"]) : 0;
                if (count > placed) { [best removeAllObjects]; placed = count; }
                if (count == placed) [best addObject:candidate];
            }
            NSSet *published = [NSSet setWithArray:[best valueForKey:@"name"]];
            if (best.count == 1) match = best.firstObject;
            else if (best.count) match = @{@"name": published.count == 1 ? published.anyObject : @"form", @"objects": Common(best)};
            if (tied.size() > 1) {
                // The names alone stand for several forms: keep this one under its layout.
                if (!Matches || Matches.count > 512) Matches = [NSMutableDictionary new];
                NSString *plain = [names componentsJoinedByString:@"\n"];
                if (!Matches[plain]) { Matches[plain] = @{@"several": @YES, @"lists": lists}; return MatchContext(context); }
            }
        }
    }
    if (!Matches || Matches.count > 512) Matches = [NSMutableDictionary new];
    Matches[signature] = match;
    return match;
}

// A subform's form: the one its definition names while it draws that one's objects. Code can
// show another in its place.
static NSDictionary *MatchSubform(CALayer *context, NSDictionary *info) {
    NSString *detail = [info[@"detailForm"] isKindOfClass:NSString.class] ? info[@"detailForm"] : nil;
    if (detail.length) {
        NSInteger table = [info[@"table"] isKindOfClass:NSNumber.class] ? [info[@"table"] integerValue] : 0;
        NSDictionary *form = table > 0 ? FormNamed([NSString stringWithFormat:@"TableForms/%ld/%@", (long)table, detail]) : nil;
        if (!form) form = FormNamed([@"Forms/" stringByAppendingString:detail]);
        NSUInteger total = 0, held = 0;
        for (CALayer *layer in context.sublayers) if (layer.name.length) { total++; if (form[@"objects"][layer.name]) held++; }
        if (form && total && held * 10 >= total * 8) return form;
    }
    return MatchContext(context);
}

// MARK: Elements

// Windows that announced they are closing, by number: they get no more answers.
static NSMutableIndexSet *Closing;
static id CloseObserver;

// Where an element's object is: names and a number only, resolved again at each use, so that no
// reference to a window, view or layer outlives the request that made it.
@interface AXBLightElement : NSAccessibilityElement
@property(nonatomic) NSInteger windowNumber;
@property(nonatomic, copy) NSArray<NSString *> *layerPath;
@property(nonatomic, copy) NSDictionary *facts;
// For a part of its object, such as a cell: where it was found, in the object's layer.
@property(nonatomic, copy) NSValue *part;
// For a cell last seen open for typing: its row, its place and how far the list was scrolled.
@property(nonatomic, copy) NSDictionary *opened;
@property(nonatomic) NSTimeInterval readAt;
// The whole text of the field from 4D's editor, last read while it had the focus, with what 4D
// drew of it then and when that was.
@property(nonatomic, copy) NSString *editorText, *editorDrawn;
@property(nonatomic) NSTimeInterval editorAt;
// Once a field has drawn a password's marks, it never reports a value again.
@property(nonatomic) BOOL secure;
- (void)refresh;
- (void)refreshNow;
@end

static NSMutableDictionary<NSString *, AXBLightElement *> *Elements;
static NSMutableArray<NSString *> *ElementOrder;
static const NSUInteger ElementLimit = 512;
static std::atomic<bool> NotificationWanted{false};

static NSDictionary *DescribePath(NSInteger windowNumber, NSArray<NSString *> *path, NSValue *part);
static NSDictionary *DescribeClosed(NSInteger windowNumber, NSArray<NSString *> *path, NSDictionary *cell);

static NSString *Trimmed(NSString *text) { return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; }

@implementation AXBLightElement
- (void)refreshNow { self.readAt = 0; [self refresh]; }
- (void)refresh {
    if (Ran(^{ [self read]; })) return;
    // What the object holds now is not known.
    NSMutableDictionary *kept = [self.facts mutableCopy];
    [kept removeObjectsForKeys:@[@"value", @"complete", @"drawn", @"field"]];
    self.facts = kept; self.editorText = self.editorDrawn = nil;
}
- (void)read {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!NSThread.isMainThread || !self.layerPath || now - self.readAt < 0.02) return;
    self.readAt = now;
    // A window that closed leaves the last facts: the client can still learn what it clicked.
    NSDictionary *facts = DescribePath(self.windowNumber, self.layerPath, self.part);
    if (self.opened && !([facts[@"identifier"] isEqual:self.facts[@"identifier"]] && [facts[@"opened"][@"row"] isEqual:self.opened[@"row"]]))
        // Closed since. Its place is known exactly, while the list has not scrolled.
        facts = DescribeClosed(self.windowNumber, self.layerPath, self.facts) ?: facts ? @{} : nil;
    if ([facts[@"identifier"] isEqual:self.facts[@"identifier"]]) [self adopt:facts];
    else if (facts && self.part) {
        // Another cell is there now, as after a scroll: what this one holds is no longer known.
        NSMutableDictionary *kept = [self.facts mutableCopy];
        [kept removeObjectsForKeys:@[@"value", @"complete"]];
        self.facts = kept;
        // A cell that has just closed can be asked before 4D draws it. What was entered is kept for then.
        if (!self.opened) self.editorText = self.editorDrawn = nil;
    }
}
- (void)adopt:(NSDictionary *)facts {
    if ([facts[@"secure"] boolValue]) self.secure = YES;
    self.opened = facts[@"opened"];
    NSMutableDictionary *kept = [facts mutableCopy];
    // Text that 4D has not drawn any of yet may be a password's: it is held here, and given only once
    // 4D draws all of it.
    NSString *undrawn = facts[@"undrawn"];
    [kept removeObjectsForKeys:@[@"undrawn", @"taken"]];
    if (self.secure) { self.editorText = self.editorDrawn = nil; [kept removeObjectForKey:@"drawn"]; [kept removeObjectForKey:@"value"]; [kept removeObjectForKey:@"complete"]; }
    else if ([facts[@"complete"] boolValue]) {
        self.editorText = facts[@"value"]; self.editorDrawn = facts[@"drawn"];
        self.editorAt = NSProcessInfo.processInfo.systemUptime;
    } else if (undrawn) {
        self.editorText = undrawn; self.editorDrawn = nil;
        self.editorAt = NSProcessInfo.processInfo.systemUptime;
    } else if (self.editorText) {
        // 4D draws only the part of a long value that fits: just after the focus leaves, the editor's
        // text is still the whole of it, as long as 4D draws the same. Anything else, such as a
        // handler's correction or another record, is a new value of which only the drawn part is known.
        // A closed cell, and a field typed in faster than 4D drew it, now show all of what was typed.
        NSString *shown = self.part ? facts[@"value"] ?: facts[@"taken"] : facts[@"drawn"], *typed = self.editorText;
        BOOL whole = [shown isKindOfClass:NSString.class] && typed.length && [typed isEqual:shown];
        BOOL same = (whole || (self.editorDrawn && [self.editorDrawn isEqual:facts[@"drawn"]])) && NSProcessInfo.processInfo.systemUptime - self.editorAt < 2;
        if (same) { kept[@"value"] = self.editorText; kept[@"complete"] = kept[@"field"] = @YES; }
        // 4D can still be about to draw a cell that has just closed.
        else if (!self.opened) self.editorText = self.editorDrawn = nil;
    }
    self.facts = kept;
}
- (BOOL)isAccessibilityElement { return YES; }
- (id)accessibilityWindow { return nil; }
- (id)accessibilityTopLevelUIElement { return nil; }
- (id)accessibilityParent { return NSApp; }
- (NSArray *)accessibilityChildren { return @[]; }
- (id)accessibilityHitTest:(NSPoint)point { (void)point; return self; }
- (NSString *)accessibilityRole { return self.facts[@"role"]; }
- (NSString *)accessibilitySubrole { return self.secure ? NSAccessibilitySecureTextFieldSubrole : self.facts[@"subrole"]; }
- (NSString *)accessibilityIdentifier { return self.facts[@"identifier"]; }
- (NSString *)accessibilityLabel { return self.facts[@"label"]; }
- (NSString *)accessibilityHelp { return self.facts[@"help"]; }
- (NSString *)accessibilityPlaceholderValue { return self.facts[@"placeholder"]; }
- (id)accessibilityValue { [self refresh]; return self.facts[@"value"]; }
- (NSRect)accessibilityFrame { return [self.facts[@"frame"] rectValue]; }
// The place in the list of a row whose identifier has only its place on screen.
- (NSRange)accessibilityRowIndexRange { return NSMakeRange((NSUInteger)[self.facts[@"index"] integerValue], 1); }
// Left out where it is not known, rather than claimed.
- (BOOL)isAccessibilityEnabled { return [self.facts[@"enabled"] boolValue]; }
- (BOOL)isAccessibilityFocused {
    __block BOOL focused = NO;
    Ran(^{ focused = AXBLightFocusedElement() == self; });
    return focused;
}
- (BOOL)accessibilityShouldSendNotification:(NSString *)notification { (void)notification; NotificationWanted = true; return YES; }
// These answers only describe: acting on a control wakes the bridge first.
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (selector == @selector(isAccessibilityEnabled) && !self.facts[@"enabled"]) return NO;
    if (selector == @selector(accessibilityRowIndexRange) && !self.facts[@"index"]) return NO;
    if (selector == @selector(accessibilityPerformPress) || selector == @selector(setAccessibilityValue:) || selector == @selector(setAccessibilityFocused:)) return NO;
    return [super isAccessibilitySelectorAllowed:selector];
}
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (NSArray *)accessibilityAttributeNames {
    NSMutableArray *names = [[super accessibilityAttributeNames] mutableCopy];
    if (!self.facts[@"enabled"]) [names removeObject:NSAccessibilityEnabledAttribute];
    return self.facts[@"complete"] || [self.facts[@"field"] boolValue] ? [names arrayByAddingObject:@"AXBValueComplete"] : names;
}
- (id)accessibilityAttributeValue:(NSString *)attribute {
    if ([attribute isEqual:NSAccessibilityEnabledAttribute] && !self.facts[@"enabled"]) return nil;
    if ([attribute isEqual:@"AXBValueComplete"]) { [self refresh]; return self.secure || ![self.facts[@"field"] boolValue] ? nil : @([self.facts[@"complete"] boolValue]); }
    return [super accessibilityAttributeValue:attribute];
}
#pragma clang diagnostic pop
@end

// One element for each object of a window, so that a client can compare answers.
static AXBLightElement *ElementFor(NSInteger windowNumber, NSArray<NSString *> *path, NSDictionary *facts) {
    if (!facts[@"identifier"]) return nil;
    if (!Elements) { Elements = [NSMutableDictionary new]; ElementOrder = [NSMutableArray new]; }
    // Rows that take the same place on screen in turn are not one cell.
    NSString *key = [NSString stringWithFormat:@"%ld %@ %@ %@", (long)windowNumber, facts[@"identifier"], [path componentsJoinedByString:@"/"] ?: @"", facts[@"index"] ?: @""];
    AXBLightElement *element = Elements[key];
    if (element) [ElementOrder removeObject:key];
    else {
        element = [AXBLightElement new];
        element.windowNumber = windowNumber;
        element.layerPath = path;
        Elements[key] = element;
    }
    element.part = facts[@"at"];
    [ElementOrder addObject:key];
    if (ElementOrder.count > ElementLimit) { [Elements removeObjectForKey:ElementOrder.firstObject]; [ElementOrder removeObjectAtIndex:0]; }
    [element adopt:facts];
    element.readAt = NSProcessInfo.processInfo.systemUptime;
    return element;
}

// MARK: Describing one object

static NSString *Drawn(CALayer *layer) {
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *text in AXBDrawnTextForLayer(layer) ?: AXBDrawnTextWithThemedForLayer(layer)) if (Trimmed(text).length) [parts addObject:Trimmed(text)];
    return [parts componentsJoinedByString:@" "];
}

static NSRect ScreenFrame(NSWindow *window, NSView *view, CALayer *layer, NSRect area) {
    NSRect inView = NSRectFromCGRect([view.layer convertRect:NSRectToCGRect(area) fromLayer:layer]);
    return [window convertRectToScreen:[view convertRect:[view convertRectFromLayer:inView] toView:nil]];
}

// 4D draws a password as marks. A field named for one is protected before it is typed in.
static BOOL DrawsMarks(NSString *text) {
    static NSCharacterSet *others;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ others = [NSCharacterSet characterSetWithCharactersInString:@"*\u2022\u25CF"].invertedSet; });
    return text.length && [text rangeOfCharacterFromSet:others].location == NSNotFound;
}
static BOOL NamesPassword(NSDictionary *info, NSString *name) {
    if ([info[@"protected"] boolValue]) return YES;
    for (id text in @[name ?: @"", info[@"dataSource"] ?: @"", info[@"placeholder"] ?: @"", info[@"label"] ?: @""])
        if ([text isKindOfClass:NSString.class] && [text rangeOfString:@"pass ?(word|code|phrase|wd)|(^|[^a-z])(pwd|pin|cvv|cvc)([^a-z]|$)" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    return NO;
}

// The words of the field or variable a control shows, as the bridge names a control nothing labels.
static NSString *SourceName(NSDictionary *info) {
    if (![info[@"dataSource"] isKindOfClass:NSString.class]) return nil;
    NSString *source = [info[@"dataSource"] stringByReplacingOccurrencesOfString:@":(C[0-9]+|K[0-9]+:[0-9]+|[0-9]+)|^\\[[^\\]]*\\]|^Form\\." withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, [info[@"dataSource"] length])];
    source = [source stringByReplacingOccurrencesOfString:@"^\\[[^\\]]*\\]|^Form\\." withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, source.length)];
    return AXBGenericFormsObjectName(source, NO);
}

// The caption on a field's left, or just above it.
static NSString *CaptionFor(CALayer *layer, NSRect area, CALayer *context, NSDictionary *objects) {
    NSRect field = NSOffsetRect(area, NSMinX(layer.frame), NSMinY(layer.frame));
    NSString *best = nil;
    CGFloat distance = CGFLOAT_MAX;
    for (CALayer *other in context.sublayers) {
        NSDictionary *info = other.name ? objects[other.name] : nil;
        if (other.hidden || !([info[@"type"] isEqual:@"text"] || [info[@"type"] isEqual:@"groupBox"])) continue;
        NSRect text = NSOffsetRect(ObjectRect(other, info), NSMinX(other.frame), NSMinY(other.frame));
        CGFloat gap = CGFLOAT_MAX;
        if (fabs(NSMidY(text) - NSMidY(field)) < 10 && NSMaxX(text) <= NSMinX(field) + 20) gap = NSMinX(field) - NSMaxX(text);
        else if (NSMinX(text) < NSMaxX(field) && NSMaxX(text) > NSMinX(field)) {
            CGFloat above = NSMinY(text) - NSMaxY(field);
            if (above >= -4 && above < 30) gap = above + 40;
        }
        if (gap < -20 || gap >= 120 || gap >= distance) continue;
        NSString *title = AXBGenericFormsPlain(Drawn(other)) ?: AXBGenericFormsPlain(info[@"text"]);
        if (!title || [title rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location == NSNotFound) continue;
        distance = gap; best = title;
    }
    return [best stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@": "]];
}

// The whole text of the focused field, from 4D's editor. It is used only where 4D already drew a
// part of it: a password's editor holds the password, and what 4D drew tells it apart.
static NSString *EditorText(NSWindow *window, NSString *drawn, NSString *placeholder = nil, NSString **undrawn = nullptr) {
    id client = window.firstResponder;
    if (!window.isKeyWindow || DrawsMarks(drawn) || ![client conformsToProtocol:@protocol(NSTextInputClient)]) return nil;
    if (![client respondsToSelector:@selector(attributedSubstringForProposedRange:actualRange:)] || [client hasMarkedText]) return nil;
    NSString *text = [[client attributedSubstringForProposedRange:NSMakeRange(0, 65536) actualRange:NULL] string];
    // An empty field draws nothing, or its placeholder.
    if (!drawn.length || [drawn isEqual:placeholder]) {
        if (text.length && undrawn) *undrawn = text;
        return text.length ? nil : @"";
    }
    return [text containsString:drawn] ? text : nil;
}

// The columns of a list box where 4D's record has them, in its layer: each visible one, with its key.
// Nil when the titles 4D drew, or the lines between them, do not agree with it.
static NSArray<NSDictionary *> *PlacedColumns(CALayer *layer, NSRect object, CGFloat band, NSArray<NSDictionary *> *recorded, NSNumber *scrolled, NSArray<NSDictionary *> *defined) {
    if (!recorded.count || !scrolled) return nil;
    NSMutableArray<NSDictionary *> *columns = [NSMutableArray new];
    NSMutableArray<NSNumber *> *edges = [NSMutableArray new];
    CGFloat x = NSMinX(object) - scrolled.doubleValue; // 4D counts a click on the frame as the first column's.
    for (NSDictionary *column in recorded) {
        NSDictionary *named = nil;
        for (NSDictionary *item in defined) if ([item[@"name"] isEqual:column[@"name"]]) named = item;
        CGFloat width = [column[@"width"] doubleValue];
        [columns addObject:@{@"key": named[@"key"] ?: @"", @"tick": named[@"tick"] ?: @NO, @"textless": named[@"textless"] ?: @YES, @"x": @(x), @"width": @(width), @"header": named[@"header"] ?: @""}];
        x += width;
        [edges addObject:@(x + 1)];
    }
    // What 4D drew has to agree, a point further in than where it counts a click. Each title stands
    // in one column, and is not the title of another.
    NSArray<NSString *> *texts = AXBDrawnTextWithThemedForLayer(layer);
    NSDictionary<NSNumber *, NSValue *> *boxes = AXBDrawnTextThemedBoxesForLayer(layer);
    NSString *(^plain)(NSString *) = ^(NSString *text) { return [text stringByReplacingOccurrencesOfString:@" " withString:@""]; };
    for (NSNumber *index in boxes) {
        NSRect box = boxes[index].rectValue;
        NSDictionary *holder = nil;
        for (NSDictionary *column in columns) {
            CGFloat start = [column[@"x"] doubleValue] + 1;
            if (NSMidX(box) >= start && NSMidX(box) < start + [column[@"width"] doubleValue]) holder = column;
        }
        if (!holder || index.unsignedIntegerValue >= texts.count) return nil;
        CGFloat start = [holder[@"x"] doubleValue] + 1;
        if (NSMinX(box) < start - 3 || NSMaxX(box) > start + [holder[@"width"] doubleValue] + 3) return nil;
        NSString *title = plain(texts[index.unsignedIntegerValue]);
        if ([title isEqual:plain(holder[@"header"])]) continue;
        for (NSDictionary *column in defined) if ([title isEqual:plain(column[@"header"])]) return nil;
    }
    // Each line is at the edge of one, unless it is a stroke of a title's letters.
    for (NSNumber *line in band > 0 ? AXBGenericFormsColumnLines(layer, object, band) : @[]) {
        BOOL edge = line.doubleValue > x - 1 || line.doubleValue > NSMaxX(object) - 20;
        for (NSNumber *at in edges) edge |= fabs(at.doubleValue - line.doubleValue) <= 3;
        for (NSValue *box in boxes.allValues) edge |= line.doubleValue > NSMinX(box.rectValue) && line.doubleValue < NSMaxX(box.rectValue);
        if (!edge) return nil;
    }
    return columns;
}

// Without 4D's record: the drawn columns, only where they are the definition's, one for one from the
// first, each as wide. Code or the user can have hidden, moved or resized any of them.
static NSArray<NSDictionary *> *DefinedColumns(NSArray<NSDictionary *> *drawn, NSArray<NSDictionary *> *defined, CGFloat end) {
    // Beside the last column 4D can draw an empty strip, which no definition has.
    BOOL strip = defined.count && drawn.count == defined.count + 1;
    if (strip) drawn = [drawn subarrayWithRange:NSMakeRange(0, defined.count)];
    if (!drawn.count || drawn.count > defined.count) return nil;
    NSMutableArray<NSDictionary *> *columns = [NSMutableArray new];
    for (NSUInteger i = 0; i < drawn.count; i++) {
        CGFloat width = [drawn[i][@"width"] doubleValue], want = [defined[i][@"width"] doubleValue];
        BOOL last = !strip && i + 1 == drawn.count, whole = drawn.count == defined.count;
        if (last ? width < want - 3 && (whole || [drawn[i][@"x"] doubleValue] + want < end - 20) : fabs(width - want) > 3) return nil;
        if (last && !whole && width > want + 3) return nil;
        NSMutableDictionary *column = [defined[i] mutableCopy];
        column[@"x"] = drawn[i][@"x"]; column[@"width"] = @(MIN(width, last ? want : width));
        [columns addObject:column];
    }
    return columns;
}

// The rows a list box draws, each once: cells in different fonts sit a point or two apart on one
// row, and read as rows of their own. Each is its top edge and its cells' texts.
static NSArray<NSDictionary *> *MergedRows(NSArray<NSDictionary *> *rows) {
    NSMutableArray<NSDictionary *> *merged = [NSMutableArray new];
    for (NSDictionary *row in rows) {
        CGFloat top = NSMaxY([row[@"area"] rectValue]);
        NSDictionary *last = merged.lastObject;
        if (!last || [last[@"top"] doubleValue] - top > 5) { [merged addObject:@{@"top": @(top), @"cells": row[@"cells"]}]; continue; }
        NSMutableArray *cells = [NSMutableArray new];
        [(NSArray *)last[@"cells"] enumerateObjectsUsingBlock:^(NSString *text, NSUInteger i, BOOL *stop) {
            (void)stop;
            NSString *more = i < [row[@"cells"] count] ? row[@"cells"][i] : @"";
            [cells addObject:text.length && more.length ? [NSString stringWithFormat:@"%@ %@", text, more] : text.length ? text : more];
        }];
        [merged removeLastObject];
        [merged addObject:@{@"top": last[@"top"], @"cells": cells}];
    }
    return merged;
}

// The distance from one row to the next, measured over all of them. 0 when rows differ in height,
// or only one is drawn.
static CGFloat RowPitch(NSArray<NSDictionary *> *rows) {
    CGFloat least = 0, first = [rows.firstObject[@"top"] doubleValue], span = first - [rows.lastObject[@"top"] doubleValue];
    for (NSUInteger i = 1; i < rows.count; i++) {
        CGFloat step = [rows[i - 1][@"top"] doubleValue] - [rows[i][@"top"] doubleValue];
        if (!least || step < least) least = step;
    }
    if (!least) return 0;
    // The least step can be short by the point or two that fonts differ: whole rows make up the span.
    for (CGFloat guess = least; guess <= least + 4; guess += 0.5) {
        CGFloat pitch = span / MAX(1, round(span / guess));
        BOOL even = YES;
        for (NSDictionary *row in rows) {
            CGFloat place = (first - [row[@"top"] doubleValue]) / pitch;
            even = even && fabs(place - round(place)) * pitch <= 2;
        }
        // 4D's rows are whole points high.
        if (even && fabs(pitch - round(pitch)) * rows.count < 4) return round(pitch);
    }
    return 0;
}

// The cell of a list box at a point, in the bridge's grid identifiers; nil when no row or column
// is certain there.
static NSDictionary *CellAt(CALayer *layer, NSDictionary *info, CGPoint point, NSString *table, NSNumber *scrolled, NSNumber *header, NSArray<NSDictionary *> *recorded, NSNumber *sideways, NSString *openColumn, NSInteger open, NSRect editor) {
    if (AXBDrawnBlank(layer)) return nil; // What it drew before is gone.
    NSRect object = ObjectRect(layer, info);
    NSMutableDictionary *sized = [info mutableCopy];
    sized[@"width"] = @(NSWidth(object)); sized[@"height"] = @(NSHeight(object));
    // The height of the titles as 4D has it. A definition can give it in lines of text, whose height
    // depends on the font: that of 4D's own is used where the record cannot be read.
    CGFloat band = header ? header.doubleValue : [info[@"headerHeight"] doubleValue];
    if (!header && [info[@"headerHeight"] isKindOfClass:NSString.class] && [info[@"headerHeight"] hasSuffix:@"em"]) band = band * 15 + 2;
    if (!header && band <= 0 && ![info[@"showHeaders"] isEqual:@NO]) band = 22;
    if (band > 0) sized[@"headerHeight"] = @(band);
    else { [sized removeObjectForKey:@"headerHeight"]; sized[@"showHeaders"] = @NO; }
    NSMutableArray<NSDictionary *> *defined = [NSMutableArray new];
    for (NSDictionary *item in info[@"columns"]) if (![item[@"hidden"] boolValue]) [defined addObject:item];
    NSArray<NSDictionary *> *known = PlacedColumns(layer, object, band, recorded, sideways, info[@"columns"]);
    if (recorded && !known) return nil;
    if (known) sized[@"placed"] = known;
    NSDictionary *model = AXBGenericFormsListbox(layer, sized);
    NSArray<NSDictionary *> *columns = model[@"columns"], *rows = MergedRows(model[@"rows"]);
    // A list of blank rows draws none: its titles and its open cell are certain without them.
    BOOL titled = recorded && band > 0 && point.y >= NSMaxY(object) - band;
    if (!rows.count && !open && !titled) return nil;
    if (!known) known = DefinedColumns(columns, defined, NSMaxX(object));
    if (!known.count || known.count > columns.count) return nil;
    NSUInteger column = NSNotFound;
    for (NSUInteger i = 0; i < known.count; i++) {
        CGFloat x = [known[i][@"x"] doubleValue];
        if (point.x >= x && point.x < x + [known[i][@"width"] doubleValue]) column = i;
    }
    // On an edge between two columns neither is named: 4D rounds the place of a click there. Lines
    // measured in the picture are less exact than 4D's record.
    CGFloat edgeless = recorded ? 1 : 3;
    for (NSUInteger i = 0; !open && i < known.count; i++) {
        CGFloat x = [known[i][@"x"] doubleValue];
        if ((i && fabs(point.x - x) < edgeless) || fabs(point.x - x - [known[i][@"width"] doubleValue]) < edgeless) return nil;
    }
    // 4D's record numbers the open cell's column too.
    NSString *opened = nil;
    for (NSDictionary *item in info[@"columns"]) if (openColumn && [item[@"name"] isEqual:openColumn]) opened = item[@"key"];
    if (column == NSNotFound || (open && recorded && ![known[column][@"key"] isEqual:opened])) return nil;
    NSString *key = known[column][@"key"];
    if (!key.length) return nil;
    CGFloat x = [known[column][@"x"] doubleValue], width = [known[column][@"width"] doubleValue];
    CGFloat body = NSMaxY(object) - band;
    if (!open && band > 0 && fabs(point.y - body) < 1) return nil;
    if (band > 0 && point.y >= body)
        return @{@"identifier": AXBIdentifierAppend(table, @[@"header", key]), @"role": NSAccessibilityButtonRole, @"label": columns[column][@"header"],
                 @"area": [NSValue valueWithRect:NSMakeRect(x, body, width, band)]};
    // 4D's record names the open cell's row; its editor lies over it.
    if (open && ![info[@"rowKeys"] boolValue])
        return @{@"identifier": AXBIdentifierAppend(table, @[@"cell", [NSString stringWithFormat:@"%ld", (long)open], key]), @"role": NSAccessibilityCellRole, @"area": [NSValue valueWithRect:editor]};
    CGFloat pitch = RowPitch(rows);
    BOOL single = rows.count == 1;
    if (single) pitch = NSHeight([[model[@"rows"] firstObject][@"area"] rectValue]);
    if (!pitch) return nil; // Rows of several heights: which one is there is not certain.
    // The drawn row there, and its place on screen. Rows that draw no text leave a gap, so places
    // are counted by distance, not by the rows found.
    NSDictionary *drawn = nil;
    CGFloat edge = 0;
    // 4D draws rows from the list's scrolled start. A row's text sits a little off its middle, so
    // its estimated edge is off too, by less than half a row: 4D's record has the exact one.
    BOOL exact = scrolled && (scrolled.doubleValue == 0 || !single);
    for (NSDictionary *row in rows) {
        CGFloat top = [row[@"top"] doubleValue];
        if (exact) top = body + scrolled.doubleValue - pitch * round((body + scrolled.doubleValue - top) / pitch);
        if (point.y <= top && point.y > top - pitch) { drawn = row; edge = top; }
    }
    // On an edge between two rows neither is named.
    CGFloat between = exact ? 1 : 3;
    if (!drawn || edge - point.y < between || point.y - edge + pitch < between) return nil;
    NSInteger number = lround((body - edge) / pitch) + 1;
    BOOL absolute = NO;
    // Lists the definition gives row keys of their own are numbered by those, which only 4D knows.
    if (scrolled && ![info[@"rowKeys"] boolValue]) {
        if (scrolled.doubleValue == 0 || !single) {
            double place = (scrolled.doubleValue + body - [drawn[@"top"] doubleValue]) / pitch;
            // Half way between two rows, which one it is stays uncertain.
            if (fabs(place - floor(place) - 0.5) > 0.1) { number = lround(place) + 1; absolute = YES; }
        }
    }
    if (number < 1) return nil;
    NSArray *cells = drawn[@"cells"];
    NSString *text = column < cells.count ? cells[column] : @"";
    BOOL textless = [known[column][@"textless"] boolValue], ticked = [known[column][@"tick"] boolValue];
    NSRect area = NSMakeRect(x, edge - pitch, width, pitch);
    NSString *identifier = AXBIdentifierAppend(table, @[absolute ? @"cell" : @"visible", [NSString stringWithFormat:@"%ld", (long)number], key]);
    // The tick box drawn in the cell. Of none, or of several, the state is not known.
    NSDictionary *tick = nil;
    NSUInteger ticks = 0;
    for (NSDictionary *item in AXBDrawnTicksForLayer(layer)) {
        NSRect box = [item[@"area"] rectValue];
        if (NSPointInRect(NSMakePoint(NSMidX(box), NSHeight(layer.bounds) - NSMidY(box)), area) && !ticks++) tick = item;
    }
    if (ticks || ticked) {
        // The bridge's own element for it: the checkbox in the cell, named by its column.
        NSMutableDictionary *box = [@{@"identifier": AXBIdentifierAppend(identifier, @[@"checkbox"]), @"role": NSAccessibilityCheckBoxRole, @"tick": @YES,
                                      @"area": [NSValue valueWithRect:area]} mutableCopy];
        NSString *title = AXBGenericFormsPlain(columns[column][@"header"]);
        if (title) box[@"label"] = title;
        if (ticks == 1) { box[@"value"] = tick[@"state"]; box[@"able"] = tick[@"enabled"]; }
        return box;
    }
    NSMutableDictionary *cell = [@{@"identifier": identifier, @"role": NSAccessibilityCellRole, @"area": [NSValue valueWithRect:area]} mutableCopy];
    if (text.length || !textless) cell[@"value"] = text;
    return cell;
}

// Holds the window while it is used: 4D can let go of it on another thread meanwhile.
struct AXBPlace { NSWindow *window; __unsafe_unretained NSView *view; __unsafe_unretained CALayer *form; };

// The cell of a list box that is open for typing: 4D edits it in a layer of its own over the row.
// Its value is the editor's text, and is left out where that cannot be told from a password.
static NSDictionary *OpenCell(const AXBPlace &place, CALayer *layer, NSDictionary *info, NSArray<NSString *> *path, NSString *table) {
    CALayer *editor = AXBInternalFormChild(layer, @"VStyledTextEditView");
    NSInteger row = editor && !editor.hidden ? AXBRecordOpenRow(place.window, path) : 0;
    if (!row) return nil;
    NSRect area = NSRectFromCGRect(editor.frame);
    CGPoint middle = CGPointMake(NSMidX(area), NSMidY(area));
    NSMutableDictionary *cell = [CellAt(layer, info, middle, table, AXBRecordScrollTop(place.window, path), AXBRecordHeaderHeight(place.window, path), AXBRecordColumns(place.window, path), AXBRecordScrollLeft(place.window, path), AXBRecordOpenColumn(place.window, path), row, area) mutableCopy];
    if (![cell[@"role"] isEqual:NSAccessibilityCellRole]) return nil;
    [cell removeObjectForKey:@"value"];
    cell[@"opened"] = @{@"row": @(row), @"column": AXBRecordOpenColumn(place.window, path) ?: @"", @"scroll": @[AXBRecordScrollTop(place.window, path) ?: @-1, AXBRecordScrollLeft(place.window, path) ?: @-1],
                         @"texts": AXBDrawnTextWithThemedForLayer(layer) ?: @[]};
    NSString *drawn = AXBDrawnBlank(editor) ? @"" : Drawn(editor), *key = [cell[@"identifier"] lastPathComponent];
    BOOL secure = DrawsMarks(drawn);
    for (NSDictionary *column in info[@"columns"])
        if ([AXBIdentifierSegment(column[@"key"]) isEqual:key]) secure |= NamesPassword(@{@"label": column[@"header"], @"protected": column[@"protected"] ?: @NO}, column[@"key"]);
    if (secure) cell[@"secure"] = @YES;
    else {
        NSString *undrawn = nil, *whole = EditorText(place.window, drawn, nil, &undrawn);
        cell[@"field"] = @YES; cell[@"drawn"] = drawn;
        if (undrawn) cell[@"undrawn"] = undrawn;
        if (whole) { cell[@"value"] = whole; cell[@"complete"] = @YES; }
    }
    cell[@"at"] = [NSValue valueWithPoint:NSPointFromCGPoint(middle)];
    return cell;
}

// The form a list subform repeats for each record.
static NSDictionary *RowForm(CALayer *context, NSDictionary *info) {
    NSString *name = [info[@"listForm"] isKindOfClass:NSString.class] ? info[@"listForm"] : nil;
    if (!name.length) return nil;
    if ([info[@"table"] isKindOfClass:NSNumber.class]) return FormNamed([NSString stringWithFormat:@"TableForms/%ld/%@", (long)[info[@"table"] integerValue], name]);
    // The definition names the table: only the one form that has every column drawn.
    NSMutableArray<NSString *> *drawn = [NSMutableArray new];
    for (CALayer *layer in context.sublayers) if ([layer.name hasPrefix:@"body_"]) [drawn addObject:[layer.name substringFromIndex:5]];
    NSString *signature = [NSString stringWithFormat:@"%@\n%@", name, [drawn componentsJoinedByString:@"\n"]];
    id known = RowForms[signature];
    if (!known) {
        NSUInteger count = 0;
        for (NSString *key in IndexKeys) {
            if (![key hasPrefix:@"TableForms/"] || ![key.lastPathComponent isEqual:name]) continue;
            NSDictionary *form = FormNamed(key);
            BOOL all = form != nil;
            for (NSString *column in drawn) all = all && form[@"objects"][column];
            if (all && !count++) known = form;
        }
        if (count != 1) known = NSNull.null;
        if (!RowForms || RowForms.count > 64) RowForms = [NSMutableDictionary new];
        RowForms[signature] = known;
    }
    return known == NSNull.null ? nil : known;
}

// The title above a column of a list subform, as the bridge finds it: the one text in its form's
// header that starts where the column does.
static NSString *RowTitle(NSDictionary *form, NSDictionary *item) {
    NSString *title = nil;
    for (NSDictionary *info in [form[@"objects"] allValues]) {
        if (![info[@"type"] isEqual:@"text"] || [info[@"top"] doubleValue] < 0 || [info[@"top"] doubleValue] + [info[@"height"] doubleValue] > [form[@"header"] doubleValue]) continue;
        NSString *text = AXBGenericFormsPlain(info[@"text"]);
        if (!text || fabs([info[@"left"] doubleValue] - [item[@"left"] doubleValue]) > 4) continue;
        if (title) return nil;
        title = text;
    }
    return title;
}

// The cell of a list subform that is open for typing. 4D draws a column's records into one layer, and
// moves the field in it to the row being edited. The bridge names these rows by their records'
// keys, which only 4D knows: here it is the place on screen, with the row's place in the list beside it.
static NSDictionary *OpenListCell(const AXBPlace &place, CALayer *layer, NSDictionary *info, NSArray<NSString *> *path, NSString *table) {
    NSArray<NSString *> *focused = AXBRecordFocusedPath(place.window);
    NSInteger row = 0, first = 0;
    if (focused.count != path.count + 1 || ![[focused subarrayWithRange:NSMakeRange(0, path.count)] isEqual:path] || !AXBRecordListRows(place.window, path, &row, &first) || !row) return nil;
    CALayer *inner = AXBInternalSubformContext(layer), *body = AXBInternalFormChild(inner, [@"body_" stringByAppendingString:focused.lastObject]);
    CALayer *field = AXBInternalFormChild(body, focused.lastObject);
    NSDictionary *form = field && !field.hidden ? RowForm(inner, info) : nil, *item = form[@"objects"][focused.lastObject];
    if (![@[@"input", @"combo"] containsObject:item[@"type"] ?: @""]) return nil;
    NSRect area = NSRectFromCGRect([layer convertRect:NSRectToCGRect(ObjectRect(field, item)) fromLayer:field]);
    NSString *drawn = AXBDrawnBlank(field) ? @"" : Drawn(field);
    NSString *identifier = AXBIdentifierAppend(table, @[@"visible", [NSString stringWithFormat:@"%ld", (long)(row - first + 1)], item[@"automationKey"] ?: focused.lastObject]);
    NSValue *held = [NSValue valueWithRect:NSRectFromCGRect([layer convertRect:field.bounds fromLayer:field])];
    NSMutableDictionary *cell = [@{@"identifier": identifier, @"role": NSAccessibilityCellRole, @"area": [NSValue valueWithRect:area],
                                   @"at": [NSValue valueWithPoint:NSMakePoint(NSMidX(area), NSMidY(area))], @"index": @(row - 1),
                                   @"opened": @{@"row": @(row), @"scroll": @[@(first)], @"body": body.name, @"field": held, @"texts": AXBDrawnTextWithThemedForLayer(body) ?: @[],
                                                   @"pitch": @([form[@"body"] doubleValue] - [form[@"header"] doubleValue])}} mutableCopy];
    NSString *title = AXBGenericFormsPlain(item[@"label"]) ?: RowTitle(form, item);
    if (title) cell[@"label"] = title;
    if (NamesPassword(item, focused.lastObject) || NamesPassword(@{}, title) || DrawsMarks(drawn)) { cell[@"secure"] = @YES; return cell; }
    NSString *placeholder = AXBGenericFormsPlain(item[@"placeholder"]), *undrawn = nil, *whole = EditorText(place.window, drawn, placeholder, &undrawn);
    cell[@"field"] = @YES; cell[@"drawn"] = drawn;
    if (undrawn) cell[@"undrawn"] = undrawn;
    if (whole) { cell[@"value"] = whole; cell[@"complete"] = @YES; }
    return cell;
}

// The same for a point, only where the point is in that cell.
static NSDictionary *OpenListCellAt(const AXBPlace &place, CALayer *layer, NSDictionary *info, NSArray<NSString *> *path, NSString *table, const CGPoint *point, BOOL focused) {
    NSDictionary *cell = point || focused ? OpenListCell(place, layer, info, path, table) : nil;
    return cell && point && !NSPointInRect(NSPointFromCGPoint(*point), [cell[@"area"] rectValue]) ? nil : cell;
}

static NSDictionary *Describe(const AXBPlace &place, CALayer *context, NSDictionary *objects, CALayer *layer, NSArray<NSString *> *path, NSString *base, const CGPoint *point, BOOL focused) {
    NSDictionary *info = objects[layer.name] ?: @{};
    NSString *type = info[@"type"] ?: @"";
    NSString *identifier = AXBIdentifierAppend(base, @[info[@"automationKey"] ?: layer.name]);
    NSRect area = ObjectRect(layer, info);
    NSString *drawn = Drawn(layer), *stored = AXBGenericFormsPlain(info[@"label"]), *help = AXBGenericFormsPlain(info[@"tooltip"]);
    NSMutableDictionary *facts = [@{@"identifier": identifier} mutableCopy];
    if (help) facts[@"help"] = help;
    NSString *label = nil;
    if ([type isEqual:@"button"] || [type isEqual:@"pictureButton"]) {
        facts[@"role"] = NSAccessibilityButtonRole;
        label = stored ?: AXBGenericFormsPlain(drawn) ?: AXBGenericFormsPlain(info[@"text"]) ?: help ?: AXBGenericFormsObjectName(layer.name, YES) ?: AXBGenericFormsPictureName(info[@"picture"] ?: info[@"icon"]);
    } else if ([type isEqual:@"checkbox"] || [type isEqual:@"radio"]) {
        facts[@"role"] = [type isEqual:@"radio"] ? NSAccessibilityRadioButtonRole : NSAccessibilityCheckBoxRole;
        label = stored ?: AXBGenericFormsPlain(drawn) ?: AXBGenericFormsPlain(info[@"text"]) ?: help;
        if (!info[@"style"] || [info[@"style"] isEqual:@"regular"]) {
            NSNumber *state = AXBGenericFormsDrawnState(layer, NSMinX(area));
            if (state) facts[@"value"] = state;
        }
    } else if ([type isEqual:@"input"] || [type isEqual:@"combo"]) {
        BOOL combo = [type isEqual:@"combo"];
        if (AXBDrawnBlank(layer)) drawn = @"";
        facts[@"role"] = combo ? NSAccessibilityComboBoxRole : [info[@"multiline"] isEqual:@"yes"] ? NSAccessibilityTextAreaRole : NSAccessibilityTextFieldRole;
        NSString *placeholder = AXBGenericFormsPlain(info[@"placeholder"]);
        if (placeholder) facts[@"placeholder"] = placeholder;
        label = stored ?: CaptionFor(layer, area, context, objects) ?: placeholder ?: help ?: SourceName(info);
        if (NamesPassword(info, layer.name) || DrawsMarks(drawn)) { facts[@"secure"] = @YES; facts[@"role"] = NSAccessibilityTextFieldRole; }
        else {
            NSString *undrawn = nil, *whole = focused ? EditorText(place.window, drawn, placeholder, &undrawn) : nil;
            if (undrawn) facts[@"undrawn"] = undrawn;
            facts[@"field"] = @YES;
            facts[@"drawn"] = drawn;
            facts[@"value"] = whole ?: placeholder && [drawn isEqual:placeholder] ? whole ?: @"" : drawn;
            if (whole) facts[@"complete"] = @YES;
        }
    } else if ([type isEqual:@"dropdown"]) {
        facts[@"role"] = NSAccessibilityPopUpButtonRole;
        label = stored ?: help ?: CaptionFor(layer, area, context, objects) ?: SourceName(info);
        facts[@"value"] = drawn;
    } else if ([type isEqual:@"listbox"]) {
        facts[@"role"] = NSAccessibilityTableRole;
        label = stored ?: help ?: AXBGenericFormsObjectName(layer.name, NO);
        NSDictionary *open = point || focused ? OpenCell(place, layer, info, path, identifier) : nil;
        if (point || open) {
            NSMutableDictionary *cell = [open mutableCopy];
            if (point && !NSPointInRect(NSPointFromCGPoint(*point), [open[@"area"] rectValue])) {
                cell = [CellAt(layer, info, *point, identifier, AXBRecordScrollTop(place.window, path), AXBRecordHeaderHeight(place.window, path), AXBRecordColumns(place.window, path), AXBRecordScrollLeft(place.window, path), nil, 0, NSZeroRect) mutableCopy];
                cell[@"at"] = [NSValue valueWithPoint:NSPointFromCGPoint(*point)];
            }
            if (cell) { [facts removeObjectForKey:@"help"]; label = cell[@"label"]; [facts addEntriesFromDictionary:cell]; facts[@"part"] = @YES; if (cell[@"area"]) area = [cell[@"area"] rectValue]; }
        }
    } else if ([type isEqual:@"tab"]) {
        facts[@"role"] = NSAccessibilityTabGroupRole;
        label = stored ?: help;
        NSArray<NSDictionary *> *tabs = point ? AXBGenericFormsTabs(layer, @"") : nil;
        for (NSUInteger i = 0; i < tabs.count; i++) {
            NSRect tab = [tabs[i][@"area"] rectValue];
            if (!NSPointInRect(NSPointFromCGPoint(*point), tab)) continue;
            facts[@"identifier"] = AXBIdentifierAppend(identifier, @[@"tab", [NSString stringWithFormat:@"%lu", (unsigned long)i + 1]]);
            facts[@"role"] = NSAccessibilityRadioButtonRole; facts[@"subrole"] = NSAccessibilityTabButtonSubrole;
            if (tabs[i][@"checked"]) facts[@"value"] = tabs[i][@"checked"];
            facts[@"part"] = @YES;
            label = tabs[i][@"label"]; area = tab;
        }
    } else if ([type isEqual:@"text"]) {
        facts[@"role"] = NSAccessibilityStaticTextRole;
        facts[@"value"] = AXBGenericFormsPlain(drawn) ?: AXBGenericFormsPlain(info[@"text"]) ?: @"";
        label = stored;
    } else if ([type isEqual:@"picture"]) {
        facts[@"role"] = NSAccessibilityImageRole;
        label = stored ?: help;
    } else if (NSDictionary *cell = [type isEqual:@"subform"] && info[@"listForm"] ? OpenListCellAt(place, layer, info, path, identifier, point, focused) : nil) {
        [facts removeObjectForKey:@"help"]; [facts addEntriesFromDictionary:cell];
        facts[@"part"] = @YES; label = cell[@"label"]; area = [cell[@"area"] rectValue];
    } else {
        // AreaList Pro areas and list subforms are tables 4D or a plugin draws whole.
        BOOL table = ([type isEqual:@"subform"] && info[@"listForm"]) || [info[@"pluginAreaKind"] isEqual:@"%AreaListPro"];
        facts[@"role"] = table ? NSAccessibilityTableRole : NSAccessibilityGroupRole;
        if (!table && [type isEqual:@"subform"]) facts[@"container"] = @YES;
        label = stored ?: help;
    }
    if (label.length) facts[@"label"] = label;
    NSNumber *enabled = AXBRecordEnabled(place.window, path);
    // A tick box of a column that cannot be entered is drawn disabled, in a list that is not.
    if (enabled) facts[@"enabled"] = facts[@"able"] ? @(enabled.boolValue && [facts[@"able"] boolValue]) : enabled;
    facts[@"frame"] = [NSValue valueWithRect:ScreenFrame(place.window, place.view, layer, area)];
    return facts;
}

// MARK: Finding objects

static BOOL Interactive(NSDictionary *info) {
    NSString *type = info[@"type"];
    if ([type isEqual:@"input"] || [type isEqual:@"combo"]) return ![info[@"enterable"] isEqual:@NO];
    return type && ![@[@"text", @"picture", @"rectangle", @"line", @"oval", @"groupBox", @"subform", @"splitter", @"progress"] containsObject:type];
}
static BOOL Decoration(NSDictionary *info) { return !info[@"type"] || [@[@"rectangle", @"line", @"oval", @"groupBox", @"subform"] containsObject:info[@"type"]]; }

// The control a click at the point reaches: the frontmost that takes clicks, else the frontmost
// text or picture. Nil over an empty background.
static NSDictionary *HitIn(const AXBPlace &place, CALayer *context, NSDictionary *objects, NSString *base, NSArray<NSString *> *path, CGPoint point, NSUInteger depth, NSArray<NSString *> **found) {
    NSDictionary *passive = nil;
    NSArray<NSString *> *passivePath = nil;
    for (CALayer *layer in context.sublayers.reverseObjectEnumerator) {
        if (!layer.name.length || layer.hidden || !CGRectContainsPoint(layer.frame, point)) continue;
        NSDictionary *info = objects[layer.name];
        CGPoint local = [layer convertPoint:point fromLayer:context];
        if (!NSPointInRect(NSPointFromCGPoint(local), ObjectRect(layer, info))) continue;
        NSArray *own = [path arrayByAddingObject:layer.name];
        if ([info[@"type"] isEqual:@"subform"]) {
            CALayer *inner = info[@"listForm"] ? nil : AXBInternalSubformContext(layer);
            if (inner && depth < 8) {
                NSArray *deeper = nil;
                NSDictionary *hit = HitIn(place, inner, MatchSubform(inner, info)[@"objects"], AXBIdentifierAppend(base, @[layer.name]), own,
                                          [inner convertPoint:point fromLayer:context], depth + 1, &deeper);
                if (hit && ![hit[@"passive"] boolValue]) { *found = deeper; return hit; }
                if (hit && !passive) { passive = hit; passivePath = deeper; }
                continue;
            }
            if (!info[@"listForm"]) continue;
        } else if (!Interactive(info)) {
            if (Decoration(info) || passive) continue;
            NSMutableDictionary *facts = [Describe(place, context, objects, layer, own, base, &local, NO) mutableCopy];
            facts[@"passive"] = @YES;
            passive = facts; passivePath = own;
            continue;
        }
        *found = own;
        return Describe(place, context, objects, layer, own, base, &local, NO);
    }
    *found = passivePath;
    return passive;
}

static void FindNamed(CALayer *context, NSString *name, NSArray<NSString *> *path, NSUInteger depth, NSMutableArray<NSArray<NSString *> *> *found) {
    for (CALayer *layer in context.sublayers) {
        if (!layer.name.length || layer.hidden) continue;
        if ([layer.name isEqual:name]) [found addObject:[path arrayByAddingObject:name]];
        CALayer *inner = depth < 8 ? AXBInternalSubformContext(layer) : nil;
        if (inner) FindNamed(inner, name, [path arrayByAddingObject:layer.name], depth + 1, found);
    }
}

// The form a window draws, unless the window is closing or being deallocated.
static BOOL PlaceOf(NSWindow *window, AXBPlace *place) {
    window = AXBLive(window);
    if (!window || !window.isVisible || [Closing containsIndex:(NSUInteger)MAX(window.windowNumber, 0)]) return NO;
    NSView *view = AXBIntegratedFormView(window);
    CALayer *form = view ? AXBInternalFormContext(view) : nil;
    if (!form) return NO;
    *place = {window, view, form};
    return YES;
}

static CALayer *LayerAt(const AXBPlace &place, NSArray<NSString *> *path) {
    CALayer *context = place.form, *layer = nil;
    for (NSString *name in path) {
        layer = context ? AXBInternalFormChild(context, name) : nil;
        context = layer ? AXBInternalSubformContext(layer) : nil;
    }
    return layer;
}

// The object at the end of a path of layer names, as it is now.
static NSDictionary *DescribeIn(const AXBPlace &place, NSArray<NSString *> *path, BOOL focused, NSValue *part = nil) {
    CALayer *context = place.form;
    NSDictionary *form = MatchContext(context);
    if (!form) return nil;
    NSDictionary *objects = form[@"objects"];
    NSString *base = AXBIdentifierAppend(@"axb", @[form[@"name"]]);
    for (NSUInteger i = 0; i < path.count; i++) {
        CALayer *layer = AXBInternalFormChild(context, path[i]);
        if (!layer) return nil;
        CGPoint at = NSPointToCGPoint(part.pointValue);
        if (i + 1 == path.count) return Describe(place, context, objects, layer, path, base, part ? &at : NULL, focused);
        CALayer *inner = AXBInternalSubformContext(layer);
        if (!inner) return nil;
        NSDictionary *info = objects[path[i]];
        base = AXBIdentifierAppend(base, @[path[i]]);
        objects = MatchSubform(inner, info)[@"objects"];
        context = inner;
    }
    return nil;
}

static NSArray<NSString *> *FocusedPath(const AXBPlace &place) {
    NSString *name = AXBGenericFormsFocusedObject(place.window, place.form);
    if (!name) return nil;
    NSMutableArray<NSArray<NSString *> *> *found = [NSMutableArray new];
    FindNamed(place.form, name, @[], 0, found);
    // A field in a row of a list subform: the list has the focus, and describes the cell.
    if (!found.count) {
        NSArray<NSString *> *recorded = AXBRecordFocusedPath(place.window);
        return recorded.count > 1 ? [recorded subarrayWithRange:NSMakeRange(0, recorded.count - 1)] : nil;
    }
    if (found.count <= 1) return found.firstObject;
    // Subforms can repeat a name: 4D's record is of the very object. Where it cannot be read, 4D's
    // text input stands in the one with the focus.
    NSArray<NSString *> *recorded = AXBRecordFocusedPath(place.window);
    if (recorded) return [found containsObject:recorded] ? recorded : nil;
    id client = place.window.firstResponder;
    if (![client conformsToProtocol:@protocol(NSTextInputClient)]) return nil;
    NSRange selected = [client selectedRange];
    if (selected.location == NSNotFound) return nil;
    // The middle of the caret: a line of text can be taller than its field.
    NSRect line = [client firstRectForCharacterRange:NSMakeRange(selected.location, 0) actualRange:NULL];
    NSPoint caret = NSMakePoint(NSMinX(line), NSMidY(line));
    for (NSArray *path in found)
        if (NSPointInRect(caret, NSInsetRect([DescribeIn(place, path, NO)[@"frame"] rectValue], -2, -2))) return path;
    return nil;
}

static NSDictionary *DescribePath(NSInteger windowNumber, NSArray<NSString *> *path, NSValue *part) {
    AXBPlace place;
    if (!IndexCurrent() || !PlaceOf([NSApp windowWithWindowNumber:windowNumber], &place)) return nil;
    NSDictionary *facts = DescribeIn(place, path, place.window.isKeyWindow && [FocusedPath(place) isEqual:path], part);
    return IndexCurrent() ? facts : nil;
}

// A cell that was open for typing, now closed: the text 4D drew in its place, which is still the
// place of the same row while the list is scrolled as it was. Opening the next cell can scroll the
// list. The row then moved just as far, but 4D may not have drawn it there yet.
static NSDictionary *DescribeClosed(NSInteger windowNumber, NSArray<NSString *> *path, NSDictionary *cell) {
    AXBPlace place;
    NSDictionary *opened = cell[@"opened"];
    if (!IndexCurrent() || !PlaceOf([NSApp windowWithWindowNumber:windowNumber], &place)) return nil;
    CALayer *layer = LayerAt(place, path), *body = layer, *field = nil;
    if (!layer) return nil;
    NSArray *scroll = nil;
    // Still open, as in a window behind: what the list draws under the editor is older.
    if (opened[@"body"]) {
        NSArray<NSString *> *focused = AXBRecordFocusedPath(place.window);
        NSInteger row = 0, first = 0;
        if (AXBRecordListRows(place.window, path, &row, &first) && row == [opened[@"row"] integerValue] &&
            [focused isEqual:[path arrayByAddingObject:[opened[@"body"] substringFromIndex:5]]]) return nil;
    } else if (AXBRecordOpenRow(place.window, path) == [opened[@"row"] integerValue] && [AXBRecordOpenColumn(place.window, path) isEqual:opened[@"column"]]) return nil;
    if (opened[@"body"]) {
        NSInteger row = 0, first = 0;
        if (AXBRecordListRows(place.window, path, &row, &first)) scroll = @[@(first)];
        body = AXBInternalFormChild(AXBInternalSubformContext(layer), opened[@"body"]);
        // The fields stay in the row that was edited last, and show its texts, until another row is.
        field = AXBInternalFormChild(body, [opened[@"body"] substringFromIndex:5]);
        if (field && (field.hidden || !NSEqualRects(NSRectFromCGRect([layer convertRect:field.bounds fromLayer:field]), [opened[@"field"] rectValue]))) field = nil;
    } else scroll = @[AXBRecordScrollTop(place.window, path) ?: @-1, AXBRecordScrollLeft(place.window, path) ?: @-1];
    NSArray<NSNumber *> *before = opened[@"scroll"];
    if (!body || (!opened[@"body"] && AXBDrawnBlank(body)) || scroll.count != before.count || [scroll containsObject:@-1] || [before containsObject:@-1]) return nil;
    NSRect spot = [cell[@"area"] rectValue];
    BOOL moved = ![scroll isEqual:before];
    if (moved) {
        CGFloat down = [scroll[0] doubleValue] - before[0].doubleValue, across = before.count > 1 ? [scroll[1] doubleValue] - before[1].doubleValue : 0;
        if (opened[@"body"]) { down *= [opened[@"pitch"] doubleValue]; field = nil; }
        spot = NSOffsetRect(spot, -across, down);
        if ((!down && !across) || !NSContainsRect(NSRectFromCGRect(layer.bounds), spot)) return nil;
    }
    NSRect area = NSRectFromCGRect([body convertRect:NSRectToCGRect(spot) fromLayer:layer]);
    CGFloat height = NSHeight(body.bounds);
    NSArray<NSString *> *texts = AXBDrawnTextWithThemedForLayer(body);
    NSArray<NSValue *> *origins = AXBDrawnTextOriginsWithThemedForLayer(body);
    if (texts.count != origins.count) return nil;
    // What was drawn before the list scrolled can show the same text there, in another row.
    if (moved && [texts isEqual:opened[@"texts"]]) return nil;
    NSMutableArray<NSString *> *drawn = [NSMutableArray new];
    for (NSUInteger i = 0; i < texts.count; i++) {
        NSPoint at = origins[i].pointValue;
        if (at.x >= NSMinX(area) - 1 && at.x < NSMaxX(area) && height - at.y >= NSMinY(area) - 1 && height - at.y <= NSMaxY(area) + 1 && Trimmed(texts[i]).length) [drawn addObject:Trimmed(texts[i])];
    }
    NSMutableDictionary *facts = [cell mutableCopy];
    [facts removeObjectsForKeys:@[@"value", @"complete", @"drawn", @"field", @"undrawn"]];
    if (moved) facts[@"frame"] = [NSValue valueWithRect:ScreenFrame(place.window, place.view, layer, spot)];
    NSString *text = field ? AXBDrawnBlank(field) ? @"" : Drawn(field) : [drawn componentsJoinedByString:@" "];
    if (DrawsMarks(text)) facts[@"secure"] = @YES;
    // 4D draws a list box whole. Of a list subform's column it draws only the rows that changed, so a
    // text there, as in a list that scrolled, counts only as proof that 4D took what was typed.
    else if (!moved && (!opened[@"body"] || field)) facts[@"value"] = text;
    else if (text.length) facts[@"taken"] = text;
    return IndexCurrent() ? facts : nil;
}

// A message or error window's control: with the point, the one there; without, the one Return
// presses, or the Request field. Each button and the field carry the message as their help.
static NSDictionary *MessageFacts(const AXBPlace &place, const NSPoint *point, BOOL *message) {
    NSString *prefix = nil, *text = nil;
    NSArray<NSDictionary *> *entries = AXBMessagesDescribe(place.form, &prefix, &text);
    *message = entries != nil;
    NSDictionary *chosen = nil;
    if (point) {
        for (NSDictionary *entry in entries) if (NSPointInRect(*point, ScreenFrame(place.window, place.view, entry[@"layer"], [entry[@"layer"] bounds]))) chosen = entry;
    } else {
        for (NSString *key in @[@"box", @"ok", @"bAbort"]) for (NSDictionary *entry in entries) if (!chosen && [entry[@"key"] isEqual:key]) chosen = entry;
    }
    if (!chosen) return nil;
    CALayer *layer = chosen[@"layer"];
    NSString *drawn = Drawn(layer);
    NSMutableDictionary *facts = [@{@"identifier": [prefix stringByAppendingString:chosen[@"key"]], @"role": chosen[@"role"],
                                    @"frame": [NSValue valueWithRect:ScreenFrame(place.window, place.view, layer, layer.bounds)]} mutableCopy];
    if ([chosen[@"role"] isEqual:NSAccessibilityStaticTextRole]) facts[@"value"] = chosen[@"text"] ?: drawn;
    else {
        if (text.length) facts[@"help"] = text;
        if ([chosen[@"role"] isEqual:NSAccessibilityTextFieldRole]) {
            if (DrawsMarks(drawn)) facts[@"secure"] = @YES;
            else {
                NSString *whole = EditorText(place.window, drawn);
                facts[@"field"] = @YES; facts[@"drawn"] = drawn; facts[@"value"] = whole ?: drawn;
                if (whole) facts[@"complete"] = @YES;
            }
        } else if (chosen[@"label"] || drawn.length) facts[@"label"] = chosen[@"label"] ?: drawn;
    }
    // The error window's buttons say so in their entries; a message's are never disabled.
    if (![chosen[@"role"] isEqual:NSAccessibilityStaticTextRole]) facts[@"enabled"] = @(![chosen[@"disabled"] boolValue]);
    return facts;
}

// The application's window a click at the point reaches, by the window server's order. AppKit's
// own list, orderedWindows, is empty for moments while windows open and close.
static NSWindow *WindowAt(NSPoint point) {
    NSInteger number = 0;
    for (int i = 0; i < 16; i++) {
        number = [NSWindow windowNumberAtPoint:point belowWindowWithWindowNumber:number];
        if (number <= 0) return nil;
        NSWindow *window = [NSApp windowWithWindowNumber:number];
        if (window) return window; // Another application's window can lie in front.
    }
    return nil;
}

// The list whose tick boxes are watched, by its window and path, what 4D last drew of them and how
// far the list was scrolled: the list with the focus, or the one a client last asked about.
static NSArray<NSString *> *TickPath;
static NSInteger TickWindow;
static NSArray<NSDictionary *> *Ticks;
static NSNumber *TickScroll;
// The texts 4D drew with them, and where: a row that shows another text is another row.
static NSArray<NSString *> *TickTexts;
static NSArray<NSValue *> *TickOrigins;
static CFRunLoopTimerRef Watch; // Runs only while a client observes the application.

static void WatchTicks(const AXBPlace &place, NSArray<NSString *> *path) {
    TickWindow = place.window.windowNumber; TickPath = path;
    CALayer *layer = LayerAt(place, path);
    Ticks = AXBDrawnTicksForLayer(layer); TickScroll = AXBRecordScrollTop(place.window, path);
    TickTexts = AXBDrawnTextWithThemedForLayer(layer); TickOrigins = AXBDrawnTextOriginsWithThemedForLayer(layer);
}

// The texts drawn beside a tick box, in its row.
static NSArray<NSString *> *RowTexts(NSRect box, NSArray<NSString *> *texts, NSArray<NSValue *> *origins) {
    NSMutableArray *row = [NSMutableArray new];
    for (NSUInteger i = 0; i < texts.count && i < origins.count; i++)
        if (origins[i].pointValue.y >= NSMinY(box) - 1 && origins[i].pointValue.y <= NSMaxY(box) + 1) [row addObject:texts[i]];
    return row;
}

id AXBLightElementAtPoint(NSPoint point) {
    NSWindow *window = WindowAt(point);
    AXBPlace place;
    if (!PlaceOf(window, &place)) return nil;
    BOOL message = NO;
    NSDictionary *facts = MessageFacts(place, &point, &message);
    if (message) return ElementFor(window.windowNumber, nil, facts);
    if (!IndexReady()) return nil;
    CGPoint local = NSPointToCGPoint([place.view convertPointToLayer:[place.view convertPoint:[window convertPointFromScreen:point] fromView:nil]]);
    if (!CGRectContainsPoint(place.view.layer.bounds, local)) return nil; // The title bar.
    NSDictionary *form = MatchContext(place.form);
    NSArray<NSString *> *path = nil;
    facts = form ? HitIn(place, place.form, form[@"objects"], AXBIdentifierAppend(@"axb", @[form[@"name"]]), @[], [place.form convertPoint:local fromLayer:place.view.layer], 0, &path) : nil;
    // A tab is a place in its object: it keeps what was there when it was asked for.
    // A click ticks a box as it gives the list the focus: what was drawn before it is known from here.
    if ([facts[@"tick"] boolValue] && Watch && !(TickWindow == window.windowNumber && [TickPath isEqual:path])) WatchTicks(place, path);
    // Another project can open on another thread meanwhile: what was read may be of both.
    return facts && IndexCurrent() ? ElementFor(window.windowNumber, [facts[@"part"] boolValue] && !facts[@"at"] ? nil : path, facts) : nil;
}

id AXBLightFocusedElement(void) {
    AXBPlace place;
    NSWindow *window = NSApp.keyWindow;
    if (!PlaceOf(window, &place)) return nil;
    BOOL message = NO;
    NSDictionary *facts = MessageFacts(place, NULL, &message);
    if (message) return ElementFor(window.windowNumber, nil, facts);
    if (!IndexReady()) return nil;
    NSArray<NSString *> *path = FocusedPath(place);
    NSDictionary *focused = path ? DescribeIn(place, path, YES) : nil;
    // A page subform has the focus while none of its own objects does: no field is open then.
    if (!focused || [focused[@"container"] boolValue] || !IndexCurrent()) return nil;
    return ElementFor(window.windowNumber, path, focused);
}

// MARK: Notifications

// While a client observes the application, a change of the focused element, or of its value, is
// posted. AppKit asks the application whether it supports notifications as a client starts
// observing, and asks an element before it sends one that someone observes.
static AXBLightElement *LastFocus;
static id LastValue;
static BOOL FocusUnwanted;
// Sees the keys and clicks that end an entry, only while the timer above runs.
static id EntryMonitor;
static NSUInteger ChecksDue; // More checks to make at once after one of them.
static NSUInteger WaitsLeft; // How many of those may still wait for 4D to draw a cell that has just closed.
static void StopWatching(void) {
    if (EntryMonitor) [NSEvent removeMonitor:EntryMonitor];
    EntryMonitor = nil; ChecksDue = WaitsLeft = 0;
    TickPath = nil; Ticks = nil; TickScroll = nil; TickTexts = nil; TickOrigins = nil;
    if (Watch) { CFRunLoopTimerInvalidate(Watch); CFRelease(Watch); Watch = NULL; }
    LastFocus = nil; LastValue = nil; FocusUnwanted = NO;
}

static BOOL Post(id element, NSAccessibilityNotificationName name) {
    NotificationWanted = false;
    NSAccessibilityPostNotification(element, name);
    return NotificationWanted;
}

// A tick box that is drawn in the same place with another state was ticked or cleared. Nothing is
// compared until 4D draws the list again, nor across a scroll, where other rows took the places.
static void CheckTicks(void) {
    AXBPlace place;
    if (!TickPath || !PlaceOf([NSApp windowWithWindowNumber:TickWindow], &place)) return;
    NSArray<NSDictionary *> *before = Ticks, *now = AXBDrawnTicksForLayer(LayerAt(place, TickPath));
    if (now == before) return;
    NSNumber *scroll = TickScroll;
    NSArray<NSString *> *path = TickPath, *texts = TickTexts;
    NSArray<NSValue *> *origins = TickOrigins;
    WatchTicks(place, path);
    if (!before || before.count != now.count || !(scroll == TickScroll || [scroll isEqual:TickScroll])) return;
    NSMutableArray<NSDictionary *> *changed = [NSMutableArray new];
    for (NSUInteger i = 0; i < now.count; i++) {
        if (![now[i][@"area"] isEqual:before[i][@"area"]]) return;
        if ([now[i][@"state"] isEqual:before[i][@"state"]]) continue;
        // Other rows in the same places, such as after a sort, were not ticked.
        NSRect box = [now[i][@"area"] rectValue];
        NSArray *was = RowTexts(box, texts, origins);
        if (!was.count || ![was isEqual:RowTexts(box, TickTexts, TickOrigins)]) return;
        [changed addObject:now[i]];
    }
    // Nor were many at once by a click or a key.
    if (changed.count > 3) return;
    CGFloat height = NSHeight(LayerAt(place, path).bounds);
    for (NSDictionary *tick in changed) {
        NSRect box = [tick[@"area"] rectValue];
        NSDictionary *facts = DescribeIn(place, path, NO, [NSValue valueWithPoint:NSMakePoint(NSMidX(box), height - NSMidY(box))]);
        if ([facts[@"tick"] boolValue]) Post(ElementFor(place.window.windowNumber, path, facts), NSAccessibilityValueChangedNotification);
    }
}

static void CheckFocus(void) {
    if (!Enabled || AXBActivationIsActive()) { StopWatching(); return; }
    CheckTicks();
    AXBLightElement *focus = AXBLightFocusedElement();
    if (focus != LastFocus) {
        // The field just left takes its final value before the client hears it was left.
        [LastFocus refreshNow];
        // 4D draws a closed cell a moment after the focus leaves it: until then what it holds is not certain.
        // The client hears of both a little later then, in order.
        if (WaitsLeft && LastFocus.opened && LastFocus.editorText.length && !LastFocus.secure && ![LastFocus.facts[@"value"] isEqual:LastFocus.editorText]) {
            WaitsLeft--;
            ChecksDue = MAX(ChecksDue, 1u);
            return;
        }
        LastFocus = focus;
        LastValue = focus.facts[@"value"];
        if (focus) FocusUnwanted = !Post(focus, NSAccessibilityFocusedUIElementChangedNotification);
        AXBPlace place;
        if (Watch && focus.layerPath && ([focus.facts[@"role"] isEqual:NSAccessibilityTableRole] || focus.part) &&
            !(TickWindow == focus.windowNumber && [TickPath isEqual:focus.layerPath]) && PlaceOf([NSApp windowWithWindowNumber:focus.windowNumber], &place)) WatchTicks(place, focus.layerPath);
    } else if (focus && !focus.secure && focus.facts[@"value"] != LastValue && ![focus.facts[@"value"] isEqual:LastValue]) {
        LastValue = focus.facts[@"value"];
        // Neither notification has an observer left: stop until a client asks again.
        if (!Post(focus, NSAccessibilityValueChangedNotification) && FocusUnwanted) StopWatching();
    }
}

// A check that fails three times in a row fails again a tenth of a second later: no more are made
// for the project that is open.
static NSUInteger FailedChecks;
static uint64_t Unwatchable;
static void Check(void) {
    @autoreleasepool {
        if (Ran(^{ CheckFocus(); })) { FailedChecks = 0; return; }
        LastFocus = nil; LastValue = nil; TickPath = nil;
        if (++FailedChecks >= 3) { Unwatchable = AXBFormCatalogGeneration(); StopWatching(); }
    }
}

// Tab, Return, Enter and a click can end an entry and move the focus, and a scanner or a fast typist
// is done between two timed checks. So the focused element is checked just before 4D gets one of
// them, while it still holds what was entered, and a few times right after: more often only while 4D
// has not drawn the cell that closed. Which key it was is used
// for nothing else, nothing about a key is kept, and other keys change nothing.
static BOOL EndsEntry(NSEvent *event) {
    return event.type != NSEventTypeKeyDown || event.keyCode == 48 || event.keyCode == 36 || event.keyCode == 76;
}
static void CheckSoon(NSTimeInterval delay) { if (Watch) CFRunLoopTimerSetNextFireDate(Watch, CFAbsoluteTimeGetCurrent() + delay); }
static void WatchEntries(void) {
    EntryMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *event) {
        // The next entry can begin before the checks after the last one are done. The client has to
        // hear of that one before this one ends.
        BOOL ends = EndsEntry(event);
        if (ends) ChecksDue = WaitsLeft = 0;
        if (Watch && (ends || ChecksDue)) Check();
        if (Watch && ends) { ChecksDue = 3; WaitsLeft = 8; CheckSoon(0); }
        return event;
    }];
}

static void StartWatching(void) {
    if (Watch || !Enabled || AXBActivationIsActive() || Unwatchable == AXBFormCatalogGeneration()) return;
    CFRunLoopRef main = CFRunLoopGetMain();
    CFArrayRef modes = CFRunLoopCopyAllModes(main);
    if (!modes) return;
    Ran(^{ LastFocus = AXBLightFocusedElement(); });
    LastValue = LastFocus.facts[@"value"];
    FailedChecks = 0;
    Watch = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.1, 0.1, 0, 0, ^(CFRunLoopTimerRef timer) {
        (void)timer;
        if (ChecksDue) ChecksDue--;
        Check();
        if (ChecksDue) CheckSoon(0.02);
        else WaitsLeft = 0;
    });
    CFRunLoopTimerSetTolerance(Watch, 0.02);
    // 4D's modal loops run in modes of their own.
    for (CFIndex i = 0; i < CFArrayGetCount(modes); i++) CFRunLoopAddTimer(main, Watch, (CFStringRef)CFArrayGetValueAtIndex(modes, i));
    CFRelease(modes);
    WatchEntries();
}

// MARK: The application's answers

// For a moment after a client's read wakes the bridge, its forms are not yet described: a question
// already on its way still gets a light answer rather than a window.
static BOOL Answering(void) { return Enabled && (!AXBActivationIsActive() || AXBActivationJustWokenByClient(1.0)); }

// Whether a client may count on answers: not where the project's forms could not be read. The
// questions then still get no answer rather than AppKit's, which would wake the bridge.
static BOOL Offered(void) { return Enabled && (AXBActivationIsActive() || Unreadable != AXBFormCatalogGeneration()); }

// AppKit's own answer where 4D draws nothing: menus, panels and other native windows. Never one of
// 4D's windows, nor the title AppKit draws in one, which would make AppKit read its children.
static id Native(id answer, NSWindow *window) {
    Class forms = NSClassFromString(@"V4DNSWindow");
    if (!answer || (forms && ([answer isKindOfClass:forms] || [window isKindOfClass:forms]))) return nil;
    return answer;
}

static IMP Replace(Class type, SEL selector, id block) {
    Method method = class_getInstanceMethod(type, selector);
    if (!method) return NULL;
    IMP original = method_getImplementation(method), replacement = imp_implementationWithBlock(block);
    // The application's class can inherit the method: add its own, leaving AppKit's alone.
    if (!class_addMethod(type, selector, replacement, method_getTypeEncoding(method))) method_setImplementation(method, replacement);
    return original;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static void Install(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class type = NSApp.class;
        static IMP hit, focus, value, names, notifications;
        hit = Replace(type, @selector(accessibilityHitTest:), ^id(id app, NSPoint point) {
            id (^original)(void) = ^id { return ((id (*)(id, SEL, NSPoint))hit)(app, @selector(accessibilityHitTest:), point); };
            if (!Answering()) return original();
            @try {
                id light = AXBLightElementAtPoint(point);
                if (light) return light;
                // AppKit's own search for the point reads the children of each window it tries, which
                // wakes the bridge, and it tries a window a few points beyond its edges too. So ask
                // one native window or the menu bar, and the application only far from 4D's windows.
                Class forms = NSClassFromString(@"V4DNSWindow");
                NSWindow *front = WindowAt(point);
                if (front) {
                    if ([front isKindOfClass:forms]) return nil;
                    front = AXBLive(front); // AppKit keeps the windows it describes weakly.
                    id answer = [front accessibilityHitTest:point];
                    return answer == front ? nil : Native(answer, front);
                }
                for (NSScreen *screen in NSScreen.screens)
                    if (NSPointInRect(point, screen.frame) && point.y > NSMaxY(screen.visibleFrame)) return [NSApp.mainMenu accessibilityHitTest:point];
                for (NSWindow *window in NSApp.windows)
                    if (window.isVisible && [window isKindOfClass:forms] && NSPointInRect(point, NSInsetRect(window.frame, -32, -32))) return nil;
                return Native(original(), nil);
            } @catch (...) { return nil; }
        });
        focus = Replace(type, @selector(accessibilityFocusedUIElement), ^id(id app) {
            id (^original)(void) = ^id { return ((id (*)(id, SEL))focus)(app, @selector(accessibilityFocusedUIElement)); };
            if (!Answering()) return original();
            @try {
                id light = AXBLightFocusedElement();
                if (light) return light;
                NSWindow *window = NSApp.keyWindow;
                if (window && !AXBLive(window)) return nil;
                return [window isKindOfClass:NSClassFromString(@"V4DNSWindow")] ? nil : Native(original(), window);
            } @catch (...) { return nil; }
        });
        value = Replace(type, @selector(accessibilityAttributeValue:), ^id(id app, NSString *attribute) {
            if (Offered() && [attribute isEqual:@"AXBLightAnswers"]) return AXBActivationIsActive() ? @2 : NSThread.isMainThread && IndexReady() ? @1 : @0;
            return ((id (*)(id, SEL, NSString *))value)(app, @selector(accessibilityAttributeValue:), attribute);
        });
        names = Replace(type, @selector(accessibilityAttributeNames), ^id(id app) {
            NSArray *all = ((id (*)(id, SEL))names)(app, @selector(accessibilityAttributeNames));
            return Offered() ? [all arrayByAddingObject:@"AXBLightAnswers"] : all;
        });
        notifications = Replace(type, @selector(accessibilitySupportsNotifications), ^BOOL(id app) {
            if (Enabled && NSThread.isMainThread) AXBRunOnMain(^{ StartWatching(); });
            return ((BOOL (*)(id, SEL))notifications)(app, @selector(accessibilitySupportsNotifications));
        });
    });
}
#pragma clang diagnostic pop

static BOOL TurnedOff(void) {
    const char *variable = getenv("AXB_LIGHT_ANSWERS");
    id value = variable ? @(variable) : CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("LightAnswers"), CFSTR("io.github.kylekincer.4d-accessibility")));
    return [value isKindOfClass:NSString.class] && [[value lowercaseString] isEqual:@"off"];
}

BOOL AXBLightEnabled(void) { return Enabled; }
NSString *AXBLightDescription(void) { return Enabled ? @"light answers on" : @"light answers off"; }

static void Enable(void) {
    AXBRunOnMain(^{
        if (Enabled || !NSApp) return;
        Enabled = YES;
        Closing = [NSMutableIndexSet new];
        // Only the number: a reference to a window being torn down ends the process.
        CloseObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSInteger number = ((NSWindow *)note.object).windowNumber;
            if (number > 0) [Closing addIndex:(NSUInteger)number];
        }];
        Install();
    });
}

void AXBLightInitialize(void) {
    if (!TurnedOff() && !AXBActivationIsOff() && AXBDrawnTextAvailable()) Enable();
}

void AXBLightShutdown(void) {
    AXBRunOnMainAndWait(^{
        Enabled = NO;
        StopWatching();
        if (CloseObserver) [NSNotificationCenter.defaultCenter removeObserver:CloseObserver];
        CloseObserver = nil;
        Elements = nil; ElementOrder = nil;
        DropIndex();
        Started = 0; // A load under way keeps nothing.
    }, 2);
}

void AXBLightEnableForTesting(void) { Enable(); }
void AXBLightLoadIndexForTesting(void) { Started = AXBFormCatalogGeneration(); KeepIndex(BuildIndex(), Started); }
void AXBLightDuringLoadForTesting(dispatch_block_t block) { DuringLoad = [block copy]; }
