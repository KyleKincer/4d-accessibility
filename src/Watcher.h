#pragma once
#import <Foundation/Foundation.h>

// A session opened in this window, by its area or by the watcher. Thread-safe.
void AXBWatcherSessionOpened(NSInteger windowID);

// Zero-area automatic window watcher for AccessibilityBridge.4dbase.
// Activation-gated: starts nothing while dormant and never runs on 4D Server.
void AXBWatcherInitialize(NSString *structurePath);
void AXBWatcherActivate(void);
void AXBWatcherShutdown(void);
NSString *AXBWatcherHandleCommand(NSString *operation, NSInteger windowID);
