#import "Chat/Emote/tpK-chat-emotes.h"
#import "Core/tpK-core-manager.h"
#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Settings/tpK-chat-appearance-config.h"
#include <string>
#include <vector>
#include <functional>
#include <charconv>
#include <cstdint>
#include <cmath>
#define JSI_EXPORT __attribute__((visibility("hidden")))
#include <jsi/jsi.h>

namespace jsi = facebook::jsi;

// IRC ranges count Unicode code points, not UTF-8 bytes or UTF-16 units.
namespace TPKChatIRC {
using Resolve = std::function<std::string(const std::string &, const std::string &, const std::string &)>;
static bool Number(const std::string &text, size_t &value) {
    if (text.empty()) return false;
    auto result = std::from_chars(text.data(), text.data() + text.size(), value);
    return result.ec == std::errc() && result.ptr == text.data() + text.size();
}
static bool Space(uint32_t c) {
    return c == 32 || (c >= 9 && c <= 13) || c == 0x85 || c == 0xa0 || c == 0x1680 ||
        (c >= 0x2000 && c <= 0x200a) || c == 0x2028 || c == 0x2029 || c == 0x202f || c == 0x205f || c == 0x3000;
}
static bool Decode(const std::string &s, size_t &offset, uint32_t &c) {
    unsigned char lead = s[offset++];
    c = lead;
    if (lead < 128) return true;
    unsigned count = lead >= 0xc2 && lead <= 0xdf ? 1 : lead >= 0xe0 && lead <= 0xef ? 2 :
        lead >= 0xf0 && lead <= 0xf4 ? 3 : 0;
    if (!count || offset + count > s.size()) return false;
    c = lead & ((1u << (6 - count)) - 1);
    for (unsigned i = 0; i < count; ++i) {
        unsigned char next = s[offset++];
        if ((next & 0xc0) != 0x80) return false;
        c = (c << 6) | (next & 0x3f);
    }
    return c >= (count == 1 ? 0x80u : count == 2 ? 0x800u : 0x10000u) &&
        c <= 0x10ffff && !(c >= 0xd800 && c <= 0xdfff);
}

using Positions = std::vector<std::pair<size_t, size_t>>;

template <typename Match>
static bool MatchEmotes(const std::string &body, const std::string &channel, const std::string &room,
                        const Positions &occupied, const Resolve &resolve, Match match) {
    size_t offset = 0, codepoint = 0, tokenByte = 0, tokenPoint = 0;
    bool token = false;
    auto finish = [&] {
        if (!token) return;
        token = false;
        for (const auto &range : occupied)
            if (tokenPoint <= range.second && codepoint > range.first) return;
        std::string id = resolve(channel, room, body.substr(tokenByte, offset-tokenByte));
        if (!id.empty()) match(id, tokenPoint, codepoint - 1);
    };
    while (offset < body.size()) {
        size_t before = offset;
        uint32_t c;
        if (!Decode(body, offset, c)) return false;
        if (Space(c)) {
            size_t after = offset; offset = before; finish(); offset = after;
        } else if (!token) { token = true; tokenByte = before; tokenPoint = codepoint; }
        ++codepoint;
    }
    finish();
    return true;
}
static std::string Line(const std::string &line, const Resolve &resolve) {
    if (line.empty() || line.size() > 65536 || line[0] != '@') return line;
    size_t tagsEnd = line.find(' '), cursor = tagsEnd;
    if (tagsEnd == std::string::npos) return line;
    while (cursor < line.size() && line[cursor] == ' ') ++cursor;
    if (cursor < line.size() && line[cursor] == ':') {
        cursor = line.find(' ', cursor);
        if (cursor == std::string::npos) return line;
        while (cursor < line.size() && line[cursor] == ' ') ++cursor;
    }
    size_t commandEnd = line.find(' ', cursor);
    if (commandEnd == std::string::npos) return line;
    std::string command = line.substr(cursor, commandEnd - cursor);
    if (command != "PRIVMSG" && command != "USERNOTICE") return line;
    cursor = commandEnd + 1;
    size_t targetEnd = line.find(' ', cursor);
    if (targetEnd == std::string::npos || line[cursor] != '#' || targetEnd == cursor + 1) return line;
    std::string channel = line.substr(cursor + 1, targetEnd - cursor - 1);
    size_t bodyStart = line.find(" :", targetEnd);
    if (bodyStart == std::string::npos) return line;
    bodyStart += 2;
    std::string body = line.substr(bodyStart), emotes, room;
    size_t emoteStart = std::string::npos, emoteLength = 0;
    for (size_t start = 1; start < tagsEnd;) {
        size_t end = line.find(';', start);
        if (end == std::string::npos || end > tagsEnd) end = tagsEnd;
        std::string tag = line.substr(start, end - start);
        if (tag.compare(0, 7, "emotes=") == 0) {
            if (emoteStart != std::string::npos) return line;
            emotes = tag.substr(7); emoteStart = start + 7; emoteLength = end - emoteStart;
        } else if (tag.compare(0, 8, "room-id=") == 0) room = tag.substr(8);
        start = end + 1;
    }
    Positions occupied;
    for (size_t start = 0; start < emotes.size();) {
        size_t end = emotes.find('/', start);
        if (end == std::string::npos) end = emotes.size();
        size_t colon = emotes.find(':', start);
        if (colon == std::string::npos || colon >= end) return line;
        for (size_t pos = colon + 1; pos < end;) {
            size_t comma = emotes.find(',', pos);
            if (comma == std::string::npos || comma > end) comma = end;
            size_t dash = emotes.find('-', pos), first = 0, last = 0;
            if (dash == std::string::npos || dash >= comma || !Number(emotes.substr(pos, dash-pos), first) ||
                !Number(emotes.substr(dash+1, comma-dash-1), last) || first > last) return line;
            occupied.emplace_back(first, last); pos = comma + 1;
        }
        start = end + 1;
    }
    // ACTION positions are relative to the displayed body, as in native parsePrivmsgLine.
    if (body.compare(0, 8, "\001ACTION ") == 0 && body.back() == '\001') body = body.substr(8, body.size()-9);
    std::string additions;
    if (!MatchEmotes(body, channel, room, occupied, resolve, [&](const std::string &id, size_t first, size_t last) {
        if (!additions.empty()) additions += '/';
        additions += id + ':' + std::to_string(first) + '-' + std::to_string(last);
    })) return line;
    if (additions.empty()) return line;
    if (!emotes.empty()) additions = emotes + '/' + additions;
    std::string result = line;
    if (emoteStart == std::string::npos) result.insert(tagsEnd, ";emotes=" + additions);
    else result.replace(emoteStart, emoteLength, additions);
    return result;
}
static std::string Frame(const std::string &text, const Resolve &resolve) {
    if (text.size() > 1048576) return text;
    std::string output;
    size_t start = 0;
    while (start < text.size()) {
        size_t end = text.find('\n', start);
        if (end == std::string::npos) end = text.size();
        size_t contentEnd = end > start && text[end-1] == '\r' ? end-1 : end;
        output += Line(text.substr(start, contentEnd-start), resolve);
        output.append(text, contentEnd, end-contentEnd);
        if (end < text.size()) output += '\n';
        start = end + 1;
    }
    return output;
}
} // namespace TPKChatIRC

