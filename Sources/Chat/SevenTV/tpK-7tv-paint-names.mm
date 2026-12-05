#import "Chat/SevenTV/tpK-7tv-native.h"
#import "Chat/SevenTV/tpK-7tv-paint-names.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/tpK-core-manager.h"
#import <ImageIO/ImageIO.h>

namespace jsi = facebook::jsi;

class TPKPaintNamesBuffer final : public jsi::Buffer {
    std::string text;
public:
    explicit TPKPaintNamesBuffer(const char *value) : text(value) {}
    size_t size() const override { return text.size(); }
    const uint8_t *data() const override { return (const uint8_t *)text.data(); }
};

// Module 3750 of the approved Twitch 32.3 bundle exports AuthorLabelPart, the chatter's name in a chat
// line ({displayName, login, color, fontSize, onPress, ...}; its Text has testID "chat-message-name").
// For chatters with a 7TV paint the name keeps Twitch's own Text (font, size, press handling) but each
// letter gets its own colour along the paint's gradient, so the name shows the gradient across it.
static const char *paintNamesAdapter = R"TPKPAINT(
(function () {
  if (globalThis.__TPKPaintNames) return true;
  const module = __r(3750), reactModule = __r(74), React = reactModule.default || reactModule;
  const original = module.AuthorLabelPart;
  if (typeof original !== 'function' || typeof React.cloneElement !== 'function') return false;
  const RN = __r(5);
  const cache = new Map();

  function hexToRgb(hex) {
    const v = parseInt(hex.slice(1), 16);
    return [(v >> 16) & 255, (v >> 8) & 255, v & 255];
  }
  function rgbToHex(c) {
    return '#' + c.map(x => Math.max(0, Math.min(255, Math.round(x))).toString(16).padStart(2, '0')).join('');
  }
  function parseColour(value) {
    if (typeof value !== 'string') return null;
    const v = value.trim();
    let m = /^#([0-9a-f]{6})/i.exec(v);
    if (m) return hexToRgb('#' + m[1]);
    m = /^rgba?\((\d+)\D+(\d+)\D+(\d+)/i.exec(v);
    return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null;
  }
  // Colour at position t (0..1): the stop colours (with their transparency) laid over the base colour —
  // the paint's own colour, or the chatter's Twitch colour — the way 7TV draws paints on its site.
  function colourAt(paint, t, base) {
    const stops = paint.s;
    if (paint.r) {
      const span = stops[stops.length - 1][0] || 1;
      t = (t % span + span) % span;
    }
    let a = stops[0], b = stops[stops.length - 1];
    if (t <= a[0]) b = a;
    else if (t >= b[0]) a = b;
    else for (let i = 0; i < stops.length - 1; i++) {
      if (t >= stops[i][0] && t <= stops[i + 1][0]) { a = stops[i]; b = stops[i + 1]; break; }
    }
    const f = b[0] > a[0] ? (t - a[0]) / (b[0] - a[0]) : 0;
    const ca = hexToRgb(a[1]), cb = hexToRgb(b[1]);
    const aa = a.length > 2 ? Number(a[2]) : 1, ab = b.length > 2 ? Number(b[2]) : 1;
    const alpha = aa + (ab - aa) * f;
    const c = ca.map((x, i) => x + (cb[i] - x) * f);
    const under = base || [255, 255, 255];
    return rgbToHex(c.map((x, i) => x * alpha + under[i] * (1 - alpha)));
  }
  // Letter i of n → position along the paint. Linear paints run along their angle (CSS degrees,
  // 90 = left to right); mostly-vertical ones still sweep a little so the name isn't one flat colour.
  function letterColours(paint, n, base) {
    const radial = String(paint.f).indexOf('RADIAL') >= 0;
    const angle = (Number(paint.a) === 0 ? 0 : (Number(paint.a) || 90)) * Math.PI / 180;
    const k = Math.sin(angle);
    const out = [];
    // Mostly vertical (CSS 0deg = bottom to top): across one line of text the colour hardly changes,
    // so the whole name takes the gradient's middle colour, as Chatterino shows it.
    if (!radial && Math.abs(k) < 0.5) {
      const mid = colourAt(paint, 0.5, base);
      for (let i = 0; i < n; i++) out.push(mid);
      return out;
    }
    for (let i = 0; i < n; i++) {
      const x = n > 1 ? i / (n - 1) : 0.5;
      let t = radial ? Math.abs(x - 0.5) * 2 : (k >= 0 ? x : 1 - x) * Math.abs(k) + (1 - Math.abs(k)) / 2;
      out.push(colourAt(paint, t, base));
    }
    return out;
  }
  function paintFor(login) {
    if (!login) return null;
    const json = __TPKPaintFor(String(login));
    if (!json) return null;
    let entry = cache.get(json);
    if (!entry) {
      try { entry = JSON.parse(json); } catch (e) { entry = null; }
      if (cache.size > 500) cache.clear();
      cache.set(json, entry);
    }
    return entry && entry.p && Array.isArray(entry.p.s) && entry.p.s.length ? entry : null;
  }
  function colourise(children, paint, base) {
    const list = React.Children.toArray(children);
    let total = 0;
    for (const child of list) if (typeof child === 'string') total += Array.from(child).length;
    if (!total) return null;
    const colours = letterColours(paint, total, base);
    let index = 0;
    const out = [];
    list.forEach((child, c) => {
      if (typeof child !== 'string') { out.push(child); return; }
      for (const ch of Array.from(child)) {
        out.push(React.createElement(RN.Text, {key: 'tpk' + c + '-' + index, style: {color: colours[index]}}, ch));
        index++;
      }
    });
    return out;
  }
  function shadowStyle(sh) {
    if (!sh) return null;
    return {textShadowColor: sh.c, textShadowRadius: Number(sh.r) || 0,
            textShadowOffset: {width: Number(sh.x) || 0, height: Number(sh.y) || 0}};
  }
  // One colour (all stops alike) → just recolour Twitch's Text; otherwise one span per letter.
  function apply(element, paint, sh, base) {
    if (!React.isValidElement(element)) return element;
    const props = element.props || {};
    if (props.testID === 'chat-message-name') {
      const angle = (Number(paint.a) === 0 ? 0 : (Number(paint.a) || 90)) * Math.PI / 180;
      const vertical = String(paint.f).indexOf('RADIAL') < 0 && Math.abs(Math.sin(angle)) < 0.5;
      const first = paint.s[0][1];
      const firstAlpha = paint.s[0].length > 2 ? paint.s[0][2] : 1;
      const flat = vertical || paint.s.every(stop => stop[1] === first && (stop.length > 2 ? stop[2] : 1) === firstAlpha);
      const extra = Object.assign({}, shadowStyle(sh));
      if (flat) {
        extra.color = colourAt(paint, vertical ? 0.5 : 0, base);
        return React.cloneElement(element, {key: element.key, style: [props.style, extra]});
      }
      const letters = colourise(props.children, paint, base);
      return letters ? React.cloneElement(element, {key: element.key, style: [props.style, extra]}, ...letters) : element;
    }
    if (props.children === undefined) return element;
    const kids = React.Children.map(props.children, child => apply(child, paint, sh, base));
    return React.cloneElement(element, {key: element.key}, ...(kids || []));
  }
  // ── Exact drawing with react-native-svg (module 1765), as the 7TV extension does with CSS ──
  // The name is drawn as SVG text: the base colour, then the paint (linear/radial gradient over the
  // name's box, or the paint's picture), all inside a filter that adds every one of the paint's shadows.
  let SVG = null;
  try { SVG = __r(1765); } catch (e) { SVG = null; }
  const svgReady = !!(SVG && (SVG.Svg || SVG.default) && SVG.Text && SVG.LinearGradient && SVG.Defs && SVG.Stop);
  let svgIds = 0;
  function rgbaOf(value) {
    const v = Number(value) >>> 0;
    return {r: (v >>> 24) & 255, g: (v >>> 16) & 255, b: (v >>> 8) & 255, a: (v & 255) / 255};
  }
  function cssColour(value) {
    const c = rgbaOf(value);
    return 'rgba(' + c.r + ',' + c.g + ',' + c.b + ',' + c.a.toFixed(3) + ')';
  }
  function hexOf(value) {
    const c = rgbaOf(value);
    return rgbToHex([c.r, c.g, c.b]);
  }
  function paintLayers(raw) {
    if (Array.isArray(raw.layers) && raw.layers.length) return raw.layers;
    const stops = Array.isArray(raw.stops) ? raw.stops : [];
    if (raw.function !== 'URL' && stops.length === 0) return [];
    return [{function: raw.function, stops: stops, angle: raw.angle || 0, shape: raw.shape, repeat: !!raw.repeat,
             image_url: raw.image_url || '', opacity: 1}];
  }
  // Same geometry as CSS linear-gradient(<angle>deg) / radial-gradient(<shape>) over the name's box
  // (box = x0,y0,w,h in SVG pixels), which is how the 7TV extension and Chatterino lay paints out.
  function gradientElement(layer, id, box) {
    const E = React.createElement;
    let stops = (layer.stops || []).filter(st => st && typeof st.color === 'number')
      .map(st => ({at: Math.max(0, Math.min(1, Number(st.at) || 0)), color: st.color}));
    if (stops.length < 2) return null;
    const opacity = layer.opacity == null ? 1 : Number(layer.opacity);
    let span = 1;
    if (layer.repeat) span = Math.max(0.01, stops[stops.length - 1].at);
    const stopEls = stops.map((st, i) => {
      const c = rgbaOf(st.color);
      return E(SVG.Stop, {key: i, offset: String(st.at / span), stopColor: rgbToHex([c.r, c.g, c.b]), stopOpacity: String(c.a * opacity)});
    });
    const spread = layer.repeat ? 'repeat' : 'pad';
    const cx = box.x + box.w / 2, cy = box.y + box.h / 2;
    if (layer.function === 'RADIAL_GRADIENT' && SVG.RadialGradient) {
      // farthest-corner: a circle reaches the corners; an ellipse keeps the box's proportions.
      if (String(layer.shape || 'circle').toLowerCase() === 'circle') {
        const r = Math.hypot(box.w, box.h) / 2 * span;
        return E(SVG.RadialGradient, {key: id, id: id, gradientUnits: 'userSpaceOnUse', cx: String(cx), cy: String(cy),
                                      r: String(r), fx: String(cx), fy: String(cy), spreadMethod: spread}, ...stopEls);
      }
      return E(SVG.RadialGradient, {key: id, id: id, cx: '0.5', cy: '0.5', r: String(Math.SQRT1_2 * span), fx: '0.5', fy: '0.5',
                                    spreadMethod: spread}, ...stopEls);
    }
    const rad = (Number(layer.angle) || 0) * Math.PI / 180;
    const dx = Math.sin(rad), dy = -Math.cos(rad);
    const half = (Math.abs(box.w * dx) + Math.abs(box.h * dy)) / 2;
    const x1 = cx - dx * half, y1 = cy - dy * half;
    const x2 = x1 + dx * half * 2 * span, y2 = y1 + dy * half * 2 * span;
    return E(SVG.LinearGradient, {key: id, id: id, gradientUnits: 'userSpaceOnUse', x1: String(x1), y1: String(y1),
                                  x2: String(x2), y2: String(y2), spreadMethod: spread}, ...stopEls);
  }
  // Image paints (often animated WebP): like the extension, the picture is stretched over the name's box
  // on top of the base colour and seen only through the letters. React Native's Image plays the
  // animation natively; the letter stencil is a mask layer added natively (testID "tpkpaint|…").
  // Every shadow wraps the stencil in one more View, so they stack like CSS drop-shadow filters.
  function imageName(text, url, raw, baseHex, font, metrics) {
    const E = React.createElement;
    if (!RN.Image || !RN.View || !globalThis.__TPKPaintMaskReady) return null;
    const width = Math.ceil(metrics[0]), ascent = metrics[1], descent = metrics[2];
    const shadows = (Array.isArray(raw.shadows) ? raw.shadows : []).filter(sh => sh && typeof sh.color === 'number');
    let pad = 1;
    for (const sh of shadows) pad = Math.max(pad, Math.ceil(Math.abs(Number(sh.x_offset) || 0) + Math.abs(Number(sh.y_offset) || 0) + (Number(sh.radius) || 0) * 2.5));
    pad = Math.min(pad, 24);
    const h = Math.ceil(ascent + descent), W = width + pad * 2, H = h + pad * 2;
    const pictureURL = String(url).replace(/^\/\//, 'https://');
    const spec = ['tpkpaint', font.family || '', font.size || 14, String(font.weight || '400'), pad, W, H, pictureURL.replace(/\|/g, '%7C'), text].join('|');
    const box = {position: 'absolute', left: pad, top: pad, width: width, height: h};
    let node = E(RN.View, {testID: spec, collapsable: false, pointerEvents: 'none', style: {width: W, height: H}},
      E(RN.View, {style: Object.assign({backgroundColor: baseHex}, box)}),
      E(RN.Image, {source: {uri: String(url).replace(/^\/\//, 'https://')}, resizeMode: 'stretch', fadeDuration: 0, style: box}));
    shadows.forEach((sh, i) => {
      node = E(RN.View, {key: 's' + i, collapsable: false, pointerEvents: 'none', style: {width: W, height: H, shadowColor: cssColour(sh.color), shadowOpacity: 1,
        shadowRadius: Math.max(0, Number(sh.radius) || 0), shadowOffset: {width: Number(sh.x_offset) || 0, height: Number(sh.y_offset) || 0}}}, node);
    });
    return E(RN.View, {collapsable: false, pointerEvents: 'none', style: {width: width, height: Math.ceil(ascent)}},
      E(RN.View, {collapsable: false, pointerEvents: 'none', style: {position: 'absolute', left: -pad, top: -pad, width: W, height: H}}, node));
  }
  function svgName(text, raw, baseHex, font) {
    const E = React.createElement;
    if (!RN.View) return null;
    const Root = SVG.Svg || SVG.default;
    const metrics = __TPKMeasureName(text, font.family || '', font.size || 14, String(font.weight || '400'));
    if (!metrics || !(metrics[0] > 0)) return null;
    const urlLayer = paintLayers(raw).find(l => l && l.function === 'URL' && l.image_url);
    if (urlLayer) {
      const animated = imageName(text, urlLayer.image_url, raw, baseHex, font, metrics);
      if (animated) return animated;
    }
    const width = metrics[0], ascent = metrics[1], descent = metrics[2];
    const shadows = (Array.isArray(raw.shadows) ? raw.shadows : []).filter(sh => sh && typeof sh.color === 'number');
    let pad = 1;
    for (const sh of shadows) pad = Math.max(pad, Math.ceil(Math.abs(Number(sh.x_offset) || 0) + Math.abs(Number(sh.y_offset) || 0) + (Number(sh.radius) || 0) * 2.5));
    pad = Math.min(pad, 24);
    const W = Math.ceil(width) + pad * 2, H = Math.ceil(ascent + descent) + pad * 2;
    const n = ++svgIds, fillId = 'tpkp' + n, filterId = 'tpkf' + n;
    const defs = [];
    const fills = [];
    paintLayers(raw).forEach((layer, i) => {
      const id = fillId + '_' + i;
      if (layer.function === 'URL' && layer.image_url && SVG.Pattern && SVG.Image) {
        defs.push(E(SVG.Pattern, {key: id, id: id, patternUnits: 'userSpaceOnUse', x: String(pad), y: String(pad),
                                  width: String(Math.ceil(width)), height: String(Math.ceil(ascent + descent))},
          E(SVG.Image, {href: {uri: String(layer.image_url).replace(/^\/\//, 'https://')}, x: '0', y: '0',
                        width: String(Math.ceil(width)), height: String(Math.ceil(ascent + descent)),
                        preserveAspectRatio: 'xMidYMid slice'})));
        fills.push(id);
      } else {
        const g = gradientElement(layer, id, {x: pad, y: pad, w: Math.ceil(width), h: Math.ceil(ascent + descent)});
        if (g) { defs.push(g); fills.push(id); }
      }
    });
    const hasFilter = shadows.length && SVG.Filter && SVG.FeGaussianBlur && SVG.FeOffset && SVG.FeFlood && SVG.FeComposite && SVG.FeMerge && SVG.FeMergeNode;
    if (hasFilter) {
      // CSS "filter: drop-shadow(a) drop-shadow(b) …" — each shadow is cast by everything drawn so far,
      // and a drop-shadow's blur length is the Gaussian's standard deviation.
      const parts = [];
      let current = 'SourceGraphic';
      shadows.forEach((sh, i) => {
        const c = rgbaOf(sh.color);
        parts.push(E(SVG.FeGaussianBlur, {key: 'b' + i, in: current, stdDeviation: String(Math.max(0, Number(sh.radius) || 0)), result: 'b' + i}));
        parts.push(E(SVG.FeOffset, {key: 'o' + i, in: 'b' + i, dx: String(Number(sh.x_offset) || 0), dy: String(Number(sh.y_offset) || 0), result: 'o' + i}));
        parts.push(E(SVG.FeFlood, {key: 'f' + i, floodColor: rgbToHex([c.r, c.g, c.b]), floodOpacity: String(c.a), result: 'f' + i}));
        parts.push(E(SVG.FeComposite, {key: 'c' + i, in: 'f' + i, in2: 'o' + i, operator: 'in', result: 's' + i}));
        parts.push(E(SVG.FeMerge, {key: 'm' + i, result: 'r' + i},
                     E(SVG.FeMergeNode, {key: 'n0', in: 's' + i}), E(SVG.FeMergeNode, {key: 'n1', in: current})));
        current = 'r' + i;
      });
      defs.push(E(SVG.Filter, {key: filterId, id: filterId, x: '-50%', y: '-50%', width: '200%', height: '200%',
                               filterUnits: 'objectBoundingBox'}, ...parts));
    }
    const textProps = {x: String(pad), y: String(pad + ascent), fontSize: String(font.size || 14),
                       fontFamily: font.family || undefined, fontWeight: font.weight ? String(font.weight) : undefined};
    const layersEls = [E(SVG.Text, Object.assign({key: 'base', fill: baseHex}, textProps), text)];
    fills.forEach(id => layersEls.push(E(SVG.Text, Object.assign({key: id, fill: 'url(#' + id + ')'}, textProps), text)));
    const group = E(SVG.G || React.Fragment, hasFilter ? {filter: 'url(#' + filterId + ')'} : {}, ...layersEls);
    // The name takes exactly its text's room in the line (width × ascent, bottom on the baseline);
    // the glow and the letters' descenders hang outside that box without pushing other text away.
    const drawing = E(Root, {width: W, height: H, pointerEvents: 'none', style: {position: 'absolute', left: -pad, top: -pad}},
                      E(SVG.Defs, null, ...defs), group);
    return E(RN.View, {collapsable: false, pointerEvents: 'none', style: {width: Math.ceil(width), height: Math.ceil(ascent)}}, drawing);
  }
  function fontOf(style) {
    const flat = (RN.StyleSheet && RN.StyleSheet.flatten) ? RN.StyleSheet.flatten(style) || {} : {};
    return {family: flat.fontFamily, size: flat.fontSize, weight: flat.fontWeight};
  }
  function applySvg(element, raw, baseHex) {
    if (!React.isValidElement(element)) return element;
    const props = element.props || {};
    if (props.testID === 'chat-message-name') {
      const parts = React.Children.toArray(props.children);
      const text = parts.filter(c => typeof c === 'string').join('');
      if (!text) return element;
      const drawn = svgName(text, raw, baseHex, fontOf(props.style));
      if (!drawn) return null;
      return React.cloneElement(element, {key: element.key}, drawn);
    }
    if (props.children === undefined) return element;
    let failed = false;
    const kids = React.Children.map(props.children, child => {
      const r = applySvg(child, raw, baseHex);
      if (r === null) failed = true;
      return r;
    });
    if (failed) return null;
    return React.cloneElement(element, {key: element.key}, ...(kids || []));
  }

  // Names on screen re-check their paint when 7TV news arrives (at most once a second) and redraw only
  // if it changed — so a chatter whose paint was announced after their message still gets it.
  const mounted = new Set();
  module.AuthorLabelPart = function TPKPaintedAuthorLabel(props) {
    const login = props && props.login;
    const json = login ? (__TPKPaintFor(String(login)) || '') : '';
    const [, redraw] = React.useReducer(v => (v + 1) % 1000000, 0);
    const seen = React.useRef(json);
    seen.current = json;
    React.useEffect(() => {
      if (!login) return undefined;
      const entry = {check() { if ((__TPKPaintFor(String(login)) || '') !== seen.current) redraw(); }};
      mounted.add(entry);
      return () => mounted.delete(entry);
    }, [login]);
    const rendered = original(props);
    // Anything unexpected in a paint keeps Twitch's own name instead of breaking the chat line.
    try {
      const found = json ? paintFor(login) : null;
      if (!found) return rendered;
      const base = parseColour(found.p.b) || parseColour(props && props.color) || [255, 255, 255];
      const noGlow = !!found.ng;
      if (svgReady && found.raw && globalThis.__TPKPaintMode !== 'letters') {
        const raw = noGlow ? Object.assign({}, found.raw, {shadows: []}) : found.raw;
        const baseHex = typeof raw.color === 'number' && (raw.color & 255) ? hexOf(raw.color) : rgbToHex(base);
        try {
          const drawn = applySvg(rendered, raw, baseHex);
          if (drawn) return drawn;
        } catch (e) {}
      }
      return apply(rendered, found.p, noGlow ? null : found.sh, base);
    } catch (e) {
      return rendered;
    }
  };
  Object.defineProperty(globalThis, '__TPKPaintNames', {value: {
    refresh() { mounted.forEach(entry => entry.check()); return true; }
  }});
  return true;
})()
)TPKPAINT";

static UIFont *TPKPaintFont(NSString *family, double size, NSString *weightText) {
    if (!(size > 4 && size < 100)) size = 14;
    NSDictionary *weights = @{@"100": @(UIFontWeightUltraLight), @"200": @(UIFontWeightThin), @"300": @(UIFontWeightLight),
                              @"400": @(UIFontWeightRegular), @"normal": @(UIFontWeightRegular), @"500": @(UIFontWeightMedium),
                              @"600": @(UIFontWeightSemibold), @"700": @(UIFontWeightBold), @"bold": @(UIFontWeightBold),
                              @"800": @(UIFontWeightHeavy), @"900": @(UIFontWeightBlack)};
    UIFontWeight weight = [weights[weightText ?: @"400"] doubleValue] ?: UIFontWeightRegular;
    UIFont *font = family.length ? [UIFont fontWithName:family size:size] : nil;
    return font ?: [UIFont systemFontOfSize:size weight:weight];
}

// Letter stencil for image paints: a View whose testID is "tpkpaint|family|size|weight|pad|W|H|text"
// gets a mask layer with the name's letters, so its animated picture shows only inside them.
static char tpkMaskKey;
static void (*tpkOriginalSetIdentifier)(id, SEL, NSString *);
static UIImage *TPKPaintMaskImage(NSString *spec) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 300; });
    UIImage *cached = [cache objectForKey:spec];
    if (cached) return cached;
    NSArray<NSString *> *parts = [spec componentsSeparatedByString:@"|"];
    if (parts.count < 9) return nil;
    NSString *text = [[parts subarrayWithRange:NSMakeRange(8, parts.count - 8)] componentsJoinedByString:@"|"];
    double pad = parts[4].doubleValue, width = parts[5].doubleValue, height = parts[6].doubleValue;
    if (!(width > 0 && height > 0 && width < 4000 && height < 400)) return nil;
    UIFont *font = TPKPaintFont(parts[1], parts[2].doubleValue, parts[3]);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(width, height)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [text drawAtPoint:CGPointMake(pad, pad) withAttributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.whiteColor}];
    }];
    if (image) [cache setObject:image forKey:spec];
    return image;
}
// The paint's picture, played natively: frames decoded once per picture and shown with a
// CAKeyframeAnimation on layer contents (runs in the render server, no per-frame work in the app).
static char tpkPictureKey, tpkBoxKey;
@interface TPKPaintPicture : NSObject
@property (nonatomic, copy) NSArray *frames;     // CGImageRef
@property (nonatomic, copy) NSArray<NSNumber *> *keyTimes;
@property (nonatomic) CFTimeInterval duration;
@property (nonatomic) NSUInteger bytes;
@end
@implementation TPKPaintPicture
@end
static NSCache<NSString *, TPKPaintPicture *> *tpkPictures;
static NSMutableDictionary<NSString *, NSHashTable<UIView *> *> *tpkPictureWaiting;

static double TPKFrameDelay(CGImageSourceRef source, size_t index) {
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, index, NULL));
    NSDictionary *gif = props[(__bridge NSString *)kCGImagePropertyGIFDictionary];
    NSDictionary *webp = props[(__bridge NSString *)kCGImagePropertyWebPDictionary];
    NSDictionary *png = props[(__bridge NSString *)kCGImagePropertyPNGDictionary];
    NSNumber *delay = gif[(__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime] ?: gif[(__bridge NSString *)kCGImagePropertyGIFDelayTime]
        ?: webp[(__bridge NSString *)kCGImagePropertyWebPUnclampedDelayTime] ?: webp[(__bridge NSString *)kCGImagePropertyWebPDelayTime]
        ?: png[(__bridge NSString *)kCGImagePropertyAPNGUnclampedDelayTime] ?: png[(__bridge NSString *)kCGImagePropertyAPNGDelayTime];
    double value = delay.doubleValue;
    return value < 0.011 ? 0.1 : value;   // same rule as browsers for 0 / tiny delays
}

// Memory: a name is ~100×20 pt, so frames are decoded small (≤ 320 px on the long side) and long
// animations keep at most 90 frames (every n-th frame, delays added up, so the speed stays the same).
static TPKPaintPicture *TPKDecodePicture(NSData *data) {
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    size_t count = CGImageSourceGetCount(source);
    if (count == 0 || count > 2000) { CFRelease(source); return nil; }
    size_t step = (count + 89) / 90;
    NSMutableArray *frames = [NSMutableArray array];
    NSMutableArray<NSNumber *> *starts = [NSMutableArray array];
    double total = 0;
    NSUInteger bytes = 0;
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                              (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
                              (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
                              (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @320};
    for (size_t i = 0; i < count; i += step) {
        CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, i, (__bridge CFDictionaryRef)options);
        if (!image) continue;
        bytes += CGImageGetBytesPerRow(image) * CGImageGetHeight(image);
        [frames addObject:(__bridge_transfer id)image];
        [starts addObject:@(total)];
        if (count == 1) total += 1;
        else for (size_t j = i; j < MIN(i + step, count); j++) total += TPKFrameDelay(source, j);
    }
    CFRelease(source);
    if (!frames.count || total <= 0) return nil;
    TPKPaintPicture *picture = [TPKPaintPicture new];
    picture.frames = frames;
    NSMutableArray<NSNumber *> *keyTimes = [NSMutableArray array];
    for (NSNumber *start in starts) [keyTimes addObject:@(start.doubleValue / total)];
    picture.keyTimes = keyTimes;
    picture.duration = total;
    picture.bytes = bytes;
    return picture;
}

static void TPKShowPicture(UIView *view, TPKPaintPicture *picture, CGRect box) {
    CALayer *layer = objc_getAssociatedObject(view, &tpkPictureKey);
    if (!layer) {
        layer = [CALayer layer];
        layer.contentsGravity = kCAGravityResize;   // stretched over the name, like the 7TV extension
        objc_setAssociatedObject(view, &tpkPictureKey, layer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.frame = box;
    layer.contents = picture.frames.firstObject;
    if (layer.superlayer != view.layer) [view.layer addSublayer:layer];
    else if (view.layer.sublayers.lastObject != layer) { [layer removeFromSuperlayer]; [view.layer addSublayer:layer]; }
    [layer removeAnimationForKey:@"tpkPaint"];
    if (picture.frames.count > 1) {
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
        animation.values = picture.frames;
        animation.keyTimes = picture.keyTimes;
        animation.calculationMode = kCAAnimationDiscrete;
        animation.duration = picture.duration;
        animation.repeatCount = HUGE_VALF;
        animation.removedOnCompletion = NO;
        animation.beginTime = 0;   // every name with this paint plays in step
        [layer addAnimation:animation forKey:@"tpkPaint"];
    }
    [CATransaction commit];
}

static void TPKHidePicture(UIView *view) {
    CALayer *layer = objc_getAssociatedObject(view, &tpkPictureKey);
    if (!layer) return;
    [layer removeAnimationForKey:@"tpkPaint"];
    [layer removeFromSuperlayer];
    objc_setAssociatedObject(view, &tpkPictureKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void TPKAttachPicture(UIView *view, NSString *url, CGRect box) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tpkPictures = [NSCache new];
        tpkPictures.countLimit = 30;
        tpkPictures.totalCostLimit = 24 * 1024 * 1024;   // decoded frames of all paint pictures together
        tpkPictureWaiting = [NSMutableDictionary dictionary];
    });
    if (!url.length || ![url hasPrefix:@"https://"]) { TPKHidePicture(view); return; }
    TPKPaintPicture *picture = [tpkPictures objectForKey:url];
    if (picture) { TPKShowPicture(view, picture, box); return; }
    objc_setAssociatedObject(view, &tpkBoxKey, [NSValue valueWithCGRect:box], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSHashTable<UIView *> *waiting = tpkPictureWaiting[url];
    BOOL loading = waiting != nil;
    if (!waiting) tpkPictureWaiting[url] = waiting = [NSHashTable weakObjectsHashTable];
    [waiting addObject:view];
    if (loading) return;
    NSURL *address = [NSURL URLWithString:url];
    if (!address) return;
    [[NSURLSession.sharedSession dataTaskWithURL:address completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        TPKPaintPicture *decoded = data.length ? TPKDecodePicture(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSHashTable<UIView *> *views = tpkPictureWaiting[url];
            [tpkPictureWaiting removeObjectForKey:url];
            TPKManager *manager = TPKManager.sharedManager;
            if (!decoded) {
                [manager log:@"[Chat] 🎨 7TV picture paint could not be read (%lu bytes, %@)", (unsigned long)data.length, error.localizedDescription ?: @"unknown format"];
                return;
            }
            [tpkPictures setObject:decoded forKey:url cost:decoded.bytes];
            static NSUInteger logged;
            if (logged++ < 5)
                [manager log:@"[Chat] 🎨 7TV picture paint playing: %lu frame(s), %.1fs loop, %lu KB", (unsigned long)decoded.frames.count, decoded.duration, (unsigned long)(decoded.bytes / 1024)];
            for (UIView *waitingView in views) {
                NSString *identifier = waitingView.accessibilityIdentifier;
                NSArray<NSString *> *parts = [identifier componentsSeparatedByString:@"|"];
                if (parts.count < 9 || ![parts[7] isEqualToString:url]) continue;   // view reused for someone else
                NSValue *savedBox = objc_getAssociatedObject(waitingView, &tpkBoxKey);
                if (savedBox) TPKShowPicture(waitingView, decoded, savedBox.CGRectValue);
            }
        });
    }] resume];
}

static void TPKPaintSetIdentifier(UIView *view, SEL selector, NSString *identifier) {
    tpkOriginalSetIdentifier(view, selector, identifier);
    if (!NSThread.isMainThread) return;
    BOOL ours = [identifier hasPrefix:@"tpkpaint|"];
    CALayer *existing = objc_getAssociatedObject(view, &tpkMaskKey);
    if (!ours) {
        TPKHidePicture(view);
        if (existing && view.layer.mask == existing) view.layer.mask = nil;
        if (existing) objc_setAssociatedObject(view, &tpkMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    UIImage *image = TPKPaintMaskImage(identifier);
    if (!image) return;
    CALayer *mask = existing ?: [CALayer layer];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.frame = CGRectMake(0, 0, image.size.width, image.size.height);
    mask.contents = (__bridge id)image.CGImage;
    mask.contentsScale = image.scale;
    view.layer.mask = mask;
    [CATransaction commit];
    objc_setAssociatedObject(view, &tpkMaskKey, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    static BOOL loggedMask;
    if (!loggedMask) { loggedMask = YES; [TPKManager.sharedManager log:@"[Chat] 🎨 7TV picture paint stencil applied"]; }
    NSArray<NSString *> *parts = [identifier componentsSeparatedByString:@"|"];
    double pad = parts[4].doubleValue, width = parts[5].doubleValue, height = parts[6].doubleValue;
    TPKAttachPicture(view, [parts[7] stringByReplacingOccurrencesOfString:@"%7C" withString:@"|"],
                     CGRectMake(pad, pad, width - pad * 2, height - pad * 2));
}
static void TPKPaintKeepMask(UIView *view) {
    CALayer *mask = objc_getAssociatedObject(view, &tpkMaskKey);
    if (!mask) return;
    if (view.layer.mask != mask) view.layer.mask = mask;
    CALayer *picture = objc_getAssociatedObject(view, &tpkPictureKey);
    if (picture && picture.superlayer == view.layer && view.layer.sublayers.lastObject != picture) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        CAAnimation *animation = [picture animationForKey:@"tpkPaint"];
        [picture removeFromSuperlayer];
        [view.layer addSublayer:picture];
        if (animation && ![picture animationForKey:@"tpkPaint"]) [picture addAnimation:animation forKey:@"tpkPaint"];
        [CATransaction commit];
    }
}
static void (*tpkOriginalInvalidateLayer)(id, SEL);
static void (*tpkOriginalLayoutSubviews)(id, SEL);
static void (*tpkOriginalFinalizeUpdates)(id, SEL, NSInteger);
static void TPKPaintInvalidateLayer(UIView *view, SEL selector) { tpkOriginalInvalidateLayer(view, selector); TPKPaintKeepMask(view); }
static void TPKPaintLayoutSubviews(UIView *view, SEL selector) { tpkOriginalLayoutSubviews(view, selector); TPKPaintKeepMask(view); }
static void TPKPaintFinalizeUpdates(UIView *view, SEL selector, NSInteger mask) { tpkOriginalFinalizeUpdates(view, selector, mask); TPKPaintKeepMask(view); }
// React Native resets layer.mask when it refreshes a view's layer, so the stencil is put back after.
static void TPKPaintHook(Class cls, SEL selector, IMP replacement, IMP *original) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return;
    *original = method_getImplementation(method);
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method)))
        method_setImplementation(method, replacement);
}
static bool TPKPaintMaskInstall(void) {
    static bool installed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"RCTViewComponentView");
        Method method = cls ? class_getInstanceMethod(cls, @selector(setAccessibilityIdentifier:)) : NULL;
        if (!method) return;
        tpkOriginalSetIdentifier = (void (*)(id, SEL, NSString *))method_getImplementation(method);
        if (!class_addMethod(cls, @selector(setAccessibilityIdentifier:), (IMP)TPKPaintSetIdentifier, method_getTypeEncoding(method)))
            method_setImplementation(method, (IMP)TPKPaintSetIdentifier);
        TPKPaintHook(cls, NSSelectorFromString(@"invalidateLayer"), (IMP)TPKPaintInvalidateLayer, (IMP *)&tpkOriginalInvalidateLayer);
        TPKPaintHook(cls, @selector(layoutSubviews), (IMP)TPKPaintLayoutSubviews, (IMP *)&tpkOriginalLayoutSubviews);
        TPKPaintHook(cls, NSSelectorFromString(@"finalizeUpdates:"), (IMP)TPKPaintFinalizeUpdates, (IMP *)&tpkOriginalFinalizeUpdates);
        installed = true;
    });
    return installed;
}

