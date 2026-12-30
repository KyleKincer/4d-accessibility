#import "DrawnText.h"
#import "Activation.h"
#import "Live.h"
#import <CoreText/CoreText.h>
#import <objc/runtime.h>
#include <atomic>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <os/lock.h>
#include <sys/mman.h>
#include <string.h>
#include <unistd.h>

// Drawing happens on 4D's render threads; every table below is guarded by TableLock.
// Keys are compared by identity. Lines, images and layers are held weakly, so a freed one leaves
// its table; framesetters and frames by address, in small tables (see AddressTable).
static os_unfair_lock TableLock = OS_UNFAIR_LOCK_INIT;
static NSMapTable *LineText, *SetterText, *FrameText, *ImageText, *LayerText;
static NSMutableDictionary<NSValue *, NSMutableArray<NSString *> *> *ContextText;
// Where each recorded text was drawn, in pixels from the bitmap's top left.
static NSMutableDictionary<NSValue *, NSMutableArray<NSValue *> *> *ContextOrigins;
static NSMapTable *ImageOrigins, *LayerOrigins;
// Which recorded texts HIToolbox drew, by index: only callers that ask for themed text see them.
static NSMutableDictionary<NSValue *, NSMutableIndexSet *> *ContextThemed;
// Each themed text's box, by index, in pixels from the bitmap's top left.
static NSMutableDictionary<NSValue *, NSMutableDictionary<NSNumber *, NSValue *> *> *ContextBoxes;
static NSMapTable *ImageThemed, *LayerThemed;
// The tick boxes drawn into each context, in pixels from the bitmap's top left.
static NSMutableDictionary<NSValue *, NSMutableArray<NSDictionary *> *> *ContextTicks;
// Each owner's observed layer names and observer.
static NSMutableDictionary<NSString *, NSDictionary *> *Observers;
static NSSet<NSString *> *ObservedNames;
// Layers redrawn since the observers last ran, while a pass of theirs is scheduled.
static NSHashTable<CALayer *> *RedrawnLayers;
static BOOL ObserversScheduled;
static BOOL Installed, Available;

struct AXBTableGuard {
    AXBTableGuard() { os_unfair_lock_lock(&TableLock); }
    ~AXBTableGuard() { os_unfair_lock_unlock(&TableLock); }
};

typedef CTLineRef (*LineCreateFn)(CFAttributedStringRef);
typedef void (*LineDrawFn)(CTLineRef, CGContextRef);
typedef CTFramesetterRef (*SetterCreateFn)(CFAttributedStringRef);
typedef CTFrameRef (*FrameCreateFn)(CTFramesetterRef, CFRange, CGPathRef, CFDictionaryRef);
typedef void (*FrameDrawFn)(CTFrameRef, CGContextRef);
typedef CGImageRef (*ImageCreateFn)(CGContextRef);
typedef CGContextRef (*ContextCreateFn)(void *, size_t, size_t, size_t, size_t, CGColorSpaceRef, uint32_t);
typedef CGContextRef (*ContextCreateWithDataFn)(void *, size_t, size_t, size_t, size_t, CGColorSpaceRef, uint32_t, CGBitmapContextReleaseDataCallback, void *);
static LineCreateFn OriginalLineCreate;
static LineDrawFn OriginalLineDraw;
static SetterCreateFn OriginalSetterCreate;
static FrameCreateFn OriginalFrameCreate;
static FrameDrawFn OriginalFrameDraw;
static ImageCreateFn OriginalImageCreate;
static ContextCreateFn OriginalContextCreate;
static ContextCreateWithDataFn OriginalContextCreateWithData;

// A context that never becomes an image must not grow the tables without bound.
// A list box draws every visible cell's text into one context.
static const NSUInteger ContextLimit = 512, ContextTextLimit = 4096;

// A framesetter's or frame's text, by its address: a weak reference would keep CoreText's
// framesetters and frames alive. Each is needed only until its frame is made or drawn, and a
// new one at the same address passes through the same call first, so the table stays small.
static NSMapTable *AddressTable(void) {
    return [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsOpaqueMemory | NSPointerFunctionsOpaquePersonality
                                     valueOptions:NSPointerFunctionsStrongMemory capacity:0];
}
static const NSUInteger AddressLimit = 1024;

static NSMapTable *WeakIdentityTable(void) {
    return [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                     valueOptions:NSPointerFunctionsStrongMemory capacity:0];
}

// An immutable copy: 4D may keep mutating the attributed string it drew.
static NSString *TextOf(NSString *text, CFRange range) {
    if (!text) return nil;
    if (range.length > 0 && range.location >= 0 && (NSUInteger)(range.location + range.length) <= text.length)
        return [text substringWithRange:NSMakeRange((NSUInteger)range.location, (NSUInteger)range.length)];
    return [text copy];
}

static NSString *StringOf(CFAttributedStringRef string) {
    return string ? [[(__bridge NSAttributedString *)string string] copy] : nil;
}