static BOOL ProviderURL(NSURL *url) {
    return TPKEmoteImageProviderURL(url);
}

@protocol TPKChatSocketURL <NSObject>
- (NSURL *)url;
@end

static TPKChatIRC::Resolve TPKChatEmoteResolver(void) {
    TPKManager *manager = TPKManager.sharedManager;
    NSString *login = manager.currentChannelName.lowercaseString, *channelID = manager.currentChannelTwitchID;
    TPKEmoteCatalogView *view = TPKEmoteCatalog.sharedCatalog.view;
    BOOL channelMatches = channelID.length && [view.activeChannelID isEqualToString:channelID];
    NSInteger resolution = TPKChatAppearanceConfig.sharedConfig.emoteImageResolution;
    NSMutableDictionary<NSString *, NSString *> *resolved = [NSMutableDictionary dictionary];
    return [=](const std::string &channel, const std::string &room, const std::string &word) {
        NSString *target = [NSString stringWithUTF8String:channel.c_str()];
        NSString *roomID = [NSString stringWithUTF8String:room.c_str()];
        if (!login.length || ![login isEqualToString:target.lowercaseString] ||
            (roomID.length && ![channelID isEqualToString:roomID])) return std::string();
        NSString *name = [[NSString alloc] initWithBytes:word.data() length:word.size() encoding:NSUTF8StringEncoding];
        if (resolved[name]) return std::string(resolved[name].UTF8String);
        TPKEmoteDescriptor *emote = [view resolveEmoteNamed:name];
        if (!emote || (emote.scope != TPKEmoteScopeGlobal && !channelMatches)) return std::string();
        NSURL *image = [emote imageURLForResolution:resolution];
        if (!ProviderURL(image) || image.absoluteString.length > 1024) return std::string();
        NSString *identifier = TPKChatEmoteIdentifier(image, emote.nativeSize);
        resolved[name] = identifier;
        return std::string(identifier.UTF8String);
    };
}

