#import "ShortcutBridge.h"
#import "ShortcutBridgePrivate.h"
#import "ShortcutBridgeTransport.h"
#import "../LiveContainer/utils.h"
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>
#import <objc/message.h>

static NSDictionary *LCCurrentBridgeIdentity(void) {
    return @{
        @"bundleIdentifier": NSBundle.mainBundle.bundleIdentifier ?: @"",
        @"bundleFolderName": NSUserDefaults.isSideStore ? @"builtinSideStore" : NSBundle.mainBundle.bundleURL.lastPathComponent,
        @"appScope": NSUserDefaults.isSideStore ? @"builtin" : (NSUserDefaults.isSharedApp ? @"shared" : @"private"),
        @"containerPath": getenv("HOME") ? @(getenv("HOME")) : @""
    };
}

@interface LCShortcutBridgeRequestRouter : NSObject
+ (NSArray<NSURL *> *)pendingRequestURLs;
@end

@implementation LCShortcutBridgeRequestRouter
+ (NSArray<NSURL *> *)pendingRequestURLs {
    NSString *groupPath = NSUserDefaults.lcAppGroupPath;
    if (groupPath.length == 0) return @[];
    NSURL *root = [NSURL fileURLWithPath:[groupPath stringByAppendingPathComponent:@"LiveContainer/ShortcutBridge"]];
    NSURL *requests = [root URLByAppendingPathComponent:@"requests"];
    NSURL *responses = [root URLByAppendingPathComponent:@"responses"];
    NSArray<NSURL *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:requests includingPropertiesForKeys:nil options:0 error:nil];
    // Bound the work an attacker can force by flooding the shared requests directory.
    if (files.count > 64) files = [files subarrayWithRange:NSMakeRange(0, 64)];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSDictionary *identity = LCCurrentBridgeIdentity();
    for (NSURL *file in files) {
        if (![file.pathExtension isEqualToString:@"json"]) continue;
        NSDictionary *request = LCShortcutBridgePendingRequest(file, identity, NSDate.date);
        if (!request || [request[@"requiresForeground"] boolValue]) continue;
        NSURL *response = [responses URLByAppendingPathComponent:file.lastPathComponent];
        if ([NSFileManager.defaultManager fileExistsAtPath:response.path]) continue;
        NSURL *url = [NSURL URLWithString:[@"livecontainer-shortcut://execute?requestId=" stringByAppendingString:request[@"requestId"]]];
        if (url) [urls addObject:url];
    }
    return urls;
}
@end

static void LCWriteBridgeEnvelope(NSString *responsesDir, NSString *requestId, NSDictionary *envelope) {
    [NSUserDefaults.standardUserDefaults synchronize];
    [NSFileManager.defaultManager createDirectoryAtPath:responsesDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:envelope options:0 error:nil];
    if (!jsonData) return;
    NSString *responsePath = [responsesDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", requestId]];
    [jsonData writeToFile:responsePath options:NSDataWritingAtomic error:nil];
}

static void LCWriteBridgeFailure(NSString *responsesDir, NSString *requestId, NSString *errorMsg) {
    LCWriteBridgeEnvelope(responsesDir, requestId, @{
        @"success": @NO,
        @"error": errorMsg ?: @"执行失败"
    });
}

static id LCSerializeLNObject(id _Nullable obj, NSUInteger depth) {
    if (!obj || obj == [NSNull null] || depth > 6) return [NSNull null];
    if ([obj isKindOfClass:NSString.class] || [obj isKindOfClass:NSNumber.class]) return obj;
    if ([obj isKindOfClass:NSAttributedString.class]) return [(NSAttributedString *)obj string] ?: @"";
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
        if ([entity respondsToSelector:@selector(properties)]) {
            for (LCBridgeLNProperty *prop in entity.properties) {
                if ([prop respondsToSelector:@selector(identifier)] && [prop respondsToSelector:@selector(value)] && prop.identifier.length > 0) {
                    entityDict[prop.identifier] = LCSerializeLNObject(prop.value, depth + 1);
                }
            }
        }
        if (entityDict[@"id"] == nil && [entity respondsToSelector:@selector(identifier)] && entity.identifier) {
            entityDict[@"id"] = [entity.identifier description];
        }
        return entityDict;
    }
    return [obj description];
}

