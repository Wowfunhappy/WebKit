/*
 * Copyright (C) 2014-2025 Apple Inc. All rights reserved.
 * Copyright (C) 2026 Wowfunhappy. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */
#include "config.h"
#include "CocoaCurlTransfer.h"
#include "CocoaCurlContentDecoder.h"
#include "CocoaCurlClientHello.h"
#include "BlobRegistryImpl.h"
#include "PlatformStrategies.h"
#include "HTTPParsers.h"
#include "ResourceError.h"
#include "SharedBuffer.h"
#include "WebCoreURLResponse.h"
#include "CacheValidation.h"
#include "HTTPStatusCodes.h"
#include "NetworkStorageSession.h"
#include <Foundation/Foundation.h>
#include <wtf/NumberOfCores.h>
#include <wtf/WorkerPool.h>
#include <wtf/BlockPtr.h>
#include <wtf/darwin/DispatchExtras.h>
#include <wtf/Scope.h>
#include <wtf/cocoa/TypeCastsCocoa.h>
#include <wtf/text/MakeString.h>
#include <wtf/FileHandle.h>
#include <wtf/FileSystem.h>
#include <wtf/WorkQueue.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/text/StringToIntegerConversion.h>
#include <arpa/inet.h>
#include <cerrno>
#include <cmath>

// preserve Cocoa's preferred HTTP language; NSLocale's full fallback list is not the wire preference.
extern "C" CFStringRef _CFNetworkCopyPreferredLanguageCode(void);
// 10.9 takes a fourth argument, which CFNetwork's own stores (CFXURLCache::addCachedResponseForRequest) pass as null.
extern "C" void CFURLCacheAddCachedResponseForRequest(CFURLCacheRef, CFCachedURLResponseRef, CFURLRequestRef, const void*);

// curl framing, upload streams and TLS are independent of a Cocoa loader's policy client.
// CFNetwork's native conversion preserves FormDataStreamCFNet's { domain: 0, error: -43 }.
extern "C" CFErrorRef _CFErrorCreateWithStreamError(CFAllocatorRef, CFStreamError*);

@interface NSURLCache (CocoaCurlStorageSession)
- (instancetype)_initWithExistingCFURLCache:(CFURLCacheRef)cache;
@end

namespace WebCore {
static std::optional<uint64_t> cocoaCurlUploadElementLength(const FormDataElement&, int& failureErrno);

// The language tag in the shape a browser sends it: the region subtag in capitals, and the
// language alone behind it as the next acceptable match.
static String cocoaCurlAcceptLanguage(const String& preferred)
{
    auto subtags = preferred.split('-');
    if (subtags.size() < 2)
        return preferred;
    if (subtags.last().length() == 2)
        subtags.last() = subtags.last().convertToASCIIUppercase();
    return makeString(makeStringByJoining(subtags, "-"_s), ","_s, subtags.first(), ";q=0.9"_s);
}

String cocoaCurlDefaultAcceptLanguage()
{
    auto preferredLanguage = adoptCF(_CFNetworkCopyPreferredLanguageCode());
    return cocoaCurlAcceptLanguage(String(preferredLanguage.get()));
}

String cocoaCurlDefaultAcceptEncoding()
{
    return COCOA_CURL_ACCEPT_ENCODING ""_s;
}

Ref<CocoaCurlUploadBody> CocoaCurlUploadBody::create(FormData& data, BlobRegistryImpl* registry)
{
    ASSERT(isMainThread());
    return adoptRef(*new CocoaCurlUploadBody(data, registry));
}

CocoaCurlUploadBody::CocoaCurlUploadBody(FormData& data, BlobRegistryImpl* registry)
    : m_data(data.isolatedCopy())
{
    if (data.containsBlobElement()) {
        if (!registry && hasPlatformStrategies())
            registry = blobRegistry()->blobRegistryImpl();
        for (auto& element : data.elements()) {
            if (auto* blob = std::get_if<FormDataElement::EncodedBlobData>(&element.data); blob && (!registry || !registry->blobDataFromURL(blob->url))) {
                m_error = "The upload references a blob that no longer exists"_s;
                return;
            }
        }
        m_data = m_data->resolveBlobReferences(registry);
    }
    m_preparation.emplace(m_data->prepareForUpload());
    for (auto& element : m_data->elements()) {
        auto length = cocoaCurlUploadElementLength(element, m_errorCode);
        if (!length || *length > static_cast<uint64_t>(std::numeric_limits<curl_off_t>::max()) - m_length) {
            m_error = "The upload contains an unreadable or inconsistent file range"_s;
            return;
        }
        m_elementLengths.append(*length);
        m_length += *length;
    }
}

CocoaCurlUploadBody::~CocoaCurlUploadBody() = default;

Ref<CocoaCurlTransfer> CocoaCurlTransfer::create(CocoaCurlScheduler& scheduler, CocoaCurlTransferClient& client, CocoaCurlTransferOptions&& options)
{
    return adoptRef(*new CocoaCurlTransfer(scheduler, client, WTF::move(options)));
}

CocoaCurlTransfer::CocoaCurlTransfer(CocoaCurlScheduler& scheduler, CocoaCurlTransferClient& client, CocoaCurlTransferOptions&& options)
    : m_scheduler(scheduler)
    , m_client(&client)
    , m_options(WTF::move(options))
    , m_timer(m_scheduler->runLoop(), "Cocoa curl transfer timeout"_s, this, &CocoaCurlTransfer::timeout)
    , m_timeout(m_options.request.timeoutInterval() ? m_options.request.timeoutInterval() : ResourceRequest::defaultTimeoutInterval())
{
    m_metrics.responseBodyBytesReceived = 0;
    m_metrics.responseBodyDecodedSize = 0;
    m_metrics.additionalNetworkLoadMetricsForWebInspector = AdditionalNetworkLoadMetricsForWebInspector::create();
}

CocoaCurlTransfer::~CocoaCurlTransfer()
{
    ASSERT(m_scheduler->runLoop().isCurrent());
    ASSERT(!m_running);
    closeUpload();
    if (m_routeResolver)
        m_routeResolver->cancel();
    if (m_easy)
        curl_easy_cleanup(m_easy);
    curl_slist_free_all(m_headers);
    curl_slist_free_all(m_proxyHeaders);
}

void CocoaCurlTransfer::closeUpload()
{
    m_uploadFile = { };
    m_uploadElement = 0;
    m_uploadElementOffset = 0;
    m_uploadElementLength = 0;
}

bool CocoaCurlTransfer::openUpload()
{
    closeUpload();
    return !m_options.upload || m_options.upload->error().isEmpty();
}

size_t CocoaCurlTransfer::readCallback(char* data, size_t size, size_t count, void* context)
{
    auto& transfer = *static_cast<CocoaCurlTransfer*>(context);
    if (!transfer.m_running)
        return CURL_READFUNC_ABORT;
    if (!transfer.m_options.upload)
        return 0;
    auto abortUpload = [&](ASCIILiteral reason, int failureErrno = 0) -> size_t {
        transfer.m_uploadError = reason;
        transfer.m_uploadErrorCode = failureErrno;
        return CURL_READFUNC_ABORT;
    };
    auto& elements = transfer.m_options.upload->data().elements();
    std::span<uint8_t> output { reinterpret_cast<uint8_t*>(data), size * count };
    while (transfer.m_uploadElement < elements.size()) {
        auto& element = elements[transfer.m_uploadElement];
        size_t read = 0;
        if (auto* bytes = std::get_if<Vector<uint8_t>>(&element.data)) {
            read = std::min<uint64_t>(output.size(), bytes->size() - transfer.m_uploadElementOffset);
            if (read)
                memcpy(output.data(), bytes->span().data() + transfer.m_uploadElementOffset, read);
            transfer.m_uploadElementLength = bytes->size();
        } else if (auto* file = std::get_if<FormDataElement::EncodedFileData>(&element.data)) {
            if (!transfer.m_uploadFile) {
                if (!file->fileModificationTimeMatchesExpectation())
                    return abortUpload("The upload file changed after it was selected"_s);
                if (!transfer.m_options.upload->elementLength(transfer.m_uploadElement)) {
                    ++transfer.m_uploadElement;
                    continue;
                }
                errno = 0;
                transfer.m_uploadFile = FileSystem::openFile(file->filename, FileSystem::FileOpenMode::Read);
                auto length = transfer.m_uploadFile ? transfer.m_uploadFile.size() : std::nullopt;
                if (!length || file->fileStart < 0 || static_cast<uint64_t>(file->fileStart) > *length)
                    return abortUpload("The upload file is missing or its byte range is unavailable"_s, errno);
                transfer.m_uploadElementLength = transfer.m_options.upload->elementLength(transfer.m_uploadElement);
                if (transfer.m_uploadElementLength > *length - file->fileStart || transfer.m_uploadFile.seek(file->fileStart, FileSystem::FileSeekOrigin::Beginning) != static_cast<uint64_t>(file->fileStart))
                    return abortUpload("The upload file cannot supply the selected byte range"_s, errno);
            }
            auto requested = std::min<uint64_t>(output.size(), transfer.m_uploadElementLength - transfer.m_uploadElementOffset);
            errno = 0;
            auto result = transfer.m_uploadFile.read(output.first(requested));
            if (!result || (!*result && requested))
                return abortUpload("The upload file became unreadable or ended before its declared length"_s, errno);
            read = *result;
        } else
            return abortUpload("The upload contains an unresolved body element"_s);
        transfer.m_uploadElementOffset += read;
        if (transfer.m_uploadElementOffset == transfer.m_uploadElementLength) {
            ++transfer.m_uploadElement;
            transfer.m_uploadElementOffset = 0;
            transfer.m_uploadElementLength = 0;
            transfer.m_uploadFile = { };
        }
        if (read) {
            transfer.activity();
            return read;
        }
    }
    return 0;
}

int CocoaCurlTransfer::seekCallback(void* context, curl_off_t offset, int origin)
{
    if (origin != SEEK_SET || offset)
        return CURL_SEEKFUNC_CANTSEEK;
    return static_cast<CocoaCurlTransfer*>(context)->openUpload() ? CURL_SEEKFUNC_OK : CURL_SEEKFUNC_FAIL;
}

int CocoaCurlTransfer::progressCallback(void* context, curl_off_t, curl_off_t, curl_off_t total, curl_off_t uploaded)
{
    auto& transfer = *static_cast<CocoaCurlTransfer*>(context);
    if (!transfer.m_running)
        return 1;
    if (std::exchange(transfer.m_uploaded, uploaded) != static_cast<uint64_t>(uploaded)) {
        transfer.activity();
        transfer.m_scheduler->runLoop().dispatch([transfer = Ref { transfer }, uploaded, total] {
            if (!transfer->m_cancelled) {
                if (RefPtr client = transfer->m_client)
                    client->curlSentData(uploaded, total);
            }
        });
    }
    return 0;
}

long cocoaCurlMinimumTLSVersion(tls_protocol_version_t version)
{
    switch (version) {
    case tls_protocol_version_TLSv10:
        return CURL_SSLVERSION_TLSv1_0;
    case tls_protocol_version_TLSv11:
        return CURL_SSLVERSION_TLSv1_1;
    case tls_protocol_version_TLSv12:
        return CURL_SSLVERSION_TLSv1_2;
    case tls_protocol_version_TLSv13:
        return CURL_SSLVERSION_TLSv1_3;
    default:
        // An SSL 3 codepoint or none: BoringSSL's lowest protocol is TLS 1.0.
        return CURL_SSLVERSION_TLSv1_0;
    }
}

Expected<URL, int> cocoaCurlRequestURL(const URL& input)
{
    if (input.isValid())
        return input;
    if (input.string().isEmpty())
        return makeUnexpected(NSURLErrorBadURL);
ALLOW_DEPRECATED_DECLARATIONS_BEGIN
    auto escaped = adoptCF(CFURLCreateStringByAddingPercentEscapes(nullptr, input.string().createCFString().get(), CFSTR("%#[]"), nullptr, kCFStringEncodingUTF8));
ALLOW_DEPRECATED_DECLARATIONS_END
    if (!escaped)
        return makeUnexpected(NSURLErrorBadURL);
    auto* parsed = curl_url();
    if (!parsed)
        return makeUnexpected(NSURLErrorUnknown);
    auto cleanup = makeScopeExit([parsed] { curl_url_cleanup(parsed); });
    auto status = curl_url_set(parsed, CURLUPART_URL, String(escaped.get()).utf8().data(), 0);
    if (status != CURLUE_OK)
        return makeUnexpected(status == CURLUE_OUT_OF_MEMORY ? NSURLErrorUnknown : NSURLErrorBadURL);
    char* normalized = nullptr;
    status = curl_url_get(parsed, CURLUPART_URL, &normalized, 0);
    if (status != CURLUE_OK)
        return makeUnexpected(status == CURLUE_OUT_OF_MEMORY ? NSURLErrorUnknown : NSURLErrorBadURL);
    URL result { String::fromUTF8(normalized) };
    curl_free(normalized);
    if (!result.isValid())
        return makeUnexpected(NSURLErrorBadURL);
    return result;
}

void adjustCocoaCurlMIMETypeIfNecessary(ResourceResponse& response, IsMainResourceLoad isMainResourceLoad, IsNoSniffSet isNoSniffSet)
{
    if (!response.mimeType().isEmpty())
        return;
    RetainPtr fields = adoptNS([[NSMutableDictionary alloc] init]);
    // The selected Content-Type is empty; the combined exposed header can contain earlier values.
    for (auto& field : response.httpHeaderFields()) {
        if (field.keyAsHTTPHeaderName != HTTPHeaderName::ContentType)
            [fields setObject:field.value.createNSString().get() forKey:field.key.createNSString().get()];
    }
    RetainPtr native = adoptNS([[NSHTTPURLResponse alloc] initWithURL:response.url().createNSURL().get() statusCode:response.httpStatusCode() HTTPVersion:(NSString *)kCFHTTPVersion1_1 headerFields:fields.get()]);
    adjustMIMETypeIfNecessary([native _CFURLResponse], isMainResourceLoad, isNoSniffSet);
    if (CFStringRef type = CFURLResponseGetMIMEType([native _CFURLResponse]))
        response.setMimeType(String(type));
}

// A request whose Cache-Control names only-if-cached accepts nothing but a stored response.
static bool cocoaCurlRequestIsOnlyIfCached(const ResourceRequest& request)
{
    for (auto directive : StringView(request.httpHeaderField(HTTPHeaderName::CacheControl)).split(',')) {
        auto name = directive.left(directive.find('=')).trim([](auto c) { return c == ' ' || c == '\t'; });
        if (equalLettersIgnoringASCIICase(name, "only-if-cached"_s))
            return true;
    }
    return false;
}

void setCocoaCurlContentType(ResourceResponse& response, const String& selectedContentType)
{
    NSDictionary *headers = selectedContentType.isNull() ? nil : @{ @"Content-Type": selectedContentType.createNSString().get() };
    RetainPtr native = adoptNS([[NSHTTPURLResponse alloc] initWithURL:response.url().createNSURL().get() statusCode:response.httpStatusCode() HTTPVersion:nil headerFields:headers]);
    // The Cocoa ResourceResponse reads both fields as it reads a CFNetwork response, including its
    // unquoting of the encoding name.
    ResourceResponse cocoaResponse { native.get() };
    response.setMimeType(String { cocoaResponse.mimeType() });
    response.setTextEncodingName(String { cocoaResponse.textEncodingName() });
}

void clearCocoaCurlHTTPBody(ResourceRequest& request)
{
    // CFNetwork supplies a redirected native request with both body slots cleared.
    request.setHTTPBody(nullptr);
    RetainPtr native = adoptNS([request.nsURLRequest(HTTPBodyUpdatePolicy::DoNotUpdateHTTPBody) mutableCopy]);
    [native setHTTPBody:nil];
    [native setHTTPBodyStream:nil];
    request.updateFromDelegatePreservingOldProperties(ResourceRequest(native.get()));
}

static NSMutableDictionary *failingURLUserInfo(const URL& url)
{
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithObject:url.string().createNSString().get() forKey:NSURLErrorFailingURLStringErrorKey];
    if (auto nsURL = url.createNSURL())
        userInfo[NSURLErrorFailingURLErrorKey] = nsURL.get();
    return userInfo;
}

