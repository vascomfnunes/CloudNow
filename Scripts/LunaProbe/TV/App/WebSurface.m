#import "WebSurface.h"
#import <dlfcn.h>

// Declare only the selectors used by this experiment. No WebKit SDK linkage.
@protocol BrowserAPI <NSObject>
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)configuration;
- (id)userContentController;
- (void)addScriptMessageHandler:(id)handler name:(NSString *)name;
- (id)loadHTMLString:(NSString *)html baseURL:(NSURL *)base;
- (id)loadRequest:(NSURLRequest *)request;
- (void)setNavigationDelegate:(id)delegate;
- (void)setCustomUserAgent:(NSString *)customUserAgent;
- (void)evaluateJavaScript:(NSString *)source completionHandler:(void (^)(id, NSError *))handler;
- (BOOL)canGoBack;
- (id)goBack;
- (id)reload;
- (NSURL *)URL;
- (id)body;
- (id<BrowserAPI>)frameInfo;
- (BOOL)isMainFrame;
- (id<BrowserAPI>)securityOrigin;
- (NSString *)protocol;
- (NSString *)host;
- (NSInteger)port;
- (void)addUserScript:(id)script;
- (instancetype)initWithSource:(NSString *)source injectionTime:(NSInteger)time forMainFrameOnly:(BOOL)main;
@end

// WebKit retains the message handler. Keep the owning view out of that cycle.
@interface PageHandler : NSObject
@property (nonatomic) BOOL local;
@property (nonatomic, weak) WebSurface *owner;
@end
@implementation PageHandler
- (void)userContentController:(id)controller didReceiveScriptMessage:(id<BrowserAPI>)message {
    WebSurface *owner = self.owner;
    id<BrowserAPI> frame = [message frameInfo];
    if (!owner.onRequest || ![frame isMainFrame]) return;
    id<BrowserAPI> origin = [frame securityOrigin];
    if (self.local) {
        if (origin.host.length != 0) return;
    } else {
        if (![origin.protocol isEqual:@"https"] || (origin.port != 0 && origin.port != 443)) return;
        if (![origin.host isEqual:@"luna.amazon.com"] && ![origin.host isEqual:@"luna.amazon.co.uk"]) return;
    }
    id body = [message body];
    if ([body isKindOfClass:NSString.class] && [body length] <= 1048576) owner.onRequest(body);
}
@end

@implementation WebSurface {
    UIView<BrowserAPI> *_browser;
    BOOL _local;
    BOOL _allowFocusExit;
    NSString *_navSource;
    UITapGestureRecognizer *_menuRecognizer;
}

- (BOOL)prepare:(BOOL)local {
    static void *framework;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        framework = dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_LAZY | RTLD_LOCAL);
    });
    Class web = NSClassFromString(@"WKWebView");
    Class configuration = NSClassFromString(@"WKWebViewConfiguration");
    if (!framework || !configuration || ![web isSubclassOfClass:UIView.class] ||
        ![web instancesRespondToSelector:@selector(initWithFrame:configuration:)]) return NO;
    @try {
        id<BrowserAPI> config = [configuration new];
        PageHandler *handler = [PageHandler new];
        handler.owner = self;
        handler.local = local;
        NSURL *url = [NSBundle.mainBundle URLForResource:@"Bridge" withExtension:@"js"];
        if (!url) return NO;
        NSString *source = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
        if (!source.length) return NO;
        BOOL check = !local && [NSProcessInfo.processInfo.arguments containsObject:@"--check-offer"];
        NSString *prefix = [NSString stringWithFormat:@"const local=%@, checkOffer=%@;",
                            local ? @"true" : @"false", check ? @"true" : @"false"];
        NSString *code = [NSString stringWithFormat:@"(()=>{ %@ \n%@\n})();", prefix, source];
        Class script = NSClassFromString(@"WKUserScript");
        if (![script instancesRespondToSelector:@selector(initWithSource:injectionTime:forMainFrameOnly:)]) return NO;
        id injection = [(id<BrowserAPI>)[script alloc] initWithSource:code injectionTime:0 forMainFrameOnly:YES];
        [[config userContentController] addUserScript:injection];
        [[config userContentController] addScriptMessageHandler:handler name:@"probe"];
        _local = local;
        if (!local) {
            NSURL *navURL = [NSBundle.mainBundle URLForResource:@"Nav" withExtension:@"js"];
            if (navURL) {
                _navSource = [NSString stringWithContentsOfURL:navURL encoding:NSUTF8StringEncoding error:nil];
            }
        }
        _browser = (UIView<BrowserAPI> *)[(id<BrowserAPI>)[web alloc] initWithFrame:self.bounds configuration:config];
        if (!_browser) return NO;
        _browser.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_browser setNavigationDelegate:self];
        [self addSubview:_browser];
        if (!local) {
            if ([_browser respondsToSelector:@selector(setCustomUserAgent:)]) {
                [_browser setCustomUserAgent:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"];
            }
            self.layer.cornerRadius = 14;
            self.layer.borderWidth = 1;
            self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
            self.clipsToBounds = YES;
            [self installRemoteGestures];
        }
        if (local) {
            [_browser loadHTMLString:@"<!doctype html><title>Local RTC test</title>" baseURL:nil];
        } else {
            [_browser loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://luna.amazon.com/"]]];
        }
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

- (void)installRemoteGestures {
    if (_menuRecognizer) return;
    _menuRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMenuTap)];
    _menuRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    _menuRecognizer.enabled = NO;
    [self addGestureRecognizer:_menuRecognizer];

    UISwipeGestureRecognizerDirection directions[] = {
        UISwipeGestureRecognizerDirectionUp,
        UISwipeGestureRecognizerDirectionDown,
        UISwipeGestureRecognizerDirectionLeft,
        UISwipeGestureRecognizerDirectionRight,
    };
    for (int i = 0; i < 4; i++) {
        UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleSwipe:)];
        swipe.direction = directions[i];
        [self addGestureRecognizer:swipe];
    }
}

