// An IOHIDManager client opens a gamepad another process has seized, and the seize then ends.
// Modern IOHIDDeviceOpen semantics: reports sent during the seize are dropped, and reports sent
// after it are delivered without the client doing anything, also when the seize ends while the
// manager is unscheduled and the client schedules it again. Run without the polyfill, 10.9 leaves
// the device closed and its input queue stuck behind the report that arrived during the seize.
// Separately, a device the client closed stays closed when the manager is rescheduled.
//
// The virtual device needs root: the test runs its device helper through `sudo -n` and skips when
// that is refused.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hid/IOHIDKeys.h>
#include <IOKit/hid/IOHIDManager.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

typedef struct __IOHIDUserDevice *IOHIDUserDeviceRef;
extern IOHIDUserDeviceRef IOHIDUserDeviceCreate(CFAllocatorRef, CFDictionaryRef);
extern IOReturn IOHIDUserDeviceHandleReport(IOHIDUserDeviceRef, uint8_t *, CFIndex);

// The 360Controller driver's wired Xbox 360 descriptor: a 20-byte report whose fourth byte holds
// buttons 5, 6, 11 and 1-4 in bits 0-2 and 4-7.
static const uint8_t descriptor[] = {
    0x05, 0x01, 0x09, 0x05, 0xa1, 0x01, 0xa1, 0x00,
    0x75, 0x08, 0x95, 0x01, 0x81, 0x01,
    0x75, 0x08, 0x95, 0x01, 0x05, 0x01, 0x09, 0x3b, 0x81, 0x01,
    0x05, 0x09,
    0x19, 0x0c, 0x29, 0x0f, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x04, 0x81, 0x02,
    0x19, 0x09, 0x29, 0x0a, 0x95, 0x02, 0x81, 0x02,
    0x19, 0x07, 0x29, 0x08, 0x95, 0x02, 0x81, 0x02,
    0x19, 0x05, 0x29, 0x06, 0x95, 0x02, 0x81, 0x02,
    0x09, 0x0b, 0x95, 0x01, 0x81, 0x02,
    0x75, 0x01, 0x95, 0x01, 0x81, 0x01,
    0x19, 0x01, 0x29, 0x04, 0x75, 0x01, 0x95, 0x04, 0x81, 0x02,
    0x05, 0x01, 0x09, 0x32, 0x09, 0x35, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02,
    0x16, 0x00, 0x80, 0x26, 0xff, 0x7f, 0x09, 0x30, 0x09, 0x31, 0x09, 0x33, 0x09, 0x34, 0x75, 0x10, 0x95, 0x04, 0x81, 0x02,
    0x75, 0x08, 0x95, 0x06, 0x81, 0x01,
    0xc0, 0xc0,
};

// pid.codes' test vendor and product, so nothing else on the host matches.
static CFMutableDictionaryRef productMatching(void)
{
    CFMutableDictionaryRef matching = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    int vendorID = 0x1209, productID = 0x0001;
    CFNumberRef vendor = CFNumberCreate(NULL, kCFNumberIntType, &vendorID);
    CFNumberRef product = CFNumberCreate(NULL, kCFNumberIntType, &productID);
    CFDictionarySetValue(matching, CFSTR(kIOHIDVendorIDKey), vendor);
    CFDictionarySetValue(matching, CFSTR(kIOHIDProductIDKey), product);
    CFRelease(vendor);
    CFRelease(product);
    return matching;
}

// Helper: the virtual device. Each byte read from stdin is sent as the report's button byte.
static int runDevice(void)
{
    CFMutableDictionaryRef properties = productMatching();
    CFDataRef data = CFDataCreate(NULL, descriptor, sizeof(descriptor));
    CFDictionarySetValue(properties, CFSTR(kIOHIDReportDescriptorKey), data);
    CFDictionarySetValue(properties, CFSTR(kIOHIDProductKey), CFSTR("AquaWebKit seized-open probe"));
    IOHIDUserDeviceRef device = IOHIDUserDeviceCreate(NULL, properties);
    if (!device)
        return 1;
    uint8_t buttons;
    while (read(0, &buttons, 1) == 1) {
        uint8_t report[20] = { 0x00, 0x14, 0x00, buttons };
        IOHIDUserDeviceHandleReport(device, report, sizeof(report));
    }
    CFRelease(device);
    return 0;
}