ResourceError cocoaCurlCancelledAuthenticationError(const URL& url)
{
    return ResourceError([NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorUserCancelledAuthentication userInfo:failingURLUserInfo(url)]);
}

// A string of CFNetwork's, from its Localizable table as CFNetwork's own errors take them.
static NSString *cfNetworkLocalizedString(CFStringRef key, CFStringRef value)
{
    return bridge_cast(adoptCF(CFBundleCopyLocalizedString(CFBundleGetBundleWithIdentifier(CFSTR("com.apple.CFNetwork")), key, value, CFSTR("Localizable")))).autorelease();
}

// CFNetwork's failure for a tunnel the last server of the route refuses, measured on this host: a redirection is
// kCFStreamErrorHTTPSProxyFailureUnexpectedResponseToCONNECTMethod, and any other refusal
// kCFErrorHTTPSProxyConnectionFailure carrying the proxy's address.
static ResourceError tunnelError(const URL& url, int status, NSData *proxyAddress)
{
    bool redirection = status >= 300 && status < 400;
    auto userInfo = failingURLUserInfo(url);
    userInfo[NSLocalizedDescriptionKey] = redirection ? cfNetworkLocalizedString(CFSTR("Err311"), CFSTR("There was a problem establishing a secure tunnel through the web proxy server."))
        : cfNetworkLocalizedString(CFSTR("Err310"), CFSTR("There was a problem communicating with the secure web proxy server (HTTPS)."));
    userInfo[NSLocalizedRecoverySuggestionErrorKey] = cfNetworkLocalizedString(CFSTR("Please check your proxy settings. For help with this problem, contact your system administrator."), nullptr);
    if (!redirection && proxyAddress)
        userInfo[@"NSErrorPeerAddressKey"] = proxyAddress;
    auto code = redirection ? kCFStreamErrorHTTPSProxyFailureUnexpectedResponseToCONNECTMethod : kCFErrorHTTPSProxyConnectionFailure;
    return ResourceError([NSError errorWithDomain:(__bridge NSString *)kCFErrorDomainCFNetwork code:code userInfo:userInfo]);
}

// The address curl connected to, as the sockaddr CFNetwork reports a peer with.
static NSData *connectedAddress(CURL* easy)
{
    char* ip = nullptr;
    long port = 0;
    if (curl_easy_getinfo(easy, CURLINFO_PRIMARY_IP, &ip) != CURLE_OK || !ip || curl_easy_getinfo(easy, CURLINFO_PRIMARY_PORT, &port) != CURLE_OK)
        return nil;
    sockaddr_in address4 { };
    if (inet_pton(AF_INET, ip, &address4.sin_addr) == 1) {
        address4.sin_len = sizeof(address4);
        address4.sin_family = AF_INET;
        address4.sin_port = htons(port);
        return [NSData dataWithBytes:&address4 length:sizeof(address4)];
    }
    sockaddr_in6 address6 { };
    if (inet_pton(AF_INET6, ip, &address6.sin6_addr) == 1) {
        address6.sin6_len = sizeof(address6);
        address6.sin6_family = AF_INET6;
        address6.sin6_port = htons(port);
        return [NSData dataWithBytes:&address6 length:sizeof(address6)];
    }
    return nil;
}

static NSString *const cocoaCurlCacheResponseTimestampKey = @"WebKitResponseTimestamp";
static NSString *const cocoaCurlCacheStatusTextKey = @"WebKitHTTPStatusText";
static NSString *const cocoaCurlCacheHTTPVersionKey = @"WebKitHTTPVersion";
static NSString *const cocoaCurlCacheVaryingRequestHeadersKey = @"WebKitVaryingRequestHeaders";
static NSString *const cocoaCurlCacheRangeKey = @"WebKitRequestRange";
static NSString *const cocoaCurlCacheEmptyBodyKey = @"WebKitEmptyBody";
static NSString *const cocoaCurlCacheRemovedKey = @"WebKitRemovedEntry";

// The cache a storage session's loads use: its platform session's, none for an ephemeral session without one, and
// otherwise the shared cache, which is the application's own NSURLCache when it set one.
static RetainPtr<CFURLCacheRef> cocoaCurlCFURLCache(NetworkStorageSession* storage)
{
    if (!storage)
        return nullptr;
    if (auto platformSession = storage->platformSession())
        return adoptCF(_CFURLStorageSessionCopyCache(kCFAllocatorDefault, platformSession));
    if (storage->sessionID().isEphemeral())
        return nullptr;
    return adoptCF(CFURLCacheCopySharedURLCache());
}

static RetainPtr<NSURLCache> cocoaCurlURLCache(NetworkStorageSession* storage)
{
    auto cache = cocoaCurlCFURLCache(storage);
    if (!cache)
        return nullptr;
    if (!storage->platformSession())
        return [NSURLCache sharedURLCache];
    return adoptNS([[NSURLCache alloc] _initWithExistingCFURLCache:cache.get()]);
}

static RetainPtr<NSURLRequest> cocoaCurlCacheRequest(const ResourceRequest& request)
{
    auto cacheRequest = request;
    auto url = cacheRequest.url();
    url.removeFragmentIdentifier();
    cacheRequest.setURL(WTF::move(url));
    return cacheRequest.nsURLRequest(HTTPBodyUpdatePolicy::DoNotUpdateHTTPBody);
}

CocoaCurlCacheLookup lookUpCocoaCurlCachedResponse(NetworkStorageSession* storage, const ResourceRequest& request)
{
    auto policy = request.cachePolicy();
    auto absent = policy == ResourceRequestCachePolicy::ReturnCacheDataDontLoad || cocoaCurlRequestIsOnlyIfCached(request) ? CocoaCurlCacheAnswer::Unavailable : CocoaCurlCacheAnswer::Load;
    if (!storage || request.httpMethod() != "GET"_s
        || (policy == ResourceRequestCachePolicy::ReloadIgnoringCacheData && !request.isConditional()) || policy == ResourceRequestCachePolicy::DoNotUseAnyCache)
        return { absent, nullptr };
    RetainPtr cache = cocoaCurlURLCache(storage);
    RetainPtr entry = [cache cachedResponseForRequest:cocoaCurlCacheRequest(request).get()];
    if (!entry || [[entry userInfo][cocoaCurlCacheRemovedKey] boolValue])
        return { absent, nullptr };
    if (request.httpHeaderField(HTTPHeaderName::Range) != String(dynamic_objc_cast<NSString>([entry userInfo][cocoaCurlCacheRangeKey])))
        return { absent, nullptr };
    ResourceResponse response([entry response]);
    if (isHttpRedirectStatus(response.httpStatusCode()) && request.url().hasFragmentIdentifier())
        return { absent, nullptr };
    if (!response.httpHeaderField(HTTPHeaderName::Vary).isEmpty()) {
        RetainPtr stored = dynamic_objc_cast<NSArray>([entry userInfo][cocoaCurlCacheVaryingRequestHeadersKey]);
        if (!stored)
            return { absent, nullptr };
        Vector<std::pair<String, String>> varying;
        for (id field in stored.get()) {
            RetainPtr pair = dynamic_objc_cast<NSArray>(field);
            if ([pair count] != 1 && [pair count] != 2)
                return { absent, nullptr };
            varying.append({ String(dynamic_objc_cast<NSString>(pair.get()[0])), [pair count] == 2 ? String(dynamic_objc_cast<NSString>(pair.get()[1])) : String() });
        }
        if (!verifyVaryingRequestHeaders(storage, varying, request))
            return { absent, nullptr };
    }
    if (request.isConditional() && !response.isRedirection())
        return { CocoaCurlCacheAnswer::Revalidate, WTF::move(entry) };
    if (policy == ResourceRequestCachePolicy::ReturnCacheDataElseLoad || policy == ResourceRequestCachePolicy::ReturnCacheDataDontLoad || cocoaCurlRequestIsOnlyIfCached(request))
        return { CocoaCurlCacheAnswer::UseCached, WTF::move(entry) };
    // Apply NetworkCache::responseNeedsRevalidation's request freshness constraints.
    auto requestDirectives = parseCacheControlDirectives(request.httpHeaderFields());
    bool requestRevalidates = requestDirectives.noCache || requestDirectives.noStore || (requestDirectives.maxAge && requestDirectives.maxAge.value() == 0_ms);
    if (policy == ResourceRequestCachePolicy::UseProtocolCachePolicy && !requestRevalidates && !response.cacheControlContainsNoCache()) {
        if (RetainPtr timestamp = dynamic_objc_cast<NSNumber>([entry userInfo][cocoaCurlCacheResponseTimestampKey])) {
            auto responseTime = WallTime::fromRawSeconds([timestamp doubleValue]);
            auto age = computeCurrentAge(response, responseTime);
            auto lifetime = computeFreshnessLifetimeForHTTPFamily(response, responseTime);
            if (age <= lifetime) {
                if (requestDirectives.maxAge && age > requestDirectives.maxAge.value())
                    requestRevalidates = true;
                if (requestDirectives.minFresh && age + requestDirectives.minFresh.value() > lifetime)
                    requestRevalidates = true;
            }
            if (!requestRevalidates && age - lifetime <= (requestDirectives.maxStale ? requestDirectives.maxStale.value() : 0_ms))
                return { CocoaCurlCacheAnswer::UseCached, WTF::move(entry) };
        }
    }
    if (response.hasCacheValidatorFields() && !response.isRedirection())
        return { CocoaCurlCacheAnswer::Revalidate, WTF::move(entry) };
    return { CocoaCurlCacheAnswer::Load, nullptr };
}

