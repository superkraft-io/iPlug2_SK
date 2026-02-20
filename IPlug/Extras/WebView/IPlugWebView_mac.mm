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
  __strong WKWebViewConfiguration* _Nullable mWebConfig;
  __strong IPLUG_WKWEBVIEW* _Nullable mWKWebView;
  __strong IPLUG_WKSCRIPTMESSAGEHANDLER* _Nullable mScriptMessageHandler;
  __strong IPLUG_WKWEBVIEW_DELEGATE* _Nullable mNavigationDelegate;
  __strong IPLUG_WKWEBVIEW_UI_DELEGATE* _Nullable mUIDelegate;
};

END_IPLUG_NAMESPACE

using namespace iplug;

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
  CloseWebView();
}


void* IWebViewImpl::OpenWebView(void* pParent, float x, float y, float w, float h, float scale)
{
  WKWebViewConfiguration* webConfig = [[WKWebViewConfiguration alloc] init];
  WKPreferences* preferences = [[WKPreferences alloc] init];
  
  WKUserContentController* controller = [[WKUserContentController alloc] init];
  webConfig.userContentController = controller;

  auto* scriptMessageHandler = [[IPLUG_WKSCRIPTMESSAGEHANDLER alloc] initWithIWebView: mIWebView];
  [controller addScriptMessageHandler: scriptMessageHandler name:@"callback"];
  [controller addScriptMessageHandler: scriptMessageHandler name:@"SK_IPC_Handler"];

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
#if defined(SK_MODE_DEBUG)
  NSLog(@"[IPlugWebView] OpenWebView create wk=%p main=%d", wkWebView, [NSThread isMainThread]);
#endif
  
  if (mIWebView->GetEnableDevTools()) {
      if (@available(macOS 13.3, *)) {
          wkWebView.inspectable = YES;
      }
  }
  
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
    [wkWebView setWantsLayer:YES];
    wkWebView.layer.backgroundColor = [NSColor clearColor].CGColor;
  }
  
  [wkWebView setAllowsMagnification:NO];
#endif
  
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

  createSK();

  if (sk){
    sk->skg->showSoftBackendDevTools = [&]() {
        //mIWebView->OpenDevToolsWindow(); //apparently not available on Apple
        if (@available(macOS 13.3, *)) {
            mWKWebView.inspectable = YES;
        }
    };
        	
    sk->wvinit->init((__bridge void*)mWKWebView, (SK_Window*)pParent);
  }
  return (__bridge void*) wkWebView;
}

void IWebViewImpl::CloseWebView()
{
  IPLUG_WKWEBVIEW* _Nullable wkWebView = mWKWebView;
  WKWebViewConfiguration* _Nullable webConfig = mWebConfig;
  IPLUG_WKSCRIPTMESSAGEHANDLER* _Nullable scriptHandler = mScriptMessageHandler;
  IPLUG_WKWEBVIEW_DELEGATE* _Nullable navigationDelegate = mNavigationDelegate;
  IPLUG_WKWEBVIEW_UI_DELEGATE* _Nullable uiDelegate = mUIDelegate;

  // CFRetain immediately after capture — before nilling members or any dispatch.
  // The host may release the parent view hierarchy before teardownBlock runs,
  // dropping the WKWebView retain count to 0. Hold our own ref from this point.
  CFTypeRef drainView   = wkWebView          ? CFRetain((__bridge CFTypeRef)wkWebView)          : NULL;
  CFTypeRef drainConfig = webConfig          ? CFRetain((__bridge CFTypeRef)webConfig)          : NULL;
  CFTypeRef drainScript = scriptHandler      ? CFRetain((__bridge CFTypeRef)scriptHandler)      : NULL;
  CFTypeRef drainNav    = navigationDelegate ? CFRetain((__bridge CFTypeRef)navigationDelegate) : NULL;
  CFTypeRef drainUI     = uiDelegate         ? CFRetain((__bridge CFTypeRef)uiDelegate)         : NULL;

#if defined(SK_MODE_DEBUG)
  NSLog(@"[IPlugWebView] CloseWebView begin wk=%p main=%d", wkWebView, [NSThread isMainThread]);
#endif

  mWebConfig = nil;
  mWKWebView = nil;
  mScriptMessageHandler = nil;
  mNavigationDelegate = nil;
  mUIDelegate = nil;

  if (wkWebView)
  {
    auto teardownBlock = ^{
    #if defined(SK_MODE_DEBUG)
      NSLog(@"[IPlugWebView] CloseWebView teardown wk=%p main=%d", wkWebView, [NSThread isMainThread]);
    #endif
    if (navigationDelegate) [navigationDelegate invalidateIWebView];
    if (uiDelegate) [uiDelegate invalidateIWebView];
    if (scriptHandler) [scriptHandler invalidateIWebView];

      [wkWebView setNavigationDelegate:nil];
      [wkWebView setUIDelegate:nil];
      [wkWebView setHidden:YES];
      [wkWebView setEnableInteraction:false];

      // Detach from the window so the display link stops and WKWindowVisibility
      // Observer deregisters cleanly (no new window = no resignKey crash).
      [wkWebView removeFromSuperview];

      if (webConfig && webConfig.userContentController)
      {
        [webConfig.userContentController removeScriptMessageHandlerForName:@"callback"];
        [webConfig.userContentController removeScriptMessageHandlerForName:@"SK_IPC_Handler"];
      }

      // CFRetain was called at CloseWebView() entry. Release after 3 main-queue hops:
      // each hop is one CFRunLoop pass, which drains any WTF::RunLoop::performWork()
      // source0 callbacks that were already queued when teardown began.
      dispatch_async(dispatch_get_main_queue(), ^{
          dispatch_async(dispatch_get_main_queue(), ^{
              dispatch_async(dispatch_get_main_queue(), ^{
    #if defined(SK_MODE_DEBUG)
                NSLog(@"[IPlugWebView] CloseWebView drain complete wk=%p", wkWebView);
    #endif
                if (drainView)   CFRelease(drainView);
                if (drainConfig) CFRelease(drainConfig);
                if (drainScript) CFRelease(drainScript);
                if (drainNav)    CFRelease(drainNav);
                if (drainUI)     CFRelease(drainUI);
              });
          });
      });
    };

    if ([NSThread isMainThread])
      teardownBlock();
    else
      dispatch_sync(dispatch_get_main_queue(), teardownBlock);
  }
  else
  {
    // wkWebView was nil — balance any retains taken for the other objects.
    if (drainConfig) CFRelease(drainConfig);
    if (drainScript) CFRelease(drainScript);
    if (drainNav)    CFRelease(drainNav);
    if (drainUI)     CFRelease(drainUI);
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

  IPLUG_WKWEBVIEW* __strong webView = mWKWebView;
  if (!webView) return;

  std::string scriptAsync = std::move(scriptCopy);
  dispatch_async(dispatch_get_main_queue(), ^{
    evaluateScript_mainThread(webView, scriptAsync.c_str(), func);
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
    sk = new Superkraft();
    acceptsTick = true;
}

void IWebViewImpl::destroySK(){
  if (!sk) return;
   
  acceptsTick = false;
    
  sk->isReady = false;
    
  SK_Global* skg = sk->skg;
  
  SK_App_Initializer* appInitializer = static_cast<SK_App_Initializer*>(skg->appInitializer);
  delete appInitializer;
  
  SK_Framework_iPlug2_Base* framework_base = static_cast<SK_Framework_iPlug2_Base* >(skg->framework_base);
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
