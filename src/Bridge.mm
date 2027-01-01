#import <Cocoa/Cocoa.h>
#import "Bridge.h"
#import "Session.h"
#import "Grid.h"
#import "BridgePrivate.h"
#import "Identifiers.h"
#import "LightAnswers.h"
#include "Limits.h"
#import "NativeLayout.h"
#import "MessageDialogs.h"
#import "ProgressWindows.h"
#import "QueryEditor.h"
#import "QuickReport.h"
#import "OrderByEditor.h"
#import "FormulaEditor.h"
#import "GenericForms.h"
#import "Activation.h"
#import "InternalForms.h"
#import "DrawnText.h"
#import "Live.h"
#import <objc/runtime.h>
#include <atomic>
#include <cmath>

static NSMutableDictionary<NSString *, AXBSession *> *sessions;
static NSMutableDictionary<NSString *, NSMutableDictionary *> *bindings;
static NSMutableSet<NSString *> *refreshPending;
static NSObject *registryLock;
static BOOL stopped;
@class AXBWindowView;
static NSMutableDictionary<NSString *, AXBWindowView *> *views; // Main thread only.

static void Init(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        registryLock = [NSObject new]; sessions = [NSMutableDictionary new];
        bindings = [NSMutableDictionary new]; refreshPending = [NSMutableSet new];
    });
}
static NSString *JSON(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}
static NSTimeInterval Now(void) { return NSProcessInfo.processInfo.systemUptime; }

// A list box no grid adapter describes is published as the table of its drawn rows, which
// stands in its node's place in every list of children. Each table's node, by table.
static NSMapTable *DrawnOwners;
static BOOL IsDrawnTable(id child) { return [child isKindOfClass:AXBNode.class] && [((AXBNode *)child).data[@"role"] isEqual:@"drawnTable"]; }
// The element published for a child: a drawn table's node gives way to its table, or to nothing
// until its rows are drawn.
static id Exposed(id child) { return IsDrawnTable(child) ? ((AXBNode *)child).drawn : child; }
static NSArray *ExposedAll(NSArray *children) {
    NSMutableArray *exposed = [NSMutableArray new];
    for (id child in children) { id element = Exposed(child); if (element) [exposed addObject:element]; }
    return exposed;
}
// The node data that places a child in reading order, a drawn table's being its node's.
static NSDictionary *NavigationData(id child) {
    if ([child isKindOfClass:AXBNode.class]) return ((AXBNode *)child).data;
    return ((AXBNode *)[DrawnOwners objectForKey:child]).data;
}

// Form-local coordinates stay fixed while a scroll container reveals a child.
// Keep that reading order instead of letting screen geometry reorder siblings.
static NSArray *NavigationChildren(NSArray *children) {
    for (id child in children)
        if (!NavigationData(child)[@"navigation"]) return nil;
    return [children sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(id a, id b) {
        NSArray *left = NavigationData(a)[@"navigation"], *right = NavigationData(b)[@"navigation"];
        for (NSUInteger i = 0; i < MIN(left.count, right.count); i++) {
            NSComparisonResult result = [left[i] compare:right[i]];
            if (result != NSOrderedSame) return result;
        }
        return left.count < right.count ? NSOrderedAscending : left.count > right.count ? NSOrderedDescending : NSOrderedSame;
    }];
}

// External AppKit mutability queries use implemented setters even when the
// modern allowed-selector method rejects them. Advertise only live operations
// that our virtual elements actually implement. Native host views are untouched.
BOOL AXBAttributeIsSettable(id<NSAccessibility> element, NSString *attribute) {
    if (!element.isAccessibilityElement || !element.isAccessibilityEnabled) return NO;
    NSString *role = element.accessibilityRole;
    SEL selector = nil;
    if ([attribute isEqual:NSAccessibilityFocusedAttribute]) selector = @selector(setAccessibilityFocused:);
    else if ([attribute isEqual:NSAccessibilityValueAttribute] && [@[NSAccessibilityTextFieldRole, NSAccessibilityTextAreaRole, NSAccessibilityComboBoxRole, NSAccessibilityCellRole, NSAccessibilitySplitterRole] containsObject:role]) selector = @selector(setAccessibilityValue:);
    else if ([attribute isEqual:NSAccessibilitySelectedAttribute] && [role isEqual:NSAccessibilityRowRole]) selector = @selector(setAccessibilitySelected:);
    else if ([attribute isEqual:NSAccessibilityDisclosingAttribute] && [role isEqual:NSAccessibilityRowRole]) selector = @selector(setAccessibilityDisclosed:);
    else if ([attribute isEqual:NSAccessibilitySelectedRowsAttribute] && [@[NSAccessibilityTableRole, NSAccessibilityOutlineRole] containsObject:role]) selector = @selector(setAccessibilitySelectedRows:);
    else if ([role isEqual:NSAccessibilityTextFieldRole] || [role isEqual:NSAccessibilityTextAreaRole] || [role isEqual:NSAccessibilityComboBoxRole]) {
        if ([attribute isEqual:NSAccessibilitySelectedTextAttribute]) selector = @selector(setAccessibilitySelectedText:);
        if ([attribute isEqual:NSAccessibilitySelectedTextRangeAttribute]) selector = @selector(setAccessibilitySelectedTextRange:);
    }
    if (!selector) return NO;
    // For a setter its class says nothing about, NSAccessibilityElement answers whether the
    // selector is allowed by asking whether the attribute is settable: here again, without end.
    static thread_local const void *asking = NULL;
    const void *outer = asking, *asked = (__bridge const void *)element;
    if (outer == asked) return NO;
    asking = asked;
    @try { return [element isAccessibilitySelectorAllowed:selector]; }
    @finally { asking = outer; }
}

NSString *AXBNativeFocus(void *nativeWindow) {
    if (!NSThread.isMainThread) return JSON(@{@"ok": @NO, @"error": @"notMainThread"});
    NSWindow *window = nil;
    for (NSWindow *candidate in NSApp.windows) if ((__bridge void *)candidate == nativeWindow) { window = candidate; break; }
    if (!window.contentView) return JSON(@{@"ok": @NO, @"error": @"inactiveWindow"});
    // Behind another application or another 4D window, a window keeps its editor, its typed text
    // and its selection: it is reported, as "backgroundWindow", for describing the form only.
    BOOL background = NO;
    if (!window.isKeyWindow || !NSApp.isActive) {
        if (!window.isVisible) return JSON(@{@"ok": @NO, @"error": @"inactiveWindow"});
        background = YES;
    }
    NSResponder *responder = window.firstResponder;
    NSMutableDictionary *result = [@{@"ok": @(!background), @"textInput": @([responder conformsToProtocol:@protocol(NSTextInputClient)])} mutableCopy];
    if (background) result[@"error"] = @"backgroundWindow";
    result[@"viewport"] = @[@0, @0, @(NSWidth(window.contentView.bounds)), @(NSHeight(window.contentView.bounds))];
    if (!background) for (AXBWindowView *view in views.allValues) if (view.window == window && view.live) {
        [view refreshComboPopup];
        result[@"comboExpanded"] = @(view.comboOwner != nil && view.comboList.window.isVisible);
    }
    if ([responder isKindOfClass:NSView.class] && ((NSView *)responder).window == window) {
        NSView *view = (NSView *)responder;
        NSRect frame = [view convertRect:view.bounds toView:window.contentView];
        if (!window.contentView.isFlipped) frame.origin.y = NSMaxY(window.contentView.bounds) - NSMaxY(frame);
        result[@"frame"] = @[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)];
    }
    if ([responder conformsToProtocol:@protocol(NSTextInputClient)]) {
        id<NSTextInputClient> client = (id<NSTextInputClient>)responder;
        NSRange selected = client.selectedRange;
        if (selected.location != NSNotFound) {
            NSRange actual = NSMakeRange(NSNotFound, 0);
            NSRect screen = [client firstRectForCharacterRange:NSMakeRange(selected.location, 0) actualRange:&actual];
            NSRect rect = [window.contentView convertRect:[window convertRectFromScreen:screen] fromView:nil];
            if (!window.contentView.isFlipped) rect.origin.y = NSMaxY(window.contentView.bounds) - NSMaxY(rect);
            // An input method can answer an infinite rectangle, which JSON cannot hold.
            if (std::isfinite(rect.origin.x) && std::isfinite(rect.origin.y) && std::isfinite(rect.size.width) && std::isfinite(rect.size.height))
                result[@"caret"] = @[@(rect.origin.x), @(rect.origin.y), @(rect.size.width), @(rect.size.height)];
            result[@"selection"] = @[@(selected.location), @(selected.length)];
        }
    }
    return JSON(result);
}

@interface AXBComboButton : NSAccessibilityElement
@property(nonatomic, weak) AXBNode *combo;
@end
@implementation AXBComboButton
- (BOOL)accessibilityIsAttributeSettable:(NSString *)attribute { (void)attribute; return NO; }
- (BOOL)isAccessibilityElement { return self.combo.isAccessibilityElement; }
- (NSString *)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel { return @"Show choices"; }
- (NSString *)accessibilityIdentifier { return [self.combo.accessibilityIdentifier stringByAppendingString:@"/choices"]; }
- (id)accessibilityParent { return self.combo; }
- (id)accessibilityWindow { return self.combo.accessibilityWindow; }
- (id)accessibilityTopLevelUIElement { return self.combo.accessibilityTopLevelUIElement; }
- (BOOL)isAccessibilityEnabled { return self.combo.isAccessibilityEnabled; }
- (NSRect)accessibilityFrame {
    NSRect frame = self.combo.accessibilityFrame;
    if (NSIsEmptyRect(frame)) return NSZeroRect;
    CGFloat width = MIN(24, NSWidth(frame));
    return NSMakeRect(NSMaxX(frame) - width, NSMinY(frame), width, NSHeight(frame));
}
- (BOOL)accessibilityPerformPress { return [self.combo accessibilityPerformShowMenu]; }
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (AXBActionWhileInactive(selector)) return NO;
    if (selector == @selector(accessibilityPerformPress)) return self.isAccessibilityElement && self.isAccessibilityEnabled;
    return [super isAccessibilitySelectorAllowed:selector];
}
@end

static id DeepestHit(id element, NSPoint point);
static id DeepestFormHit(AXBWindowView *view, NSPoint point);
static NSArray *TopLevelNodes(AXBWindowView *view);

// With the application's omitOutsideWindow option, a control of the root form placed wholly outside
// the window is a parked helper: it cannot be seen or clicked. 4D forms often park shortcut-only
// buttons, their legends and state fields there. 4D draws scrolling forms itself, so only the
// application can say that a window does not scroll. Focused controls stay exposed. Subform
// children, whose navigation path is longer than the root form's, can scroll within their subform.
static BOOL AXBParked(NSDictionary *data, AXBWindowView *view) {
    if (!view || !view.omitOutsideWindow || data[@"parent"] || [data[@"focused"] boolValue]) return NO;
    NSArray *navigation = data[@"navigation"];
    if ([navigation isKindOfClass:NSArray.class] && navigation.count > 2) return NO;
    NSArray *f = data[@"frame"];
    if (![f isKindOfClass:NSArray.class] || f.count != 4) return NO;
    NSRect frame = NSMakeRect([f[0] doubleValue], [f[1] doubleValue], [f[2] doubleValue], [f[3] doubleValue]);
    NSRect content = NSMakeRect(0, 0, NSWidth(view.bounds), NSHeight(view.bounds));
    return !NSIsEmptyRect(content) && !NSIntersectsRect(frame, content);
}