- (BOOL)startLocal { return [self prepare:YES]; }
- (BOOL)startLuna { return [self prepare:NO]; }

- (BOOL)canGoBack {
    return _browser && [_browser respondsToSelector:@selector(canGoBack)] ? [_browser canGoBack] : NO;
}

- (void)goBack {
    if ([self canGoBack] && [_browser respondsToSelector:@selector(goBack)]) {
        [_browser goBack];
    }
}

- (void)reload {
    if (_browser && [_browser respondsToSelector:@selector(reload)]) {
        [_browser reload];
    }
}

- (void)loadHome {
    if (_browser && !_local) {
        [_browser loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://luna.amazon.com/"]]];
    }
}

- (void)holdEscapeForOverlay {
    if (!_browser || _local) return;
    // Hold Escape briefly to trigger Luna's in-game pause/exit overlay (which ends the cloud session cleanly).
    NSString *js = @"(()=>{const t=document.activeElement||document.body||window;"
        "t.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',code:'Escape',keyCode:27,bubbles:true,cancelable:true}));"
        "setTimeout(()=>t.dispatchEvent(new KeyboardEvent('keyup',{key:'Escape',code:'Escape',keyCode:27,bubbles:true,cancelable:true})),1600);})()";
    [_browser evaluateJavaScript:js completionHandler:nil];
}

- (nullable NSString *)currentHost {
    if (!_browser || ![_browser respondsToSelector:@selector(URL)]) return nil;
    return _browser.URL.host;
}

- (BOOL)canBecomeFocused {
    return !_local && _browser != nil && self.isUserInteractionEnabled;
}

- (BOOL)shouldUpdateFocusInContext:(UIFocusUpdateContext *)context {
    if (context.previouslyFocusedView == self && !_allowFocusExit &&
        context.nextFocusedView != nil && context.nextFocusedView != self &&
        ![context.nextFocusedView isDescendantOfView:self] &&
        [context.nextFocusedView isDescendantOfView:self.superview]) {
        return NO;
    }
    return [super shouldUpdateFocusInContext:context];
}

- (void)setIsStreaming:(BOOL)isStreaming {
    if (_isStreaming == isStreaming) return;
    _isStreaming = isStreaming;
    self.layer.cornerRadius = isStreaming ? 0 : 14;
    self.layer.borderWidth = isStreaming ? 0 : (self.isFocused ? 4 : 1);
    if (isStreaming) {
        [self runNavAction:@"leave" completion:nil];
        [_browser evaluateJavaScript:@"window.focus()" completionHandler:nil];
    } else if (self.isFocused) {
        [self runNavAction:@"enter" completion:nil];
    }
}

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    [super didUpdateFocusInContext:context withAnimationCoordinator:coordinator];
    if (_local) return;
    BOOL focused = (context.nextFocusedView == self);
    _menuRecognizer.enabled = focused;
    [coordinator addCoordinatedAnimations:^{
        self.layer.borderWidth = self->_isStreaming ? 0 : (focused ? 4 : 1);
        self.layer.borderColor = focused
            ? UIColor.systemTealColor.CGColor
            : [UIColor colorWithWhite:1 alpha:0.18].CGColor;
    } completion:nil];
    if (!_isStreaming) {
        [self runNavAction:focused ? @"enter" : @"leave" completion:nil];
    } else if (focused) {
        [_browser evaluateJavaScript:@"window.focus()" completionHandler:nil];
    }
    if (self.onFocusChanged) self.onFocusChanged(focused);
}

