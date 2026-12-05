#import "System/tpK-system-account-switcher.h"
#import "Core/tpK-core-manager.h"
#import "Core/tpK-health.h"
#import "Core/tpK-json.h"
#import "Core/tpK-safe-guard.h"
#import <Security/Security.h>
#import <objc/runtime.h>

NSNotificationName const TPKAccountsDidChangeNotification = @"TPKAccountsDidChangeNotification";

static NSString *const kTPKAccountsService = @"TwitchPlusK.Accounts";
static NSString *const kTPKOwnServicePrefix = @"TwitchPlusK.";
static NSString *const kTPKPendingSwitchKey = @"tpk_accounts_pending_switch";
static NSString *const kTPKPendingNewAccount = @"new";
// Twitch tokens are 30 characters; anything much shorter could match by accident.
static const NSUInteger kTPKMinTokenLength = 20;

@interface TPKAccountSwitcherState : NSObject
@property (nonatomic, copy, nullable) NSString *currentID;
@property (nonatomic, copy, nullable) NSString *currentToken;
@property (nonatomic, copy, nullable) NSString *identityRequestToken;
// Every token seen for an account: Twitch renews its token and can use more than one at a time.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *knownTokens;
@property (nonatomic, assign) BOOL snapshotScheduled;
@property (nonatomic, assign) NSUInteger identityAttempts;
@property (nonatomic, copy, nullable) NSString *problem;
@end

@implementation TPKAccountSwitcherState
@end

static TPKAccountSwitcherState *tpk_acState(void) {
    static TPKAccountSwitcherState *state;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ state = [TPKAccountSwitcherState new]; });
    return state;
}

static BOOL tpk_acTokenIsCurrent(NSString *token) {
    @synchronized (tpk_acState()) {
        NSString *current = tpk_acState().currentID;
        return token.length && current.length && [tpk_acState().knownTokens[token] isEqualToString:current];
    }
}

static void tpk_acRememberToken(NSString *token, NSString *accountID) {
    if (!token.length || !accountID.length) return;
    @synchronized (tpk_acState()) {
        if (!tpk_acState().knownTokens) tpk_acState().knownTokens = [NSMutableDictionary dictionary];
        tpk_acState().knownTokens[token] = accountID;
    }
}

static dispatch_queue_t tpk_acQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("tpk.accounts", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static void tpk_acPostChange(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:TPKAccountsDidChangeNotification object:nil];
    });
}

// What is wrong right now, shown on the Accounts page instead of "reading…".
static void tpk_acSetProblem(NSString *_Nullable problem, TPKHealthStatus status) {
    @synchronized (tpk_acState()) { tpk_acState().problem = problem; }
    if (problem) TPKHealthReport(TPKHealthAccounts, status, problem);
    tpk_acPostChange();
}

NSString *TPKAccountProblem(void) {
    @synchronized (tpk_acState()) { return tpk_acState().problem; }
}

// Twitch's own login: the "token" internet password for twitch.tv. Its requests can also carry other
// tokens that don't name an account, so this is the reliable source for "who is logged in".
static NSString *tpk_acKeychainToken(void) {
    static NSString *cached;
    static CFAbsoluteTime cachedAt;
    @synchronized (tpk_acState()) {
        if (cached && CFAbsoluteTimeGetCurrent() - cachedAt < 2.0) return cached;
    }
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassInternetPassword,
                            (__bridge id)kSecAttrServer: @"twitch.tv",
                            (__bridge id)kSecAttrAccount: @"token",
                            (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
                            (__bridge id)kSecReturnData: @YES};
    CFTypeRef result = NULL;
    NSString *token = nil;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) == errSecSuccess && result) {
        NSString *text = [[NSString alloc] initWithData:CFBridgingRelease(result) encoding:NSUTF8StringEncoding];
        // Twitch user tokens are 30 lowercase letters and digits; take that out of whatever wraps it.
        NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"[a-z0-9]{30}" options:0 error:NULL];
        NSTextCheckingResult *match = text ? [pattern firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] : nil;
        if (match) token = [text substringWithRange:match.range];
    }
    @synchronized (tpk_acState()) {
        cached = token;
        cachedAt = CFAbsoluteTimeGetCurrent();
    }
    return token;
}

static NSString *tpk_acBareToken(void) {
    NSString *fromKeychain = tpk_acKeychainToken();
    if (fromKeychain) return fromKeychain;
    NSString *token = [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot][@"Authorization"];
    for (NSString *prefix in @[@"Bearer ", @"OAuth "]) {
        if ([token hasPrefix:prefix]) token = [token substringFromIndex:prefix.length];
    }
    return token.length >= kTPKMinTokenLength ? token : nil;
}

// ── Keychain ────────────────────────────────────────────────

// The attributes that are needed to put an entry back exactly as it was.
static NSArray *tpk_acKeptAttributes(void) {
    return @[(__bridge id)kSecClass, (__bridge id)kSecAttrService, (__bridge id)kSecAttrServer,
             (__bridge id)kSecAttrAccount, (__bridge id)kSecAttrProtocol, (__bridge id)kSecAttrPort,
             (__bridge id)kSecAttrPath, (__bridge id)kSecAttrAuthenticationType,
             (__bridge id)kSecAttrSecurityDomain, (__bridge id)kSecAttrAccessGroup,
             (__bridge id)kSecAttrAccessible, (__bridge id)kSecAttrLabel, (__bridge id)kSecAttrGeneric,
             (__bridge id)kSecAttrDescription, (__bridge id)kSecAttrComment,
             (__bridge id)kSecAttrSynchronizable];
}

static NSString *const kTPKInternetGroupPrefix = @"internet:";

// Entries are grouped the way they are found and replaced: by service for generic passwords,
// by server for internet passwords (Twitch keeps its login as an internet password for twitch.tv).
static NSString *tpk_acGroupKey(NSDictionary *item) {
    if ([item[(__bridge id)kSecClass] isEqual:(__bridge id)kSecClassInternetPassword]) {
        NSString *server = TPKJSONString(item[(__bridge id)kSecAttrServer]);
        return server.length ? [kTPKInternetGroupPrefix stringByAppendingString:server.lowercaseString] : nil;
    }
    NSString *service = TPKJSONString(item[(__bridge id)kSecAttrService]);
    return service.length ? service : nil;
}

