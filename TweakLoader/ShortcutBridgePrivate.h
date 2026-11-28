#import <Foundation/Foundation.h>
#import <bsm/audit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCBridgeLNPrimitiveValueType : NSObject
+ (instancetype)stringValueType;
+ (instancetype)boolValueType;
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

@interface LCBridgeINFile : NSObject
- (nullable NSData *)data;
- (nullable NSURL *)fileURL;
- (nullable NSString *)filename;
- (nullable NSString *)typeIdentifier;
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

@interface LCShortcutBridgeGuestLogger : NSObject
+ (void)logStage:(NSString *)stage message:(NSString *)message;
+ (void)installLifecycleHooksWithIsLiveProcess:(BOOL)isLiveProcess
                                   isSideStore:(BOOL)isSideStore
                                    urlHandler:(void (^)(NSURL *url))urlHandler;
@end

@interface LCShortcutBridgeDirectRunner : NSObject
+ (void)executeRequest:(NSDictionary *)request
          responsesDir:(NSString *)responsesDir
             requestId:(NSString *)requestId
            completion:(void (^)(BOOL handled))completion;
@end

@interface LCBridgeLNAppContext : NSObject
- (void)performAction:(id)action
              options:(id)options
    reportingProgress:(NSProgress *)progress
             delegate:(nullable id)delegate
           auditToken:(audit_token_t *)auditToken
    completionHandler:(LCBridgePerformCompletion)completion;
@end

NS_ASSUME_NONNULL_END