@implementation AXBNode
- (id)accessibilityHitTest:(NSPoint)point {
    return self.owner.rootContainer && !self.data[@"parent"] ? DeepestFormHit(self.owner, point) : DeepestHit(self, point);
}
- (BOOL)accessibilityIsAttributeSettable:(NSString *)attribute { return AXBAttributeIsSettable(self, attribute); }
- (void)invalidate {
    if (!self.live) return;
    self.live = NO;
    NSAccessibilityPostNotification(self, NSAccessibilityUIElementDestroyedNotification);
}
- (BOOL)isAccessibilityElement { return self.live && [self.data[@"visible"] boolValue] && !AXBParked(self.data, self.owner); }
- (NSString *)accessibilityIdentifier { return self.identifier; }
- (NSString *)accessibilityLabel {
    // VoiceOver reads an image's label, not AXValue. Include its current text
    // alternative while preserving the stable identifier and raw value for AX.
    if ([self.data[@"role"] isEqual:@"image"] && [self.data[@"value"] length])
        return [self.data[@"label"] length] ? [NSString stringWithFormat:@"%@: %@", self.data[@"label"], self.data[@"value"]] : self.data[@"value"];
    // A button nothing labels is named by the words of its object name, as in a form without an area,
    // and a field by its placeholder, the prompt it shows while empty.
    if ([self.data[@"missingLabel"] boolValue] && [self.data[@"role"] isEqual:@"button"]) {
        NSString *words = AXBGenericFormsObjectName(self.data[@"objectName"], YES);
        if (words) return words;
    }
    if ([self.data[@"missingLabel"] boolValue] && [self.data[@"role"] isEqual:@"textfield"] && [self.data[@"placeholder"] length])
        return self.data[@"placeholder"];
    return self.data[@"label"];
}
- (NSString *)accessibilityRole {
    if ([self.data[@"combo"] boolValue]) return NSAccessibilityComboBoxRole;
    if ([self.data[@"role"] isEqual:@"textfield"] && [self.data[@"multiline"] boolValue] && ![self.data[@"protected"] boolValue]) return NSAccessibilityTextAreaRole;
    return @{@"button": NSAccessibilityButtonRole, @"checkbox": NSAccessibilityCheckBoxRole,
        @"radio": NSAccessibilityRadioButtonRole, @"popup": NSAccessibilityPopUpButtonRole,
        @"textfield": NSAccessibilityTextFieldRole, @"text": NSAccessibilityStaticTextRole,
        @"table": NSAccessibilityTableRole, @"row": NSAccessibilityRowRole, @"cell": NSAccessibilityCellRole,
        @"group": NSAccessibilityGroupRole, @"tabgroup": NSAccessibilityTabGroupRole, @"tab": NSAccessibilityRadioButtonRole,
        @"image": NSAccessibilityImageRole, @"progress": NSAccessibilityProgressIndicatorRole, @"slider": NSAccessibilitySliderRole, @"stepper": NSAccessibilityIncrementorRole, @"splitter": NSAccessibilitySplitterRole}[self.data[@"role"]];
}
- (NSString *)accessibilitySubrole {
    if ([self.data[@"protected"] boolValue]) return NSAccessibilitySecureTextFieldSubrole;
    return [self.data[@"role"] isEqual:@"tab"] ? NSAccessibilityTabButtonSubrole : nil;
}
- (NSString *)accessibilityPlaceholderValue { return self.data[@"placeholder"]; }
- (BOOL)isAccessibilityExpanded { return self.live && self.owner.comboOwner == self && self.owner.comboList.window.isVisible; }
- (NSArray *)accessibilityLinkedUIElements {
    if ([self.data[@"combo"] boolValue]) return self.isAccessibilityExpanded ? @[self.owner.comboList] : @[];
    NSMutableArray *linked = [NSMutableArray new];
    NSArray *identifiers = self.data[@"linked"];
    if (!identifiers.count) return linked;
    NSMutableDictionary *byID = [NSMutableDictionary new];
    for (AXBNode *node in self.owner.nodes) if (node.isAccessibilityElement && node.data[@"id"]) byID[node.data[@"id"]] = node;
    for (NSString *identifier in identifiers)
        if (byID[identifier]) [linked addObject:byID[identifier]];
    return linked;
}
- (id)accessibilityTitleUIElement {
    NSString *label = self.data[@"labelledBy"];
    if (!label) return nil;
    for (AXBNode *node in self.owner.nodes) if ([node.data[@"id"] isEqual:label]) return node;
    return nil;
}
- (BOOL)isAccessibilityFocused { return self.live && [self.data[@"focused"] boolValue] && self.owner.window.isKeyWindow; }
- (void)setAccessibilityFocused:(BOOL)focused { if (focused) (void)[self queue:@"focus" value:@YES]; }
- (id)accessibilityParent {
    NSString *parent = self.data[@"parent"];
    if (parent) for (AXBNode *node in self.owner.nodes) if ([node.data[@"id"] isEqual:parent]) return node;
    return self.owner.rootContainer ?: self.owner.element;
}
- (NSArray *)accessibilityChildren {
    if ([self.data[@"combo"] boolValue] && self.live) {
        if (!self.comboButton) {
            AXBComboButton *button = [AXBComboButton new]; button.combo = self; self.comboButton = button;
        }
        NSScrollView *popup = self.owner.comboList.enclosingScrollView;
        return self.isAccessibilityExpanded && popup ? @[self.comboButton, popup] : @[self.comboButton];
    }
    NSMutableArray *children = [NSMutableArray new];
    // Read this node's id once: a subclass can compute its data on each read.
    NSString *identifier = self.data[@"id"];
    if (!identifier) return @[];
    for (AXBNode *node in self.owner.nodes) if (node.isAccessibilityElement && [node.data[@"parent"] isEqual:identifier]) [children addObject:node];
    return ExposedAll(children);
}
- (id)accessibilityTopLevelUIElement { return self.owner.liveWindow; }
- (NSArray *)accessibilityChildrenInNavigationOrder { return NavigationChildren(self.accessibilityChildren); }
- (id)accessibilityWindow { return self.owner.liveWindow; }
- (NSArray *)accessibilityTabs { return [self.data[@"role"] isEqual:@"tabgroup"] ? self.accessibilityChildren : nil; }
- (NSArray *)accessibilitySelectedChildren {
    if (![self.data[@"role"] isEqual:@"tabgroup"]) return nil;
    NSMutableArray *selected = [NSMutableArray new];
    for (AXBNode *tab in self.accessibilityChildren) if ([tab.data[@"value"] boolValue]) [selected addObject:tab];
    return selected;
}
- (id)accessibilityValue {
    if ([self.data[@"role"] isEqual:@"tabgroup"]) return self.accessibilitySelectedChildren.firstObject;
    return self.data[@"value"] == NSNull.null ? nil : self.data[@"value"];
}
- (NSString *)accessibilityValueDescription { return self.data[@"valueDescription"]; }
- (NSAccessibilityOrientation)accessibilityOrientation {
    if (![@[@"slider", @"progress", @"splitter"] containsObject:self.data[@"role"]]) return NSAccessibilityOrientationUnknown;
    return [self.data[@"vertical"] boolValue] ? NSAccessibilityOrientationVertical : NSAccessibilityOrientationHorizontal;
}
- (id)accessibilityMinValue { return [@[@"progress", @"slider", @"stepper", @"splitter"] containsObject:self.data[@"role"]] && ![self.data[@"indeterminate"] boolValue] ? self.data[@"min"] : nil; }
- (id)accessibilityMaxValue { return [@[@"progress", @"slider", @"stepper", @"splitter"] containsObject:self.data[@"role"]] && ![self.data[@"indeterminate"] boolValue] ? self.data[@"max"] : nil; }
- (BOOL)isAccessibilityEnabled { return self.live && [self.data[@"enabled"] boolValue] && [self.owner canAct]; }
- (NSRect)accessibilityFrame {
    if ([self.data[@"revealable"] boolValue] && self.live && self.owner.window) {
        NSArray *f = self.data[@"frame"];
        NSRect local = NSMakeRect([f[0] doubleValue], [f[1] doubleValue], [f[2] doubleValue], [f[3] doubleValue]);
        return [self.owner.window convertRectToScreen:[self.owner convertRect:local toView:nil]];
    }
    return self.hitFrame;
}
- (NSRect)hitFrame {
    if (!self.live || !self.owner.window) return NSZeroRect;
    NSArray *f = self.data[@"frame"];
    NSRect local = NSMakeRect([f[0] doubleValue], [f[1] doubleValue], [f[2] doubleValue], [f[3] doubleValue]);
    NSArray *clip = self.data[@"clip"];
    if (clip) local = NSIntersectionRect(local, NSMakeRect([clip[0] doubleValue], [clip[1] doubleValue], [clip[2] doubleValue], [clip[3] doubleValue]));
    NSRect clipped = NSIntersectionRect(local, self.owner.bounds);
    if (self.data[@"parent"]) {
        AXBNode *parent = self.accessibilityParent;
        if (![parent.data[@"role"] isEqual:@"group"])
            return NSIntersectionRect([self.owner.window convertRectToScreen:[self.owner convertRect:clipped toView:nil]], parent.hitFrame);
    }
    return [self.owner.window convertRectToScreen:[self.owner convertRect:clipped toView:nil]];
}
- (BOOL)queue:(NSString *)operation value:(id)value {
    if (!AXBActionsAllowed()) return NO;
    BOOL readable = [operation isEqual:@"reveal"] && [self.owner canAct];
    if (!NSThread.isMainThread || !NSApp.isActive || (!self.isAccessibilityEnabled && !readable) || ![self isAccessibilityElement]) return NO;
    BOOL accepted = [self.owner.session enqueueNode:self.data[@"id"] revision:self.revision operation:operation value:value observedSnapshot:self.owner.publishedSnapshot now:Now()];
    // 4D sends its input to its key window. Behind a floating palette that has the keyboard, a
    // click first makes the window key; an action does the same, or 4D would drop it. A reveal,
    // as VoiceOver's cursor moving, leaves the keyboard where it is.
    NSWindow *window = self.owner.window;
    if (accepted && !window.isKeyWindow && window.canBecomeKeyWindow && ![@[@"reveal", @"gridReveal", @"gridHeaderReveal"] containsObject:operation])
        [window makeKeyWindow];
    if (accepted) {
        if (!AXBGridRevealMatchesElement(self.owner.actionFeedback[@"control"], self.owner.session.activity))
            self.owner.actionFeedback = nil;
        // VoiceOver can read the old value before 4D applies an action. These
        // controls need feedback after the exact host completion receipt.
        // An action waiting behind another has no completion of its own yet.
        NSDictionary *activity = self.owner.session.activity;
        NSString *action = [activity[@"node"] isEqual:self.data[@"id"]] && [activity[@"operation"] isEqual:operation] ? activity[@"id"] : nil;
        BOOL checkbox = [operation isEqual:@"press"] && [self.data[@"role"] isEqual:@"checkbox"] && ![self.data[@"focusable"] boolValue];
        BOOL tab = [operation isEqual:@"press"] && [self.data[@"role"] isEqual:@"tab"];
        BOOL slider = [@[@"increment", @"decrement"] containsObject:operation] && [self.data[@"role"] isEqual:@"slider"];
        if (action && (checkbox || slider || tab))
            self.owner.actionFeedback = @{@"id": action, @"node": self.data[@"id"], @"role": self.data[@"role"], @"label": self.data[@"label"], @"value": self.data[@"value"]};
    }
    return accepted;
}
// Keep complete logical bounds for navigation, but reveal through the owning
// 4D form. Screen-position lookup continues using the clipped hit rectangle.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (NSArray *)accessibilityActionNames {
    NSMutableArray *actions = [NSMutableArray new];
    if ([self isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)]) [actions addObject:NSAccessibilityPressAction];
    if ([self isAccessibilitySelectorAllowed:@selector(accessibilityPerformIncrement)]) [actions addObject:NSAccessibilityIncrementAction];
    if ([self isAccessibilitySelectorAllowed:@selector(accessibilityPerformDecrement)]) [actions addObject:NSAccessibilityDecrementAction];
    if ([self isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)]) [actions addObject:NSAccessibilityShowMenuAction];
    if ([self isAccessibilitySelectorAllowed:@selector(accessibilityPerformConfirm)]) [actions addObject:NSAccessibilityConfirmAction];
    if ([self isAccessibilitySelectorAllowed:@selector(accessibilityPerformCancel)]) [actions addObject:NSAccessibilityCancelAction];
    if (@available(macOS 26.0, *)) {
        if ([self.data[@"revealable"] boolValue] && self.isAccessibilityElement && [self.owner canAct] && NSApp.isActive && AXBActionsAllowed())
            [actions addObject:NSAccessibilityScrollToVisibleAction];
    }
    return actions;
}
- (void)accessibilityPerformAction:(NSString *)action {
    if (@available(macOS 26.0, *)) {
        if ([action isEqual:NSAccessibilityScrollToVisibleAction]) {
            (void)[self queue:@"reveal" value:nil];
            return;
        }
    }
    [super accessibilityPerformAction:action];
}
#pragma clang diagnostic pop
- (BOOL)accessibilityPerformPress {
    if (!AXBActionsAllowed()) return NO;
    if (self.data[@"choices"]) return [self.owner showChoicesFor:self];
    return [self queue:[self.data[@"combo"] boolValue] ? @"showMenu" : @"press" value:nil];
}
// An editable picture offers 4D's standard edit actions; the host runs each
// through the focused picture, as the keyboard commands do.
- (NSArray<NSAccessibilityCustomAction *> *)accessibilityCustomActions {
    if (!AXBActionsAllowed()) return @[];
    NSMutableArray *actions = [NSMutableArray new];
    __weak AXBNode *weakSelf = self;
    for (NSString *action in self.data[@"pictureActions"]) {
        NSString *name = @{@"cut": @"Cut", @"copy": @"Copy", @"paste": @"Paste", @"clear": @"Clear"}[action];
        if (name) [actions addObject:[[NSAccessibilityCustomAction alloc] initWithName:name handler:^BOOL { return [weakSelf queue:@"pictureEdit" value:action]; }]];
    }
    return actions;
}
- (BOOL)accessibilityPerformIncrement { return [self queue:@"increment" value:nil]; }
- (BOOL)accessibilityPerformDecrement { return [self queue:@"decrement" value:nil]; }
// VoiceOver moves a splitter by writing the position it wants; 4D still limits it.
- (void)setAccessibilityValue:(id)value {
    if ([self.data[@"role"] isEqual:@"splitter"] && [value isKindOfClass:NSNumber.class]) (void)[self queue:@"setValue" value:value];
}
- (BOOL)accessibilityPerformShowMenu {
    if (!AXBActionsAllowed() || !self.isAccessibilityElement || !self.isAccessibilityEnabled) return NO;
    if (self.data[@"choices"]) return [self.owner showChoicesFor:self];
    // A button's own pop-up menu opens with its ordinary click; 4D runs On Alternative Click.
    if (self.data[@"menu"]) return [self queue:@"showMenu" value:nil];
    [self.owner refreshComboPopup];
    return self.isAccessibilityExpanded || [self queue:@"showMenu" value:nil];
}
- (BOOL)accessibilityPerformConfirm {
    [self.owner refreshComboPopup];
    return self.isAccessibilityExpanded && [self queue:@"confirm" value:nil];
}
- (BOOL)accessibilityPerformCancel {
    [self.owner refreshComboPopup];
    return self.isAccessibilityExpanded && [self queue:@"dismissMenu" value:nil];
}
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (AXBActionWhileInactive(selector)) return NO;
    if (selector == @selector(accessibilityPerformIncrement) || selector == @selector(accessibilityPerformDecrement))
        return [@[@"slider", @"stepper", @"splitter"] containsObject:self.data[@"role"]] && [self.data[@"adjustable"] boolValue] && self.isAccessibilityEnabled && self.isAccessibilityElement;
    if (selector == @selector(setAccessibilityFocused:)) return [self.data[@"focusable"] boolValue] && self.isAccessibilityEnabled;
    if (selector == @selector(setAccessibilityValue:)) return (([self.data[@"role"] isEqual:@"textfield"] && (!self.data[@"editable"] || [self.data[@"editable"] boolValue])) ||
        ([self.data[@"role"] isEqual:@"splitter"] && [self.data[@"adjustable"] boolValue])) && self.isAccessibilityEnabled;
    if (selector == @selector(accessibilityPerformPress)) return ([@[@"button", @"checkbox", @"radio", @"popup", @"tab"] containsObject:self.data[@"role"]] || [self.data[@"combo"] boolValue]) && self.isAccessibilityEnabled && self.isAccessibilityElement;
    if (selector == @selector(accessibilityPerformShowMenu)) return ([self.data[@"combo"] boolValue] || self.data[@"choices"] || self.data[@"menu"]) && self.isAccessibilityEnabled && self.isAccessibilityElement;
    if (selector == @selector(accessibilityPerformConfirm)) return [self.data[@"combo"] boolValue] && self.isAccessibilityEnabled && self.isAccessibilityElement;
    if (selector == @selector(accessibilityPerformCancel)) return [self.data[@"combo"] boolValue] && self.isAccessibilityEnabled && self.isAccessibilityElement;
    if (selector == @selector(isAccessibilityExpanded)) return [self.data[@"combo"] boolValue] && self.isAccessibilityElement;
    if (selector == @selector(accessibilityLinkedUIElements)) return ([self.data[@"combo"] boolValue] || self.data[@"linked"]) && self.isAccessibilityElement;
    return [super isAccessibilitySelectorAllowed:selector];
}
@end

