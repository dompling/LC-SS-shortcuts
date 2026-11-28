#import "ShortcutBridge.h"
#import "../LiveContainer/utils.h"
#import <UIKit/UIKit.h>
#import <bsm/audit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <os/lock.h>

@interface LCBridgeLNPrimitiveValueType : NSObject
+ (instancetype)stringValueType;
+ (instancetype)boolValueType;
+ (instancetype)intValueType;
+ (instancetype)int8ValueType;
+ (instancetype)int16ValueType;
+ (instancetype)int32ValueType;
+ (instancetype)int64ValueType;
+ (instancetype)doubleValueType;
+ (instancetype)URLValueType;
+ (instancetype)attributedStringValueType;
- (instancetype)initWithTypeIdentifier:(NSInteger)typeIdentifier;
@end

@interface LCBridgeLNSearchCriteriaValueType : NSObject
+ (instancetype)stringValueType;
@end

@interface LCBridgeLNStringSearchCriteria : NSObject
- (instancetype)initWithTerm:(NSString *)term;
@end

@interface LCBridgeLNLinkEnumerationValueType : NSObject
- (instancetype)initWithEnumerationIdentifier:(NSString *)enumerationIdentifier;
@end

@interface LCBridgeLNValue : NSObject
- (instancetype)initWithValue:(id)value valueType:(id)valueType;
- (nullable id)value;
- (nullable id)displayRepresentation;
@end

@interface LCBridgeLNDisplayRepresentation : NSObject
- (nullable id)title;
@end

@interface LCBridgeLNProperty : NSObject
- (NSString *)identifier;
- (nullable LCBridgeLNValue *)value;
@end

@interface LCBridgeLNEntity : NSObject
- (NSString *)identifier;
- (nullable NSArray<LCBridgeLNProperty *> *)properties;
@end

@interface LCBridgeLNParameter : NSObject
- (instancetype)initWithIdentifier:(NSString *)identifier value:(nullable id)value;
@end

@interface LCBridgeLNAction : NSObject
- (instancetype)initWithIdentifier:(NSString *)identifier parameters:(NSArray *)parameters;
- (instancetype)initWithIdentifier:(NSString *)identifier
                   mangledTypeName:(NSString *)mangledTypeName
                    openAppWhenRun:(BOOL)openAppWhenRun
                        parameters:(NSArray *)parameters;
@end

@interface LCBridgeLNActionExecutorOptions : NSObject
@property(nonatomic, copy) NSString *clientLabel;
@property(nonatomic) NSInteger kind;
@property(nonatomic) BOOL donateToTranscript;
@end

@interface LCBridgeLNDialog : NSObject
- (nullable id)fullString;
@end

@interface LCBridgeLNActionOutput : NSObject
- (nullable LCBridgeLNValue *)value;
- (nullable LCBridgeLNDialog *)dialog;
@end

@interface LCBridgeLNSuccessResult : NSObject
- (nullable LCBridgeLNActionOutput *)output;
@end

typedef void (^LCBridgePerformCompletion)(LCBridgeLNSuccessResult * _Nullable result, NSError * _Nullable error);

@interface LCBridgeLNAppContext : NSObject
- (void)performAction:(id)action
              options:(id)options
    reportingProgress:(NSProgress *)progress
             delegate:(nullable id)delegate
           auditToken:(audit_token_t *)auditToken
    completionHandler:(LCBridgePerformCompletion)completion;
@end

static os_unfair_lock gBridgeLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet<NSString *> *gHandledRequests = nil;

static BOOL LCIsSafeRequestIdentifier(NSString * _Nullable requestId) {
    if (requestId.length == 0 || requestId.length > 128) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF-_"];
    return [requestId rangeOfCharacterFromSet:[allowed invertedSet]].location == NSNotFound;
}

static NSString * _Nullable LCExtractRequestId(NSURL * _Nullable url) {
    if (!LCShortcutBridgeIsBridgeURL(url)) return nil;
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"requestId"] && LCIsSafeRequestIdentifier(item.value)) {
            return item.value;
        }
    }
    return nil;
}

static BOOL LCMarkRequestHandledOnce(NSString *requestId) {
    os_unfair_lock_lock(&gBridgeLock);
    if (!gHandledRequests) gHandledRequests = [NSMutableSet new];
    BOOL alreadyHandled = [gHandledRequests containsObject:requestId];
    if (!alreadyHandled) {
        if (gHandledRequests.count >= 256) [gHandledRequests removeAllObjects];
        [gHandledRequests addObject:requestId];
    }
    os_unfair_lock_unlock(&gBridgeLock);
    return !alreadyHandled;
}