id TPKChatEmotesReceive(id socket, id message) {
    @autoreleasepool {
    if (!TPKChatAppearanceConfig.sharedConfig.nativeEmotesEnabled) return message;
    NSURL *url = [socket isKindOfClass:NSURLRequest.class] ? [(NSURLRequest *)socket URL] :
        [socket respondsToSelector:@selector(url)] ? [(id<TPKChatSocketURL>)socket url] : nil;
    if (![url isKindOfClass:NSURL.class] || ![@[@"irc-ws.chat.twitch.tv", @"irc.chat.twitch.tv"] containsObject:url.host.lowercaseString]) return message;
    BOOL binary = [message isKindOfClass:NSData.class];
    NSString *text = binary ? [[NSString alloc] initWithData:message encoding:NSUTF8StringEncoding] :
        [message isKindOfClass:NSString.class] ? message : nil;
    if (!text.length) return message;
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    std::string original((const char *)bytes.bytes, bytes.length);
    @try {
        std::string enriched = TPKChatIRC::Frame(original, TPKChatEmoteResolver());
        if (enriched == original) return message;
        NSData *data = [NSData dataWithBytes:enriched.data() length:enriched.size()];
        return binary ? data : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    } @catch (__unused NSException *exception) { return message; }
    }
}

static const char *localEmotesAdapter = R"TPKOWN(
(function (enrich) {
  const prototype = __r(3866).TMICommands?.prototype;
  const original = prototype?.raiseChatOrAction;
  if (typeof original !== 'function') return false;
  if (original.tpkLocalEmotes) return true;

  function addEmotes(event) {
    const message = event?.message, user = message?.user, emotes = user?.emotes;
    if (event?.sentByCurrentUser !== true || typeof event.channel !== 'string' ||
        typeof message?.body !== 'string' || !emotes || typeof emotes !== 'object') return event;
    const positions = [];
    for (const range of Object.values(emotes)) {
      if (!Number.isSafeInteger(range?.startIndex) || !Number.isSafeInteger(range?.endIndex)) return event;
      positions.push(range.startIndex, range.endIndex);
    }
    const added = enrich(message.body, event.channel, positions);
    if (!added) return event;
    return {...event, message: {...message, user: {...user, emotes: {...emotes, ...added}}}};
  }

  function raiseChatOrAction(...args) {
    const events = this.events, raise = events?.raise;
    if (typeof raise !== 'function') return original.apply(this, args);
    const scoped = Object.create(this, {events: {value: Object.create(events, {raise: {value: function (type, event, ...rest) {
      if (type === 'chat' || type === 'action') {
        try { event = addEmotes(event); } catch (_) {}
      }
      return raise.call(events, type, event, ...rest);
    }}})}});
    return original.apply(scoped, args);
  }
  raiseChatOrAction.tpkLocalEmotes = true;
  prototype.raiseChatOrAction = raiseChatOrAction;
  return prototype.raiseChatOrAction === raiseChatOrAction;
})
)TPKOWN";

