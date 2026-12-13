// A WebKit2 C API host of the 10.9 kind: WKContextCreateWithInjectedBundlePath and a WKView on that context.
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

static WKTypeRef createString(const char *characters)
{
    return WK(WKTypeRef, WKStringCreateWithUTF8CString, const char *)(characters);
}

static bool loadAndWait(WKTypeRef page, NSString *url)
{
    WK(void, WKPageLoadURLRequest, WKTypeRef, WKTypeRef)(page, WK(WKTypeRef, WKURLRequestCreateWithNSURLRequest, NSURLRequest *)([NSURLRequest requestWithURL:[NSURL URLWithString:url]]));
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
    bool sawOtherTitle = false;
    while ([deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        WKTypeRef title = WK(WKTypeRef, WKPageCopyTitle, WKTypeRef)(page);
        NSString *text = title ? [(id)WK(CFStringRef, WKStringCopyCFString, CFAllocatorRef, WKTypeRef)(NULL, title) autorelease] : @"";
        if (![text isEqualToString:@"loaded"])
            sawOtherTitle = true;
        else if (sawOtherTitle)
            return true;
    }
    return false;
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
        WKTypeRef context = WK(WKTypeRef, WKContextCreateWithInjectedBundlePath, WKTypeRef)(createString(argv[2]));
        WKTypeRef group = WK(WKTypeRef, WKPageGroupCreateWithIdentifier, WKTypeRef)(createString("legacy-bundle-response-fields"));
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(40, 40, 320, 240) styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
        id view = ((id (*)(id, SEL, NSRect, WKTypeRef, WKTypeRef))objc_msgSend)([NSClassFromString(@"WKView") alloc],
            NSSelectorFromString(@"initWithFrame:contextRef:pageGroupRef:"), NSMakeRect(0, 0, 320, 240), context, group);
        [[window contentView] addSubview:view];
        [window orderFront:nil];
        WKTypeRef page = ((WKTypeRef (*)(id, SEL))objc_msgSend)(view, NSSelectorFromString(@"pageRef"));
        NSString *base = [NSString stringWithFormat:@"http://127.0.0.1:%s", argv[1]];
        if (!loadAndWait(page, [base stringByAppendingString:@"/page1"]) || !loadAndWait(page, [base stringByAppendingString:@"/page2"]))
            return 1;
    }
    return 0;
}
