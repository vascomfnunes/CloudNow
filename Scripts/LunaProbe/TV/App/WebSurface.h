#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
@interface WebSurface : UIView
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *event);
@property (nonatomic, copy, nullable) void (^onRequest)(NSString *json);
@property (nonatomic, copy, nullable) void (^onFocusChanged)(BOOL focused);
@property (nonatomic, copy, nullable) void (^onExitFocus)(void);
@property (nonatomic, copy, nullable) void (^onTextInput)(NSString *type, NSString *label, NSString *placeholder);
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly, nullable) NSString *currentHost;
@property (nonatomic) BOOL isStreaming;
- (BOOL)startLocal;
- (BOOL)startLuna;
- (void)goBack;
- (void)reload;
- (void)loadHome;
- (void)holdEscapeForOverlay;
- (void)setInputText:(NSString *)text;
- (void)deliver:(NSString *)json;
@end
NS_ASSUME_NONNULL_END
