#import "FormRecords.h"
#import "Activation.h"
#include <cmath>
#include <mach/mach.h>
#include <objc/message.h>

// Offsets in 4D 20.8's records, the same on Intel and Apple silicon.
static const unsigned int CheckedVersion = 0x2008;

static BOOL Read(uintptr_t address, void *into, size_t size) {
    vm_size_t read = 0;
    return address && vm_read_overwrite(mach_task_self(), address, size, (vm_address_t)into, &read) == KERN_SUCCESS && read == size;
}
static uintptr_t Pointer(uintptr_t address) {
    uintptr_t value = 0;
    return address && Read(address, &value, sizeof value) && !(value & 7) ? value : 0;
}

static NSString *Text(uintptr_t string) {
    unichar characters[255];
    struct { uintptr_t text; int32_t length; } held;
    if (!Read(string + 0x10, &held, sizeof held) || held.length <= 0 || held.length > 255) return nil;
    return Read(held.text, characters, held.length * sizeof(unichar)) ? [NSString stringWithCharacters:characters length:(NSUInteger)held.length] : nil;
}

static BOOL Named(uintptr_t string, NSString *name) {
    unichar characters[255];
    struct { uintptr_t text; int32_t length; } held;
    if (!Read(string + 0x10, &held, sizeof held) || held.length != (int32_t)name.length || held.length <= 0 || held.length > 255) return NO;
    return Read(held.text, characters, held.length * sizeof(unichar)) && [name isEqual:[NSString stringWithCharacters:characters length:(NSUInteger)held.length]];
}

// The form a window shows: a virtual base of the record its view keeps.
static uintptr_t RootForm(NSWindow *window, uintptr_t *kept = nullptr) {
    SEL record = NSSelectorFromString(@"z");
    NSView *view = [window.contentView viewWithTag:'4DVW'];
    if (![NSStringFromClass(view.class) isEqual:@"XMacNSView_saisierec"] || ![view respondsToSelector:record]) return 0;
    uintptr_t base = (uintptr_t)((void *(*)(id, SEL))objc_msgSend)(view, record), table = Pointer(base);
    int64_t offset = 0;
    if (!table || !Read(table - 0x18, &offset, sizeof offset) || offset <= 0 || offset > 0x10000) return 0;
    if (kept) *kept = base;
    return base + (uintptr_t)offset;
}

typedef struct { uintptr_t object; uint8_t kind; } AXBRecord;

// The object of that name, on any page of a form.
static AXBRecord ObjectIn(uintptr_t form, NSString *name) {
    uintptr_t pages = Pointer(Pointer(form + 0xa8));
    int16_t count = 0;
    if (!pages || !Read(pages + 0x38, &count, sizeof count) || count < 0 || count > 256) return {0, 0};
    NSUInteger visited = 0;
    for (int page = 0; page <= count; page++) {
        uintptr_t handle = Pointer(pages + 0x90 + 16 * (uintptr_t)page);
        while (handle && visited++ < 8192) {
            struct { uintptr_t next, object; uint8_t kind; uint8_t unused[23]; uintptr_t name; } record;
            static_assert(offsetof(decltype(record), name) == 0x28, "record layout");
            if (!Read(Pointer(handle), &record, sizeof record)) break;
            if (Named(record.name, name)) return {record.object & 7 ? 0 : record.object, record.kind};
            handle = record.next & 7 ? 0 : record.next;
        }
    }
    return {0, 0};
}

static const uint8_t SubformKind = 0x0b;

// The name of the object of that handle in the form a list subform repeats for each record. That one
// keeps its objects in itself, not in pages.
static NSArray<NSString *> *InRow(uintptr_t sought, uintptr_t form, NSUInteger *visited) {
    if (Pointer(form + 0xa8)) return nil;
    for (uintptr_t handle = Pointer(form + 0x1e8); handle && (*visited)++ < 8192;) {
        struct { uintptr_t next, object; uint8_t kind; uint8_t unused[23]; uintptr_t name; } record;
        if (!Read(Pointer(handle), &record, sizeof record)) break;
        if (handle == sought) {
            NSString *name = Text(record.name);
            return name ? @[name] : nil;
        }
        handle = record.next & 7 ? 0 : record.next;
    }
    return nil;
}