static void LCWriteBridgeResponse(NSString *responsesDir,
                                  NSString *requestId,
                                  BOOL success,
                                  NSString * _Nullable text,
                                  id _Nullable dataObj,
                                  NSString * _Nullable errorMsg) {
    [NSFileManager.defaultManager createDirectoryAtPath:responsesDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    payload[@"success"] = @(success);
    payload[@"text"] = text ?: (errorMsg ?: (success ? @"执行成功" : @"执行失败"));
    payload[@"data"] = (dataObj && [NSJSONSerialization isValidJSONObject:dataObj])
        ? dataObj
        : (dataObj ? @{ @"value": [dataObj description] } : [NSNull null]);
    payload[@"error"] = errorMsg ?: [NSNull null];

    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!jsonData) return;
    NSString *responsePath = [responsesDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", requestId]];
    [jsonData writeToFile:responsePath options:NSDataWritingAtomic error:nil];
}

static id LCSerializeLNObject(id _Nullable obj, NSUInteger depth) {
    if (!obj || obj == [NSNull null] || depth > 6) return [NSNull null];
    if ([obj isKindOfClass:NSString.class] || [obj isKindOfClass:NSNumber.class]) return obj;
    if ([obj isKindOfClass:NSURL.class]) return [(NSURL *)obj absoluteString] ?: @"";
    if ([obj isKindOfClass:NSDate.class]) {
        static NSISO8601DateFormatter *isoFormatter;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{ isoFormatter = [[NSISO8601DateFormatter alloc] init]; });
        return [isoFormatter stringFromDate:(NSDate *)obj];
    }
    if ([obj isKindOfClass:NSArray.class]) {
        NSMutableArray *mapped = [NSMutableArray array];
        for (id item in (NSArray *)obj) [mapped addObject:LCSerializeLNObject(item, depth + 1)];
        return mapped;
    }
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *mapped = [NSMutableDictionary dictionary];
        [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
            mapped[[key description]] = LCSerializeLNObject(val, depth + 1);
        }];
        return mapped;
    }

    Class lnValueClass = NSClassFromString(@"LNValue");
    if (lnValueClass && [obj isKindOfClass:lnValueClass]) {
        LCBridgeLNValue *lnVal = (LCBridgeLNValue *)obj;
        if ([lnVal respondsToSelector:@selector(value)] && lnVal.value) {
            return LCSerializeLNObject(lnVal.value, depth + 1);
        }
        if ([lnVal respondsToSelector:@selector(displayRepresentation)] && lnVal.displayRepresentation) {
            LCBridgeLNDisplayRepresentation *rep = lnVal.displayRepresentation;
            if ([rep respondsToSelector:@selector(title)] && rep.title) return [rep.title description];
        }
    }

    Class lnEntityClass = NSClassFromString(@"LNEntity");
    if (lnEntityClass && [obj isKindOfClass:lnEntityClass]) {
        LCBridgeLNEntity *entity = (LCBridgeLNEntity *)obj;
        NSMutableDictionary *entityDict = [NSMutableDictionary dictionary];
        if ([entity respondsToSelector:@selector(identifier)] && entity.identifier) {
            entityDict[@"id"] = [entity.identifier description];
        }
        if ([entity respondsToSelector:@selector(properties)]) {
            for (LCBridgeLNProperty *prop in entity.properties) {
                if ([prop respondsToSelector:@selector(identifier)] && [prop respondsToSelector:@selector(value)] && prop.identifier.length > 0) {
                    entityDict[prop.identifier] = LCSerializeLNObject(prop.value, depth + 1);
                }
            }
        }
        return entityDict;
    }
    return [obj description];
}