// Helper: seizes the device until stdin closes.
static int runSeizer(void)
{
    IOHIDManagerRef manager = IOHIDManagerCreate(NULL, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(manager, productMatching());
    IOReturn result = IOHIDManagerOpen(manager, kIOHIDOptionsTypeSeizeDevice);
    if (result != kIOReturnSuccess) {
        fprintf(stderr, "seize open 0x%x\n", result);
        return 1;
    }
    write(1, "s", 1);
    char byte;
    while (read(0, &byte, 1) == 1) { }
    return 0;
}

static pid_t spawnHelper(char *const argv[], int *toChild, int *fromChild)
{
    int in[2], out[2];
    pipe(in);
    pipe(out);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, in[0], 0);
    posix_spawn_file_actions_adddup2(&actions, out[1], 1);
    posix_spawn_file_actions_addclose(&actions, in[1]);
    posix_spawn_file_actions_addclose(&actions, out[0]);
    pid_t pid;
    if (posix_spawnp(&pid, argv[0], &actions, NULL, argv, environ))
        pid = -1;
    posix_spawn_file_actions_destroy(&actions);
    close(in[0]);
    close(out[1]);
    *toChild = in[1];
    if (fromChild)
        *fromChild = out[0];
    else
        close(out[0]);
    return pid;
}

static bool deviceExists(void)
{
    IOHIDManagerRef manager = IOHIDManagerCreate(NULL, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(manager, productMatching());
    CFSetRef devices = IOHIDManagerCopyDevices(manager);
    bool exists = devices && CFSetGetCount(devices);
    if (devices)
        CFRelease(devices);
    CFRelease(manager);
    return exists;
}

static int pressed[5];

static void valueCallback(void *context, IOReturn result, void *sender, IOHIDValueRef value)
{
    (void)context;
    (void)result;
    (void)sender;
    IOHIDElementRef element = IOHIDValueGetElement(value);
    uint32_t usage = IOHIDElementGetUsage(element);
    if (IOHIDElementGetUsagePage(element) == kHIDPage_Button && usage >= 1 && usage <= 4 && IOHIDValueGetIntegerValue(value))
        pressed[usage]++;
}

static void spin(double seconds)
{
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false);
}

static void press(int deviceInput, int button)
{
    uint8_t down = (uint8_t)(1 << (button + 3)), up = 0;
    write(deviceInput, &down, 1);
    spin(0.3);
    write(deviceInput, &up, 1);
    spin(0.3);
}

static IOHIDManagerRef createManager(void)
{
    IOHIDManagerRef manager = IOHIDManagerCreate(NULL, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(manager, productMatching());
    IOHIDManagerRegisterInputValueCallback(manager, valueCallback, NULL);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    return manager;
}

static void destroyManager(IOHIDManagerRef manager)
{
    IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    IOHIDManagerClose(manager, kIOHIDOptionsTypeNone);
    CFRelease(manager);
}

static int seizeCase(const char *self, int deviceInput, bool pressDuringSeize, bool releaseWhileUnscheduled, bool withoutPolyfill)
{
    memset(pressed, 0, sizeof(pressed));

    int seizerInput, seizerOutput;
    char *seizerArgv[] = { (char *)self, "--seizer", NULL };
    pid_t seizerPid = spawnHelper(seizerArgv, &seizerInput, &seizerOutput);
    char ready;
    if (read(seizerOutput, &ready, 1) != 1) {
        printf("FAIL: the seizer did not seize the device\n");
        return 1;
    }

    IOHIDManagerRef manager = createManager();
    IOReturn openResult = IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone);
    spin(0.3);

    if (pressDuringSeize)
        press(deviceInput, 1);

    if (releaseWhileUnscheduled)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    close(seizerInput);
    waitpid(seizerPid, NULL, 0);
    close(seizerOutput);
    spin(0.5);
    if (releaseWhileUnscheduled) {
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        spin(0.3);
    }
    press(deviceInput, 2);

    bool delivered = pressed[2] == 1;
    printf("%s, %s report during the seize, seize ended %s: open 0x%x, button 2 after the seize %d, button 1 during the seize %d\n",
        withoutPolyfill ? "without polyfill" : "with polyfill", pressDuringSeize ? "a" : "no",
        releaseWhileUnscheduled ? "while unscheduled" : "while scheduled", openResult, pressed[2], pressed[1]);

    int failures = 0;
    if (openResult != kIOReturnExclusiveAccess) {
        printf("FAIL: the manager open did not report the seize\n");
        ++failures;
    }
    if (pressed[1]) {
        printf("FAIL: a report sent during the seize was delivered\n");
        ++failures;
    }
    if (withoutPolyfill) {
        if (delivered) {
            printf("FAIL: 10.9 delivered input after the seize without the polyfill; the probe no longer detects the defect\n");
            ++failures;
        }
    } else if (!delivered) {
        printf("FAIL: no input after the seize ended\n");
        ++failures;
    }

    destroyManager(manager);
    return failures;
}