- (void)exitFocusToControls {
    if (!self.onExitFocus) return;
    _allowFocusExit = YES;
    self.onExitFocus();
    _allowFocusExit = NO;
}

- (void)handleMenuTap {
    if (!self.isFocused || _local) return;
    if (!_isStreaming && [self canGoBack]) {
        [self goBack];
    } else {
        [self exitFocusToControls];
    }
}

- (void)handleSwipe:(UISwipeGestureRecognizer *)swipe {
    if (!self.isFocused || _local || _isStreaming) return;
    switch (swipe.direction) {
        case UISwipeGestureRecognizerDirectionUp: [self dispatchDirection:@"up"]; break;
        case UISwipeGestureRecognizerDirectionDown: [self dispatchDirection:@"down"]; break;
        case UISwipeGestureRecognizerDirectionLeft: [self dispatchDirection:@"left"]; break;
        case UISwipeGestureRecognizerDirectionRight: [self dispatchDirection:@"right"]; break;
        default: break;
    }
}

static NSString *_Nullable actionForPressType(UIPressType type) {
    switch (type) {
        case UIPressTypeUpArrow: return @"up";
        case UIPressTypeDownArrow: return @"down";
        case UIPressTypeLeftArrow: return @"left";
        case UIPressTypeRightArrow: return @"right";
        case UIPressTypeSelect: return @"select";
        default: return nil;
    }
}

static NSString *_Nullable domKeyForPress(UIPress *press) {
    switch (press.type) {
        case UIPressTypeUpArrow: return @"ArrowUp";
        case UIPressTypeDownArrow: return @"ArrowDown";
        case UIPressTypeLeftArrow: return @"ArrowLeft";
        case UIPressTypeRightArrow: return @"ArrowRight";
        case UIPressTypeSelect: return @"Enter";
        default: break;
    }
    UIKey *key = press.key;
    if (!key) return nil;
    NSString *chars = key.charactersIgnoringModifiers;
    if ([chars isEqual:@"\r"] || [chars isEqual:@"\n"]) return @"Enter";
    if ([chars isEqual:@"\t"]) return @"Tab";
    if ([chars isEqual:@"\b"] || [chars isEqual:@"\x7f"]) return @"Backspace";
    if ([chars isEqual:@"\x1b"]) return @"Escape";
    return chars.length > 0 ? chars : nil;
}