static NSArray * _Nullable LCBuildLNParameters(NSDictionary *parameters,
                                               NSDictionary *parameterTypes,
                                               NSString * __autoreleasing *errorOut) {
    Class paramClass = NSClassFromString(@"LNParameter");
    Class valueClass = NSClassFromString(@"LNValue");
    Class primTypeClass = NSClassFromString(@"LNPrimitiveValueType");
    Class enumTypeClass = NSClassFromString(@"LNLinkEnumerationValueType");
    Class searchTypeClass = NSClassFromString(@"LNSearchCriteriaValueType");
    Class searchObjClass = NSClassFromString(@"LNStringSearchCriteria");
    if (!paramClass || !valueClass || !primTypeClass) {
        if (errorOut) *errorOut = @"系统缺少 AppIntents 参数构造运行时组件。";
        return nil;
    }

    NSMutableArray *result = [NSMutableArray array];
    for (NSString *key in parameters) {
        id rawVal = parameters[key];
        if (!rawVal || rawVal == [NSNull null]) continue;

        NSDictionary *typeDesc = [parameterTypes[key] isKindOfClass:NSDictionary.class] ? parameterTypes[key] : nil;
        NSString *kind = [typeDesc[@"kind"] isKindOfClass:NSString.class] ? typeDesc[@"kind"] : @"primitive";
        id valueType = nil;
        id nativeVal = rawVal;

        if ([kind isEqualToString:@"enumeration"]) {
            NSString *enumId = [typeDesc[@"enumerationIdentifier"] isKindOfClass:NSString.class] ? typeDesc[@"enumerationIdentifier"] : @"";
            if (!enumTypeClass || enumId.length == 0) {
                if (errorOut) *errorOut = [NSString stringWithFormat:@"参数「%@」缺少枚举类型标识。", key];
                return nil;
            }
            valueType = [[enumTypeClass alloc] initWithEnumerationIdentifier:enumId];
            nativeVal = [rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description];
        } else if ([kind isEqualToString:@"searchCriteria"]) {
            if (!searchTypeClass || !searchObjClass) {
                if (errorOut) *errorOut = @"系统不支持 StringSearchCriteria 参数构造。";
                return nil;
            }
            NSString *term = [rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description];
            valueType = [searchTypeClass stringValueType];
            nativeVal = [[searchObjClass alloc] initWithTerm:term];
        } else {
            NSInteger typeId = [typeDesc[@"typeIdentifier"] respondsToSelector:@selector(integerValue)] ? [typeDesc[@"typeIdentifier"] integerValue] : 0;
            switch (typeId) {
                case 0:
                    valueType = [primTypeClass stringValueType];
                    nativeVal = [rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description];
                    break;
                case 1:
                    valueType = [primTypeClass boolValueType];
                    nativeVal = @([rawVal respondsToSelector:@selector(boolValue)] ? [rawVal boolValue] : NO);
                    break;
                case 2: case 3: case 4: case 5: case 6:
                    valueType = [[primTypeClass alloc] initWithTypeIdentifier:typeId];
                    nativeVal = @([rawVal respondsToSelector:@selector(longLongValue)] ? [rawVal longLongValue] : 0);
                    break;
                case 7:
                    valueType = [primTypeClass doubleValueType];
                    nativeVal = @([rawVal respondsToSelector:@selector(doubleValue)] ? [rawVal doubleValue] : 0.0);
                    break;
                case 11: {
                    valueType = [primTypeClass URLValueType];
                    NSString *urlText = [rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description];
                    NSURL *parsedURL = [NSURL URLWithString:urlText];
                    if (!parsedURL) {
                        if (errorOut) *errorOut = [NSString stringWithFormat:@"参数「%@」不是有效网址。", key];
                        return nil;
                    }
                    nativeVal = parsedURL;
                    break;
                }
                case 12: {
                    valueType = [primTypeClass attributedStringValueType];
                    NSString *strText = [rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description];
                    nativeVal = [[NSAttributedString alloc] initWithString:strText];
                    break;
                }
                default:
                    valueType = [[primTypeClass alloc] initWithTypeIdentifier:typeId];
                    break;
            }
        }

        if (!valueType) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"无法创建参数「%@」的类型描述。", key];
            return nil;
        }
        id lnValue = [[valueClass alloc] initWithValue:nativeVal valueType:valueType];
        id lnParam = [[paramClass alloc] initWithIdentifier:key value:lnValue];
        if (lnParam) [result addObject:lnParam];
    }
    return result;
}

