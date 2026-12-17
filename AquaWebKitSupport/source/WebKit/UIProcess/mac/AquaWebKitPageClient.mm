/*
 * Copyright (C) 2010-2025 Apple Inc. All rights reserved.
 * Copyright (C) 2015-2026 Apple Inc. All rights reserved.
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

// AquaWebKitPageClient — PageClient backing WKView on this port.
//
// Safari 7 drives WebKit2 through WKView (an NSView), not WKWebView, so WKView creates its
// WebPageProxy with this PageClient in place of the upstream WKWebView + WebViewImpl +
// PageClientImpl stack (PageClientImpl is `final` and tightly coupled to WebViewImpl). It inherits
// the Cocoa-common behavior from PageClientImplCocoa and implements the view-geometry, layer
// hosting (TiledCoreAnimation), and coordinate-transform pieces directly against the backing
// NSView; the remaining PageClient surface is stubbed.
//
// The free functions at the bottom of this file are WKViewAquaWebKit.mm's entry points into it.

#import "config.h"

#if PLATFORM(MAC)

#import "DrawingAreaProxy.h"
#import "LayerTreeContext.h"
#import "NativeWebKeyboardEvent.h"
#import "PageClientImplCocoa.h"
#import "RemoteLayerTreeNode.h"
#import "TiledCoreAnimationDrawingAreaProxy.h"
#import "ViewSnapshotStore.h"
#import "WebColorPickerMac.h"
#import "WebDataListSuggestionsDropdownMac.h"
#import "WebDateTimePickerMac.h"
#import "NativeWebMouseEvent.h"
#import "WebContextMenuProxyMac.h"
#import "WebPageProxy.h"
#import "APIPageConfiguration.h"
#import "WindowServerConnection.h"
#import "WebPopupMenuProxyMac.h"
#import "WebProcessProxy.h"
#import "WebEditCommandProxy.h"
#import "UndoOrRedo.h"
#import "EditorState.h"
#import "WKEditCommand.h"
// navigator.share()'s picker (see showShareSheet).
#import "PickerDismissalReason.h"
#import "WKViewPrivate.h"
#import <WebCore/PlatformScreen.h>
#import <WebCore/ShareData.h>
#import <WebKit/WKShareSheet.h>
#import <wtf/cocoa/TypeCastsCocoa.h>

// WKView's promised-file drag entry point, implemented in WKViewAquaWebKit.mm.
// An internal bridge between this page client and its view, not Safari-7-facing SPI, so it is
// declared here. setPromisedDataForImage below is the only caller.
@interface NSView (WKViewPromisedImageData)
- (void)_wkSetPromisedImageData:(NSData *)imageData uti:(NSString *)uti filename:(const String&)filename extension:(const String&)extension title:(NSString *)title url:(NSString *)url visibleURL:(NSString *)visibleURL archiveBuffer:(NSData *)archiveData originIdentifier:(NSString *)originIdentifier;
@end
#import <WebCore/CGWindowUtilities.h>
#import <WebCore/ColorCocoa.h> // colorFromCocoaColor, for accentColor() below.
#import <WebCore/DictionaryLookup.h>
#import <WebCore/DictionaryPopupInfo.h>
// WebCore::ScrollbarStyle, consumed by recommendedScrollbarStyleDidChange.
#import <WebCore/ScrollTypes.h>
#import <WebCore/TextUndoInsertionMarkupMac.h>
#import <WebCore/Cursor.h>
#import <WebCore/IOSurface.h>
#if ENABLE(DRAG_SUPPORT)
#import <WebCore/ShareableBitmap.h>
#import <WebCore/DragItem.h>
#endif
#if ENABLE(FULLSCREEN_API)
#import "WebFullScreenManagerProxy.h"
#if USE(AUTOCORRECTION_PANEL)
// The autocorrection bubble, held as a member below.
#import "CorrectionPanel.h"
#endif
// The WKView full-screen path drives this upstream controller (see the
// AquaWebKitFullScreenManagerProxyClient comment), the same one the WKWebView path uses.
#import "WKFullScreenWindowController.h"
// Declares -[WKView createFullScreenWindow], sent below to the NSView-typed view.
#import "WKViewPrivate.h"
// The swipe/magnification controller the WKView owns, forwarded to below.
#import "ViewGestureController.h"
// The content-relative child windows dismissed on navigation and swipe-back.
#import <WebCore/TextIndicator.h>
#import <pal/mac/DataDetectorsSoftLink.h>
#import <pal/spi/cocoa/NSAccessibilitySPI.h>
#import <wtf/cocoa/TypeCastsCocoa.h>

// -[WKView _wkExistingGestureController] (WKViewAquaWebKit.mm) reports the
// controller without creating one, as WebViewImpl::gestureController() does.
@interface NSView (WKViewAquaWebKitGestureController)
- (WebKit::ViewGestureController *)_wkExistingGestureController;
- (void)_wkDropGestureController;
- (void)_wkClearPromisedImageDragData;
- (void)_wk_windowDidChangeScreen:(NSNotification *)notification;
@end
#endif
// The pieces navigator.clipboard's permission menu needs (see requestDOMPasteAccess).
#import <WebCore/LocalizedStrings.h>
#import <WebCore/PasteboardCustomData.h>
#import <WebCore/SharedBuffer.h>
#import <WebCore/DestinationColorSpace.h>
#import <WebCore/FloatRect.h>
#import <WebCore/FloatSize.h>
#import <WebCore/IntPoint.h>
#import <WebCore/IntRect.h>
#import <WebCore/IntSize.h>
#import <WebCore/Region.h>
#import <WebCore/ValidationBubble.h>
#import <WebCore/WebCoreCALayerExtras.h>
#import <WebCore/WebMediaSessionManager.h>
#import <pal/spi/mac/NSApplicationSPI.h> // -[NSApplication _effectiveAccentColor], for accentColor() below.
#import <QuartzCore/QuartzCore.h>
#import <AppKit/AppKit.h>
#import <wtf/RetainPtr.h>
// BEGIN/END_BLOCK_OBJC_EXCEPTIONS around the constraint re-activation the
// full-screen client performs, and objc_getClass for the autoresizing-constraint test it filters
// with (both mirroring WKFullScreenWindowController).
#import <objc/runtime.h>
#import <wtf/BlockObjCExceptions.h>

@interface WKResponderChainSink : NSResponder
- (id)initWithResponderChain:(NSResponder *)chain;
- (void)detach;
- (bool)didReceiveUnhandledCommand;
@end

// A layer-HOSTING subview for the WebContent render layer (the Safari-537
// WKView "_layerHostingView"/WKFlippedView design; see the m_layerHostingView member comment).
// Flipped to match WKView's coordinate system. Event-transparent: hit-testing returns nil so
// mouse events land on the WKView itself.
@interface WKAquaWebKitLayerHostingView : NSView
@end

@implementation WKAquaWebKitLayerHostingView
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end


#if ENABLE(DRAG_SUPPORT)
// WKView (in WKView.mm) implements this to start the OS drag
// session once startDrag has built the drag image. Declared here so the page
// client can invoke it on its NSView.
@interface NSView (WKViewDragSource)
- (void)_wk_beginDragWithImage:(NSImage *)dragImage atLocation:(NSPoint)dragLocation promisedAttachmentInfo:(const WebCore::PromisedAttachmentInfo&)promisedAttachmentInfo frameID:(std::optional<WebCore::FrameIdentifier>)frameID;
@end
#endif

// WKView's auto-layout intrinsic-content-size setter, invoked from
// intrinsicContentSizeDidChange so Mail's message view sizes to its content.
@interface NSView (WKViewAutoLayout)
- (void)_setIntrinsicContentSize:(NSSize)intrinsicContentSize;
@end

// WKView's unhandled-key-down re-dispatch (the WebViewImpl::doneWithKeyEvent
// m_keyDownEventBeingResent re-send), invoked from doneWithKeyEvent so menu key equivalents fire
// after the page declines a key-down it got first crack at via -[WKView performKeyEquivalent:].
@interface NSView (WKViewKeyResend)
- (void)_aquaWebKitResendUnhandledKeyDownEvent:(NSEvent *)event;
- (BOOL)_aquaWebKitIsExtensionInputEvent:(NSEvent *)event;
- (NSEvent *)_aquaWebKitLastMouseDownEvent;
- (NSTextInputContext *)_web_superInputContext;
- (void)_web_superDoCommandBySelector:(SEL)selector;
@end

// WKView's title-attribute tooltip setter (classic -addToolTipRect:/
// -view:stringForToolTip: mechanism), invoked from toolTipChanged so hover tooltips appear.
@interface NSView (WKViewToolTip)
- (void)_wkSetToolTip:(NSString *)string;
@end

// WKView's half of the WK2 remote-accessibility bridge, invoked from
// accessibilityWebProcessTokenReceived — it turns the WebContent process's token into the
// NSAccessibilityRemoteUIElement the view vends as its accessibility child.
@interface NSView (WKViewRemoteAccessibility)
- (void)_aquaWebKitSetAccessibilityWebProcessToken:(NSData *)token processIdentifier:(pid_t)pid;
- (void)_aquaWebKitUpdateRemoteAccessibilityRegistration:(BOOL)registerProcess;
- (void)_aquaWebKitRegisterUIProcessAccessibilityTokens;
@end

// 10.9 AppKit SPI consulted by viewLayerHostingMode() — whether the window's
// layer tree is composited by the WindowServer (every normal window) or in-process (iBooks'
// reader window returns NO).
@interface NSWindow (WKHostsLayersInWindowServer)
- (BOOL)_hostsLayersInWindowServer;
@end

namespace WebKit {

// Capture the on-screen window content, cropped to a view, for the ViewSnapshot
// capture below (back/forward swipe snapshots and Safari's Top Sites thumbnails). The same capture
// WebViewImpl::takeViewSnapshot performs, via CGWindowListCreateImage + AppKit coordinates instead of
// the private CGS hardware-capture path.
static RetainPtr<CGImageRef> cropWindowCaptureToView(NSView *view)
{
    if (!view)
        return nullptr;
    NSWindow *window = [view window];
    if (!window || ![window isVisible])
        return nullptr;
    CGWindowID windowID = (CGWindowID)[window windowNumber];
    if (!windowID)
        return nullptr;

    CGWindowImageOption imageOptions = kCGWindowImageBoundsIgnoreFraming | kCGWindowImageShouldBeOpaque;
    RetainPtr<CGImageRef> windowSnapshotImage = WebCore::cgWindowListCreateImage(CGRectNull, kCGWindowListOptionIncludingWindow, windowID, imageOptions);
    if (!windowSnapshotImage)
        return nullptr;

    CGFloat scale = [window backingScaleFactor] ?: 1;
    NSRect viewRectInScreen = [window convertRectToScreen:[view convertRect:[view bounds] toView:nil]];
    NSRect windowFrame = [window frame];

    // The captured image is top-left origin in backing pixels; map the (bottom-left origin,
    // points) view rect into it relative to the window frame.
    CGRect cropRectPx;
    cropRectPx.origin.x = (NSMinX(viewRectInScreen) - NSMinX(windowFrame)) * scale;
    cropRectPx.origin.y = (NSMaxY(windowFrame) - NSMaxY(viewRectInScreen)) * scale;
    cropRectPx.size.width = NSWidth(viewRectInScreen) * scale;
    cropRectPx.size.height = NSHeight(viewRectInScreen) * scale;
    if (cropRectPx.size.width < 1 || cropRectPx.size.height < 1)
        return nullptr;

    return adoptCF(CGImageCreateWithImageInRect(windowSnapshotImage.get(), cropRectPx));
}

#if ENABLE(FULLSCREEN_API)
// Element/video full screen for the WKView client, held as a member of the page
// client. It forwards to this tree's WKFullScreenWindowController — the same controller the WKWebView
// path uses — method for method, as PageClientImpl does.
//
// The controller gives the full-screen window a SPACE of its own, which keeps the browser window and
// its other tabs reachable one space over so a page cannot strand the user; see
// github.com/Wowfunhappy/WebKit/issues/48, and aquaWebKitLionStyleFullScreenEnabled() in
// WKFullScreenWindowController.mm for that issue's opt-out.
//
// The host window comes from -[WKView createFullScreenWindow], the Safari 7 SPI that lets the host
// post-process it: Safari overrides that method, calls super, and applies its own layer backing
// properties to whatever comes back.
class AquaWebKitFullScreenManagerProxyClient final : public WebFullScreenManagerProxyClient {
public:
    ~AquaWebKitFullScreenManagerProxyClient() { closeController(); }

    void closeFullScreenManager() final { closeController(); }

    bool isFullScreen() final { return m_controller && [m_controller isFullScreen]; }

    void enterFullScreen(WebCore::FloatSize, CompletionHandler<void(bool)>&& completionHandler) final
    {
        if (RetainPtr controller = ensureController())
            [controller enterFullScreen:WTF::move(completionHandler)];
        else
            completionHandler(false);
    }

#if ENABLE(QUICKLOOK_FULLSCREEN)
    void updateImageSource() final { }
#endif

    void exitFullScreen(CompletionHandler<void()>&& completionHandler) final
    {
        if (RetainPtr controller = ensureController())
            [controller exitFullScreen:WTF::move(completionHandler)];
        else
            completionHandler();
    }

    void beganEnterFullScreen(const WebCore::IntRect& initialFrame, const WebCore::IntRect& finalFrame, CompletionHandler<void(bool)>&& completionHandler) final
    {
        if (RetainPtr controller = ensureController())
            [controller beganEnterFullScreenWithInitialFrame:initialFrame finalFrame:finalFrame completionHandler:WTF::move(completionHandler)];
        else
            completionHandler(false);
    }

    void beganExitFullScreen(const WebCore::IntRect& initialFrame, const WebCore::IntRect& finalFrame, CompletionHandler<void()>&& completionHandler) final
    {
        if (RetainPtr controller = ensureController())
            [controller beganExitFullScreenWithInitialFrame:initialFrame finalFrame:finalFrame completionHandler:WTF::move(completionHandler)];
        else
            completionHandler();
    }

    // The view Safari 7 asks for through -[WKView fullScreenPlaceholderView], which it installs in the
    // tab's content container in the web view's place for the duration of the session.
    NSView *placeholderView() const
    {
        if (!m_controller || ![m_controller isFullScreen])
            return nil;
        // WebCoreFullScreenPlaceholderView is only forward-declared here; it is an NSView subclass.
        return (NSView *)[m_controller webViewPlaceholder];
    }

    NSView *m_view { nullptr };
    WeakPtr<WebPageProxy> m_page;

private:
    WKFullScreenWindowController *ensureController()
    {
        if (m_controller)
            return m_controller.get();
        RefPtr page = m_page.get();
        if (!page || !m_view)
            return nil;
        // -createFullScreenWindow is WKView's SPI and m_view is typed NSView, so
        // name the real receiver here. The view is always the WKView that createAquaWebKitPageClient()
        // was handed, which checked_objc_cast asserts.
        RetainPtr<NSWindow> window = [checked_objc_cast<WKView>(m_view) createFullScreenWindow];
        if (!window)
            return nil;
        m_controller = adoptNS([[WKFullScreenWindowController alloc] initWithWindow:window.get() webView:m_view page:*page]);
        return m_controller.get();
    }

    void closeController()
    {
        if (!m_controller)
            return;
        [m_controller close];
        m_controller = nil;
    }

    RetainPtr<WKFullScreenWindowController> m_controller;
};
#endif

class AquaWebKitPageClient final : public PageClientImplCocoa {
public:
    explicit AquaWebKitPageClient(NSView *view)
        : PageClientImplCocoa(nil)
        , m_view(view)
        , m_undoTarget(adoptNS([[WKEditorUndoTarget alloc] init]))
    {
#if ENABLE(FULLSCREEN_API)
        m_fullScreenClient.m_view = view;
#endif
    }

    // The popovers and panels anchored to page content, dismissed together when
    // the content under them goes away (WebViewImpl::dismissContentRelativeChildWindowsFromViewOnly).
    void dismissContentRelativeChildWindows();
    // WKWebView's -_web_dismissContentRelativeChildWindowsWithAnimation:.
    void dismissContentRelativeChildWindowsWithAnimation(bool animate);

    // -[WKView shareSheetDidDismiss:] calls this back, as WKWebView does WebViewImpl's.
    void shareSheetDidDismiss(WKShareSheet *);

    // The paste menu's delegate calls these back (see requestDOMPasteAccess).
    void handleDOMPasteRequestForCategoryWithResult(WebCore::DOMPasteAccessCategory, WebCore::DOMPasteAccessResponse);
    void hideDOMPasteMenuWithResult(WebCore::DOMPasteAccessResponse);

    void setPage(WebPageProxy* page)
    {
        m_page = page;
#if ENABLE(FULLSCREEN_API)
        // The full-screen client needs the page to ask the web process to
        // leave full screen when the user leaves the space behind WebKit's back.
        m_fullScreenClient.m_page = page;
#endif
    }
    void viewWillDeallocate()
    {
        m_view = nil;
#if ENABLE(FULLSCREEN_API)
        m_fullScreenClient.m_view = nil;
#endif
    }
#if ENABLE(FULLSCREEN_API)
    NSView *fullScreenPlaceholderView() const { return m_fullScreenClient.placeholderView(); }
#endif
    void viewDidChangeBackingProperties();
    void viewWillMoveToAnotherWindow();
    void setWindowOcclusionDetectionEnabled(bool enabled) { m_windowOcclusionDetectionEnabled = enabled; }
    bool windowOcclusionDetectionEnabled() const { return m_windowOcclusionDetectionEnabled; }
private:
    Ref<DrawingAreaProxy> createDrawingAreaProxy(WebProcessProxy&) final;
    void setViewNeedsDisplay(const WebCore::Region&) final;
    void requestScroll(const WebCore::FloatPoint& scrollPosition, const WebCore::IntPoint& scrollOrigin, WebCore::ScrollIsAnimated, WebCore::InterruptScrollAnimation) final;
    WebCore::FloatPoint viewScrollPosition() final;
    WebCore::IntSize viewSize() final;
    bool isViewWindowActive() final;
    bool isViewFocused() final;
    bool isActiveViewVisible() final;
    bool isViewVisible(NSView *, NSWindow *) const final;
    // PageClientImplCocoa::platformWindow() returns [webView() window], but this
    // client has no WKWebView (constructed with nil), so surface the WKView's window — used by
    // MediaPermissionUtilities::alertForPermission to host the getUserMedia consent sheet.
    CocoaWindow *platformWindow() const final;
#if PLATFORM(COCOA)
    bool canTakeForegroundAssertions() final;
#endif
    bool isViewInWindow() final;
    bool isMainViewVisible() final;
    bool isViewVisibleOrOccluded() final;
    bool isVisuallyIdle() final;
    void didFirstLayerFlush(const LayerTreeContext&) final;
    void installRenderLayer(CALayer *); // See the m_layerHostingView member comment.
#if ENABLE(TILED_CA_DRAWING_AREA)
    // WebKit-537 parity — report which hosted-context flavor the view's
    // current window can display (see the implementation comment).
    LayerHostingMode viewLayerHostingMode() final;
#endif
    void processWillSwap() final;
    void processDidExit() final;
    void handleProcessSwapOrExit();
    // Give the WebContent pid's remote-UI registration back when the page closes,
    // as WebViewImpl does from the same hook — otherwise a closed page whose view outlives it leaks it.
    void pageClosed() final;
    void didRelaunchProcess() final;
    void preferencesDidChange() final;
    void toolTipChanged(const String&, const String&) final;
#if PLATFORM(IOS_FAMILY)
    void decidePolicyForGeolocationPermissionRequest(WebFrameProxy&, const FrameInfoData&, Function<void(bool)>&) final;
#endif
    void didCommitLoadForMainFrame(const String& mimeType, bool useCustomContentProvider) final;
    void pageDidScroll(const WebCore::IntPoint&) final;
#if ENABLE(PDF_HUD)
    void createPDFHUD(PDFPluginIdentifier, WebCore::FrameIdentifier, const WebCore::IntRect&) final;
#endif
#if ENABLE(PDF_HUD)
    void updatePDFHUDLocation(PDFPluginIdentifier, const WebCore::IntRect&) final;
#endif
#if ENABLE(PDF_HUD)
    void removePDFHUD(PDFPluginIdentifier) final;
#endif
#if ENABLE(PDF_HUD)
    void removeAllPDFHUDs() final;
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
    void createPDFPageNumberIndicator(PDFPluginIdentifier, const WebCore::IntRect&, size_t pageCount) final;
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
    void updatePDFPageNumberIndicatorLocation(PDFPluginIdentifier, const WebCore::IntRect&) final;
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
    void updatePDFPageNumberIndicatorCurrentPage(PDFPluginIdentifier, size_t pageIndex) final;
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
    void removePDFPageNumberIndicator(PDFPluginIdentifier) final;
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
    void removeAnyPDFPageNumberIndicator() final;
#endif
    void didChangeContentSize(const WebCore::IntSize&) final;
#if ENABLE(DRAG_SUPPORT)
#if PLATFORM(GTK)
    void startDrag(WebCore::SelectionData&&, OptionSet<WebCore::DragOperation>, RefPtr<WebCore::ShareableBitmap>&& dragImage, WebCore::IntPoint&& dragImageHotspot) final;
#endif
    void startDrag(const WebCore::DragItem&, WebCore::ShareableBitmap::Handle&&, const std::optional<WebCore::NodeIdentifier>&, const std::optional<WebCore::FrameIdentifier>&) final;
#endif
    void setCursor(const WebCore::Cursor&) final;
    void setCursorHiddenUntilMouseMoves(bool) final;
    void registerEditCommand(Ref<WebEditCommandProxy>&&, UndoOrRedo) final;
    void clearAllEditCommands() final;
    bool canUndoRedo(UndoOrRedo) final;
    void executeUndoRedo(UndoOrRedo) final;
    void wheelEventWasNotHandledByWebCore(const NativeWebWheelEvent&) final;
#if PLATFORM(COCOA)
    void accessibilityWebProcessTokenReceived(std::span<const uint8_t>, pid_t) final;
#endif
#if PLATFORM(COCOA)
    bool executeSavedCommandBySelector(const String& selector) final;
#endif
#if PLATFORM(COCOA)
    void updateSecureInputState() final;
#endif
#if PLATFORM(COCOA)
    void resetSecureInputState() final;
#endif
#if PLATFORM(COCOA)
    void notifyInputContextAboutDiscardedComposition() final;
#endif
#if PLATFORM(COCOA)
    void makeFirstResponder() final;
#endif
#if PLATFORM(COCOA)
    void assistiveTechnologyMakeFirstResponder() final;
#endif
#if PLATFORM(COCOA)
    void setRemoteLayerTreeRootNode(RemoteLayerTreeNode*) final;
#endif
#if PLATFORM(COCOA)
    CALayer *acceleratedCompositingRootLayer() const final;
#endif
#if PLATFORM(COCOA)
#if ENABLE(MAC_GESTURE_EVENTS)
    void gestureEventWasNotHandledByWebCore(const NativeWebGestureEvent&) final;
#endif
#endif
#if PLATFORM(MAC)
    CALayer *headerBannerLayer() const final;
#endif
#if PLATFORM(MAC)
    CALayer *footerBannerLayer() const final;
#endif
#if PLATFORM(COCOA) || PLATFORM(GTK) || PLATFORM(WPE)
    void selectionDidChange() final;
#endif
#if PLATFORM(COCOA) || PLATFORM(GTK) || PLATFORM(WPE)
    RefPtr<ViewSnapshot> takeViewSnapshot(std::optional<WebCore::IntRect>&&) final;
#endif
#if PLATFORM(MAC)
    RefPtr<ViewSnapshot> takeViewSnapshot(std::optional<WebCore::IntRect>&&, ForceSoftwareCapturingViewportSnapshot) final;
#endif
#if USE(APPKIT)
    void setPromisedDataForImage(const String& pasteboardName, Ref<WebCore::FragmentedSharedBuffer>&& imageBuffer, const String& filename, const String& extension, const String& title, const String& url, const String& visibleURL, RefPtr<WebCore::FragmentedSharedBuffer>&& archiveBuffer, const String& originIdentifier) final;
#endif
    WebCore::FloatRect convertToDeviceSpace(const WebCore::FloatRect&) final;
    WebCore::FloatRect convertToUserSpace(const WebCore::FloatRect&) final;
    WebCore::IntPoint screenToRootView(const WebCore::IntPoint&) final;
    WebCore::IntPoint rootViewToScreen(const WebCore::IntPoint&) final;
    WebCore::IntRect rootViewToScreen(const WebCore::IntRect&) final;
    WebCore::IntPoint accessibilityScreenToRootView(const WebCore::IntPoint&) final;
    WebCore::IntRect rootViewToAccessibilityScreen(const WebCore::IntRect&) final;
#if PLATFORM(IOS_FAMILY)
    void relayAccessibilityNotification(String&&, RetainPtr<NSData>&&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void relayAriaNotifyNotification(const WebCore::AriaNotifyData&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void relayLiveRegionNotification(const WebCore::LiveRegionAnnouncementData&) final;
#endif
#if PLATFORM(MAC)
    WebCore::IntRect rootViewToWindow(const WebCore::IntRect&) final;
#endif
#if ENABLE(TWO_PHASE_CLICKS)
    void didNotHandleTapAsClick(const WebCore::IntPoint&) final;
#endif
    void doneWithKeyEvent(const NativeWebKeyboardEvent&, bool wasEventHandled) final;
#if ENABLE(TOUCH_EVENTS)
    void doneWithTouchEvent(const WebTouchEvent&, bool wasEventHandled) final;
#endif
#if ENABLE(IOS_TOUCH_EVENTS)
    void doneDeferringTouchStart(bool preventNativeGestures) final;
#endif
#if ENABLE(IOS_TOUCH_EVENTS)
    void doneDeferringTouchMove(bool preventNativeGestures) final;
#endif
#if ENABLE(IOS_TOUCH_EVENTS)
    void doneDeferringTouchEnd(bool preventNativeGestures) final;
#endif
    RefPtr<WebPopupMenuProxy> createPopupMenuProxy(WebPageProxy&) final;
#if ENABLE(CONTEXT_MENUS)
    Ref<WebContextMenuProxy> createContextMenuProxy(WebPageProxy&, FrameInfoData&&, ContextMenuContextData&&, const UserData&) final;
#endif
    RefPtr<WebColorPicker> createColorPicker(WebPageProxy&, const WebCore::Color& initialColor, const WebCore::IntRect&, ColorControlSupportsAlpha, Vector<WebCore::Color>&&, std::optional<WebCore::FrameIdentifier>) final;
    RefPtr<WebDataListSuggestionsDropdown> createDataListSuggestionsDropdown(WebPageProxy&) final;
    RefPtr<WebDateTimePicker> createDateTimePicker(WebPageProxy&) final;
#if PLATFORM(COCOA) || PLATFORM(GTK)
    Ref<WebCore::ValidationBubble> createValidationBubble(String&& message, const WebCore::ValidationBubble::Settings&) final;
#endif
#if PLATFORM(COCOA)
    CALayer *textIndicatorInstallationLayer() final;
#endif
#if PLATFORM(COCOA)
    void didPerformDictionaryLookup(const WebCore::DictionaryPopupInfo&) final;
#endif
#if HAVE(APP_ACCENT_COLORS)
    WebCore::Color accentColor() final;
#endif
#if HAVE(APP_ACCENT_COLORS)
#if PLATFORM(MAC)
    bool appUsesCustomAccentColor() final;
#endif
#endif
    void enterAcceleratedCompositingMode(const LayerTreeContext&) final;
    void exitAcceleratedCompositingMode() final;
    void updateAcceleratedCompositingMode(const LayerTreeContext&) final;
#if USE(DICTATION_ALTERNATIVES)
    void showDictationAlternativeUI(const WebCore::FloatRect& boundingBoxOfDictatedText, WebCore::DictationContext) final;
#endif
#if PLATFORM(MAC)
    void showCorrectionPanel(WebCore::AlternativeTextType, const WebCore::FloatRect& boundingBoxOfReplacedString, const String& replacedString, const String& replacementString, const Vector<String>& alternativeReplacementStrings) final;
#endif
#if PLATFORM(MAC)
    void dismissCorrectionPanel(WebCore::ReasonForDismissingAlternativeText) final;
#endif
#if PLATFORM(MAC)
    String dismissCorrectionPanelSoon(WebCore::ReasonForDismissingAlternativeText) final;
#endif
#if PLATFORM(MAC)
    void recordAutocorrectionResponse(WebCore::AutocorrectionResponse, const String& replacedString, const String& replacementString) final;
#endif
#if PLATFORM(MAC)
    void recommendedScrollbarStyleDidChange(WebCore::ScrollbarStyle) final;
#endif
#if PLATFORM(MAC)
    void handleControlledElementIDResponse(const String&) final;
#endif
#if PLATFORM(MAC)
    CGRect boundsOfLayerInLayerBackedWindowCoordinates(CALayer *) const final;
#endif
#if PLATFORM(MAC)
    bool useFormSemanticContext() const final;
#endif
#if PLATFORM(MAC)
    NSView *viewForPresentingRevealPopover() const final;
#endif
#if PLATFORM(MAC)
    void showPlatformContextMenu(NSMenu *, WebCore::IntPoint) final;
#endif
#if PLATFORM(MAC)
    void startWindowDrag() final;
#endif
#if PLATFORM(MAC)
    void setShouldSuppressFirstResponderChanges(bool) final;
#endif
#if PLATFORM(MAC)
    RetainPtr<NSView> inspectorAttachmentView() final;
#endif
#if PLATFORM(MAC)
    void intrinsicContentSizeDidChange(const WebCore::IntSize& intrinsicContentSize) final;
#endif
#if PLATFORM(MAC)
    void registerInsertionUndoGrouping() final;
#endif
#if PLATFORM(MAC)
    void setFocusedElementInputType(InputType) final;
#endif
#if PLATFORM(COCOA)
    void scrollingNodeScrollViewDidScroll(WebCore::ScrollingNodeID) final;
#endif
#if PLATFORM(COCOA)
    WebCore::DestinationColorSpace colorSpace() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void couldNotRestorePageState() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void restorePageState(std::optional<WebCore::FloatPoint> scrollPosition, const WebCore::FloatPoint& scrollOrigin, const WebCore::FloatBoxExtent& obscuredInsetsOnSave, double scale) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void restorePageCenterAndScale(std::optional<WebCore::FloatPoint> center, double scale) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void elementDidFocus(const FocusedElementInformation&, bool userIsInteracting, bool blurPreviousNode, OptionSet<WebCore::ActivityState> activityStateChanges, API::Object* userData) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void updateInputContextAfterBlurringAndRefocusingElement() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void didProgrammaticallyClearFocusedElement(WebCore::ElementContext&&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void updateFocusedElementInformation(const FocusedElementInformation&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void elementDidBlur() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void focusedElementDidChangeInputMode(WebCore::InputMode) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void didUpdateEditorState() final;
#endif
#if PLATFORM(IOS_FAMILY)
    bool isFocusingElement() final;
#endif
#if PLATFORM(IOS_FAMILY)
    bool interpretKeyEvent(const NativeWebKeyboardEvent&, KeyEventInterpretationContext&&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void saveImageToLibrary(Ref<WebCore::SharedBuffer>&&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void showPlaybackTargetPicker(bool hasVideo, const WebCore::IntRect& elementRect, WebCore::RouteSharingPolicy, const String&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void showDataDetectorsUIForPositionInformation(const InteractionInformationAtPosition&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    double minimumZoomScale() const final;
#endif
#if PLATFORM(IOS_FAMILY)
    WebCore::FloatRect documentRect() const final;
#endif
#if PLATFORM(IOS_FAMILY)
    void scrollingNodeScrollViewWillStartPanGesture(WebCore::ScrollingNodeID) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void scrollingNodeScrollWillStartScroll(std::optional<WebCore::ScrollingNodeID>) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void scrollingNodeScrollDidEndScroll(std::optional<WebCore::ScrollingNodeID>) final;
#endif
#if PLATFORM(IOS_FAMILY)
    Vector<String> mimeTypesWithCustomContentProviders() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void hardwareKeyboardAvailabilityChanged() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void showInspectorHighlight(const WebCore::InspectorOverlay::Highlight&) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void hideInspectorHighlight() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void showInspectorIndication() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void hideInspectorIndication() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void enableInspectorNodeSearch() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void disableInspectorNodeSearch() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void handleAutocorrectionContext(const WebAutocorrectionContext&) final;
#endif
#if PLATFORM(IOS_FAMILY)
#if HAVE(UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING)
    void handleAsynchronousCancelableScrollEvent(WKBaseScrollView *, WKBEScrollViewScrollUpdate *, void (^completion)(BOOL handled)) final;
#endif
#endif
#if PLATFORM(IOS_FAMILY)
    bool isSimulatingCompatibilityPointerTouches() const final;
#endif
#if PLATFORM(IOS_FAMILY)
    WebCore::FloatBoxExtent computedObscuredInset() const final;
#endif
#if PLATFORM(IOS_FAMILY)
    WebCore::Color contentViewBackgroundColor() final;
#endif
#if PLATFORM(IOS_FAMILY)
    WebCore::Color insertionPointColor() final;
#endif
#if PLATFORM(IOS_FAMILY)
    bool isScreenBeingCaptured() final;
#endif
#if PLATFORM(IOS_FAMILY)
    String sceneID() final;
#endif
#if PLATFORM(IOS_FAMILY)
    UIScreen *screen() final;
#endif
#if PLATFORM(IOS_FAMILY)
    void beginTextRecognitionForFullscreenVideo(WebCore::ShareableBitmap::Handle&&, AVPlayerViewController *) final;
#endif
#if PLATFORM(IOS_FAMILY)
    void cancelTextRecognitionForFullscreenVideo(AVPlayerViewController *) final;
#endif
#if PLATFORM(COCOA)
    void positionInformationDidChange(const InteractionInformationAtPosition&) final;
#endif
#if ENABLE(FULLSCREEN_API)
    WebFullScreenManagerProxyClient& fullScreenManagerProxyClient() final;
#endif
    void didFinishLoadingDataForCustomContentProvider(const String& suggestedFilename, std::span<const uint8_t>) final;
    void navigationGestureDidBegin() final;
    void navigationGestureWillEnd(bool willNavigate, WebBackForwardListItem&) final;
    void navigationGestureDidEnd(bool willNavigate, WebBackForwardListItem&) final;
    void navigationGestureDidEnd() final;
    void willRecordNavigationSnapshot(WebBackForwardListItem&) final;
    void didRemoveNavigationGestureSnapshot() final;
    // PageClient's default body is empty; the swipe snapshot needs this event.
    void didStartProvisionalLoadForMainFrame() final;
    void didFirstVisuallyNonEmptyLayoutForMainFrame() final;
    void didFinishNavigation(API::Navigation*) final;
    void didFailNavigation(API::Navigation*) final;
    void didSameDocumentNavigationForMainFrame(SameDocumentNavigationType) final;
    void didChangeBackgroundColor() final;
#if PLATFORM(MAC)
    void didPerformImmediateActionHitTest(const WebHitTestResultData&, bool contentPreventsDefault, API::Object*) final;
#endif
#if PLATFORM(MAC)
    NSObject *immediateActionAnimationControllerForHitTestResult(RefPtr<API::HitTestResult>, uint64_t, RefPtr<API::Object>) final;
#endif
#if ENABLE(WIRELESS_PLAYBACK_TARGET) && !PLATFORM(IOS_FAMILY)
    WebCore::WebMediaSessionManager& mediaSessionManager() final;
#endif
    void refView() final;
    void derefView() final;
    void didRestoreScrollPosition() final;
    WebCore::UserInterfaceLayoutDirection userInterfaceLayoutDirection() final;
#if USE(QUICK_LOOK)
    void requestPasswordForQuickLookDocument(const String& fileName, WTF::Function<void(const String&)>&&) final;
#endif
#if PLATFORM(IOS_FAMILY) && ENABLE(DRAG_SUPPORT)
    void willReceiveEditDragSnapshot() final;
#endif
#if PLATFORM(IOS_FAMILY) && ENABLE(DRAG_SUPPORT)
    void didReceiveEditDragSnapshot(RefPtr<WebCore::TextIndicator>&&) final;
#endif
#if ENABLE(MODEL_PROCESS)
    void didReceiveInteractiveModelElement(std::optional<WebCore::NodeIdentifier>) final;
#endif
    void requestDOMPasteAccess(WebCore::DOMPasteAccessCategory, WebCore::DOMPasteRequiresInteraction, WebCore::FrameIdentifier, const WebCore::IntRect& elementRect, const String& originIdentifier, CompletionHandler<void(WebCore::DOMPasteAccessResponse)>&&) final;
    bool showShareSheet(WebCore::ShareDataWithParsedURL&&, WTF::CompletionHandler<void(bool)>&&) final;
#if USE(WPE_RENDERER)
    UnixFileDescriptor hostFileDescriptor() final;
#endif
#if HAVE(TRANSLATION_UI_SERVICES) && ENABLE(CONTEXT_MENUS)
    bool canHandleContextMenuTranslation() const final;
#endif
#if HAVE(TRANSLATION_UI_SERVICES) && ENABLE(CONTEXT_MENUS)
    void handleContextMenuTranslation(const WebCore::TranslationContextMenuInfo&) final;
#endif
#if ENABLE(WRITING_TOOLS) && ENABLE(CONTEXT_MENUS)
    bool canHandleContextMenuWritingTools() const final;
#endif
#if USE(GRAPHICS_LAYER_WC)
    bool usesOffscreenRendering() const final;
#endif
#if ENABLE(VIDEO_PRESENTATION_MODE)
    void didEnterFullscreen() final;
#endif
#if ENABLE(VIDEO_PRESENTATION_MODE)
    void didExitFullscreen() final;
#endif
#if ENABLE(VIDEO_PRESENTATION_MODE)
    void didCleanupFullscreen() final;
#endif
#if PLATFORM(GTK) || PLATFORM(WPE)
    WebKitWebResourceLoadManager* webResourceLoadManager() final;
#endif
#if PLATFORM(IOS_FAMILY)
    UIViewController *presentingViewController() const final;
#endif
#if HAVE(SPATIAL_TRACKING_LABEL)
    String spatialTrackingLabel() const final;
#endif

    NSView *m_view { nullptr };
    WebPageProxy *m_page { nullptr };
#if USE(AUTOCORRECTION_PANEL)
    // The autocorrection bubble, as PageClientImplMac holds it.
    CorrectionPanel m_correctionPanel;
#endif
    // The navigator.clipboard paste-permission menu and the reply it owes the
    // web process, as WebViewImpl holds them.
    RetainPtr<NSMenu> m_domPasteMenu;
    RetainPtr<NSObject<NSMenuDelegate>> m_domPasteMenuDelegate;
    CompletionHandler<void(WebCore::DOMPasteAccessResponse)> m_domPasteRequestHandler;
    // navigator.share()'s picker, as WebViewImpl holds it.
    RetainPtr<WKShareSheet> m_shareSheet;
    RetainPtr<NSColorSpace> m_colorSpace;
    // Upstream's WebViewImpl default; -[WKView setWindowOcclusionDetectionEnabled:] carries the
    // embedder's choice through to isActiveViewVisible.
    bool m_windowOcclusionDetectionEnabled { true };
    RetainPtr<CALayer> m_rootLayer;
    // Dedicated layer-HOSTING subview carrying the WebContent render layer
    // (the Safari-537 WKView _layerHostingView design). The subview owns its layer via -setLayer:,
    // so the hosted content is independent of the WKView's own AppKit-owned backing layer.
    RetainPtr<NSView> m_layerHostingView;
    RetainPtr<WKEditorUndoTarget> m_undoTarget;
    bool m_inSecureInputState { false };
    // Whether the view's -inputContext is one: the page's editor state is content-editable.
    bool m_exposesInputContext { false };
#if ENABLE(FULLSCREEN_API)
    AquaWebKitFullScreenManagerProxyClient m_fullScreenClient;
#endif
};

// ===== Implemented PageClient surface =====

Ref<DrawingAreaProxy> AquaWebKitPageClient::createDrawingAreaProxy(WebProcessProxy& process)
{
    return TiledCoreAnimationDrawingAreaProxy::create(*m_page, process);
}

WebCore::IntSize AquaWebKitPageClient::viewSize()
{
    return WebCore::IntSize([m_view bounds].size);
}

bool AquaWebKitPageClient::isViewWindowActive()
{
    NSWindow *window = [m_view window];
    return [window isKeyWindow] || (window && [NSApp keyWindow] == window);
}

bool AquaWebKitPageClient::isViewFocused()
{
    NSWindow *window = [m_view window];
    return window && [window firstResponder] == m_view;
}

// See the declaration comment; the WKView's window hosts permission sheets.
CocoaWindow *AquaWebKitPageClient::platformWindow() const
{
    return [m_view window];
}

bool AquaWebKitPageClient::isActiveViewVisible()
{
    return isViewVisible(m_view, [m_view window]);
}

bool AquaWebKitPageClient::isViewVisible(NSView *view, NSWindow *window) const
{
    if (!window)
        return false;
    if ([view isHiddenOrHasHiddenAncestor])
        return false;
    if (!m_page || !m_page->configuration().backgroundTextExtractionEnabled()) {
        if (![window isVisible])
            return false;
        if (m_windowOcclusionDetectionEnabled && (window.occlusionState & NSWindowOcclusionStateVisible) != NSWindowOcclusionStateVisible)
            return false;
    }
    return true;
}

bool AquaWebKitPageClient::isMainViewVisible()
{
    return isActiveViewVisible();
}

bool AquaWebKitPageClient::isViewVisibleOrOccluded()
{
    // Upstream truth table (PageClientImpl::isViewVisibleOrOccluded) — window
    // visibility alone; an occluded window, an inactive-Space window, and a hidden view inside a
    // visible window all count as visible-or-occluded.
    return m_view && [[m_view window] isVisible];
}

bool AquaWebKitPageClient::isViewInWindow()
{
    return m_view && [m_view window];
}

bool AquaWebKitPageClient::isVisuallyIdle()
{
    return WindowServerConnection::singleton().applicationWindowModificationsHaveStopped() || !isActiveViewVisible();
}

bool AquaWebKitPageClient::canTakeForegroundAssertions()
{
    return true;
}

// The colour space the page composites in, chosen exactly as WebViewImpl does
// for WKWebView — the view's window, else the main screen, else sRGB.
WebCore::DestinationColorSpace AquaWebKitPageClient::colorSpace()
{
    if (!m_colorSpace) {
        m_colorSpace = [[m_view window] colorSpace];

        if (!m_colorSpace)
            m_colorSpace = [NSScreen mainScreen].colorSpace;

        if (!m_colorSpace)
            m_colorSpace = [NSColorSpace sRGBColorSpace];
    }

    return WebCore::DestinationColorSpace { [m_colorSpace CGColorSpace] };
}

// Sent by WKView when AppKit reports new backing properties, which is where a
// window that moved to a display with a different profile shows up. Same shape as
// WebViewImpl::viewDidChangeBackingProperties.
void AquaWebKitPageClient::viewDidChangeBackingProperties()
{
    RetainPtr<NSColorSpace> colorSpace = [[m_view window] colorSpace];
    if ([colorSpace isEqualTo:m_colorSpace.get()])
        return;

    m_colorSpace = nullptr;
    if (RefPtr drawingArea = m_page ? m_page->drawingArea() : nullptr)
        drawingArea->colorSpaceDidChange();
}

WebCore::FloatRect AquaWebKitPageClient::convertToDeviceSpace(const WebCore::FloatRect& rect)
{
    return WebCore::toDeviceSpace(rect, [m_view window]);
}

WebCore::FloatRect AquaWebKitPageClient::convertToUserSpace(const WebCore::FloatRect& rect)
{
    return WebCore::toUserSpace(rect, [m_view window]);
}

WebCore::IntPoint AquaWebKitPageClient::screenToRootView(const WebCore::IntPoint& point)
{
    NSWindow *window = [m_view window];
    if (!window)
        return point;
    NSPoint windowPoint = [window convertRectFromScreen:NSMakeRect(point.x(), point.y(), 0, 0)].origin;
    NSPoint viewPoint = [m_view convertPoint:windowPoint fromView:nil];
    return WebCore::IntPoint(static_cast<int>(viewPoint.x), static_cast<int>(viewPoint.y));
}

WebCore::IntPoint AquaWebKitPageClient::rootViewToScreen(const WebCore::IntPoint& point)
{
    NSWindow *window = [m_view window];
    if (!window)
        return point;
    NSPoint windowPoint = [m_view convertPoint:NSMakePoint(point.x(), point.y()) toView:nil];
    NSRect screenRect = [window convertRectToScreen:NSMakeRect(windowPoint.x, windowPoint.y, 0, 0)];
    return WebCore::IntPoint(static_cast<int>(screenRect.origin.x), static_cast<int>(screenRect.origin.y));
}

WebCore::IntRect AquaWebKitPageClient::rootViewToScreen(const WebCore::IntRect& rect)
{
    NSWindow *window = [m_view window];
    NSRect viewRect = [m_view convertRect:NSMakeRect(rect.x(), rect.y(), rect.width(), rect.height()) toView:nil];
    if (!window)
        return rect;
    NSRect screenRect = [window convertRectToScreen:viewRect];
    return WebCore::IntRect(static_cast<int>(screenRect.origin.x), static_cast<int>(screenRect.origin.y), static_cast<int>(screenRect.size.width), static_cast<int>(screenRect.size.height));
}

WebCore::IntRect AquaWebKitPageClient::rootViewToWindow(const WebCore::IntRect& rect)
{
    NSRect windowRect = [m_view convertRect:NSMakeRect(rect.x(), rect.y(), rect.width(), rect.height()) toView:nil];
    return WebCore::IntRect(static_cast<int>(windowRect.origin.x), static_cast<int>(windowRect.origin.y), static_cast<int>(windowRect.size.width), static_cast<int>(windowRect.size.height));
}

void AquaWebKitPageClient::makeFirstResponder()
{
    [[m_view window] makeFirstResponder:m_view];
}

void AquaWebKitPageClient::refView()
{
    [m_view retain];
}

void AquaWebKitPageClient::derefView()
{
    [m_view release];
}

// Install `renderLayer` as the sole sublayer of a dedicated layer-HOSTING
// subview of the WKView (the Safari-537 _layerHostingView design; stock 537
// _setAcceleratedCompositingModeRootLayer: is this same shape). The subview owns its layer via
// -setLayer:, keeping the hosted content independent of the WKView's AppKit-owned backing
// layer. Like 537, the render layer gets no frame: its (0,0) anchors the remote layer tree to
// the hosting view's top-left, and the web-process side sizes the content.
void AquaWebKitPageClient::installRenderLayer(CALayer *renderLayer)
{
    if (m_rootLayer)
        [m_rootLayer removeFromSuperlayer];
    m_rootLayer = renderLayer;

    if (!m_view || !renderLayer) {
        if (m_layerHostingView) {
            [m_layerHostingView removeFromSuperview];
            [m_layerHostingView setLayer:nil];
            [m_layerHostingView setWantsLayer:NO];
            m_layerHostingView = nullptr;
        }
        return;
    }

    if (!m_layerHostingView) {
        m_layerHostingView = adoptNS([[WKAquaWebKitLayerHostingView alloc] initWithFrame:[m_view bounds]]);
        [m_layerHostingView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        RetainPtr<CALayer> hostingRootLayer = adoptNS([[CALayer alloc] init]);
        [m_layerHostingView setLayer:hostingRootLayer.get()];
        [m_layerHostingView setWantsLayer:YES];
        [m_view addSubview:m_layerHostingView.get() positioned:NSWindowBelow relativeTo:nil];
    }
    [m_layerHostingView layer].sublayers = @[ renderLayer ];
}

void AquaWebKitPageClient::enterAcceleratedCompositingMode(const LayerTreeContext& context)
{
    RetainPtr<CALayer> renderLayer = [CALayer _web_renderLayerWithContextID:context.contextID shouldPreserveFlip:NO];
    installRenderLayer(renderLayer.get());
}

void AquaWebKitPageClient::updateAcceleratedCompositingMode(const LayerTreeContext& context)
{
    enterAcceleratedCompositingMode(context);
}

void AquaWebKitPageClient::exitAcceleratedCompositingMode()
{
    installRenderLayer(nil);
}

void AquaWebKitPageClient::didFirstLayerFlush(const LayerTreeContext& context)
{
    if (!context.isEmpty())
        enterAcceleratedCompositingMode(context);
}

#if ENABLE(TILED_CA_DRAWING_AREA)
// WebKit-537 parity. On 10.9 a CALayerHost only displays a hosted context
// whose flavor matches how its window composites layers: windows hosting their layer tree in the
// WindowServer (every normal window, and the default for windowless views) display
// CGS-connection contexts; windows compositing in-process ([NSWindow _hostsLayersInWindowServer]
// == NO — iBooks' reader window is the one known case) display only contexts created against
// this process's CARemoteLayerServer port. WebPageProxy::viewDidEnterWindow() re-queries this on
// every window attach and tells the web process to recreate its context on a change.
LayerHostingMode AquaWebKitPageClient::viewLayerHostingMode()
{
    NSWindow *window = [m_view window];
    if (window && ![window _hostsLayersInWindowServer])
        return LayerHostingMode::InProcess;
    return LayerHostingMode::InWindowServer;
}
#endif

void AquaWebKitPageClient::setRemoteLayerTreeRootNode(RemoteLayerTreeNode* rootNode)
{
    installRenderLayer(rootNode ? rootNode->layer() : nil);
}

CALayer *AquaWebKitPageClient::acceleratedCompositingRootLayer() const
{
    return m_rootLayer.get();
}

// ===== Stubs for the remaining PageClient surface =====

void AquaWebKitPageClient::setViewNeedsDisplay(const WebCore::Region&)
{ ASSERT_NOT_REACHED(); }
void AquaWebKitPageClient::requestScroll(const WebCore::FloatPoint& scrollPosition, const WebCore::IntPoint& scrollOrigin, WebCore::ScrollIsAnimated, WebCore::InterruptScrollAnimation)
{ }
WebCore::FloatPoint AquaWebKitPageClient::viewScrollPosition()
{ return { }; }
// WebViewImpl::handleProcessSwapOrExit, for what a WKView has. The remote accessibility element
// names the outgoing process, so it is dropped and the pid unregistered.
void AquaWebKitPageClient::handleProcessSwapOrExit()
{
    dismissContentRelativeChildWindowsWithAnimation(true);
    if (m_page)
        m_page->closeSharedPreviewPanelIfNecessary();

    notifyInputContextAboutDiscardedComposition();

    [m_view _aquaWebKitUpdateRemoteAccessibilityRegistration:NO];

    hideDOMPasteMenuWithResult(WebCore::DOMPasteAccessResponse::DeniedForGesture);
}
void AquaWebKitPageClient::processWillSwap()
{
    handleProcessSwapOrExit();
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->disconnectFromProcess();
}
void AquaWebKitPageClient::processDidExit()
{
    handleProcessSwapOrExit();
    [m_view _wkDropGestureController];
}
void AquaWebKitPageClient::pageClosed()
{
    [m_view _aquaWebKitUpdateRemoteAccessibilityRegistration:NO];
}
void AquaWebKitPageClient::didRelaunchProcess()
{
    // WebViewImpl::didRelaunchProcess: the gesture controller reconnects, and the relaunched WebContent
    // process, which has a fresh accessibility root and no display ID, gets the UI-process tokens and
    // the window's screen.
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->connectToProcess();

    [m_view _aquaWebKitRegisterUIProcessAccessibilityTokens];
    [m_view _wk_windowDidChangeScreen:nil];
}
void AquaWebKitPageClient::preferencesDidChange()
{ }
void AquaWebKitPageClient::toolTipChanged(const String&, const String& newToolTip)
{
    // Wire the title-attribute tooltip to WKView's classic -addToolTipRect:/
    // -view:stringForToolTip: mechanism (see -[WKView _wkSetToolTip:]); the reimplemented WKView does
    // not use WebViewImpl's NSToolTipManager path.
    if (m_view)
        [m_view _wkSetToolTip:newToolTip.createNSString().get()];
}
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::decidePolicyForGeolocationPermissionRequest(WebFrameProxy&, const FrameInfoData&, Function<void(bool)>&)
{ }
#endif
// WebViewImpl::updateSupportsArbitraryLayoutModes and ::pageDidScroll are the
// WKWebView layout-mode SPI and the hasScrolledContentsUnderTitlebar KVO, neither of which a WKView has.
void AquaWebKitPageClient::didCommitLoadForMainFrame(const String&, bool)
{
    dismissContentRelativeChildWindowsWithAnimation(true);
    [m_view _wkClearPromisedImageDragData];
}
// Whatever is anchored to the page's content goes away when the page scrolls. -[WKView scrollWheel:]
// dismisses it as a phased scroll gesture begins; wheels without gesture phases, the keyboard and
// the scroll bars scroll the page with no such event.
void AquaWebKitPageClient::pageDidScroll(const WebCore::IntPoint&)
{
    dismissContentRelativeChildWindows();
}
#if ENABLE(PDF_HUD)
void AquaWebKitPageClient::createPDFHUD(PDFPluginIdentifier, WebCore::FrameIdentifier, const WebCore::IntRect&)
{ }
#endif
#if ENABLE(PDF_HUD)
void AquaWebKitPageClient::updatePDFHUDLocation(PDFPluginIdentifier, const WebCore::IntRect&)
{ }
#endif
#if ENABLE(PDF_HUD)
void AquaWebKitPageClient::removePDFHUD(PDFPluginIdentifier)
{ }
#endif
#if ENABLE(PDF_HUD)
void AquaWebKitPageClient::removeAllPDFHUDs()
{ }
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
void AquaWebKitPageClient::createPDFPageNumberIndicator(PDFPluginIdentifier, const WebCore::IntRect&, size_t pageCount)
{ }
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
void AquaWebKitPageClient::updatePDFPageNumberIndicatorLocation(PDFPluginIdentifier, const WebCore::IntRect&)
{ }
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
void AquaWebKitPageClient::updatePDFPageNumberIndicatorCurrentPage(PDFPluginIdentifier, size_t pageIndex)
{ }
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
void AquaWebKitPageClient::removePDFPageNumberIndicator(PDFPluginIdentifier)
{ }
#endif
#if ENABLE(PDF_PAGE_NUMBER_INDICATOR)
void AquaWebKitPageClient::removeAnyPDFPageNumberIndicator()
{ }
#endif
void AquaWebKitPageClient::didChangeContentSize(const WebCore::IntSize&)
{ }
#if ENABLE(DRAG_SUPPORT)
#if PLATFORM(GTK)
void AquaWebKitPageClient::startDrag(WebCore::SelectionData&&, OptionSet<WebCore::DragOperation>, RefPtr<WebCore::ShareableBitmap>&& dragImage, WebCore::IntPoint&& dragImageHotspot)
{ }
#endif
// Hand the OS drag session off to the WKView. Mirrors WebViewImpl::startDrag.
void AquaWebKitPageClient::startDrag(const WebCore::DragItem& item, WebCore::ShareableBitmap::Handle&& dragImageHandle, const std::optional<WebCore::NodeIdentifier>&, const std::optional<WebCore::FrameIdentifier>& frameID)
{
    auto bitmap = WebCore::ShareableBitmap::create(WTF::move(dragImageHandle));
    if (!bitmap) {
        [m_view _wkClearPromisedImageDragData];
        m_page->dragCancelled();
        return;
    }

    RetainPtr dragCGImage = bitmap->createPlatformImage(WebCore::DontCopyBackingStore);
    auto dragNSImage = adoptNS([[NSImage alloc] initWithCGImage:dragCGImage.get() size:bitmap->size()]);
    WebCore::IntSize size([dragNSImage size]);
    size.scale(1.0 / m_page->deviceScaleFactor());
    [dragNSImage setSize:size];

    [m_view _wk_beginDragWithImage:dragNSImage.get() atLocation:NSMakePoint(item.dragLocationInWindowCoordinates.x(), item.dragLocationInWindowCoordinates.y()) promisedAttachmentInfo:item.promisedAttachmentInfo frameID:frameID];
}
#endif
void AquaWebKitPageClient::setCursor(const WebCore::Cursor& cursor)
{
    // WebCore asks the page client to change the cursor (hand over links, I-beam over
    // text, etc.). Mirrors PageClientImpl, minus the WebViewImpl-only image-analysis overlay check.
    if (!isViewWindowActive())
        return;
    if (!m_view)
        return;
    NSWindow *window = [m_view window];
    if (!window)
        return;

    // Don't fight AppKit if the pointer is actually over a different window.
    NSPoint mouseLocationInScreen = [NSEvent mouseLocation];
    if (window.windowNumber != [NSWindow windowNumberAtPoint:mouseLocationInScreen belowWindowWithWindowNumber:0])
        return;

    RetainPtr<NSCursor> platformCursor = cursor.platformCursor();
    if ([NSCursor currentCursor] == platformCursor.get())
        return;

    [platformCursor.get() set];

    if (cursor.type() == WebCore::Cursor::Type::None) {
        if ([NSCursor respondsToSelector:@selector(hideUntilChanged)])
            [NSCursor hideUntilChanged];
    }
}
void AquaWebKitPageClient::setCursorHiddenUntilMouseMoves(bool hiddenUntilMouseMoves)
{
    [NSCursor setHiddenUntilMouseMoves:hiddenUntilMouseMoves];
}
// The WKView undo surface. The WebProcess sends RegisterEditCommandForUndo and
// WebPageProxy routes it here; register the command with the view's NSUndoManager so the standard
// undo:/redo: actions drive WebEditCommandProxy::unapply()/reapply(). Mirrors
// WebViewImpl/PageClientImplMac.
void AquaWebKitPageClient::registerEditCommand(Ref<WebEditCommandProxy>&& command, UndoOrRedo undoOrRedo)
{
    auto actionName = command->label();
    auto commandObjC = adoptNS([[WKEditCommand alloc] initWithWebEditCommandProxy:WTF::move(command)]);

    RetainPtr undoManager = [m_view undoManager];
    [undoManager registerUndoWithTarget:m_undoTarget.get() selector:((undoOrRedo == UndoOrRedo::Undo) ? @selector(undoEditing:) : @selector(redoEditing:)) object:commandObjC.get()];
    if (!actionName.isEmpty())
        [undoManager setActionName:actionName.createNSString().get()];
}
void AquaWebKitPageClient::viewWillMoveToAnotherWindow()
{
    clearAllEditCommands();
}

void AquaWebKitPageClient::clearAllEditCommands()
{
    [[m_view undoManager] removeAllActionsWithTarget:m_undoTarget.get()];
}
bool AquaWebKitPageClient::canUndoRedo(UndoOrRedo undoOrRedo)
{
    RetainPtr undoManager = [m_view undoManager];
    return undoOrRedo == UndoOrRedo::Undo ? [undoManager canUndo] : [undoManager canRedo];
}
void AquaWebKitPageClient::executeUndoRedo(UndoOrRedo undoOrRedo)
{
    RetainPtr undoManager = [m_view undoManager];
    undoOrRedo == UndoOrRedo::Undo ? [undoManager undo] : [undoManager redo];
}
void AquaWebKitPageClient::wheelEventWasNotHandledByWebCore(const NativeWebWheelEvent& event)
{
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->wheelEventWasNotHandledByWebCore(event);
}
#if PLATFORM(COCOA)
// Hand the WebContent process's remote-accessibility token to WKView, which
// owns the NSAccessibilityRemoteUIElement that stands for the page in the UI process's AX tree
// (see the accessibility section of WKViewAquaWebKit.mm). PageClientImpl routes this to
// WebViewImpl::setAccessibilityWebProcessToken the same way; WKView just is not backed by one.
void AquaWebKitPageClient::accessibilityWebProcessTokenReceived(std::span<const uint8_t> data, pid_t pid)
{
    if (!m_view)
        return;
    RetainPtr<NSData> token = adoptNS([[NSData alloc] initWithBytes:data.data() length:data.size()]);
    [m_view _aquaWebKitSetAccessibilityWebProcessToken:token.get() processIdentifier:pid];
}
#endif
#if PLATFORM(COCOA)
bool AquaWebKitPageClient::executeSavedCommandBySelector(const String& selector)
{
    // The sink records unhandled commands and suppresses NSBeep.
    RetainPtr<WKResponderChainSink> sink = adoptNS([[WKResponderChainSink alloc] initWithResponderChain:m_view]);
    [m_view _web_superDoCommandBySelector:NSSelectorFromString(selector.createNSString().get())];
    [sink detach];
    return ![sink didReceiveUnhandledCommand];
}
#endif
// HIToolbox secure-event-input, forward-declared to keep <Carbon/Carbon.h> and
// its namespace pollution out of this file.
extern "C" OSStatus EnableSecureEventInput(void);
extern "C" OSStatus DisableSecureEventInput(void);

#if PLATFORM(COCOA)
// Enable secure event input and limit the input sources to Roman ones while a web password field is focused,
// as AppKit does for native password fields. Mirrors WebViewImpl::updateSecureInputState.
void AquaWebKitPageClient::updateSecureInputState()
{
    if (![[m_view window] isKeyWindow] || !isViewFocused()) {
        if (m_inSecureInputState) {
            DisableSecureEventInput();
            m_inSecureInputState = false;
        }
        return;
    }
    // WKView has a single input context for all editable areas (except for plug-ins).
    NSTextInputContext *context = [m_view _web_superInputContext];
    bool isInPasswordField = m_page && m_page->editorState().isInPasswordField;
    if (isInPasswordField) {
        if (!m_inSecureInputState)
            EnableSecureEventInput();
        static NeverDestroyed<RetainPtr<NSArray>> romanInputSources = adoptNS([[NSArray alloc] initWithObjects:&NSAllRomanInputSourcesLocaleIdentifier count:1]);
        [context setAllowedInputSourceLocales:romanInputSources.get().get()];
    } else {
        if (m_inSecureInputState)
            DisableSecureEventInput();
        [context setAllowedInputSourceLocales:nil];
    }
    m_inSecureInputState = isInPasswordField;
}
#endif
#if PLATFORM(COCOA)
void AquaWebKitPageClient::resetSecureInputState()
{
    if (m_inSecureInputState) {
        DisableSecureEventInput();
        m_inSecureInputState = false;
    }
}
#endif
#if PLATFORM(COCOA)
void AquaWebKitPageClient::notifyInputContextAboutDiscardedComposition()
{
    // <rdar://problem/9359055>: -discardMarkedText can only be called for active contexts.
    if (![[m_view window] isKeyWindow] || m_view != [[m_view window] firstResponder])
        return;

    // Inform the input method that we won't have an inline input area despite having been asked to.
    [[m_view _web_superInputContext] discardMarkedText];
}
#endif
#if PLATFORM(COCOA)
void AquaWebKitPageClient::assistiveTechnologyMakeFirstResponder()
{ [[m_view window] makeFirstResponder:m_view]; }
#endif
#if PLATFORM(COCOA)
#if ENABLE(MAC_GESTURE_EVENTS)
void AquaWebKitPageClient::gestureEventWasNotHandledByWebCore(const NativeWebGestureEvent&)
{ }
#endif
#endif
#if PLATFORM(MAC)
CALayer *AquaWebKitPageClient::headerBannerLayer() const
{ return { }; }
#endif
#if PLATFORM(MAC)
CALayer *AquaWebKitPageClient::footerBannerLayer() const
{ return { }; }
#endif
#if PLATFORM(COCOA) || PLATFORM(GTK) || PLATFORM(WPE)
// WebViewImpl::selectionDidChange's other work is its own private state
// (m_softSpaceRange) and HAVE(TOUCH_BAR); the font-manager update reads only the page.
void AquaWebKitPageClient::selectionDidChange()
{
    if (!m_page)
        return;

    // As WebHTMLView's _updateSelectionForInputManager: let AppKit cache a potentially changed input context, which
    // 10.9's AppKit reads when it updates its windows. WebCore routinely sets the selection to None when editing,
    // and IMs become unhappy when an input context suddenly turns nil, see bug 26009.
    bool exposesInputContext = m_page->editorState().isContentEditable;
    if (exposesInputContext != m_exposesInputContext) {
        m_exposesInputContext = exposesInputContext;
        if (m_page->editorState().selectionType != WebCore::SelectionType::None)
            [NSApp updateWindows];
    }

    BOOL fontPanelIsVisible = NSFontPanel.sharedFontPanelExists && NSFontPanel.sharedFontPanel.visible;
    if (!fontPanelIsVisible && !(m_page->isEditable() && m_page->editorState().isContentRichlyEditable))
        return;

    m_page->requestFontAttributesAtSelectionStart([] (auto& attributes) {
        if (!attributes.font)
            return;

        RetainPtr nsFont = (__bridge NSFont *)attributes.font->ctFont();
        if (!nsFont)
            return;

        [NSFontManager.sharedFontManager setSelectedFont:nsFont.get() isMultiple:attributes.hasMultipleFonts];
        [NSFontManager.sharedFontManager setSelectedAttributes:attributes.createDictionary().get() isMultiple:attributes.hasMultipleFonts];
    });
}
#endif
#if PLATFORM(COCOA) || PLATFORM(GTK) || PLATFORM(WPE)
// Wrap the WKView's on-screen content in a ViewSnapshot. ViewSnapshotStore feeds both
// back/forward swipe snapshots and Safari's Top Sites thumbnails; the capture itself is
// cropWindowCaptureToView above.
static RefPtr<ViewSnapshot> captureViewSnapshot(NSView *view)
{
    RetainPtr<CGImageRef> croppedSnapshotImage = cropWindowCaptureToView(view);
    if (!croppedSnapshotImage)
        return nullptr;

    auto surface = WebCore::IOSurface::createFromImage(nullptr, croppedSnapshotImage.get());
    if (!surface)
        return nullptr;

    return ViewSnapshot::create(WTF::move(surface));
}

RefPtr<ViewSnapshot> AquaWebKitPageClient::takeViewSnapshot(std::optional<WebCore::IntRect>&&)
{ return captureViewSnapshot(m_view); }
#endif
#if PLATFORM(MAC)
RefPtr<ViewSnapshot> AquaWebKitPageClient::takeViewSnapshot(std::optional<WebCore::IntRect>&&, ForceSoftwareCapturingViewportSnapshot)
{ return captureViewSnapshot(m_view); }
#endif
#if USE(APPKIT)
void AquaWebKitPageClient::setPromisedDataForImage(const String& pasteboardName, Ref<WebCore::FragmentedSharedBuffer>&& imageBuffer, const String& filename, const String& extension, const String& title, const String& url, const String& visibleURL, RefPtr<WebCore::FragmentedSharedBuffer>&& archiveBuffer, const String& originIdentifier)
{
    // PageClientImpl routes this to WebViewImpl::setPromisedDataForImage with the image the buffer makes; the
    // view's promise needs the image's bytes and its UTI, which the filename extension WebCore passes names.
    UNUSED_PARAM(pasteboardName);
    RetainPtr imageData = imageBuffer->makeContiguous()->createNSData();
    RetainPtr archiveData = archiveBuffer ? archiveBuffer->makeContiguous()->createNSData() : RetainPtr<NSData> { };
    RetainPtr uti = adoptCF(UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, extension.createCFString().get(), nullptr));
    [m_view _wkSetPromisedImageData:imageData.get() uti:(__bridge NSString *)uti.get() filename:filename extension:extension title:title.createNSString().get() url:url.createNSString().get() visibleURL:visibleURL.createNSString().get() archiveBuffer:archiveData.get() originIdentifier:originIdentifier.createNSString().get()];
}
#endif
WebCore::IntPoint AquaWebKitPageClient::accessibilityScreenToRootView(const WebCore::IntPoint& point)
{ return screenToRootView(point); }
WebCore::IntRect AquaWebKitPageClient::rootViewToAccessibilityScreen(const WebCore::IntRect& rect)
{ return rootViewToScreen(rect); }
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::relayAccessibilityNotification(String&&, RetainPtr<NSData>&&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::relayAriaNotifyNotification(const WebCore::AriaNotifyData&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::relayLiveRegionNotification(const WebCore::LiveRegionAnnouncementData&)
{ }
#endif
#if ENABLE(TWO_PHASE_CLICKS)
void AquaWebKitPageClient::didNotHandleTapAsClick(const WebCore::IntPoint&)
{ }
#endif
void AquaWebKitPageClient::doneWithKeyEvent(const NativeWebKeyboardEvent& event, bool wasEventHandled)
{
    // Mirror WebViewImpl::doneWithKeyEvent — hide the cursor while typing,
    // and re-dispatch unhandled key-downs to AppKit so Safari's menu key equivalents still fire
    // after the page declined them in -[WKView performKeyEquivalent:].
    NSEvent *nativeEvent = event.nativeEvent();
    if (!nativeEvent || [nativeEvent type] != NSEventTypeKeyDown)
        return;
    // A key an extension gives the page goes no further, as a DevTools-synthesized key does in Chrome.
    if ([m_view _aquaWebKitIsExtensionInputEvent:nativeEvent])
        return;
    if (wasEventHandled) {
        [NSCursor setHiddenUntilMouseMoves:YES];
        return;
    }
    [m_view _aquaWebKitResendUnhandledKeyDownEvent:nativeEvent];
}
#if ENABLE(TOUCH_EVENTS)
void AquaWebKitPageClient::doneWithTouchEvent(const WebTouchEvent&, bool wasEventHandled)
{ }
#endif
#if ENABLE(IOS_TOUCH_EVENTS)
void AquaWebKitPageClient::doneDeferringTouchStart(bool preventNativeGestures)
{ }
#endif
#if ENABLE(IOS_TOUCH_EVENTS)
void AquaWebKitPageClient::doneDeferringTouchMove(bool preventNativeGestures)
{ }
#endif
#if ENABLE(IOS_TOUCH_EVENTS)
void AquaWebKitPageClient::doneDeferringTouchEnd(bool preventNativeGestures)
{ }
#endif
// Whether the mouse-down or key event the page is processing, which a menu the page shows answers, is an
// extension's (LegacyExtensionInput.mm). Input from an extension shows no native menu, as WebPageProxy shows
// none for WebAutomationSession's simulated input: the menu's nested run loop holds the input that follows it.
static bool isProcessingExtensionInput(WebPageProxy& page, NSView *view)
{
    if (auto* event = page.popupMenuClient().currentlyProcessedMouseDownEvent(); event && [view _aquaWebKitIsExtensionInputEvent:event->nativeEvent()])
        return true;
    return page.isProcessingKeyboardEvents() && [view _aquaWebKitIsExtensionInputEvent:page.firstQueuedKeyEvent().nativeEvent()];
}

// The popup menu of a select an extension's input opens: shown and dismissed at once, keeping the selection,
// as a cancelled native popup reports.
class ExtensionInputPopupMenuProxy final : public WebPopupMenuProxy {
public:
    static Ref<ExtensionInputPopupMenuProxy> create(WebPopupMenuProxy::Client& client)
    {
        return adoptRef(*new ExtensionInputPopupMenuProxy(client));
    }

private:
    explicit ExtensionInputPopupMenuProxy(WebPopupMenuProxy::Client& client)
        : WebPopupMenuProxy(client)
    {
    }

    void showPopupMenu(const WebCore::IntRect&, WebCore::TextDirection, double, const Vector<WebPopupItem>&, const PlatformPopupMenuData&, int32_t selectedIndex) final
    {
        if (CheckedPtr client = this->client())
            client->valueChangedForPopupMenu(this, selectedIndex);
    }
    void hidePopupMenu() final { }
};

RefPtr<WebPopupMenuProxy> AquaWebKitPageClient::createPopupMenuProxy(WebPageProxy& page)
{
    if (isProcessingExtensionInput(page, m_view))
        return ExtensionInputPopupMenuProxy::create(protect(page.popupMenuClient()));
    // Back the WKView path's <select> dropdowns with the standard AppKit popup proxy
    // (PageClientImpl does the same).
    return WebPopupMenuProxyMac::create(m_view, protect(page.popupMenuClient()));
}
#if ENABLE(CONTEXT_MENUS)
// The context menu of an extension's input: shown and dismissed at once.
class ExtensionInputContextMenuProxy final : public WebContextMenuProxy {
public:
    static Ref<ExtensionInputContextMenuProxy> create(WebPageProxy& page, FrameInfoData&& frameInfo, ContextMenuContextData&& context, const UserData& userData)
    {
        return adoptRef(*new ExtensionInputContextMenuProxy(page, WTF::move(frameInfo), WTF::move(context), userData));
    }

private:
    ExtensionInputContextMenuProxy(WebPageProxy& page, FrameInfoData&& frameInfo, ContextMenuContextData&& context, const UserData& userData)
        : WebContextMenuProxy(page, WTF::move(frameInfo), WTF::move(context), userData)
    {
    }

    void show() final
    {
        if (RefPtr page = this->page())
            page->clearWaitingForContextMenuToShow();
    }
    void showContextMenuWithItems(Vector<Ref<WebContextMenuItem>>&&) final { }
    NSMenu *platformMenu() const final { return nil; }
    RetainPtr<NSArray> platformData() const final { return nil; }
};

Ref<WebContextMenuProxy> AquaWebKitPageClient::createContextMenuProxy(WebPageProxy& page, FrameInfoData&& frameInfo, ContextMenuContextData&& context, const UserData& userData)
{
    if (isProcessingExtensionInput(page, m_view))
        return ExtensionInputContextMenuProxy::create(page, WTF::move(frameInfo), WTF::move(context), userData);
    // Back right-click / control-click menus with the standard AppKit context-menu proxy
    // (PageClientImpl does the same).
    return WebContextMenuProxyMac::create(m_view, page, WTF::move(frameInfo), WTF::move(context), userData);
}
#endif
RefPtr<WebColorPicker> AquaWebKitPageClient::createColorPicker(WebPageProxy& page, const WebCore::Color& initialColor, const WebCore::IntRect& rect, ColorControlSupportsAlpha supportsAlpha, Vector<WebCore::Color>&& suggestions, std::optional<WebCore::FrameIdentifier> frameID)
{
    return WebColorPickerMac::create(protect(page.colorPickerClient()).ptr(), initialColor, rect, supportsAlpha, WTF::move(suggestions), m_view, frameID);
}
RefPtr<WebDataListSuggestionsDropdown> AquaWebKitPageClient::createDataListSuggestionsDropdown(WebPageProxy& page)
{
    // Mirror PageClientImplMac — vend the real AppKit dropdown so a datalist
    // input shows its suggestions.
    return WebDataListSuggestionsDropdownMac::create(page, m_view);
}
RefPtr<WebDateTimePicker> AquaWebKitPageClient::createDateTimePicker(WebPageProxy& page)
{
    // Mirror PageClientImplMac — vend the real calendar picker for
    // <input type=date>.
    return WebDateTimePickerMac::create(page, m_view);
}
#if PLATFORM(COCOA) || PLATFORM(GTK)
Ref<WebCore::ValidationBubble> AquaWebKitPageClient::createValidationBubble(String&& message, const WebCore::ValidationBubble::Settings& settings)
{
    // HTML form-validation bubbles (e.g. a required field left empty on submit) reach here.
    return WebCore::ValidationBubble::create(m_view, WTF::move(message), settings);
}
#endif
#if PLATFORM(COCOA)
CALayer *AquaWebKitPageClient::textIndicatorInstallationLayer()
{
    // The parent layer for every text indicator, most visibly the find
    // overlay's yellow highlight on the current match (#85). WebPageProxy::setTextIndicator adds
    // the WebTextIndicatorLayer as a sublayer of this layer, so it must belong to a live layer
    // tree: WKView hosts the WebContent render layer in a dedicated layer-hosting subview (see
    // installRenderLayer above), and the indicator goes into that same hosting layer — exactly
    // what WebViewImpl::textIndicatorInstallationLayer returns for WKWebView. Both hosting views
    // are flipped, so the root-view coordinates the indicator's frame is expressed in land right
    // side up.
    return [m_layerHostingView layer];
}
#endif
#if PLATFORM(COCOA)
// WebPageProxy::didPerformDictionaryLookup presents the popup through DictionaryLookup::showPopup. Upstream's
// page client also has WebViewImpl observe LUNotificationPopoverWillClose, which 10.9's Lookup.framework
// does not post.
void AquaWebKitPageClient::didPerformDictionaryLookup(const WebCore::DictionaryPopupInfo&)
{
}
#endif
#if HAVE(APP_ACCENT_COLORS)
WebCore::Color AquaWebKitPageClient::accentColor()
{ return WebCore::colorFromCocoaColor([NSApp _effectiveAccentColor]); }
#endif
#if HAVE(APP_ACCENT_COLORS)
#if PLATFORM(MAC)
bool AquaWebKitPageClient::appUsesCustomAccentColor()
{ return { }; }
#endif
#endif
#if USE(DICTATION_ALTERNATIVES)
void AquaWebKitPageClient::showDictationAlternativeUI(const WebCore::FloatRect& boundingBoxOfDictatedText, WebCore::DictationContext)
{ }
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::showCorrectionPanel(WebCore::AlternativeTextType type, const WebCore::FloatRect& boundingBoxOfReplacedString, const String& replacedString, const String& replacementString, const Vector<String>& alternativeReplacementStrings)
{
#if USE(AUTOCORRECTION_PANEL)
    if (m_page)
        m_correctionPanel.show(m_view, *m_page, type, boundingBoxOfReplacedString, replacedString, replacementString, alternativeReplacementStrings);
#endif
}
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::dismissCorrectionPanel(WebCore::ReasonForDismissingAlternativeText reason)
{
#if USE(AUTOCORRECTION_PANEL)
    m_correctionPanel.dismiss(reason);
#endif
}
#endif
#if PLATFORM(MAC)
String AquaWebKitPageClient::dismissCorrectionPanelSoon(WebCore::ReasonForDismissingAlternativeText reason)
{
#if USE(AUTOCORRECTION_PANEL)
    return m_correctionPanel.dismiss(reason);
#else
    return String();
#endif
}
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::recordAutocorrectionResponse(WebCore::AutocorrectionResponse response, const String& replacedString, const String& replacementString)
{
#if USE(AUTOCORRECTION_PANEL)
    if (!m_page)
        return;

    // Upstream's toCorrectionResponse is file-static in PageClientImplMac.mm,
    // which shares a unified source with this file, so the mapping is spelled out here.
    auto correctionResponse = [&] {
        switch (response) {
        case WebCore::AutocorrectionResponse::Reverted:
            return NSCorrectionResponseReverted;
        case WebCore::AutocorrectionResponse::Edited:
            return NSCorrectionResponseEdited;
        case WebCore::AutocorrectionResponse::Accepted:
            return NSCorrectionResponseAccepted;
        }

        ASSERT_NOT_REACHED();
        return NSCorrectionResponseAccepted;
    }();

    CorrectionPanel::recordAutocorrectionResponse(*m_page, m_page->spellDocumentTag(), correctionResponse, replacedString, replacementString);
#endif
}
#endif
#if PLATFORM(MAC)
// Recreate the WKView's mouse-tracking area with options matching the new
// scrollbar style (legacy scrollbars rely on tracking the mouse all the time, overlay scrollbars
// only need tracking while the window is key), mirroring PageClientImpl::
// recommendedScrollbarStyleDidChange. The tracking area — installed by the WKView designated
// initializer — is what delivers mouseMoved: to the view when it is not the window's first
// responder, which keeps cursor changes and CSS :hover working.
void AquaWebKitPageClient::recommendedScrollbarStyleDidChange(WebCore::ScrollbarStyle newStyle)
{
    if (!m_view)
        return;
    NSTrackingAreaOptions options = NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingInVisibleRect;
    options |= newStyle == WebCore::ScrollbarStyle::AlwaysVisible ? NSTrackingActiveAlways : NSTrackingActiveInKeyWindow;
    RetainPtr<NSArray> existingAreas = adoptNS([[m_view trackingAreas] copy]);
    for (NSTrackingArea *area in existingAreas.get())
        [m_view removeTrackingArea:area];
    RetainPtr<NSTrackingArea> trackingArea = adoptNS([[NSTrackingArea alloc] initWithRect:[m_view frame] options:options owner:m_view userInfo:nil]);
    [m_view addTrackingArea:trackingArea.get()];
}
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::handleControlledElementIDResponse(const String&)
{ }
#endif
#if PLATFORM(MAC)
CGRect AquaWebKitPageClient::boundsOfLayerInLayerBackedWindowCoordinates(CALayer *layer) const
{
    RetainPtr<CALayer> windowContentLayer = static_cast<NSView *>([[m_view window] contentView]).layer;
    ASSERT(windowContentLayer);

    return [windowContentLayer convertRect:layer.bounds fromLayer:layer];
}
#endif
#if PLATFORM(MAC)
bool AquaWebKitPageClient::useFormSemanticContext() const
{ return { }; }
#endif
#if PLATFORM(MAC)
NSView *AquaWebKitPageClient::viewForPresentingRevealPopover() const
{ return m_view; }
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::showPlatformContextMenu(NSMenu *menu, WebCore::IntPoint location)
{ [menu popUpMenuPositioningItem:nil atLocation:location inView:m_view]; }
#endif
#if PLATFORM(MAC)
// The mouse-down the view recorded, as WebViewImpl::startWindowDrag passes it.
void AquaWebKitPageClient::startWindowDrag()
{ [[m_view window] performWindowDragWithEvent:[m_view _aquaWebKitLastMouseDownEvent]]; }
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::setShouldSuppressFirstResponderChanges(bool)
{ }
#endif
#if PLATFORM(MAC)
// The view the Web Inspector docks alongside, as WebViewImpl reports it. WKView's
// _setInspectorAttachmentView: SPI postdates Safari 7, so the WKView is always the attachment view.
RetainPtr<NSView> AquaWebKitPageClient::inspectorAttachmentView()
{ return m_view; }
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::intrinsicContentSizeDidChange(const WebCore::IntSize& intrinsicContentSize)
{
    // Forward the web process's laid-out content size to the WKView's
    // auto-layout SPI so self-sizing embedders (Mail's message viewer) size to fit.
    [m_view _setIntrinsicContentSize:NSMakeSize(intrinsicContentSize.width(), intrinsicContentSize.height())];
}
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::registerInsertionUndoGrouping()
{
    // Coalesce typed-character insertions into proper undo groups,
    // so Cmd+Z removes a typing run, matching AppKit text fields.
    WebCore::registerInsertionUndoGroupingWithUndoManager([m_view undoManager]);
}
#endif
#if PLATFORM(MAC)
void AquaWebKitPageClient::setFocusedElementInputType(InputType)
{ }
#endif
#if PLATFORM(COCOA)
void AquaWebKitPageClient::scrollingNodeScrollViewDidScroll(WebCore::ScrollingNodeID)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::couldNotRestorePageState()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::restorePageState(std::optional<WebCore::FloatPoint> scrollPosition, const WebCore::FloatPoint& scrollOrigin, const WebCore::FloatBoxExtent& obscuredInsetsOnSave, double scale)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::restorePageCenterAndScale(std::optional<WebCore::FloatPoint> center, double scale)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::elementDidFocus(const FocusedElementInformation&, bool userIsInteracting, bool blurPreviousNode, OptionSet<WebCore::ActivityState> activityStateChanges, API::Object* userData)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::updateInputContextAfterBlurringAndRefocusingElement()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::didProgrammaticallyClearFocusedElement(WebCore::ElementContext&&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::updateFocusedElementInformation(const FocusedElementInformation&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::elementDidBlur()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::focusedElementDidChangeInputMode(WebCore::InputMode)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::didUpdateEditorState()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
bool AquaWebKitPageClient::isFocusingElement()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
bool AquaWebKitPageClient::interpretKeyEvent(const NativeWebKeyboardEvent&, KeyEventInterpretationContext&&)
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::saveImageToLibrary(Ref<WebCore::SharedBuffer>&&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::showPlaybackTargetPicker(bool hasVideo, const WebCore::IntRect& elementRect, WebCore::RouteSharingPolicy, const String&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::showDataDetectorsUIForPositionInformation(const InteractionInformationAtPosition&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
double AquaWebKitPageClient::minimumZoomScale() const
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
WebCore::FloatRect AquaWebKitPageClient::documentRect() const
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::scrollingNodeScrollViewWillStartPanGesture(WebCore::ScrollingNodeID)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::scrollingNodeScrollWillStartScroll(std::optional<WebCore::ScrollingNodeID>)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::scrollingNodeScrollDidEndScroll(std::optional<WebCore::ScrollingNodeID>)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
Vector<String> AquaWebKitPageClient::mimeTypesWithCustomContentProviders()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::hardwareKeyboardAvailabilityChanged()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::showInspectorHighlight(const WebCore::InspectorOverlay::Highlight&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::hideInspectorHighlight()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::showInspectorIndication()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::hideInspectorIndication()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::enableInspectorNodeSearch()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::disableInspectorNodeSearch()
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::handleAutocorrectionContext(const WebAutocorrectionContext&)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
#if HAVE(UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING)
void AquaWebKitPageClient::handleAsynchronousCancelableScrollEvent(WKBaseScrollView *, WKBEScrollViewScrollUpdate *, void (^completion)(BOOL handled))
{ }
#endif
#endif
#if PLATFORM(IOS_FAMILY)
bool AquaWebKitPageClient::isSimulatingCompatibilityPointerTouches() const
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
WebCore::FloatBoxExtent AquaWebKitPageClient::computedObscuredInset() const
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
WebCore::Color AquaWebKitPageClient::contentViewBackgroundColor()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
WebCore::Color AquaWebKitPageClient::insertionPointColor()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
bool AquaWebKitPageClient::isScreenBeingCaptured()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
String AquaWebKitPageClient::sceneID()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
UIScreen *AquaWebKitPageClient::screen()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::beginTextRecognitionForFullscreenVideo(WebCore::ShareableBitmap::Handle&&, AVPlayerViewController *)
{ }
#endif
#if PLATFORM(IOS_FAMILY)
void AquaWebKitPageClient::cancelTextRecognitionForFullscreenVideo(AVPlayerViewController *)
{ }
#endif
#if PLATFORM(COCOA)
void AquaWebKitPageClient::positionInformationDidChange(const InteractionInformationAtPosition&)
{ }
#endif
#if ENABLE(FULLSCREEN_API)
WebFullScreenManagerProxyClient& AquaWebKitPageClient::fullScreenManagerProxyClient()
{
    return m_fullScreenClient;
}
#endif
void AquaWebKitPageClient::didFinishLoadingDataForCustomContentProvider(const String& suggestedFilename, std::span<const uint8_t>)
{ }
// What WebViewImpl::dismissContentRelativeChildWindowsFromViewOnly does that a WKView reaches: the
// immediate-action controller and the writing-tools popover are WebViewImpl's own. Upstream routes this
// through -[WKView _web_dismissContentRelativeChildWindows] so a client can override it; Safari 7
// predates that SPI, so the work sits here.
void AquaWebKitPageClient::dismissContentRelativeChildWindows()
{
    if ([[m_view window] isKeyWindow]) {
        WebCore::DictionaryLookup::hidePopup();

        if (PAL::isDataDetectorsFrameworkAvailable())
            [[PAL::getDDActionsManagerClassSingleton() sharedManager] requestBubbleClosureUnanchorOnFailure:YES];
    }

    if (m_page)
        m_page->clearTextIndicatorWithAnimation(WebCore::TextIndicatorDismissalAnimation::FadeOut);

    dismissCorrectionPanel(WebCore::ReasonForDismissingAlternativeText::Ignored);
}

void AquaWebKitPageClient::dismissContentRelativeChildWindowsWithAnimation(bool animate)
{
    if (m_page)
        m_page->clearTextIndicatorWithAnimation(animate ? WebCore::TextIndicatorDismissalAnimation::FadeOut : WebCore::TextIndicatorDismissalAnimation::None);
    dismissContentRelativeChildWindows();
}

void AquaWebKitPageClient::navigationGestureDidBegin()
{
    dismissContentRelativeChildWindowsWithAnimation(true);
}
void AquaWebKitPageClient::navigationGestureWillEnd(bool willNavigate, WebBackForwardListItem&)
{ }
void AquaWebKitPageClient::navigationGestureDidEnd(bool willNavigate, WebBackForwardListItem&)
{ }
void AquaWebKitPageClient::navigationGestureDidEnd()
{ }
void AquaWebKitPageClient::willRecordNavigationSnapshot(WebBackForwardListItem&)
{ }
void AquaWebKitPageClient::didRemoveNavigationGestureSnapshot()
{ }
void AquaWebKitPageClient::didStartProvisionalLoadForMainFrame()
{
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->didStartProvisionalLoadForMainFrame();
}
void AquaWebKitPageClient::didFirstVisuallyNonEmptyLayoutForMainFrame()
{
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->didFirstVisuallyNonEmptyLayoutForMainFrame();
}
void AquaWebKitPageClient::didFinishNavigation(API::Navigation* navigation)
{
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->didFinishNavigation(navigation);

    NSAccessibilityPostNotification(RetainPtr { NSAccessibilityUnignoredAncestor(m_view) }.get(), @"AXLoadComplete");
}
void AquaWebKitPageClient::didFailNavigation(API::Navigation* navigation)
{
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->didFailNavigation(navigation);

    NSAccessibilityPostNotification(RetainPtr { NSAccessibilityUnignoredAncestor(m_view) }.get(), @"AXLoadComplete");
}
void AquaWebKitPageClient::didSameDocumentNavigationForMainFrame(SameDocumentNavigationType type)
{
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->didSameDocumentNavigationForMainFrame(type);
}
void AquaWebKitPageClient::didChangeBackgroundColor()
{ }
#if PLATFORM(MAC)
void AquaWebKitPageClient::didPerformImmediateActionHitTest(const WebHitTestResultData&, bool contentPreventsDefault, API::Object*)
{ }
#endif
#if PLATFORM(MAC)
NSObject *AquaWebKitPageClient::immediateActionAnimationControllerForHitTestResult(RefPtr<API::HitTestResult>, uint64_t, RefPtr<API::Object>)
{ return { }; }
#endif
#if ENABLE(WIRELESS_PLAYBACK_TARGET) && !PLATFORM(IOS_FAMILY)
WebCore::WebMediaSessionManager& AquaWebKitPageClient::mediaSessionManager()
{ return WebCore::WebMediaSessionManager::singleton(); }
#endif
void AquaWebKitPageClient::didRestoreScrollPosition()
{
    if (RefPtr gestureController = [m_view _wkExistingGestureController])
        gestureController->didRestoreScrollPosition();
}
WebCore::UserInterfaceLayoutDirection AquaWebKitPageClient::userInterfaceLayoutDirection()
{
    if (!m_view)
        return WebCore::UserInterfaceLayoutDirection::LTR;
    return ([m_view userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionLeftToRight) ? WebCore::UserInterfaceLayoutDirection::LTR : WebCore::UserInterfaceLayoutDirection::RTL;
}
#if USE(QUICK_LOOK)
void AquaWebKitPageClient::requestPasswordForQuickLookDocument(const String& fileName, WTF::Function<void(const String&)>&&)
{ }
#endif
#if PLATFORM(IOS_FAMILY) && ENABLE(DRAG_SUPPORT)
void AquaWebKitPageClient::willReceiveEditDragSnapshot()
{ }
#endif
#if PLATFORM(IOS_FAMILY) && ENABLE(DRAG_SUPPORT)
void AquaWebKitPageClient::didReceiveEditDragSnapshot(RefPtr<WebCore::TextIndicator>&&)
{ }
#endif
#if ENABLE(MODEL_PROCESS)
void AquaWebKitPageClient::didReceiveInteractiveModelElement(std::optional<WebCore::NodeIdentifier>)
{ }
#endif
} // namespace WebKit

// Ported from WebViewImpl's WKDOMPasteMenuDelegate; it holds this client rather
// than a WebViewImpl, which is all the menu ever needed.
@interface WKAquaWebKitDOMPasteMenuDelegate : NSObject<NSMenuDelegate>
- (instancetype)initWithPageClient:(WebKit::AquaWebKitPageClient&)pageClient pasteAccessCategory:(WebCore::DOMPasteAccessCategory)category;
- (void)invalidate;
@end

@implementation WKAquaWebKitDOMPasteMenuDelegate {
    WebKit::AquaWebKitPageClient *_pageClient;
    WebCore::DOMPasteAccessCategory _category;
}

- (instancetype)initWithPageClient:(WebKit::AquaWebKitPageClient&)pageClient pasteAccessCategory:(WebCore::DOMPasteAccessCategory)category
{
    if (!(self = [super init]))
        return nil;

    _pageClient = &pageClient;
    _category = category;
    return self;
}

- (void)invalidate
{
    _pageClient = nullptr;
}

- (void)menuDidClose:(NSMenu *)menu
{
    RunLoop::mainSingleton().dispatch([self, protectedSelf = RetainPtr { self }] {
        if (_pageClient)
            _pageClient->hideDOMPasteMenuWithResult(WebCore::DOMPasteAccessResponse::DeniedForGesture);
    });
}

- (NSInteger)numberOfItemsInMenu:(NSMenu *)menu
{
    return 1;
}

- (void)_web_grantDOMPasteAccess
{
    if (_pageClient)
        _pageClient->handleDOMPasteRequestForCategoryWithResult(_category, WebCore::DOMPasteAccessResponse::GrantedForGesture);
}

@end

namespace WebKit {

static NSPasteboardName pasteboardNameForAccessCategory(WebCore::DOMPasteAccessCategory pasteAccessCategory)
{
    switch (pasteAccessCategory) {
    case WebCore::DOMPasteAccessCategory::General:
        return NSPasteboardNameGeneral;

    case WebCore::DOMPasteAccessCategory::Fonts:
        return NSPasteboardNameFont;
    }
}

static RetainPtr<NSPasteboard> pasteboardForAccessCategory(WebCore::DOMPasteAccessCategory pasteAccessCategory)
{
    switch (pasteAccessCategory) {
    case WebCore::DOMPasteAccessCategory::General:
        return NSPasteboard.generalPasteboard;

    case WebCore::DOMPasteAccessCategory::Fonts:
        return [NSPasteboard pasteboardWithName:NSPasteboardNameFont];
    }
}

void AquaWebKitPageClient::handleDOMPasteRequestForCategoryWithResult(WebCore::DOMPasteAccessCategory pasteAccessCategory, WebCore::DOMPasteAccessResponse response)
{
    if (m_page && (response == WebCore::DOMPasteAccessResponse::GrantedForCommand || response == WebCore::DOMPasteAccessResponse::GrantedForGesture))
        m_page->grantAccessToCurrentPasteboardData(pasteboardNameForAccessCategory(pasteAccessCategory), [] () { });

    hideDOMPasteMenuWithResult(response);
}

void AquaWebKitPageClient::hideDOMPasteMenuWithResult(WebCore::DOMPasteAccessResponse response)
{
    if (auto handler = std::exchange(m_domPasteRequestHandler, { }))
        handler(response);
    [m_domPasteMenu removeAllItems];
    [m_domPasteMenu update];
    [m_domPasteMenu cancelTracking];
    [m_domPasteMenuDelegate invalidate];
    m_domPasteMenu = nil;
    m_domPasteMenuDelegate = nil;
}

void AquaWebKitPageClient::requestDOMPasteAccess(WebCore::DOMPasteAccessCategory pasteAccessCategory, WebCore::DOMPasteRequiresInteraction requiresInteraction, WebCore::FrameIdentifier frameID, const WebCore::IntRect&, const String& originIdentifier, CompletionHandler<void(WebCore::DOMPasteAccessResponse)>&& completion)
{
    hideDOMPasteMenuWithResult(WebCore::DOMPasteAccessResponse::DeniedForGesture);

    if (!m_page)
        return completion(WebCore::DOMPasteAccessResponse::DeniedForGesture);

    RetainPtr data = [pasteboardForAccessCategory(pasteAccessCategory).get() dataForType:RetainPtr { @(WebCore::PasteboardCustomData::cocoaType().characters()) }.get()];
    auto buffer = WebCore::SharedBuffer::create(data.get());
    if (requiresInteraction == WebCore::DOMPasteRequiresInteraction::No && WebCore::PasteboardCustomData::fromSharedBuffer(buffer.get()).origin() == originIdentifier) {
        m_page->grantAccessToCurrentPasteboardData(pasteboardNameForAccessCategory(pasteAccessCategory), [completion = WTF::move(completion)] () mutable {
            completion(WebCore::DOMPasteAccessResponse::GrantedForGesture);
        }, frameID);
        return;
    }

    m_domPasteMenuDelegate = adoptNS([[WKAquaWebKitDOMPasteMenuDelegate alloc] initWithPageClient:*this pasteAccessCategory:pasteAccessCategory]);
    m_domPasteRequestHandler = WTF::move(completion);
    m_domPasteMenu = adoptNS([[NSMenu alloc] initWithTitle:WebCore::contextMenuItemTagPaste().createNSString().get()]);

    [m_domPasteMenu setDelegate:m_domPasteMenuDelegate.get()];
    [m_domPasteMenu setAllowsContextMenuPlugIns:NO];

    auto pasteMenuItem = RetainPtr([m_domPasteMenu insertItemWithTitle:WebCore::contextMenuItemTagPaste().createNSString().get() action:@selector(_web_grantDOMPasteAccess) keyEquivalent:@"" atIndex:0]);
    [pasteMenuItem setTarget:m_domPasteMenuDelegate.get()];

    RetainPtr window = [m_view window];
    RetainPtr event = m_page->createSyntheticEventForContextMenu([window convertPointFromScreen:NSEvent.mouseLocation]);
    [NSMenu popUpContextMenu:m_domPasteMenu.get() withEvent:event.get() forView:retainPtr(window.get().contentView).get()];
}

// WebViewImpl::showShareSheet against the WKView. WKShareSheet sends its view the NSView presentation
// messages plus -_resolutionForShareSheetImmediateCompletionForTesting, which WKView answers as a
// WKWebView without a testing override does, so the WKView stands in for the WKWebView it is typed as.
bool AquaWebKitPageClient::showShareSheet(WebCore::ShareDataWithParsedURL&& shareData, WTF::CompletionHandler<void(bool)>&& completionHandler)
{
    if (m_shareSheet)
        [m_shareSheet dismissIfNeededWithReason:PickerDismissalReason::ResetState];

    RetainPtr view = checked_objc_cast<WKView>(m_view);
    m_shareSheet = adoptNS([[WKShareSheet alloc] initWithView:(WKWebView *)view.get()]);
    [m_shareSheet setDelegate:(id<WKShareSheetDelegate>)view.get()];

    [m_shareSheet presentWithParameters:shareData inRect:std::nullopt completionHandler:WTF::move(completionHandler)];
    return true;
}

void AquaWebKitPageClient::shareSheetDidDismiss(WKShareSheet *shareSheet)
{
    ASSERT(m_shareSheet == shareSheet);

    [m_shareSheet setDelegate:nil];
    m_shareSheet = nil;
}
#if USE(WPE_RENDERER)
UnixFileDescriptor AquaWebKitPageClient::hostFileDescriptor()
{ return { }; }
#endif
#if HAVE(TRANSLATION_UI_SERVICES) && ENABLE(CONTEXT_MENUS)
bool AquaWebKitPageClient::canHandleContextMenuTranslation() const
{ return { }; }
#endif
#if HAVE(TRANSLATION_UI_SERVICES) && ENABLE(CONTEXT_MENUS)
void AquaWebKitPageClient::handleContextMenuTranslation(const WebCore::TranslationContextMenuInfo&)
{ }
#endif
#if ENABLE(WRITING_TOOLS) && ENABLE(CONTEXT_MENUS)
bool AquaWebKitPageClient::canHandleContextMenuWritingTools() const
{ return { }; }
#endif
#if USE(GRAPHICS_LAYER_WC)
bool AquaWebKitPageClient::usesOffscreenRendering() const
{ return { }; }
#endif
#if ENABLE(VIDEO_PRESENTATION_MODE)
void AquaWebKitPageClient::didEnterFullscreen()
{ }
#endif
#if ENABLE(VIDEO_PRESENTATION_MODE)
void AquaWebKitPageClient::didExitFullscreen()
{ }
#endif
#if ENABLE(VIDEO_PRESENTATION_MODE)
void AquaWebKitPageClient::didCleanupFullscreen()
{ }
#endif
#if PLATFORM(GTK) || PLATFORM(WPE)
WebKitWebResourceLoadManager* AquaWebKitPageClient::webResourceLoadManager()
{ return { }; }
#endif
#if PLATFORM(IOS_FAMILY)
UIViewController *AquaWebKitPageClient::presentingViewController() const
{ return { }; }
#endif
#if HAVE(SPATIAL_TRACKING_LABEL)
String AquaWebKitPageClient::spatialTrackingLabel() const
{ return { }; }
#endif

// ===== Free functions used by WKView =====

std::unique_ptr<PageClient> createAquaWebKitPageClient(NSView *view)
{
    return std::unique_ptr<PageClient>(new AquaWebKitPageClient(view));
}

void setAquaWebKitPageClientPage(PageClient& client, WebPageProxy* page)
{
    static_cast<AquaWebKitPageClient&>(client).setPage(page);
}

void aquaWebKitPageClientViewWillDeallocate(PageClient& client)
{
    static_cast<AquaWebKitPageClient&>(client).viewWillDeallocate();
}

void aquaWebKitPageClientViewWillMoveToAnotherWindow(PageClient& client)
{
    static_cast<AquaWebKitPageClient&>(client).viewWillMoveToAnotherWindow();
}

void aquaWebKitPageClientViewDidChangeBackingProperties(PageClient& client)
{
    static_cast<AquaWebKitPageClient&>(client).viewDidChangeBackingProperties();
}

void setAquaWebKitPageClientWindowOcclusionDetectionEnabled(PageClient& client, bool enabled)
{
    static_cast<AquaWebKitPageClient&>(client).setWindowOcclusionDetectionEnabled(enabled);
}

bool aquaWebKitPageClientWindowOcclusionDetectionEnabled(PageClient& client)
{
    return static_cast<AquaWebKitPageClient&>(client).windowOcclusionDetectionEnabled();
}

void aquaWebKitPageClientShareSheetDidDismiss(PageClient& client, WKShareSheet *shareSheet)
{
    static_cast<AquaWebKitPageClient&>(client).shareSheetDidDismiss(shareSheet);
}

void aquaWebKitPageClientDismissContentRelativeChildWindows(PageClient& client, bool animate)
{
    static_cast<AquaWebKitPageClient&>(client).dismissContentRelativeChildWindowsWithAnimation(animate);
}

#if ENABLE(FULLSCREEN_API)
// Serves -[WKView fullScreenPlaceholderView], the Safari 7 SPI that asks for
// the view standing in for the web view while it is hosted by the full-screen window. Upstream's
// WKView answers with its full-screen controller's placeholder; this is the same view.
NSView *aquaWebKitPageClientFullScreenPlaceholderView(PageClient& client)
{
    return static_cast<AquaWebKitPageClient&>(client).fullScreenPlaceholderView();
}
#endif

} // namespace WebKit


#endif // PLATFORM(MAC)
