#import "Picker/tpK-native-emote-picker.h"

const char *TPKNativePickerSectionsScript(void) {
    // Twitch 32.3 prepends recents inside EmotePickerTray.
    return R"TPKPICKER(
(function () {
  const module = __r(4420), React = __r(74);
  const Tray = module?.EmotePickerTray;
  if (typeof Tray !== 'function' || typeof React?.createElement !== 'function') return false;
  if (Tray.tpkOrganizesPickerSets) return true;

  const widthCache = new WeakMap();
  const sortKeyCache = new WeakMap();
  let baseCollator = null;
  try {
    if (typeof Intl === 'object' && Intl && typeof Intl.Collator === 'function')
      baseCollator = new Intl.Collator(undefined, {sensitivity: 'base'});
  } catch (_) {}

  function widthGroup(emote) {
    if (!emote) return 0;
    const cached = widthCache.get(emote);
    if (cached !== undefined) return cached;
    const ratio = /^tpk_r(\d{3,4})_/.exec(emote.id)?.[1];
    const group = ratio >= 1500 ? 2 : ratio > 1200 ? 1 : 0;
    widthCache.set(emote, group);
    return group;
  }
  const wide = emote => widthGroup(emote) > 0;

  function sortKey(emote) {
    if (!emote) return '';
    const cached = sortKeyCache.get(emote);
    if (cached !== undefined) return cached;
    const key = (emote.token ?? '').toLocaleLowerCase();
    sortKeyCache.set(emote, key);
    return key;
  }

  function alphabetical(a, b) {
    const group = widthGroup(a) - widthGroup(b);
    if (group) return group;
    if (baseCollator) return baseCollator.compare(a?.token ?? '', b?.token ?? '');
    return sortKey(a).localeCompare(sortKey(b));
  }
  const jsxRuntime = __r(241), jsx = jsxRuntime?.jsx, jsxs = jsxRuntime?.jsxs;
  if (globalThis.__TPKPickerJSX || jsx?.tpkPicker) return true;
  const ui = React.createContext(null);
  let ticket = 0;
  const pending = new Map();
  globalThis.__TPKPickerSearchReply = (id, query) => {
    const reply = pending.get(id);
    pending.delete(id);
    reply?.(query);
  };
  const spans = new WeakMap();
  const wideTiles = new WeakMap();
  let gridEnabled = false;

  function gridEmotes(emotes) {
    if (!gridEnabled || !emotes?.some(wide)) return emotes;
    let rows, columns, next;
    return new Proxy(emotes, {
      get(target, key, receiver) {
        if (key === 'length' && next !== undefined) {
          const length = rows.length * columns;
          if (next >= length) next = undefined;
          return length;
        }
        if (key !== 'slice') return Reflect.get(target, key, receiver);
        return (start, end) => {
          if (start === 0 && Number.isInteger(end) && end >= 2) {
            if (columns !== end) {
              columns = end;
              rows = [[]];
              let used = 0;
              for (const emote of target) {
                const span = wide(emote) ? 2 : 1;
                if (used + span > columns) { rows.push([]); used = 0; }
                const item = span === 2 ? {...emote} : emote;
                if (span === 2) spans.set(item, 100);
                rows[rows.length - 1].push(item);
                used += span;
              }
            }
          } else if (next === undefined || start !== next || end - start !== columns) {
            return target.slice(start, end);
          }
          next = end;
          return rows[start / columns];
        };
      }
    });
  }

  function wideTile(original) {
    if (!wideTiles.has(original)) wideTiles.set(original, React.memo(function WideTile(props) {
      const tile = original.type(props);
      const boundary = tile?.props?.children;
      const children = boundary?.props?.children;
      const image = children?.[0];
      const direct = image?.props?.resizeMode === 'contain';
      const art = image?.props?.artStyle != null && image?.props?.emoteId === props.emote.id;
      if (tile?.props?.testID !== 'emote-tile-' + props.emote.id || (!direct && !art)) return tile;
      const width = spans.get(props.emote);
      const resized = direct
        ? React.cloneElement(image, {style: [image.props.style, {width: width - 12}]})
        : React.cloneElement(image, {artStyle: [image.props.artStyle, {width: width - 12}]});
      return React.cloneElement(tile, {style: [tile.props.style, {width}]},
        React.cloneElement(boundary, {style: [boundary.props.style, {width}]}, resized, ...children.slice(1)));
    }));
    return wideTiles.get(original);
  }

  function stripColon(node) {
    if (typeof node === 'string') return node.replace(/^:/, '');
    if (Array.isArray(node)) {
      for (let index = 0; index < node.length; index++) node[index] = stripColon(node[index]);
      return node;
    }
    if (node && typeof node === 'object' && node.props) {
      const child = node.props.children, next = stripColon(child);
      if (next !== child) {
        try { node.props.children = next; } catch (_) {}
      }
    }
    return node;
  }




  function PickerControl({type, input}) {
    const state = React.useContext(ui);
    if (input && input.testID === 'emote-preview-insert') input.tpkPicked = true;
    const original = jsx(type, input);
    if (!state) return original;
    if (input.testID === 'emote-nav-bar') {
      const buttons = input.children;
      if (!Array.isArray(buttons) || buttons.some(button => button?.props?.testID === 'tpk-picker-search')) return original;
      const index = buttons.findIndex(button => button?.props?.testID === 'emote-nav-backspace');
      const backspace = buttons[index];
      const artwork = backspace?.props?.children;
      const color = artwork?.props?.children?.props?.fillColor;
      if (artwork?.props?.testID !== 'emote-nav-backspace-artwork' || !artwork.type || color == null) return original;
      const View = artwork.type;
      const handle = Array.from({length: 8}, (_, step) => jsx(View, {style: {
        width: 3, height: 3, top: 10 + step, left: 10 + step, borderRadius: 1.5,
        borderWidth: 1.5, borderColor: color, position: 'absolute'
      }}, 'handle-' + step));
      const lens = jsx(View, {style: {width: 20, height: 20, position: 'relative'}, children: [
        jsx(View, {style: {width: 13, height: 13, top: 1, left: 1, borderWidth: 2.5,
          borderRadius: 6.5, borderColor: color, position: 'absolute'}}, 'ring'), ...handle
      ]});
      const search = React.cloneElement(backspace, {key: 'tpk-picker-search', testID: 'tpk-picker-search',
        accessibilityLabel: state.settings.searchTitle, onPress: state.search},
        React.cloneElement(artwork, {testID: undefined}, lens));
      return React.cloneElement(original, null, ...buttons.slice(0, index), search, ...buttons.slice(index));
    }
    const id = state.preview.current;
    if (!state.tiles.has(id)) return original;
    stripColon(input.children);
    const label = state.favorites.has(id) ? state.settings.removeFavorite : state.settings.addFavorite;
    const favorite = jsx(type, {...input, figure: undefined, testID: 'tpk-picker-favorite',
      accessibilityLabel: label, onPress: () => state.toggle(id), children: label});
    return React.createElement(React.Fragment, null, original, favorite);
  }

  const previewTiles = new WeakMap();
  function previewTile(original, type) {
    if (!previewTiles.has(type)) previewTiles.set(type, React.memo(function PreviewTile(props) {
      const state = React.useContext(ui);
      if (!state || !props.onLongPress) return React.createElement(type, props);
      return React.createElement(type, {...props, onLongPress: (...args) => {
        state.preview.current = state.tiles.has(props.emote.id) ? props.emote.id : null;
        props.onLongPress(...args);
      }});
    }));
    return previewTiles.get(type);
  }

  const EMPTY_ARRAY = [], EMPTY_SET = new Set(), EMPTY_MAP = new Map();

  function section(id, title, emotes) {
    return {id, title, emotes, category: 'other_subbed_channel', avatarURL: null, ownerLogin: null};
  }

  function settingsSignature(settings) {
    if (!settings) return '';
    const providers = [];
    for (const provider of settings.providers ?? []) providers.push(provider.id + ':' + provider.name);
    return [providers.join('|'), settings.recentsTitle, settings.mixedTitle, settings.favoritesTitle,
      settings.recentTitle, settings.searchTitle, settings.noResults,
      settings.addFavorite, settings.removeFavorite].join('\u0001');
  }

  function sectionsSignature(sections, channelID) {
    let h1 = 0x811c9dc5, h2 = 0x9e3779b9;
    function mix(value) {
      const text = value == null ? '' : String(value);
      for (let i = 0; i < text.length; i++) {
        const code = text.charCodeAt(i);
        h1 = Math.imul(h1 ^ code, 16777619);
        h2 = Math.imul(h2 ^ code, 2246822519);
      }
      h1 = Math.imul(h1 ^ 31, 16777619);
      h2 = Math.imul(h2 ^ 37, 2246822519);
    }
    const list = sections ?? [];
    mix(list.length);
    mix(channelID);
    for (const entry of list) {
      mix(entry?.id); mix(entry?.title); mix(entry?.category);
      mix(entry?.avatarURL); mix(entry?.ownerLogin);
      const emotes = entry?.emotes ?? [];
      mix(emotes.length);
      for (const emote of emotes) {
        mix(emote?.id); mix(emote?.token); mix(emote?.setID);
        mix(emote?.type); mix(emote?.assetType);
      }
    }
    return list.length + ':' + (h1 >>> 0) + ':' + (h2 >>> 0) + ':' + (channelID ?? '');
  }

  function favoritesSignature(ids) {
    return ids?.length ? ids.join('\u0001') : '';
  }

  if (typeof Proxy === 'function' && typeof jsx === 'function' && typeof React.cloneElement === 'function') {
    function pickerJSX(type, props, key) {
      if (props?.testID === 'emote-nav-bar' || props?.testID === 'emote-preview-insert')
        return props.tpkPicked ? jsx(type, props, key) : jsx(PickerControl, {type, input: props}, key);
      if (Number.isFinite(props?.gap) && type?.type?.name === 'EmoteRowComponent') {
        for (const emote of props.emotes) if (spans.has(emote)) spans.set(emote, 96 + props.gap);
      } else if (props?.emote && type?.type?.name === 'EmoteTileComponent') {
        type = previewTile(type, spans.has(props.emote) ? wideTile(type) : type);
      }
      return jsx(type, props, key);
    }
    const previewItem = child => child?.type === PickerControl && child.props.input?.testID === 'emote-preview-insert';
    function pickerJSXS(type, props, key) {
      const children = props?.children;
      if (Array.isArray(children) && children.length <= 5 && children.some(previewItem))
        return jsxs(type, {...props, children: children.filter(child => previewItem(child) || child?.props?.testID)}, key);
      return jsxs(type, props, key);
    }
    pickerJSX.tpkPicker = true;
    globalThis.__TPKPickerJSX = true;
    jsxRuntime.jsx = pickerJSX;
    if (typeof jsxs === 'function') jsxRuntime.jsxs = pickerJSXS;
    gridEnabled = jsxRuntime.jsx === pickerJSX;
  }

  function Picker(props) {
    const [query, setQuery] = React.useState('');
    const [, refresh] = React.useReducer(n => n + 1, 0);
    const preview = React.useRef(null), request = React.useRef(0);
    React.useEffect(() => () => { pending.delete(request.current); }, []);
    const {sections, channelID} = props;

    const sectionsToken = React.useMemo(() => sectionsSignature(sections, channelID), [sections, channelID]);
    const index = sections?.findIndex(entry => entry.id === 'global') ?? -1;
    const global = sections?.[index];
    const prefix = 'tpk-picker-' + channelID + '-';
    const synthetic = emote => emote.id?.startsWith('tpk_r') && emote.setID?.startsWith('tpk-picker-');
    const hasSets = channelID && global?.emotes?.some(synthetic);
    const needsSettings = hasSets || (gridEnabled && props.recents?.some(wide));
    const settings = needsSettings ? __TPKReadPickerSettings() : null;
    const settingsToken = settingsSignature(settings);

    const recents = React.useMemo(
      () => settings ? gridEmotes(props.recents) : props.recents,
      [props.recents, settingsToken]);

    const base = React.useMemo(() => {
      if (!hasSets) return null;
      const twitch = global.emotes.filter(emote => !synthetic(emote));
      const native = sections.slice();
      if (twitch.length) native[index] = {...global, emotes: twitch};
      else native.splice(index, 1);

      const sets = new Map(), claimed = new Set(twitch.map(emote => emote.token));
      for (const emote of global.emotes) {
        if (!synthetic(emote) || !emote.setID.startsWith(prefix)) continue;
        if (!sets.has(emote.setID)) sets.set(emote.setID, []);
        sets.get(emote.setID).push(emote);
      }

      const channel = [], worldwide = [];
      for (const provider of settings?.providers ?? []) {
        for (const [scope, label, destination] of [['c', 'Channel', channel], ['g', 'Global', worldwide]]) {
          const id = prefix + provider.id + '-' + scope;
          const emotes = (sets.get(id) ?? []).filter(emote => {
            if (claimed.has(emote.token)) return false;
            claimed.add(emote.token);
            return true;
          });
          if (emotes.length) destination.push(section(id, provider.name + ' ' + label, emotes));
        }
      }

      const extra = [...channel, ...worldwide];
      const ordered = settings?.mixedTitle && extra.length
        ? [section(prefix + 'mixed', settings.mixedTitle, extra.flatMap(group => group.emotes).sort(alphabetical))]
        : extra.map(group => ({...group, emotes: group.emotes.sort(alphabetical)}));
      const regular = ordered.map(group => ({...group, emotes: gridEmotes(group.emotes)}));
      const tiles = new Map(extra.flatMap(group => group.emotes.map(emote => [emote.id, emote])));
      return {native, sets, claimed, extra, ordered, regular, tiles, ids: [...tiles.keys()]};
    }, [sectionsToken, channelID, settingsToken, hasSets, prefix]);

    const favoriteIds = settings && base
      ? (__TPKPickerCatalog(base.ids, 'favorites', '') ?? EMPTY_ARRAY) : EMPTY_ARRAY;
    const favoritesToken = favoritesSignature(favoriteIds);
    const favorites = React.useMemo(
      () => favoritesToken ? new Set(favoriteIds) : EMPTY_SET,
      [favoritesToken]);

    const favoriteSection = React.useMemo(() => {
      if (!settings || !base || !favorites.size) return EMPTY_ARRAY;
      const emotes = [];
      for (const id of favorites) {
        const emote = base.tiles.get(id);
        if (emote) emotes.push(emote);
      }
      if (!emotes.length) return EMPTY_ARRAY;
      emotes.sort(alphabetical);
      return [section(prefix + 'favorites', settings.favoritesTitle, gridEmotes(emotes))];
    }, [favorites, base, settingsToken, prefix]);

    const moveRecents = Boolean((favoriteSection.length || settings?.recentsTitle) && recents?.length);
    const moved = React.useMemo(() => {
      if (!settings || !moveRecents) return EMPTY_ARRAY;
      return [{id: 'recents', title: settings.recentTitle ?? settings.recentsTitle,
        category: 'frequently_used', emotes: recents}];
    }, [moveRecents, recents, settingsToken]);

    const results = React.useMemo(() => {
      if (!query || !settings || !base) return null;
      return __TPKPickerCatalog(base.ids, 'search', query)
        .map(id => base.tiles.get(id)).filter(emote => emote);
    }, [query, base, settingsToken]);

    const shown = React.useMemo(() => {
      if (!settings || !base) return EMPTY_ARRAY;
      if (results) return [section(prefix + 'results', results.length ? settings.searchTitle : settings.noResults,
        gridEmotes(results))];
      return settings.recentsTitle ? [...base.regular, ...moved] : [...moved, ...base.regular];
    }, [results, base, moved, settingsToken, prefix]);

    const value = React.useMemo(() => ({
      settings, tiles: base?.tiles ?? EMPTY_MAP, favorites, preview,
      toggle(id) { __TPKPickerCatalog([id], 'toggle', ''); refresh(); },
      search() {
        pending.delete(request.current);
        request.current = ++ticket;
        pending.set(request.current, setQuery);
        __TPKPickerPrompt(query, request.current);
      }
    }), [settingsToken, base, favorites, query]);

    const visibleFavorites = React.useMemo(
      () => query ? EMPTY_ARRAY : favoriteSection,
      [query, favoriteSection]);
    const traySections = React.useMemo(
      () => base ? [...visibleFavorites, ...shown, ...base.native] : EMPTY_ARRAY,
      [visibleFavorites, shown, base]);
    const trayRecents = React.useMemo(
      () => (query || moveRecents) ? EMPTY_ARRAY : recents,
      [query, moveRecents, recents]);

    if (!hasSets) return React.createElement(Tray, {...props, recents});
    if (!settings) return React.createElement(Tray, {...props, sections: base.native, recents});
    return React.createElement(ui.Provider, {value}, React.createElement(Tray, {...props,
      recents: trayRecents, sections: traySections}));
  }

  const host = props => React.createElement(Picker, {...props, key: props.channelID});
  host.tpkOrganizesPickerSets = true;
  module.EmotePickerTray = host;
  return module.EmotePickerTray === host;
})()
)TPKPICKER";
}
