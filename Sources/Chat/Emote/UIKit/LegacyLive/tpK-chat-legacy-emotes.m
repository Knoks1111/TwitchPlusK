#import "Chat/Emote/tpK-chat-emotes.h"
#import "Chat/SevenTV/tpK-7tv-native.h"

NSURLSessionWebSocketMessage *TPKChatEmotesReceiveLegacy(NSURLSessionWebSocketTask *task, NSURLSessionWebSocketMessage *message) {
    id original = message.type == NSURLSessionWebSocketMessageTypeString ? message.string : message.data;
    if (!original) return message;
    id painted = [task.originalRequest.URL.host hasSuffix:@"7tv.io"] ? original : TPKSevenTVNativeChatReceive(original);
    id enriched = TPKChatEmotesReceive(task.originalRequest ?: task.currentRequest, painted);
    if (enriched == painted && painted == original) return message;
    return [enriched isKindOfClass:NSString.class]
        ? [[NSURLSessionWebSocketMessage alloc] initWithString:enriched]
        : [[NSURLSessionWebSocketMessage alloc] initWithData:enriched];
}