static NSArray<NSDictionary *> *tpk_acItemsOfClass(CFStringRef itemClass) {
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)itemClass,
                            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
                            (__bridge id)kSecReturnAttributes: @YES,
                            (__bridge id)kSecReturnPersistentRef: @YES,
                            (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny};
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess || !result) return @[];
    NSArray *found = CFBridgingRelease(result);
    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *attrs in found) {
        if (![attrs isKindOfClass:NSDictionary.class]) continue;
        NSString *service = TPKJSONString(attrs[(__bridge id)kSecAttrService]);
        if ([service hasPrefix:kTPKOwnServicePrefix]) continue;
        id ref = attrs[(__bridge id)kSecValuePersistentRef];
        if (!ref) continue;
        CFTypeRef data = NULL;
        NSDictionary *dataQuery = @{(__bridge id)kSecValuePersistentRef: ref, (__bridge id)kSecReturnData: @YES};
        if (SecItemCopyMatching((__bridge CFDictionaryRef)dataQuery, &data) != errSecSuccess || !data) continue;
        NSMutableDictionary *item = [NSMutableDictionary dictionary];
        for (id key in tpk_acKeptAttributes()) {
            if (attrs[key]) item[key] = attrs[key];
        }
        item[(__bridge id)kSecClass] = (__bridge id)itemClass;
        item[(__bridge id)kSecValueData] = CFBridgingRelease(data);
        [items addObject:item];
    }
    return items;
}

// Every password entry visible to the app (except TwitchPlusK's own), with its data.
static NSArray<NSDictionary *> *tpk_acAppItems(void) {
    return [tpk_acItemsOfClass(kSecClassGenericPassword)
            arrayByAddingObjectsFromArray:tpk_acItemsOfClass(kSecClassInternetPassword)];
}

// Sideloaded apps signed by the same team share one keychain, so entries of other apps are
// visible here. Only entries that clearly belong to Twitch may ever be saved or replaced.
static BOOL tpk_acIsTwitchGroup(NSString *group) {
    NSString *lower = group.lowercaseString;
    if ([lower hasPrefix:kTPKInternetGroupPrefix]) {
        NSString *server = [lower substringFromIndex:kTPKInternetGroupPrefix.length];
        return [server isEqualToString:@"twitch.tv"] || [server hasSuffix:@".twitch.tv"];
    }
    NSString *bundle = (NSBundle.mainBundle.bundleIdentifier ?: @"tv.twitch").lowercaseString;
    return [lower isEqualToString:bundle] || [lower hasPrefix:[bundle stringByAppendingString:@"."]] ||
           [lower isEqualToString:@"twitch"] || [lower isEqualToString:@"twitchkeychain"];
}

NSSet<NSString *> *TPKAccountLoginServices(NSArray<NSDictionary *> *items, NSString *token) {
    NSMutableSet *groups = [NSMutableSet set];
    NSData *plain = [token dataUsingEncoding:NSUTF8StringEncoding];
    if (token.length < kTPKMinTokenLength || !plain) return groups;
    // Some stores keep the value base64-encoded inside JSON.
    NSString *base64 = [plain base64EncodedStringWithOptions:0];
    NSData *encoded = [[base64 substringToIndex:base64.length - base64.length % 4]
                       dataUsingEncoding:NSUTF8StringEncoding];
    // Twitch's own keychain wrapper names its entries after these keys.
    NSSet *loginKeys = [NSSet setWithObjects:@"token", @"refresh_token", @"user_identifier", nil];
    for (NSDictionary *item in items) {
        NSData *data = TPKJSONAs(item[(__bridge id)kSecValueData], NSData.class);
        NSString *group = tpk_acGroupKey(item);
        NSString *account = TPKJSONString(item[(__bridge id)kSecAttrAccount]);
        if (!group.length || !tpk_acIsTwitchGroup(group)) continue;
        if ([loginKeys containsObject:account]) {
            [groups addObject:group];
            continue;
        }
        if (!data.length) continue;
        for (NSData *needle in @[plain, encoded]) {
            if (needle.length &&
                [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)].location != NSNotFound) {
                [groups addObject:group];
                break;
            }
        }
    }
    return groups;
}

static NSArray<NSDictionary *> *tpk_acItemsInServices(NSArray<NSDictionary *> *items, NSSet<NSString *> *groups) {
    NSMutableArray *kept = [NSMutableArray array];
    for (NSDictionary *item in items) {
        NSString *group = tpk_acGroupKey(item);
        if (group && [groups containsObject:group]) [kept addObject:item];
    }
    return kept;
}

static void tpk_acDeleteServices(NSSet<NSString *> *groups) {
    for (NSString *group in groups) {
        if (!tpk_acIsTwitchGroup(group)) continue;  // never touch another app's entries
        NSDictionary *query;
        if ([group hasPrefix:kTPKInternetGroupPrefix]) {
            query = @{(__bridge id)kSecClass: (__bridge id)kSecClassInternetPassword,
                      (__bridge id)kSecAttrServer: [group substringFromIndex:kTPKInternetGroupPrefix.length],
                      (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny};
        } else {
            query = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                      (__bridge id)kSecAttrService: group,
                      (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny};
        }
        SecItemDelete((__bridge CFDictionaryRef)query);
    }
}

static BOOL tpk_acAddItems(NSArray<NSDictionary *> *items) {
    BOOL allAdded = YES;
    for (NSDictionary *item in items) {
        NSString *group = tpk_acGroupKey(item);
        if (!group || !tpk_acIsTwitchGroup(group)) continue;
        NSMutableDictionary *add = [item mutableCopy];
        if (!add[(__bridge id)kSecClass]) add[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
        OSStatus status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        if (status == errSecMissingEntitlement || status == errSecParam) {
            // A re-signed app can have a different access group; let iOS pick the default one.
            [add removeObjectForKey:(__bridge id)kSecAttrAccessGroup];
            status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        }
        if (status != errSecSuccess && status != errSecDuplicateItem) allAdded = NO;
    }
    return allAdded;
}

// ── Saved accounts ──────────────────────────────────────────

NSData *TPKAccountArchive(NSDictionary *record) {
    return [NSKeyedArchiver archivedDataWithRootObject:record requiringSecureCoding:YES error:NULL];
}

NSDictionary *TPKAccountUnarchive(NSData *data) {
    if (!data.length) return nil;
    NSSet *classes = [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSString.class,
                      NSData.class, NSNumber.class, NSDate.class, nil];
    id record = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:NULL];
    return [record isKindOfClass:NSDictionary.class] ? record : nil;
}

static NSDictionary *tpk_acSavedQuery(NSString *_Nullable accountID) {
    NSMutableDictionary *query = [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                                    (__bridge id)kSecAttrService: kTPKAccountsService} mutableCopy];
    if (accountID) query[(__bridge id)kSecAttrAccount] = accountID;
    return query;
}

static NSDictionary *tpk_acLoadRecord(NSString *accountID) {
    NSMutableDictionary *query = [tpk_acSavedQuery(accountID) mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &data) != errSecSuccess || !data) return nil;
    return TPKAccountUnarchive(CFBridgingRelease(data));
}

static NSArray<NSString *> *tpk_acSavedIDs(void) {
    NSMutableDictionary *query = [tpk_acSavedQuery(nil) mutableCopy];
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    query[(__bridge id)kSecReturnAttributes] = @YES;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess || !result) return @[];
    NSMutableArray *ids = [NSMutableArray array];
    for (NSDictionary *attrs in (NSArray *)CFBridgingRelease(result)) {
        NSString *accountID = TPKJSONString(attrs[(__bridge id)kSecAttrAccount]);
        if (accountID.length) [ids addObject:accountID];
    }
    return ids;
}