// Row adapters describe one permitted summary, rather than editable grid cells.
// VoiceOver navigates table contents through cells, so provide a stable read-only
// cell for rows without explicit children. Its only action is row selection.
@interface AXBSummaryCell : NSAccessibilityElement
@property(nonatomic, weak) AXBNode *row;
@property(nonatomic, copy) NSString *identifier;
@end
@implementation AXBSummaryCell
- (BOOL)accessibilityIsAttributeSettable:(NSString *)attribute { (void)attribute; return NO; }
- (BOOL)isAccessibilityElement { return self.row.isAccessibilityElement; }
- (NSString *)accessibilityIdentifier { return self.identifier; }
- (NSString *)accessibilityRole { return NSAccessibilityCellRole; }
- (NSString *)accessibilityLabel { return self.row.accessibilityLabel; }
- (id)accessibilityValue { return self.row.accessibilityValue; }
- (id)accessibilityParent { return self.row; }
- (id)accessibilityWindow { return self.row.accessibilityWindow; }
- (id)accessibilityTopLevelUIElement { return self.row.accessibilityTopLevelUIElement; }
- (NSRect)accessibilityFrame { return self.row.isAccessibilityElement ? self.row.accessibilityFrame : NSZeroRect; }
- (BOOL)isAccessibilityEnabled { return self.row.isAccessibilityEnabled; }
- (BOOL)isAccessibilitySelected { return [self.row.data[@"selected"] boolValue]; }
- (NSRange)accessibilityColumnIndexRange { return NSMakeRange(0, 1); }
- (NSRange)accessibilityRowIndexRange {
    if (!self.row.isAccessibilityElement) return NSMakeRange(NSNotFound, 0);
    id table = self.row.accessibilityParent;
    NSArray *rows = [table accessibilityRows];
    NSUInteger index = [rows indexOfObjectIdenticalTo:self.row];
    return NSMakeRange(index, index == NSNotFound ? 0 : 1);
}
- (BOOL)accessibilityPerformPress { return [self.row accessibilityPerformPress]; }
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (AXBActionWhileInactive(selector)) return NO;
    if (selector == @selector(setAccessibilityValue:) || selector == @selector(setAccessibilitySelected:) || selector == @selector(setAccessibilityFocused:)) return NO;
    if (selector == @selector(accessibilityPerformPress)) return self.isAccessibilityEnabled && self.isAccessibilityElement;
    return [super isAccessibilitySelectorAllowed:selector];
}
@end

@interface AXBTableNode : AXBNode
@end
@implementation AXBTableNode
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (AXBActionWhileInactive(selector)) return NO;
    // NSAccessibilityElement asks accessibilityIsAttributeSettable again for
    // this setter. Answer here so the two compatibility APIs cannot recurse.
    if (selector == @selector(setAccessibilitySelectedRows:)) return self.isAccessibilityElement && self.isAccessibilityEnabled;
    return [super isAccessibilitySelectorAllowed:selector];
}
- (NSArray *)accessibilityRows { return self.accessibilityChildren; }
- (NSInteger)accessibilityRowCount { return self.accessibilityRows.count; }
- (NSInteger)accessibilityColumnCount {
    NSUInteger count = 0;
    for (AXBNode *row in self.accessibilityRows) count = MAX(count, row.accessibilityChildren.count);
    return count;
}
- (id)accessibilityCellForColumn:(NSInteger)column row:(NSInteger)row {
    NSArray *rows = self.accessibilityRows;
    if (row < 0 || (NSUInteger)row >= rows.count || column < 0) return nil;
    NSArray *cells = [rows[row] accessibilityChildren];
    return (NSUInteger)column < cells.count ? cells[column] : nil;
}
- (NSArray *)accessibilityVisibleRows {
    NSMutableArray *rows = [NSMutableArray new];
    for (AXBNode *row in self.accessibilityRows) if (!NSIsEmptyRect(row.accessibilityFrame)) [rows addObject:row];
    return rows;
}
- (NSArray *)accessibilitySelectedRows {
    NSMutableArray *rows = [NSMutableArray new];
    for (AXBNode *row in self.accessibilityRows) if ([row.data[@"selected"] boolValue]) [rows addObject:row];
    return rows;
}
- (void)setAccessibilitySelectedRows:(NSArray *)rows {
    if (![rows isKindOfClass:NSArray.class]) return;
    NSMutableArray *ids = [NSMutableArray new];
    for (id row in rows) {
        if (![row isKindOfClass:AXBNode.class] || ![[self accessibilityRows] containsObject:row]) return;
        AXBNode *node = row;
        [ids addObject:node.data[@"id"]];
    }
    (void)[self queue:@"selectRows" value:ids];
}
@end

@interface AXBRowNode : AXBNode
@property(nonatomic, strong) AXBSummaryCell *summaryCell;
@end
@implementation AXBRowNode
- (void)invalidate {
    if (!self.live) return;
    [super invalidate];
    if (self.summaryCell) NSAccessibilityPostNotification(self.summaryCell, NSAccessibilityUIElementDestroyedNotification);
}
- (NSArray *)accessibilityChildren {
    if (!self.isAccessibilityElement) return @[];
    NSArray *explicitCells = [super accessibilityChildren];
    if (explicitCells.count) return explicitCells;
    if (!self.summaryCell) {
        self.summaryCell = [AXBSummaryCell new]; self.summaryCell.row = self;
        self.summaryCell.identifier = [self.accessibilityIdentifier stringByAppendingString:@"/summary"];
    }
    return @[self.summaryCell];
}
- (BOOL)isAccessibilitySelected { return [self.data[@"selected"] boolValue]; }
- (NSInteger)accessibilityIndex { return [self.data[@"index"] integerValue]; }
- (BOOL)accessibilityPerformPress {
    if (!self.live || !self.isAccessibilityEnabled) return NO;
    AXBTableNode *table = self.accessibilityParent;
    return [table queue:@"selectRows" value:@[self.data[@"id"]]];
}
- (void)setAccessibilitySelected:(BOOL)selected {
    AXBTableNode *table = self.accessibilityParent;
    if (selected) { (void)[self accessibilityPerformPress]; return; }
    NSMutableArray *remaining = [table.accessibilitySelectedRows mutableCopy];
    [remaining removeObject:self];
    [table setAccessibilitySelectedRows:remaining];
}
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (AXBActionWhileInactive(selector)) return NO;
    if (selector == @selector(accessibilityPerformPress) || selector == @selector(setAccessibilitySelected:)) return self.isAccessibilityEnabled;
    return [super isAccessibilitySelectorAllowed:selector];
}
@end

@implementation AXBTextNode
- (NSInteger)accessibilityNumberOfCharacters { return [self.accessibilityValue length]; }
- (NSRange)accessibilitySelectedTextRange {
    NSArray *range = self.data[@"selection"];
    return range ? NSMakeRange([range[0] unsignedIntegerValue], [range[1] unsignedIntegerValue]) : NSMakeRange(0, 0);
}
- (NSString *)accessibilityStringForRange:(NSRange)range {
    NSString *text = self.accessibilityValue;
    if ([self.data[@"protected"] boolValue] || !AXBTextRangeValid(text, range)) return nil;
    return [text substringWithRange:range];
}
- (NSAttributedString *)accessibilityAttributedStringForRange:(NSRange)range {
    NSString *text = [self accessibilityStringForRange:range];
    return text ? [[NSAttributedString alloc] initWithString:text] : nil;
}
- (NSString *)accessibilitySelectedText { return [self accessibilityStringForRange:self.accessibilitySelectedTextRange]; }
- (NSInteger)accessibilityLineForIndex:(NSInteger)index {
    NSString *text = self.accessibilityValue;
    if (index < 0 || (NSUInteger)index > text.length) return NSNotFound;
    NSUInteger line = 0, start = 0, end = 0;
    while (start < (NSUInteger)index) {
        [text getLineStart:NULL end:&end contentsEnd:NULL forRange:NSMakeRange(start, 0)];
        if (end > (NSUInteger)index || end <= start) break;
        line++; start = end;
    }
    return line;
}
- (NSRange)accessibilityRangeForLine:(NSInteger)line {
    NSString *text = self.accessibilityValue;
    if (line < 0) return NSMakeRange(NSNotFound, 0);
    NSUInteger start = 0, end = 0;
    for (NSInteger index = 0; index <= line; index++) {
        if (start >= text.length) {
            if (index == line && (text.length == 0 || [@"\r\n\u2028\u2029" rangeOfString:[text substringFromIndex:text.length - 1]].location != NSNotFound)) return NSMakeRange(start, 0);
            return NSMakeRange(NSNotFound, 0);
        }
        [text getLineStart:NULL end:&end contentsEnd:NULL forRange:NSMakeRange(start, 0)];
        if (index == line) return NSMakeRange(start, end - start);
        start = end;
    }
    return NSMakeRange(NSNotFound, 0);
}
- (NSInteger)accessibilityInsertionPointLineNumber { return [self accessibilityLineForIndex:self.accessibilitySelectedTextRange.location]; }
// While 4D edits this field, its editor is the key window's text-input client and knows where
// each character lies, as an AppKit field does: Zoom and VoiceOver follow the caret with it. 4D
// shares that editor between its fields, so it answers only within this field's frame.
- (id<NSTextInputClient>)editor {
    if (![self.data[@"focused"] boolValue] || !self.data[@"selection"] || [self.data[@"protected"] boolValue] ||
        !NSApp.isActive || !self.owner.window.isKeyWindow) return nil;
    NSResponder *responder = self.owner.window.firstResponder;
    return [responder conformsToProtocol:@protocol(NSTextInputClient)] ? (id<NSTextInputClient>)responder : nil;
}
- (NSRect)accessibilityFrameForRange:(NSRange)range {
    id<NSTextInputClient> editor = [self editor];
    if (!editor || !AXBTextRangeValid(self.accessibilityValue, range)) return NSZeroRect;
    NSRange actual = NSMakeRange(NSNotFound, 0);
    NSRect rect = [editor firstRectForCharacterRange:range actualRange:&actual];
    return rect.size.height > 0 && NSIntersectsRect(NSInsetRect(rect, -1, 0), self.accessibilityFrame) ? rect : NSZeroRect;
}
- (NSRange)accessibilityRangeForPosition:(NSPoint)point {
    id<NSTextInputClient> editor = [self editor];
    NSString *text = self.accessibilityValue;
    if (!editor || !NSPointInRect(point, self.accessibilityFrame)) return NSMakeRange(NSNotFound, 0);
    NSUInteger index = [editor characterIndexForPoint:point];
    if (index == NSNotFound || index > text.length) return NSMakeRange(NSNotFound, 0);
    return index < text.length ? [text rangeOfComposedCharacterSequenceAtIndex:index] : NSMakeRange(index, 0);
}
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (AXBActionWhileInactive(selector)) return NO;
    if (selector == @selector(setAccessibilitySelectedText:) || selector == @selector(setAccessibilitySelectedTextRange:))
        return [self.data[@"editable"] boolValue] && ![self.data[@"protected"] boolValue] && self.isAccessibilityEnabled;
    // Never the whole control as the bounds of each character range: only the editor's own.
    if (selector == @selector(accessibilityFrameForRange:) || selector == @selector(accessibilityRangeForPosition:)) return [self editor] != nil;
    return [super isAccessibilitySelectorAllowed:selector];
}
@end

// AppKit determines external mutability from the implemented setters. Keep
// read-only elements free of editor setters, in addition to checking requests.
@implementation AXBEditableTextNode
- (void)setAccessibilityValue:(id)value { (void)[self queue:@"setValue" value:value]; }
- (void)setAccessibilitySelectedTextRange:(NSRange)range {
    (void)[self queue:@"setSelection" value:@[@(range.location), @(range.length)]];
}
- (void)setAccessibilitySelectedText:(NSString *)text { (void)[self queue:@"replaceSelection" value:text]; }
@end

static id DeepestChildrenHit(NSArray *children, NSPoint point) {
    id caption = nil;
    for (id child in [children reverseObjectEnumerator]) {
        id found = DeepestHit(child, point);
        if (!found) continue;
        // Static captions and grouping boxes do not intercept 4D mouse input.
        // Match the host's overlap check, while retaining these reading stops
        // when no control occupies the point. Other controls remain obstacles.
        if ([found isKindOfClass:AXBNode.class] &&
            [@[@"text", @"group"] containsObject:((AXBNode *)found).data[@"role"]]) {
            if (!caption) caption = found;
            continue;
        }
        return found;
    }
    return caption;
}

static id DeepestHit(id element, NSPoint point) {
    NSRect frame = [element isKindOfClass:AXBNode.class] ? [(AXBNode *)element hitFrame] : [element accessibilityFrame];
    if (![element isAccessibilityElement] || !NSPointInRect(point, frame)) return nil;
    if ([element isKindOfClass:AXBGridNode.class]) return [element accessibilityHitTest:point];
    return DeepestChildrenHit([element accessibilityChildren], point) ?: element;
}

static NSArray *TopLevelNodes(AXBWindowView *view) {
    if (!view.live) return @[];
    return ExposedAll([view.nodes filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(AXBNode *node, NSDictionary *bindings) {
        (void)bindings; return node.isAccessibilityElement && !node.data[@"parent"];
    }]]);
}

static id DeepestFormHit(AXBWindowView *view, NSPoint point) {
    if (!view.live || !view.session.snapshot || !NSPointInRect(point, view.accessibilityFrame)) return nil;
    return DeepestChildrenHit(TopLevelNodes(view), point) ?: (view.rootContainer ?: view.element);
}