static void RecordDraw(CGContextRef context, NSString *text, CGPoint origin, BOOL themed = NO, CGRect box = CGRectNull) {
    if (!context || !text.length) return;
    AXBTableGuard guard;
    NSValue *key = [NSValue valueWithPointer:context];
    NSMutableArray *texts = ContextText[key];
    if (!texts) {
        if (ContextText.count >= ContextLimit) { [ContextText removeAllObjects]; [ContextOrigins removeAllObjects]; [ContextThemed removeAllObjects]; [ContextBoxes removeAllObjects]; }
        texts = ContextText[key] = [NSMutableArray new];
        ContextOrigins[key] = [NSMutableArray new];
    }
    if (texts.count < ContextTextLimit) {
        if (themed) {
            if (!ContextThemed[key]) ContextThemed[key] = [NSMutableIndexSet new];
            [ContextThemed[key] addIndex:texts.count];
            if (!CGRectIsNull(box)) {
                if (!ContextBoxes[key]) ContextBoxes[key] = [NSMutableDictionary new];
                ContextBoxes[key][@(texts.count)] = [NSValue valueWithRect:NSRectFromCGRect(box)];
            }
        }
        [texts addObject:text];
        [ContextOrigins[key] addObject:[NSValue valueWithPoint:NSPointFromCGPoint(origin)]];
    }
}

// A new bitmap context can reuse a freed context's address; it starts with no text.
static void ForgetContext(CGContextRef context) {
    if (!context) return;
    AXBTableGuard guard;
    [ContextText removeObjectForKey:[NSValue valueWithPointer:context]];
    [ContextOrigins removeObjectForKey:[NSValue valueWithPointer:context]];
    [ContextThemed removeObjectForKey:[NSValue valueWithPointer:context]];
    [ContextBoxes removeObjectForKey:[NSValue valueWithPointer:context]];
    [ContextTicks removeObjectForKey:[NSValue valueWithPointer:context]];
}

static CGContextRef ObservedContextCreate(void *data, size_t width, size_t height, size_t bits, size_t row, CGColorSpaceRef space, uint32_t info) {
    CGContextRef context = OriginalContextCreate(data, width, height, bits, row, space, info);
    ForgetContext(context);
    return context;
}

static CGContextRef ObservedContextCreateWithData(void *data, size_t width, size_t height, size_t bits, size_t row, CGColorSpaceRef space, uint32_t info,
                                                  CGBitmapContextReleaseDataCallback callback, void *callbackInfo) {
    CGContextRef context = OriginalContextCreateWithData(data, width, height, bits, row, space, info, callback, callbackInfo);
    ForgetContext(context);
    return context;
}

// A point in the context's user space, in pixels from the top left of its bitmap. A
// bitmap context's device space can run either way; its base transform says which.
static CGPoint TopLeftPixel(CGContextRef context, CGPoint point) {
    CGPoint device = CGContextConvertPointToDeviceSpace(context, point);
    CGAffineTransform base = CGAffineTransformConcat(CGAffineTransformInvert(CGContextGetCTM(context)), CGContextGetUserSpaceToDeviceSpaceTransform(context));
    size_t height = CGBitmapContextGetHeight(context);
    return base.d < 0 || !height ? device : CGPointMake(device.x, (CGFloat)height - device.y);
}

static CTLineRef ObservedLineCreate(CFAttributedStringRef string) {
    CTLineRef line = OriginalLineCreate(string);
    NSString *text = StringOf(string);
    if (line && text) { AXBTableGuard guard; [LineText setObject:text forKey:(__bridge id)line]; }
    return line;
}

static void ObservedLineDraw(CTLineRef line, CGContextRef context) {
    NSString *text = nil;
    if (line) { AXBTableGuard guard; text = [LineText objectForKey:(__bridge id)line]; }
    // A line is drawn at the context's text position: its baseline origin.
    RecordDraw(context, text, text && context ? TopLeftPixel(context, CGContextGetTextPosition(context)) : CGPointZero);
    OriginalLineDraw(line, context);
}

static CTFramesetterRef ObservedSetterCreate(CFAttributedStringRef string) {
    CTFramesetterRef setter = OriginalSetterCreate(string);
    NSString *text = StringOf(string);
    if (setter && text) {
        AXBTableGuard guard;
        if (SetterText.count >= AddressLimit) [SetterText removeAllObjects];
        [SetterText setObject:text forKey:(__bridge id)setter];
    }
    return setter;
}

static CTFrameRef ObservedFrameCreate(CTFramesetterRef setter, CFRange range, CGPathRef path, CFDictionaryRef attributes) {
    CTFrameRef frame = OriginalFrameCreate(setter, range, path, attributes);
    NSString *string = nil;
    if (setter) { AXBTableGuard guard; string = [SetterText objectForKey:(__bridge id)setter]; }
    if (frame && string) {
        CFRange visible = CTFrameGetVisibleStringRange(frame);
        NSString *text = TextOf(string, visible.length ? visible : range);
        if (text) {
            AXBTableGuard guard;
            if (FrameText.count >= AddressLimit) [FrameText removeAllObjects];
            [FrameText setObject:text forKey:(__bridge id)frame];
        }
    }
    return frame;
}

