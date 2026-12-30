#pragma once
#import <Cocoa/Cocoa.h>

// Whether this 4D process serves an assistive technology.
//
// A process starts dormant: lifecycle areas do not start their forms' sessions, forms started by
// hand do not poll, and the providers for forms without a session and for 4D's own windows do
// not run. It becomes active, until it quits, when VoiceOver runs or Switch Control is on, or when an
// accessibility client reads the contents of one of its windows. Window managers and other
// clients that read only window titles and frames do not wake it.
//
// The mode comes from the AXB_ACTIVATION environment variable, else from the Activation
// preference in the io.github.kylekincer.4d-accessibility domain, which a configuration profile
// can manage: auto (the default) as above, on to start active, or off never to become active.
void AXBActivationInitialize(void);
// Whether the mode is off, read before anything else is installed: an off process installs no
// hooks and observers, and runs as without the plugin.
BOOL AXBActivationIsOff(void);
void AXBActivationShutdown(void);
// Drops the blocks AXBWhenActive still holds.
void AXBActivationForgetPending(void);
// Thread-safe.
BOOL AXBActivationIsActive(void);
// Whether an accessibility client's read, not an assistive technology, woke the process this recently.
BOOL AXBActivationJustWokenByClient(NSTimeInterval within);
// Run on the main thread now if active, else once on activation. Blocks run in order.
void AXBWhenActive(dispatch_block_t block);
// An accessibility client asked for the contents of a 4D window.
void AXBActivationNoteRequest(void);
// The mode and state, for diagnostics: for example "auto; active; VoiceOver".
NSString *AXBActivationDescription(void);
// The block, with a guard: an exception that unwinds out of a block on the main thread would end 4D.
// The rest of that block's work is lost and the exception is logged.
dispatch_block_t AXBGuarded(dispatch_block_t block);
// Run a block on the main thread's next pass through any run-loop mode, from any thread. 4D's
// own modal loops do not drain the main dispatch queue, so main-thread work must not use it.
void AXBRunOnMain(dispatch_block_t block);
// Deliver input on the main thread, after the blocks already waiting. It can open a dialog whose
// modal loop runs inside it: unlike a queued block, this holds up neither the main queue nor the
// blocks behind it, so the dialog is described while it is open.
void AXBDeliverOnMain(dispatch_block_t block);
// Run a block on the main thread and wait for it, at most timeout seconds when called from
// another thread. Returns whether it ran. A main thread blocked on 4D can never deadlock it.
BOOL AXBRunOnMainAndWait(dispatch_block_t block, NSTimeInterval timeout);

// Whether the plugin may observe 4D's drawing: the text it draws into its form-object layers,
// and the tab and pop-up cells AppKit draws for it. These observations depend on how 4D renders,
// which a new 4D version can change. Without them, forms with a bridge session are still
// published; forms without one, 4D's editors and standard messages are not. They start at load,
// unless the activation mode is off.
//
// The Hooks preference in the same domain, or the AXB_HOOKS environment variable, chooses: on,
// off, or auto (the default), which allows them on the 4D versions the bridge was validated on.
// Call once at load with PA_Get4DVersion's value.
void AXBHooksConfigure(unsigned int version);
BOOL AXBHooksAllowed(void);
// The version given above; 0 when unknown.
unsigned int AXBHostVersion(void);
void AXBHooksNoteInstalled(void);
// For diagnostics: for example "4D 20.8; hooks installed" or "4D 21.0; hooks withheld".
NSString *AXBHooksDescription(void);

// Whether accessibility clients may invoke actions or write attribute values. Reading the tree and
// receiving accessibility notifications remain enabled regardless of this setting.
//
// The AllowActions preference in the io.github.kylekincer.4d-accessibility domain, or the
// AXB_ALLOW_ACTIONS environment variable, chooses:
// - all (the default): every accessibility action and attribute write is allowed;
// - assistive-only: actions and writes are allowed only while VoiceOver is running or Switch
//   Control is enabled;
// - off: every accessibility action and attribute write is refused.
void AXBActionsInitialize(void);
// Thread-safe.
BOOL AXBActionsAllowed(void);
// For diagnostics: "actions all", "actions assistive-only; allowed",
// "actions assistive-only; withheld", or "actions off".
NSString *AXBActionsDescription(void);

// What a form shows can have changed. A described form is described again only after a change,
// or after its idle interval: describing an unchanged form costs its process for nothing.
// A significant change is one 4D shows: a form object drawn again, the user's input, a window
// gaining or losing key status, a page change. A form running code is a minor change, since most
// code that changes what a form shows also redraws it. After the user's input, 4D can still be
// running the methods it triggered until settleUntil. changedAt is the last significant change's
// time, so that a form is described once its changes pause. Thread-safe and cheap.
typedef NS_ENUM(NSInteger, AXBChange) { AXBChangeSignificant, AXBChangeMinor, AXBChangeInput };
void AXBNoteChange(AXBChange change);
typedef struct { uint64_t significant, minor; NSTimeInterval changedAt, settleUntil; } AXBChanges;
AXBChanges AXBCurrentChanges(void);
// A significant change to one form object: 4D drew its layer again, or hid, showed or moved it.
// Recorded by the object's name while active, so a form can describe only the objects that
// changed. Thread-safe.
void AXBNoteObjectChange(NSString *name);
// A change to a whole form, such as a new page or record: its objects are described again.
void AXBNoteStructureChange(void);
uint64_t AXBStructureGeneration(void);
// The names of the objects that changed after a significant-change count, and the count now.
// Nil when more than limit changed: the form is better described whole.
NSArray<NSString *> *AXBObjectsChangedSince(uint64_t generation, NSUInteger limit, uint64_t *latest);
// Observe the user's input and key-window changes; call on the main thread once active.
void AXBObserveChanges(void);
void AXBStopObservingChanges(void);

// Test support: become active now, or return to dormant with no pending blocks.
void AXBActivationSetActiveForTesting(BOOL active);
// Test support: the number of windows carrying a wake sentinel.
NSUInteger AXBActivationSentinelCountForTesting(void);
// Test support: override assistive-technology detection for AllowActions=assistive-only
// (-1 clears the override, 0 forces off, 1 forces on).
void AXBActionsSetAssistiveForTesting(NSInteger state);
