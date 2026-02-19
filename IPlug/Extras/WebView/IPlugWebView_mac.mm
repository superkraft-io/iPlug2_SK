 /*
 ==============================================================================
 
  MIT License

  iPlug2 WebView Library
  Copyright (c) 2024 Oliver Larkin

  Permission is hereby granted, free of charge, to any person obtaining a copy
  of this software and associated documentation files (the "Software"), to deal
  in the Software without restriction, including without limitation the rights
  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
  copies of the Software, and to permit persons to whom the Software is
  furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in all
  copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
  SOFTWARE.
 
 ==============================================================================
*/

#include <objc/objc.h>
#if !__has_feature(objc_arc)
#error This file must be compiled with Arc. Use -fobjc-arc flag
#endif

#import <WebKit/WebKit.h>
#import "IPlugWKWebView.h"
#import "IPlugWKWebViewScriptMessageHandler.h"
#import "IPlugWKWebViewDelegate.h"
#import "IPlugWKWebViewUIDelegate.h"

#include "IPlugWebView.h"
#include "IPlugPaths.h"



#include "../../../skxx/core/sk_common.hpp"
#include "../../../skxx/core/superkraft.hpp"
#include "../../skxx/frameworks/iPlug2/sk_framework_iplug2.hpp"

namespace iplug {
extern bool GetResourcePathFromBundle(const char* fileName, const char* searchExt, WDL_String& fullPath, const char* bundleID);
}

BEGIN_IPLUG_NAMESPACE

class IWebViewImpl
{
public:
  SK::Superkraft* sk = nullptr;
    
  IWebViewImpl(IWebView* owner);
  ~IWebViewImpl();
    
  //SK::Superkraft* sk();
    
  void* OpenWebView(void* pParent, float x, float y, float w, float h, float scale);
  void CloseWebView();
  void DestroyWebView();
  void HideWebView(bool hide);
  
  void LoadHTML(const char* html);
  void LoadURL(const char* url);
  void LoadFile(const char* fileName, const char* _Nullable bundleID);
  void ReloadPageContent();
  void EvaluateJavaScript(const char* scriptStr, IWebView::completionHandlerFunc func);
  void EnableScroll(bool enable);
  void EnableInteraction(bool enable);
  void SetWebViewBounds(float x, float y, float w, float h, float scale);
  void GetWebRoot(WDL_String& path) const { path.Set(mWebRoot.Get()); }

  void GetLocalDownloadPathForFile(const char* fileName, WDL_String& localPath);
    
  bool acceptsTick = false;
  void setAcceptsTick(bool value);
  bool getAcceptsTick();
    
  void createSK();
  void destroySK();
  SK::Superkraft* getSK();
private:
  IWebView* mIWebView;
  WDL_String mWebRoot;
  WKWebViewConfiguration* _Nullable mWebConfig;
  IPLUG_WKWEBVIEW* _Nullable mWKWebView;
  IPLUG_WKSCRIPTMESSAGEHANDLER* _Nullable mScriptMessageHandler;
  IPLUG_WKWEBVIEW_DELEGATE* _Nullable mNavigationDelegate;
  IPLUG_WKWEBVIEW_UI_DELEGATE* _Nullable mUIDelegate;
};

END_IPLUG_NAMESPACE

using namespace iplug;

// Keep retired WKWebViews alive permanently.  See detailed comment in
// sk_webview_macos.mm — WebKit's NavigationState holds a __weak ref to
// the WKWebView and fires a CFRunLoop progress timer.  Any deallocation
// while that timer is live causes objc_loadWeakRetained to crash.
// Permanent retention is the only reliable fix.
static void SK_QuarantineWKWebView(id webViewToRelease)
{
  if (!webViewToRelease) return;

  static NSMutableArray* sReleaseBin = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    sReleaseBin = [[NSMutableArray alloc] init];
  });

  [sReleaseBin addObject:webViewToRelease];
  // Intentionally never removed.
}