HTTPHeaderMap cocoaCurlCacheValidators(const ResourceRequest& request, NSCachedURLResponse *entry)
{
    HTTPHeaderMap validators;
    // A request that is already conditional carries its own validators, as in NetworkResourceLoader::validateCacheEntry.
    if (request.isConditional())
        return validators;
    ResourceResponse response([entry response]);
    auto entityTag = response.httpHeaderField(HTTPHeaderName::ETag);
    if (!entityTag.isEmpty())
        validators.set(HTTPHeaderName::IfNoneMatch, entityTag);
    auto lastModified = response.httpHeaderField(HTTPHeaderName::LastModified);
    if (!lastModified.isEmpty())
        validators.set(HTTPHeaderName::IfModifiedSince, lastModified);
    return validators;
}

static ResourceResponse cocoaCurlStoredResponse(NSCachedURLResponse *entry)
{
    ResourceResponse native([entry response]);
    auto response = ResourceResponse::fromCrossThreadData(native.crossThreadData());
    if (auto statusText = dynamic_objc_cast<NSString>([entry userInfo][cocoaCurlCacheStatusTextKey]))
        response.setHTTPStatusText(String(statusText));
    if (auto version = dynamic_objc_cast<NSString>([entry userInfo][cocoaCurlCacheHTTPVersionKey]))
        response.setHTTPVersion(String(version));
    return response;
}

ResourceResponse cocoaCurlCachedResponse(NSCachedURLResponse *entry, const ResourceRequest& request)
{
    auto response = cocoaCurlStoredResponse(entry);
    // Cache identity excludes fragments; response URLs describe the current request.
    response.setURL(URL { request.url() });
    response.setSource(ResourceResponse::Source::DiskCache);
    return response;
}

ResourceResponse cocoaCurlRevalidatedResponse(NSCachedURLResponse *entry, const ResourceResponse& notModified)
{
    auto response = cocoaCurlStoredResponse(entry);
    updateResponseHeadersAfterRevalidation(response, notModified);
    response.setURL(URL { notModified.url() });
    response.setSource(ResourceResponse::Source::DiskCacheAfterValidation);
    return response;
}

bool cocoaCurlCacheMayStore(NetworkStorageSession* storage, const ResourceRequest& request, const ResourceResponse& response)
{
    if (!cocoaCurlURLCache(storage) || request.httpMethod() != "GET"_s || request.cachePolicy() == ResourceRequestCachePolicy::DoNotUseAnyCache)
        return false;
    if (response.cacheControlContainsNoStore() || parseCacheControlDirectives(request.httpHeaderFields()).noStore)
        return false;
    // Partial entries support a single byte range, matched verbatim at lookup as in NetworkCache.
    if (response.httpStatusCode() == httpStatus206PartialContent
        && (!parseRange(request.httpHeaderField(HTTPHeaderName::Range), RangeAllowWhitespace::Yes) || !response.contentRange().isValid()))
        return false;
    if (response.isRedirection() && request.url().hasFragmentIdentifier())
        return false;
    if (response.httpStatusCode() == httpStatus304NotModified)
        return false;
    if (!isStatusCodeCacheableByDefault(response.httpStatusCode())) {
        bool hasExpirationHeaders = response.expires() || response.cacheControlMaxAge();
        if (!hasExpirationHeaders && !response.cacheControlContainsPublic())
            return false;
    }
    return response.expectedContentLength() < 0 || cocoaCurlCacheAcceptsLength(storage, response.expectedContentLength());
}

// CFNetwork offers a response to the cache only when its body is at most a twentieth of the cache's capacity.
bool cocoaCurlCacheAcceptsLength(NetworkStorageSession* storage, uint64_t length)
{
    RetainPtr cache = cocoaCurlURLCache(storage);
    return cache && length <= std::max([cache memoryCapacity], [cache diskCapacity]) / 20;
}

RetainPtr<NSCachedURLResponse> createCocoaCurlCachedResponse(NetworkStorageSession* storage, const ResourceRequest& request, const ResourceResponse& response, std::span<const uint8_t> body, WallTime responseTimestamp)
{
    RetainPtr varying = adoptNS([[NSMutableArray alloc] init]);
    for (auto& [name, value] : collectVaryingRequestHeaders(storage, request, response))
        [varying addObject:value.isNull() ? @[ name.createNSString().get() ] : @[ name.createNSString().get(), value.createNSString().get() ]];
    RetainPtr userInfo = adoptNS([@{
        cocoaCurlCacheResponseTimestampKey: @(responseTimestamp.secondsSinceEpoch().seconds()),
        cocoaCurlCacheVaryingRequestHeadersKey: varying.get(),
        // ResourceResponse::initNSURLResponse synthesizes HTTP/1.1 and its reason phrase.
        cocoaCurlCacheStatusTextKey: response.httpStatusText().createNSString().get(),
        cocoaCurlCacheHTTPVersionKey: response.httpVersion().createNSString().get()
    } mutableCopy]);
    auto range = request.httpHeaderField(HTTPHeaderName::Range);
    if (!range.isNull())
        [userInfo setObject:range.createNSString().get() forKey:cocoaCurlCacheRangeKey];
    RetainPtr data = adoptNS([[NSData alloc] initWithBytes:body.data() length:body.size()]);
    return adoptNS([[NSCachedURLResponse alloc] initWithResponse:response.nsURLResponse() data:data.get() userInfo:userInfo.get() storagePolicy:NSURLCacheStorageAllowed]);
}

// 10.9's CFURLCache queues every removal as a task that makes it decline later stores of that request, and runs those
// tasks only in a cache with a persistent store. In a memory-only cache the entry is replaced by one marked removed,
// which lookups answer as absent and a later store replaces.
static void removeCocoaCurlCacheEntry(NSURLCache *cache, NSURLRequest *cacheRequest)
{
    if ([cache diskCapacity]) {
        [cache removeCachedResponseForRequest:cacheRequest];
        return;
    }
    RetainPtr response = adoptNS([[NSURLResponse alloc] initWithURL:[cacheRequest URL] MIMEType:nil expectedContentLength:0 textEncodingName:nil]);
    static const uint8_t placeholder = 0;
    RetainPtr body = adoptNS([[NSData alloc] initWithBytes:&placeholder length:1]);
    RetainPtr removed = adoptNS([[NSCachedURLResponse alloc] initWithResponse:response.get() data:body.get() userInfo:@{ cocoaCurlCacheRemovedKey: @YES } storagePolicy:NSURLCacheStorageAllowedInMemoryOnly]);
    [cache storeCachedResponse:removed.get() forRequest:cacheRequest];
}

// Removing a request the cache holds no entry for is a no-op that 10.9's CFURLCache would still queue.
static void removeHeldCocoaCurlCachedResponse(NetworkStorageSession* storage, const ResourceRequest& request)
{
    RetainPtr cache = cocoaCurlURLCache(storage);
    RetainPtr cacheRequest = cocoaCurlCacheRequest(request);
    RetainPtr held = [cache cachedResponseForRequest:cacheRequest.get()];
    if (held && ![[held userInfo][cocoaCurlCacheRemovedKey] boolValue])
        removeCocoaCurlCacheEntry(cache.get(), cacheRequest.get());
}

// 10.9's CFURLCache makes room by evicting its least recently used entries until their sizes cover the new one, and
// declines the store when an evicted entry frees nothing, so it holds no empty entry: its own loader stores no empty
// body, and gives a cached permanent redirect a short body naming it. An empty body is stored here as one byte and a
// userInfo flag, and cocoaCurlCachedBody() answers it as empty. The entry's key is WebKit's own (see the NSURLCache
// polyfill in polyfills/methods/Foundation.m), so no other client of the cache reads it.
void storeCocoaCurlCachedResponse(NetworkStorageSession* storage, NSCachedURLResponse *entry, const ResourceRequest& request)
{
    RetainPtr<NSCachedURLResponse> storedEntry = entry;
    if (![entry data].length) {
        RetainPtr userInfo = adoptNS([[entry userInfo] mutableCopy] ?: [[NSMutableDictionary alloc] init]);
        [userInfo setObject:@YES forKey:cocoaCurlCacheEmptyBodyKey];
        static const uint8_t placeholder = 0;
        RetainPtr body = adoptNS([[NSData alloc] initWithBytes:&placeholder length:1]);
        storedEntry = adoptNS([[NSCachedURLResponse alloc] initWithResponse:[entry response] data:body.get() userInfo:userInfo.get() storagePolicy:[entry storagePolicy]]);
    }
    RetainPtr cache = cocoaCurlURLCache(storage);
    [cache storeCachedResponse:storedEntry.get() forRequest:cocoaCurlCacheRequest(request).get()];
}

NSData *cocoaCurlCachedBody(NSCachedURLResponse *entry)
{
    if ([[entry userInfo][cocoaCurlCacheEmptyBodyKey] boolValue])
        return [NSData data];
    return [entry data];
}

void storeConnectionCachedResponse(NetworkStorageSession* storage, NSCachedURLResponse *response, NSURLRequest *request)
{
    if (!response)
        return;
    if (auto cache = cocoaCurlCFURLCache(storage))
        CFURLCacheAddCachedResponseForRequest(cache.get(), [response _CFCachedURLResponse], [request _CFURLRequest], nullptr);
}

void removeCocoaCurlCachedResponse(NetworkStorageSession* storage, const ResourceRequest& request)
{
    if (request.cachePolicy() == ResourceRequestCachePolicy::DoNotUseAnyCache)
        return;
    removeHeldCocoaCurlCachedResponse(storage, request);
}

void invalidateCocoaCurlCacheAfterResponse(NetworkStorageSession* storage, const ResourceRequest& request, const ResourceResponse& response)
{
    if (isSafeMethod(request.httpMethod()) || response.httpStatusCode() < 200 || response.httpStatusCode() >= 400)
        return;
    // RFC 9111 section 4.4 invalidates the stored GET even when the unsafe request uses no-store.
    ResourceRequest cachedRequest { URL { request.url() } };
    cachedRequest.setFirstPartyForCookies(request.firstPartyForCookies());
    cachedRequest.setShouldBlockThirdPartyStorage(request.shouldBlockThirdPartyStorage());
    RetainPtr cache = cocoaCurlURLCache(storage);
    removeCocoaCurlCacheEntry(cache.get(), cocoaCurlCacheRequest(cachedRequest).get());
}

bool isValidCocoaCurlRequestHeaderValue(const String& value)
{
    for (unsigned i = 0; i < value.length(); ++i) {
        char16_t character = value[i];
        if (!character || character == '\r' || character == '\n')
            return false;
    }
    return true;
}