static void LCExecuteShortcutBridgeRequest(NSString *requestId) {
    NSString *groupPath = NSUserDefaults.lcAppGroupPath;
    if (groupPath.length == 0) return;

    NSString *bridgeRoot = [groupPath stringByAppendingPathComponent:@"LiveContainer/ShortcutBridge"];
    NSString *requestsDir = [bridgeRoot stringByAppendingPathComponent:@"requests"];
    NSString *responsesDir = [bridgeRoot stringByAppendingPathComponent:@"responses"];
    NSString *requestPath = [requestsDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", requestId]];

    NSData *requestData = [NSData dataWithContentsOfFile:requestPath];
    if (!requestData) {
        LCWriteBridgeResponse(responsesDir, requestId, NO, nil, nil, @"找不到对应的动作请求文件。");
        return;
    }

    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:requestData options:0 error:nil];
    if (![request isKindOfClass:NSDictionary.class]) {
        LCWriteBridgeResponse(responsesDir, requestId, NO, nil, nil, @"动作请求文件格式无效。");
        return;
    }

    NSString *intentId = [request[@"intentIdentifier"] isKindOfClass:NSString.class] ? request[@"intentIdentifier"] : @"";
    NSString *actionName = [request[@"actionName"] isKindOfClass:NSString.class] ? request[@"actionName"] : intentId;
    NSString *mangledTypeName = [request[@"mangledTypeName"] isKindOfClass:NSString.class] ? request[@"mangledTypeName"] : @"";
    NSString *bundlePath = [request[@"bundlePath"] isKindOfClass:NSString.class] ? request[@"bundlePath"] : @"";
    BOOL openAppWhenRun = [request[@"openAppWhenRun"] respondsToSelector:@selector(boolValue)] ? [request[@"openAppWhenRun"] boolValue] : NO;
    NSDictionary *parameters = [request[@"parameters"] isKindOfClass:NSDictionary.class] ? request[@"parameters"] : @{};
    NSDictionary *parameterTypes = [request[@"parameterTypes"] isKindOfClass:NSDictionary.class] ? request[@"parameterTypes"] : @{};

    if (intentId.length == 0) {
        LCWriteBridgeResponse(responsesDir, requestId, NO, nil, nil, @"动作请求缺少 intentIdentifier。");
        return;
    }

    if ([bundlePath hasPrefix:@"Frameworks/"]) {
        NSString *subBundlePath = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:bundlePath];
        [[NSBundle bundleWithPath:subBundlePath] load];
    } else if ([bundlePath hasPrefix:@"PlugIns/"]) {
        LCWriteBridgeResponse(responsesDir, requestId, NO, nil, nil, @"该动作位于独立扩展进程（PlugIns），暂不支持由宿主应用进程代执行。");
        return;
    }

    dlopen("/System/Library/PrivateFrameworks/LinkMetadata.framework/LinkMetadata", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/LinkServices.framework/LinkServices", RTLD_LAZY);
    dlopen("/System/Library/Frameworks/AppIntents.framework/AppIntents", RTLD_LAZY);

    Class actionClass = NSClassFromString(@"LNAction");
    Class optionsClass = NSClassFromString(@"LNActionExecutorOptions");
    Class contextClass = NSClassFromString(@"LNAppContext");
    if (!actionClass || !optionsClass || !contextClass) {
        LCWriteBridgeResponse(responsesDir, requestId, NO, nil, nil, @"当前系统环境不支持 AppIntents 进程内执行器。");
        return;
    }

    NSString *paramError = nil;
    NSArray *lnParams = LCBuildLNParameters(parameters, parameterTypes, &paramError);
    if (!lnParams) {
        LCWriteBridgeResponse(responsesDir, requestId, NO, nil, nil, paramError ?: @"动作参数构造失败。");
        return;
    }

    LCBridgeLNAction *action = nil;
    if (mangledTypeName.length > 0 &&
        [actionClass instancesRespondToSelector:@selector(initWithIdentifier:mangledTypeName:openAppWhenRun:parameters:)]) {
        action = [[actionClass alloc] initWithIdentifier:intentId
                                         mangledTypeName:mangledTypeName
                                          openAppWhenRun:openAppWhenRun
                                              parameters:lnParams];
    } else if ([actionClass instancesRespondToSelector:@selector(initWithIdentifier:parameters:)]) {
        action = [[actionClass alloc] initWithIdentifier:intentId parameters:lnParams];
    }

    if (!action) {
        LCWriteBridgeResponse(responsesDir, requestId, NO, nil, nil, @"无法初始化目标 AppIntent 动作实例。");
        return;
    }

    LCBridgeLNActionExecutorOptions *options = [[optionsClass alloc] init];
    if ([options respondsToSelector:@selector(setClientLabel:)]) options.clientLabel = @"LiveContainerShortcutBridge";
    if ([options respondsToSelector:@selector(setKind:)]) options.kind = 2;
    if ([options respondsToSelector:@selector(setDonateToTranscript:)]) options.donateToTranscript = NO;

    LCBridgeLNAppContext *context = [[contextClass alloc] init];
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:1];
    __block audit_token_t auditToken = {};

    [context performAction:action
                   options:options
         reportingProgress:progress
                  delegate:nil
                auditToken:&auditToken
         completionHandler:^(LCBridgeLNSuccessResult * _Nullable result, NSError * _Nullable error) {
        if (error) {
            LCWriteBridgeResponse(responsesDir, requestId, NO, error.localizedDescription, nil, error.localizedDescription);
            return;
        }

        NSString *dialogString = nil;
        id serializedOutput = nil;
        if ([result respondsToSelector:@selector(output)] && result.output) {
            LCBridgeLNActionOutput *output = result.output;
            if ([output respondsToSelector:@selector(dialog)] && output.dialog) {
                LCBridgeLNDialog *dialog = output.dialog;
                if ([dialog respondsToSelector:@selector(fullString)] && dialog.fullString) {
                    dialogString = [dialog.fullString description];
                }
            }
            if ([output respondsToSelector:@selector(value)] && output.value) {
                serializedOutput = LCSerializeLNObject(output.value, 0);
            }
        }

        NSDictionary *responseData = [serializedOutput isKindOfClass:NSDictionary.class]
            ? (NSDictionary *)serializedOutput
            : ((serializedOutput && serializedOutput != [NSNull null])
                ? @{ @"value": serializedOutput }
                : @{ @"completed": @YES, @"intentIdentifier": intentId });

        NSString *summaryText = nil;
        if (dialogString.length > 0) {
            summaryText = dialogString;
        } else if ([serializedOutput isKindOfClass:NSString.class] && [(NSString *)serializedOutput length] > 0) {
            summaryText = (NSString *)serializedOutput;
        } else if ([serializedOutput isKindOfClass:NSNumber.class]) {
            summaryText = [(NSNumber *)serializedOutput stringValue];
        } else {
            summaryText = [NSString stringWithFormat:@"「%@」执行完成。", actionName];
        }
        LCWriteBridgeResponse(responsesDir, requestId, YES, summaryText, responseData, nil);
    }];
}