#pragma mark - Impl



IWebViewImpl::IWebViewImpl(IWebView* owner)
: mIWebView(owner)
, mWebConfig(nil)
, mWKWebView(nil)
, mScriptMessageHandler(nil)
, mNavigationDelegate(nil)
{
}

IWebViewImpl::~IWebViewImpl()
{
  DestroyWebView();
}


void* IWebViewImpl::OpenWebView(void* pParent, float x, float y, float w, float h, float scale)
{
  // WKWebView must be created on the main thread. When Studio One (and some
  // other DAWs) restore a saved project they call IPlugVST3View::attached()
  // from a background thread, which would put WebKit's PageClientImpl into an
  // inconsistent threading state and crash on the first commitLayerTree IPC.
  if (!NSThread.isMainThread) {
    __block void* result = nullptr;
    dispatch_sync(dispatch_get_main_queue(), ^{
      result = OpenWebView(pParent, x, y, w, h, scale);
    });
    return result;
  }

  // Reuse existing WKWebView across editor close/open cycles. Destroying and
  // recreating WKWebView on every close/open can race WebKit timers and IPC
  // teardown (NavigationState/RemoteLayerTree), causing objc_loadWeakRetained.
  if (mWKWebView)
  {
    mWKWebView.hidden = NO;
    [mWKWebView setFrame:CGRectMake(x, y, w, h)];

    NSView* parentView = (__bridge NSView*) pParent;
    if (parentView && mWKWebView.superview != parentView)
      [parentView addSubview:mWKWebView];

    // WebKit may purge page content when the WKWebView is removed from the
    // view hierarchy (CloseWebView / removeFromSuperview).  Reload so the
    // UI is visible again.
    [mWKWebView reload];

    //return (__bridge void*) mWKWebView;
  } else {
    WKWebViewConfiguration* webConfig = [[WKWebViewConfiguration alloc] init];
    WKPreferences* preferences = [[WKPreferences alloc] init];
    
    WKUserContentController* controller = [[WKUserContentController alloc] init];
    webConfig.userContentController = controller;

    if ([webConfig respondsToSelector:NSSelectorFromString(@"setAllowUniversalAccessFromFileURLs:")])
      [webConfig setValue:@YES forKey:@"allowUniversalAccessFromFileURLs"];
    auto* scriptMessageHandler = [[IPLUG_WKSCRIPTMESSAGEHANDLER alloc] initWithIWebView: mIWebView];
    [controller addScriptMessageHandler: scriptMessageHandler name:@"callback"];
    [controller addScriptMessageHandler: scriptMessageHandler name:@"SK_IPC_Handler"];

    // "developerExtrasEnabled" is a private KVC key removed in newer WebKit;
    // use WKWebView.inspectable instead (applied to the view after creation below).

    if ([preferences respondsToSelector:NSSelectorFromString(@"setDOMPasteAllowed:")])
      [preferences setValue:@YES forKey:@"DOMPasteAllowed"];
    if ([preferences respondsToSelector:NSSelectorFromString(@"setJavaScriptCanAccessClipboard:")])
      [preferences setValue:@YES forKey:@"javaScriptCanAccessClipboard"];
    
    webConfig.preferences = preferences;
    if (@available(macOS 10.13, *))
    {
      NSString* customUrlScheme = [NSString stringWithUTF8String:mIWebView->GetCustomUrlScheme()];
      const BOOL useCustomUrlScheme = [customUrlScheme length];

      if (useCustomUrlScheme)
      {
        [webConfig setURLSchemeHandler:scriptMessageHandler forURLScheme:[NSString stringWithUTF8String:mIWebView->GetCustomUrlScheme()]];
      }
    }
      
    //[webConfig setURLSchemeHandler:scriptMessageHandler forURLScheme: @"http"];
    [webConfig setURLSchemeHandler:scriptMessageHandler forURLScheme: @"sk"];

    
    // this script adds a function IPlugSendMsg that is used to call the platform webview messaging function in JS
    [controller addUserScript:[[WKUserScript alloc] initWithSource:
                              @"function IPlugSendMsg(m) { webkit.messageHandlers.callback.postMessage(m); }"
                              injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                              forMainFrameOnly:YES]];
      
    [controller addUserScript:[[WKUserScript alloc] initWithSource:
                                @"function __SK_IPC_Send(opt) { webkit.messageHandlers.SK_IPC_Handler.postMessage(opt); }"
                                injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                forMainFrameOnly:YES]];

    // this script prevents view scaling on iOS
    /*[controller addUserScript:[[WKUserScript alloc] initWithSource:
                              @"var meta = document.createElement('meta'); meta.name = 'viewport'; \
                                meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, shrink-to-fit=YES'; \
                                var head = document.getElementsByTagName('head')[0]; \
                                head.appendChild(meta);"
                              injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
                              forMainFrameOnly:YES]];
    
    // this script receives global key down events and forwards them to the C++ side
    [controller addUserScript:[[WKUserScript alloc] initWithSource:
                              @"document.addEventListener('keydown', function(e) { if(document.activeElement.type != \"text\") { IPlugSendMsg({'msg': 'SKPFUI', 'keyCode': e.keyCode, 'utf8': e.key, 'S': e.shiftKey, 'C': e.ctrlKey, 'A': e.altKey, 'isUp': false}); e.preventDefault(); }});"
                              injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                              forMainFrameOnly:YES]];
    
    // this script receives global key up events and forwards them to the C++ side
    [controller addUserScript:[[WKUserScript alloc] initWithSource:
                              @"document.addEventListener('keyup', function(e) { if(document.activeElement.type != \"text\") { IPlugSendMsg({'msg': 'SKPFUI', 'keyCode': e.keyCode, 'utf8': e.key, 'S': e.shiftKey, 'C': e.ctrlKey, 'A': e.altKey, 'isUp': true}); e.preventDefault(); }});"
                              injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                              forMainFrameOnly:YES]];
    */
    
    IPLUG_WKWEBVIEW* wkWebView = [[IPLUG_WKWEBVIEW alloc] initWithFrame: CGRectMake(x, y, w, h) configuration:webConfig];
    
    const auto isTransparent = !mIWebView->IsOpaque();

  #if defined OS_IOS
    if (isTransparent)
    {
      wkWebView.backgroundColor = [UIColor clearColor];
      wkWebView.scrollView.backgroundColor = [UIColor clearColor];
      wkWebView.opaque = NO;
    }
  #endif

  #if defined OS_MAC
    if (isTransparent)
    {
      [wkWebView setValue:@(NO) forKey:@"drawsBackground"];
    }
    
    [wkWebView setAllowsMagnification:NO];
  #endif
    
    // Enable developer tools using the public API (macOS 13.3+).
    if (mIWebView->GetEnableDevTools())
    {
      if (@available(macOS 13.3, *))
        wkWebView.inspectable = YES;
    }

    auto* navigationDelegate = [[IPLUG_WKWEBVIEW_DELEGATE alloc] initWithIWebView: mIWebView];
    [wkWebView setNavigationDelegate:navigationDelegate];

    auto* uiDelegate = [[IPLUG_WKWEBVIEW_UI_DELEGATE alloc] initWithIWebView: mIWebView];
    [wkWebView setUIDelegate:uiDelegate];

    mWebConfig = webConfig;
    mWKWebView = wkWebView;
    mScriptMessageHandler = scriptMessageHandler;
    mNavigationDelegate = navigationDelegate;
    mUIDelegate = uiDelegate;
    
    mIWebView->OnWebViewReady();
  }

  createSK();

  if (sk){
    sk->skg->showSoftBackendDevTools = [&]() {
        //mIWebView->OpenDevToolsWindow(); //apparently not available on Apple
        if (@available(macOS 13.3, *)) {
            mWKWebView.inspectable = YES;
        }
    };
        	
    sk->wvinit->init((__bridge void*)mWKWebView, nullptr);
  }
  return (__bridge void*) mWKWebView;
}