static void TPKLogLocalEmotesOnce(BOOL &logged, NSString *message) {
    TPKManager *manager = TPKManager.sharedManager;
    if (logged || !manager.logsEnabled || !manager.logChat) return;
    logged = YES;
    [manager log:@"[Chat] 🧪 Native chat: %@", message];
}

bool TPKChatLocalEmotesInstall(jsi::Runtime &runtime) {
    try {
        auto install = runtime.evaluateJavaScript(std::make_shared<jsi::StringBuffer>(localEmotesAdapter),
                                                  "twitchplusk-chat-local-emotes.js");
        if (!install.isObject()) return false;
        auto installer = std::move(install).getObject(runtime);
        if (!installer.isFunction(runtime)) return false;
        auto enrich = jsi::Function::createFromHostFunction(runtime,
            jsi::PropNameID::forAscii(runtime, "addLocalEmoteRanges"), 3,
            [loggedSend = NO, loggedMatch = NO](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args,
                                               size_t count) mutable -> jsi::Value {
                if (count != 3 || !args[0].isString() || !args[1].isString() || !args[2].isObject())
                    return jsi::Value::undefined();
                @autoreleasepool {
                    if (!TPKChatAppearanceConfig.sharedConfig.nativeEmotesEnabled) return jsi::Value::undefined();
                    @try {
                        TPKLogLocalEmotesOnce(loggedSend, @"outgoing chat event received");
                        auto body = args[0].getString(rt).utf8(rt);
                        auto channel = args[1].getString(rt).utf8(rt);
                        if (!channel.empty() && channel.front() == '#') channel.erase(0, 1);
                        auto ranges = args[2].getObject(rt);
                        if (body.empty() || body.size() > 65536 || !ranges.isArray(rt)) return jsi::Value::undefined();
                        auto flat = std::move(ranges).getArray(rt);
                        const size_t size = flat.size(rt);
                        if (size % 2 || size > 256) return jsi::Value::undefined();
                        TPKChatIRC::Positions occupied;
                        for (size_t i = 0; i < size; i += 2) {
                            auto first = flat.getValueAtIndex(rt, i);
                            auto last = flat.getValueAtIndex(rt, i + 1);
                            if (!first.isNumber() || !last.isNumber()) return jsi::Value::undefined();
                            const double lo = first.getNumber(), hi = last.getNumber();
                            if (!(lo >= 0 && lo <= hi && hi < body.size()) ||
                                std::trunc(lo) != lo || std::trunc(hi) != hi) return jsi::Value::undefined();
                            occupied.emplace_back(static_cast<size_t>(lo), static_cast<size_t>(hi));
                        }
                        jsi::Object additions(rt);
                        bool found = false;
                        const bool valid = TPKChatIRC::MatchEmotes(body, channel, "", occupied, TPKChatEmoteResolver(),
                            [&](const std::string &id, size_t first, size_t last) {
                                jsi::Object range(rt);
                                range.setProperty(rt, "startIndex", static_cast<double>(first));
                                range.setProperty(rt, "endIndex", static_cast<double>(last));
                                range.setProperty(rt, "id", jsi::String::createFromUtf8(rt, id));
                                additions.setProperty(rt, std::to_string(first).c_str(), std::move(range));
                                found = true;
                            });
                        if (valid && found) {
                            TPKLogLocalEmotesOnce(loggedMatch, @"outgoing chat emote ranges added");
                            return std::move(additions);
                        }
                    } @catch (__unused NSException *exception) {}
                    return jsi::Value::undefined();
                }
            });
        auto result = std::move(installer).getFunction(runtime).call(runtime, enrich);
        return result.isBool() && result.getBool();
    } catch (...) { return false; }
}