static BOOL IsNativeControl(NSView *view) {
    return [view isKindOfClass:NSControl.class] || [view isKindOfClass:NSClassFromString(@"WKWebView")] || view.isAccessibilityElement;
}

// AppKit starts AX position lookup at the physical view beneath the point.
// Put virtual children under the common native drawing container, rather than
// beside it, so an opaque form view cannot hide them from that lookup.
static NSView *NativeContainer(NSWindow *window, NSDictionary *snapshot, NSView *managedRoot) {
    NSView *content = window.contentView;
    NSView *common = nil;
    for (NSDictionary *data in snapshot[@"nodes"]) {
        if (![data[@"visible"] boolValue]) continue;
        NSArray *f = data[@"frame"];
        NSRect frame = NSMakeRect([f[0] doubleValue], [f[1] doubleValue], [f[2] doubleValue], [f[3] doubleValue]);
        NSArray *clip = data[@"clip"];
        if (clip) frame = NSIntersectionRect(frame, NSMakeRect([clip[0] doubleValue], [clip[1] doubleValue], [clip[2] doubleValue], [clip[3] doubleValue]));
        frame = NSIntersectionRect(frame, NSMakeRect(0, 0, NSWidth(content.bounds), NSHeight(content.bounds)));
        if (NSIsEmptyRect(frame)) continue;
        NSPoint point = NSMakePoint(NSMinX(content.bounds) + NSMidX(frame),
            content.isFlipped ? NSMinY(content.bounds) + NSMidY(frame) : NSMaxY(content.bounds) - NSMidY(frame));
        NSView *hit = [content hitTest:[content convertPoint:point toView:content.superview]];
        if (!hit || ![hit isDescendantOf:content]) continue;
        if (!common) common = hit;
        while (common && ![hit isDescendantOf:common]) common = common.superview;
    }
    // Never turn a native control into the parent of a second representation.
    while (common && common != content && common != managedRoot && IsNativeControl(common)) common = common.superview;
    return common ?: content;
}

// Keep the transparent hit-test anchor under the original drawing container.
// A separate common ancestor can group its virtual children with native web
// views without moving any host view or replacing WebKit's accessibility tree.
static NSView *NativeWebContainer(NSView *anchor) {
    NSView *content = anchor.window.contentView;
    if (!content) return nil;
    NSView *common = anchor;
    BOOL hasWeb = NO;
    NSMutableArray<NSView *> *pending = [NSMutableArray arrayWithObject:content];
    NSUInteger visited = 0;
    while (pending.count && visited++ < 4096) {
        NSView *view = pending.lastObject; [pending removeLastObject];
        if (view.hiddenOrHasHiddenAncestor) continue;
        if ([view isKindOfClass:NSClassFromString(@"WKWebView")]) {
            if (NSIsEmptyRect(NSIntersectionRect([view convertRect:view.bounds toView:content], content.bounds))) continue;
            hasWeb = YES;
            while (common && ![view isDescendantOf:common]) common = common.superview;
        } else [pending addObjectsFromArray:view.subviews];
    }
    // Partial or excessively large view trees keep the original separate root.
    if (!hasWeb || pending.count || !common || [common isKindOfClass:NSControl.class]) return nil;
    return NSEqualRects([common convertRect:common.bounds toView:content], content.bounds) ? common : nil;
}

// Only an ignored NSView using inherited accessibility behavior is composed.
// Restore that role value explicitly, never with nil. Other nullable metadata
// can have computed defaults that no public setter restores. Keep labels,
// identifiers and action receipts on the bridge-owned status element.
@interface AXBNativeRoot : NSObject
@property(nonatomic, weak) NSView *container;
@property(nonatomic, weak) NSView *yieldedContainer;
@property(nonatomic, strong) NSArray *writtenOrder;
- (BOOL)attachTo:(NSView *)container;
- (BOOL)validateChildren:(NSArray *)nodes;
- (BOOL)writeOrder:(NSArray *)order;
- (void)restore;
@end

static BOOL InheritsViewMethod(NSView *view, SEL selector) {
    Method base = class_getInstanceMethod(NSView.class, selector);
    Method actual = class_getInstanceMethod(object_getClass(view), selector);
    return base && actual && method_getImplementation(base) == method_getImplementation(actual);
}

@implementation AXBNativeRoot
- (void)restore {
    NSView *container = self.container;
    if (container) {
        if (self.writtenOrder && [container.accessibilityChildrenInNavigationOrder isEqual:self.writtenOrder])
            container.accessibilityChildrenInNavigationOrder = nil;
        if (container.isAccessibilityElement) container.accessibilityElement = NO;
        if ([container.accessibilityRole isEqual:NSAccessibilityGroupRole])
            container.accessibilityRole = NSAccessibilityUnknownRole;
    }
    self.container = nil; self.writtenOrder = nil;
}
- (BOOL)validateChildren:(NSArray *)nodes {
    NSView *container = self.container;
    if (!container) return NO;
    NSArray *children = container.accessibilityChildren ?: @[];
    NSSet *childSet = [NSSet setWithArray:children];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    id legacyChildren = [container accessibilityAttributeValue:NSAccessibilityChildrenAttribute];
#pragma clang diagnostic pop
    BOOL compatible = [legacyChildren isKindOfClass:NSArray.class] &&
        [[NSSet setWithArray:legacyChildren] isEqual:childSet] && childSet.count == children.count;
    id parent = container.accessibilityParent;
    compatible = compatible && [parent respondsToSelector:@selector(accessibilityChildren)] &&
        [[parent accessibilityChildren] containsObject:container];
    for (id node in nodes) if (![childSet containsObject:node]) compatible = NO;
    for (id child in children) {
        if (![child respondsToSelector:@selector(accessibilityParent)] || [child accessibilityParent] != container ||
            ![child respondsToSelector:@selector(accessibilityFrame)]) compatible = NO;
    }
    if (!compatible) { self.yieldedContainer = container; [self restore]; }
    return compatible;
}
- (BOOL)attachTo:(NSView *)container {
    if (container != self.container) {
        [self restore];
        // Inspect actual methods, including an observation subclass, without
        // replacing a host class or depending on any private class name.
        if (!container || container == self.yieldedContainer ||
            container.isAccessibilityElement || ![container.accessibilityRole isEqual:NSAccessibilityUnknownRole]) return NO;
        static BOOL defaultRoleUnknown;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ defaultRoleUnknown = [[[NSView new] accessibilityRole] isEqual:NSAccessibilityUnknownRole]; });
        if (!defaultRoleUnknown) return NO;
        // Custom providers keep their original integration path. In particular,
        // an explicit legacy ignored getter can disagree with the modern BOOL.
        NSArray<NSString *> *selectors = @[@"isAccessibilityElement", @"setAccessibilityElement:",
            @"accessibilityRole", @"setAccessibilityRole:", @"accessibilityRoleDescription", @"accessibilityChildren",
            @"accessibilityChildrenInNavigationOrder", @"accessibilityIsIgnored",
            @"setAccessibilityChildrenInNavigationOrder:", @"accessibilityAttributeValue:", @"accessibilityAttributeNames"];
        for (NSString *name in selectors) if (!InheritsViewMethod(container, NSSelectorFromString(name))) return NO;
        NSArray *original = container.accessibilityChildrenInNavigationOrder;
        // NSView's navigation setter accepts nil as a return to computed order.
        // This fixed policy is checked by the baseline and dynamic-child tests.
        container.accessibilityChildrenInNavigationOrder = nil;
        NSArray *computed = container.accessibilityChildrenInNavigationOrder;
        if (original && ![original isEqual:computed]) {
            container.accessibilityChildrenInNavigationOrder = original;
            self.yieldedContainer = container;
            return NO;
        }
        self.container = container;
        container.accessibilityRole = NSAccessibilityGroupRole;
        container.accessibilityElement = YES;
        if (!container.isAccessibilityElement || ![container.accessibilityRole isEqual:NSAccessibilityGroupRole]) {
            self.yieldedContainer = container; [self restore]; return NO;
        }
    }
    return container != nil;
}
- (BOOL)writeOrder:(NSArray *)order {
    NSView *container = self.container;
    if (!container) return NO;
    if (!container.isAccessibilityElement || ![container.accessibilityRole isEqual:NSAccessibilityGroupRole] || (self.writtenOrder &&
        ![container.accessibilityChildrenInNavigationOrder isEqual:self.writtenOrder])) {
        self.yieldedContainer = container;
        [self restore];
        return NO;
    }
    if (![order isEqual:self.writtenOrder]) {
        container.accessibilityChildrenInNavigationOrder = order;
        self.writtenOrder = order;
        if (![container.accessibilityChildrenInNavigationOrder isEqual:order]) {
            self.yieldedContainer = container; [self restore]; return NO;
        }
    }
    return YES;
}
@end

static NSArray *MixedNavigationChildren(NSArray *children, NSWindow *window) {
    NSArray *(^position)(id) = ^NSArray *(id child) {
        NSDictionary *data = NavigationData(child);
        if (data) {
            NSArray *navigation = data[@"navigation"];
            return navigation.count >= 2 ? navigation : @[data[@"frame"][1], data[@"frame"][0]];
        }
        NSRect frame = [window.contentView convertRect:[window convertRectFromScreen:[child accessibilityFrame]] fromView:nil];
        CGFloat top = window.contentView.isFlipped ? NSMinY(frame) - NSMinY(window.contentView.bounds) : NSMaxY(window.contentView.bounds) - NSMaxY(frame);
        return @[@(top), @(NSMinX(frame) - NSMinX(window.contentView.bounds))];
    };
    return [children sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(id a, id b) {
        NSArray *left = position(a), *right = position(b);
        for (NSUInteger i = 0; i < MIN(left.count, right.count); i++) {
            NSComparisonResult result = [left[i] compare:right[i]];
            if (result != NSOrderedSame) return result;
        }
        return left.count < right.count ? NSOrderedAscending : left.count > right.count ? NSOrderedDescending : NSOrderedSame;
    }];
}