void IWebViewImpl::CloseWebView()
{
  // Soft-close for editor window hide: keep WKWebView alive and just detach it
  // from the NSView hierarchy. This avoids repeated dealloc/realloc cycles that
  // race WebKit timers/IPC during rapid DAW open/close/reopen flows.
  // Do NOT call stopLoading here — we want the page content to survive so
  // re-open can just reload or resume from cache.
  if (!mWKWebView) return;

  if (!NSThread.isMainThread) {
    dispatch_sync(dispatch_get_main_queue(), ^{ CloseWebView(); });
    return;
  }

  [mWKWebView removeFromSuperview];
  mWKWebView.hidden = YES;
}

void IWebViewImpl::DestroyWebView()
{
  if (!mWKWebView) return;

  // Same threading requirement as OpenWebView — all WKWebView teardown must
  // happen on the main thread. DAWs may call removed() from a background thread
  // during project close.
  if (!NSThread.isMainThread) {
    dispatch_sync(dispatch_get_main_queue(), ^{ DestroyWebView(); });
    return;
  }

  // Immediately nil the script-message handler's back-pointers so that any
  // URL scheme task pending in the run loop cannot reach freed C++ objects.
  // (mScriptMessageHandler is still registered with WebKit until we remove it
  // below, so it may be called between now and final view release.)
  // Nothing to nil here for mScriptMessageHandler itself — its back-pointer
  // to IWebView (mIWebView) remains valid until after CloseWebView returns.

  // stopLoading MUST come first, before niling the navigationDelegate.
  // Calling it while the delegate is still set causes WebKit to internally
  // complete/fail the pending navigation, which cancels NavigationState's
  // m_navigationProgressTimer. If we nil the delegate first, that timer
  // remains alive and later fires NavigationState::ref() against a
  // deallocated WKWebView → objc_loadWeakRetained crash.
  [mWKWebView stopLoading];

  // Nil delegates so no callbacks fire during the rest of teardown.
  [mWKWebView setNavigationDelegate:nil];
  [mWKWebView setUIDelegate:nil];

  // Remove script message handlers — they hold strong back-references into
  // WebKit's UserContentController and must be explicitly cleared.
  [mWKWebView.configuration.userContentController removeScriptMessageHandlerForName:@"callback"];
  [mWKWebView.configuration.userContentController removeScriptMessageHandlerForName:@"SK_IPC_Handler"];
  [mWKWebView.configuration.userContentController removeAllUserScripts];

  [mWKWebView removeFromSuperview];

  mUIDelegate = nil;
  mNavigationDelegate = nil;
  mScriptMessageHandler = nil;
  mWebConfig = nil;

  // Quarantine: keep the WKWebView alive permanently so WebKit's internal
  // __weak refs (NavigationState, PageClientImpl) remain valid.
  IPLUG_WKWEBVIEW* _toRelease = mWKWebView;
  mWKWebView = nil;
  SK_QuarantineWKWebView(_toRelease);

  // Invalidate the web page proxy to disconnect the web content process.
  // Deferred to the NEXT run loop iteration so that _close's internal
  // WebKit cleanup cannot corrupt the heap while our C++ teardown is still
  // running synchronously.  The WKWebView is permanently quarantined so
  // it will still be alive when this fires.
  if (_toRelease) {
    __strong IPLUG_WKWEBVIEW* captured = _toRelease;
    dispatch_async(dispatch_get_main_queue(), ^{
      SEL closeSelector = NSSelectorFromString(@"_close");
      if ([captured respondsToSelector:closeSelector]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [captured performSelector:closeSelector];
#pragma clang diagnostic pop
      }
    });
  }

  destroySK();
}

