#pragma once
// Lets DyingWindowTests build against sources from before AXBWindowView's liveWindow.
#import <Cocoa/Cocoa.h>
#import "BridgePrivate.h"
@interface AXBWindowView (Baseline)
@property(nonatomic, readonly) NSWindow *liveWindow;
@end
@implementation AXBWindowView (Baseline)
- (NSWindow *)liveWindow { return nil; }
@end