@implementation AXBWindowElement
- (BOOL)isAccessibilityElement { return self.owner.live && self.owner.session.snapshot != nil; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityIdentifier { return self.identifier; }
- (NSString *)accessibilityLabel { return self.owner.session.snapshot[@"label"]; }
- (id)accessibilityParent {
    // The nearest ancestor that is not ignored is often the window itself.
    NSView *parent = AXBLive(self.owner.superview);
    return parent ? AXBLive((id)NSAccessibilityUnignoredAncestor(parent)) : nil;
}
- (id)accessibilityWindow { return self.owner.liveWindow; }
- (id)accessibilityTopLevelUIElement { return self.owner.liveWindow; }
- (NSRect)accessibilityFrame { return self.owner && !self.owner.rootContainer ? self.owner.accessibilityFrame : NSZeroRect; }
- (id)accessibilityFocusedUIElement { return [self.owner accessibilityFocusedUIElement]; }
- (NSString *)accessibilityHelp {
    NSDictionary *activity = self.owner.session.activity;
    if ([activity[@"busy"] boolValue]) return [activity[@"delivered"] boolValue] ? @"Waiting for the application to complete the action" : @"Action queued";
    return activity[@"result"][@"message"] ?: @"Ready";
}
- (NSArray *)accessibilityChildren {
    return self.owner.rootContainer ? @[] : TopLevelNodes(self.owner);
}
- (id)accessibilityHitTest:(NSPoint)point { return self.isAccessibilityElement ? DeepestFormHit(self.owner, point) : nil; }
- (NSArray *)accessibilityChildrenInNavigationOrder { return NavigationChildren(self.accessibilityChildren); }
@end

@implementation AXBWindowView
- (NSView *)rootContainer { return self.nativeRoot.container; }
- (NSWindow *)liveWindow { return AXBLive(self.window); }
- (void)refreshNativeRoot {
    NSWindow *window = self.liveWindow;
    if (!self.live || !self.session.snapshot || !window) return;
    NSView *previous = self.rootContainer;
    NSView *container = AXBLive(NativeWebContainer(self.superview));
    if (container && !self.nativeRoot) self.nativeRoot = [AXBNativeRoot new];
    if ([self.nativeRoot attachTo:container] &&
        [self.nativeRoot validateChildren:[@[self.element] arrayByAddingObjectsFromArray:TopLevelNodes(self)]]) {
        NSMutableArray *children = [container.accessibilityChildren mutableCopy] ?: [NSMutableArray new];
        // Keep the empty receipt group after all controls, while retaining the
        // complete child set required by AppKit's navigation-order contract.
        [children removeObjectIdenticalTo:self.element];
        [self.nativeRoot writeOrder:[MixedNavigationChildren(children, window) arrayByAddingObject:self.element]];
    }
    if (previous != self.rootContainer) NSAccessibilityPostNotification(window, NSAccessibilityLayoutChangedNotification);
}
- (void)expectCheckboxFrom:(id<NSAccessibility>)element previousValue:(NSNumber *)value {
    NSString *action = self.session.activity[@"id"];
    if (action && element && value)
        self.actionFeedback = @{@"id": action, @"control": element, @"value": value};
}
- (void)expectDisclosureFrom:(id<NSAccessibility>)element previousValue:(NSNumber *)value {
    NSString *action = self.session.activity[@"id"];
    if (action && element && value && [[element accessibilityRole] isEqual:NSAccessibilityDisclosureTriangleRole])
        self.actionFeedback = @{@"id": action, @"control": element, @"value": value,
            @"role": NSAccessibilityDisclosureTriangleRole, @"label": [element accessibilityLabel] ?: @""};
}
- (void)expectPopupFrom:(id)element {
    NSString *action = self.session.activity[@"id"];
    if (action) self.popupRequest = @{@"id": action, @"element": element};
}
- (void)adoptPopupMenu:(NSMenu *)menu {
    NSDictionary *request = self.popupRequest;
    self.popupRequest = nil;
    [self restorePopupMenu];
    id origin = request[@"element"];
    NSDictionary *activity = self.session.activity;
    // 4D attaches its drawn grid popup to the window. Adopt only the menu
    // opened by the verified native click for this still-live control.
    // Preserve native controls, the menu bar and menus from other windows.
    if (!self.window.isKeyWindow || !NSApp.isActive || !origin || ![origin isAccessibilityElement] ||
        ![request[@"nativeInput"] boolValue] || !AXBGridElementBelongsToView(origin, self) ||
        ![[origin accessibilityRole] isEqual:NSAccessibilityPopUpButtonRole] ||
        ![activity[@"busy"] boolValue] || ![activity[@"delivered"] boolValue] || ![activity[@"id"] isEqual:request[@"id"]] ||
        menu == NSApp.mainMenu || menu.supermenu || menu.accessibilityParent != self.window) return;
    self.menuNativeParent = menu.accessibilityParent;
    self.adoptedMenu = menu;
    menu.accessibilityParent = origin;
    [self.session noteMenuForControlInput:request[@"id"]];
}
// 4D's picture popup palette is a menu of one unlabeled picture, with no
// keyboard navigation. Offer the control's labeled cells in a menu of our own;
// a choice then runs through 4D's palette and the control's own handler.
- (BOOL)showChoicesFor:(AXBNode *)node {
    NSArray *choices = node.data[@"choices"];
    if (!AXBActionsAllowed() || !NSThread.isMainThread || self.choiceMenu || !node.isAccessibilityElement || !node.isAccessibilityEnabled || !self.window.isKeyWindow) return NO;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:node.data[@"label"] ?: @""];
    menu.autoenablesItems = NO;
    NSMenuItem *selected = nil;
    for (NSUInteger index = 0; index < choices.count; index++) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:choices[index] action:@selector(chooseFromMenu:) keyEquivalent:@""];
        item.target = self;
        item.tag = (NSInteger)index + 1;
        if (item.tag == [node.data[@"choice"] integerValue]) {
            item.state = NSControlStateValueOn;
            selected = item;
        }
        [menu addItem:item];
    }
    self.choiceMenu = menu;
    NSArray *f = node.data[@"frame"];
    NSRect frame = NSMakeRect([f[0] doubleValue], [f[1] doubleValue], [f[2] doubleValue], [f[3] doubleValue]);
    __weak AXBWindowView *weakSelf = self;
    // Answer the press first; the menu runs its own tracking loop. A popup
    // button's cell opens it over the control with the current cell highlighted.
    AXBDeliverOnMain(^{
        AXBWindowView *view = weakSelf;
        if (!view || view.choiceMenu != menu) return;
        NSPopUpButtonCell *cell = [[NSPopUpButtonCell alloc] initTextCell:@"" pullsDown:NO];
        cell.autoenablesItems = NO;
        cell.menu = menu;
        [cell selectItem:selected];
        @try { [cell performClickWithFrame:frame inView:view]; }
        @finally {
            NSNumber *chosen = view.chosen;
            view.chosen = nil;
            if (view.choiceMenu == menu) {
                view.choiceMenu = nil;
                // No action is accepted while a menu tracks: ask now that it has closed.
                if (chosen && node.live) (void)[node queue:@"choose" value:chosen];
            }
        }
    });
    return YES;
}
- (void)chooseFromMenu:(NSMenuItem *)item {
    if (item.menu == self.choiceMenu) self.chosen = @(item.tag);
}
- (BOOL)choosePictureCell:(NSMenu *)menu {
    NSDictionary *request = self.pictureChoice, *activity = self.session.activity;
    if (!request) return NO;
    self.pictureChoice = nil;
    NSMenuItem *item = menu.numberOfItems == 1 ? menu.itemArray.firstObject : nil;
    if (Now() > [request[@"deadline"] doubleValue] || ![activity[@"busy"] boolValue] || ![activity[@"id"] isEqual:request[@"id"]] ||
        !NSApp.isActive || menu == NSApp.mainMenu || menu.supermenu || !item.view) return NO;
    NSInteger choice = [request[@"choice"] integerValue];
    // Releasing over a cell sets the item's tag to that cell and performs the
    // item; do the same once the menu is tracking.
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, AXBGuarded(^{
        item.tag = choice;
        [menu performActionForItemAtIndex:0];
        [menu cancelTracking];
    }));
    CFRunLoopWakeUp(CFRunLoopGetMain());
    return YES;
}
- (void)restorePopupMenu {
    if (self.adoptedMenu && AXBGridElementBelongsToView(self.adoptedMenu.accessibilityParent, self))
        self.adoptedMenu.accessibilityParent = self.menuNativeParent;
    self.adoptedMenu = nil;
    self.menuNativeParent = nil;
}
- (void)restoreNativeFocus {
    id focused = NSApp.accessibilityApplicationFocusedUIElement;
    if (([focused isKindOfClass:AXBNode.class] && ((AXBNode *)focused).owner == self) || AXBGridElementBelongsToView(focused, self) || (self.menuFocus && focused == self.menuFocus)) {
        // The user may have moved into a different native editor while the
        // application AX focus override still points at our previous node.
        NSWindow *window = AXBLive(NSApp.keyWindow);
        id native = [window accessibilityFocusedUIElement];
        if ([native isKindOfClass:AXBNode.class] || AXBGridElementBelongsToView(native, self) || native == self || native == self.element || native == self.rootContainer || native == self.menuFocus) native = nil;
        if (!native && self.nativeFocus && self.nativeFocus != self.rootContainer &&
            [self.nativeFocus respondsToSelector:@selector(isAccessibilityElement)] && [self.nativeFocus isAccessibilityElement] &&
            [self.nativeFocus respondsToSelector:@selector(accessibilityWindow)] &&
            [self.nativeFocus accessibilityWindow] == window) native = self.nativeFocus;
        NSApp.accessibilityApplicationFocusedUIElement = native ?: window;
    }
    self.menuFocus = nil;
}
- (id)accessibilityFocusedUIElement {
    for (AXBNode *node in self.nodes) if (node.isAccessibilityFocused) return [node isKindOfClass:AXBGridNode.class] ? [node accessibilityFocusedUIElement] : IsDrawnTable(node) ? node.drawn : node;
    return nil;
}
- (BOOL)isFlipped { return YES; }
// Keep physical mouse routing untouched. AppKit can hit-test a non-view
// accessibility child even though it skips this transparent geometry anchor.
- (BOOL)isAccessibilityElement { return NO; }
- (NSArray *)accessibilityChildren {
    // A client reading a form whose session waits for activation wakes the process.
    AXBActivationNoteRequest();
    if (!self.live || !self.session.snapshot || !self.element) return @[];
    return self.rootContainer ? [@[self.element] arrayByAddingObjectsFromArray:TopLevelNodes(self)] : @[self.element];
}
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)canAct {
    if ([NSRunLoop.currentRunLoop.currentMode isEqual:NSEventTrackingRunLoopMode]) return NO;
    if (!(self.live && self.session.active && [self.session.snapshot[@"enabled"] boolValue] && self.window.isVisible &&
        !self.hidden && !self.window.attachedSheet && (!NSApp.modalWindow || NSApp.modalWindow == self.window))) return NO;
    // orderedWindows remains useful when the whole application is inactive.
    // A 4D dialog need not have entered an AppKit modal session to block its owner.
    for (NSWindow *window in NSApp.orderedWindows) if (window.isVisible && window.canBecomeKeyWindow) return window == self.window;
    return NO;
}
- (void)refreshComboPopup {
    // 4D's combo is drawn in its shared view. Its real choice list is a native
    // table in a non-key floating window, anchored to the focused combo edge.
    // Require one exact anchor and one native table; unrelated windows and
    // menus must never make a control appear expanded.
    AXBNode *owner = nil;
    NSTableView *list = nil;
    if (self.live && self.window.isKeyWindow && NSApp.isActive) {
        for (AXBNode *node in self.nodes) if ([node.data[@"combo"] boolValue] && [node.data[@"focused"] boolValue] && node.isAccessibilityElement) {
            NSRect field = node.accessibilityFrame;
            NSUInteger matches = 0;
            for (NSWindow *candidate in NSApp.windows) {
                NSWindow *popup = AXBLive(candidate);
                if (!popup.isVisible || !popup.contentView || popup == self.window || popup.canBecomeKeyWindow || popup.level <= self.window.level) continue;
                NSRect frame = popup.frame;
                if (fabs(NSMinX(frame) - NSMinX(field)) > 2 || fabs(NSWidth(frame) - NSWidth(field)) > 2 ||
                    (fabs(NSMaxY(frame) - NSMinY(field)) > 2 && fabs(NSMinY(frame) - NSMaxY(field)) > 2)) continue;
                NSMutableArray<NSView *> *pending = [NSMutableArray arrayWithObject:popup.contentView];
                while (pending.count) {
                    NSView *native = pending.lastObject; [pending removeLastObject];
                    if ([native isKindOfClass:NSTableView.class] && native.isAccessibilityElement) { list = (NSTableView *)native; matches++; }
                    else [pending addObjectsFromArray:native.subviews];
                }
            }
            if (matches == 1 && !owner) owner = node;
            else if (matches) { owner = nil; list = nil; break; }
        }
    }
    list = owner ? AXBLive(list) : nil;
    AXBNode *previous = self.comboOwner;
    NSScrollView *previousScroll = self.comboList.enclosingScrollView;
    NSWindow *previousWindow = self.comboList.window;
    id nativeParent = self.comboNativeParent;
    NSArray *windowChildren = self.comboWindowChildren;
    BOOL windowAccessible = self.comboWindowAccessible;
    BOOL changed = previous != owner || self.comboList != list;
    self.comboOwner = owner; self.comboList = list;
    if (changed) {
        // Attach the native popup beneath its combo, matching AppKit's own
        // combo hierarchy. Keep the existing table/row providers and actions.
        // Restore both overrides on dismissal, focus loss or owner teardown.
        if (previousScroll.accessibilityParent == previous) previousScroll.accessibilityParent = nativeParent;
        if (previousWindow) {
            previousWindow.accessibilityChildren = windowChildren;
            previousWindow.accessibilityElement = windowAccessible;
        }
        self.comboNativeParent = nil;
        self.comboWindowChildren = nil;
        if (owner) {
            self.comboNativeParent = list.enclosingScrollView.accessibilityParent;
            self.comboWindowAccessible = list.window.isAccessibilityElement;
            self.comboWindowChildren = list.window.accessibilityChildren;
            list.enclosingScrollView.accessibilityParent = owner;
            list.window.accessibilityChildren = @[];
            list.window.accessibilityElement = NO;
        }
        if (previous) NSAccessibilityPostNotification(previous, NSAccessibilityValueChangedNotification);
        if (owner) NSAccessibilityPostNotification(owner, NSAccessibilityValueChangedNotification);
        NSWindow *window = self.liveWindow;
        if (window) NSAccessibilityPostNotification(window, NSAccessibilityLayoutChangedNotification);
    }
}
// The layer 4D draws an object into, by object name, in the form or one of its subforms.
static CALayer *ObjectLayer(CALayer *context, NSString *name) {
    if (!context || !name.length) return nil;
    NSMutableArray<CALayer *> *pending = [NSMutableArray arrayWithObject:context];
    for (NSUInteger visited = 0; pending.count && visited < 4096; visited++) {
        CALayer *layer = pending.firstObject; [pending removeObjectAtIndex:0];
        if (layer != context && [layer.name isEqual:name]) return layer;
        CALayer *inner = AXBInternalSubformContext(layer);
        [pending addObjectsFromArray:(inner ?: layer).sublayers ?: @[]];
    }
    return nil;
}

- (void)refreshDrawnTables {
    self.drawnRefreshedAt = Now();
    NSMutableArray<AXBNode *> *drawn = [NSMutableArray new];
    for (AXBNode *node in self.nodes) if (IsDrawnTable(node) && node.isAccessibilityElement) [drawn addObject:node]; else node.drawn = nil;
    NSString *observer = [@"bridge/" stringByAppendingString:self.session.identifier ?: @""];
    AXBInternalFormOverlay *overlay = self.drawnOverlay;
    NSView *form = drawn.count ? AXBIntegratedFormView(self.liveWindow) : nil;
    CALayer *context = form ? AXBInternalFormContext(form) : nil;
    if (!context) {
        for (AXBNode *node in drawn) node.drawn = nil;
        if (overlay) { [overlay releaseFocus]; self.drawnOverlay = nil; AXBDrawnTextSetObserver(observer, nil, nil); }
        return;
    }
    if (!overlay || overlay.formView != form) {
        [overlay releaseFocus];
        overlay = [[AXBInternalFormOverlay alloc] initWithFormView:form prefix:@""];
        self.drawnOverlay = overlay;
    }
    NSMutableArray *entries = [NSMutableArray new];
    NSMutableSet<NSString *> *names = [NSMutableSet new];
    for (AXBNode *node in drawn) {
        CALayer *layer = ObjectLayer(context, node.data[@"objectName"]);
        NSArray *frame = node.data[@"frame"];
        if (!layer || frame.count < 4) continue;
        NSMutableDictionary *info = [node.data[@"table"] isKindOfClass:NSDictionary.class] ? [node.data[@"table"] mutableCopy] : [NSMutableDictionary new];
        info[@"width"] = frame[2]; info[@"height"] = frame[3];
        NSString *label = [node.data[@"missingLabel"] boolValue] ? nil : node.data[@"label"];
        NSMutableDictionary *entry = [AXBGenericListboxEntry(layer, info, node.identifier, label, node.data[@"objectName"]) mutableCopy];
        // The session reports focus; the drawn ring would be a second, competing report.
        [entry removeObjectForKey:@"focused"];
        if (!entry[@"label"]) entry[@"label"] = node.data[@"label"];
        if (entry) { [entries addObject:entry]; [names addObject:layer.name]; }
    }
    [overlay updateWithEntries:entries];
    if (!DrawnOwners) DrawnOwners = [NSMapTable weakToWeakObjectsMapTable];
    for (AXBNode *node in drawn) {
        AXBInternalFormElement *element = overlay.elements[node.identifier];
        if (element && ![overlay.order containsObject:node.identifier]) element = nil;
        node.drawn = element;
        if (!element) continue;
        element.embeddingParent = node.accessibilityParent;
        [DrawnOwners setObject:node forKey:element];
    }
    // The rows change as 4D redraws the list, after a scroll or a selection, between polls.
    __weak AXBWindowView *weakSelf = self;
    if (!names.count) { AXBDrawnTextSetObserver(observer, nil, nil); return; }
    AXBDrawnTextSetObserver(observer, names, ^(CALayer *layer) { (void)layer; [weakSelf drawnTablesChanged]; });
}
// Read the rows once 4D's redrawing pauses for a quarter second, and at least once a second while
// it continues: rows read in mid-scroll are outdated at once.
- (void)drawnTablesChanged {
    self.drawnChangedAt = Now();
    if (self.drawnRefreshPending) return;
    self.drawnRefreshPending = YES;
    [self checkDrawnRefresh];
}
- (void)checkDrawnRefresh {
    NSTimeInterval now = Now(), wait = MIN(0.25 - (now - self.drawnChangedAt), 1 - (now - self.drawnRefreshedAt));
    if (wait > 0) {
        // 4D's own loops do not drain the main queue: wait elsewhere, then run in every mode.
        __weak AXBWindowView *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AXBRunOnMain(^{ [weakSelf checkDrawnRefresh]; });
        });
        return;
    }
    self.drawnRefreshPending = NO;
    [self refreshDrawnTables];
}