static BOOL tpk_acSaveRecord(NSDictionary *record) {
    NSString *accountID = record[@"id"];
    NSData *data = TPKAccountArchive(record);
    if (!accountID.length || !data) return NO;
    SecItemDelete((__bridge CFDictionaryRef)tpk_acSavedQuery(accountID));
    NSMutableDictionary *add = [tpk_acSavedQuery(accountID) mutableCopy];
    add[(__bridge id)kSecValueData] = data;
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    return SecItemAdd((__bridge CFDictionaryRef)add, NULL) == errSecSuccess;
}

NSArray<NSDictionary *> *TPKSavedAccounts(void) {
    NSString *current = TPKCurrentAccountID();
    NSMutableArray *accounts = [NSMutableArray array];
    for (NSString *accountID in tpk_acSavedIDs()) {
        NSDictionary *record = tpk_acLoadRecord(accountID);
        if (!record) continue;
        [accounts addObject:@{@"id": accountID,
                              @"login": record[@"login"] ?: @"",
                              @"name": record[@"name"] ?: record[@"login"] ?: accountID,
                              @"avatar": record[@"avatar"] ?: @"",
                              @"savedAt": record[@"savedAt"] ?: [NSDate date],
                              @"notify": @([record[@"notify"] boolValue]),
                              @"current": @([accountID isEqualToString:current])}];
    }
    [accounts sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] caseInsensitiveCompare:b[@"name"]];
    }];
    return accounts;
}

BOOL TPKAccountIsLoggedIn(void) {
    return tpk_acBareToken() != nil;
}

NSString *TPKCurrentAccountID(void) {
    @synchronized (tpk_acState()) { return tpk_acState().currentID; }
}

void TPKForgetAccount(NSString *accountID) {
    if (!accountID.length) return;
    SecItemDelete((__bridge CFDictionaryRef)tpk_acSavedQuery(accountID));
    tpk_acPostChange();
}

static void tpk_acUnlinkOtherAccounts(void);

// ── Saving the current account ──────────────────────────────

static void tpk_acReportCount(NSString *prefix) {
    NSUInteger count = tpk_acSavedIDs().count;
    TPKHealthReport(TPKHealthAccounts, TPKHealthStatusOK,
                    [NSString stringWithFormat:@"%@%lu account(s) saved", prefix ?: @"", (unsigned long)count]);
}

static BOOL tpk_acDataHasToken(NSData *data, NSData *needle) {
    return data.length >= needle.length &&
           [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)].location != NSNotFound;
}

// Where Twitch keeps the login when it isn't in the keychain: setting names and file paths only.
static NSString *tpk_acFindTokenLocations(NSString *token) {
    // Reading the app's files is slow; once per launch is enough.
    static NSString *cached;
    if (cached) return cached;
    NSData *needle = [token dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableArray *found = [NSMutableArray array];
    NSDictionary *defaults = NSUserDefaults.standardUserDefaults.dictionaryRepresentation;
    for (NSString *key in defaults) {
        id value = defaults[key];
        NSData *data = [value isKindOfClass:NSData.class] ? value
            : [value isKindOfClass:NSString.class] ? [value dataUsingEncoding:NSUTF8StringEncoding]
            : [NSPropertyListSerialization dataWithPropertyList:value format:NSPropertyListBinaryFormat_v1_0
                                                       options:0 error:NULL];
        if (tpk_acDataHasToken(data, needle)) [found addObject:[@"setting " stringByAppendingString:key]];
    }
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassInternetPassword,
                            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
                            (__bridge id)kSecReturnAttributes: @YES, (__bridge id)kSecReturnData: @YES};
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) == errSecSuccess && result) {
        for (NSDictionary *item in (NSArray *)CFBridgingRelease(result)) {
            if (tpk_acDataHasToken(TPKJSONAs(item[(__bridge id)kSecValueData], NSData.class), needle)) {
                [found addObject:[@"internet password " stringByAppendingString:
                                  TPKJSONString(item[(__bridge id)kSecAttrServer]) ?: @"?"]];
            }
        }
    }
    NSString *home = NSHomeDirectory();
    NSDirectoryEnumerator *files = [NSFileManager.defaultManager enumeratorAtPath:home];
    NSUInteger checked = 0;
    for (NSString *path in files) {
        if (++checked > 5000 || found.count > 8) break;
        NSDictionary *attrs = files.fileAttributes;
        if (![attrs.fileType isEqualToString:NSFileTypeRegular] || attrs.fileSize > 4 * 1024 * 1024) continue;
        NSData *data = [NSData dataWithContentsOfFile:[home stringByAppendingPathComponent:path]
                                              options:NSDataReadingMappedIfSafe error:NULL];
        if (tpk_acDataHasToken(data, needle)) [found addObject:[@"file " stringByAppendingString:path]];
    }
    cached = found.count ? [found componentsJoinedByString:@"; "] : @"nowhere in the app's own storage";
    return cached;
}

// Saves the logged-in account's login entries under its user ID. Returns NO if they can't be found.
static BOOL tpk_acSnapshotCurrent(NSDictionary *_Nullable identity) {
    NSString *token = tpk_acBareToken();
    NSString *accountID = identity[@"id"] ?: TPKCurrentAccountID();
    if (!token || !accountID.length) return NO;
    @synchronized (tpk_acState()) {
        // Without a fresh lookup, the token in the keychain must already be known to be this account's.
        if (!identity && ![tpk_acState().knownTokens[token] isEqualToString:accountID]) return NO;
        // A token already known to belong to another account must not be saved under this one.
        NSString *owner = tpk_acState().knownTokens[token];
        if (identity && owner.length && ![owner isEqualToString:TPKJSONString(identity[@"id"])]) return NO;
    }
    NSArray *items = tpk_acAppItems();
    NSSet *services = TPKAccountLoginServices(items, token);
    if (!services.count) {
        tpk_acSetProblem([NSString stringWithFormat:
            @"Twitch's login isn't in the keychain (%lu shared entries checked, none of them Twitch's), "
            @"so accounts can't be saved yet. Login found in: %@",
            (unsigned long)items.count, tpk_acFindTokenLocations(token)], TPKHealthStatusWarning);
        return NO;
    }
    NSDictionary *previous = tpk_acLoadRecord(accountID) ?: @{};
    NSMutableDictionary *record = [previous mutableCopy];
    record[@"id"] = accountID;
    if (identity[@"login"]) record[@"login"] = identity[@"login"];
    if (identity[@"display_name"]) record[@"name"] = identity[@"display_name"];
    if (identity[@"profile_image_url"]) record[@"avatar"] = identity[@"profile_image_url"];
    record[@"items"] = tpk_acItemsInServices(items, services);
    record[@"savedAt"] = [NSDate date];
    // Kept so this account's notifications can be turned off on this iPad while another one is in use.
    record[@"authToken"] = token;
    [record removeObjectForKey:@"loginRejected"];  // a fresh login from Twitch itself
    NSString *clientID = [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot][@"Client-ID"];
    if (clientID.length) record[@"clientID"] = clientID;
    if (!tpk_acSaveRecord(record)) {
        tpk_acSetProblem(@"couldn't save the account to the keychain", TPKHealthStatusFailed);
        return NO;
    }
    @synchronized (tpk_acState()) {
        tpk_acState().currentID = accountID;
        tpk_acState().currentToken = token;
        if (!tpk_acState().knownTokens) tpk_acState().knownTokens = [NSMutableDictionary dictionary];
        tpk_acState().knownTokens[token] = accountID;
        tpk_acState().problem = nil;
    }
    return YES;
}

