// An injected bundle that keeps its own cookie store, as StoreJavaScript.framework's StoreWebBundle does:
// it reads Set-Cookie from each response and sends its cookies in a Cookie field it writes itself.
#import <Foundation/Foundation.h>

typedef const void *WKTypeRef;
extern WKTypeRef WKURLRequestCreateWithNSURLRequest(NSURLRequest *);
extern NSURLRequest *WKURLRequestCopyNSURLRequest(WKTypeRef);
extern NSURLResponse *WKURLResponseCopyNSURLResponse(WKTypeRef);
extern void WKBundleSetClient(WKTypeRef, void *);
extern void WKBundlePageSetResourceLoadClient(WKTypeRef, void *);

struct BundleClientV0 {
    int version;
    const void *clientInfo;
    void (*didCreatePage)(WKTypeRef, WKTypeRef, const void *);
    void *willDestroyPage;
    void *didInitializePageGroup;
    void *didReceiveMessage;
};

struct ResourceLoadClientV0 {
    int version;
    const void *clientInfo;
    void *didInitiateLoadForResource;
    WKTypeRef (*willSendRequestForFrame)(WKTypeRef, WKTypeRef, uint64_t, WKTypeRef, WKTypeRef, const void *);
    void (*didReceiveResponseForResource)(WKTypeRef, WKTypeRef, uint64_t, WKTypeRef, const void *);
    void *didReceiveContentLengthForResource;
    void *didFinishLoadForResource;
    void *didFailLoadForResource;
};

static NSString *storedCookie = @"none";

static WKTypeRef willSendRequest(WKTypeRef page, WKTypeRef frame, uint64_t identifier, WKTypeRef request, WKTypeRef redirectResponse, const void *clientInfo)
{
    NSMutableURLRequest *changed = [[WKURLRequestCopyNSURLRequest(request) autorelease] mutableCopy];
    [changed setHTTPShouldHandleCookies:NO];
    [changed setValue:[NSString stringWithFormat:@"bundle_store=%@", storedCookie] forHTTPHeaderField:@"Cookie"];
    WKTypeRef result = WKURLRequestCreateWithNSURLRequest(changed);
    [changed release];
    return result;
}

static void didReceiveResponse(WKTypeRef page, WKTypeRef frame, uint64_t identifier, WKTypeRef response, const void *clientInfo)
{
    NSURLResponse *received = [WKURLResponseCopyNSURLResponse(response) autorelease];
    if (![received isKindOfClass:[NSHTTPURLResponse class]])
        return;
    NSString *field = [[(NSHTTPURLResponse *)received allHeaderFields] objectForKey:@"Set-Cookie"];
    if ([field hasPrefix:@"server_cookie=1"])
        storedCookie = @"server_cookie_seen";
}

static void didCreatePage(WKTypeRef bundle, WKTypeRef page, const void *clientInfo)
{
    static struct ResourceLoadClientV0 client;
    client.willSendRequestForFrame = willSendRequest;
    client.didReceiveResponseForResource = didReceiveResponse;
    WKBundlePageSetResourceLoadClient(page, &client);
}

void WKBundleInitialize(WKTypeRef bundle, WKTypeRef initializationUserData)
{
    static struct BundleClientV0 client;
    client.didCreatePage = didCreatePage;
    WKBundleSetClient(bundle, &client);
}