// Where the object of that handle is, on any page of a form or in its subforms.
static NSArray<NSString *> *PathOf(uintptr_t sought, uintptr_t form, NSUInteger depth, NSUInteger *visited) {
    uintptr_t pages = Pointer(Pointer(form + 0xa8));
    int16_t count = 0;
    if (!pages || !Read(pages + 0x38, &count, sizeof count) || count < 0 || count > 256) return nil;
    for (int page = 0; page <= count; page++) {
        uintptr_t handle = Pointer(pages + 0x90 + 16 * (uintptr_t)page);
        while (handle && (*visited)++ < 8192) {
            struct { uintptr_t next, object; uint8_t kind; uint8_t unused[23]; uintptr_t name; } record;
            if (!Read(Pointer(handle), &record, sizeof record)) break;
            NSArray *inner = handle == sought ? @[] : nil;
            if (!inner && record.kind == SubformKind && depth < 8 && !(record.object & 7)) {
                uintptr_t shown = Pointer(record.object + 0x2a0);
                if (shown) inner = PathOf(sought, shown, depth + 1, visited);
                if (shown && !inner) inner = InRow(sought, shown, visited);
            }
            if (inner) {
                NSString *name = Text(record.name);
                return name ? [@[name] arrayByAddingObjectsFromArray:inner] : nil;
            }
            handle = record.next & 7 ? 0 : record.next;
        }
    }
    return nil;
}

NSArray<NSString *> *AXBRecordFocusedPath(NSWindow *window) {
    if (AXBHostVersion() != CheckedVersion || !NSThread.isMainThread) return nil;
    uintptr_t kept = 0, form = RootForm(window, &kept), focused = form ? Pointer(kept + 0x260) : 0;
    NSUInteger visited = 0;
    return focused ? PathOf(focused, form, 0, &visited) : nil;
}

static AXBRecord Resolve(NSWindow *window, NSArray<NSString *> *path, BOOL (^each)(AXBRecord)) {
    AXBRecord none = {0, 0}, record = none;
    if (AXBHostVersion() != CheckedVersion || !path.count || !NSThread.isMainThread) return none;
    uintptr_t form = RootForm(window);
    for (NSUInteger i = 0; i < path.count; i++) {
        record = form ? ObjectIn(form, path[i]) : none;
        if (!record.object || (each && !each(record))) return none;
        if (i + 1 < path.count) form = record.kind == SubformKind ? Pointer(record.object + 0x2a0) : 0;
    }
    return record;
}

// The object a path leads to and its state. One answer asks for both the state and the scroll of
// an object, so the last one found is used again for a few milliseconds, within that answer.
static AXBRecord Found(NSWindow *window, NSArray<NSString *> *path, NSNumber **state) {
    static NSInteger number;
    static NSArray<NSString *> *last;
    static AXBRecord found;
    static NSNumber *enabled;
    static NSTimeInterval at;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!last || now - at > 0.005 || number != window.windowNumber || ![last isEqual:path]) {
        __block BOOL known = YES, on = YES;
        found = Resolve(window, path, ^BOOL(AXBRecord part) {
            uint8_t value = 0;
            if (!Read(part.object + 0x174, &value, 1) || value > 1) known = NO;
            on = on && value;
            return YES;
        });
        enabled = found.object && known ? @(on) : nil;
        number = window.windowNumber; last = [path copy]; at = NSProcessInfo.processInfo.systemUptime;
    }
    *state = enabled;
    return found;
}

NSNumber *AXBRecordEnabled(NSWindow *window, NSArray<NSString *> *path) {
    NSNumber *enabled = nil;
    AXBRecord record = NSThread.isMainThread ? Found(window, path, &enabled) : AXBRecord{0, 0};
    // 4D's own test leaves these kinds out: texts, lines and others that cannot be disabled.
    if (!record.object || (record.kind < 0x16 && (0x2FF5DDu >> record.kind & 1))) return nil;
    return enabled;
}

NSInteger AXBRecordOpenRow(NSWindow *window, NSArray<NSString *> *path) {
    NSNumber *enabled = nil;
    AXBRecord record = NSThread.isMainThread ? Found(window, path, &enabled) : AXBRecord{0, 0};
    // The cell's column and row, and its editor.
    int32_t cell[2] = {0, 0};
    if (!record.object || !Pointer(record.object + 0x240) || !Pointer(record.object + 0x2e0) || !Read(record.object + 0x2c0, cell, sizeof cell)) return 0;
    return cell[0] > 0 && cell[1] > 0 ? cell[1] : 0;
}