// The last switch's outcome, kept at the front of the Accounts line for this launch.
static NSString *s_acSwitchLine;
static BOOL s_acSwitchFailed;

static void tpk_acCheckPendingSwitch(NSDictionary *identity) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *pending = [defaults stringForKey:kTPKPendingSwitchKey];
    if (!pending.length) return;
    [defaults removeObjectForKey:kTPKPendingSwitchKey];
    NSString *name = identity[@"display_name"] ?: identity[@"login"] ?: @"?";
    if ([pending isEqualToString:kTPKPendingNewAccount] || [pending isEqualToString:identity[@"id"]]) {
        s_acSwitchLine = [NSString stringWithFormat:@"switched to %@", name];
        tpk_acReportCount([s_acSwitchLine stringByAppendingString:@" · "]);
    } else {
        NSDictionary *wanted = tpk_acLoadRecord(pending);
        s_acSwitchLine = [NSString stringWithFormat:@"switch to %@ didn't take: Twitch opened as %@",
                          wanted[@"name"] ?: pending, name];
        s_acSwitchFailed = YES;
        TPKHealthReport(TPKHealthAccounts, TPKHealthStatusFailed, s_acSwitchLine);
    }
}

static void tpk_acResolveIdentity(NSString *token);
static NSDictionary *tpk_acCheckSavedLogin(NSDictionary *record);
static void tpk_acNoteNotifyResult(NSString *line, BOOL problem);

// Once per launch: does each other saved login still open the account it is saved under?
static void tpk_acCheckOtherLoginsOnce(void) {
    static BOOL done;
    if (done) return;
    done = YES;
    NSString *current = TPKCurrentAccountID();
    NSArray *ids = tpk_acSavedIDs();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (NSString *accountID in ids) {
            if ([accountID isEqualToString:current]) continue;
            NSDictionary *record = tpk_acLoadRecord(accountID);
            NSDictionary *check = record ? tpk_acCheckSavedLogin(record) : nil;
            if (![check[@"works"] isEqual:@NO]) continue;
            NSString *name = record[@"name"] ?: accountID;
            NSString *line = check[@"owner"]
                ? [NSString stringWithFormat:@"saved login for %@ is really %@'s: log in to %@ again", name, check[@"owner"], name]
                : [NSString stringWithFormat:@"saved login for %@ no longer works: log in to it again", name];
            dispatch_async(tpk_acQueue(), ^{ tpk_acNoteNotifyResult(line, YES); });
        }
    });
}

// GQL is what the app itself uses with this token, so it is tried first; Helix is the fallback.
static NSURLRequest *tpk_acIdentityRequest(NSString *token, NSString *clientID, BOOL helix) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:
        helix ? @"https://api.twitch.tv/helix/users" : @"https://gql.twitch.tv/gql"]];
    request.timeoutInterval = 10.0;
    [request setValue:clientID forHTTPHeaderField:@"Client-ID"];
    [request setValue:[(helix ? @"Bearer " : @"OAuth ") stringByAppendingString:token]
   forHTTPHeaderField:@"Authorization"];
    if (!helix) {
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{
            @"query": @"query { currentUser { id login displayName profileImageURL(width: 70) } }"}
                                                           options:0 error:NULL];
    }
    return request;
}

// Both answers in Helix's shape: id, login, display_name, profile_image_url.
static NSDictionary *tpk_acIdentityFromResponse(NSData *data, BOOL helix) {
    NSDictionary *json = data ? TPKJSONAs([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL],
                                          NSDictionary.class) : nil;
    if (helix) return TPKJSONAs([TPKJSONAs(json[@"data"], NSArray.class) firstObject], NSDictionary.class);
    NSDictionary *user = TPKJSONAs(TPKJSONAs(json[@"data"], NSDictionary.class)[@"currentUser"], NSDictionary.class);
    if (!TPKJSONString(user[@"id"]).length) return nil;
    return @{@"id": TPKJSONString(user[@"id"]), @"login": TPKJSONString(user[@"login"]) ?: @"",
             @"display_name": TPKJSONString(user[@"displayName"]) ?: TPKJSONString(user[@"login"]) ?: @"",
             @"profile_image_url": TPKJSONString(user[@"profileImageURL"]) ?: @""};
}

static void tpk_acIdentityFailed(NSString *token, NSString *why) {
    NSUInteger attempt;
    @synchronized (tpk_acState()) {
        tpk_acState().identityRequestToken = nil;
        attempt = ++tpk_acState().identityAttempts;
    }
    tpk_acSetProblem([NSString stringWithFormat:@"couldn't ask Twitch which account is logged in (%@), try %lu",
                      why, (unsigned long)attempt], TPKHealthStatusWarning);
    if (attempt >= 6) return;
    NSTimeInterval delay = MIN(60.0, 5.0 * attempt);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), tpk_acQueue(), ^{
        if ([token isEqualToString:tpk_acBareToken()]) tpk_acResolveIdentity(token);
    });
}

static void tpk_acIdentityResolved(NSString *token, NSDictionary *user) {
    tpk_acRememberToken(token, TPKJSONString(user[@"id"]));
    @synchronized (tpk_acState()) {
        tpk_acState().identityAttempts = 0;
        tpk_acState().identityRequestToken = nil;
    }
    // The token in use may have changed while asking. Save only when it belongs to this account;
    // if it hasn't been looked up yet, look it up first.
    NSString *live = tpk_acBareToken();
    if (live && ![live isEqualToString:token]) {
        NSString *owner;
        @synchronized (tpk_acState()) { owner = tpk_acState().knownTokens[live]; }
        if (!owner) { tpk_acResolveIdentity(live); return; }
        if (![owner isEqualToString:TPKJSONString(user[@"id"])]) return;
    }
    TPKGuardRun(TPKGuardFeatureAccounts, @"save account", ^{
        if (!tpk_acSnapshotCurrent(user)) return;
        if ([NSUserDefaults.standardUserDefaults stringForKey:kTPKPendingSwitchKey]) {
            tpk_acCheckPendingSwitch(user);
        } else {
            tpk_acReportCount(nil);
        }
        tpk_acUnlinkOtherAccounts();
        tpk_acCheckOtherLoginsOnce();
        tpk_acPostChange();
    });
}

