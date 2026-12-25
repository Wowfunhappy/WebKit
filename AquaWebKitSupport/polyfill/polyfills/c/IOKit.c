// IOKit: entry points and constants modern WebKit references that 10.9's IOKit does not export.
#include "wk_polyfill.h"

#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stdint.h>

// kIOMainPortDefault (12.0) is the current name of kIOMasterPortDefault, which 10.9 does ship. Both
// are the same value — MACH_PORT_NULL, the "use the default master port" sentinel IOKit resolves
// internally — so the rename is the whole of the difference.
WK_POLYFILL_CONST("IOKit", mach_port_t, kIOMainPortDefault, 0);

// IOMainPort (the macOS 12.0 rename of IOMasterPort) has no 10.9 runtime symbol; forward to
// IOMasterPort, which 10.9 ships. Both are declared in the 26.1 SDK's IOKitLib.h, so WebCore can call
// the upstream IOMainPort name unchanged (platform/graphics/mac/GraphicsChecksMac.cpp).
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
WK_SYSTEM_FN("IOKit", kern_return_t, IOMasterPort, (mach_port_t, mach_port_t *));
WK_POLYFILL_ABSENT("IOKit", kern_return_t, IOMainPort, (mach_port_t bootstrapPort, mach_port_t *mainPort))
{
    return WK_SYSTEM(IOMasterPort)(bootstrapPort, mainPort);
}
#pragma clang diagnostic pop

// ---------------------------------------------------------------------------------------------------
// IOKit HID event system client (newer HID API) — used to read the pointer scroll-acceleration curve.
// Absent on 10.9; returning null/no-op leaves WebKit on the default acceleration curve.
// ---------------------------------------------------------------------------------------------------

WK_POLYFILL_ABSENT("IOKit", void, IOHIDEventSystemClientActivate, (void *client))
{
    (void)client;
}

WK_POLYFILL_ABSENT("IOKit", void *, IOHIDEventSystemClientCopyServiceForRegistryID, (void *client, uint64_t registryID))
{
    (void)client; (void)registryID;
    return NULL;
}

WK_POLYFILL_ABSENT("IOKit", void, IOHIDEventSystemClientSetDispatchQueue, (void *client, void *queue))
{
    (void)client; (void)queue;
}

// IOHIDEventGetScrollMomentum (10.9's IOKit lacks this one; the sibling IOHIDEvent accessors
// IOHIDEventGetFloatValue/GetTimeStamp/GetSenderID/GetType ARE present and link to the real
// symbols). Momentum-phase bits aren't reported through this API on 10.9; returning 0 (no bits)
// is the honest answer — scroll deltas still come through the present IOHIDEventGetFloatValue path.
WK_POLYFILL_ABSENT("IOKit", unsigned char, IOHIDEventGetScrollMomentum, (void *event))
{
    (void)event;
    return 0;
}

// ---------------------------------------------------------------------------------------------------
// IOHIDDeviceOpen on a device another process has seized. The modern open counts the device as
// opened: its reports are dropped while the seize lasts and delivered once the seizing client closes
// it. 10.9's open fails with kIOReturnExclusiveAccess and leaves the device closed, so it delivers no
// input after the seize ends. An IOHIDManager also starts the input queue of a device whose open
// failed; a report that reaches it during the seize can be neither read nor dropped, and the queue,
// which signals only when it goes from empty to non-empty, never signals again. A device whose open
// fails that way is watched until the seize ends, then opened with the options of the failed open,
// and its input queue drained by restating its input value matching, which empties the queue. The
// watch's interest notification resumes the device on the run loop it is scheduled on; one that
// arrives while the device is scheduled on none leaves the resume to the next schedule or open.
// ---------------------------------------------------------------------------------------------------

#include <IOKit/IOMessage.h>
#include <IOKit/hid/IOHIDManager.h>
#include <dispatch/dispatch.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdlib.h>

WK_SYSTEM_FN("IOKit", io_service_t, IOHIDDeviceGetService, (IOHIDDeviceRef));
WK_SYSTEM_FN("IOKit", CFSetRef, IOHIDManagerCopyDevices, (IOHIDManagerRef));
WK_SYSTEM_FN("IOKit", IONotificationPortRef, IONotificationPortCreate, (mach_port_t));
WK_SYSTEM_FN("IOKit", void, IONotificationPortSetDispatchQueue, (IONotificationPortRef, dispatch_queue_t));
WK_SYSTEM_FN("IOKit", kern_return_t, IOObjectRelease, (io_object_t));
WK_SYSTEM_FN("IOKit", kern_return_t, IOServiceAddInterestNotification, (IONotificationPortRef, io_service_t, const io_name_t, IOServiceInterestCallback, void *, io_object_t *));

