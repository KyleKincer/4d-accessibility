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

static BOOL Named(uintptr_t string, NSString *name) {
    int32_t length = 0;
    unichar characters[255];
    uintptr_t text = 0;
    if (!Read(string + 0x18, &length, sizeof length) || length != (int32_t)name.length || length <= 0 || length > 255) return NO;
    if (!Read(string + 0x10, &text, sizeof text) || !Read(text, characters, length * sizeof(unichar))) return NO;
    return [name isEqual:[NSString stringWithCharacters:characters length:(NSUInteger)length]];
}

// The form a window shows: a virtual base of the record its view keeps.
static uintptr_t RootForm(NSWindow *window) {
    SEL record = NSSelectorFromString(@"z");
    NSView *view = [window.contentView viewWithTag:'4DVW'];
    if (![NSStringFromClass(view.class) isEqual:@"XMacNSView_saisierec"] || ![view respondsToSelector:record]) return 0;
    uintptr_t base = (uintptr_t)((void *(*)(id, SEL))objc_msgSend)(view, record), table = Pointer(base);
    int64_t offset = 0;
    if (!table || !Read(table - 0x18, &offset, sizeof offset) || offset <= 0 || offset > 0x10000) return 0;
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

NSNumber *AXBRecordEnabled(NSWindow *window, NSArray<NSString *> *path) {
    __block BOOL enabled = YES;
    AXBRecord record = Resolve(window, path, ^BOOL(AXBRecord part) {
        uint8_t state = 0;
        if (!Read(part.object + 0x174, &state, 1) || state > 1) return NO;
        enabled = enabled && state;
        return YES;
    });
    // 4D's own test leaves these kinds out: texts, lines and others that cannot be disabled.
    if (!record.object || (record.kind < 0x16 && (0x2FF5DDu >> record.kind & 1))) return nil;
    return @(enabled);
}

NSNumber *AXBRecordScrollTop(NSWindow *window, NSArray<NSString *> *path) {
    AXBRecord record = Resolve(window, path, nil);
    // The list's grid view, its first pane and the frame that scrolls in it.
    uintptr_t grid = record.object ? Pointer(record.object + 0x240) : 0, node = grid ? Pointer(grid + 0x230) : 0;
    for (int i = 0; node && i < 8; i++) {
        struct { uintptr_t next, pane; } link;
        uint16_t place[2];
        if (!Read(node + 0x10, &link, sizeof link) || link.pane & 7 || !Read(link.pane + 0x3ae, place, sizeof place)) return nil;
        if (place[0] == 1 && place[1] == 1) {
            uintptr_t frame = Pointer(link.pane + 0x2b8);
            double offset = -1;
            return frame && Read(frame + 0x230, &offset, sizeof offset) && std::isfinite(offset) && offset >= 0 && offset < 1e9 ? @(offset) : nil;
        }
        node = link.next & 7 ? 0 : link.next;
    }
    return nil;
}