static void tpk_acAskIdentity(NSString *token, NSString *clientID, BOOL helix) {
    [[NSURLSession.sharedSession dataTaskWithRequest:tpk_acIdentityRequest(token, clientID, helix)
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSDictionary *user = tpk_acIdentityFromResponse(data, helix);
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_async(tpk_acQueue(), ^{
            if (TPKJSONString(user[@"id"]).length) {
                tpk_acIdentityResolved(token, user);
            } else if (!helix) {
                tpk_acAskIdentity(token, clientID, YES);
            } else {
                tpk_acIdentityFailed(token, error ? error.localizedDescription
                                                  : [NSString stringWithFormat:@"HTTP %ld", (long)status]);
            }
        });
    }] resume];
}

// Asks Twitch who the token belongs to, then saves that account.
static void tpk_acResolveIdentity(NSString *token) {
    NSDictionary<NSString *, NSString *> *credentials = [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot];
    if (!credentials[@"Client-ID"].length) return;
    @synchronized (tpk_acState()) {
        if ([tpk_acState().identityRequestToken isEqualToString:token]) return;
        tpk_acState().identityRequestToken = token;
    }
    tpk_acAskIdentity(token, credentials[@"Client-ID"], NO);
}

static void tpk_acCredentialsChanged(void) {
    @synchronized (tpk_acState()) {
        if (tpk_acState().snapshotScheduled) return;
        tpk_acState().snapshotScheduled = YES;
    }
    // Twitch sends several requests at launch; wait for them to settle.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), tpk_acQueue(), ^{
        @synchronized (tpk_acState()) { tpk_acState().snapshotScheduled = NO; }
        NSString *token = tpk_acBareToken();
        if (!token) return;
        BOOL known;
        @synchronized (tpk_acState()) {
            known = tpk_acState().currentID &&
                ([token isEqualToString:tpk_acState().currentToken] || tpk_acTokenIsCurrent(token));
        }
        if (known) {
            TPKGuardRun(TPKGuardFeatureAccounts, @"refresh account", ^{ tpk_acSnapshotCurrent(nil); });
        } else {
            tpk_acResolveIdentity(token);
        }
    });
}

// ── Notifications ───────────────────────────────────────────
// Twitch links this iPad's notification ID to every account that logs in, and only unlinks it on
// Log out, which a switch skips. So after a switch the other saved accounts are unlinked here,
// with their own saved login, using the same request Twitch's Log out sends.

static NSString *const kTPKPushDeviceTokenKey = @"tpk_accounts_push_device_token";
static NSString *const kTPKPushTokenSourceKey = @"tpk_accounts_push_token_source";
static NSString *const kTPKPushIOSTokenKey = @"tpk_accounts_push_ios_token";
// Twitch re-registers the iPad for notifications when this is missing.
static NSString *const kTPKTwitchPushRegisteredKey = @"twitchPushNotificationDeviceTokenLastUpdated_14.3";
// Twitch's own requests (same text and hash as in the app), sent with the other account's saved login.
static NSString *const kTPKDeleteDeviceTokenHash = @"76f4f790e2ac3d57f4dea6558a0e1041b9c6f8cb0802dc477705f5090d2c0266";
static NSString *const kTPKDeleteDeviceTokenQuery =
    @"mutation deleteDeviceTokenForCurrentUser($tokenInput: DeleteDeviceTokenInput!) "
    @"{ deleteDeviceToken(input: $tokenInput) { __typename deviceToken } }";
static NSString *const kTPKAddDeviceTokenHash = @"8dcf19b78d87879bd1a984cd5501b89ecb7383bc5a2af225cc3e9601d4b3136a";
static NSString *const kTPKAddDeviceTokenQuery =
    @"mutation addDeviceTokenForCurrentUser($tokenInput: AddDeviceTokenInput!) "
    @"{ addDeviceToken(input: $tokenInput) { __typename deviceToken } }";
// Twitch's own registration input (app build, device ID, …), reused to register another account.
static NSString *const kTPKPushTemplateKey = @"tpk_accounts_push_template";

// Turns this iPad's notifications for a saved account on (link) or off.
// Every notification result of this launch, shown together in one Health line.
static void tpk_acNoteNotifyResult(NSString *line, BOOL problem) {
    static NSMutableArray<NSString *> *lines;
    static BOOL anyProblem;
    if (!lines) lines = [NSMutableArray array];
    [lines addObject:line];
    anyProblem = anyProblem || problem;
    TPKHealthReport(TPKHealthAccounts,
        s_acSwitchFailed ? TPKHealthStatusFailed : anyProblem ? TPKHealthStatusWarning : TPKHealthStatusOK,
        [NSString stringWithFormat:@"%@%lu account(s) saved · %@",
         s_acSwitchLine ? [s_acSwitchLine stringByAppendingString:@" · "] : @"",
         (unsigned long)tpk_acSavedIDs().count, [lines componentsJoinedByString:@" · "]]);
}