typedef struct wk_hid_watch {
    struct wk_hid_watch *next;
    IOHIDDeviceRef device;
    uintptr_t token;
    io_object_t notification;
    IOOptionBits options;
    CFArrayRef managerMatching;
    CFRunLoopRef runLoop;
    CFStringRef mode;
} wk_hid_watch;

static pthread_mutex_t wk_hidWatchLock = PTHREAD_MUTEX_INITIALIZER;
static wk_hid_watch *wk_hidWatches;
static uintptr_t wk_hidLastWatchToken;

// Per-object state, held in an association so it ends with the object: a manager's open options,
// input value matching, run loop and device-matching callback; a device's own input value matching
// and run loop.
static const void *const wk_hidStateKey = &wk_hidStateKey;
#define WK_HID_OPEN_OPTIONS CFSTR("openOptions")
#define WK_HID_MATCHING CFSTR("inputValueMatching")
#define WK_HID_RUN_LOOP CFSTR("runLoop")
#define WK_HID_MODE CFSTR("runLoopMode")
#define WK_HID_MATCH_CALLBACK CFSTR("deviceMatchingCallback")

typedef struct {
    IOHIDDeviceCallback callback;
    void *context;
} wk_hid_callback;

static CFMutableDictionaryRef wk_hid_state(CFTypeRef object)
{
    CFMutableDictionaryRef state = (CFMutableDictionaryRef)(void *)objc_getAssociatedObject((id)(void *)object, wk_hidStateKey);
    if (!state) {
        state = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        objc_setAssociatedObject((id)(void *)object, wk_hidStateKey, (id)(void *)state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CFRelease(state);
    }
    return state;
}

static void wk_hid_set_run_loop(CFTypeRef object, CFRunLoopRef runLoop, CFStringRef mode)
{
    CFMutableDictionaryRef state = wk_hid_state(object);
    if (runLoop && mode) {
        CFDictionarySetValue(state, WK_HID_RUN_LOOP, runLoop);
        CFDictionarySetValue(state, WK_HID_MODE, mode);
    } else {
        CFDictionaryRemoveValue(state, WK_HID_RUN_LOOP);
        CFDictionaryRemoveValue(state, WK_HID_MODE);
    }
}

static void wk_hid_set_matching(CFTypeRef object, CFArrayRef multiple)
{
    CFDictionarySetValue(wk_hid_state(object), WK_HID_MATCHING, multiple ? (CFTypeRef)multiple : (CFTypeRef)kCFNull);
}

static CFArrayRef wk_hid_single_matching(CFDictionaryRef matching)
{
    return matching ? CFArrayCreate(NULL, (const void **)&matching, 1, &kCFTypeArrayCallBacks) : NULL;
}

static void wk_hid_watch_free(wk_hid_watch *watch)
{
    WK_SYSTEM(IOObjectRelease)(watch->notification);
    if (watch->managerMatching)
        CFRelease(watch->managerMatching);
    if (watch->runLoop)
        CFRelease(watch->runLoop);
    if (watch->mode)
        CFRelease(watch->mode);
    CFRelease(watch->device);
    free(watch);
}

static wk_hid_watch **wk_hid_watch_slot(IOHIDDeviceRef device)
{
    wk_hid_watch **slot = &wk_hidWatches;
    while (*slot && (*slot)->device != device)
        slot = &(*slot)->next;
    return slot;
}

static void wk_hid_unwatch(IOHIDDeviceRef device)
{
    pthread_mutex_lock(&wk_hidWatchLock);
    wk_hid_watch **slot = wk_hid_watch_slot(device);
    wk_hid_watch *watch = *slot;
    if (watch)
        *slot = watch->next;
    pthread_mutex_unlock(&wk_hidWatchLock);
    if (watch)
        wk_hid_watch_free(watch);
}

static void wk_hid_resume(IOHIDDeviceRef device);

static void wk_hid_interest(void *refcon, io_service_t service, natural_t messageType, void *messageArgument)
{
    (void)service;
    bool released = messageType == kIOMessageServiceWasClosed && ((uintptr_t)messageArgument & kIOHIDOptionsTypeSeizeDevice);
    bool terminated = messageType == kIOMessageServiceIsTerminated;
    if (!released && !terminated)
        return;

    pthread_mutex_lock(&wk_hidWatchLock);
    wk_hid_watch *watch = wk_hidWatches;
    while (watch && watch->token != (uintptr_t)refcon)
        watch = watch->next;
    IOHIDDeviceRef device = watch ? (IOHIDDeviceRef)CFRetain(watch->device) : NULL;
    CFRunLoopRef runLoop = watch && watch->runLoop ? (CFRunLoopRef)CFRetain(watch->runLoop) : NULL;
    CFStringRef mode = runLoop ? (CFStringRef)CFRetain(watch->mode) : NULL;
    pthread_mutex_unlock(&wk_hidWatchLock);
    if (!device)
        return;

    if (!runLoop) {
        if (terminated)
            wk_hid_unwatch(device);
        CFRelease(device);
        return;
    }

    CFRunLoopPerformBlock(runLoop, mode, ^{
        if (terminated)
            wk_hid_unwatch(device);
        else
            wk_hid_resume(device);
        CFRelease(device);
    });
    CFRunLoopWakeUp(runLoop);
    CFRelease(mode);
    CFRelease(runLoop);
}

static IONotificationPortRef wk_hid_notification_port(void)
{
    static IONotificationPortRef port;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        port = WK_SYSTEM(IONotificationPortCreate)(MACH_PORT_NULL);
        WK_SYSTEM(IONotificationPortSetDispatchQueue)(port, dispatch_queue_create("org.aquawebkit.hid-seize-watch", DISPATCH_QUEUE_SERIAL));
    });
    return port;
}

