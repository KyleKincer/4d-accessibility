#import <Foundation/Foundation.h>
#include "4DPluginAPI.h"
#import "Bridge.h"
#include "Area.h"
#include "Limits.h"
#import "NativeLayout.h"
#import "GenericForms.h"
#import "FormCatalog.h"
#import "Watcher.h"
#import "Activation.h"
#import "LightAnswers.h"
#import "MessageDialogs.h"
#include <vector>

static NSString *TextParameter(PA_PluginParameters parameters, short index, NSUInteger limit) {
    PA_Unistring *raw = PA_GetStringParameter(parameters, index);
    if (!raw) return @"";
    PA_long32 length = PA_GetUnistringLength(raw);
    if (length < 0 || static_cast<NSUInteger>(length) > limit) return @"";
    return [[NSString alloc] initWithCharacters:PA_GetUnistring(raw) length:length];
}
static void ReturnText(PA_PluginParameters parameters, NSString *value) {
    std::vector<PA_Unichar> chars(value.length + 1, 0);
    [value getCharacters:chars.data() range:NSMakeRange(0, value.length)];
    PA_ReturnString(parameters, chars.data());
}
// The open project's file, to read its form definitions.
static NSString *StructurePath(void) {
    PA_Unistring path = PA_GetStructureFullPath();
    PA_long32 length = PA_GetUnistringLength(&path);
    NSString *result = length > 0 ? [[NSString alloc] initWithCharacters:PA_GetUnistring(&path) length:length] : nil;
    PA_DisposeUnistring(&path);
    return result;
}
@interface AXBFocusRequest : NSObject
@property(nonatomic) void *nativeWindow;
@property(atomic, strong) NSString *result;
@property(nonatomic, copy) NSString *layout;
@end
@implementation AXBFocusRequest
@end
static NSMutableDictionary<NSNumber *, AXBFocusRequest *> *focusRequests;
static NSObject *focusRequestLock;
static uintptr_t nextFocusRequest;
static void ReadNativeFocus(void *parameter) {
    @autoreleasepool {
        AXBFocusRequest *request;
        @synchronized(focusRequestLock) { request = focusRequests[@(reinterpret_cast<uintptr_t>(parameter))]; }
        // 4D calls this outside PluginMain, on its main process: an exception here would end it.
        @try {
            if (request) request.result = request.layout ? AXBReadNativeLayout(request.nativeWindow, request.layout) : AXBNativeFocus(request.nativeWindow);
        } @catch (NSException *exception) {
            (void)exception;
        }
    }
}
extern "C" void PluginMain(PA_long32 selector, PA_PluginParameters parameters) {
    @autoreleasepool {
      // An exception must not unwind into 4D, which would end it. The command then returns its
      // default result, as an unknown one does.
      @try {
        switch (selector) {
            case kInitPlugin: {
                AXBHooksConfigure(PA_Get4DVersion());
                AXBMessagesSetCompiled(PA_IsCompiled(1) != 0);
                AXBInitialize();
                NSString *structure = StructurePath();
                AXBFormCatalogInitialize(structure);
                AXBWatcherInitialize(structure);
                AXBWhenActive(^{ AXBWatcherActivate(); });
                break;
            }
            case kServerInitPlugin: AXBHooksConfigure(PA_Get4DVersion()); AXBInitialize(); break;
            case kDeinitPlugin:
            case kServerDeinitPlugin: AXBWatcherShutdown();
                AXBFormCatalogShutdown();
                AXBAreaShutdown();
                AXBShutdown(); break;
            case 1: {
                PA_long32 windowID = PA_GetLongParameter(parameters, 1);
                NSInteger processID = PA_GetCurrentProcessNumber();
                NSString *sessionID = TextParameter(parameters, 2, 128);
                NSString *json = TextParameter(parameters, 3, AXBLimits::payload);
                sLONG_PTR native = PA_GetWindowPtr(reinterpret_cast<PA_WindowRef>(static_cast<intptr_t>(windowID)));
                if (PA_GetLastError() != eER_NoErr) native = 0;
                ReturnText(parameters, AXBExchange(windowID, processID, reinterpret_cast<void *>(native), sessionID, json));
                AXBAreaNoteOwnCycle(static_cast<PA_long32>(processID));
                break;
            }
            case 2: AXBDetach(TextParameter(parameters, 1, 128), PA_GetCurrentProcessNumber()); break;
            case 3: ReturnText(parameters, [NSString stringWithFormat:@"Accessibility Bridge %s; protocol 1; controls 1; focus 1; grids 1; rowStates 1; gridControls 1; cellFocus 1; gridHeaders 1; input 2; semantics 1; combos 1; checkboxes 1; adjustables 2; sessions 2; scrolling 1; areaLifecycle 1; buttonInput 1; tabs 1; stableIdentifiers 1; listSubforms 1; nativeWebComposition 1; nativeOutlines 1; nativeOutlineDisclosure 1; activation 1; refreshOnChange 1; changedObjects 2; formMetadata 1; autoWatch 1; compactGridRows 1; allowActions 1; lightAnswers 1; macOS; %@; %@; %@; %@", AXB_VERSION, AXBHooksDescription(), AXBActionsDescription(), AXBLightDescription(), AXBActivationDescription()]); break;
            case 4:
            case 7: {
                PA_long32 windowID = PA_GetLongParameter(parameters, 1);
                sLONG_PTR native = PA_GetWindowPtr(reinterpret_cast<PA_WindowRef>(static_cast<intptr_t>(windowID)));
                if (PA_GetLastError() != eER_NoErr) native = 0;
                static dispatch_once_t once;
                dispatch_once(&once, ^{ focusRequests = [NSMutableDictionary new]; focusRequestLock = [NSObject new]; });
                AXBFocusRequest *request = [AXBFocusRequest new];
                request.nativeWindow = reinterpret_cast<void *>(native);
                if (selector == 7) {
                    request.layout = TextParameter(parameters, 2, 4096);
                    if (!request.layout) { ReturnText(parameters, @"{\"ok\":false,\"error\":\"invalidLayoutRequest\"}"); break; }
                }
                uintptr_t identifier;
                @synchronized(focusRequestLock) { identifier = ++nextFocusRequest; focusRequests[@(identifier)] = request; }
                // SDK callback context is an opaque lookup key, never a stack
                // address. A delayed callback safely finds no pending request.
                // Hold no native lock while entering 4D's main-process bridge.
                PA_RunInMainProcess(ReadNativeFocus, reinterpret_cast<void *>(identifier));
                bool succeeded = PA_GetLastError() == eER_NoErr;
                @synchronized(focusRequestLock) { [focusRequests removeObjectForKey:@(identifier)]; }
                NSString *failure = selector == 7 ? @"{\"ok\":false,\"error\":\"nativeTabLayoutUnavailable\"}" : @"{\"ok\":false,\"error\":\"noNativeFocus\"}";
                ReturnText(parameters, succeeded && request.result ? request.result : failure);
                break;
            }
            case 5: {
                PA_long32 windowID = PA_GetLongParameter(parameters, 1);
                sLONG_PTR native = PA_GetWindowPtr(reinterpret_cast<PA_WindowRef>(static_cast<intptr_t>(windowID)));
                if (PA_GetLastError() != eER_NoErr) native = 0;
                ReturnText(parameters, AXBOpen(windowID, PA_GetCurrentProcessNumber(), reinterpret_cast<void *>(native)));
                AXBWatcherSessionOpened(windowID);
                break;
            }
            case 6: AXBArea(parameters); break;
            case 8: PA_ReturnLong(parameters, AXBActivationIsActive() ? 1 : 0); break;
            case 9: PA_ReturnLong(parameters, AXBRefreshDue(TextParameter(parameters, 1, 128)) ? 1 : 0); break;
            case 10: ReturnText(parameters, AXBTakeChanges(TextParameter(parameters, 1, 128))); break;
            case 11: ReturnText(parameters, AXBFormCatalogMetadataJSON(PA_GetLongParameter(parameters, 1), TextParameter(parameters, 2, 512))); break;
            case 12: ReturnText(parameters, AXBWatcherHandleCommand(TextParameter(parameters, 1, 64), PA_GetLongParameter(parameters, 2))); break;
            default: break;
        }
      } @catch (NSException *exception) {
        (void)exception;
      }
    }
}
