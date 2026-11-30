#import <Foundation/Foundation.h>
#import "../TweakLoader/ShortcutBridgeTransport.h"

static int passed, failed;
static void expect(BOOL value, NSString *label) {
    if (value) passed++;
    else { failed++; fprintf(stderr, "FAIL: %s\n", label.UTF8String); }
}

static NSDictionary *identity(void) {
    return @{@"bundleIdentifier": @"com.example.demo", @"bundleFolderName": @"Demo.app",
             @"appScope": @"shared", @"containerPath": @"/tmp/lc-data/account-A"};
}

static NSMutableDictionary *request(NSString *requestID) {
    NSMutableDictionary *value = [identity() mutableCopy];
    value[@"requestId"] = requestID;
    value[@"appId"] = @"shared:Demo.app";
    value[@"expiresAt"] = @([NSDate.date timeIntervalSince1970] + 60);
    return value;
}

static NSURL *writeRequest(NSURL *directory, NSDictionary *value) {
    NSURL *url = [directory URLByAppendingPathComponent:[value[@"requestId"] stringByAppendingPathExtension:@"json"]];
    [[NSJSONSerialization dataWithJSONObject:value options:0 error:nil] writeToURL:url atomically:YES];
    return url;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 3 && strcmp(argv[1], "--claim") == 0) {
            return LCShortcutBridgeClaimRequest([NSURL fileURLWithPath:@(argv[2])], identity(), NSDate.date) ? 0 : 2;
        }
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *launchURL = [NSURL URLWithString:@"livecontainer://livecontainer-launch?bundle-name=Demo.app&bundle-scope=shared&container-folder-name=account-A&open-url=YWJjKys%3D&jit=true"];
        NSURL *forwarded = LCShortcutBridgeForwardURL(launchURL, @"livecontainer2");
        expect([forwarded.scheme isEqualToString:@"livecontainer2"], @"forward to running host scheme");
        expect([forwarded.query isEqualToString:launchURL.query], @"forwarding preserves scope, container, encoded callback and launch options");
        NSURL *documents = [NSURL fileURLWithPath:@"/tmp/private/Documents"];
        NSURL *sharedRoot = [NSURL fileURLWithPath:@"/tmp/shared/LiveContainer"];
        NSArray<NSURL *> *shared = LCShortcutBridgeAppURLs(documents, sharedRoot, @"Demo.app", @"shared");
        expect(shared.count == 1 && [shared.firstObject.path isEqualToString:@"/tmp/shared/LiveContainer/Applications/Demo.app"], @"explicit shared scope never picks private same-name app");
        NSArray<NSURL *> *local = LCShortcutBridgeAppURLs(documents, sharedRoot, @"Demo.app", @"private");
        expect(local.count == 1 && [local.firstObject.path isEqualToString:@"/tmp/private/Documents/Applications/Demo.app"], @"explicit private scope never falls back to shared app");
        expect(LCShortcutBridgeAppURLs(documents, sharedRoot, @"Demo.app", nil).count == 2, @"legacy launch retains private then shared lookup");
        expect(LCShortcutBridgeAppURLs(documents, sharedRoot, @"Demo.app", @"invalid").count == 0, @"unknown explicit scope fails closed");
        expect(LCShortcutBridgeAppURLs(documents, sharedRoot, @"../..", nil).count == 0, @"path traversal rejected even without scope");
        expect(LCShortcutBridgeAppURLs(documents, sharedRoot, @"..", @"shared").count == 0, @"dot-dot folder rejected with scope");
        expect(LCShortcutBridgeAppURLs(documents, sharedRoot, @"Demo.app/x", nil).count == 0, @"nested folder rejected");
        NSURL *directory = [fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        [fm createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableDictionary *value = request(@"A1-B2");
        expect(LCShortcutBridgeRequestMatches(value, identity(), NSDate.date), @"exact app and container accepted");
        value[@"bundleFolderName"] = @"OtherCopy.app";
        expect(!LCShortcutBridgeRequestMatches(value, identity(), NSDate.date), @"same bundle ID in another app copy rejected");
        value = request(@"A1-B2");
        value[@"containerPath"] = @"/tmp/lc-data/account-B";
        expect(!LCShortcutBridgeRequestMatches(value, identity(), NSDate.date), @"same app in another account rejected");
        value = request(@"A1-B2");
        value[@"appScope"] = @"private";
        expect(!LCShortcutBridgeRequestMatches(value, identity(), NSDate.date), @"private app cannot claim shared app request");
        value = request(@"A1-B2");
        value[@"expiresAt"] = @([NSDate.date timeIntervalSince1970] - 1);
        expect(!LCShortcutBridgeRequestMatches(value, identity(), NSDate.date), @"expired request rejected");
        value = request(@"A1-B2");
        [value removeObjectForKey:@"containerPath"];
        expect(!LCShortcutBridgeRequestMatches(value, identity(), NSDate.date), @"missing target identity fails closed");

        NSURL *url = writeRequest(directory, request(@"A1-B2"));
        NSURL *callback = [NSURL URLWithString:@"livecontainer-shortcut://execute?requestId=A1-B2"];
        expect([LCShortcutBridgeRequestForURL(callback, directory, identity(), NSDate.date)[@"requestId"] isEqualToString:@"A1-B2"], @"callback is consumed only by its current app and account");
        for (NSDictionary *change in @[
            @{@"bundleFolderName": @"OtherCopy.app"},
            @{@"containerPath": @"/tmp/lc-data/account-B"},
            @{@"appScope": @"private"}
        ]) {
            NSMutableDictionary *other = [identity() mutableCopy];
            [other addEntriesFromDictionary:change];
            NSDictionary *pending = LCShortcutBridgeRequestForURL(callback, directory, other, NSDate.date);
            expect(pending == nil, @"another app copy, account or scope cannot consume callback");
            // This is the routing boundary used by GuestHooks: rejected callbacks
            // continue through the existing launch route with the whole query.
            NSURL *next = pending ? nil : LCShortcutBridgeForwardURL(launchURL, @"livecontainer2");
            expect([next.query isEqualToString:launchURL.query], @"non-current target continues launch forwarding with original query");
        }
        NSURL *unsafe = [NSURL URLWithString:@"livecontainer-shortcut://execute?requestId=..%2FA1-B2"];
        expect(LCShortcutBridgeRequestForURL(unsafe, directory, identity(), NSDate.date) == nil, @"callback request ID cannot traverse outside request directory");
        NSMutableDictionary *external = [identity() mutableCopy];
        external[@"containerPath"] = @"/tmp/external/custom-storage-name";
        NSMutableDictionary *externalRequest = request(@"C3-D4");
        externalRequest[@"containerPath"] = external[@"containerPath"];
        externalRequest[@"containerName"] = @"account-C";
        writeRequest(directory, externalRequest);
        expect(LCShortcutBridgeRequestForURL([NSURL URLWithString:@"livecontainer-shortcut://execute?requestId=C3-D4"], directory, external, NSDate.date) != nil, @"external container matched by actual path even when folder name differs from container ID");
        NSMutableArray<NSTask *> *tasks = [NSMutableArray array];
        for (int i = 0; i < 12; i++) {
            NSTask *task = [NSTask new];
            task.executableURL = [NSURL fileURLWithPath:@(argv[0])];
            task.arguments = @[@"--claim", url.path];
            [task launchAndReturnError:nil];
            [tasks addObject:task];
        }
        int winners = 0;
        for (NSTask *task in tasks) { [task waitUntilExit]; winners += task.terminationStatus == 0; }
        expect(winners == 1, [NSString stringWithFormat:@"one of 12 consumer processes wins, got %d", winners]);
        expect(!LCShortcutBridgeClaimRequest(url, identity(), NSDate.date), @"foreground fallback cannot replay already claimed work");
        [fm removeItemAtURL:url error:nil];
        expect(!LCShortcutBridgeClaimRequest(url, identity(), NSDate.date), @"cancelled request cannot be claimed by late notification");
        writeRequest(directory, request(@"A1-B2"));
        expect(!LCShortcutBridgeClaimRequest(url, identity(), NSDate.date), @"claim tombstone survives caller cleanup");

        [fm removeItemAtURL:directory error:nil];
        printf("ShortcutBridgeTransportTests: %d passed, %d failed\n", passed, failed);
        return failed ? 1 : 0;
    }
}