/// Write the Guest App's raw output directly without any synthetic wrapper message.
static void LCWriteBridgeSuccessFromOutput(NSString *responsesDir,
                                           NSString *requestId,
                                           LCBridgeLNSuccessResult * _Nullable result) {
    [NSFileManager.defaultManager createDirectoryAtPath:responsesDir withIntermediateDirectories:YES attributes:nil error:nil];

    id rawInner = nil;
    LCBridgeLNValue *topLNValue = nil;
    NSString *dialogString = nil;

    if ([result respondsToSelector:@selector(output)] && result.output) {
        LCBridgeLNActionOutput *output = result.output;
        if ([output respondsToSelector:@selector(value)] && output.value) {
            topLNValue = output.value;
            if ([topLNValue respondsToSelector:@selector(value)]) {
                rawInner = topLNValue.value;
            }
        }
        if ([output respondsToSelector:@selector(dialog)] && output.dialog) {
            LCBridgeLNDialog *dialog = output.dialog;
            if ([dialog respondsToSelector:@selector(fullString)] && dialog.fullString) {
                dialogString = [dialog.fullString description];
            }
        }
    }

    // 1. Direct binary / file output (IntentFile / INFile / NSData / file NSURL)
    Class inFileClass = NSClassFromString(@"INFile");
    if (inFileClass && rawInner && [rawInner isKindOfClass:inFileClass]) {
        LCBridgeINFile *inFile = (LCBridgeINFile *)rawInner;
        NSData *bytes = [inFile respondsToSelector:@selector(data)] ? inFile.data : nil;
        if (!bytes && [inFile respondsToSelector:@selector(fileURL)] && inFile.fileURL) {
            bytes = [NSData dataWithContentsOfURL:inFile.fileURL];
        }
        if (bytes) {
            NSString *binPath = [responsesDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.bin", requestId]];
            [bytes writeToFile:binPath options:NSDataWritingAtomic error:nil];
            LCWriteBridgeEnvelope(responsesDir, requestId, @{
                @"success": @YES,
                @"kind": @"file",
                @"filename": ([inFile respondsToSelector:@selector(filename)] && inFile.filename) ? inFile.filename : @"",
                @"typeIdentifier": ([inFile respondsToSelector:@selector(typeIdentifier)] && inFile.typeIdentifier) ? inFile.typeIdentifier : @"public.data"
            });
            return;
        }
    }

    if ([rawInner isKindOfClass:NSData.class]) {
        NSString *binPath = [responsesDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.bin", requestId]];
        [(NSData *)rawInner writeToFile:binPath options:NSDataWritingAtomic error:nil];
        LCWriteBridgeEnvelope(responsesDir, requestId, @{
            @"success": @YES,
            @"kind": @"file",
            @"filename": @"output.bin",
            @"typeIdentifier": @"public.data"
        });
        return;
    }

    if ([rawInner isKindOfClass:NSURL.class] && [(NSURL *)rawInner isFileURL]) {
        NSURL *fileURL = (NSURL *)rawInner;
        NSData *bytes = [NSData dataWithContentsOfURL:fileURL];
        if (bytes) {
            NSString *binPath = [responsesDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.bin", requestId]];
            [bytes writeToFile:binPath options:NSDataWritingAtomic error:nil];
            UTType *utType = fileURL.pathExtension.length > 0 ? [UTType typeWithFilenameExtension:fileURL.pathExtension] : nil;
            LCWriteBridgeEnvelope(responsesDir, requestId, @{
                @"success": @YES,
                @"kind": @"file",
                @"filename": fileURL.lastPathComponent ?: @"output",
                @"typeIdentifier": utType.identifier ?: @"public.data"
            });
            return;
        }
    }

    // 2. Scalar / structured / entity return values
    if (topLNValue) {
        id serialized = LCSerializeLNObject(topLNValue, 0);
        if ([serialized isKindOfClass:NSString.class]) {
            LCWriteBridgeEnvelope(responsesDir, requestId, @{
                @"success": @YES,
                @"kind": @"text",
                @"value": serialized
            });
            return;
        }
        if ([serialized isKindOfClass:NSNumber.class]) {
            NSNumber *num = (NSNumber *)serialized;
            BOOL isBool = CFGetTypeID((__bridge CFTypeRef)num) == CFBooleanGetTypeID();
            NSString *numText = isBool ? (num.boolValue ? @"true" : @"false") : num.stringValue;
            LCWriteBridgeEnvelope(responsesDir, requestId, @{
                @"success": @YES,
                @"kind": @"text",
                @"value": numText
            });
            return;
        }
        if (serialized && serialized != [NSNull null] && [NSJSONSerialization isValidJSONObject:serialized]) {
            LCWriteBridgeEnvelope(responsesDir, requestId, @{
                @"success": @YES,
                @"kind": @"json",
                @"value": serialized
            });
            return;
        }
    }

    // 3. Dialog-only return (e.g. ProvidesDialog without ReturnsValue)
    if (dialogString.length > 0) {
        LCWriteBridgeEnvelope(responsesDir, requestId, @{
            @"success": @YES,
            @"kind": @"text",
            @"value": dialogString
        });
        return;
    }

    // 4. True Void return: app returned nothing -> pass through empty/nil
    LCWriteBridgeEnvelope(responsesDir, requestId, @{
        @"success": @YES,
        @"kind": @"empty"
    });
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
                case 0: valueType = [primTypeClass stringValueType]; nativeVal = [rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description]; break;
                case 1: valueType = [primTypeClass boolValueType]; nativeVal = @([rawVal respondsToSelector:@selector(boolValue)] ? [rawVal boolValue] : NO); break;
                case 2: case 3: case 4: case 5: case 6: valueType = [[primTypeClass alloc] initWithTypeIdentifier:typeId]; nativeVal = @([rawVal respondsToSelector:@selector(longLongValue)] ? [rawVal longLongValue] : 0); break;
                case 7: valueType = [primTypeClass doubleValueType]; nativeVal = @([rawVal respondsToSelector:@selector(doubleValue)] ? [rawVal doubleValue] : 0.0); break;
                case 11: {
                    valueType = [primTypeClass URLValueType];
                    NSURL *parsedURL = [NSURL URLWithString:([rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description])];
                    if (!parsedURL) { if (errorOut) *errorOut = [NSString stringWithFormat:@"参数「%@」不是有效网址。", key]; return nil; }
                    nativeVal = parsedURL;
                    break;
                }
                case 12: valueType = [primTypeClass attributedStringValueType]; nativeVal = [[NSAttributedString alloc] initWithString:([rawVal isKindOfClass:NSString.class] ? rawVal : [rawVal description])]; break;
                default: valueType = [[primTypeClass alloc] initWithTypeIdentifier:typeId]; break;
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

static void LCExecuteViaLNAppContextFallback(NSDictionary *request,
                                             NSString *responsesDir,
                                             NSString *requestId) {
    NSString *intentId = [request[@"intentIdentifier"] isKindOfClass:NSString.class] ? request[@"intentIdentifier"] : @"";
    NSString *mangledTypeName = [request[@"mangledTypeName"] isKindOfClass:NSString.class] ? request[@"mangledTypeName"] : @"";
    BOOL openAppWhenRun = [request[@"openAppWhenRun"] respondsToSelector:@selector(boolValue)] ? [request[@"openAppWhenRun"] boolValue] : NO;
    NSDictionary *parameters = [request[@"parameters"] isKindOfClass:NSDictionary.class] ? request[@"parameters"] : @{};
    NSDictionary *parameterTypes = [request[@"parameterTypes"] isKindOfClass:NSDictionary.class] ? request[@"parameterTypes"] : @{};

    dlopen("/System/Library/PrivateFrameworks/LinkMetadata.framework/LinkMetadata", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/LinkServices.framework/LinkServices", RTLD_LAZY);
    dlopen("/System/Library/Frameworks/AppIntents.framework/AppIntents", RTLD_LAZY);

    Class actionClass = NSClassFromString(@"LNAction");
    Class optionsClass = NSClassFromString(@"LNActionExecutorOptions");
    Class contextClass = NSClassFromString(@"LNAppContext");
    if (!actionClass || !optionsClass || !contextClass) {
        LCWriteBridgeFailure(responsesDir, requestId, @"当前系统环境不支持 AppIntents 进程内执行器。");
        return;
    }

    NSString *paramError = nil;
    NSArray *lnParams = LCBuildLNParameters(parameters, parameterTypes, &paramError);
    if (!lnParams) {
        LCWriteBridgeFailure(responsesDir, requestId, paramError ?: @"动作参数构造失败。");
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
        LCWriteBridgeFailure(responsesDir, requestId, @"无法初始化目标 AppIntent 动作实例。");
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
            LCWriteBridgeFailure(responsesDir, requestId, error.localizedDescription);
            return;
        }
        LCWriteBridgeSuccessFromOutput(responsesDir, requestId, result);
    }];
}

static void LCExecuteShortcutBridgeRequest(NSString *requestId) {
    NSString *groupPath = NSUserDefaults.lcAppGroupPath;
    if (groupPath.length == 0) return;

    NSString *bridgeRoot = [groupPath stringByAppendingPathComponent:@"LiveContainer/ShortcutBridge"];
    NSString *requestsDir = [bridgeRoot stringByAppendingPathComponent:@"requests"];
    NSString *responsesDir = [bridgeRoot stringByAppendingPathComponent:@"responses"];
    NSString *requestPath = [requestsDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", requestId]];

    NSDictionary *request = LCShortcutBridgeClaimRequest([NSURL fileURLWithPath:requestPath], LCCurrentBridgeIdentity(), NSDate.date);
    if (!request) return;

    NSString *intentId = [request[@"intentIdentifier"] isKindOfClass:NSString.class] ? request[@"intentIdentifier"] : @"";
    NSString *bundlePath = [request[@"bundlePath"] isKindOfClass:NSString.class] ? request[@"bundlePath"] : @"";

    if (intentId.length == 0) {
        LCWriteBridgeFailure(responsesDir, requestId, @"动作请求缺少 intentIdentifier。");
        return;
    }

    if (bundlePath.length > 0) {
        // Reason: bundlePath arrives from the shared app group; normalize it and
        // require the result to stay inside the host app bundle.
        NSString *mainBundlePath = [NSBundle mainBundle].bundlePath;
        NSString *resolvedBundlePath = [[mainBundlePath stringByAppendingPathComponent:bundlePath] stringByStandardizingPath];
        if (![resolvedBundlePath hasPrefix:[mainBundlePath stringByAppendingString:@"/"]]) {
            LCWriteBridgeFailure(responsesDir, requestId, @"动作所在位置无效。");
            return;
        }
        if ([bundlePath hasPrefix:@"Frameworks/"]) {
            [[NSBundle bundleWithPath:resolvedBundlePath] load];
        } else if ([bundlePath hasPrefix:@"PlugIns/"]) {
            LCWriteBridgeFailure(responsesDir, requestId, @"该动作位于独立扩展进程（PlugIns），暂不支持由宿主应用进程代执行。");
            return;
        }
    }

    // Cancellation can arrive while loading a guest framework after the claim.
    if (!LCShortcutBridgePendingRequest([NSURL fileURLWithPath:requestPath], LCCurrentBridgeIdentity(), NSDate.date)) return;

    // Reason: Primary execution resolves the Swift AppIntent type directly in-process without querying linkd
    // (which only indexes LiveContainer's host bundle and rejects guest app intents with ActionNotFound).
    if (@available(iOS 16.0, *)) {
        Class directRunnerClass = NSClassFromString(@"LCShortcutBridgeDirectRunner");
        if (directRunnerClass &&
            [directRunnerClass respondsToSelector:@selector(executeRequest:responsesDir:requestId:completion:)]) {
            [directRunnerClass executeRequest:request
                                 responsesDir:responsesDir
                                    requestId:requestId
                                   completion:^(BOOL handled) {
                if (!handled) {
                    LCExecuteViaLNAppContextFallback(request, responsesDir, requestId);
                }
            }];
            return;
        }
    }

    LCExecuteViaLNAppContextFallback(request, responsesDir, requestId);
}

static void LCDispatchBridgeRequestWhenReady(NSString *requestId) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (NSUserDefaults.isLiveProcess || UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                LCExecuteShortcutBridgeRequest(requestId);
            });
            return;
        }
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

static NSDictionary *LCPendingBridgeRequestForURL(NSURL *url) {
    NSString *groupPath = NSUserDefaults.lcAppGroupPath;
    if (groupPath.length == 0) return nil;
    NSURL *requestsDirectory = [NSURL fileURLWithPath:[groupPath stringByAppendingPathComponent:@"LiveContainer/ShortcutBridge/requests"]];
    return LCShortcutBridgeRequestForURL(url, requestsDirectory, LCCurrentBridgeIdentity(), NSDate.date);
}

BOOL LCShortcutBridgeCanHandleURL(NSURL * _Nullable url) {
    return LCPendingBridgeRequestForURL(url) != nil;
}

BOOL LCShortcutBridgeHandleURL(NSURL * _Nullable url) {
    NSDictionary *request = LCPendingBridgeRequestForURL(url);
    if (!request) return NO;
    NSString *requestId = request[@"requestId"];
    if (@available(iOS 16.0, *)) {
        Class loggerCls = NSClassFromString(@"LCShortcutBridgeGuestLogger");
        if (loggerCls && [loggerCls respondsToSelector:@selector(logStage:message:)]) {
            [loggerCls logStage:@"URLHook" message:[NSString stringWithFormat:@"拦截到桥接链接 requestId=%@ url=%@", requestId, url.absoluteString]];
        }
    }
    LCDispatchBridgeRequestWhenReady(requestId);
    return YES;
}

__attribute__((constructor))
static void LCShortcutBridgeInit(void) {
    if (!NSUserDefaults.lcGuestAppId && !NSUserDefaults.isSideStore) return;
    if (@available(iOS 16.0, *)) {
        Class loggerCls = NSClassFromString(@"LCShortcutBridgeGuestLogger");
        if (loggerCls && [loggerCls respondsToSelector:@selector(installLifecycleHooksWithIsLiveProcess:isSideStore:urlHandler:)]) {
            [loggerCls installLifecycleHooksWithIsLiveProcess:NSUserDefaults.isLiveProcess
                                                  isSideStore:NSUserDefaults.isSideStore
                                                   urlHandler:^(NSURL *url) { LCShortcutBridgeHandleURL(url); }];
        }
    }
}
