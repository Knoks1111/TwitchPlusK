#import "Chat/PointsShop/tpK-native-points-shop.h"
#import "Settings/tpK-chat-appearance-config.h"
#import "Localization/tpK-localization-manager.h"
#import <UIKit/UIKit.h>

namespace jsi = facebook::jsi;

static NSString *const kTPKPointsShopKey = @"tpk_points_shop_layout";

TPKPointsShopLayout TPKPointsShopCurrentLayout(void) {
    NSInteger value = [NSUserDefaults.standardUserDefaults integerForKey:kTPKPointsShopKey];
    // "Smaller tiles" was dropped (Twitch always uses 6 tiles per row, so scaling only shrank them).
    return value == TPKPointsShopLayoutTwitch ? TPKPointsShopLayoutTwitch : TPKPointsShopLayoutChatWidth;
}

void TPKPointsShopSetLayout(TPKPointsShopLayout layout) {
    [NSUserDefaults.standardUserDefaults setInteger:layout forKey:kTPKPointsShopKey];
    // The chat runtime re-reads its adapters' settings on this notification.
    [NSNotificationCenter.defaultCenter postNotificationName:TPKChatAppearanceConfigDidChangeNotification object:nil];
}

NSString *TPKPointsShopLayoutName(TPKPointsShopLayout layout) {
    switch (layout) {
        case TPKPointsShopLayoutChatWidth: return L(@"points_shop_chat_width");
        case TPKPointsShopLayoutSmallTiles: return L(@"points_shop_small_tiles");
        default: return L(@"points_shop_twitch");
    }
}

class TPKPointsShopBuffer final : public jsi::Buffer {
    std::string text;
public:
    explicit TPKPointsShopBuffer(const char *value) : text(value) {}
    size_t size() const override { return text.size(); }
    const uint8_t *data() const override { return (const uint8_t *)text.data(); }
};

// Module 4168 of the approved Twitch 32.3 bundle exports ChannelPointsTray. It splits its own
// measured width into 6 columns (3 in portrait), so the layout is changed from outside:
//   chat width  — the tray sits in a box as wide as the chat column, on the right;
//   small tiles — it lays out 1/0.6 as wide and is scaled to 60%, so ~10 smaller tiles per row.
static const char *pointsShopAdapter = R"TPKPOINTS(
(function () {
  if (globalThis.__TPKPointsShop) return true;
  const module = __r(4168), reactModule = __r(74), React = reactModule.default || reactModule, RN = __r(5);
  const original = module.ChannelPointsTray;
  if (!original || typeof React.createElement !== 'function' || !RN.View || !RN.useWindowDimensions) return false;
  const listeners = new Set();
  let config = JSON.parse(__TPKPointsShopSettings());
  const SCALE = 0.6;
  function balanceBadge(props) {
    const value = Number(props && props.pointsBalance);
    if (!props || props.pointsBalance == null || !isFinite(value) || !RN.Text) return null;
    let text;
    try { text = value.toLocaleString(); } catch (e) { text = String(value); }
    const icon = props.pointsImageURL && RN.Image ? React.createElement(RN.Image, {
      source: {uri: String(props.pointsImageURL)}, style: {width: 16, height: 16, marginRight: 5}}) : null;
    return React.createElement(RN.View, {pointerEvents: 'none', testID: 'tpk-points-shop-balance',
        accessible: true, accessibilityLabel: text + (props.pointsName ? ' ' + props.pointsName : ''),
        style: {position: 'absolute', top: 6, right: 52, height: 26, paddingHorizontal: 10, borderRadius: 13,
                flexDirection: 'row', alignItems: 'center', backgroundColor: 'rgba(145,71,255,0.92)'}},
      icon, React.createElement(RN.Text, {numberOfLines: 1, allowFontScaling: false,
        style: {color: '#ffffff', fontSize: 14, fontWeight: '700'}}, text));
  }
  function Tray(props) {
    const [, refresh] = React.useReducer(value => value + 1, 0);
    React.useEffect(() => { listeners.add(refresh); return () => listeners.delete(refresh); }, []);
    const dims = RN.useWindowDimensions();
    const [box, setBox] = React.useState(null);
    const tray = React.createElement(original, props);
    const mode = config.mode;
    if (!config.pad || mode === 0 || dims.width <= dims.height) return tray;
    // Twitch's tray fills the height its container reserves, so every wrapper stretches too.
    const onLayout = e => {
      const w = Math.round(e.nativeEvent.layout.width), h = Math.round(e.nativeEvent.layout.height);
      if (w > 0 && h > 0 && (!box || box.w !== w || box.h !== h)) setBox({w: w, h: h});
    };
    if (mode === 1) {
      // As wide as the chat column, and taller than Twitch's keyboard-high space: it grows upward
      // over the chat (to about half the screen) so more rows of rewards fit.
      const width = Math.round(dims.width * config.chatFraction);
      const height = box ? Math.max(box.h, Math.round(dims.height * config.heightFraction)) : 0;
      // Twitch shows the points balance on the chat box's points button while this tray is open, but
      // this taller tray covers the chat box, so the balance is shown in the tray's header instead.
      const inner = box ? React.createElement(RN.View, {style: {
          position: 'absolute', right: 0, bottom: 0, width: width, height: height}}, tray, balanceBadge(props)) : null;
      return React.createElement(RN.View, {testID: 'tpk-points-shop-chat-width', onLayout: onLayout,
        style: {flex: 1, alignSelf: 'stretch'}}, inner);
    }
    const inner = box ? React.createElement(RN.View, {style: {
        position: 'absolute', width: box.w / SCALE, height: box.h / SCALE,
        left: -(box.w / SCALE - box.w) / 2, top: -(box.h / SCALE - box.h) / 2,
        transform: [{scale: SCALE}]}}, tray) : null;
    return React.createElement(RN.View, {testID: 'tpk-points-shop-small', onLayout: onLayout,
        style: {flex: 1, alignSelf: 'stretch', overflow: 'hidden'}}, inner);
  }
  module.ChannelPointsTray = Tray;
  Object.defineProperty(globalThis, '__TPKPointsShop', {value: {
    refresh() {
      const next = JSON.parse(__TPKPointsShopSettings());
      if (next.mode === config.mode && next.pad === config.pad && next.chatFraction === config.chatFraction && next.heightFraction === config.heightFraction) return true;
      config = next;
      listeners.forEach(refresh => refresh()); return true;
    }
  }});
  return true;
})()
)TPKPOINTS";

bool TPKNativePointsShopInstall(jsi::Runtime &runtime) {
    try {
        static BOOL pad;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad; });
        auto settings = jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "__TPKPointsShopSettings"), 0,
            [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *, size_t) -> jsi::Value {
                @autoreleasepool {
                    NSDictionary *value = @{@"mode": @(TPKPointsShopCurrentLayout()), @"pad": @(pad),
                                            @"chatFraction": @0.5, @"heightFraction": @0.55};
                    NSData *json = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
                    return jsi::Value(jsi::String::createFromUtf8(rt, (const uint8_t *)json.bytes, json.length));
                }
            });
        runtime.global().setProperty(runtime, "__TPKPointsShopSettings", std::move(settings));
        auto result = runtime.evaluateJavaScript(std::make_shared<TPKPointsShopBuffer>(pointsShopAdapter),
                                                 "twitchplusk-points-shop.js");
        return result.isBool() && result.getBool();
    } catch (...) { return false; }
}