- (void)refresh {
    NSDictionary *snapshot = self.session.snapshot;
    if (!self.session.active) { [self invalidate]; return; }
    if (!snapshot) return;
    // 4D releases a closing window on its own threads, so this queued refresh can find the view
    // still in a window that is being deallocated. The close, or the next description, ends it.
    // Once 4D has replaced the window's content view, this view is in no window: move to the new one.
    NSWindow *window = self.window ? self.liveWindow : self.attachedWindow;
    if (!window.contentView) return;
    AXBLayoutObserve(window);
    NSView *container = NativeContainer(window, snapshot, self.rootContainer);
    if (container != self.superview) { [self.nativeRoot restore]; [self removeFromSuperview]; [container addSubview:self]; }
    self.frame = [container convertRect:window.contentView.bounds fromView:window.contentView];
    self.bounds = NSMakeRect(0, 0, NSWidth(window.contentView.bounds), NSHeight(window.contentView.bounds));
    NSMutableDictionary *old = [NSMutableDictionary new];
    NSMutableDictionary *oldTabs = [NSMutableDictionary new];
    for (AXBNode *node in self.nodes) {
        old[node.data[@"id"]] = node;
        if ([node.data[@"role"] isEqual:@"tabgroup"])
            oldTabs[node.data[@"id"]] = [node.accessibilitySelectedChildren valueForKeyPath:@"data.id"];
    }
    NSMutableArray *next = [NSMutableArray new];
    NSMutableArray<AXBNode *> *retired = [NSMutableArray new];
    NSMutableOrderedSet<AXBNode *> *changedValues = [NSMutableOrderedSet new];
    NSMutableOrderedSet<AXBNode *> *changedSelections = [NSMutableOrderedSet new];
    NSMutableOrderedSet<AXBNode *> *changedTextSelections = [NSMutableOrderedSet new];
    BOOL structureChanged = NO;
    BOOL omittedBefore = self.omitOutsideWindow;
    self.omitOutsideWindow = [snapshot[@"omitOutsideWindow"] boolValue];
    if (omittedBefore != self.omitOutsideWindow) structureChanged = YES;
    for (NSDictionary *data in snapshot[@"nodes"]) {
        Class kind = @{@"textfield": AXBTextNode.class, @"table": AXBTableNode.class, @"row": AXBRowNode.class}[data[@"role"]] ?: AXBNode.class;
        if (data[@"grid"]) kind = AXBGridNode.class;
        if ([data[@"role"] isEqual:@"textfield"] && (!data[@"editable"] || [data[@"editable"] boolValue])) kind = AXBEditableTextNode.class;
        AXBNode *node = old[data[@"id"]];
        NSString *identifier = AXBNodeIdentifier(snapshot, data);
        if (node && (![node.identifier isEqual:identifier] || ![node.data[@"role"] isEqual:data[@"role"]] || [node.data[@"combo"] boolValue] != [data[@"combo"] boolValue] ||
            (node.data[@"grid"][@"outline"] != nil) != (data[@"grid"][@"outline"] != nil) || node.class != kind)) { [retired addObject:node]; node = nil; }
        if (!node) {
            node = [kind new]; node.owner = self; node.live = YES; structureChanged = YES;
        }
        BOOL valueChanged = node.data && (![node.data[@"value"] isEqual:data[@"value"]] ||
            ((node.data[@"valueDescription"] || data[@"valueDescription"]) && ![node.data[@"valueDescription"] isEqual:data[@"valueDescription"]]));
        BOOL gainedFocus = [data[@"focused"] boolValue] && ![node.data[@"focused"] boolValue];
        BOOL textSelectionChanged = node.data && ![node.data[@"selection"] isEqual:data[@"selection"]] && (node.data[@"selection"] || data[@"selection"]);
        BOOL selectionChanged = node.data && ![node.data[@"selected"] isEqual:data[@"selected"]] && [data[@"role"] isEqual:@"row"];
        if (node.data && AXBParked(node.data, self) != AXBParked(data, self)) structureChanged = YES;
        for (NSString *key in @[@"visible", @"frame", @"clip", @"parent", @"index", @"label", @"labelledBy", @"linked", @"enabled"])
            if (node.data && (node.data[key] || data[key]) && ![node.data[key] isEqual:data[key]]) structureChanged = YES;
        node.data = data;
        node.identifier = identifier;
        node.revision = snapshot[@"revision"];
        if ([node isKindOfClass:AXBGridNode.class]) [(AXBGridNode *)node prepareGrid];
        [next addObject:node];
        [old removeObjectForKey:data[@"id"]];
        if (valueChanged) [changedValues addObject:node];
        if (selectionChanged) [changedSelections addObject:node];
        // Focus is announced below after the complete tree and application
        // focus are installed. Announcing a departing editor's cleared range
        // can otherwise speak over the button that just received focus.
        if (textSelectionChanged && [data[@"focused"] boolValue] && !gainedFocus)
            [changedTextSelections addObject:node];
    }
    for (AXBNode *node in old.allValues) {
        [retired addObject:node]; structureChanged = YES;
    }
    if (![self.nodes isEqualToArray:next]) structureChanged = YES;
    self.nodes = next;
    self.publishedSnapshot = snapshot;
    [self refreshDrawnTables];
    self.element.identifier = AXBRootIdentifier(snapshot);
    [self refreshComboPopup];
    id focused = self.accessibilityFocusedUIElement;
    BOOL focusChanged = NO;
    if (focused && self.window.isKeyWindow && NSApp.isActive && [self canAct]) {
        if (NSApp.accessibilityApplicationFocusedUIElement != focused) {
            id previous = NSApp.accessibilityApplicationFocusedUIElement;
            if (![previous isKindOfClass:AXBNode.class] && !AXBGridElementBelongsToView(previous, self) &&
                previous != self.menuFocus && previous != self.rootContainer && previous != self.element && previous != self &&
                [previous respondsToSelector:@selector(isAccessibilityElement)] && [previous isAccessibilityElement]) self.nativeFocus = AXBLive(previous);
            NSApp.accessibilityApplicationFocusedUIElement = focused;
            focusChanged = YES;
        }
    } else [self restoreNativeFocus];
    [self refreshNativeRoot];
    // Observers may read immediately. Install the entire tree and focus first,
    // then publish semantic changes without treating ordinary typing as layout.
    for (AXBNode *node in retired) [node invalidate];
    for (AXBNode *node in self.nodes) if ([node isKindOfClass:AXBGridNode.class]) [(AXBGridNode *)node refreshGrid];
    for (AXBNode *node in changedValues) {
        NSAccessibilityPostNotification(node, NSAccessibilityValueChangedNotification);
        if ([node isKindOfClass:AXBRowNode.class]) {
            AXBSummaryCell *cell = ((AXBRowNode *)node).summaryCell;
            if (cell) NSAccessibilityPostNotification(cell, NSAccessibilityValueChangedNotification);
        }
    }
    NSMutableOrderedSet *tables = [NSMutableOrderedSet new];
    for (AXBNode *node in changedSelections) if (node.accessibilityParent) [tables addObject:node.accessibilityParent];
    for (id table in tables) NSAccessibilityPostNotification(table, NSAccessibilitySelectedRowsChangedNotification);
    for (AXBNode *node in self.nodes) if ([node.data[@"role"] isEqual:@"tabgroup"] && oldTabs[node.data[@"id"]] &&
        ![oldTabs[node.data[@"id"]] isEqual:[node.accessibilitySelectedChildren valueForKeyPath:@"data.id"]]) {
        NSAccessibilityPostNotification(node, NSAccessibilitySelectedChildrenChangedNotification);
        NSAccessibilityPostNotification(node, NSAccessibilityValueChangedNotification);
    }
    for (AXBNode *node in changedTextSelections) NSAccessibilityPostNotification(node, NSAccessibilitySelectedTextChangedNotification);
    // When one refresh replaces the focused node (a field becoming editable on a host
    // mode change), the destroyed element may be under the VoiceOver cursor. A bare
    // layout change then sends VoiceOver to an ancestor, which ignores the focus change.
    // Name the newly focused element in the layout change, and announce focus after it.
    if (structureChanged) {
        if (focusChanged) NSAccessibilityPostNotificationWithUserInfo(window, NSAccessibilityLayoutChangedNotification, @{NSAccessibilityUIElementsKey: @[focused]});
        else NSAccessibilityPostNotification(window, NSAccessibilityLayoutChangedNotification);
    }
    if (focusChanged) NSAccessibilityPostNotification(focused, NSAccessibilityFocusedUIElementChangedNotification);
    NSDictionary *feedback = self.actionFeedback;
    if (([feedback[@"role"] isEqual:@"tab"] && focusChanged) ||
        (feedback[@"deadline"] && Now() >= [feedback[@"deadline"] doubleValue])) {
        self.actionFeedback = nil; feedback = nil;
    }
    NSDictionary *activity = self.session.activity;
    if (self.popupRequest && (![activity[@"busy"] boolValue] || ![activity[@"id"] isEqual:self.popupRequest[@"id"]])) self.popupRequest = nil;
    if (self.adoptedMenu && ![self.adoptedMenu.accessibilityParent isAccessibilityElement]) [self restorePopupMenu];
    NSDictionary *result = activity[@"result"];
    BOOL sameCellReveal = feedback[@"control"] && AXBGridRevealMatchesElement(feedback[@"control"], activity);
    if (feedback[@"control"] && [activity[@"busy"] boolValue] &&
        ![feedback[@"id"] isEqual:activity[@"id"]] && !sameCellReveal) {
        self.actionFeedback = nil; feedback = nil;
    }
    if (feedback[@"control"] && [feedback[@"id"] isEqual:result[@"id"]] &&
        [result[@"status"] isEqual:@"completed"] && !feedback[@"result"]) {
        // VoiceOver can reveal the same cell again while its changed value page
        // arrives. Retain the exact completed receipt across that harmless
        // request, but cancel for any other action and keep the bounded wait.
        NSMutableDictionary *confirmed = [feedback mutableCopy];
        confirmed[@"result"] = result;
        confirmed[@"deadline"] = @(Now()+2);
        self.actionFeedback = confirmed; feedback = confirmed;
    }
    if (feedback[@"result"]) result = feedback[@"result"];
    if (feedback && [feedback[@"id"] isEqual:result[@"id"]]) {
        self.actionFeedback = nil; // A receipt replay must never repeat speech.
        if ((![activity[@"busy"] boolValue] || sameCellReveal) && [result[@"status"] isEqual:@"completed"] && NSApp.isActive && self.window.isKeyWindow && [self canAct]) {
            id<NSAccessibility> control = feedback[@"control"];
            if (control) {
                // A native click can complete before its value page arrives.
                // Disclosure also needs receipt-backed feedback when VoiceOver
                // ignores the stationary triangle's value notification.
                BOOL disclosure = [feedback[@"role"] isEqual:NSAccessibilityDisclosureTriangleRole];
                BOOL matchingDisclosure = disclosure && [[control accessibilityRole] isEqual:NSAccessibilityDisclosureTriangleRole] &&
                    [control isAccessibilityEnabled] && [[control accessibilityLabel] isEqual:feedback[@"label"]];
                if ([control isAccessibilityElement] && (matchingDisclosure ||
                    (!disclosure && [[control accessibilityRole] isEqual:NSAccessibilityCheckBoxRole]))) {
                    NSNumber *value = [control accessibilityValue];
                    if ([value isKindOfClass:NSNumber.class] && [value isEqual:feedback[@"value"]]) {
                        NSNumber *deadline = feedback[@"deadline"] ?: @(Now()+2);
                        if (Now() < deadline.doubleValue) {
                            NSMutableDictionary *waiting = [feedback mutableCopy]; waiting[@"deadline"] = deadline;
                            self.actionFeedback = waiting;
                        }
                    } else if ([value isKindOfClass:NSNumber.class]) {
                        NSString *key = disclosure ? (value.boolValue ? @"expanded" : @"collapsed") :
                            value.integerValue == 2 ? @"mixed" : value.boolValue ? @"checked" : @"unchecked";
                        NSString *state = [[NSBundle bundleForClass:AXBNode.class] localizedStringForKey:key value:key table:@"AccessibilityBridge"];
                        NSAccessibilityPostNotificationWithUserInfo(window, NSAccessibilityAnnouncementRequestedNotification,
                            @{NSAccessibilityAnnouncementKey: [NSString stringWithFormat:@"%@: %@", [control accessibilityLabel] ?: @"", state],
                              NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
                    }
                }
            } else for (AXBNode *node in self.nodes) {
                if (![node.data[@"id"] isEqual:feedback[@"node"]] || ![node.data[@"role"] isEqual:feedback[@"role"]] ||
                    ![node.data[@"label"] isEqual:feedback[@"label"]] ||
                    !node.isAccessibilityElement || !node.isAccessibilityEnabled || ([feedback[@"role"] isEqual:@"checkbox"] && node.isAccessibilityFocused) ||
                    ([feedback[@"role"] isEqual:@"tab"] && focusChanged)) continue;
                if ([node.data[@"value"] isEqual:feedback[@"value"]]) {
                    if ([feedback[@"role"] isEqual:@"tab"] && ![node.data[@"value"] boolValue]) {
                        // Native dispatch can be acknowledged before the form
                        // process applies selection. Keep this exact request
                        // briefly; a new action or real focus transfer cancels it.
                        NSNumber *deadline = feedback[@"deadline"] ?: @(Now()+2);
                        if (Now() < deadline.doubleValue) {
                            NSMutableDictionary *waiting = [feedback mutableCopy]; waiting[@"deadline"] = deadline;
                            self.actionFeedback = waiting;
                        }
                    }
                    continue;
                }
                if ([feedback[@"role"] isEqual:@"tab"] && ![node.data[@"value"] boolValue]) continue;
                NSString *state = node.accessibilityValueDescription ?: [node.accessibilityValue description];
                if ([feedback[@"role"] isEqual:@"checkbox"]) {
                    NSBundle *bundle = [NSBundle bundleForClass:AXBNode.class];
                    NSString *key = [node.data[@"value"] integerValue] == 2 ? @"mixed" : [node.data[@"value"] boolValue] ? @"checked" : @"unchecked";
                    state = [bundle localizedStringForKey:key value:key table:@"AccessibilityBridge"];
                } else if ([feedback[@"role"] isEqual:@"tab"]) {
                    state = [[NSBundle bundleForClass:AXBNode.class] localizedStringForKey:@"selected" value:@"selected" table:@"AccessibilityBridge"];
                }
                NSString *announcement = [NSString stringWithFormat:@"%@: %@", node.accessibilityLabel, state];
                NSAccessibilityPostNotificationWithUserInfo(window, NSAccessibilityAnnouncementRequestedNotification,
                    @{NSAccessibilityAnnouncementKey: announcement, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
            }
        }
    } else if (feedback && [activity[@"busy"] boolValue] && ![feedback[@"id"] isEqual:activity[@"id"]]) self.actionFeedback = nil;
}
- (void)invalidate {
    if (!self.live) return;
    self.live = NO;
    [self refreshComboPopup];
    [self restoreNativeFocus];
    [self restorePopupMenu];
    self.popupRequest = nil;
    self.pictureChoice = nil;
    [self.choiceMenu cancelTracking];
    self.choiceMenu = nil;
    [self.nativeRoot restore];
    [self.session invalidate];
    for (AXBNode *node in self.nodes) [node invalidate];
    if (self.drawnOverlay) {
        AXBDrawnTextSetObserver([@"bridge/" stringByAppendingString:self.session.identifier ?: @""], nil, nil);
        [(AXBInternalFormOverlay *)self.drawnOverlay releaseFocus];
        for (AXBInternalFormElement *element in [(AXBInternalFormOverlay *)self.drawnOverlay elements].allValues)
            NSAccessibilityPostNotification(element, NSAccessibilityUIElementDestroyedNotification);
        self.drawnOverlay = nil;
    }
    NSAccessibilityPostNotification(self.element, NSAccessibilityUIElementDestroyedNotification);
    NSWindow *window = self.liveWindow;
    [self removeFromSuperview];
    for (id observer in self.focusObservers) [NSNotificationCenter.defaultCenter removeObserver:observer];
    self.focusObservers = nil;
    self.nodes = @[];
    self.publishedSnapshot = nil;
    self.actionFeedback = nil;
    self.comboOwner = nil; self.comboList = nil;
    AXBLayoutForget(window);
    if (window) NSAccessibilityPostNotification(window, NSAccessibilityLayoutChangedNotification);
}
- (void)dealloc {
    for (id observer in _focusObservers) [NSNotificationCenter.defaultCenter removeObserver:observer];
}
@end

static void ScheduleRefresh(AXBSession *session, void *nativeWindow) {
    @synchronized(registryLock) {
        if ([refreshPending containsObject:session.identifier]) return;
        [refreshPending addObject:session.identifier];
    }
    AXBRunOnMain(^{
        @synchronized(registryLock) { [refreshPending removeObject:session.identifier]; }
        if (!session.active) return;
        if (!views) views = [NSMutableDictionary new];
        AXBWindowView *view = views[session.identifier];
        if (!view) {
            NSWindow *window = nil;
            // An opaque SDK handle is never dereferenced. Only identity matches
            // against AppKit's live window list can authorize attachment.
            for (NSWindow *candidate in NSApp.windows) if ((__bridge void *)candidate == nativeWindow) { window = AXBLive(candidate); break; }
            NSString *error = window.contentView ? nil : @"SDK handle does not match a live native window";
            for (AXBWindowView *existing in views.allValues) if (existing.attachedWindow == window) error = @"window already has another session";
            if (error) {
                // A window may close before this queued attachment runs.
                // Retire its allocation instead of retaining a dead binding.
                AXBDetach(session.identifier);
                return;
            }
            view = [[AXBWindowView alloc] initWithFrame:window.contentView.bounds];
            view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            view.session = session;
            view.element = [AXBWindowElement new];
            view.element.owner = view;
            view.element.identifier = AXBRootIdentifier(session.snapshot);
            view.live = YES;
            view.attachedWindow = window;
            AXBLayoutObserve(window);
            [window.contentView addSubview:view];
            views[session.identifier] = view;
            __weak AXBWindowView *weakView = view;
            view.focusObservers = @[
                [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidUpdateNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
                    if (notification.object == weakView.window) [weakView refreshNativeRoot];
                    [weakView refreshComboPopup];
                }],
                [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResignKeyNotification object:window queue:nil usingBlock:^(NSNotification *notification) {
                    (void)notification; [weakView restoreNativeFocus]; [weakView restorePopupMenu]; weakView.popupRequest = nil;
                }],
                [NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
                    if (!weakView.window.isKeyWindow || [weakView choosePictureCell:notification.object]) return;
                    [weakView adoptPopupMenu:notification.object];
                    [weakView restoreNativeFocus];
                    id menu = notification.object;
                    if ([menu respondsToSelector:@selector(accessibilityRole)] && [[menu accessibilityRole] isEqual:NSAccessibilityMenuRole]) {
                        weakView.menuFocus = menu;
                        NSApp.accessibilityApplicationFocusedUIElement = menu;
                        NSAccessibilityPostNotification(menu, NSAccessibilityFocusedUIElementChangedNotification);
                    }
                }],
                [NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidEndTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
                    if (weakView.menuFocus == notification.object) [weakView restoreNativeFocus];
                    if (weakView.adoptedMenu == notification.object) {
                        [weakView.session noteMenuEndedAt:Now()];
                        [weakView restorePopupMenu];
                    }
                }]];
            @synchronized(registryLock) { bindings[session.identifier][@"state"] = @"attached"; }
        }
        AXBWithoutClientReads(^{ [view refresh]; });
    });
}

// 4D can release a window that never said it would close. Its session would count towards the limit
// for good, and refuse the next window allocated at the same address.
void AXBDetachWithoutWindow(void) {
    if (!NSThread.isMainThread) return;
    for (NSString *identifier in views.allKeys) if (!views[identifier].attachedWindow) AXBDetach(identifier);
}

BOOL AXBWindowHasSession(void *nativeWindow) {
    Init();
    @synchronized(registryLock) {
        for (NSDictionary *binding in bindings.allValues) if ([binding[@"native"] pointerValue] == nativeWindow) return YES;
    }
    return NO;
}

BOOL AXBWindowIDHasSession(NSInteger windowID) {
    Init();
    if (windowID <= 0) return NO;
    @synchronized(registryLock) {
        for (AXBSession *session in sessions.allValues) if (session.windowID == windowID) return YES;
    }
    return NO;
}

BOOL AXBIsStopped(void) {
    Init();
    @synchronized(registryLock) {
        return stopped;
    }
}

NSString *AXBOpen(NSInteger windowID, NSInteger processID, void *nativeWindow) {
    Init();
    if (windowID <= 0 || processID <= 0 || !nativeWindow)
        return JSON(@{@"ok": @NO, @"error": @"invalid window or process"});
    AXBSession *session;
    @synchronized(registryLock) {
        if (stopped) return JSON(@{@"ok": @NO, @"error": @"plugin stopped"});
        NSString *refused = sessions.count >= 64 ? @"too many active sessions" : nil;
        for (NSDictionary *binding in bindings.allValues)
            if ([binding[@"native"] pointerValue] == nativeWindow) refused = @"window already has another session";
        if (refused) {
            AXBRunOnMain(^{ AXBDetachWithoutWindow(); }); // The next attempt may find room.
            return JSON(@{@"ok": @NO, @"error": refused});
        }
        // Only this allocator creates identities. Exchange never creates a
        // session, so forgetting a closed identity cannot make a replay valid.
        NSString *identifier = NSUUID.UUID.UUIDString;
        session = [[AXBSession alloc] initWithIdentifier:identifier windowID:windowID];
        sessions[identifier] = session;
        bindings[identifier] = [@{@"process": @(processID), @"native": [NSValue valueWithPointer:nativeWindow], @"state": @"pending"} mutableCopy];
        // Register before returning, not during queued AppKit attachment: an
        // On Load handler can close its window before the first snapshot.
        // NotificationCenter is thread-safe. Only compare the opaque SDK
        // address with the actual notification object; never message it.
        bindings[identifier][@"closeObserver"] = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
            if ((__bridge void *)notification.object == nativeWindow) AXBDetach(identifier);
        }];
    }
    // Observe window closure even when initialization never publishes a tree.
    ScheduleRefresh(session, nativeWindow);
    return JSON(@{@"ok": @YES, @"session": session.identifier});
}