static void LCDispatchBridgeRequestWhenReady(NSString *requestId) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (NSUserDefaults.isLiveProcess || UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                LCExecuteShortcutBridgeRequest(requestId);
            });
            return;
        }
        // Reason: On cold launch, wait briefly until scene activation finishes mounting root UI before running foreground intents.
        __block BOOL fired = NO;
        __block id observer = nil;
        void (^triggerOnce)(void) = ^{
            if (fired) return;
            fired = YES;
            if (observer) [NSNotificationCenter.defaultCenter removeObserver:observer];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                           dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                LCExecuteShortcutBridgeRequest(requestId);
            });
        };
        observer = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                                   object:nil
                                                                    queue:[NSOperationQueue mainQueue]
                                                               usingBlock:^(NSNotification * _Nonnull note) {
            triggerOnce();
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), triggerOnce);
    });
}

BOOL LCShortcutBridgeIsBridgeURL(NSURL * _Nullable url) {
    if (!url) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    return ([scheme isEqualToString:@"livecontainer-shortcut"] && [host isEqualToString:@"execute"]) ||
           ([scheme isEqualToString:@"sidestore"] && [host isEqualToString:@"shortcut-bridge"]);
}

BOOL LCShortcutBridgeHandleURL(NSURL * _Nullable url) {
    NSString *requestId = LCExtractRequestId(url);
    if (!requestId) return NO;
    if (!LCMarkRequestHandledOnce(requestId)) return YES;
    LCDispatchBridgeRequestWhenReady(requestId);
    return YES;
}

__attribute__((constructor))
static void LCShortcutBridgeInit(void) {
    if (!NSUserDefaults.lcGuestAppId && !NSUserDefaults.isSideStore) return;
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil
                                                     queue:[NSOperationQueue mainQueue]
                                                usingBlock:^(NSNotification * _Nonnull note) {
        NSString *launchURLText = NSUserDefaults.lcLaunchURL;
        if (launchURLText.length == 0) return;
        NSURL *launchURL = [NSURL URLWithString:launchURLText];
        if (LCShortcutBridgeIsBridgeURL(launchURL)) LCShortcutBridgeHandleURL(launchURL);
    }];
}