// A device the client closed on its own stays closed when the manager is unscheduled and scheduled again.
static int closedDeviceCase(bool withoutPolyfill)
{
    IOHIDManagerRef manager = createManager();
    IOReturn openResult = IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone);
    spin(0.3);

    CFSetRef devices = IOHIDManagerCopyDevices(manager);
    const void *value = NULL;
    if (devices && CFSetGetCount(devices) == 1)
        CFSetGetValues(devices, &value);
    IOHIDDeviceRef device = (IOHIDDeviceRef)value;
    if (!device) {
        printf("FAIL: the manager does not hold exactly the probe device\n");
        return 1;
    }

    CFArrayRef elements = IOHIDDeviceCopyMatchingElements(device, NULL, kIOHIDOptionsTypeNone);
    IOHIDElementRef button = NULL;
    for (CFIndex i = 0; elements && i < CFArrayGetCount(elements); ++i) {
        IOHIDElementRef element = (IOHIDElementRef)CFArrayGetValueAtIndex(elements, i);
        if (IOHIDElementGetUsagePage(element) == kHIDPage_Button && IOHIDElementGetUsage(element) == 1)
            button = element;
    }

    IOHIDDeviceClose(device, kIOHIDOptionsTypeNone);
    IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    spin(0.3);

    IOHIDValueRef current = NULL;
    IOReturn readResult = button ? IOHIDDeviceGetValue(device, button, &current) : kIOReturnError;
    printf("%s, device closed by the client, manager rescheduled: open 0x%x, read 0x%x\n",
        withoutPolyfill ? "without polyfill" : "with polyfill", openResult, readResult);

    int failures = 0;
    if (openResult != kIOReturnSuccess || readResult != kIOReturnNotOpen) {
        printf("FAIL: the closed device was not left closed\n");
        ++failures;
    }

    if (elements)
        CFRelease(elements);
    CFRelease(devices);
    destroyManager(manager);
    return failures;
}

int main(int argc, char **argv)
{
    if (argc > 1 && !strcmp(argv[1], "--device"))
        return runDevice();
    if (argc > 1 && !strcmp(argv[1], "--seizer"))
        return runSeizer();
    bool withoutPolyfill = argc > 1 && !strcmp(argv[1], "--without-polyfill");

    int deviceInput;
    char *deviceArgv[] = { "sudo", "-n", argv[0], "--device", NULL };
    pid_t devicePid = spawnHelper(deviceArgv, &deviceInput, NULL);
    for (int i = 0; i < 50 && !deviceExists(); ++i)
        usleep(100000);
    if (!deviceExists()) {
        printf("SKIP: the virtual HID device needs `sudo -n`\n");
        return 0;
    }

    int failures = 0;
    failures += seizeCase(argv[0], deviceInput, true, false, withoutPolyfill);
    failures += seizeCase(argv[0], deviceInput, false, false, withoutPolyfill);
    failures += seizeCase(argv[0], deviceInput, true, true, withoutPolyfill);
    failures += closedDeviceCase(withoutPolyfill);

    close(deviceInput);
    waitpid(devicePid, NULL, 0);
    return failures ? 1 : 0;
}
