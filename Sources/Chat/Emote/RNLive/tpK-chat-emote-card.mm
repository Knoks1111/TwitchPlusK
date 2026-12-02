#import "Chat/Emote/tpK-chat-emotes.h"
#import "Core/tpK-core-manager.h"
#import "Emote/tpK-emote-catalog.h"
#import "Localization/tpK-localization-manager.h"
#define JSI_EXPORT __attribute__((visibility("hidden")))
#include <jsi/jsi.h>

namespace jsi = facebook::jsi;

static const char *cardAdapter = R"TPKCARD(
(function () {
  const hosts = __r(4036);
  const original = hosts.EmoteCardHost;
  if (typeof original !== 'function') return false;
  if (original.tpkProviderCard) return true;
  const reactModule = __r(74), React = reactModule.default || reactModule;
  const {BottomSheet, BottomSheetItem} = __r(1712), {EmoteCard} = __r(4041);
  const {makeEmoteURL, emoteCardScale} = __r(3754);
  const {PixelRatio, StyleSheet, View} = __r(5);
  const {useIntl, RawIntlProvider} = __r(1705);
  const {IconStar} = __r(2258), {IconStarHollow} = __r(2261);
  if (!BottomSheet || !EmoteCard || typeof makeEmoteURL !== 'function' ||
      typeof emoteCardScale !== 'function' || typeof PixelRatio?.get !== 'function') return false;
  const providerID = /^tpk_r\d{3,4}_[A-Za-z0-9_-]+$/;
  const actionGroupStyle = {marginHorizontal: 8, borderTopWidth: StyleSheet.hairlineWidth,
    borderTopColor: 'rgba(127,127,127,0.24)'};
  const actionStyle = {paddingHorizontal: 16};
  function ProviderPreview({emoteID, name, origin}) {
    const intl = useIntl();
    const cardIntl = React.useMemo(() => ({...intl,
      formatMessage: (message, ...args) => message.id === '4c22GR'
        ? origin : intl.formatMessage(message, ...args)
    }), [intl, origin]);
    return React.createElement(RawIntlProvider, {value: cardIntl},
      React.createElement(EmoteCard, {
        emote: {id: emoteID, token: name},
        imageURL: makeEmoteURL(emoteID, {scale: emoteCardScale(PixelRatio.get())})
      }));
  }
  function ProviderActions({details}) {
    const [favorite, setFavorite] = React.useState(details.favorite);
    const label = favorite ? details.removeLabel : details.addLabel;
    return React.createElement(View, {style: actionGroupStyle}, React.createElement(BottomSheetItem, {
      icon: favorite ? IconStar : IconStarHollow,
      style: actionStyle,
      accessibilityLabel: label,
      accessibilityState: {selected: favorite},
      onPress: () => {
        details.setFavorite(!favorite);
        setFavorite(!favorite);
      },
      children: label
    }));
  }
  function ProviderCard({emoteID, token, channelID, onClose}) {
    const [visible, setVisible] = React.useState(true);
    const name = typeof token === 'string' ? token : '';
    const details = React.useMemo(() => __TPKChatEmoteCardDetails(emoteID, name, channelID),
      [emoteID, name, channelID]);
    const card = React.createElement(ProviderPreview, {emoteID, name, origin: details?.origin});
    return React.createElement(BottomSheet, {
      visible, onClose: () => setVisible(false), onClosed: onClose,
      accessibilityLabel: name, initialDetent: false, fillHeight: false, disableBodyInlinePadding: true,
      children: BottomSheetItem && details?.setFavorite ? React.createElement(React.Fragment, null, card,
        React.createElement(ProviderActions, {key: emoteID, details})) : card
    });
  }
  function EmoteCardHost(props) {
    const id = props.emoteID;
    return React.createElement(typeof id === 'string' && id.length <= 1400 && providerID.test(id)
      ? ProviderCard : original, props);
  }
  EmoteCardHost.tpkProviderCard = true;
  hosts.EmoteCardHost = EmoteCardHost;
  return hosts.EmoteCardHost === EmoteCardHost;
})()
)TPKCARD";