// The grid view's records of its columns, hidden ones too.
static NSArray<NSDictionary *> *GridColumns(uintptr_t grid) {
    uintptr_t from = grid ? Pointer(grid + 0x268) : 0, to = grid ? Pointer(grid + 0x270) : 0;
    if (!from || to <= from || to - from > 8 * 512) return nil;
    NSMutableArray *columns = [NSMutableArray new];
    for (uintptr_t at = from; at < to; at += 8) {
        uintptr_t column = Pointer(at);
        int16_t width = 0;
        uint8_t shown = 0;
        NSString *name = column ? Text(column + 0x68) : nil;
        // The last can be the empty strip beside the columns, which has no name.
        if (!name && column && at + 8 == to) name = @"";
        if (!name || !Read(column + 0xc, &width, sizeof width) || !Read(column + 0x14, &shown, 1) || width < 0 || shown > 1) return nil;
        [columns addObject:@{@"name": name, @"width": @(width), @"shown": @(shown)}];
    }
    return columns;
}

NSArray<NSDictionary *> *AXBRecordColumns(NSWindow *window, NSArray<NSString *> *path) {
    NSNumber *enabled = nil;
    AXBRecord record = NSThread.isMainThread ? Found(window, path, &enabled) : AXBRecord{0, 0};
    NSArray *columns = record.object ? GridColumns(Pointer(record.object + 0x240)) : nil;
    return [columns filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"shown == YES"]];
}

NSString *AXBRecordOpenColumn(NSWindow *window, NSArray<NSString *> *path) {
    if (!AXBRecordOpenRow(window, path)) return nil;
    NSNumber *enabled = nil;
    AXBRecord record = Found(window, path, &enabled);
    int32_t number = 0;
    NSArray<NSDictionary *> *columns = record.object ? GridColumns(Pointer(record.object + 0x240)) : nil;
    if (!Read(record.object + 0x2c0, &number, sizeof number) || number < 1 || (NSUInteger)number > columns.count) return nil;
    return columns[(NSUInteger)number - 1][@"name"];
}

// The frame that scrolls a list box's rows: that of the first pane of its grid view.
static uintptr_t RowFrame(NSWindow *window, NSArray<NSString *> *path) {
    NSNumber *enabled = nil;
    AXBRecord record = NSThread.isMainThread ? Found(window, path, &enabled) : AXBRecord{0, 0};
    uintptr_t grid = record.object ? Pointer(record.object + 0x240) : 0, node = grid ? Pointer(grid + 0x230) : 0;
    for (int i = 0; node && i < 8; i++) {
        struct { uintptr_t next, pane; } link;
        uint16_t place[2];
        if (!Read(node + 0x10, &link, sizeof link) || link.pane & 7 || !Read(link.pane + 0x3ae, place, sizeof place)) return 0;
        if (place[0] == 1 && place[1] == 1) return Pointer(link.pane + 0x2b8);
        node = link.next & 7 ? 0 : link.next;
    }
    return 0;
}

NSNumber *AXBRecordScrollTop(NSWindow *window, NSArray<NSString *> *path) {
    uintptr_t frame = RowFrame(window, path);
    double offset = -1;
    return frame && Read(frame + 0x230, &offset, sizeof offset) && std::isfinite(offset) && offset >= 0 && offset < 1e9 ? @(offset) : nil;
}

NSNumber *AXBRecordScrollLeft(NSWindow *window, NSArray<NSString *> *path) {
    uintptr_t frame = RowFrame(window, path);
    double offset = -1, left = -1;
    // Beside columns that do not scroll, the rest start further in.
    if (!frame || !Read(frame + 0x88, &left, sizeof left) || !Read(frame + 0x228, &offset, sizeof offset)) return nil;
    return std::isfinite(offset) && offset >= 0 && offset < 1e6 && left >= 0 && left < 0.5 ? @(offset) : nil;
}

NSNumber *AXBRecordHeaderHeight(NSWindow *window, NSArray<NSString *> *path) {
    uintptr_t frame = RowFrame(window, path);
    double top = -1;
    // The rows start below the titles.
    return frame && Read(frame + 0x90, &top, sizeof top) && std::isfinite(top) && top >= 0 && top < 1000 ? @(top) : nil;
}

BOOL AXBRecordListRows(NSWindow *window, NSArray<NSString *> *path, NSInteger *row, NSInteger *first) {
    NSNumber *enabled = nil;
    AXBRecord record = NSThread.isMainThread ? Found(window, path, &enabled) : AXBRecord{0, 0};
    uintptr_t form = record.object && record.kind == SubformKind ? Pointer(record.object + 0x2a0) : 0;
    // Both count from 0. The row with the focus is held twice.
    int32_t focused[2] = {-1, -2}, top = -1;
    if (!form || !Read(form + 0xc, focused, sizeof focused) || !Read(form + 0xbc, &top, sizeof top)) return NO;
    if (top < 0 || top > 100000000) return NO;
    *row = focused[0] == focused[1] && focused[0] >= top && focused[0] - top <= 1000 ? focused[0] + 1 : 0;
    *first = top + 1;
    return YES;
}