static void wk_hid_watch_device(IOHIDDeviceRef device, IOOptionBits options, CFArrayRef managerMatching, CFRunLoopRef runLoop, CFStringRef mode)
{
    pthread_mutex_lock(&wk_hidWatchLock);
    wk_hid_watch *watch = *wk_hid_watch_slot(device);
    if (watch) {
        if (!watch->runLoop && runLoop && mode) {
            watch->runLoop = (CFRunLoopRef)CFRetain(runLoop);
            watch->mode = (CFStringRef)CFRetain(mode);
        }
        pthread_mutex_unlock(&wk_hidWatchLock);
        return;
    }
    uintptr_t token = ++wk_hidLastWatchToken;
    pthread_mutex_unlock(&wk_hidWatchLock);

    io_object_t notification = IO_OBJECT_NULL;
    if (WK_SYSTEM(IOServiceAddInterestNotification)(wk_hid_notification_port(), WK_SYSTEM(IOHIDDeviceGetService)(device), kIOGeneralInterest, wk_hid_interest, (void *)token, &notification) != KERN_SUCCESS)
        return;

    watch = calloc(1, sizeof(*watch));
    watch->device = (IOHIDDeviceRef)CFRetain(device);
    watch->token = token;
    watch->notification = notification;
    watch->options = options;
    watch->managerMatching = managerMatching ? (CFArrayRef)CFRetain(managerMatching) : NULL;
    if (runLoop && mode) {
        watch->runLoop = (CFRunLoopRef)CFRetain(runLoop);
        watch->mode = (CFStringRef)CFRetain(mode);
    }
    pthread_mutex_lock(&wk_hidWatchLock);
    bool watchedMeanwhile = *wk_hid_watch_slot(device);
    if (!watchedMeanwhile) {
        watch->next = wk_hidWatches;
        wk_hidWatches = watch;
    }
    pthread_mutex_unlock(&wk_hidWatchLock);
    if (watchedMeanwhile)
        wk_hid_watch_free(watch);
}

static IOReturn wk_hid_open(IOHIDDeviceRef device, IOOptionBits options);
static void wk_hid_set_input_value_matching_multiple(IOHIDDeviceRef device, CFArrayRef multiple);