// CFNetwork writes a request's fields in its NSURLRequest's header-dictionary order. On 10.9 that
// order also depends on how often the request was rebuilt, as each process hop rebuilds it; the order
// here is that of a request built once from these fields, set in WebKit's header-name order.
static Vector<HTTPHeaderMap::HTTPHeaderMapConstIterator::KeyValue> fieldsInPlatformOrder(const HTTPHeaderMap& map)
{
    Vector<HTTPHeaderMap::HTTPHeaderMapConstIterator::KeyValue> fields;
    for (auto& field : map)
        fields.append(field);
    std::ranges::stable_sort(fields, { }, [](auto& field) {
        return field.keyAsHTTPHeaderName ? static_cast<unsigned>(*field.keyAsHTTPHeaderName) : std::numeric_limits<unsigned>::max();
    });

    RetainPtr platformRequest = adoptNS([[NSMutableURLRequest alloc] initWithURL:[NSURL URLWithString:@"http://localhost/"]]);
    for (auto& field : fields)
        [platformRequest setValue:@"" forHTTPHeaderField:field.key.createNSString().get()];
    Vector<String> platformOrder;
    auto* order = &platformOrder;
    [[platformRequest allHTTPHeaderFields] enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *, BOOL *) {
        order->append(name);
    }];
    std::ranges::stable_sort(fields, { }, [&](auto& field) {
        return platformOrder.findIf([&](auto& name) { return equalIgnoringASCIICase(name, field.key); });
    });
    return fields;
}

bool CocoaCurlTransfer::setup()
{
    auto& request = m_options.request;
    if (!connectionURL().isValid() || !connectionURL().protocolIsInHTTPFamily() || !isValidHTTPToken(request.httpMethod()))
        return false;
    m_easy = curl_easy_init();
    if (!m_easy)
        return false;
    auto appendHeader = [&](const CString& field) {
        auto* list = curl_slist_append(m_headers, field.data());
        if (!list)
            return false;
        m_headers = list;
        return true;
    };
    bool carriesPriority = false;
    for (auto& field : fieldsInPlatformOrder(request.httpHeaderFields())) {
        if (!isValidHTTPToken(field.key) || !isValidCocoaCurlRequestHeaderValue(field.value))
            return false;
        // CURLOPT_COOKIE below sends the Cookie field.
        if (equalLettersIgnoringASCIICase(field.key, "cookie"_s))
            continue;
        // An empty Accept-Language or Accept-Encoding field sends none, in place of the transport's own.
        if (field.value.isEmpty() && (equalLettersIgnoringASCIICase(field.key, "accept-language"_s) || equalLettersIgnoringASCIICase(field.key, "accept-encoding"_s)))
            continue;
        carriesPriority |= equalLettersIgnoringASCIICase(field.key, "priority"_s);
        bool isEventID = field.keyAsHTTPHeaderName && *field.keyAsHTTPHeaderName == HTTPHeaderName::LastEventID;
        auto line = makeString(field.key, field.value.isEmpty() ? ";"_s : ": "_s, field.value);
        bool needsUTF8 = isEventID && !field.value.containsOnlyASCII();
        if (!appendHeader(needsUTF8 ? line.utf8() : line.latin1()))
            return false;
    }
    for (auto& field : m_options.cacheValidators) {
        if (!isValidCocoaCurlRequestHeaderValue(field.value) || !appendHeader(makeString(field.key, ": "_s, field.value).latin1()))
            return false;
    }
    if (!request.hasHTTPHeaderField(HTTPHeaderName::ContentType) && !appendHeader(CString("Content-Type:")))
        return false;
    if (!request.hasHTTPHeaderField(HTTPHeaderName::AcceptLanguage)) {
        String language = cocoaCurlDefaultAcceptLanguage();
        if (!language.isEmpty() && !appendHeader(makeString("Accept-Language: "_s, language).utf8()))
            return false;
    }
    // The RFC 9218 signal Safari sends on a document navigation, which is the one urgency this
    // port has a capture of; requests with another destination carry none.
    if (!carriesPriority && request.httpHeaderField(HTTPHeaderName::SecFetchDest) == "document"_s
        && !appendHeader(CString("Priority: u=0, i")))
        return false;
    // Carried in the request's own header list, so it reaches the wire last, in the position
    // a browser puts it.
    if (!request.hasHTTPHeaderField(HTTPHeaderName::AcceptEncoding)) {
        if (!appendHeader(CString("Accept-Encoding: " COCOA_CURL_ACCEPT_ENCODING)))
            return false;
    } else if (request.httpHeaderField(HTTPHeaderName::AcceptEncoding).isEmpty() && !appendHeader(CString("Accept-Encoding:")))
        return false;
#define CURL_SET(option, value) do { if (curl_easy_setopt(m_easy, option, value) != CURLE_OK) return false; } while (false)
    CURL_SET(CURLOPT_URL, connectionURL().string().utf8().data());
    CURL_SET(CURLOPT_PROTOCOLS_STR, "http,https");
    CURL_SET(CURLOPT_FOLLOWLOCATION, 0L);
    CURL_SET(CURLOPT_HTTPAUTH, m_options.authentication);
    CURL_SET(CURLOPT_USERNAME, m_options.user.utf8().data());
    CURL_SET(CURLOPT_PASSWORD, m_options.password.utf8().data());
    CURL_SET(CURLOPT_NOSIGNAL, 1L);
    // As upstream's CurlHandle::enableHttp does: let ALPN pick the version, and wait for a connection
    // whose protocol is known rather than opening another one that cannot be multiplexed on.
    if (connectionURL().protocolIs("https"_s)) {
        CURL_SET(CURLOPT_HTTP_VERSION, CURL_HTTP_VERSION_NONE);
        CURL_SET(CURLOPT_PIPEWAIT, 1L);
    } else
        CURL_SET(CURLOPT_HTTP_VERSION, CURL_HTTP_VERSION_1_1);
    // WebCore applies the default-port restriction and document sandbox to HTTP/0.9 responses.
    CURL_SET(CURLOPT_HTTP09_ALLOWED, 1L);
    CURL_SET(CURLOPT_SUPPRESS_CONNECT_HEADERS, 0L);
    // The transfer decodes the body itself, by CFNetwork's rules (CocoaCurlContentDecoder).
    CURL_SET(CURLOPT_HTTP_CONTENT_DECODING, 0L);
    CURL_SET(CURLOPT_SSL_VERIFYPEER, 1L);
    // SecPolicyCreateSSL validates the host and applies native trust decisions.
    CURL_SET(CURLOPT_SSL_VERIFYHOST, 0L);
    CURL_SET(CURLOPT_CAINFO, nullptr);
    CURL_SET(CURLOPT_CAPATH, nullptr);
    CURL_SET(CURLOPT_SHARE, m_scheduler->sessionCache());
    CURL_SET(CURLOPT_SSL_CTX_FUNCTION, sslContextCallback);
    CURL_SET(CURLOPT_SSL_CTX_DATA, this);
    CURL_SET(CURLOPT_SSLVERSION, cocoaCurlMinimumTLSVersion(m_options.minimumTLSProtocol));
    CURL_SET(CURLOPT_ERRORBUFFER, m_errorBuffer.data());
    // A NULL CURLOPT_COOKIE is the only value for which curl sends no Cookie field at all; an
    // empty string produces an empty one, so an empty field sends none. Its value is octets, as every
    // other field's is.
    auto cookieField = request.hasHTTPHeaderField(HTTPHeaderName::Cookie) ? request.httpHeaderField(HTTPHeaderName::Cookie) : m_options.cookie;
    if (!isValidCocoaCurlRequestHeaderValue(cookieField))
        return false;
    CURL_SET(CURLOPT_COOKIE, cookieField.isEmpty() ? nullptr : cookieField.latin1().data());
    CURL_SET(CURLOPT_HTTPHEADER, m_headers);
    CURL_SET(CURLOPT_HEADERFUNCTION, headerCallback);
    CURL_SET(CURLOPT_HEADERDATA, this);
    // Each pause hands one receive buffer to the client; a large buffer keeps the pauses few.
    CURL_SET(CURLOPT_BUFFERSIZE, 512L * 1024);
    CURL_SET(CURLOPT_WRITEFUNCTION, dataCallback);
    CURL_SET(CURLOPT_WRITEDATA, this);
    CURL_SET(CURLOPT_XFERINFOFUNCTION, progressCallback);
    CURL_SET(CURLOPT_XFERINFODATA, this);
    CURL_SET(CURLOPT_NOPROGRESS, 0L);
    CURL_SET(CURLOPT_PRIVATE, this);
    if (!m_options.boundInterface.isEmpty())
        CURL_SET(CURLOPT_INTERFACE, m_options.boundInterface.utf8().data());
    if (m_options.upload) {
        if (!m_options.upload->error().isEmpty()) {
            m_uploadError = m_options.upload->error().isolatedCopy();
            m_uploadErrorCode = m_options.upload->errorCode();
            return false;
        }
        auto length = m_options.upload->length();
        uint64_t size = length;
        if (!openUpload()) {
            m_uploadError = "Could not open the request body stream"_s;
            return false;
        }
        CURL_SET(CURLOPT_READFUNCTION, readCallback);
        CURL_SET(CURLOPT_READDATA, this);
        CURL_SET(CURLOPT_SEEKFUNCTION, seekCallback);
        CURL_SET(CURLOPT_SEEKDATA, this);
        if (request.httpMethod() == "POST"_s) {
            CURL_SET(CURLOPT_POST, 1L);
            CURL_SET(CURLOPT_POSTFIELDSIZE_LARGE, static_cast<curl_off_t>(size));
        } else {
            CURL_SET(CURLOPT_UPLOAD, 1L);
            CURL_SET(CURLOPT_INFILESIZE_LARGE, static_cast<curl_off_t>(size));
        }
    } else if (request.httpMethod() == "POST"_s) {
        CURL_SET(CURLOPT_POST, 1L);
        CURL_SET(CURLOPT_POSTFIELDSIZE_LARGE, static_cast<curl_off_t>(0));
    } else if (request.httpMethod() != "GET"_s && request.httpMethod() != "HEAD"_s) {
        CURL_SET(CURLOPT_UPLOAD, 1L);
        CURL_SET(CURLOPT_INFILESIZE_LARGE, static_cast<curl_off_t>(0));
        CURL_SET(CURLOPT_READFUNCTION, readCallback);
        CURL_SET(CURLOPT_READDATA, this);
    }
    if (request.httpMethod() == "HEAD"_s)
        CURL_SET(CURLOPT_NOBODY, 1L);
    // CFNetwork names PATCH in upper case however the request spells it, as WebCore does the methods
    // Fetch normalizes; every other method goes out as written.
    auto method = equalLettersIgnoringASCIICase(request.httpMethod(), "patch"_s) ? "PATCH"_s : request.httpMethod();
    CURL_SET(CURLOPT_CUSTOMREQUEST, method.utf8().data());
    if (m_options.preconnect)
        CURL_SET(CURLOPT_CONNECT_ONLY, CURL_CONNECT_ONLY_REUSABLE);
#undef CURL_SET
    return true;
}

void CocoaCurlTransfer::start()
{
    ASSERT(m_scheduler->runLoop().isCurrent());
    if (m_running || m_complete)
        return;
    m_running = true;
    m_started = m_metrics.fetchStart = MonotonicTime::now();
    auto url = cocoaCurlRequestURL(connectionURL());
    if (!url) {
        finish(url.error(), "The HTTP URL is not valid"_s);
        return;
    }
    if (connectionURL() != *url) {
        if (m_options.connectionURL.isNull())
            m_options.request.setURL(WTF::move(*url));
        else
            m_options.connectionURL = WTF::move(*url);
    }
    // CFNetwork answers a request whose Cache-Control names only-if-cached from its cache alone, and fails it
    // with NSURLErrorCannotLoadFromNetwork when the cache holds nothing for it.
    if (cocoaCurlRequestIsOnlyIfCached(m_options.request)) {
        finish(NSURLErrorCannotLoadFromNetwork, "The resource is not in the cache"_s);
        return;
    }
    if (!setup()) {
        finish(m_uploadError.isEmpty() ? NSURLErrorCannotLoadFromNetwork : NSURLErrorUnknown, m_uploadError.isEmpty() ? "Could not initialize the HTTP transfer"_s : m_uploadError);
        return;
    }
    // PAC resolution is part of the request inactivity timeout.
    activity();
    m_routeResolver = CocoaCurlRouteResolver::create(connectionURL(), m_options.proxySettings.get(), m_options.proxyFilterResults, [transfer = Ref { *this }](Expected<CocoaCurlProxyRoute, String>&& route) {
        if (!transfer->m_running)
            return;
        if (!route) {
            transfer->finish(NSURLErrorCannotFindHost, route.error());
            return;
        }
        transfer->m_proxyRoute = WTF::move(*route);
        transfer->m_started = MonotonicTime::now();
        if (!transfer->startProxyRoute()) {
            transfer->finish(NSURLErrorCannotConnectToHost, "Could not start the resolved proxy route"_s);
            return;
        }
        transfer->activity();
    });
    m_routeResolver->start();
}