void IWebViewImpl::HideWebView(bool hide)
{
  mWKWebView.hidden = hide;
}

void IWebViewImpl::LoadHTML(const char* html)
{
  [mWKWebView loadHTMLString:[NSString stringWithUTF8String:html] baseURL:nil];
}

void IWebViewImpl::LoadURL(const char* url)
{
  NSURL* nsURL = [NSURL URLWithString:[NSString stringWithUTF8String:url] relativeToURL:nil];
  NSURLRequest* req = [[NSURLRequest alloc] initWithURL:nsURL];
  [mWKWebView loadRequest:req];
}

void IWebViewImpl::LoadFile(const char* fileName, const char* _Nullable bundleID)
{
    SK::SK_String urlToLoad(fileName);
    NSURLRequest *request = [NSURLRequest requestWithURL:urlToLoad];
    [mWKWebView loadRequest:request];
    return;
    /*
  WDL_String fullPath;
  
  if (bundleID != nullptr && strlen(bundleID) != 0)
  {
    WDL_String fileNameWeb("web/");
    fileNameWeb.Append(fileName);
    
    GetResourcePathFromBundle(fileNameWeb.Get(), fileNameWeb.get_fileext() + 1 /* remove . *///, fullPath, bundleID);
/*  }
  else
  {
    fullPath.Set(fileName);
  }
  
  NSString* pPath = [NSString stringWithUTF8String:fullPath.Get()];
  
  fullPath.remove_filepart();
  mWebRoot.Set(fullPath.Get());

  // If a custom url scheme is provided use it, otherwise use a file Url
  NSString* customUrlScheme = [NSString stringWithUTF8String:mIWebView->GetCustomUrlScheme()];
  const BOOL useCustomUrlScheme = [customUrlScheme length];
  NSString* urlScheme = @"file:";
  
  if (useCustomUrlScheme)
  {
    urlScheme = [urlScheme stringByReplacingOccurrencesOfString:@"file" withString:customUrlScheme];
  }
  
  NSString* webroot = [urlScheme stringByAppendingString:[pPath stringByReplacingOccurrencesOfString:[NSString stringWithUTF8String:fileName] withString:@""]];

  NSURL* pageUrl = SK::SK_String(fileName);

  if (useCustomUrlScheme)
  {
#if defined OS_MAC && defined _DEBUG
    NSString* homeDir = NSHomeDirectory();
    
    if ([homeDir containsString:@"Library/Containers/"])
    {
      NSString* absolutePath = [[pageUrl path] stringByStandardizingPath];
      if (![absolutePath hasPrefix:homeDir]) {
        NSLog(@"Warning: Attempting to load URL outside container directory in sandboxed app: %@", absolutePath);
      }
    }
#endif
    
    NSURLRequest* req = [[NSURLRequest alloc] initWithURL:pageUrl];
    [mWKWebView loadRequest:req];
  }
  else
  {
    NSURL* rootUrl = [NSURL URLWithString:webroot relativeToURL:nil];
      NSURL *fileURL = [[NSBundle mainBundle] URLForResource:@"sk_sb" withExtension:@"html"];
    [mWKWebView loadFileURL:fileURL allowingReadAccessToURL:fileURL];
  }
 */
}

