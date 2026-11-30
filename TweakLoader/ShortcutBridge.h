#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL LCShortcutBridgeIsBridgeURL(NSURL * _Nullable url);
BOOL LCShortcutBridgeCanHandleURL(NSURL * _Nullable url);
BOOL LCShortcutBridgeHandleURL(NSURL * _Nullable url);

NS_ASSUME_NONNULL_END