bool CocoaCurlTransfer::startProxyRoute()
{
    CocoaCurlProxyServer server;
    if (!m_proxyRoute.isEmpty()) {
        server = m_proxyRoute.first();
        m_proxyRoute.removeAt(0);
    }
    if (m_proxyRoute.isEmpty())
        server.failoverTimeout = { };
    bool isProxy = server.type != CocoaCurlProxyServer::Type::Direct;
    if (server.type == CocoaCurlProxyServer::Type::HTTPS)
        m_tlsProxy = server;
    else
        m_tlsProxy = std::nullopt;
    // The origin's TLS state is the connection's, and each server of the route makes a connection of its own.
    m_tls = nullptr;
    m_response.proxyHost = isProxy ? server.host : emptyString();
    m_response.proxyPort = isProxy ? server.port : 0;
    // A challenge's credential for this proxy, or the credential the proxy's settings carry.
    bool credentialsMatchRoute = isProxy && m_options.proxyAuthentication && m_options.proxyCredentialHost == server.host && m_options.proxyCredentialPort == server.port;
    bool hasOwnCredentials = !server.username.isEmpty() || !server.password.isEmpty();
    long authentication = credentialsMatchRoute ? m_options.proxyAuthentication : hasOwnCredentials ? CURLAUTH_ANY : CURLAUTH_NONE;
    auto& user = credentialsMatchRoute ? m_options.proxyUser : server.username;
    auto& password = credentialsMatchRoute ? m_options.proxyPassword : server.password;
    return CocoaCurlRouteResolver::apply(m_easy, server, m_proxyHeaders)
        && curl_easy_setopt(m_easy, CURLOPT_CONNECTTIMEOUT_MS, static_cast<long>(server.failoverTimeout.milliseconds())) == CURLE_OK
        && curl_easy_setopt(m_easy, CURLOPT_PROXY_SSLVERSION, cocoaCurlMinimumTLSVersion(m_options.minimumTLSProtocol)) == CURLE_OK
        && curl_easy_setopt(m_easy, CURLOPT_PROXYAUTH, authentication) == CURLE_OK
        && CocoaCurlRouteResolver::applyCredentials(m_easy, user, password)
        && m_scheduler->add(*this);
}

// Chromium reports a load that fails to reach its proxy as net::ERR_PROXY_CONNECTION_FAILED to proxy.onProxyError,
// and tries the next proxy a route names first. CFNetwork, measured on this host, also tries it after a proxy refuses
// the CONNECT with a status other than a redirection or 407.
bool CocoaCurlTransfer::failOverProxy(CURLcode result)
{
    if (m_response.proxyHost.isEmpty() || m_publishedResponse)
        return false;
    bool connectionFailed = m_status < 0 && (result == CURLE_COULDNT_CONNECT || result == CURLE_COULDNT_RESOLVE_PROXY || result == CURLE_OPERATION_TIMEDOUT);
    bool tunnelRefused = isFailOverTunnelStatus(m_tunnelStatus);
    if (!connectionFailed && !tunnelRefused && (m_status >= 0 || result != CURLE_PROXY))
        return false;
    if (!m_proxyRoute.isEmpty()) {
        m_status = -1;
        m_tunnelStatus = 0;
        m_responseHeaders = { };
        m_contentType = { };
        m_statusText = { };
        m_version = { };
        m_scheduler->runLoop().dispatch([transfer = Ref { *this }] {
            if (!transfer->m_running)
                return;
            transfer->m_errorBuffer[0] = 0;
            transfer->m_uploaded = 0;
            if (!transfer->openUpload() || !transfer->startProxyRoute()) {
                transfer->finish(NSURLErrorCannotConnectToHost, "Could not start the resolved proxy route"_s);
                return;
            }
            transfer->activity();
        });
        return true;
    }
    if (connectionFailed)
        CocoaCurlProxyConfiguration::reportError(true, "net::ERR_PROXY_CONNECTION_FAILED"_s, emptyString());
    return false;
}

void CocoaCurlTransfer::setPriority(ResourceLoadPriority priority)
{
    m_options.request.setPriority(priority);
}

void CocoaCurlTransfer::setDefersLoading(bool deferred)
{
    m_deferred = deferred;
    if (!deferred && !m_clientInteractions && m_running)
        resumeTransfer();
}

void CocoaCurlTransfer::activity()
{
    if (m_running && !m_clientInteractions && !m_deferred && !m_windowFull && m_timeout > 0_s && std::isfinite(m_timeout.seconds()))
        m_timer.startOneShot(m_timeout);
}

void CocoaCurlTransfer::timeout()
{
    finish(NSURLErrorTimedOut, "Request timed out waiting for network activity"_s);
}

// 10.9's Security framework evaluates chains in parallel up to the active core count and slows past it.
static WorkerPool& cocoaCurlTrustEvaluationQueue()
{
    static NeverDestroyed<Ref<WorkerPool>> queue = WorkerPool::create("Cocoa certificate verification"_s, WTF::numberOfProcessorCores());
    return queue.get();
}

// An HTTPS proxy's certificate is the proxy host's, trusted natively or not at all, as browsers fail a connection to
// a proxy whose certificate they do not trust; the proxy gets no client certificate.
CURLcode CocoaCurlTransfer::installProxyTLS(SSL_CTX* context)
{
    auto state = std::make_shared<CocoaCurlTLSState>();
    state->url = CocoaCurlRouteResolver::tlsURL(*m_tlsProxy);
    state->identityAnswered = true;
    state->requestVerification = [weakTransfer = WeakPtr { *this }, weakState = std::weak_ptr { state }](std::unique_ptr<CocoaCurlTLSVerification>&& verification) {
        RefPtr transfer = weakTransfer.get();
        auto state = weakState.lock();
        if (!transfer || !transfer->m_running || !state)
            return false;
        ++transfer->m_clientInteractions;
        transfer->m_timer.stop();
        cocoaCurlTrustEvaluationQueue().postTask([transfer = WTF::move(transfer), state = WTF::move(state), verification = WTF::move(verification)]() mutable {
            verification->evaluate();
            Ref worker { transfer->m_scheduler->runLoop() };
            worker->dispatch([transfer = WTF::move(transfer), state = WTF::move(state), verification = WTF::move(verification)]() mutable {
                --transfer->m_clientInteractions;
                if (!transfer->m_running)
                    return;
                verification->apply(*state);
                state->evaluated = true;
                transfer->resumeTransfer();
            });
        });
        return true;
    };
    return CocoaCurlTLSState::install(context, state);
}

CURLcode CocoaCurlTransfer::sslContextCallback(CURL* easy, void* context, void* data)
{
    auto& transfer = *static_cast<CocoaCurlTransfer*>(data);
    if (transfer.m_tlsProxy && CocoaCurlRouteResolver::isProxyHandshake(easy))
        return transfer.installProxyTLS(static_cast<SSL_CTX*>(context));
    transfer.m_tls = std::make_shared<CocoaCurlTLSState>();
    auto& state = *transfer.m_tls;
    state.url = transfer.connectionURL();
    state.presentsPreferredIdentity = transfer.m_options.presentsPreferredIdentity;
    state.acceptedChain = transfer.m_options.acceptedCertificateChain;
    state.allowedTrust = transfer.m_options.allowedServerTrust;
    std::weak_ptr<CocoaCurlTLSState> weakState = transfer.m_tls;
    // keychain access is an asynchronous native operation; no SSL handle crosses into its work queue.
    state.requestSignature = [weakTransfer = WeakPtr { transfer }, weakState](SecKeyAlgorithm algorithm, RetainPtr<CFDataRef>&& data) {
        RefPtr transfer = weakTransfer.get();
        RefPtr client = transfer ? transfer->m_client : nullptr;
        auto state = transfer ? transfer->currentTLSState(weakState) : nullptr;
        if (!state || !client || !state->privateKey)
            return false;
        ++transfer->m_clientInteractions;
        transfer->m_timer.stop();
        RetainPtr key = state->privateKey;
        static NeverDestroyed<Ref<ConcurrentWorkQueue>> signingQueue = ConcurrentWorkQueue::create("Cocoa keychain signing"_s);
        signingQueue.get()->dispatch([client = WTF::move(client), transfer = WTF::move(transfer), weakState, key = WTF::move(key), algorithm = retainPtr(algorithm), data = WTF::move(data)]() mutable {
            CFErrorRef rawError = nullptr;
            auto signature = adoptCF(SecKeyCreateSignature(key.get(), algorithm.get(), data.get(), &rawError));
            auto error = adoptCF(rawError);
            Ref worker { transfer->m_scheduler->runLoop() };
            worker->dispatch([client = WTF::move(client), transfer = WTF::move(transfer), weakState = WTF::move(weakState), signature = WTF::move(signature), error = WTF::move(error)]() mutable {
                --transfer->m_clientInteractions;
                auto state = transfer->currentTLSState(weakState);
                if (!state)
                    return;
                state->signature = WTF::move(signature);
                state->signingError = WTF::move(error);
                state->signingComplete = true;
                transfer->resumeTransfer();
            });
        });
        return true;
    };
    state.requestVerification = [weakTransfer = WeakPtr { transfer }, weakState](std::unique_ptr<CocoaCurlTLSVerification>&& verification) {
        RefPtr transfer = weakTransfer.get();
        RefPtr client = transfer ? transfer->m_client : nullptr;
        if (!transfer || !transfer->currentTLSState(weakState) || !client)
            return false;
        ++transfer->m_clientInteractions;
        transfer->m_timer.stop();
        // Keep the bridge (and therefore its session worker) alive through cancellation. Both client and transfer references return to the curl worker for release.
        cocoaCurlTrustEvaluationQueue().postTask([client = WTF::move(client), transfer = WTF::move(transfer), weakState, verification = WTF::move(verification)]() mutable {
            verification->evaluate();
            Ref worker { transfer->m_scheduler->runLoop() };
            worker->dispatch([client = WTF::move(client), transfer = WTF::move(transfer), weakState = WTF::move(weakState), verification = WTF::move(verification)]() mutable {
                auto state = transfer->currentTLSState(weakState);
                if (!state) {
                    --transfer->m_clientInteractions;
                    return;
                }
                verification->apply(*state);
                client->curlRequestedServerTrust([transfer, weakState = WTF::move(weakState)](bool accepted) {
                    ASSERT(transfer->m_scheduler->runLoop().isCurrent());
                    --transfer->m_clientInteractions;
                    auto state = transfer->currentTLSState(weakState);
                    if (!state)
                        return;
                    state->accepted = accepted;
                    state->evaluated = true;
                    transfer->resumeTransfer();
                });
            });
        });
        return true;
    };
    // The keychain lookup and the chain's trust evaluation leave the curl worker, as signing does.
    state.requestPreferredIdentity = [weakTransfer = WeakPtr { transfer }, weakState] {
        RefPtr transfer = weakTransfer.get();
        auto state = transfer ? transfer->currentTLSState(weakState) : nullptr;
        if (!state)
            return false;
        ++transfer->m_clientInteractions;
        transfer->m_timer.stop();
        auto url = state->url.isolatedCopy();
        static NeverDestroyed<Ref<ConcurrentWorkQueue>> lookupQueue = ConcurrentWorkQueue::create("Cocoa keychain identity preference"_s);
        lookupQueue.get()->dispatch([transfer = WTF::move(transfer), weakState, url = WTF::move(url)]() mutable {
            auto preferred = CocoaCurlTLSState::preferredIdentity(url);
            Ref worker { transfer->m_scheduler->runLoop() };
            worker->dispatch([transfer = WTF::move(transfer), weakState = WTF::move(weakState), preferred = WTF::move(preferred)]() mutable {
                --transfer->m_clientInteractions;
                auto state = transfer->currentTLSState(weakState);
                if (!state)
                    return;
                if (preferred) {
                    state->identity = WTF::move(preferred->identity);
                    state->clientCertificates = WTF::move(preferred->certificates);
                    state->identityAnswered = true;
                }
                state->preferredIdentityResolved = true;
                transfer->resumeTransfer();
            });
        });
        return true;
    };
    state.requestIdentity = [weakTransfer = WeakPtr { transfer }, weakState](SSL* ssl) {
        RefPtr transfer = weakTransfer.get();
        if (!transfer || !transfer->currentTLSState(weakState))
            return false;
        ++transfer->m_clientInteractions;
        transfer->m_timer.stop();
        auto authorities = CocoaCurlTLSState::certificateAuthorities(ssl);
        transfer->m_scheduler->runLoop().dispatch([transfer = WTF::move(transfer), weakState, authorities = WTF::move(authorities)] {
            RefPtr client = transfer->m_running ? transfer->m_client : nullptr;
            if (!client || !transfer->currentTLSState(weakState)) {
                --transfer->m_clientInteractions;
                if (transfer->m_running && !client)
                    transfer->cancel();
                return;
            }
            client->curlRequestedIdentity(authorities.get(), [transfer, weakState](RetainPtr<SecIdentityRef>&& identity, RetainPtr<CFArrayRef>&& chain) {
                ASSERT(transfer->m_scheduler->runLoop().isCurrent());
                --transfer->m_clientInteractions;
                auto state = transfer->currentTLSState(weakState);
                if (!state)
                    return;
                state->identity = WTF::move(identity);
                state->clientCertificates = (NSArray *)chain.get();
                state->identityAnswered = true;
                transfer->resumeTransfer();
            });
        });
        return true;
    };
    return CocoaCurlTLSState::install(static_cast<SSL_CTX*>(context), transfer.m_tls);
}

