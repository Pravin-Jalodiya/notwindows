// Takes Windows programs out of the Dock when their last window is gone.
//
// To macOS, every Windows program is an app of its own. Wine gives it a Dock icon when it shows its first window and never
// takes that away again. Steam's loading window and main window belong to different programs, so it would keep two icons.
//
// notwindows loads this library into the Wine programs it starts, see DockIcons.swift. It hooks into two methods of Wine's
// Mac driver, and does nothing in a Wine that doesn't have them.

#import <AppKit/AppKit.h>
#import <Security/AuthSession.h>
#import <objc/runtime.h>

/// Wine's own way to take a window off the screen, whether it's hidden or closed.
static void (*orderOut)(id, SEL);
/// What Wine does before it shows a window. It puts a program that isn't in the Dock there, and in front of other apps.
static void (*enterDock)(id, SEL, BOOL);

static BOOL hasLeftDock, isCheckPending;

// Many Wine programs never load AppKit, so this doesn't link to it.
static NSApplication *app(void) { return [objc_getClass("NSApplication") sharedApplication]; }

/// A program that is in front stays: it may be between two windows. So does one with a minimised window or hidden with ⌘H,
/// because its Dock icon is the way back to it.
static void leaveDock(void *unused) {
    isCheckPending = NO;
    if (app().activationPolicy != NSApplicationActivationPolicyRegular || app().isActive || app().isHidden) return;
    for (NSWindow *window in app().windows) {
        if ([window isKindOfClass:objc_getClass("WineWindow")] && (window.isVisible || window.isMiniaturized)) return;
    }
    hasLeftDock = [app() setActivationPolicy:NSApplicationActivationPolicyAccessory];
}

/// Waits a moment, so a program that swaps one window for another keeps its icon.
static void leaveDockSoon(void) {
    if (isCheckPending) return;
    isCheckPending = YES;
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), NULL, leaveDock);
}

static void orderOutAndLeave(id window, SEL selector) {
    orderOut(window, selector);
    leaveDockSoon();
}

/// Puts the icon back before Wine finds it missing. Wine would take this for the program's first window and bring it in
/// front of whatever is being played.
static void returnToDock(id controller, SEL selector, BOOL activates) {
    if (hasLeftDock) [app() setActivationPolicy:NSApplicationActivationPolicyRegular];
    hasLeftDock = NO;
    enterDock(controller, selector, activates);
}

static void didResignActive(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info) {
    leaveDockSoon();
}

/// Hooks into both methods, or neither.
static void hookIntoDriver(void) {
    Class controller = objc_getClass("WineApplicationController");
    Method hide = class_getInstanceMethod(objc_getClass("WineWindow"), sel_registerName("doOrderOut"));
    Method show = class_getInstanceMethod(controller, sel_registerName("transformProcessToForeground:"));
    // Without the argument in older versions.
    if (!show) show = class_getInstanceMethod(controller, sel_registerName("transformProcessToForeground"));
    if (!hide || !show || orderOut) return;
    orderOut = (void (*)(id, SEL))method_setImplementation(hide, (IMP)orderOutAndLeave);
    enterDock = (void (*)(id, SEL, BOOL))method_setImplementation(show, (IMP)returnToDock);
    // AppKit's notifications arrive here too.
    CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), NULL, didResignActive, CFSTR("NSApplicationDidResignActiveNotification"),
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}

/// Wine's Mac driver starts by asking this, to see whether there is a screen, so it's the moment to hook in. A constructor
/// would be more usual, but CrossOver's loader doesn't run those.
static OSStatus sessionGetInfo(SecuritySessionId session, SecuritySessionId *identifier, SessionAttributeBits *attributes) {
    hookIntoDriver();
    return SessionGetInfo(session, identifier, attributes);
}

/// Has macOS call the function above wherever the program calls SessionGetInfo.
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement, *original; } interpose = {sessionGetInfo, SessionGetInfo};