static void ObservedFrameDraw(CTFrameRef frame, CGContextRef context) {
    NSString *text = nil;
    if (frame) { AXBTableGuard guard; text = [FrameText objectForKey:(__bridge id)frame]; }
    // A frame's text starts at its first line's origin, relative to its path.
    CGPoint origin = CGPointMake(NAN, NAN);
    if (text && context && CFArrayGetCount(CTFrameGetLines(frame)) > 0) {
        CGPoint first;
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 1), &first);
        CGRect box = CGPathGetBoundingBox(CTFrameGetPath(frame));
        origin = TopLeftPixel(context, CGPointMake(CGRectGetMinX(box) + first.x, CGRectGetMinY(box) + first.y));
    }
    RecordDraw(context, text, origin);
    OriginalFrameDraw(frame, context);
}

// 4D and its GUI framework draw themed text, such as list box column titles, tab labels and
// buttons' titles, with HIToolbox. Its box is the text's bounds; a title wrapped over two lines
// reads as one.
typedef OSStatus (*ThemeTextFn)(CFTypeRef, const CGRect *, void *, CGContextRef, uint32_t);
static ThemeTextFn OriginalThemeText;

static OSStatus ObservedThemeText(CFTypeRef string, const CGRect *bounds, void *info, CGContextRef context, uint32_t orientation) {
    NSString *text = nil;
    if (string && CFGetTypeID(string) == CFStringGetTypeID()) text = [(__bridge NSString *)string copy];
    else if (string && CFGetTypeID(string) == CFAttributedStringGetTypeID()) text = StringOf((CFAttributedStringRef)string);
    if (text.length && bounds && context) {
        static NSPredicate *const NotEmpty = [NSPredicate predicateWithFormat:@"length > 0"];
        NSArray *words = [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        text = [[words filteredArrayUsingPredicate:NotEmpty] componentsJoinedByString:@" "];
        CGPoint corner = TopLeftPixel(context, bounds->origin), opposite = TopLeftPixel(context, CGPointMake(CGRectGetMaxX(*bounds), CGRectGetMaxY(*bounds)));
        CGRect box = CGRectStandardize(CGRectMake(corner.x, corner.y, opposite.x - corner.x, opposite.y - corner.y));
        RecordDraw(context, text, TopLeftPixel(context, CGPointMake(CGRectGetMinX(*bounds), CGRectGetMidY(*bounds))), YES, box);
    }
    return OriginalThemeText(string, bounds, info, context, orientation);
}

// 4D's GUI framework draws a list box's tick boxes with AppKit's button cell, which holds the state.
static BOOL HostCalls(const void *address) {
    // The few places that draw buttons repeat: the last one is remembered.
    static std::atomic<const void *> last{nullptr};
    if (last == address) return YES;
    static const char *host;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ host = strdup([NSBundle.mainBundle.bundlePath stringByAppendingString:@"/"].fileSystemRepresentation); });
    Dl_info image = {};
    if (!dladdr(address, &image) || !image.dli_fname || strncmp(image.dli_fname, host, strlen(host))) return NO;
    last = address;
    return YES;
}

static void RecordTick(NSButtonCell *cell, NSRect frame, CGContextRef context) {
    // A bordered cell is a push button.
    if (!context || cell.bordered || cell.class != NSButtonCell.class) return;
    CGPoint corner = TopLeftPixel(context, frame.origin), opposite = TopLeftPixel(context, CGPointMake(NSMaxX(frame), NSMaxY(frame)));
    NSRect box = NSRectFromCGRect(CGRectStandardize(CGRectMake(corner.x, corner.y, opposite.x - corner.x, opposite.y - corner.y)));
    NSInteger state = cell.state;
    NSDictionary *tick = @{@"area": [NSValue valueWithRect:box], @"state": state == NSControlStateValueMixed ? @2 : state == NSControlStateValueOn ? @1 : @0, @"enabled": @(cell.enabled)};
    AXBTableGuard guard;
    NSValue *key = [NSValue valueWithPointer:context];
    if (!ContextTicks) ContextTicks = [NSMutableDictionary new];
    if (!ContextTicks[key]) {
        if (ContextTicks.count >= ContextLimit) [ContextTicks removeAllObjects];
        ContextTicks[key] = [NSMutableArray new];
    }
    if (ContextTicks[key].count < ContextTextLimit) [ContextTicks[key] addObject:tick];
}