// marker: what is stored once it worked, so the same request isn't sent again on every launch.
static void tpk_acSetLinked(NSDictionary *record, NSString *deviceToken, BOOL link, NSString *marker) {
    NSString *accountID = record[@"id"];
    // Several triggers fire close together at launch; one request per account, ID and direction is enough.
    static NSMutableSet<NSString *> *sent;
    if (!sent) sent = [NSMutableSet set];
    NSString *key = [NSString stringWithFormat:@"%@|%@|%d", accountID, deviceToken, link];
    if ([sent containsObject:key]) return;
    [sent addObject:key];
    NSString *token = TPKJSONString(record[@"authToken"]);
    NSString *clientID = TPKJSONString(record[@"clientID"]) ?:
        [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot][@"Client-ID"];
    NSString *name = record[@"name"] ?: record[@"login"] ?: accountID;
    NSDictionary *input;
    if (link) {
        NSMutableDictionary *template = [[NSUserDefaults.standardUserDefaults dictionaryForKey:kTPKPushTemplateKey]
                                         mutableCopy];
        if (!template.count) {
            // Twitch registers again on the next launch; the template is captured then.
            [NSUserDefaults.standardUserDefaults removeObjectForKey:kTPKTwitchPushRegisteredKey];
            TPKHealthReport(TPKHealthAccounts, TPKHealthStatusWarning,
                [NSString stringWithFormat:@"notifications for %@ turn on after Twitch is restarted once", name]);
            return;
        }
        template[@"userID"] = accountID;
        if (template[@"deviceToken"]) template[@"deviceToken"] = deviceToken;
        input = template;
    } else {
        input = @{@"deviceToken": deviceToken, @"userID": accountID};
    }
    if (!token.length || !clientID.length) return;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://gql.twitch.tv/gql"]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 10.0;
    [request setValue:clientID forHTTPHeaderField:@"Client-ID"];
    [request setValue:[@"OAuth " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{
        @"operationName": link ? @"addDeviceTokenForCurrentUser" : @"deleteDeviceTokenForCurrentUser",
        @"query": link ? kTPKAddDeviceTokenQuery : kTPKDeleteDeviceTokenQuery,
        @"variables": @{@"tokenInput": input},
        @"extensions": @{@"persistedQuery": @{@"version": @1,
                                              @"sha256Hash": link ? kTPKAddDeviceTokenHash : kTPKDeleteDeviceTokenHash}}}
                                                       options:0 error:NULL];
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSDictionary *json = data ? TPKJSONAs([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL],
                                              NSDictionary.class) : nil;
        id result = TPKJSONAs(json[@"data"], NSDictionary.class)[link ? @"addDeviceToken" : @"deleteDeviceToken"];
        NSArray *errors = TPKJSONAs(json[@"errors"], NSArray.class);
        BOOL ok = result && result != NSNull.null && !errors.count;
        // Twitch answers with the ID it removed or added; empty means nothing matched that ID.
        NSString *confirmed = TPKJSONString(TPKJSONAs(result, NSDictionary.class)[@"deviceToken"]);
        dispatch_async(tpk_acQueue(), ^{
            if (ok) {
                NSMutableDictionary *updated = [(tpk_acLoadRecord(accountID) ?: record) mutableCopy];
                updated[link ? @"linkedFor" : @"unlinkedFor"] = marker;
                [updated removeObjectForKey:link ? @"unlinkedFor" : @"linkedFor"];
                tpk_acSaveRecord(updated);
                NSString *ending = [deviceToken substringFromIndex:MAX(0, (NSInteger)deviceToken.length - 6)];
                tpk_acNoteNotifyResult(confirmed.length
                    ? [NSString stringWithFormat:@"%@: notifications %@ (ID …%@)", name, link ? @"on" : @"off", ending]
                    : [NSString stringWithFormat:@"%@: Twitch had nothing registered under ID …%@", name, ending],
                    !confirmed.length && !link);
                tpk_acPostChange();
            } else {
                NSString *why = TPKJSONString(TPKJSONAs(errors.firstObject, NSDictionary.class)[@"message"]) ?:
                    error.localizedDescription ?: @"no answer";
                tpk_acNoteNotifyResult([NSString stringWithFormat:@"%@: couldn't turn notifications %@ (%@)",
                                        name, link ? @"on" : @"off", why], YES);
            }
        });
    }] resume];
}

// Applies each saved account's notification choice (the account in use is left to Twitch).
static void tpk_acUnlinkOtherAccounts(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *current = TPKCurrentAccountID();
    if (!current.length) return;
    // The ID seen in Twitch's own registration and the one iOS reports; both are tried.
    NSMutableOrderedSet<NSString *> *ids = [NSMutableOrderedSet orderedSet];
    for (NSString *key in @[kTPKPushDeviceTokenKey, kTPKPushIOSTokenKey]) {
        NSString *value = [defaults stringForKey:key];
        if (value.length) [ids addObject:value];
    }
    if (!ids.count) {
        if (tpk_acSavedIDs().count > 1) {
            TPKHealthReport(TPKHealthAccounts, TPKHealthStatusWarning,
                @"other accounts' notifications can't be turned off yet: this iPad's notification ID isn't known "
                @"(is Twitch allowed to send notifications?)");
        }
        return;
    }
    NSString *marker = [[ids.array componentsJoinedByString:@","] stringByAppendingString:@"|v2"];
    for (NSString *accountID in tpk_acSavedIDs()) {
        if ([accountID isEqualToString:current]) continue;
        NSDictionary *record = tpk_acLoadRecord(accountID);
        if (!record) continue;
        BOOL wanted = [record[@"notify"] boolValue];
        if (wanted) {
            // A saved login Twitch rejects can't turn notifications on; say so once instead of retrying.
            if ([record[@"loginRejected"] boolValue]) continue;
            if (![record[@"linkedFor"] isEqual:ids.firstObject]) tpk_acSetLinked(record, ids.firstObject, YES, ids.firstObject);
        } else if (![record[@"unlinkedFor"] isEqual:marker]) {
            for (NSString *deviceToken in ids) tpk_acSetLinked(record, deviceToken, NO, marker);
        }
    }
}

void TPKAccountSetNotifications(NSString *accountID, BOOL enabled) {
    dispatch_async(tpk_acQueue(), ^{
        NSMutableDictionary *record = [tpk_acLoadRecord(accountID) mutableCopy];
        if (!record) return;
        record[@"notify"] = @(enabled);
        tpk_acSaveRecord(record);
        TPKGuardRun(TPKGuardFeatureAccounts, @"account notifications", ^{ tpk_acUnlinkOtherAccounts(); });
        tpk_acPostChange();
    });
}

void TPKAccountsInspectGQLRequest(NSData *body) {
    if (body.length < 20) return;
    static NSData *marker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ marker = [@"addDeviceTokenForCurrentUser" dataUsingEncoding:NSUTF8StringEncoding]; });
    if ([body rangeOfData:marker options:0 range:NSMakeRange(0, body.length)].location == NSNotFound) return;
    id root = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
    for (id entry in [root isKindOfClass:NSArray.class] ? root : (root ? @[root] : @[])) {
        NSDictionary *operation = TPKJSONAs(entry, NSDictionary.class);
        if (![TPKJSONString(operation[@"operationName"]) isEqualToString:@"addDeviceTokenForCurrentUser"]) continue;
        NSDictionary *input = TPKJSONAs([operation valueForKeyPath:@"variables.tokenInput"], NSDictionary.class);
        // Only device details matter here; the account is replaced whenever the template is used.
        if (!input.count || !input[@"userID"]) continue;
        NSMutableDictionary *template = [input mutableCopy];
        [template removeObjectForKey:@"userID"];
        [NSUserDefaults.standardUserDefaults setObject:template forKey:kTPKPushTemplateKey];
        NSString *deviceToken = TPKJSONString(input[@"deviceToken"]);
        if (deviceToken.length) {
            [NSUserDefaults.standardUserDefaults setObject:deviceToken forKey:kTPKPushDeviceTokenKey];
            [NSUserDefaults.standardUserDefaults setObject:@"twitch" forKey:kTPKPushTokenSourceKey];
        }
    }
}

void TPKAccountsInspectGQLResponse(NSData *data) {
    if (data.length < 20) return;
    static NSData *marker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ marker = [@"addDeviceToken" dataUsingEncoding:NSUTF8StringEncoding]; });
    if ([data rangeOfData:marker options:0 range:NSMakeRange(0, data.length)].location == NSNotFound) return;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    for (id entry in [root isKindOfClass:NSArray.class] ? root : (root ? @[root] : @[])) {
        NSDictionary *added = TPKJSONAs(TPKJSONAs(TPKJSONAs(entry, NSDictionary.class)[@"data"], NSDictionary.class)
                                        [@"addDeviceToken"], NSDictionary.class);
        NSString *deviceToken = TPKJSONString(added[@"deviceToken"]);
        if (!deviceToken.length) continue;
        [NSUserDefaults.standardUserDefaults setObject:deviceToken forKey:kTPKPushDeviceTokenKey];
        [NSUserDefaults.standardUserDefaults setObject:@"twitch" forKey:kTPKPushTokenSourceKey];
        // Wait until the logged-in account is known, then unlink the others.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), tpk_acQueue(), ^{
            TPKGuardRun(TPKGuardFeatureAccounts, @"turn off other accounts' notifications", ^{
                tpk_acUnlinkOtherAccounts();
            });
        });
    }
}