NSString *AXBExchange(NSInteger windowID, NSInteger processID, void *nativeWindow, NSString *sessionID, NSString *json) {
    Init();
    NSString *compactID = [sessionID stringByReplacingOccurrencesOfString:@"-" withString:@""];
    NSCharacterSet *invalidID = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    if (windowID <= 0 || processID <= 0 || !nativeWindow || compactID.length != 32 || [compactID rangeOfCharacterFromSet:invalidID].location != NSNotFound || json.length > AXBLimits::payload)
        return JSON(@{@"ok": @NO, @"error": @"invalid window, session, or payload size"});
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    // A character cut in half, as Substring through an emoji leaves, must not cost the window.
    if (!data) data = [AXBRepairUnicode(json) dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return JSON(@{@"ok": @NO, @"error": @"payload contains invalid Unicode"});
    if (data.length > AXBLimits::payload) return JSON(@{@"ok": @NO, @"error": @"payload too large"});
    // Parsed here, immutable, and validated once: the session neither validates nor copies it again.
    id envelope = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSUInteger repairs = 0;
    envelope = AXBRepairEnvelope(envelope, &repairs);
    envelope = AXBExpandGridRows(envelope);
    // A description that found its form unchanged, or changed in a few nodes, sends only those.
    BOOL brief = AXBEnvelopeIsBrief(envelope);
    NSString *error = brief ? nil : AXBValidateEnvelope(envelope);
    if (error) return JSON(@{@"ok": @NO, @"error": error});
    AXBSession *session;
    @synchronized(registryLock) {
        if (stopped) return JSON(@{@"ok": @NO, @"error": @"plugin stopped"});
        session = sessions[sessionID];
        if (!session) return JSON(@{@"ok": @NO, @"error": @"unknown or closed session"});
        if (session.windowID != windowID || [bindings[sessionID][@"process"] integerValue] != processID || [bindings[sessionID][@"native"] pointerValue] != nativeWindow)
            return JSON(@{@"ok": @NO, @"error": @"session window or process mismatch"});
        if (bindings[sessionID][@"error"]) return JSON(@{@"ok": @NO, @"error": bindings[sessionID][@"error"]});
    }
    if (brief) {
        envelope = AXBExpandEnvelope(envelope, session.snapshot, &error);
        if (!envelope) return JSON(@{@"ok": @NO, @"error": error});
    }
    NSMutableDictionary *response = [[session exchangeParsed:envelope now:Now()] mutableCopy];
    if (repairs) response[@"repairs"] = @(repairs);
    @synchronized(registryLock) { response[@"binding"] = bindings[sessionID][@"state"] ?: @"closed"; }
    if ([response[@"ok"] boolValue]) {
        ScheduleRefresh(session, nativeWindow);
        NSDictionary *controlInput = response[@"controlInput"];
        [response removeObjectForKey:@"controlInput"];
        if (controlInput) AXBDeliverOnMain(^{
            BOOL accepted = NO;
            @try {
                AXBWindowView *view = views[session.identifier];
                NSDictionary *data = [session controlInputNode:controlInput];
                if (!data || ![view canAct] || !NSApp.isActive || !view.window.isKeyWindow) return;
                AXBNode *node = nil;
                for (AXBNode *candidate in view.nodes) if ([candidate.data[@"id"] isEqual:data[@"id"]]) { node = candidate; break; }
                if (!node || !node.isAccessibilityElement || !node.isAccessibilityEnabled) return;
                NSArray *frame = data[@"frame"];
                NSRect rect = NSMakeRect([frame[0] doubleValue], [frame[1] doubleValue], [frame[2] doubleValue], [frame[3] doubleValue]);
                // 4D draws the stepper's native-sized arrows at the leading edge.
                // Stay inside each half even when the form rectangle is larger.
                CGFloat direction = [data[@"operation"] isEqual:@"increment"] ? -1 : 1;
                NSPoint local = NSMakePoint(NSMinX(rect)+MIN(6, NSWidth(rect)/2), NSMidY(rect)+direction*MIN(4, NSHeight(rect)/4));
                id target = node;
                if ([@[@"gridPress", @"gridHeaderPress", @"gridSelect"] containsObject:data[@"operation"]]) {
                    if (![node isKindOfClass:AXBGridNode.class]) return;
                    target = [data[@"operation"] isEqual:@"gridHeaderPress"] ? [(AXBGridNode *)node headerForColumn:data[@"target"][@"column"]] :
                        [(AXBGridNode *)node controlForRow:data[@"target"][@"row"] column:data[@"target"][@"column"]];
                    if (![target isAccessibilityElement] || ![target isAccessibilityEnabled]) return;
                    local = NSMakePoint([controlInput[@"point"][0] doubleValue], [controlInput[@"point"][1] doubleValue]);
                }
                BOOL button = ([data[@"operation"] isEqual:@"press"] && [@[@"button", @"tab"] containsObject:data[@"role"]]) ||
                    ([data[@"operation"] isEqual:@"showMenu"] && [data[@"role"] isEqual:@"button"]);
                BOOL choose = [data[@"operation"] isEqual:@"choose"];
                if (button || choose) local = NSMakePoint([controlInput[@"point"][0] doubleValue], [controlInput[@"point"][1] doubleValue]);
                NSPoint point = [view convertPoint:local toView:nil];
                NSPoint screen = [view.window convertPointToScreen:point];
                if (!NSPointInRect(screen, [target accessibilityFrame]) || DeepestFormHit(view, screen) != target) return;
                NSView *content = view.window.contentView;
                NSPoint physicalPoint = [content.superview convertPoint:point fromView:nil];
                NSView *physical = [content hitTest:physicalPoint];
                if (!physical || ![physical isDescendantOf:view.superview]) return;
                // A native control or web view over the drawing canvas owns
                // this point. Never redirect its mouse input to a virtual node.
                for (NSView *ancestor = physical; ancestor && ancestor != content; ancestor = ancestor.superview)
                    if (ancestor != view.rootContainer && IsNativeControl(ancestor)) return;
                if (view.popupRequest[@"element"] == target && [view.popupRequest[@"id"] isEqual:controlInput[@"action"]])
                    view.popupRequest = @{@"element": target, @"id": controlInput[@"action"], @"nativeInput": @YES};
                NSEventModifierFlags flags = [data[@"toggleSelection"] boolValue] ? NSEventModifierFlagCommand : 0;
                NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:flags timestamp:Now()
                    windowNumber:view.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
                NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:point modifierFlags:flags timestamp:Now()
                    windowNumber:view.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:0];
                if (choose) {
                    // 4D runs its palette menu inside mouse-down; the menu
                    // receives no release, and the plugin chooses the cell.
                    view.pictureChoice = @{@"id": controlInput[@"action"], @"choice": controlInput[@"choice"], @"deadline": @(Now() + 2)};
                    [session finishControlInput:controlInput accepted:YES];
                    [NSApp sendEvent:down];
                    [NSApp postEvent:up atStart:NO];
                    accepted = YES;
                    return;
                }
                // Mouse-down may enter AppKit's tracking loop. Queue its matching
                // release first, then synchronously dispatch to this exact window.
                // This keeps the control's normal focus behavior and On Clicked handler.
                [NSApp postEvent:up atStart:YES];
                // A button can enter a modal loop or retire its route before
                // sendEvent returns. Acknowledge verified dispatch, not its
                // business result, before entering that normal event path.
                if (button) [session finishControlInput:controlInput accepted:YES];
                [NSApp sendEvent:down];
                accepted = YES;
            } @catch (NSException *exception) {
                // An exception must not unwind through the main queue, which would end 4D. The
                // input counts as not delivered.
                (void)exception;
            } @finally {
                [session finishControlInput:controlInput accepted:accepted];
            }
        });
        NSDictionary *input = response[@"editorInput"];
        [response removeObjectForKey:@"editorInput"];
        if (input) AXBDeliverOnMain(^{
            BOOL accepted = NO;
            @try {
                AXBWindowView *view = views[session.identifier];
                if (![session canPostEditorInput:input] || ![view canAct] || !NSApp.isActive || !view.window.isKeyWindow ||
                    ![view.window.firstResponder conformsToProtocol:@protocol(NSTextInputClient)]) return;
                if ([input[@"mode"] isEqual:@"insert"]) {
                    NSDictionary *node = [session editorInputNode:input];
                    if (!node) return;
                    id<NSTextInputClient> client = (id<NSTextInputClient>)view.window.firstResponder;
                    NSArray *selection = input[@"selection"], *frame = node[@"frame"];
                    NSRange range = NSMakeRange([selection[0] unsignedIntegerValue], [selection[1] unsignedIntegerValue]);
                    if (!NSEqualRanges(client.selectedRange, range) || client.hasMarkedText) return;
                    // 4D shares its native input view between controls. Verify its
                    // actual caret still lies inside the requested field before
                    // inserting a long value through the normal input-method path.
                    NSRange actual = NSMakeRange(NSNotFound, 0);
                    NSRect screen = [client firstRectForCharacterRange:NSMakeRange(range.location, 0) actualRange:&actual];
                    NSRect caret = [view.window.contentView convertRect:[view.window convertRectFromScreen:screen] fromView:nil];
                    if (!view.window.contentView.isFlipped) caret.origin.y = NSMaxY(view.window.contentView.bounds) - NSMaxY(caret);
                    NSRect field = NSMakeRect([frame[0] doubleValue], [frame[1] doubleValue], [frame[2] doubleValue], [frame[3] doubleValue]);
                    if (caret.size.height <= 0 || !NSIntersectsRect(NSInsetRect(caret, -1, 0), field)) return;
                    [client insertText:input[@"text"] replacementRange:NSMakeRange(NSNotFound, 0)];
                    accepted = YES;
                    return;
                }
                // A UTF-16 pair must enter as one keyboard event. Separate POST KEY
                // calls let 4D expose an unmatched surrogate between the two events.
                for (NSNumber *type in @[@(NSEventTypeKeyDown), @(NSEventTypeKeyUp)]) {
                    NSEvent *event = [NSEvent keyEventWithType:(NSEventType)type.unsignedIntegerValue location:NSZeroPoint modifierFlags:0
                        timestamp:Now() windowNumber:view.window.windowNumber context:nil characters:input[@"text"]
                        charactersIgnoringModifiers:input[@"text"] isARepeat:NO keyCode:0];
                    // 4D reads the underlying Quartz keyboard payload. Populate it
                    // too, so its editor receives the text rather than key code 0.
                    CGEventRef source = event.CGEvent, keyboard = source ? CGEventCreateCopy(source) : NULL;
                    if (!keyboard) return;
                    UniChar characters[2];
                    [input[@"text"] getCharacters:characters range:NSMakeRange(0, 2)];
                    CGEventKeyboardSetUnicodeString(keyboard, 2, characters);
                    // Complete native delivery before acknowledging this input.
                    // A posted event can still be queued when 4D polls again.
                    [NSApp sendEvent:[NSEvent eventWithCGEvent:keyboard]];
                    CFRelease(keyboard);
                }
                accepted = YES;
            } @catch (NSException *exception) {
                // An exception must not unwind through the main queue, which would end 4D. The
                // input counts as not delivered.
                (void)exception;
            } @finally {
                [session finishEditorInput:input accepted:accepted];
            }
        });
    }
    return JSON(response);
}