static void ObserveTicks(void) {
    Method method = class_getInstanceMethod(NSButtonCell.class, @selector(drawWithFrame:inView:));
    if (!method) return;
    IMP original = method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^(NSButtonCell *cell, NSRect frame, NSView *view) {
        if (HostCalls(__builtin_return_address(0))) RecordTick(cell, frame, NSGraphicsContext.currentContext.CGContext);
        ((void (*)(id, SEL, NSRect, NSView *))original)(cell, @selector(drawWithFrame:inView:), frame, view);
    }));
}

static CGImageRef ObservedImageCreate(CGContextRef context) {
    CGImageRef image = OriginalImageCreate(context);
    if (context) {
        AXBTableGuard guard;
        NSValue *key = [NSValue valueWithPointer:context];
        NSArray *texts = ContextText[key], *origins = ContextOrigins[key];
        NSIndexSet *themed = ContextThemed[key];
        NSDictionary *boxes = ContextBoxes[key];
        NSArray *ticks = [ContextTicks[key] copy];
        [ContextText removeObjectForKey:key];
        [ContextOrigins removeObjectForKey:key];
        [ContextThemed removeObjectForKey:key];
        [ContextBoxes removeObjectForKey:key];
        [ContextTicks removeObjectForKey:key];
        if (image && texts.count) {
            [ImageText setObject:texts forKey:(__bridge id)image];
            if (themed.count) [ImageThemed setObject:[themed copy] forKey:(__bridge id)image];
            if (origins.count == texts.count)
                [ImageOrigins setObject:@{@"origins": origins, @"height": @(CGImageGetHeight(image)), @"boxes": [boxes copy] ?: @{}, @"ticks": ticks ?: @[]} forKey:(__bridge id)image];
        }
    }
    return image;
}

// Marks a layer whose newest image holds no text while the table keeps its last: 4D drew it empty.
// Kept on the layer itself, which needs no reference to it.
static char DrawnBlankKey;

// Record the text of a layer's new contents. Contents without drawn text clear the
// layer's previous text, so an emptied field does not keep its old value.
static void RecordContents(CALayer *layer, id contents) {
    layer = AXBLive(layer);
    if (!layer) return;
    NSString *name = layer.name;
    NSSet *names;
    BOOL changed = NO;
    {
        AXBTableGuard guard;
        names = ObservedNames;
        NSArray *texts = contents ? [ImageText objectForKey:contents] : nil;
        if (texts) objc_setAssociatedObject(layer, &DrawnBlankKey, nil, OBJC_ASSOCIATION_RETAIN);
        else if (name && contents && [LayerText objectForKey:layer]) objc_setAssociatedObject(layer, &DrawnBlankKey, @YES, OBJC_ASSOCIATION_RETAIN);
        if (texts) {
            [LayerText setObject:texts forKey:layer];
            NSDictionary *origins = [ImageOrigins objectForKey:contents];
            if (origins) [LayerOrigins setObject:origins forKey:layer]; else [LayerOrigins removeObjectForKey:layer];
            NSIndexSet *themed = [ImageThemed objectForKey:contents];
            if (themed) [LayerThemed setObject:themed forKey:layer]; else [LayerThemed removeObjectForKey:layer];
            changed = YES;
        } else if (name && [names containsObject:name] && [LayerText objectForKey:layer]) {
            [LayerText removeObjectForKey:layer];
            [LayerOrigins removeObjectForKey:layer];
            [LayerThemed removeObjectForKey:layer];
            changed = YES;
        }
    }
    if (!changed || !name || ![names containsObject:name]) return;
    // One pass serves every layer redrawn before it runs: while the main thread is busy, 4D's
    // drawing threads can redraw the same layers thousands of times.
    {
        AXBTableGuard guard;
        if (!RedrawnLayers) RedrawnLayers = [NSHashTable hashTableWithOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality];
        [RedrawnLayers addObject:layer];
        if (ObserversScheduled) return;
        ObserversScheduled = YES;
    }
    // 4D's own modal loops do not drain the main dispatch queue: run in every mode, including 4D's.
    AXBRunOnMain(^{
        NSArray *current, *redrawn;
        {
            AXBTableGuard guard;
            ObserversScheduled = NO;
            redrawn = RedrawnLayers.allObjects;
            [RedrawnLayers removeAllObjects];
            current = Observers.allValues;
        }
        for (CALayer *changedLayer in redrawn)
            for (NSDictionary *entry in current)
                if ([entry[@"names"] containsObject:changedLayer.name]) ((void (^)(CALayer *))entry[@"observer"])(changedLayer);
    });
}

struct AXBRebinding { const char *name; void *replacement; };