// Opens a watched device whose seize has ended, drains its input queue, and ends the watch.
static IOReturn wk_hid_open_watched(IOHIDDeviceRef device, IOOptionBits options)
{
    IOReturn result = wk_hid_open(device, options);
    if (result != kIOReturnSuccess)
        return result;

    pthread_mutex_lock(&wk_hidWatchLock);
    wk_hid_watch *watch = *wk_hid_watch_slot(device);
    CFArrayRef matching = watch && watch->managerMatching ? (CFArrayRef)CFRetain(watch->managerMatching) : NULL;
    pthread_mutex_unlock(&wk_hidWatchLock);
    if (!watch)
        return result;

    CFTypeRef deviceMatching = CFDictionaryGetValue(wk_hid_state(device), WK_HID_MATCHING);
    if (deviceMatching) {
        if (matching)
            CFRelease(matching);
        matching = deviceMatching == kCFNull ? NULL : (CFArrayRef)CFRetain(deviceMatching);
    }
    wk_hid_set_input_value_matching_multiple(device, matching);
    if (matching)
        CFRelease(matching);
    wk_hid_unwatch(device);
    return result;
}

// Moves a watch to the run loop its device is now scheduled on, or to none.
static void wk_hid_watch_set_run_loop(IOHIDDeviceRef device, CFRunLoopRef runLoop, CFStringRef mode)
{
    pthread_mutex_lock(&wk_hidWatchLock);
    wk_hid_watch *watch = *wk_hid_watch_slot(device);
    CFRunLoopRef oldRunLoop = watch ? watch->runLoop : NULL;
    CFStringRef oldMode = watch ? watch->mode : NULL;
    if (watch) {
        watch->runLoop = runLoop && mode ? (CFRunLoopRef)CFRetain(runLoop) : NULL;
        watch->mode = runLoop && mode ? (CFStringRef)CFRetain(mode) : NULL;
    }
    pthread_mutex_unlock(&wk_hidWatchLock);
    if (oldRunLoop)
        CFRelease(oldRunLoop);
    if (oldMode)
        CFRelease(oldMode);
}

static bool wk_hid_is_watched(IOHIDDeviceRef device, IOOptionBits *options)
{
    pthread_mutex_lock(&wk_hidWatchLock);
    wk_hid_watch *watch = *wk_hid_watch_slot(device);
    if (watch && options)
        *options = watch->options;
    pthread_mutex_unlock(&wk_hidWatchLock);
    return watch;
}

static void wk_hid_resume(IOHIDDeviceRef device)
{
    IOOptionBits options;
    if (wk_hid_is_watched(device, &options))
        wk_hid_open_watched(device, options);
}

// Opens a device for a client or a manager; a device seized by another process is watched.
static IOReturn wk_hid_settle(IOHIDDeviceRef device, IOOptionBits options, CFArrayRef managerMatching, CFRunLoopRef runLoop, CFStringRef mode)
{
    IOReturn result = wk_hid_is_watched(device, NULL) ? wk_hid_open_watched(device, options) : wk_hid_open(device, options);
    if (result == kIOReturnExclusiveAccess)
        wk_hid_watch_device(device, options, managerMatching, runLoop, mode);
    return result;
}

// Calls the function on each of a manager's devices.
static void wk_hid_apply_to_manager_devices(IOHIDManagerRef manager, void (*function)(IOHIDDeviceRef, void *), void *context)
{
    CFSetRef devices = WK_SYSTEM(IOHIDManagerCopyDevices)(manager);
    if (!devices)
        return;
    CFIndex count = CFSetGetCount(devices);
    const void **values = malloc(sizeof(void *) * (count ? count : 1));
    CFSetGetValues(devices, values);
    for (CFIndex i = 0; i < count; ++i)
        function((IOHIDDeviceRef)values[i], context);
    free(values);
    CFRelease(devices);
}

static void wk_hid_reschedule_watch(IOHIDDeviceRef device, void *manager)
{
    CFMutableDictionaryRef state = wk_hid_state((IOHIDManagerRef)manager);
    wk_hid_watch_set_run_loop(device, (CFRunLoopRef)CFDictionaryGetValue(state, WK_HID_RUN_LOOP), CFDictionaryGetValue(state, WK_HID_MODE));
    wk_hid_resume(device);
}

static void wk_hid_unschedule_watch(IOHIDDeviceRef device, void *context)
{
    (void)context;
    wk_hid_watch_set_run_loop(device, NULL, NULL);
}

static void wk_hid_unwatch_device(IOHIDDeviceRef device, void *context)
{
    (void)context;
    wk_hid_unwatch(device);
}

