// Drives a page the way Safari 7's SnapshotFetcher does: a context of its own, a page group whose preferences are
// replaced once the WKView exists, and Private Browsing turned on when the first response arrives.
#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import <objc/message.h>

typedef const void *WKTypeRef;

// Looked up by name, so the same binary runs against whichever WebKit2 the process loaded.
static void *lookUp(const char *name)
{
    void *symbol = dlsym(RTLD_DEFAULT, name);
    if (!symbol) {
        fprintf(stderr, "missing %s\n", name);
        exit(2);
    }
    return symbol;
}
#define WK(result, name, ...) ((result (*)(__VA_ARGS__))lookUp(#name))

typedef struct {
    int version;
    const void *clientInfo;
    void (*decidePolicyForNavigationAction)(WKTypeRef, WKTypeRef, uint32_t, uint32_t, int32_t, WKTypeRef, WKTypeRef, WKTypeRef, const void *);
    void (*decidePolicyForNewWindowAction)(WKTypeRef, WKTypeRef, uint32_t, uint32_t, int32_t, WKTypeRef, WKTypeRef, WKTypeRef, WKTypeRef, const void *);
    void (*decidePolicyForResponse)(WKTypeRef, WKTypeRef, WKTypeRef, WKTypeRef, WKTypeRef, WKTypeRef, const void *);
    void (*unableToImplementPolicy)(WKTypeRef, WKTypeRef, WKTypeRef, WKTypeRef, const void *);
} PagePolicyClientV0;

static WKTypeRef group;

static WKTypeRef createString(const char *characters)
{
    return WK(WKTypeRef, WKStringCreateWithUTF8CString, const char *)(characters);
}

static void replaceGroupPreferences(bool privateBrowsing)
{
    WKTypeRef preferences = WK(WKTypeRef, WKPreferencesCreate, void)();
    WK(void, WKPreferencesSetPrivateBrowsingEnabled, WKTypeRef, bool)(preferences, privateBrowsing);
    WK(void, WKPageGroupSetPreferences, WKTypeRef, WKTypeRef)(group, preferences);
    WK(void, WKRelease, WKTypeRef)(preferences);
}

static void decidePolicyForNavigationAction(WKTypeRef page, WKTypeRef frame, uint32_t type, uint32_t modifiers, int32_t button, WKTypeRef request, WKTypeRef listener, WKTypeRef userData, const void *info)
{
    WK(void, WKFramePolicyListenerUse, WKTypeRef)(listener);
}

static void decidePolicyForResponse(WKTypeRef page, WKTypeRef frame, WKTypeRef response, WKTypeRef request, WKTypeRef listener, WKTypeRef userData, const void *info)
{
    replaceGroupPreferences(true);
    WK(WKTypeRef, WKRetain, WKTypeRef)(listener);
    CFRunLoopPerformBlock(CFRunLoopGetCurrent(), kCFRunLoopCommonModes, ^{
        WK(void, WKFramePolicyListenerUse, WKTypeRef)(listener);
        WK(void, WKRelease, WKTypeRef)(listener);
    });
}

static bool waitForTitle(WKTypeRef page, NSString *expected)
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60];
    while ([deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        WKTypeRef title = WK(WKTypeRef, WKPageCopyTitle, WKTypeRef)(page);
        NSString *text = title ? [(id)WK(CFStringRef, WKStringCopyCFString, CFAllocatorRef, WKTypeRef)(NULL, title) autorelease] : @"";
        if (title)
            WK(void, WKRelease, WKTypeRef)(title);
        if ([text isEqualToString:expected])
            return true;
    }
    return false;
}

static id createView(WKTypeRef context)
{
    id view = ((id (*)(id, SEL, NSRect, WKTypeRef, WKTypeRef))objc_msgSend)([NSClassFromString(@"WKView") alloc],
        NSSelectorFromString(@"initWithFrame:contextRef:pageGroupRef:"), NSMakeRect(0, 0, 320, 240), context, group);
    replaceGroupPreferences(false);
    return view;
}

static WKTypeRef pageOf(id view)
{
    return ((WKTypeRef (*)(id, SEL))objc_msgSend)(view, NSSelectorFromString(@"pageRef"));
}

static bool loadAndWait(WKTypeRef page, const char *host, const char *port, const char *path, NSString *title)
{
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://%s:%s%s", host, port, path]];
    WKTypeRef request = WK(WKTypeRef, WKURLRequestCreateWithNSURLRequest, NSURLRequest *)([NSURLRequest requestWithURL:url]);
    WK(void, WKPageLoadURLRequest, WKTypeRef, WKTypeRef)(page, request);
    WK(void, WKRelease, WKTypeRef)(request);
    return waitForTitle(page, title);
}

// Two pages in turn, each closed before the next, as the fetcher works through its queue. Once in the private session, a
// page stays in the context's one process for that session.
static bool runSnapshotScenario(WKTypeRef context, const char *port)
{
    for (int i = 0; i < 2; ++i) {
        @autoreleasepool {
            id view = createView(context);
            PagePolicyClientV0 client = { 0, NULL, decidePolicyForNavigationAction, NULL, decidePolicyForResponse, NULL };
            WK(void, WKPageSetPagePolicyClient, WKTypeRef, const void *)(pageOf(view), &client);
            if (!loadAndWait(pageOf(view), "127.0.0.1", port, "/start", @"destination"))
                return false;
            pid_t process = WK(pid_t, WKPageGetProcessIdentifier, WKTypeRef)(pageOf(view));
            if (!loadAndWait(pageOf(view), "127.0.0.1", port, "/isolated", @"isolated"))
                return false;
            if (WK(pid_t, WKPageGetProcessIdentifier, WKTypeRef)(pageOf(view)) != process) {
                fprintf(stderr, "a page of a single-WebProcess context changed process for a cross-origin isolated response\n");
                return false;
            }
            WK(void, WKPageClose, WKTypeRef)(pageOf(view));
            [view release];
        }
    }
    return true;
}

// A tab in its own process leaves a site for Private Browsing, and a redirect outside Private Browsing leads back to
// the site, whose process the back/forward cache holds.
static bool runRedirectScenario(WKTypeRef context, const char *port)
{
    WK(void, WKContextSetProcessModel, WKTypeRef, uint32_t)(context, 1);
    WK(void, WKContextSetCacheModel, WKTypeRef, uint32_t)(context, 2);
    id view = createView(context);
    WKTypeRef page = pageOf(view);
    if (!loadAndWait(page, "127.0.0.1", port, "/first", @"first"))
        return false;
    replaceGroupPreferences(true);
    if (!loadAndWait(page, "localhost", port, "/second", @"second"))
        return false;
    replaceGroupPreferences(false);
    if (!loadAndWait(page, "localhost", port, "/redirect", @"third"))
        return false;
    WK(void, WKPageClose, WKTypeRef)(page);
    [view release];
    return true;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!dlopen("/System/Library/PrivateFrameworks/WebKit2.framework/WebKit2", RTLD_NOW | RTLD_GLOBAL)) {
            fprintf(stderr, "%s\n", dlerror());
            return 2;
        }
        WKTypeRef context = WK(WKTypeRef, WKContextCreate, void)();
        group = WK(WKTypeRef, WKPageGroupCreateWithIdentifier, WKTypeRef)(createString("private-session-process-swap"));
        bool passed = !strcmp(argv[2], "snapshot") ? runSnapshotScenario(context, argv[1]) : runRedirectScenario(context, argv[1]);
        return passed ? 0 : 1;
    }
}