// Replace one image's imported-symbol slots (its indirect symbol pointers). Only the
// calling image's own references change; other code keeps the original functions.
static NSUInteger RebindImage(const struct mach_header_64 *header, intptr_t slide, const struct AXBRebinding *rebindings, size_t count) {
    if (header->magic != MH_MAGIC_64) return 0;
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, cursor += ((const struct load_command *)cursor)->cmdsize) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)command)->segname, SEG_LINKEDIT))
            linkedit = (const struct segment_command_64 *)command;
        else if (command->cmd == LC_SYMTAB) symtab = (const struct symtab_command *)command;
        else if (command->cmd == LC_DYSYMTAB) dysymtab = (const struct dysymtab_command *)command;
    }
    if (!linkedit || !symtab || !dysymtab || !dysymtab->nindirectsyms) return 0;
    uintptr_t base = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symbols = (const struct nlist_64 *)(base + symtab->symoff);
    const char *strings = (const char *)(base + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(base + dysymtab->indirectsymoff);
    long page = getpagesize();
    NSUInteger replaced = 0;
    cursor = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, cursor += ((const struct load_command *)cursor)->cmdsize) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
        BOOL constant = !strcmp(segment->segname, "__DATA_CONST");
        if (strcmp(segment->segname, SEG_DATA) && !constant) continue;
        const struct section_64 *sections = (const struct section_64 *)(segment + 1);
        for (uint32_t s = 0; s < segment->nsects; s++) {
            uint32_t type = sections[s].flags & SECTION_TYPE;
            if (type != S_LAZY_SYMBOL_POINTERS && type != S_NON_LAZY_SYMBOL_POINTERS) continue;
            void **slots = (void **)((uintptr_t)slide + sections[s].addr);
            const uint32_t *indices = indirect + sections[s].reserved1;
            size_t slotCount = sections[s].size / sizeof(void *);
            for (size_t k = 0; k < slotCount; k++) {
                uint32_t index = indices[k];
                if (index & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) continue;
                if (index >= symtab->nsyms) continue;
                const char *name = strings + symbols[index].n_un.n_strx;
                if (name[0] != '_') continue;
                for (size_t r = 0; r < count; r++) {
                    if (strcmp(name + 1, rebindings[r].name)) continue;
                    uintptr_t start = (uintptr_t)&slots[k] & ~(uintptr_t)(page - 1);
                    if (mprotect((void *)start, (size_t)page, PROT_READ | PROT_WRITE)) continue;
                    slots[k] = rebindings[r].replacement;
                    // Constant data returns to read-only, as dyld left it.
                    if (constant) mprotect((void *)start, (size_t)page, PROT_READ);
                    replaced++;
                }
            }
        }
    }
    return replaced;
}

// Each named layer's last image, by a hash of its pixels. 4D draws every object of a form again
// after many changes, though most look the same: only an object whose image differs changed.
static NSMapTable *LayerHashes; // Weak layers to hashes; guarded by HashLock.
static os_unfair_lock HashLock = OS_UNFAIR_LOCK_INIT;

static uint64_t ImageHash(CGImageRef image) {
    CGDataProviderRef provider = CGImageGetDataProvider(image);
    CFDataRef data = provider ? CGDataProviderCopyData(provider) : NULL;
    if (!data) return 0;
    const uint8_t *bytes = CFDataGetBytePtr(data);
    size_t length = (size_t)CFDataGetLength(data), words = length / sizeof(uint64_t);
    uint64_t hash = 0xcbf29ce484222325ULL ^ ((uint64_t)CGImageGetWidth(image) << 32) ^ CGImageGetHeight(image);
    for (size_t i = 0; i < words; i++) {
        uint64_t word;
        memcpy(&word, bytes + i * sizeof(word), sizeof(word));
        hash = (hash ^ word) * 0x100000001b3ULL;
        hash ^= hash >> 29;
    }
    for (size_t i = words * sizeof(uint64_t); i < length; i++) hash = (hash ^ bytes[i]) * 0x100000001b3ULL;
    CFRelease(data);
    return hash ? hash : 1;
}

// A named layer's new contents change its form only when they look different.
static void NoteNewContents(CALayer *layer, id contents) {
    if (!AXBActivationIsActive()) return;
    layer = AXBLive(layer);
    if (!layer) return;
    if (!contents || CFGetTypeID((__bridge CFTypeRef)contents) != CGImageGetTypeID()) { AXBNoteObjectChange(layer.name); return; }
    // A large image, such as a list box's, is redrawn as it scrolls and is rarely unchanged:
    // hashing it on every frame would cost more than describing it again.
    CGImageRef image = (__bridge CGImageRef)contents;
    if (CGImageGetBytesPerRow(image) * CGImageGetHeight(image) > 256 * 1024) { AXBNoteObjectChange(layer.name); return; }
    uint64_t hash = ImageHash(image);
    os_unfair_lock_lock(&HashLock);
    if (!LayerHashes) LayerHashes = [NSMapTable weakToStrongObjectsMapTable];
    BOOL changed = !hash || [[LayerHashes objectForKey:layer] unsignedLongLongValue] != hash;
    if (changed) [LayerHashes setObject:@(hash) forKey:layer];
    os_unfair_lock_unlock(&HashLock);
    if (changed) AXBNoteObjectChange(layer.name);
}