// An answer belongs to the handshake that asked for it; one that returns after the transfer has moved to
// another connection is dropped, as the clients judge the transfer's current state.
std::shared_ptr<CocoaCurlTLSState> CocoaCurlTransfer::currentTLSState(const std::weak_ptr<CocoaCurlTLSState>& weakState) const
{
    auto state = weakState.lock();
    return m_running && state && state == m_tls ? state : nullptr;
}

void CocoaCurlTransfer::updateTLS()
{
    if (!m_easy)
        return;
    curl_tlssessioninfo* session = nullptr;
    if (curl_easy_getinfo(m_easy, CURLINFO_TLS_SSL_PTR, &session) == CURLE_OK && session && session->internals) {
        if (auto state = CocoaCurlTLSState::fromSSL(static_cast<SSL*>(session->internals)))
            m_tls = WTF::move(state);
    }
    // capture live connection details before curl detaches a completed easy handle.
    updateMetrics();
}

size_t CocoaCurlTransfer::headerCallback(char* data, size_t size, size_t count, void* context)
{
    return static_cast<CocoaCurlTransfer*>(context)->header({ data, size * count });
}

size_t CocoaCurlTransfer::dataCallback(char* data, size_t size, size_t count, void* context)
{
    return static_cast<CocoaCurlTransfer*>(context)->data({ data, size * count });
}

size_t CocoaCurlTransfer::invalidResponse(ASCIILiteral reason)
{
    m_invalidResponse = reason;
    return CURL_WRITEFUNC_ERROR;
}

CocoaCurlTransfer::HeaderSection CocoaCurlTransfer::finalizeHeaders()
{
    if (m_finalHeaders)
        return HeaderSection::Consumed;
    long origin = 0, tunnel = 0;
    curl_easy_getinfo(m_easy, CURLINFO_RESPONSE_CODE, &origin);
    curl_easy_getinfo(m_easy, CURLINFO_HTTP_CONNECTCODE, &tunnel);
    // CONNECT fields belong to the proxy exchange, before origin TLS trust exists. A refused tunnel ends the
    // transfer with no response of the origin's; its 407 goes to the client only as the proxy's challenge.
    if (!origin && tunnel && tunnel == m_status && m_version != "HTTP/0.9"_s) {
        m_setCookies.clear();
        if (m_status >= 200 && m_status < 300)
            return HeaderSection::Consumed;
        m_tunnelStatus = m_status;
        if (m_status != 407)
            return HeaderSection::Consumed;
    }
    if (m_status < 0) {
        invalidResponse("Missing HTTP status"_s);
        return HeaderSection::Rejected;
    }
    curl_off_t length = -1;
    curl_easy_getinfo(m_easy, CURLINFO_CONTENT_LENGTH_DOWNLOAD_T, &length);
    if (m_status == 101)
        length = 0;
    ResourceResponse response(URL { m_options.request.url() }, String(), length, String());
    response.setHTTPStatusCode(m_status);
    setCocoaCurlContentType(response, m_contentType);
    response.setHTTPStatusText(String(m_statusText));
    response.setHTTPVersion(String(m_version));
    response.setHTTPHeaderFields(WTF::move(m_responseHeaders));
    response.setSource(ResourceResponse::Source::Network);
    updateTLS();
    if (m_tls && m_tls->trust)
        response.setCertificateInfo(CertificateInfo(retainPtr(m_tls->trust.get())));
    // CFNetwork delivers a 101 to a request that asked for no upgrade as the load's response, with no body.
    if (m_status >= 100 && m_status < 200 && m_status != 101) {
        if (!m_metrics.firstInterimResponseStart)
            m_metrics.firstInterimResponseStart = MonotonicTime::now();
        m_setCookies.clear();
        m_scheduler->runLoop().dispatch([transfer = Ref { *this }, response = WTF::move(response)]() mutable {
            if (transfer->m_running) {
                if (RefPtr client = transfer->m_client)
                    client->curlReceivedInformationalResponse(WTF::move(response));
            }
        });
        return HeaderSection::Consumed;
    }
    m_decoder = m_status == 101 ? nullptr : CocoaCurlContentDecoder::create(response, m_options.contentEncodingSniffingPolicy);
    if (m_decoder)
        response.setExpectedContentLength(-1);
    m_response.response = WTF::move(response);
    m_response.tunnelChallenge = m_tunnelStatus == 407;
    m_response.contentType = m_contentType;
    char* canonicalName = nullptr;
    curl_easy_getinfo(m_easy, CURLINFO_PRIMARY_CANONICAL_NAME, &canonicalName);
    m_response.canonicalName = canonicalName && m_response.proxyHost.isEmpty() ? String::fromUTF8(canonicalName) : String();
    auto host = connectionURL().host().toString();
    if (host.endsWith('.'))
        host = host.left(host.length() - 1);
    if (m_response.canonicalName.endsWith('.'))
        m_response.canonicalName = m_response.canonicalName.left(m_response.canonicalName.length() - 1);
    if (equalIgnoringASCIICase(m_response.canonicalName, host))
        m_response.canonicalName = { };

    m_metrics.responseStart = MonotonicTime::now();
    m_finalHeaders = true;
    if (m_setCookies.isEmpty())
        return HeaderSection::Consumed;
    // suspend every cookie-bearing response section,
    // including libcurl's internal authentication exchanges, until the
    // owning native jar supplies the next request's Cookie field.
    ++m_clientInteractions;
    m_timer.stop();
    // The resolver name and remote address belong to the connection carrying this response.
    char* primaryIP = nullptr;
    curl_easy_getinfo(m_easy, CURLINFO_PRIMARY_IP, &primaryIP);
    m_scheduler->runLoop().dispatch([transfer = Ref { *this }, cookies = std::exchange(m_setCookies, { }), statusCode = m_status, remoteAddress = primaryIP ? String::fromUTF8(primaryIP) : String(), canonicalName = m_response.canonicalName.isolatedCopy()]() mutable {
        RefPtr client = transfer->m_running ? transfer->m_client : nullptr;
        if (!client) {
            --transfer->m_clientInteractions;
            if (transfer->m_running)
                transfer->cancel();
            return;
        }
        client->curlReceivedCookies(WTF::move(cookies), statusCode, remoteAddress, canonicalName, [transfer](std::optional<String>&& cookie) {
            --transfer->m_clientInteractions;
            if (!transfer->m_running)
                return;
            if (cookie && (!isValidCocoaCurlRequestHeaderValue(*cookie) || curl_easy_setopt(transfer->m_easy, CURLOPT_COOKIE, cookie->isEmpty() ? nullptr : cookie->latin1().data()) != CURLE_OK)) {
                transfer->finish(NSURLErrorCannotLoadFromNetwork, "Could not update the outgoing cookie field"_s);
                return;
            }
            transfer->m_acknowledgeHeader = true;
            transfer->resumeTransfer();
        });
    });
    return HeaderSection::AwaitingCookies;
}

size_t CocoaCurlTransfer::header(std::span<const char> bytes)
{
    activity();
    if (std::exchange(m_acknowledgeHeader, false))
        return bytes.size();
    String line(bytes);
    // The HTTP standard requires CRLF, but recipients may recognize a bare LF for compatibility.
    unsigned delimiterLength = line.endsWith("\r\n"_s) ? 2 : line.endsWith('\n') ? 1 : 0;
    if (!delimiterLength)
        return invalidResponse("Invalid HTTP field delimiter"_s);
    line = line.left(line.length() - delimiterLength);
    if (line.startsWith("HTTP/"_s)) {
        auto space = line.find(' ');
        // RFC 9112 status-code: one to three digits, closed by the space before the reason phrase
        // or by the end of the line. Leading zeroes belong to the token, so 077 is 77 and 0200 is
        // too long to be a status code at all.
        std::optional<int> code;
        if (space != notFound) {
            auto end = space + 1;
            while (end < line.length() && isASCIIDigit(line[end]))
                ++end;
            auto digits = end - space - 1;
            if (digits && digits <= 3 && (end == line.length() || line[end] == ' '))
                code = parseInteger<int>(StringView(line).substring(space + 1, digits));
        }
        if (!code)
            return invalidResponse("Invalid HTTP status line"_s);
        m_status = *code;
        m_tunnelStatus = 0;
        m_version = line.left(space);
        m_statusText = extractReasonPhraseFromHTTPStatusLine(line);
        m_responseHeaders = { };
        m_contentType = { };
        m_finalHeaders = false;
        return bytes.size();
    }
    if (m_finalHeaders)
        return bytes.size();
    if (line.isEmpty()) {
        auto section = finalizeHeaders();
        if (section == HeaderSection::Rejected)
            return CURL_WRITEFUNC_ERROR;
        if (section == HeaderSection::AwaitingCookies)
            return CURL_WRITEFUNC_PAUSE;
        return bytes.size();
    }
    auto colon = line.find(':');
    // Every line delivered here is a field line: curl drops the rest of the section's lines.
    ASSERT(colon != notFound);
    if (colon == notFound)
        return invalidResponse("Invalid HTTP header field"_s);
    auto name = line.left(colon);
    auto value = line.substring(colon + 1).trim([](auto c) { return c == ' ' || c == '\t'; });
    // CFNetwork keeps a field whose name is not a token; a NUL, CR or LF in the value fails the load.
    if (!isValidHTTPHeaderValue(value))
        return invalidResponse("Invalid HTTP header value"_s);
    if (equalLettersIgnoringASCIICase(name, "set-cookie"_s))
        m_setCookies.append(value);
    // Native CFNetwork renders using the last Content-Type field. Fetch and XHR expose all field values.
    if (equalLettersIgnoringASCIICase(name, "content-type"_s))
        m_contentType = value;
    if (!equalLettersIgnoringASCIICase(name, "strict-transport-security"_s) || !m_responseHeaders.contains(name))
        m_responseHeaders.add(name, value);
    return bytes.size();
}