BOOL AXBRefreshDue(NSString *sessionID) {
    Init();
    AXBSession *session;
    @synchronized(registryLock) { session = sessions[sessionID]; }
    if (!session) return YES;
    AXBChanges changes = AXBCurrentChanges();
    return [session claimRefreshWithSignificant:changes.significant minor:changes.minor changedAt:changes.changedAt
                                    settleUntil:changes.settleUntil drawingObserved:AXBDrawnTextAvailable() now:Now()];
}

NSString *AXBTakeChanges(NSString *sessionID) {
    Init();
    AXBSession *session;
    @synchronized(registryLock) { session = sessions[sessionID]; }
    if (!session) return JSON(@{@"whole": @YES});
    @synchronized(session) {
        uint64_t latest = 0, structure = AXBStructureGeneration();
        NSArray *names = AXBObjectsChangedSince(session.takenChanges, 256, &latest);
        BOOL whole = !session.takenChanges || structure != session.takenStructure || !names || !AXBDrawnTextAvailable();
        BOOL verify = session.verificationDue;
        // Quiet: no change since the host last asked, nor input whose effects may still follow. Such
        // a description only carries on the last one, as when it sends the rows a grid asked for.
        BOOL quiet = session.takenChanges && latest == session.takenChanges && AXBCurrentChanges().settleUntil <= session.takenAt;
        session.takenAt = Now();
        session.takenChanges = latest;
        session.takenStructure = structure;
        session.verificationDue = NO;
        // `asked`: a client wants grid values that may be outdated. `observed`: whether 4D's
        // drawing reports changes; without it, a host cannot tell an unchanged list from its names.
        BOOL asked = [session admitClientGridRequests], observed = AXBDrawnTextAvailable();
        if (whole) return JSON(@{@"whole": @YES, @"asked": @(asked), @"observed": @(observed)});
        // The backstop: a host that checks its objects a few at a time does so with the changed
        // names; an earlier host describes the whole form.
        return JSON(verify ? @{@"whole": @YES, @"verify": @YES, @"asked": @(asked), @"observed": @YES, @"quiet": @NO, @"names": names}
                           : @{@"whole": @NO, @"asked": @(asked), @"observed": @YES, @"quiet": @(quiet && !asked), @"names": names});
    }
}

void AXBDetach(NSString *sessionID, NSInteger processID) {
    Init();
    @synchronized(registryLock) {
        if (processID && [bindings[sessionID][@"process"] integerValue] != processID) return;
        id observer = bindings[sessionID][@"closeObserver"];
        if (observer) [NSNotificationCenter.defaultCenter removeObserver:observer];
        [sessions[sessionID] invalidate]; [sessions removeObjectForKey:sessionID]; [bindings removeObjectForKey:sessionID];
    }
    dispatch_block_t cleanup = ^{ [views[sessionID] invalidate]; [views removeObjectForKey:sessionID]; };
    if (NSThread.isMainThread) cleanup(); else AXBRunOnMain(cleanup);
}

// 4D shows each help tip in a new borderless window: level 16, ignoring the
// mouse, never key or main, whose content view is the tip's text field. AppKit
// publishes it as an untitled window, so VoiceOver announces a new window for
// every tip under the pointer it moves. The bridge already publishes the tip as
// the control's help, so the tip window leaves the accessibility tree.
BOOL AXBIsHelpTipWindow(NSWindow *window) {
    return window.level == 16 && window.ignoresMouseEvents && !window.canBecomeKeyWindow && !window.canBecomeMainWindow &&
        window.styleMask == NSWindowStyleMaskBorderless && [window.contentView isKindOfClass:NSTextField.class];
}
static id helpTipObserver;
static void QuietHelpTips(void) {
    if (helpTipObserver) return;
    helpTipObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidUpdateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        NSWindow *window = AXBLive(note.object);
        if (![window isKindOfClass:NSWindow.class] || !AXBIsHelpTipWindow(window) || !window.isAccessibilityElement) return;
        // Hiding only the window would promote its text field in its place.
        NSTextField *field = (NSTextField *)window.contentView;
        field.accessibilityElement = NO;
        field.cell.accessibilityElement = NO;
        window.accessibilityElement = NO;
    }];
}

// Counts database openings, so that cleanup left over from a closed one spares the next.
static std::atomic<NSUInteger> opening{0};

void AXBInitialize(void) {
    Init();
    // Off: no hooks or observers at all; the application runs as without the plugin.
    if (AXBActivationIsOff()) {
        AXBActivationInitialize();
        @synchronized(registryLock) { stopped = NO; }
        return;
    }
    ++opening;
    // Observe 4D's drawing from load, on the 4D versions it was validated on (AXBHooksAllowed).
    // 4D builds each line of text once and draws it again from its cache, so text built before
    // the observation started could never be read: a window open when an assistive technology
    // arrives would stay unreadable.
    AXBLayoutInitialize();
    if (NSThread.isMainThread) QuietHelpTips(); else AXBRunOnMain(^{ QuietHelpTips(); });
    AXBDrawnTextInitialize();
    // Standard 4D messages, Progress component windows and the Query, Quick Report, Order By and
    // formula editors have no application form method to integrate. Install them on activation:
    // at once, on 4D's calling thread, when the process starts active, since a startup method's
    // first message can be drawn inside a modal loop that never drains the main queue; later,
    // in any run-loop mode, with the windows already open.
    AXBWhenActive(^{
        AXBObserveChanges();
        AXBMessagesInitialize();
        AXBProgressInitialize();
        AXBQueryEditorInitialize();
        AXBQuickReportInitialize();
        AXBOrderByEditorInitialize();
        AXBFormulaEditorInitialize();
        for (NSWindow *candidate in NSApp.windows) {
            NSWindow *window = AXBLive(candidate);
            if (!window.isVisible) continue;
            AXBMessagesRefreshWindow(window); AXBProgressRefreshWindow(window); AXBQueryEditorRefreshWindow(window);
            AXBQuickReportRefreshWindow(window); AXBOrderByEditorRefreshWindow(window); AXBFormulaEditorRefreshWindow(window);
        }
    });
    AXBActivationInitialize();
    AXBLightInitialize();
    // 4D can close and reopen a database while this bundle remains loaded.
    // Shutdown has retired old sessions and completed native-view cleanup.
    @synchronized(registryLock) { stopped = NO; }
}

void AXBShutdown(void) {
    Init();
    AXBLightShutdown();
    @synchronized(registryLock) {
        stopped = YES;
        for (AXBSession *s in sessions.allValues) [s invalidate];
        for (NSDictionary *binding in bindings.allValues)
            if (binding[@"closeObserver"]) [NSNotificationCenter.defaultCenter removeObserver:binding[@"closeObserver"]];
        [sessions removeAllObjects]; [bindings removeAllObjects];
    }
    // Now, not in the cleanup: that can run once the next database has added its own.
    AXBActivationForgetPending();
    // Unload must wait until every AppKit object and queued refresh has gone.
    // No monitor is held, and cleanup never calls 4D or waits for the form.
    NSUInteger closing = opening;
    dispatch_block_t cleanup = ^{
        if (closing != opening) {
            // Another database opened while the main thread was busy. Only this one's views go:
            // the hooks, observers and providers serve the open one now.
            for (NSString *identifier in views.allKeys) if (!views[identifier].session.active) {
                [views[identifier] invalidate]; [views removeObjectForKey:identifier];
            }
            return;
        }
        for (AXBWindowView *v in views.allValues) [v invalidate];
        [views removeAllObjects]; AXBLayoutShutdown(); AXBMessagesShutdown(); AXBProgressShutdown(); AXBQueryEditorShutdown(); AXBQuickReportShutdown(); AXBOrderByEditorShutdown(); AXBFormulaEditorShutdown(); AXBGenericFormsShutdown(); AXBStopObservingChanges(); AXBActivationShutdown();
        if (helpTipObserver) [NSNotificationCenter.defaultCenter removeObserver:helpTipObserver];
        helpTipObserver = nil;
    };
    // The main thread can be waiting on 4D, which waits here: never wait for it unboundedly.
    AXBRunOnMainAndWait(cleanup, 2);
}