static void ObserveLayerGeometry(void) {
    Method hidden = class_getInstanceMethod(CALayer.class, @selector(setHidden:));
    Method position = class_getInstanceMethod(CALayer.class, @selector(setPosition:));
    Method bounds = class_getInstanceMethod(CALayer.class, @selector(setBounds:));
    if (!hidden || !position || !bounds) return;
    IMP originalHidden = method_getImplementation(hidden), originalPosition = method_getImplementation(position), originalBounds = method_getImplementation(bounds);
    // Only a named layer that actually changes: AppKit sets the same values again constantly.
    method_setImplementation(hidden, imp_implementationWithBlock(^(CALayer *layer, BOOL value) {
        BOOL changed = layer.name && layer.hidden != value;
        ((void (*)(id, SEL, BOOL))originalHidden)(layer, @selector(setHidden:), value);
        if (changed) AXBNoteObjectChange(layer.name);
    }));
    method_setImplementation(position, imp_implementationWithBlock(^(CALayer *layer, CGPoint value) {
        BOOL changed = layer.name && !CGPointEqualToPoint(layer.position, value);
        ((void (*)(id, SEL, CGPoint))originalPosition)(layer, @selector(setPosition:), value);
        if (changed) AXBNoteObjectChange(layer.name);
    }));
    method_setImplementation(bounds, imp_implementationWithBlock(^(CALayer *layer, CGRect value) {
        BOOL changed = layer.name && !CGRectEqualToRect(layer.bounds, value);
        ((void (*)(id, SEL, CGRect))originalBounds)(layer, @selector(setBounds:), value);
        if (changed) AXBNoteObjectChange(layer.name);
    }));
}

BOOL AXBDrawnTextInitialize(void) {
    if (!Installed && !AXBHooksAllowed()) return NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LineText = WeakIdentityTable();
        SetterText = AddressTable();
        FrameText = AddressTable();
        ImageText = WeakIdentityTable();
        ImageOrigins = WeakIdentityTable();
        if (!LayerText) LayerText = WeakIdentityTable();
        if (!LayerOrigins) LayerOrigins = WeakIdentityTable();
        ContextText = [NSMutableDictionary new];
        ContextOrigins = [NSMutableDictionary new];
        ContextThemed = [NSMutableDictionary new];
        ContextBoxes = [NSMutableDictionary new];
        ImageThemed = WeakIdentityTable();
        if (!LayerThemed) LayerThemed = WeakIdentityTable();
        OriginalLineCreate = (LineCreateFn)dlsym(RTLD_DEFAULT, "CTLineCreateWithAttributedString");
        OriginalLineDraw = (LineDrawFn)dlsym(RTLD_DEFAULT, "CTLineDraw");
        OriginalSetterCreate = (SetterCreateFn)dlsym(RTLD_DEFAULT, "CTFramesetterCreateWithAttributedString");
        OriginalFrameCreate = (FrameCreateFn)dlsym(RTLD_DEFAULT, "CTFramesetterCreateFrame");
        OriginalFrameDraw = (FrameDrawFn)dlsym(RTLD_DEFAULT, "CTFrameDraw");
        OriginalImageCreate = (ImageCreateFn)dlsym(RTLD_DEFAULT, "CGBitmapContextCreateImage");
        OriginalContextCreate = (ContextCreateFn)dlsym(RTLD_DEFAULT, "CGBitmapContextCreate");
        OriginalContextCreateWithData = (ContextCreateWithDataFn)dlsym(RTLD_DEFAULT, "CGBitmapContextCreateWithData");
        if (!OriginalLineCreate || !OriginalLineDraw || !OriginalSetterCreate || !OriginalFrameCreate || !OriginalFrameDraw || !OriginalImageCreate ||
            !OriginalContextCreate || !OriginalContextCreateWithData) return;
        OriginalThemeText = (ThemeTextFn)dlsym(RTLD_DEFAULT, "HIThemeDrawTextBox");
        const struct AXBRebinding rebindings[] = {
            {"CTLineCreateWithAttributedString", (void *)ObservedLineCreate}, {"CTLineDraw", (void *)ObservedLineDraw},
            {"CTFramesetterCreateWithAttributedString", (void *)ObservedSetterCreate}, {"CTFramesetterCreateFrame", (void *)ObservedFrameCreate},
            {"CTFrameDraw", (void *)ObservedFrameDraw}, {"CGBitmapContextCreateImage", (void *)ObservedImageCreate},
            {"CGBitmapContextCreate", (void *)ObservedContextCreate}, {"CGBitmapContextCreateWithData", (void *)ObservedContextCreateWithData},
            {"HIThemeDrawTextBox", (void *)ObservedThemeText}};
        // HIToolbox's text is observed only where it exists.
        size_t observed = sizeof(rebindings) / sizeof(rebindings[0]) - (OriginalThemeText ? 0 : 1);
        // Only the host application's own images: its executable and embedded frameworks.
        NSString *host = [NSBundle.mainBundle.bundlePath stringByAppendingString:@"/"];
        Dl_info own = {};
        dladdr((const void *)&AXBDrawnTextInitialize, &own);
        NSUInteger replaced = 0;
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *name = _dyld_get_image_name(i);
            if (!name || host.length < 2 || strncmp(name, host.fileSystemRepresentation, strlen(host.fileSystemRepresentation))) continue;
            if (own.dli_fname && !strcmp(name, own.dli_fname)) continue;
            replaced += RebindImage((const struct mach_header_64 *)_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i),
                                    rebindings, observed);
        }
        Method method = class_getInstanceMethod(CALayer.class, @selector(setContents:));
        if (replaced && method) {
            IMP original = method_getImplementation(method);
            method_setImplementation(method, imp_implementationWithBlock(^(CALayer *layer, id contents) {
                ((void (*)(id, SEL, id))original)(layer, @selector(setContents:), contents);
                // 4D names each form object's layer; a new image of one can change what its form shows.
                if (layer.name) NoteNewContents(layer, contents);
                // Only images can carry drawn text; other contents matter only to a named layer.
                if ((contents && CFGetTypeID((__bridge CFTypeRef)contents) == CGImageGetTypeID()) || layer.name) RecordContents(layer, contents);
            }));
            // Hiding, showing or moving a form object's layer changes what its form shows too,
            // though 4D draws nothing new: code can hide or move an object without redrawing it.
            ObserveLayerGeometry();
            ObserveTicks();
            Available = YES;
            AXBHooksNoteInstalled();
        }
        Installed = YES;
    });
    return Available;
}