size_t CocoaCurlTransfer::data(std::span<const char> bytes)
{
    activity();
    if (m_status == 101)
        return bytes.size();
    // A paused write is not taken; libcurl presents the same bytes again once the transfer resumes.
    if (m_deferred || m_windowFull)
        return CURL_WRITEFUNC_PAUSE;
    // curl delivers a headerless HTTP/0.9 response directly to the body callback.
    // Preserve its version so the loader applies the same policy as native CFNetwork.
    if (!m_finalHeaders) {
        m_status = httpStatus200OK;
        m_statusText = "OK"_s;
        m_version = "HTTP/0.9"_s;
        m_responseHeaders = { };
        m_contentType = { };
        m_setCookies.clear();
        if (finalizeHeaders() == HeaderSection::Rejected)
            return CURL_WRITEFUNC_ERROR;
    }
    // The body waits for the client to take the response, as upstream's CurlRequest pauses its first
    // write until completeDidReceiveResponse.
    if (!m_publishedResponse) {
        ++m_clientInteractions;
        m_timer.stop();
        m_scheduler->runLoop().dispatch([transfer = Ref { *this }] {
            --transfer->m_clientInteractions;
            if (transfer->m_running)
                transfer->publishResponse();
        });
        return CURL_WRITEFUNC_PAUSE;
    }
    auto received = asBytes(bytes);
    if (!m_decoder) {
        deliver(SharedBuffer::create(received));
        return bytes.size();
    }
    m_decoder->append(received);
    if (!deliverDecodedData()) {
        m_decodeFailed = true;
        return CURL_WRITEFUNC_ERROR;
    }
    return bytes.size();
}

// Decoded output goes out until the window fills; the rest stays in the decoder, and libcurl's next write
// waits for the window to drain.
bool CocoaCurlTransfer::deliverDecodedData()
{
    while (!m_windowFull) {
        auto decoded = m_decoder->read(CURL_MAX_WRITE_SIZE);
        if (!decoded)
            return false;
        if (decoded->isEmpty())
            return true;
        deliver(SharedBuffer::create(WTF::move(*decoded)));
    }
    return true;
}

// ResourceResponse::platformCertificateInfo's rule: a load that includes certificate info gets a trust
// with a result, and an empty certificate info when the evaluation rejects it. A resumed session's trust
// has no result; the native evaluation runs on the trust queue, once for the connection.
bool CocoaCurlTransfer::evaluateResponseTrust()
{
    auto& info = m_response.response.certificateInfo();
    if (!m_options.needsCertificateInfo || !info || !info->trust() || !m_tls)
        return false;
    SecTrustResultType result = kSecTrustResultInvalid;
    if (SecTrustGetTrustResult(info->trust().get(), &result) != errSecSuccess || result != kSecTrustResultInvalid)
        return false;
    ++m_clientInteractions;
    m_timer.stop();
    cocoaCurlTrustEvaluationQueue().postTask([transfer = Ref { *this }, unevaluated = info->trust(), trust = cocoaCurlCreateNativeTrust(m_tls->url, m_tls->peerChain.get())]() mutable {
        SecTrustResultType result = kSecTrustResultInvalid;
        bool trusted = trust && !SecTrustEvaluate(trust.get(), &result) && (result == kSecTrustResultProceed || result == kSecTrustResultUnspecified);
        Ref worker { transfer->m_scheduler->runLoop() };
        worker->dispatch([transfer = WTF::move(transfer), unevaluated = WTF::move(unevaluated), trust = WTF::move(trust), trusted]() mutable {
            --transfer->m_clientInteractions;
            if (!transfer->m_running)
                return;
            if (trust && transfer->m_tls && transfer->m_tls->trust == unevaluated)
                transfer->m_tls->trust = trust;
            transfer->m_response.response.setCertificateInfo(trusted ? CertificateInfo(WTF::move(trust)) : CertificateInfo());
            transfer->publishResponse();
        });
    });
    return true;
}

void CocoaCurlTransfer::publishResponse()
{
    if (m_publishedResponse || !m_running)
        return;
    if (evaluateResponseTrust())
        return;
    m_publishedResponse = true;
    RefPtr client = m_client;
    if (!client) {
        cancel();
        return;
    }
    ++m_clientInteractions;
    m_timer.stop();
    updateMetrics();
    m_response.metrics = m_metrics;
    curl_easy_getinfo(m_easy, CURLINFO_HTTPAUTH_AVAIL, &m_response.authentication);
    curl_easy_getinfo(m_easy, CURLINFO_PROXYAUTH_AVAIL, &m_response.proxyAuthentication);
    client->curlReceivedResponse(CocoaCurlTransferResponse(m_response), [transfer = Ref { *this }] {
        --transfer->m_clientInteractions;
        if (transfer->m_running)
            transfer->resumeTransfer();
    });
}

// Body data goes to the client in order. While one delivery is with the client, later writes join the next,
// as 10.9 CFNetwork hands its delegate everything it read since the previous didReceiveData. Delivery leaves
// libcurl's write callback, so a client may cancel from it.
void CocoaCurlTransfer::deliver(Ref<SharedBuffer>&& data)
{
    m_metrics.responseBodyDecodedSize += data->size();
    m_outstandingBytes += data->size();
    if (m_outstandingBytes > maximumOutstandingBytes) {
        m_windowFull = true;
        m_timer.stop();
    }
    m_undeliveredData.append(data.get());
    if (!m_deliveryInFlight)
        postDelivery();
}

void CocoaCurlTransfer::postDelivery()
{
    m_deliveryInFlight = true;
    m_scheduler->runLoop().dispatch([transfer = Ref { *this }, data = m_undeliveredData.takeBufferAsContiguous()] {
        if (transfer->m_cancelled)
            return;
        if (RefPtr client = transfer->m_client)
            client->curlReceivedData(data.get());
    });
}

// 10.9 CFNetwork resumes a halted protocol once its client has acknowledged every outstanding byte
// (URLProtocol::ackOutstandingDataBytes).
void CocoaCurlTransfer::didConsumeData(size_t size)
{
    ASSERT(m_scheduler->runLoop().isCurrent());
    ASSERT(size <= m_outstandingBytes);
    m_outstandingBytes -= std::min(size, m_outstandingBytes);
    m_deliveryInFlight = false;
    if (!m_undeliveredData.isEmpty())
        postDelivery();
    if (m_outstandingBytes || !m_windowFull || !m_running)
        return;
    m_windowFull = false;
    if (m_decoder && !m_decodeFailed && !deliverDecodedData()) {
        m_decodeFailed = true;
        finish(NSURLErrorCannotDecodeContentData, "Cannot decode the response body"_s);
        return;
    }
    resumeTransfer();
}

void CocoaCurlTransfer::resumeTransfer()
{
    if (!m_running || m_deferred || m_windowFull || m_clientInteractions)
        return;
    activity();
    if (m_result) {
        curlDidComplete(*m_result);
        return;
    }
    m_scheduler->unpause(*this);
}

// libcurl's declared length must describe the actual readable byte ranges, including empty files.
static std::optional<uint64_t> cocoaCurlUploadElementLength(const FormDataElement& element, int& failureErrno)
{
    if (auto* bytes = std::get_if<Vector<uint8_t>>(&element.data))
        return bytes->size();
    if (auto* file = std::get_if<FormDataElement::EncodedFileData>(&element.data)) {
        if (file->fileStart < 0 || !file->fileModificationTimeMatchesExpectation())
            return std::nullopt;
        errno = 0;
        auto handle = FileSystem::openFile(file->filename, FileSystem::FileOpenMode::Read);
        // FormDataElement::lengthInBytes sizes a file it cannot read as empty, and FormDataStreamCFNet skips its stream.
        if (!handle && (file->fileLength == BlobDataItem::toEndOfFile || !file->fileLength))
            return 0;
        if (!handle)
            failureErrno = errno;
        auto size = handle ? handle.size() : std::nullopt;
        if (!size || static_cast<uint64_t>(file->fileStart) > *size)
            return std::nullopt;
        auto remaining = *size - file->fileStart;
        if (file->fileLength == BlobDataItem::toEndOfFile)
            return remaining;
        if (file->fileLength < 0 || static_cast<uint64_t>(file->fileLength) > remaining)
            return std::nullopt;
        return file->fileLength;
    }
    return std::nullopt;
}

std::optional<uint64_t> cocoaCurlUploadLength(const FormData& data)
{
    uint64_t total = 0;
    for (auto& element : data.elements()) {
        int ignored = 0;
        auto length = cocoaCurlUploadElementLength(element, ignored);
        if (!length || *length > static_cast<uint64_t>(std::numeric_limits<curl_off_t>::max()) - total)
            return std::nullopt;
        total += *length;
    }
    return total;
}

// A resumed file is a single representation, including its validators and declared range end.
bool validateCocoaCurlResumeResponse(const ResourceResponse& response, uint64_t offset, const String& validator)
{
    if (response.httpStatusCode() == 200)
        return true;
    if (response.httpStatusCode() != 206)
        return false;
    auto& range = response.contentRange();
    auto encoding = response.httpHeaderField(HTTPHeaderName::ContentEncoding);
    if (!range.isValid() || static_cast<uint64_t>(range.firstBytePosition()) != offset || (!encoding.isEmpty() && !equalIgnoringASCIICase(encoding, "identity"_s)))
        return false;
    if (validator.startsWith('"')) {
        auto etag = response.httpHeaderField(HTTPHeaderName::ETag);
        if (!etag.isEmpty() && etag != validator)
            return false;
    } else {
        auto modified = response.httpHeaderField(HTTPHeaderName::LastModified);
        if (!modified.isEmpty()) {
            auto original = parseHTTPDate(validator);
            auto current = parseHTTPDate(modified);
            if (!original || !current || *original != *current)
                return false;
        }
    }
    return true;
}

bool validateCocoaCurlCompletedResume(const ResourceResponse& response, uint64_t fileLength)
{
    if (response.httpStatusCode() != 206)
        return true;
    auto& range = response.contentRange();
    return range.isValid() && fileLength == static_cast<uint64_t>(range.lastBytePosition()) + 1
        && (range.instanceLength() == ParsedContentRange::unknownLength || fileLength == static_cast<uint64_t>(range.instanceLength()));
}