static TPKEmoteDescriptor *TPKChatEmoteCardDescriptor(NSString *identifier, NSString *name,
                                                     NSString *channelID) {
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    for (NSNumber *provider in catalog.providerPriority) {
        TPKEmoteDescriptor *emote = [catalog resolveEmoteNamed:name
                                                     provider:(TPKEmoteProviderID)provider.integerValue];
        if (!emote.emoteID.length) continue;
        if (emote.sectionKind != TPKEmoteSectionKindGlobal && channelID.length &&
            ![[catalog snapshotForProvider:emote.provider].channelID isEqualToString:channelID]) continue;
        for (NSString *urlString in emote.imageURLs.objectEnumerator) {
            NSURL *url = [NSURL URLWithString:urlString];
            if (url && [TPKChatEmoteIdentifier(url, emote.nativeSize) isEqualToString:identifier]) return emote;
        }
    }
    return nil;
}

static NSString *TPKChatEmoteCardScopeFormat(TPKEmoteSectionKind kind) {
    switch (kind) {
        case TPKEmoteSectionKindChannel: return L(@"emote_card_channel");
        case TPKEmoteSectionKindShared: return L(@"emote_card_shared");
        case TPKEmoteSectionKindGlobal: return L(@"emote_card_global");
        case TPKEmoteSectionKindSet: return L(@"emote_card_set");
        case TPKEmoteSectionKindFavorites: return L(@"emote_card_provider");
    }
    return L(@"emote_card_provider");
}

static jsi::Value TPKChatEmoteCardDetails(jsi::Runtime &runtime, const jsi::Value &,
                                         const jsi::Value *args, size_t count) {
    if (count < 2 || !args[0].isString() || !args[1].isString()) return jsi::Value::null();
    @autoreleasepool {
        auto identifier = args[0].getString(runtime).utf8(runtime);
        auto name = args[1].getString(runtime).utf8(runtime);
        if (identifier.size() > 1400) return jsi::Value::null();
        auto channel = count > 2 && args[2].isString()
            ? args[2].getString(runtime).utf8(runtime) : std::string();
        TPKEmoteDescriptor *emote = TPKChatEmoteCardDescriptor(
            [NSString stringWithUTF8String:identifier.c_str()],
            [NSString stringWithUTF8String:name.c_str()],
            [NSString stringWithUTF8String:channel.c_str()]);
        NSString *origin = emote
            ? [NSString stringWithFormat:TPKChatEmoteCardScopeFormat(emote.sectionKind), emote.providerName]
            : L(@"emote_card_third_party");
        jsi::Object details(runtime);
        details.setProperty(runtime, "origin", jsi::String::createFromUtf8(runtime, origin.UTF8String));
        if (!emote) return details;
        details.setProperty(runtime, "addLabel", jsi::String::createFromUtf8(runtime, L(@"emote_card_favorite_add").UTF8String));
        details.setProperty(runtime, "removeLabel", jsi::String::createFromUtf8(runtime, L(@"emote_card_favorite_remove").UTF8String));
        details.setProperty(runtime, "favorite", (bool)[TPKEmoteCatalog.sharedCatalog isEmoteFavorited:emote]);
        details.setProperty(runtime, "setFavorite", jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "setFavorite"), 1,
            [emote](jsi::Runtime &, const jsi::Value &, const jsi::Value *values, size_t size) {
                if (!size || !values[0].isBool()) return jsi::Value::undefined();
                BOOL favorite = values[0].getBool();
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (emote.provider == TPKEmoteProviderIDTPK) {
                        [TPKManager.sharedManager setEmote:emote.emoteID favorited:favorite];
                    } else {
                        [TPKEmoteCatalog.sharedCatalog setEmote:emote favorited:favorite];
                    }
                });
                return jsi::Value::undefined();
            }));
        return details;
    }
}

bool TPKChatEmoteCardInstall(jsi::Runtime &runtime) {
    try {
        runtime.global().setProperty(runtime, "__TPKChatEmoteCardDetails", jsi::Function::createFromHostFunction(
            runtime, jsi::PropNameID::forAscii(runtime, "__TPKChatEmoteCardDetails"), 3, TPKChatEmoteCardDetails));
        auto result = runtime.evaluateJavaScript(std::make_shared<jsi::StringBuffer>(cardAdapter),
                                                 "twitchplusk-emote-card.js");
        return result.isBool() && result.getBool();
    } catch (...) { return false; }
}