BOOL AXBDrawnTextAvailable(void) { return Available; }

static NSArray *WithoutThemed(NSArray *items, NSIndexSet *themed, BOOL include) {
    if (!items || include || !themed.count) return [items copy];
    NSMutableIndexSet *kept = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, items.count)];
    [kept removeIndexes:themed];
    return [items objectsAtIndexes:kept];
}

static NSArray<NSString *> *TextsOf(CALayer *layer, BOOL themed) {
    if (!layer) return nil;
    AXBTableGuard guard;
    NSArray *texts = WithoutThemed([LayerText objectForKey:layer], [LayerThemed objectForKey:layer], themed);
    return texts.count || themed ? texts : nil;
}

static NSArray<NSValue *> *OriginsOf(CALayer *layer, BOOL themed) {
    if (!layer) return nil;
    NSDictionary *recorded;
    NSIndexSet *marks;
    { AXBTableGuard guard; recorded = [LayerOrigins objectForKey:layer]; marks = [LayerThemed objectForKey:layer]; }
    CGFloat height = layer.bounds.size.height, pixels = [recorded[@"height"] doubleValue];
    if (!recorded || height <= 0 || pixels <= 0) return nil;
    // The image fills the layer: pixels from its top left, scaled to the layer's points.
    CGFloat scale = pixels / height;
    NSMutableArray *origins = [NSMutableArray new];
    for (NSValue *value in WithoutThemed(recorded[@"origins"], marks, themed)) {
        NSPoint point = value.pointValue;
        [origins addObject:[NSValue valueWithPoint:NSMakePoint(point.x / scale, point.y / scale)]];
    }
    return origins;
}

BOOL AXBDrawnBlank(CALayer *layer) { return layer && objc_getAssociatedObject(layer, &DrawnBlankKey) != nil; }
NSArray<NSString *> *AXBDrawnTextForLayer(CALayer *layer) { return TextsOf(layer, NO); }
NSArray<NSValue *> *AXBDrawnTextOriginsForLayer(CALayer *layer) { return OriginsOf(layer, NO); }
NSArray<NSString *> *AXBDrawnTextWithThemedForLayer(CALayer *layer) { return TextsOf(layer, YES); }
NSArray<NSValue *> *AXBDrawnTextOriginsWithThemedForLayer(CALayer *layer) { return OriginsOf(layer, YES); }

NSDictionary<NSNumber *, NSValue *> *AXBDrawnTextThemedBoxesForLayer(CALayer *layer) {
    if (!layer) return nil;
    NSDictionary *recorded;
    { AXBTableGuard guard; recorded = [LayerOrigins objectForKey:layer]; }
    CGFloat height = layer.bounds.size.height, pixels = [recorded[@"height"] doubleValue];
    if (!recorded || height <= 0 || pixels <= 0) return nil;
    CGFloat scale = pixels / height;
    NSMutableDictionary *boxes = [NSMutableDictionary new];
    [(NSDictionary *)recorded[@"boxes"] enumerateKeysAndObjectsUsingBlock:^(NSNumber *index, NSValue *value, BOOL *stop) {
        (void)stop;
        NSRect box = value.rectValue;
        boxes[index] = [NSValue valueWithRect:NSMakeRect(NSMinX(box) / scale, NSMinY(box) / scale, NSWidth(box) / scale, NSHeight(box) / scale)];
    }];
    return boxes;
}

