#pragma once
#import <Foundation/Foundation.h>
#import <objc/message.h>

// The object with a reference of its own, or nil when it is already being deallocated.
//
// 4D can drop the last reference to a window on one of its own threads while the window is still
// reachable through pointers that own nothing: a view's window, NSApp.windows, a notification's
// object. Retaining such an object does nothing, and forming a weak reference to it, as a weak
// variable, a weak table and AppKit's own accessibility element table all do, ends the process:
// "Cannot form weak reference to instance … in the process of deallocation".
//
// Pass every window, view or layer from such a pointer through here before keeping it weakly or
// giving it to accessibility. The runtime decides atomically, as it does when it loads a weak
// variable, and the reference returned keeps the object alive while the caller uses it.
template <typename T> static inline T AXBLive(T object) {
    if (!object) return nil;
    static const SEL retain = sel_registerName("retainWeakReference");
    if (!reinterpret_cast<BOOL (*)(id, SEL)>(objc_msgSend)(object, retain)) return nil;
    return (__bridge_transfer T)(__bridge void *)object;
}