// iOS hands the notification ID to the app delegate at every launch; Twitch sends the same value
// (as hex) when it registers the iPad. Used when Twitch's own registration hasn't been seen.
static void tpk_acNoteAPNsToken(NSData *token) {
    if (!token.length) return;
    NSMutableString *hex = [NSMutableString stringWithCapacity:token.length * 2];
    const unsigned char *bytes = token.bytes;
    for (NSUInteger i = 0; i < token.length; i++) [hex appendFormat:@"%02x", bytes[i]];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:hex forKey:kTPKPushIOSTokenKey];
    // The value seen in Twitch's own registration wins; this is only the fallback.
    BOOL fromTwitch = [[defaults stringForKey:kTPKPushTokenSourceKey] isEqualToString:@"twitch"] &&
                      [defaults stringForKey:kTPKPushDeviceTokenKey].length;
    if (!fromTwitch) {
        [defaults setObject:hex forKey:kTPKPushDeviceTokenKey];
        [defaults setObject:@"ios" forKey:kTPKPushTokenSourceKey];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)), tpk_acQueue(), ^{
        TPKGuardRun(TPKGuardFeatureAccounts, @"account notifications", ^{ tpk_acUnlinkOtherAccounts(); });
    });
}

static void tpk_acHookDelegateClass(Class cls) {
    static NSMutableSet<NSString *> *hooked;
    if (!cls) return;
    if (!hooked) hooked = [NSMutableSet set];
    NSString *name = NSStringFromClass(cls);
    if ([hooked containsObject:name]) return;
    [hooked addObject:name];
    SEL selector = @selector(application:didRegisterForRemoteNotificationsWithDeviceToken:);
    Method method = class_getInstanceMethod(cls, selector);
    IMP original = method ? method_getImplementation(method) : NULL;
    IMP replacement = imp_implementationWithBlock(^(id delegate, UIApplication *app, NSData *token) {
        if (original) ((void (*)(id, SEL, UIApplication *, NSData *))original)(delegate, selector, app, token);
        TPKGuardRun(TPKGuardFeatureAccounts, @"notification ID", ^{ tpk_acNoteAPNsToken(token); });
    });
    if (method) method_setImplementation(method, replacement);
    else class_addMethod(cls, selector, replacement, "v@:@@");
}

static void (*s_origSetDelegate)(id, SEL, id);
static void tpk_acSetDelegate(UIApplication *app, SEL selector, id delegate) {
    if (delegate) tpk_acHookDelegateClass(object_getClass(delegate));
    s_origSetDelegate(app, selector, delegate);
}

static void tpk_acHookAppDelegate(void) {
    Method method = class_getInstanceMethod(UIApplication.class, @selector(setDelegate:));
    if (!method) return;
    s_origSetDelegate = (void (*)(id, SEL, id))method_setImplementation(method, (IMP)tpk_acSetDelegate);
}

void TPKAccountsRefresh(void) {
    if (TPKAccountIsLoggedIn()) tpk_acCredentialsChanged();
}

void TPKAccountSwitcherSetup(void) {
    tpk_acHookAppDelegate();
    // After a switch Twitch should be logged in within seconds; if not, the restored login was rejected.
    NSString *pendingAtLaunch = [NSUserDefaults.standardUserDefaults stringForKey:kTPKPendingSwitchKey];
    if (pendingAtLaunch.length && ![pendingAtLaunch isEqualToString:kTPKPendingNewAccount]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)), tpk_acQueue(), ^{
            if (TPKAccountIsLoggedIn() ||
                ![[NSUserDefaults.standardUserDefaults stringForKey:kTPKPendingSwitchKey] isEqualToString:pendingAtLaunch]) return;
            [NSUserDefaults.standardUserDefaults removeObjectForKey:kTPKPendingSwitchKey];
            NSDictionary *wanted = tpk_acLoadRecord(pendingAtLaunch);
            s_acSwitchLine = [NSString stringWithFormat:@"switch to %@ didn't take: Twitch opened logged out "
                              @"(its saved login was rejected; log in to it again with Add another account)",
                              wanted[@"name"] ?: pendingAtLaunch];
            s_acSwitchFailed = YES;
            TPKHealthReport(TPKHealthAccounts, TPKHealthStatusFailed, s_acSwitchLine);
        });
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults stringForKey:kTPKPushDeviceTokenKey] && tpk_acSavedIDs().count > 1) {
        [defaults removeObjectForKey:kTPKTwitchPushRegisteredKey];
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:TPKTwitchCredentialsDidUpdateNotification object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) { tpk_acCredentialsChanged(); }];
    // Twitch may refresh the token while running; keep the saved copy current.
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
        dispatch_async(tpk_acQueue(), ^{
            TPKGuardRun(TPKGuardFeatureAccounts, @"refresh account", ^{ tpk_acSnapshotCurrent(nil); });
        });
    }];
    if (!tpk_acBareToken()) {
        TPKHealthReport(TPKHealthAccounts, TPKHealthStatusUnknown, @"waiting for Twitch to log in");
    }
}

// ── Switching ───────────────────────────────────────────────

static BOOL tpk_acFail(NSString **reason, NSString *text) {
    if (reason) *reason = text;
    return NO;
}

// Every saved entry is in the keychain now with the same data (entries are matched by group and name).
static BOOL tpk_acItemsPresent(NSArray<NSDictionary *> *items) {
    NSArray *now = tpk_acAppItems();
    for (NSDictionary *wanted in items) {
        NSString *group = tpk_acGroupKey(wanted);
        if (!group || !tpk_acIsTwitchGroup(group)) continue;
        BOOL found = NO;
        for (NSDictionary *item in now) {
            if (![tpk_acGroupKey(item) isEqualToString:group]) continue;
            if (![TPKJSONString(item[(__bridge id)kSecAttrAccount] ?: @"") isEqualToString:
                  TPKJSONString(wanted[(__bridge id)kSecAttrAccount] ?: @"") ?: @""]) continue;
            found = [item[(__bridge id)kSecValueData] isEqual:wanted[(__bridge id)kSecValueData]];
            if (found) break;
        }
        if (!found) return NO;
    }
    return YES;
}