typedef struct {
    IOOptionBits options;
    CFArrayRef matching;
    CFRunLoopRef runLoop;
    CFStringRef mode;
} wk_hid_manager_open;

static void wk_hid_settle_device(IOHIDDeviceRef device, void *context)
{
    const wk_hid_manager_open *open = context;
    wk_hid_settle(device, open->options, open->matching, open->runLoop, open->mode);
}

static void wk_hid_settle_manager_devices(IOHIDManagerRef manager)
{
    CFMutableDictionaryRef state = wk_hid_state(manager);
    CFNumberRef openOptions = CFDictionaryGetValue(state, WK_HID_OPEN_OPTIONS);
    if (!openOptions)
        return;
    wk_hid_manager_open open = { 0, NULL, (CFRunLoopRef)CFDictionaryGetValue(state, WK_HID_RUN_LOOP), CFDictionaryGetValue(state, WK_HID_MODE) };
    CFNumberGetValue(openOptions, kCFNumberSInt32Type, &open.options);
    CFTypeRef matching = CFDictionaryGetValue(state, WK_HID_MATCHING);
    open.matching = matching == kCFNull ? NULL : (CFArrayRef)matching;
    wk_hid_apply_to_manager_devices(manager, wk_hid_settle_device, &open);
}

static void wk_hid_device_matched(void *context, IOReturn result, void *sender, IOHIDDeviceRef device)
{
    IOHIDManagerRef manager = (IOHIDManagerRef)context;
    CFMutableDictionaryRef state = wk_hid_state(manager);
    CFNumberRef openOptions = CFDictionaryGetValue(state, WK_HID_OPEN_OPTIONS);
    if (openOptions) {
        IOOptionBits options = 0;
        CFNumberGetValue(openOptions, kCFNumberSInt32Type, &options);
        CFTypeRef matching = CFDictionaryGetValue(state, WK_HID_MATCHING);
        wk_hid_settle(device, options, matching == kCFNull ? NULL : (CFArrayRef)matching,
            (CFRunLoopRef)CFDictionaryGetValue(state, WK_HID_RUN_LOOP), CFDictionaryGetValue(state, WK_HID_MODE));
    }

    CFDataRef callback = CFDictionaryGetValue(state, WK_HID_MATCH_CALLBACK);
    if (!callback)
        return;
    const wk_hid_callback *client = (const wk_hid_callback *)CFDataGetBytePtr(callback);
    if (client->callback)
        client->callback(client->context, result, sender, device);
}

WK_POLYFILL_REPLACES("IOKit", IOReturn, IOHIDDeviceOpen, (IOHIDDeviceRef device, IOOptionBits options))
{
    CFMutableDictionaryRef state = wk_hid_state(device);
    return wk_hid_settle(device, options, NULL, (CFRunLoopRef)CFDictionaryGetValue(state, WK_HID_RUN_LOOP), CFDictionaryGetValue(state, WK_HID_MODE));
}

static IOReturn wk_hid_open(IOHIDDeviceRef device, IOOptionBits options)
{
    return WK_ORIGINAL(IOHIDDeviceOpen)(device, options);
}

WK_POLYFILL_REPLACES("IOKit", IOReturn, IOHIDDeviceClose, (IOHIDDeviceRef device, IOOptionBits options))
{
    wk_hid_unwatch(device);
    return WK_ORIGINAL(IOHIDDeviceClose)(device, options);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDDeviceScheduleWithRunLoop, (IOHIDDeviceRef device, CFRunLoopRef runLoop, CFStringRef runLoopMode))
{
    wk_hid_set_run_loop(device, runLoop, runLoopMode);
    WK_ORIGINAL(IOHIDDeviceScheduleWithRunLoop)(device, runLoop, runLoopMode);
    wk_hid_watch_set_run_loop(device, runLoop, runLoopMode);
    wk_hid_resume(device);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDDeviceUnscheduleFromRunLoop, (IOHIDDeviceRef device, CFRunLoopRef runLoop, CFStringRef runLoopMode))
{
    wk_hid_set_run_loop(device, NULL, NULL);
    wk_hid_watch_set_run_loop(device, NULL, NULL);
    WK_ORIGINAL(IOHIDDeviceUnscheduleFromRunLoop)(device, runLoop, runLoopMode);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDDeviceSetInputValueMatchingMultiple, (IOHIDDeviceRef device, CFArrayRef multiple))
{
    wk_hid_set_matching(device, multiple);
    WK_ORIGINAL(IOHIDDeviceSetInputValueMatchingMultiple)(device, multiple);
}

