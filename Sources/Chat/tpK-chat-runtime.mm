#import "Chat/tpK-chat-runtime.h"
#import "Chat/Emote/tpK-chat-emotes.h"
#import "Core/tpK-core-manager.h"
#import "Chat/FirstChatter/tpK-native-first-chatter.h"
#import "Chat/DeletedMessages/tpK-native-deleted-messages.h"
#import "Chat/Appearance/tpK-7tv-cosmetics.h"
#import "Chat/Appearance/tpK-7tv-paint-names.h"
#import "Settings/tpK-chat-appearance-config.h"
#import "Localization/tpK-localization-manager.h"
#import "Picker/tpK-native-emote-picker.h"
#import "Emote/tpK-emote-catalog.h"
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#define JSI_EXPORT __attribute__((visibility("hidden")))
#include <jsi/jsi.h>

namespace jsi = facebook::jsi;
namespace facebook::jsi {
Buffer::~Buffer() = default;
Value::~Value() { if (kind_ >= PointerKind) data_.pointer.~Pointer(); }
}

CGFloat TPKNativeEmoteHeight(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    CGFloat value = [defaults objectForKey:@"tpk_native_emote_size"]
        ? [defaults doubleForKey:@"tpk_native_emote_size"] : 28;
    return isfinite(value) ? MIN(56, MAX(14, value)) : 28;
}

void TPKNativeSetEmoteHeight(CGFloat height) {
    if (!isfinite(height) || height < 14 || height > 56) return;
    [NSUserDefaults.standardUserDefaults setDouble:height forKey:@"tpk_native_emote_size"];
    [NSNotificationCenter.defaultCenter postNotificationName:TPKChatAppearanceConfigDidChangeNotification object:nil];
}

static char approvedKey, invalidKey;
static NSHashTable *runtimes;
static BOOL refreshPending;
static void (*originalStart)(id, SEL);
static void (*originalLoad)(id, SEL, id);
static void (*originalInvalidate)(id, SEL);

@protocol TPKChatRuntime <NSObject>
- (void)callFunctionOnBufferedRuntimeExecutor:(std::function<void(jsi::Runtime &)> &&)work;
@end

class TPKChatRuntimeBuffer final : public jsi::Buffer {
    std::string text;
public:
    explicit TPKChatRuntimeBuffer(const char *value) : text(value) {}
    size_t size() const override { return text.size(); }
    const uint8_t *data() const override { return (const uint8_t *)text.data(); }
};

static void NativeLog(NSString *message) {
    TPKManager *manager = TPKManager.sharedManager;
    if (manager.logsEnabled && manager.logChat)
        [manager log:@"[Chat] 🧪 Native chat: %@", message];
}

static void NativeWarning(NSString *message) {
    TPKManager *manager = TPKManager.sharedManager;
    if (manager.logsEnabled && manager.logErrors)
        [manager log:@"⚠️ Native chat: %@", message];
}

static void NativeInstallLog(BOOL installed, NSString *success, NSString *failure) {
    if (installed) NativeLog(success);
    else NativeWarning(failure);
}

static BOOL Evaluate(jsi::Runtime &runtime, const char *script) {
    try {
        auto result = runtime.evaluateJavaScript(std::make_shared<TPKChatRuntimeBuffer>(script),
                                                 "twitchplusk-chat-runtime.js");
        return result.isBool() && result.getBool();
    } catch (...) { NativeWarning(@"JavaScript integration failed"); return NO; }
}

static void Enqueue(id object, std::function<void(jsi::Runtime &)> &&work) {
    @synchronized(object) {
        if (![objc_getAssociatedObject(object, &invalidKey) boolValue])
            [(id<TPKChatRuntime>)object callFunctionOnBufferedRuntimeExecutor:std::move(work)];
    }
}

static BOOL Approved(id source) {
    auto versionFunction = (NSDictionary *(*)(void))dlsym(RTLD_DEFAULT, "RCTGetReactNativeVersion");
    NSDictionary *version = versionFunction ? versionFunction() : nil;
    if ([version[@"major"] integerValue] != 0 || [version[@"minor"] integerValue] != 88 ||
        [version[@"patch"] integerValue] != 1) return NO;
    if (![source respondsToSelector:@selector(data)]) return NO;
    NSData *data = [source valueForKey:@"data"];
    if (![data isKindOfClass:NSData.class] || data.length != 34649932) return NO;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hash = [NSMutableString string];
    for (unsigned char byte : digest) [hash appendFormat:@"%02x", byte];
    return [hash isEqualToString:@"c99ea2d76d2ffd1699c551dc67f735a076416bdbac3625b2df995f047aade4f9"];
}

