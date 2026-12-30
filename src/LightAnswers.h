#pragma once
#import <Cocoa/Cocoa.h>

// Answers to an accessibility client's two simplest questions while the process is dormant: which
// element is at a point, and which has the keyboard focus. They come from the layers 4D draws, the
// text it drew into them and the project's form definitions. They run no 4D code, make no request
// to 4D Server and do not wake the bridge. Reading a window's children still wakes it.
//
// A client detects them with the AXBLightAnswers attribute of the application element:
//   absent  not supported, turned off, or the project's forms could not be read
//   0       supported; the index of the project's forms is loading, which this read starts
//   1       ready
//   2       the bridge is active, and answers in full instead
//
// An answer is an element of the plugin's own. It never is, holds or leads to one of 4D's windows:
// 4D can hand out a window that is being torn down, and resolving one then ends the process.
//
// The LightAnswers preference in the io.github.kylekincer.4d-accessibility domain, or the
// AXB_LIGHT_ANSWERS environment variable, turns them off with off.
void AXBLightInitialize(void);
void AXBLightShutdown(void);
BOOL AXBLightEnabled(void);
// For diagnostics: for example "light answers on".
NSString *AXBLightDescription(void);
// The answers themselves (also used by tests). Main thread only.
id AXBLightElementAtPoint(NSPoint point);
id AXBLightFocusedElement(void);
// Test support: turn them on without 4D's drawing.
void AXBLightEnableForTesting(void);
// Test support: load the index now, on this thread.
void AXBLightLoadIndexForTesting(void);
// Test support: run on the loading thread once a load has read which forms there are.
void AXBLightDuringLoadForTesting(dispatch_block_t block);