static void wk_hid_set_input_value_matching_multiple(IOHIDDeviceRef device, CFArrayRef multiple)
{
    WK_ORIGINAL(IOHIDDeviceSetInputValueMatchingMultiple)(device, multiple);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDDeviceSetInputValueMatching, (IOHIDDeviceRef device, CFDictionaryRef matching))
{
    CFArrayRef multiple = wk_hid_single_matching(matching);
    wk_hid_set_matching(device, multiple);
    if (multiple)
        CFRelease(multiple);
    WK_ORIGINAL(IOHIDDeviceSetInputValueMatching)(device, matching);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDManagerSetInputValueMatchingMultiple, (IOHIDManagerRef manager, CFArrayRef multiple))
{
    wk_hid_set_matching(manager, multiple);
    WK_ORIGINAL(IOHIDManagerSetInputValueMatchingMultiple)(manager, multiple);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDManagerSetInputValueMatching, (IOHIDManagerRef manager, CFDictionaryRef matching))
{
    CFArrayRef multiple = wk_hid_single_matching(matching);
    wk_hid_set_matching(manager, multiple);
    if (multiple)
        CFRelease(multiple);
    WK_ORIGINAL(IOHIDManagerSetInputValueMatching)(manager, matching);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDManagerRegisterDeviceMatchingCallback, (IOHIDManagerRef manager, IOHIDDeviceCallback callback, void *context))
{
    wk_hid_callback client = { callback, context };
    CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&client, sizeof(client));
    CFDictionarySetValue(wk_hid_state(manager), WK_HID_MATCH_CALLBACK, data);
    CFRelease(data);
    WK_ORIGINAL(IOHIDManagerRegisterDeviceMatchingCallback)(manager, wk_hid_device_matched, manager);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDManagerScheduleWithRunLoop, (IOHIDManagerRef manager, CFRunLoopRef runLoop, CFStringRef runLoopMode))
{
    wk_hid_set_run_loop(manager, runLoop, runLoopMode);
    WK_ORIGINAL(IOHIDManagerScheduleWithRunLoop)(manager, runLoop, runLoopMode);
    wk_hid_apply_to_manager_devices(manager, wk_hid_reschedule_watch, manager);
}

WK_POLYFILL_REPLACES("IOKit", void, IOHIDManagerUnscheduleFromRunLoop, (IOHIDManagerRef manager, CFRunLoopRef runLoop, CFStringRef runLoopMode))
{
    wk_hid_set_run_loop(manager, NULL, NULL);
    wk_hid_apply_to_manager_devices(manager, wk_hid_unschedule_watch, NULL);
    WK_ORIGINAL(IOHIDManagerUnscheduleFromRunLoop)(manager, runLoop, runLoopMode);
}

WK_POLYFILL_REPLACES("IOKit", IOReturn, IOHIDManagerOpen, (IOHIDManagerRef manager, IOOptionBits options))
{
    CFMutableDictionaryRef state = wk_hid_state(manager);
    if (!CFDictionaryContainsKey(state, WK_HID_MATCH_CALLBACK))
        WK_ORIGINAL(IOHIDManagerRegisterDeviceMatchingCallback)(manager, wk_hid_device_matched, manager);
    IOReturn result = WK_ORIGINAL(IOHIDManagerOpen)(manager, options);
    CFNumberRef openOptions = CFNumberCreate(NULL, kCFNumberSInt32Type, &options);
    CFDictionarySetValue(state, WK_HID_OPEN_OPTIONS, openOptions);
    CFRelease(openOptions);
    wk_hid_settle_manager_devices(manager);
    return result;
}

WK_POLYFILL_REPLACES("IOKit", IOReturn, IOHIDManagerClose, (IOHIDManagerRef manager, IOOptionBits options))
{
    CFDictionaryRemoveValue(wk_hid_state(manager), WK_HID_OPEN_OPTIONS);
    wk_hid_apply_to_manager_devices(manager, wk_hid_unwatch_device, NULL);
    return WK_ORIGINAL(IOHIDManagerClose)(manager, options);
}