void IWebViewImpl::ReloadPageContent()
{
  [mWKWebView reload];
}


void evaluateScript_mainThread(IPLUG_WKWEBVIEW* _Nullable mCoreWebView, SK::SK_String scriptStr, IWebView::completionHandlerFunc func)
{
    
  if (mCoreWebView && ![mCoreWebView isLoading])
  {
      NSString* dataToSend = [NSString stringWithUTF8String:scriptStr.c_str()];
    [mCoreWebView evaluateJavaScript:dataToSend completionHandler:^(NSString *result, NSError *error) {
      if (error != nil)
        NSLog(@"Error %@",error);
      else if(func)
      {
        func([result UTF8String]);
      }
    }];
  }
};

void IWebViewImpl::EvaluateJavaScript(const char* scriptStr, IWebView::completionHandlerFunc func)
{
  SK::Superkraft* sk = getSK();

  if (!sk) return;
  if (!sk->skg) return;

  std::string scriptCopy = scriptStr ? scriptStr : "";
    
  if (sk->skg && sk->skg->threadPool->thisFunctionRunningInMainThread())
  {
    evaluateScript_mainThread(mWKWebView, scriptCopy.c_str(), func);
    return;
  }

  IPLUG_WKWEBVIEW* _Nullable _webview = mWKWebView;

    
  sk->skg->threadPool->queueOnMainThread([this, script = std::move(scriptCopy), func, _webview]() mutable {
    evaluateScript_mainThread(_webview, script.c_str(), func);
  });
}