bool TPKSevenTVPaintNamesInstall(jsi::Runtime &runtime) {
    try {
        auto lookup = jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "__TPKPaintFor"), 1,
            [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
                if (count < 1 || !args[0].isString()) return jsi::Value::null();
                @autoreleasepool {
                    std::string login = args[0].getString(rt).utf8(rt);
                    NSString *json = TPKSevenTVNativePaintJSONForLogin([NSString stringWithUTF8String:login.c_str()] ?: @"");
                    if (!json) return jsi::Value::null();
                    NSData *bytes = [json dataUsingEncoding:NSUTF8StringEncoding];
                    return jsi::Value(jsi::String::createFromUtf8(rt, (const uint8_t *)bytes.bytes, bytes.length));
                }
            });
        runtime.global().setProperty(runtime, "__TPKPaintFor", std::move(lookup));
        // Width / ascent / descent of a name in the font Twitch's name Text uses.
        auto measure = jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "__TPKMeasureName"), 4,
            [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
                if (count < 4 || !args[0].isString()) return jsi::Value::null();
                @autoreleasepool {
                    NSString *text = [NSString stringWithUTF8String:args[0].getString(rt).utf8(rt).c_str()] ?: @"";
                    NSString *family = args[1].isString() ? [NSString stringWithUTF8String:args[1].getString(rt).utf8(rt).c_str()] : @"";
                    double size = args[2].isNumber() ? args[2].getNumber() : 14;
                    NSString *weightText = args[3].isString() ? [NSString stringWithUTF8String:args[3].getString(rt).utf8(rt).c_str()] : @"400";
                    UIFont *font = TPKPaintFont(family, size, weightText);
                    CGRect box = [text boundingRectWithSize:CGSizeMake(10000, 1000) options:NSStringDrawingUsesLineFragmentOrigin
                                                 attributes:@{NSFontAttributeName: font} context:nil];
                    jsi::Array out(rt, 3);
                    out.setValueAtIndex(rt, 0, jsi::Value(ceil(box.size.width)));
                    out.setValueAtIndex(rt, 1, jsi::Value(font.ascender));
                    out.setValueAtIndex(rt, 2, jsi::Value(-font.descender));
                    return jsi::Value(rt, out);
                }
            });
        runtime.global().setProperty(runtime, "__TPKMeasureName", std::move(measure));
        runtime.global().setProperty(runtime, "__TPKPaintMaskReady", jsi::Value(TPKPaintMaskInstall()));
        auto result = runtime.evaluateJavaScript(std::make_shared<TPKPaintNamesBuffer>(paintNamesAdapter),
                                                 "twitchplusk-7tv-paint-names.js");
        bool ok = result.isBool() && result.getBool();
        if (ok) TPKSevenTVNativeSetNameAdapterActive(YES);
        return ok;
    } catch (...) { return false; }
}