static BOOL tpk_acReplaceLogin(NSArray<NSDictionary *> *_Nullable newItems, NSString *pending, NSString **reason) {
    __block BOOL ok = NO;
    __block NSString *why = nil;
    dispatch_sync(tpk_acQueue(), ^{
        NSString *token = tpk_acBareToken();
        BOOL known;
        @synchronized (tpk_acState()) {
            known = tpk_acState().currentID &&
                ([token isEqualToString:tpk_acState().currentToken] || tpk_acTokenIsCurrent(token));
        }
        if (!token || !known) {
            if (token) tpk_acResolveIdentity(token);
            why = @"loading";
            return;
        }
        if (!tpk_acSnapshotCurrent(nil)) { why = @"not_found"; return; }
        NSArray *items = tpk_acAppItems();
        NSMutableSet *services = [TPKAccountLoginServices(items, token) mutableCopy];
        NSArray *backup = tpk_acItemsInServices(items, services);
        for (NSDictionary *item in newItems) {
            NSString *group = tpk_acGroupKey(item);
            if (group.length && tpk_acIsTwitchGroup(group)) [services addObject:group];
        }
        if (!services.count || !backup.count) { why = @"not_found"; return; }
        tpk_acDeleteServices(services);
        BOOL written = !newItems.count || tpk_acAddItems(newItems);
        // Read the keychain back: Twitch must find exactly the new login when it starts.
        if (written && newItems.count && !tpk_acItemsPresent(newItems)) written = NO;
        if (!written) {
            // Put the current login back so the user is never left logged out by a failed switch.
            tpk_acDeleteServices(services);
            tpk_acAddItems(backup);
            why = @"write_failed";
            return;
        }
        [NSUserDefaults.standardUserDefaults setObject:pending forKey:kTPKPendingSwitchKey];
        // Make Twitch register this iPad for the account it opens with next.
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kTPKTwitchPushRegisteredKey];
        NSMutableDictionary *target = [tpk_acLoadRecord(pending) mutableCopy];
        if (target[@"unlinkedFor"]) {
            [target removeObjectForKey:@"unlinkedFor"];
            tpk_acSaveRecord(target);
        }
        [NSUserDefaults.standardUserDefaults synchronize];
        ok = YES;
    });
    if (!ok && reason) *reason = why;
    return ok;
}

// Asks Twitch whether a saved login still works: YES, NO (rejected), or nil when there's no answer.
// The token inside a saved login (what a switch actually restores), not the side copy next to it.
static NSString *tpk_acTokenFromItems(NSArray<NSDictionary *> *items) {
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"[a-z0-9]{30}" options:0 error:NULL];
    for (NSDictionary *item in items) {
        if (![tpk_acGroupKey(item) isEqualToString:@"internet:twitch.tv"] ||
            ![TPKJSONString(item[(__bridge id)kSecAttrAccount]) isEqualToString:@"token"]) continue;
        NSString *text = [[NSString alloc] initWithData:TPKJSONAs(item[(__bridge id)kSecValueData], NSData.class) ?: [NSData data]
                                               encoding:NSUTF8StringEncoding];
        NSTextCheckingResult *match = text ? [pattern firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] : nil;
        if (match) return [text substringWithRange:match.range];
    }
    return nil;
}

// Asks Twitch whose saved login this is: @{@"works": YES/NO, @"owner": name} or nil when there's no answer.
static NSDictionary *tpk_acCheckSavedLogin(NSDictionary *record) {
    NSString *token = tpk_acTokenFromItems(TPKJSONAs(record[@"items"], NSArray.class)) ?: TPKJSONString(record[@"authToken"]);
    NSString *clientID = TPKJSONString(record[@"clientID"]) ?:
        [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot][@"Client-ID"];
    if (!token.length || !clientID.length) return nil;
    NSURLRequest *request = tpk_acIdentityRequest(token, clientID, NO);
    __block NSDictionary *answer = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSDictionary *user = tpk_acIdentityFromResponse(data, NO);
        NSString *userID = TPKJSONString(user[@"id"]);
        if ([userID isEqualToString:record[@"id"]]) answer = @{@"works": @YES};
        else if (userID.length) answer = @{@"works": @NO, @"owner": user[@"display_name"] ?: user[@"login"] ?: userID};
        else if (status == 401 || (data.length && !error && status == 200)) answer = @{@"works": @NO};
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)));
    return answer;
}

// Called when the user taps Switch/Add: if the logged-in account isn't known yet, ask Twitch now
// (a few seconds at most) instead of failing with "still reading".
static void tpk_acEnsureCurrentKnown(void) {
    NSString *token = tpk_acBareToken();
    if (!token || tpk_acTokenIsCurrent(token)) return;
    @synchronized (tpk_acState()) {
        if (tpk_acState().currentID && [token isEqualToString:tpk_acState().currentToken]) return;
    }
    NSString *clientID = [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot][@"Client-ID"];
    if (!clientID.length) return;
    __block NSDictionary *user = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:tpk_acIdentityRequest(token, clientID, NO)
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        user = tpk_acIdentityFromResponse(data, NO);
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)));
    if (!TPKJSONString(user[@"id"]).length) {
        tpk_acSetProblem([NSString stringWithFormat:@"Twitch didn't say which account this login belongs to "
                          @"(token from %@)", tpk_acKeychainToken() ? @"the keychain" : @"Twitch's requests"],
                         TPKHealthStatusWarning);
        return;
    }
    dispatch_sync(tpk_acQueue(), ^{ tpk_acIdentityResolved(token, user); });
}

BOOL TPKSwitchToAccount(NSString *accountID, NSString **reason) {
    tpk_acEnsureCurrentKnown();
    if ([accountID isEqualToString:TPKCurrentAccountID()]) return tpk_acFail(reason, @"already");
    NSDictionary *record = tpk_acLoadRecord(accountID);
    NSArray *items = TPKJSONAs(record[@"items"], NSArray.class);
    if (!items.count) return tpk_acFail(reason, @"missing");
    // A saved login Twitch no longer accepts would leave Twitch logged out after the switch.
    NSDictionary *check = tpk_acCheckSavedLogin(record);
    if ([check[@"works"] isEqual:@NO]) {
        dispatch_async(tpk_acQueue(), ^{
            NSMutableDictionary *updated = [tpk_acLoadRecord(accountID) mutableCopy];
            updated[@"loginRejected"] = @YES;
            if (updated) tpk_acSaveRecord(updated);
        });
        NSString *name = record[@"name"] ?: record[@"login"] ?: accountID;
        if (check[@"owner"]) {
            // Saved under the wrong name earlier: restoring it would open the other account.
            tpk_acSetProblem([NSString stringWithFormat:@"The login saved for %@ actually belongs to %@. "
                              @"Tap Add another account and log in to %@ again.", name, check[@"owner"], name],
                             TPKHealthStatusFailed);
            return tpk_acFail(reason, @"mixed");
        }
        return tpk_acFail(reason, @"expired");
    }
    return tpk_acReplaceLogin(items, accountID, reason);
}

BOOL TPKPrepareAddAccount(NSString **reason) {
    tpk_acEnsureCurrentKnown();
    return tpk_acReplaceLogin(nil, kTPKPendingNewAccount, reason);
}

void TPKAccountsCloseTwitch(void) {
    // Twitch only reads its login at launch, so it has to start again.
    exit(0);
}