static void Start(id self, SEL selector) {
    originalStart(self, selector);
    @synchronized(runtimes) { [runtimes addObject:self]; }
    __weak id weakObject = self;
    Enqueue(self, [weakObject](jsi::Runtime &runtime) {
        id object = weakObject;
        if (!object || ![objc_getAssociatedObject(object, &approvedKey) boolValue]) return;
        runtime.global().setProperty(runtime, "__TPKReadPickerSettings", jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "__TPKReadPickerSettings"), 0,
            [](jsi::Runtime &js, const jsi::Value &, const jsi::Value *, size_t) -> jsi::Value {
                if (!TPKNativePickerEnabled()) return jsi::Value::null();
                NSArray<NSNumber *> *priority = TPKEmoteCatalog.sharedCatalog.providerPriority;
                jsi::Array providers(js, priority.count);
                for (NSUInteger i = 0; i < priority.count; i++) {
                    jsi::Object provider(js);
                    provider.setProperty(js, "id", priority[i].intValue);
                    provider.setProperty(js, "name", jsi::String::createFromUtf8(js, TPKEmoteProviderName((TPKEmoteProviderID)priority[i].integerValue).UTF8String));
                    providers.setValueAtIndex(js, i, std::move(provider));
                }
                jsi::Object settings(js);
                settings.setProperty(js, "providers", std::move(providers));
                if (TPKEmoteProviderSettings.moveNativeRecents)
                    settings.setProperty(js, "recentsTitle", jsi::String::createFromUtf8(js, L(@"native_picker_recents").UTF8String));
                if (TPKEmoteProviderSettings.mixedPickerEnabled)
                    settings.setProperty(js, "mixedTitle", jsi::String::createFromUtf8(js, L(@"native_picker_third_party").UTF8String));
                settings.setProperty(js, "favoritesTitle", jsi::String::createFromUtf8(js, L(@"picker_opening_favorites").UTF8String));
                settings.setProperty(js, "recentTitle", jsi::String::createFromUtf8(js, L(@"native_picker_recents").UTF8String));
                settings.setProperty(js, "searchTitle", jsi::String::createFromUtf8(js, L(@"native_picker_search").UTF8String));
                settings.setProperty(js, "noResults", jsi::String::createFromUtf8(js, L(@"native_picker_no_results").UTF8String));
                settings.setProperty(js, "addFavorite", jsi::String::createFromUtf8(js, L(@"emote_card_favorite_add").UTF8String));
                settings.setProperty(js, "removeFavorite", jsi::String::createFromUtf8(js, L(@"emote_card_favorite_remove").UTF8String));
                return settings;
            }));
        runtime.global().setProperty(runtime, "__TPKPickerCatalog", jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "__TPKPickerCatalog"), 3,
            [](jsi::Runtime &js, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
                if (count != 3 || !args[0].isObject() || !args[0].getObject(js).isArray(js) ||
                    !args[1].isString() || !args[2].isString()) return jsi::Array(js, 0);
                auto input = args[0].getObject(js).getArray(js);
                NSMutableArray *ids = [NSMutableArray arrayWithCapacity:input.size(js)];
                for (size_t i = 0; i < input.size(js); i++) {
                    auto idValue = input.getValueAtIndex(js, i);
                    if (idValue.isString()) [ids addObject:@(idValue.getString(js).utf8(js).c_str())];
                }
                NSArray *result = TPKNativePickerCatalogAction(ids, @(args[1].getString(js).utf8(js).c_str()),
                    @(args[2].getString(js).utf8(js).c_str()));
                jsi::Array output(js, result.count);
                for (NSUInteger i = 0; i < result.count; i++)
                    output.setValueAtIndex(js, i, jsi::String::createFromUtf8(js, [result[i] UTF8String]));
                return output;
            }));
        runtime.global().setProperty(runtime, "__TPKPickerPrompt", jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "__TPKPickerPrompt"), 2,
            [weakObject](jsi::Runtime &js, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
                if (count != 2 || !args[0].isString() || !args[1].isNumber()) return jsi::Value::undefined();
                double ticket = args[1].getNumber();
                TPKNativePickerPrompt(@(args[0].getString(js).utf8(js).c_str()), ^(NSString *query) {
                    id owner = weakObject;
                    if (!owner) return;
                    Enqueue(owner, [query, ticket](jsi::Runtime &target) {
                        auto callback = target.global().getProperty(target, "__TPKPickerSearchReply");
                        if (callback.isObject() && callback.getObject(target).isFunction(target))
                            callback.getObject(target).getFunction(target).call(target, ticket,
                                jsi::String::createFromUtf8(target, query.UTF8String));
                    });
                });
                return jsi::Value::undefined();
            }));
        Evaluate(runtime, TPKNativePickerSectionsScript());
        NativeInstallLog(TPKChatEmoteSizeInstall(runtime), @"emote-size adapter ready", @"unsupported emote-size export");
        NativeInstallLog(TPKChatLocalEmotesInstall(runtime), @"local emotes adapter ready", @"unsupported local emotes export");
        NativeInstallLog(TPKNativeFirstChatterInstall(runtime), @"first-chatter adapter ready (native flag)", @"unsupported first-chatter export");
        NativeInstallLog(TPKNativeDeletedMessagesInstall(runtime), @"deleted-message adapter ready", @"unsupported deleted-message exports");
        if (TPKSevenTVCosmeticsPaintStyle() != TPKSevenTVPaintStyleOff)
            NativeInstallLog(TPKSevenTVPaintNamesInstall(runtime), @"7TV paint adapter ready", @"unsupported 7TV paint export");
    });
}