NSArray<NSDictionary *> *AXBDrawnTicksForLayer(CALayer *layer) {
    if (!layer) return nil;
    NSDictionary *recorded;
    { AXBTableGuard guard; recorded = [LayerOrigins objectForKey:layer]; }
    CGFloat height = layer.bounds.size.height, pixels = [recorded[@"height"] doubleValue];
    NSArray<NSDictionary *> *ticks = recorded[@"ticks"];
    if (!ticks.count || height <= 0 || pixels <= 0 || AXBDrawnBlank(layer)) return nil;
    CGFloat scale = pixels / height;
    // Converted once for each drawing.
    static char converted;
    NSDictionary *kept = objc_getAssociatedObject(layer, &converted);
    if (kept[@"of"] == ticks && [kept[@"scale"] doubleValue] == scale) return kept[@"ticks"];
    NSMutableArray *scaled = [NSMutableArray new];
    for (NSDictionary *tick in ticks) {
        NSRect box = [tick[@"area"] rectValue];
        NSMutableDictionary *item = [tick mutableCopy];
        item[@"area"] = [NSValue valueWithRect:NSMakeRect(NSMinX(box) / scale, NSMinY(box) / scale, NSWidth(box) / scale, NSHeight(box) / scale)];
        [scaled addObject:item];
    }
    objc_setAssociatedObject(layer, &converted, @{@"of": ticks, @"scale": @(scale), @"ticks": scaled}, OBJC_ASSOCIATION_RETAIN);
    return scaled;
}

void AXBDrawnTicksRecordForTesting(CALayer *layer, NSArray<NSDictionary *> *ticks) {
    AXBTableGuard guard;
    NSMutableDictionary *recorded = [[LayerOrigins objectForKey:layer] mutableCopy];
    if (!recorded) return;
    recorded[@"ticks"] = [ticks copy];
    [LayerOrigins setObject:recorded forKey:layer];
}

void AXBDrawnTextSetObserver(NSString *owner, NSSet<NSString *> *names, void (^observer)(CALayer *layer)) {
    AXBTableGuard guard;
    if (!Observers) Observers = [NSMutableDictionary new];
    if (observer && names) Observers[owner] = @{@"names": [names copy], @"observer": [observer copy]};
    else [Observers removeObjectForKey:owner];
    NSMutableSet *all = [NSMutableSet new];
    for (NSDictionary *entry in Observers.allValues) [all unionSet:entry[@"names"]];
    ObservedNames = all;
}

void AXBDrawnTextRecordForTesting(CALayer *layer, NSArray<NSString *> *texts) {
    AXBTableGuard guard;
    if (!LayerText) LayerText = WeakIdentityTable();
    if (texts) [LayerText setObject:[texts copy] forKey:layer];
    else [LayerText removeObjectForKey:layer];
}

void AXBDrawnTextRecordThemedForTesting(CALayer *layer, NSIndexSet *themed) {
    AXBTableGuard guard;
    if (!LayerThemed) LayerThemed = WeakIdentityTable();
    if (themed.count) [LayerThemed setObject:[themed copy] forKey:layer];
    else [LayerThemed removeObjectForKey:layer];
}

void AXBDrawnTextRecordThemedBoxesForTesting(CALayer *layer, NSDictionary<NSNumber *, NSValue *> *boxes) {
    AXBTableGuard guard;
    if (!LayerThemed) LayerThemed = WeakIdentityTable();
    NSMutableIndexSet *themed = [NSMutableIndexSet new];
    for (NSNumber *index in boxes) [themed addIndex:index.unsignedIntegerValue];
    [LayerThemed setObject:themed forKey:layer];
    NSMutableDictionary *recorded = [[LayerOrigins objectForKey:layer] mutableCopy];
    if (!recorded) return;
    recorded[@"boxes"] = [boxes copy];
    [LayerOrigins setObject:recorded forKey:layer];
}

void AXBDrawnTextRecordOriginsForTesting(CALayer *layer, NSArray<NSValue *> *origins) {
    AXBTableGuard guard;
    if (!LayerOrigins) LayerOrigins = WeakIdentityTable();
    if (origins) [LayerOrigins setObject:@{@"origins": [origins copy], @"height": @(layer.bounds.size.height)} forKey:layer];
    else [LayerOrigins removeObjectForKey:layer];
}

NSArray<NSString *> *AXBDrawnTextForImageForTesting(CGImageRef image) {
    AXBTableGuard guard;
    return image ? [ImageText objectForKey:(__bridge id)image] : nil;
}

void AXBDrawnTextRecordImageForTesting(CGImageRef image, NSArray<NSString *> *texts) {
    AXBTableGuard guard;
    if (!ImageText) ImageText = WeakIdentityTable();
    [ImageText setObject:[texts copy] forKey:(__bridge id)image];
}
