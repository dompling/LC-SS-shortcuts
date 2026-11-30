#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <unistd.h>

NS_ASSUME_NONNULL_BEGIN

static const long long LCShortcutBridgeMaxPayloadBytes = 32LL * 1024 * 1024;

static inline BOOL LCShortcutBridgeSafeRequestIdentifier(NSString * _Nullable requestID) {
    if (requestID.length == 0 || requestID.length > 128) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF-_"];
    return [requestID rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

static inline NSURL * _Nullable LCShortcutBridgeForwardURL(NSURL *url, NSString *scheme) {
    NSURLComponents *source = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    source.scheme = scheme;
    return source.URL;
}

static inline NSArray<NSURL *> *LCShortcutBridgeAppURLs(NSURL * _Nullable documents, NSURL *sharedRoot, NSString *folder, NSString * _Nullable scope) {
    if (scope && (![scope isEqualToString:@"private"] && ![scope isEqualToString:@"shared"])) return @[];
    // Reason: the folder comes from a URL query item. Validate it even when no
    // scope was supplied, otherwise "../.." escapes Applications/.
    if (folder.length == 0 || ![folder.lastPathComponent isEqualToString:folder] || [folder isEqualToString:@".."] || [folder isEqualToString:@"."]) return @[];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    if (documents && ![scope isEqualToString:@"shared"]) [urls addObject:[[documents URLByAppendingPathComponent:@"Applications"] URLByAppendingPathComponent:folder]];
    if (![scope isEqualToString:@"private"]) [urls addObject:[[sharedRoot URLByAppendingPathComponent:@"Applications"] URLByAppendingPathComponent:folder]];
    return urls;
}

// Foundation-only request boundary shared by notification scanning and URL execution.
static inline BOOL LCShortcutBridgeRequestMatches(NSDictionary *request, NSDictionary *identity, NSDate *now) {
    for (NSString *key in @[@"bundleIdentifier", @"bundleFolderName", @"appScope", @"containerPath"]) {
        if (![request[key] isKindOfClass:NSString.class] || [request[key] length] == 0 ||
            ![identity[key] isKindOfClass:NSString.class] || [identity[key] length] == 0) return NO;
        NSString *target = request[key];
        NSString *current = identity[key];
        if ([key isEqualToString:@"containerPath"]) {
            target = target.stringByStandardizingPath.stringByResolvingSymlinksInPath;
            current = current.stringByStandardizingPath.stringByResolvingSymlinksInPath;
        }
        if (![target isEqualToString:current]) return NO;
    }
    NSString *expectedAppID = [identity[@"appScope"] isEqual:@"builtin"] ? @"builtin:SideStore"
        : [NSString stringWithFormat:@"%@:%@", identity[@"appScope"], identity[@"bundleFolderName"]];
    return [request[@"appId"] isEqual:expectedAppID] && [request[@"expiresAt"] isKindOfClass:NSNumber.class]
        && [request[@"expiresAt"] doubleValue] > now.timeIntervalSince1970;
}

static inline NSDictionary * _Nullable LCShortcutBridgePendingRequest(NSURL *requestURL, NSDictionary *identity, NSDate *now) {
    NSString *requestID = requestURL.lastPathComponent.stringByDeletingPathExtension;
    if (!LCShortcutBridgeSafeRequestIdentifier(requestID)) return nil;
    struct stat info;
    if (lstat(requestURL.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode)) return nil;
    if (info.st_size <= 0 || info.st_size > LCShortcutBridgeMaxPayloadBytes) return nil;
    NSData *data = [NSData dataWithContentsOfURL:requestURL];
    NSDictionary *request = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [request isKindOfClass:NSDictionary.class] && [request[@"requestId"] isEqual:requestID]
        && LCShortcutBridgeRequestMatches(request, identity, now) ? request : nil;
}

// A syntactically valid callback belongs to this process only when its pending
// request names this exact app copy, scope and data container.
static inline NSDictionary * _Nullable LCShortcutBridgeRequestForURL(NSURL * _Nullable url, NSURL *requestsDirectory, NSDictionary *identity, NSDate *now) {
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    if (!([scheme isEqualToString:@"livecontainer-shortcut"] && [host isEqualToString:@"execute"]) &&
        !([scheme isEqualToString:@"sidestore"] && [host isEqualToString:@"shortcut-bridge"])) return nil;
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
        if (![item.name isEqualToString:@"requestId"] || !LCShortcutBridgeSafeRequestIdentifier(item.value)) continue;
        NSURL *requestURL = [requestsDirectory URLByAppendingPathComponent:[item.value stringByAppendingPathExtension:@"json"]];
        return LCShortcutBridgePendingRequest(requestURL, identity, now);
    }
    return nil;
}

static inline NSDictionary * _Nullable LCShortcutBridgeClaimRequest(NSURL *requestURL, NSDictionary *identity, NSDate *now) {
    if (!LCShortcutBridgePendingRequest(requestURL, identity, now)) return nil;
    NSURL *claimURL = [[requestURL URLByDeletingPathExtension] URLByAppendingPathExtension:@"claim"];
    // link is atomic across processes. Retain the claim until expiry even after a
    // crash or caller cleanup: an interrupted action may already have side effects.
    if (link(requestURL.fileSystemRepresentation, claimURL.fileSystemRepresentation) != 0) return nil;
    if (access(requestURL.fileSystemRepresentation, F_OK) != 0) return nil;
    return LCShortcutBridgePendingRequest(claimURL, identity, now);
}

NS_ASSUME_NONNULL_END