void collectCocoaCurlMetrics(CURL* easy, const ResourceRequest& request, const URL& connectedURL, MonotonicTime started, bool isProxy, NetworkLoadMetrics& metrics)
{
    if (!easy)
        return;
    curl_off_t dns = 0, connected = 0, tls = 0, uploaded = 0, downloaded = 0, ready = 0;
    long connections = 0;
    curl_easy_getinfo(easy, CURLINFO_NAMELOOKUP_TIME_T, &dns);
    curl_easy_getinfo(easy, CURLINFO_CONNECT_TIME_T, &connected);
    curl_easy_getinfo(easy, CURLINFO_APPCONNECT_TIME_T, &tls);
    curl_easy_getinfo(easy, CURLINFO_PRETRANSFER_TIME_T, &ready);
    curl_easy_getinfo(easy, CURLINFO_NUM_CONNECTS, &connections);
    // A request sent over a connection an earlier transfer opened has no lookup, connect or TLS phase of its
    // own; NetworkSessionCocoa marks such a TLS connection with reusedTLSConnectionSentinel.
    bool reused = ready && !connections;
    if (reused) {
        if (connectedURL.protocolIs("https"_s))
            metrics.secureConnectionStart = reusedTLSConnectionSentinel;
    } else {
        if (dns) {
            metrics.domainLookupStart = started;
            metrics.domainLookupEnd = started + Seconds::fromMicroseconds(dns);
        }
        if (connected) {
            metrics.connectStart = started + Seconds::fromMicroseconds(dns);
            metrics.connectEnd = started + Seconds::fromMicroseconds(tls ? tls : connected);
        }
        if (tls)
            metrics.secureConnectionStart = started + Seconds::fromMicroseconds(connected);
    }
    if (ready)
        metrics.requestStart = started + Seconds::fromMicroseconds(ready);
    curl_easy_getinfo(easy, CURLINFO_SIZE_UPLOAD_T, &uploaded);
    curl_easy_getinfo(easy, CURLINFO_SIZE_DOWNLOAD_T, &downloaded);
    auto& extended = *metrics.additionalNetworkLoadMetricsForWebInspector;
    long requestSize = 0, headerSize = 0;
    curl_easy_getinfo(easy, CURLINFO_REQUEST_SIZE, &requestSize);
    curl_easy_getinfo(easy, CURLINFO_HEADER_SIZE, &headerSize);
    metrics.isReusedConnection = reused;
    extended.requestHeaderBytesSent = requestSize;
    extended.responseHeaderBytesReceived = headerSize;
    extended.requestHeaders = request.httpHeaderFields();
    extended.isProxyConnection = isProxy;
    auto priority = request.priority();
    extended.priority = priority <= ResourceLoadPriority::Low ? NetworkLoadPriority::Low : priority >= ResourceLoadPriority::High ? NetworkLoadPriority::High : NetworkLoadPriority::Medium;
    char* address = nullptr;
    curl_easy_getinfo(easy, CURLINFO_PRIMARY_IP, &address);
    extended.remoteAddress = address ? String::fromUTF8(address) : emptyString();
    curl_off_t connectionIdentifier = -1;
    if (curl_easy_getinfo(easy, CURLINFO_CONN_ID, &connectionIdentifier) == CURLE_OK && connectionIdentifier >= 0)
        extended.connectionIdentifier = String::number(connectionIdentifier);
    curl_tlssessioninfo* tlsSession = nullptr;
    if (curl_easy_getinfo(easy, CURLINFO_TLS_SSL_PTR, &tlsSession) == CURLE_OK && tlsSession && tlsSession->internals) {
        auto* ssl = static_cast<SSL*>(tlsSession->internals);
        extended.tlsProtocol = String::fromUTF8(SSL_get_version(ssl));
        extended.tlsCipher = String::fromUTF8(SSL_get_cipher_name(ssl));
    }
    metrics.additionalNetworkLoadMetricsForWebInspector->requestBodyBytesSent = uploaded;
    metrics.responseBodyBytesReceived = downloaded;
    long version = 0;
    curl_easy_getinfo(easy, CURLINFO_HTTP_VERSION, &version);
    metrics.protocol = version == CURL_HTTP_VERSION_2_0 ? "h2"_s : version == CURL_HTTP_VERSION_1_0 ? "http/1.0"_s : version == CURL_HTTP_VERSION_1_1 ? "http/1.1"_s : emptyString();
}

void CocoaCurlTransfer::updateMetrics()
{
    collectCocoaCurlMetrics(m_easy, m_options.request, connectionURL(), m_started, !m_response.proxyHost.isEmpty(), m_metrics);
    if (m_version == "HTTP/0.9"_s)
        m_metrics.protocol = "http/0.9"_s;
}

// RFC 9112 6.3 item 7: a response carrying neither Content-Length nor a chunked transfer coding is
// delimited by the connection close, and a header section the close cuts off is the whole message; curl
// and CFNetwork both end the message there on a plain connection. A peer that closes a TLS connection
// without a close_notify makes curl report CURLE_RECV_ERROR for that same close, with no socket error.
// A reset carries one, and CFNetwork fails it as a lost connection. HTTP/2 framing carries its own end of
// stream, and a chunked coding whose last chunk is absent is a truncation.
bool CocoaCurlTransfer::responseEndsAtConnectionClose() const
{
    long socketError = 0;
    if (m_status < 0 || curl_easy_getinfo(m_easy, CURLINFO_OS_ERRNO, &socketError) != CURLE_OK || socketError)
        return false;
    long version = 0;
    if (curl_easy_getinfo(m_easy, CURLINFO_HTTP_VERSION, &version) != CURLE_OK
        || (version != CURL_HTTP_VERSION_1_0 && version != CURL_HTTP_VERSION_1_1 && m_version != "HTTP/0.9"_s))
        return false;
    if (!m_finalHeaders)
        return true;
    auto& response = m_response.response;
    return response.httpHeaderField(HTTPHeaderName::ContentLength).isEmpty()
        && response.httpHeaderField(HTTPHeaderName::TransferEncoding).isEmpty();
}

void CocoaCurlTransfer::curlDidComplete(CURLcode result)
{
    if (!m_running)
        return;
    if (result == CURLE_RECV_ERROR && responseEndsAtConnectionClose())
        result = CURLE_OK;
    if (failOverProxy(result))
        return;
    m_result = result;
    updateTLS();
    updateMetrics();
    if (!m_uploadError.isEmpty()) {
        finish(NSURLErrorUnknown, m_uploadError);
        return;
    }
    if (!m_invalidResponse.isEmpty()) {
        finish(NSURLErrorCannotParseResponse, m_invalidResponse);
        return;
    }
    // A close-delimited message ends its header section at the connection close, which libcurl
    // reports by delivering no blank line at all.
    if (result == CURLE_OK && !m_finalHeaders && !m_publishedResponse && m_status >= 0) {
        auto section = finalizeHeaders();
        if (!m_invalidResponse.isEmpty()) {
            finish(NSURLErrorCannotParseResponse, m_invalidResponse);
            return;
        }
        // The cookie hand-off re-enters here through resumeTransfer().
        if (section == HeaderSection::AwaitingCookies)
            return;
    }
    if (!m_publishedResponse && m_finalHeaders) {
        ++m_clientInteractions;
        m_timer.stop();
        m_scheduler->runLoop().dispatch([transfer = Ref { *this }] { --transfer->m_clientInteractions; transfer->publishResponse(); });
        return;
    }
    if (m_tunnelStatus) {
        finish(tunnelError(m_options.request.url(), m_tunnelStatus, connectedAddress(m_easy)));
        return;
    }
    // A body that cannot be decoded, or that ends partway through its coding, fails after its response.
    if (m_decodeFailed || (result == CURLE_OK && m_decoder && !m_decoder->isComplete() && !m_clientInteractions && !m_deferred && !m_windowFull)) {
        finish(NSURLErrorCannotDecodeContentData, "Cannot decode the response body"_s);
        return;
    }
    if (result == CURLE_OK) {
        if (m_clientInteractions || m_deferred || m_windowFull)
            return;
        finish(m_finalHeaders || m_options.preconnect ? 0 : NSURLErrorBadServerResponse, "Missing HTTP response"_s);
        return;
    }
    int code = NSURLErrorUnknown;
    if (result == CURLE_URL_MALFORMAT)
        code = NSURLErrorBadURL;
    else if (result == CURLE_UNSUPPORTED_PROTOCOL)
        code = NSURLErrorUnsupportedURL;
    else if (result == CURLE_OPERATION_TIMEDOUT)
        code = NSURLErrorTimedOut;
    else if (result == CURLE_COULDNT_CONNECT)
        code = NSURLErrorCannotConnectToHost;
    else if (result == CURLE_COULDNT_RESOLVE_HOST || result == CURLE_COULDNT_RESOLVE_PROXY)
        code = NSURLErrorCannotFindHost;
    else if (result == CURLE_PEER_FAILED_VERIFICATION)
        code = NSURLErrorServerCertificateUntrusted;
    else if (result == CURLE_SSL_CLIENTCERT)
        code = NSURLErrorClientCertificateRequired;
    else if (result == CURLE_SSL_CONNECT_ERROR)
        code = NSURLErrorSecureConnectionFailed;
    else if (result == CURLE_LOGIN_DENIED || result == CURLE_AUTH_ERROR)
        code = NSURLErrorUserAuthenticationRequired;
    else if (result == CURLE_READ_ERROR)
        code = NSURLErrorCannotOpenFile;
    else if (result == CURLE_RECV_ERROR || result == CURLE_SEND_ERROR || result == CURLE_GOT_NOTHING || result == CURLE_PARTIAL_FILE)
        code = NSURLErrorNetworkConnectionLost;
    // TLS alerts distinguish a missing/rejected client identity from a transport disconnect.
    if (m_tls && m_tls->receivedAlert == SSL_AD_CERTIFICATE_REQUIRED)
        code = NSURLErrorClientCertificateRequired;
    else if (m_tls && m_tls->identity) {
        switch (m_tls->receivedAlert) {
        case SSL_AD_BAD_CERTIFICATE:
        case SSL_AD_UNSUPPORTED_CERTIFICATE:
        case SSL_AD_CERTIFICATE_REVOKED:
        case SSL_AD_CERTIFICATE_EXPIRED:
        case SSL_AD_CERTIFICATE_UNKNOWN:
        case SSL_AD_UNKNOWN_CA:
        case SSL_AD_ACCESS_DENIED:
            code = NSURLErrorClientCertificateRejected;
            break;
        }
    }
    finish(code, String::fromUTF8(m_errorBuffer[0] ? m_errorBuffer.data() : curl_easy_strerror(result)));
}

void CocoaCurlTransfer::curlDidFail()
{
    finish(NSURLErrorUnknown, "curl multi scheduler failed"_s);
}

void CocoaCurlTransfer::cancel()
{
    m_cancelled = true;
    if (!m_complete)
        finish(NSURLErrorCancelled, "Load cancelled"_s);
}

void CocoaCurlTransfer::invalidateClient()
{
    m_client = nullptr;
    cancel();
}

void CocoaCurlTransfer::finish(int code, const String& message)
{
    if (m_complete)
        return;
    updateTLS();
    ResourceError error;
    if (code) {
        auto userInfo = adoptNS([@{
            NSURLErrorFailingURLStringErrorKey: m_options.request.url().string().createNSString().get(),
            NSLocalizedDescriptionKey: message.createNSString().get()
        } mutableCopy]);
        if (auto url = m_options.request.url().createNSURL())
            userInfo.get()[NSURLErrorFailingURLErrorKey] = url.get();
        NSString *domain = NSURLErrorDomain;
        if (!m_uploadError.isEmpty()) {
            CFStreamError streamError { 0, -43 }; // FormDataStreamCFNet's fileNotFoundError.
            auto underlying = adoptCF(_CFErrorCreateWithStreamError(kCFAllocatorDefault, &streamError));
            userInfo.get()[NSUnderlyingErrorKey] = (NSError *)underlying.get();
            // Measured against stock on this host: a body stream carries its own failure out, so a
            // POSIX one arrives in that domain with its errno (ENOENT for a missing file, EISDIR for a
            // directory), while FormDataStreamCFNet's own open failure, CFStreamError { 0, -43 },
            // arrives as NSURLErrorUnknown. The callers pass the second; an errno refines it.
            if (m_uploadErrorCode) {
                domain = NSPOSIXErrorDomain;
                code = m_uploadErrorCode;
            }
        } else if (m_result && *m_result != CURLE_OK)
            userInfo.get()[NSUnderlyingErrorKey] = [NSError errorWithDomain:@"libcurl" code:*m_result userInfo:@{ NSLocalizedDescriptionKey: @(curl_easy_strerror(*m_result)) }];
        if (m_tls && m_tls->signingError)
            userInfo.get()[NSUnderlyingErrorKey] = (id)m_tls->signingError.get();
        if (m_tls && m_tls->trust)
            userInfo.get()[NSURLErrorFailingURLPeerTrustErrorKey] = (id)m_tls->trust.get();
        error = ResourceError([NSError errorWithDomain:domain code:code userInfo:userInfo.get()]);
    }
    finish(WTF::move(error));
}

void CocoaCurlTransfer::finish(ResourceError&& error)
{
    ASSERT(m_scheduler->runLoop().isCurrent());
    Ref protectedThis { *this };
    if (std::exchange(m_complete, true))
        return;
    m_running = false;
    updateTLS();
    updateMetrics();
    m_timer.stop();
    m_scheduler->remove(m_easy);
    if (m_routeResolver)
        m_routeResolver->cancel();
    closeUpload();
    m_metrics.responseEnd = MonotonicTime::now();
    m_metrics.markComplete();
    // The body still waiting behind a delivery goes ahead of the completion.
    if (!m_cancelled && !m_undeliveredData.isEmpty())
        postDelivery();
    m_scheduler->runLoop().dispatch([transfer = Ref { *this }, error = WTF::move(error)] {
        if (RefPtr client = transfer->m_client)
            client->curlCompleted(error, transfer->m_metrics);
    });
}
} // namespace WebCore