static void Load(id self, SEL selector, id source) {
    BOOL approved = Approved(source);
    objc_setAssociatedObject(self, &approvedKey, @(approved), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!approved) NativeWarning(@"unsupported bundle or React ABI");
    originalLoad(self, selector, source);
}

static void Invalidate(id self, SEL selector) {
    @synchronized(self) {
        objc_setAssociatedObject(self, &invalidKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        @synchronized(runtimes) { [runtimes removeObject:self]; }
        originalInvalidate(self, selector);
    }
}

void TPKChatRuntimeSetup(void) {
    TPKChatEmoteAnimationSetup();
    TPKChatUIKitEmoteSizeSetup();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"RCTInstance");
        Method start = class_getInstanceMethod(cls, NSSelectorFromString(@"_start"));
        Method load = class_getInstanceMethod(cls, NSSelectorFromString(@"_loadScriptFromSource:"));
        Method invalidate = class_getInstanceMethod(cls, @selector(invalidate));
        if (!start || !load || !invalidate || !class_getInstanceMethod(cls,
            @selector(callFunctionOnBufferedRuntimeExecutor:))) return;
        runtimes = [NSHashTable weakObjectsHashTable];
        originalStart = (void (*)(id, SEL))method_setImplementation(start, (IMP)Start);
        originalLoad = (void (*)(id, SEL, id))method_setImplementation(load, (IMP)Load);
        originalInvalidate = (void (*)(id, SEL))method_setImplementation(invalidate, (IMP)Invalidate);
        for (NSNotificationName name in @[TPKChatAppearanceConfigDidChangeNotification, TPKLanguageDidChangeNotification,
                                          TPKSevenTVCosmeticsDidChangeNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *notification) {
                    if (refreshPending) return;
                    refreshPending = YES;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        refreshPending = NO;
                        NSArray *objects;
                        @synchronized(runtimes) { objects = runtimes.allObjects; }
                        for (id object in objects) Enqueue(object, [object](jsi::Runtime &runtime) {
                            if (![objc_getAssociatedObject(object, &approvedKey) boolValue]) return;
                            Evaluate(runtime, "!!(globalThis.__TPKEmoteSize && __TPKEmoteSize.refresh())");
                            Evaluate(runtime, "!!(globalThis.__TPKNativeFirstChatter && __TPKNativeFirstChatter.refresh())");
                            Evaluate(runtime, "!!(globalThis.__TPKNativeDeleted && __TPKNativeDeleted.refresh())");
                            if (TPKSevenTVCosmeticsPaintStyle() != TPKSevenTVPaintStyleOff) {
                                if (Evaluate(runtime, "!!(globalThis.__TPKPaintNames && __TPKPaintNames.setEnabled(true))"))
                                    Evaluate(runtime, "!!(globalThis.__TPKPaintNames && __TPKPaintNames.refresh())");
                                else
                                    NativeInstallLog(TPKSevenTVPaintNamesInstall(runtime), @"7TV paint adapter ready", @"unsupported 7TV paint export");
                            } else {
                                Evaluate(runtime, "!!(globalThis.__TPKPaintNames && __TPKPaintNames.setEnabled(false))");
                            }
                        });
                    });
                }];
    });
}