- (void)forwardKeyEvent:(NSString *)eventType forPress:(UIPress *)press {
    NSString *key = domKeyForPress(press);
    if (!key.length || !_browser) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[key] options:0 error:nil];
    if (!data) return;
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSString *js = [NSString stringWithFormat:
        @"(()=>{const k=(%@)[0],t=document.activeElement||document.body||window;"
        "t.dispatchEvent(new KeyboardEvent('%@',{key:k,bubbles:true,cancelable:true}));})()",
        json, eventType];
    [_browser evaluateJavaScript:js completionHandler:nil];
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (!self.isFocused || _local || !_browser) {
        [super pressesBegan:presses withEvent:event];
        return;
    }
    BOOL handled = NO;
    for (UIPress *press in presses) {
        if (press.type == UIPressTypeMenu) {
            handled = YES;
            continue;
        }
        if (_isStreaming) {
            if (press.key != nil) {
                [self forwardKeyEvent:@"keydown" forPress:press];
                handled = YES;
            } else if (actionForPressType(press.type) != nil) {
                // Swallow remote/gamepad UIPress so focus stays locked while Gamepad.swift polls GCController.
                handled = YES;
            }
            continue;
        }
        NSString *action = actionForPressType(press.type);
        if (action) {
            [self dispatchDirection:action];
            handled = YES;
        }
    }
    if (!handled) [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (self.isFocused && !_local && _browser) {
        BOOL handled = NO;
        for (UIPress *press in presses) {
            if (press.type == UIPressTypeMenu) {
                handled = YES;
                continue;
            }
            if (_isStreaming) {
                if (press.key != nil) {
                    [self forwardKeyEvent:@"keyup" forPress:press];
                    handled = YES;
                } else if (actionForPressType(press.type) != nil) {
                    handled = YES;
                }
                continue;
            }
            if (actionForPressType(press.type) != nil) handled = YES;
        }
        if (handled) return;
    }
    [super pressesEnded:presses withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (self.isFocused && !_local && _browser) {
        for (UIPress *press in presses) {
            if (press.type == UIPressTypeMenu || actionForPressType(press.type) != nil) return;
        }
    }
    [super pressesCancelled:presses withEvent:event];
}

- (void)dispatchDirection:(NSString *)action {
    if (_isStreaming) return;
    __weak typeof(self) weakSelf = self;
    [self runNavAction:action completion:^(NSString *result) {
        if ([result isEqual:@"none"] || [result isEqual:@"edge"]) {
            NSLog(@"LunaProbe nav action=%@ result=%@", action, result);
        }
        if ([action isEqual:@"up"] && [result isEqual:@"edge"]) {
            [weakSelf exitFocusToControls];
            return;
        }
        if ([action isEqual:@"select"] && [result hasPrefix:@"{"]) {
            NSData *data = [result dataUsingEncoding:NSUTF8StringEncoding];
            id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if ([parsed isKindOfClass:NSDictionary.class] && [parsed[@"kind"] isEqual:@"input"] && weakSelf.onTextInput) {
                NSString *type = [parsed[@"type"] isKindOfClass:NSString.class] ? parsed[@"type"] : @"text";
                NSString *label = [parsed[@"label"] isKindOfClass:NSString.class] ? parsed[@"label"] : @"";
                NSString *placeholder = [parsed[@"placeholder"] isKindOfClass:NSString.class] ? parsed[@"placeholder"] : @"";
                weakSelf.onTextInput(type, label, placeholder);
            }
        }
    }];
}

- (void)setInputText:(NSString *)text {
    if (_local || !_browser || !text) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[text] options:0 error:nil];
    if (!data) return;
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    json = [json stringByReplacingOccurrencesOfString:@"\u2028" withString:@"\\u2028"];
    json = [json stringByReplacingOccurrencesOfString:@"\u2029" withString:@"\\u2029"];
    NSString *call = [NSString stringWithFormat:@"window.__cloudNowNav?.('set', (%@)[0])", json];
    [_browser evaluateJavaScript:call completionHandler:nil];
}

- (void)runNavAction:(NSString *)action completion:(void (^_Nullable)(NSString *result))completion {
    if (_local || !_browser || !_navSource.length) {
        if (completion) completion(@"none");
        return;
    }
    // Load the isolated spatial-navigation helper on demand and invoke one action.
    NSString *call = [NSString stringWithFormat:@"if (!window.__cloudNowNav) { %@ }\nwindow.__cloudNowNav('%@')",
                      _navSource, action];
    [_browser evaluateJavaScript:call completionHandler:^(id result, NSError *error) {
        if (!completion) return;
        if (error || ![result isKindOfClass:NSString.class]) {
            completion(@"none");
        } else {
            completion((NSString *)result);
        }
    }];
}

- (void)deliver:(NSString *)json {
    // Only JSON serialized by Swift, addressed to the current document.
    NSString *guard = _local ? @"true" : @"['https://luna.amazon.com','https://luna.amazon.co.uk'].includes(location.origin)";
    NSString *source = [NSString stringWithFormat:@"if (%@) window.__cloudNowReply?.(%@)", guard, json];
    [_browser evaluateJavaScript:source completionHandler:nil];
}

- (void)webView:(id)view didCommitNavigation:(id)navigation {
    if (self.onEvent) self.onEvent(@"reset");
}

- (void)webView:(id)view didFinishNavigation:(id)navigation {
    if (_local || !self.onEvent) return;
    __weak typeof(self) weakSelf = self;
    [_browser evaluateJavaScript:@"typeof window.__cloudNowReply === 'function' && typeof window.RTCPeerConnection === 'function'"
              completionHandler:^(id result, NSError *error) {
        __strong typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.onEvent) strongSelf.onEvent(error ? @"loaded" : ([result boolValue] ? @"rtc" : @"no-rtc"));
        if (strongSelf.isFocused) {
            [strongSelf runNavAction:@"enter" completion:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (weakSelf.isFocused) [weakSelf runNavAction:@"enter" completion:nil];
            });
        }
    }];
}

- (void)webView:(id)view didFailNavigation:(id)navigation withError:(NSError *)error {
    if (self.onEvent) self.onEvent(@"failed");
}

- (void)webView:(id)view didFailProvisionalNavigation:(id)navigation withError:(NSError *)error {
    if (self.onEvent) self.onEvent(@"failed");
}

- (void)webViewWebContentProcessDidTerminate:(id)view {
    if (self.onEvent) self.onEvent(@"terminated");
}
@end