void IWebViewImpl::EnableScroll(bool enable)
{
#ifdef OS_IOS
  [mWKWebView.scrollView setScrollEnabled:enable];
#endif
}

void IWebViewImpl::EnableInteraction(bool enable)
{
  [mWKWebView setEnableInteraction:enable];
}

void IWebViewImpl::SetWebViewBounds(float x, float y, float w, float h, float scale)
{
    #if defined(SK_MODE_DEBUG)
        [mWKWebView setFrame: CGRectMake(0, 0, 32, 32) ];
    #else
        [mWKWebView setFrame: CGRectMake(0, 0, 0, 0) ];
    #endif
    
    #ifdef OS_MAC
      if (@available(macOS 11.0, *)) {
        [mWKWebView setPageZoom:scale ];
      }
    #endif
}

void IWebViewImpl::GetLocalDownloadPathForFile(const char* fileName, WDL_String& localPath)
{
  NSURL* url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[[NSUUID UUID] UUIDString] isDirectory:YES];
  NSError *error = nil;
  @try {
    [[NSFileManager defaultManager] createDirectoryAtURL:url withIntermediateDirectories:YES attributes:nil error:&error];
    url = [url URLByAppendingPathComponent:[NSString stringWithUTF8String:fileName]];
    localPath.Set([[url absoluteString] UTF8String]);
  } @catch (NSException *exception)
  {
    NSLog(@"Error %@",error);
  }
}


void IWebViewImpl::setAcceptsTick(bool value){
    acceptsTick = value;
}

bool IWebViewImpl::getAcceptsTick(){
    return acceptsTick;
}

void IWebViewImpl::createSK(){
    int x = 0;
    
    if (sk == nullptr){
      sk = new Superkraft();
    }

    acceptsTick = true;
}

void IWebViewImpl::destroySK(){
  if (sk == nullptr) return;
   
  acceptsTick = false;
    
  sk->isReady = false;
    
  SK_Global* skg = sk->skg;
  
  SK_App_Initializer* appInitializer = static_cast<SK_App_Initializer*>(skg->appInitializer);
  skg->appInitializer = nullptr;
  delete appInitializer;
  
  SK_Framework_iPlug2_Base* framework_base = static_cast<SK_Framework_iPlug2_Base* >(skg->framework_base);
  skg->framework_base = nullptr;
  delete framework_base;
    
  SK_Window_Mngr* wndMngr = sk->wndMngr;
  //wndMngr->destroyAllWindows();
  delete sk;
  sk = nullptr;
}

SK::Superkraft* IWebViewImpl::getSK(){
    SK::Superkraft* _sk = nullptr;
    
    if (sk != nullptr){
        _sk = sk;
    }
    
    return _sk;
}

#include "IPlugWebView.cpp"

#include "IPlugWKWebView.mm"
#include "IPlugWKWebViewScriptMessageHandler.mm"
#include "IPlugWKWebViewDelegate.mm"
#include "IPlugWKWebViewUIDelegate.mm"
