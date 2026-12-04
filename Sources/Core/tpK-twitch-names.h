#ifndef TPK_TWITCH_NAMES_H
#define TPK_TWITCH_NAMES_H

#define TPK_TWITCH_PLAYER_CLASS                 @"IVSPlayer"
#define TPK_TWITCH_PLAYER_VIEW_CLASS            @"IVSPlayerView"

#define TPK_TWITCH_CHAT_INPUT_VIEW              @"_TtC6Twitch13ChatInputView"
#define TPK_TWITCH_CHAT_INPUT_VIEW_ALT          @"Twitch.ChatInputView"
#define TPK_TWITCH_POINTS_BUTTON                @"_TtC6Twitch23ChannelPointsChatButton"
#define TPK_TWITCH_POINTS_BUTTON_ALT            @"Twitch.ChannelPointsChatButton"
#define TPK_TWITCH_POINTS_BUTTON_ACTION         @"handleChannelPointsButtonTapped"
#define TPK_TWITCH_THEATER_METADATA_VIEW        @"_TtC6Twitch19TheaterMetadataView"
#define TPK_TWITCH_THEATER_METADATA_VIEW_ALT    @"Twitch.TheaterMetadataView"
#define TPK_TWITCH_UPDATE_PROMPT                @"_TtC6Twitch29AppUpdatePromptViewController"
#define TPK_TWITCH_UPDATE_PROMPT_ALT            @"Twitch.AppUpdatePromptViewController"

#define TPK_TWITCH_RN_CHAT_AREA_ID              @"chat-area"
#define TPK_TWITCH_RN_CLAIMABLE_CHEST_ID        @"channel-points-claimable-chest"

#define TPK_TWITCH_GQL_URL                      @"https://gql.twitch.tv/gql"
#define TPK_TWITCH_GQL_CLAIM_DROP_OPERATION     @"DropsPage_ClaimDropRewards"
#define TPK_TWITCH_GQL_CLAIM_DROP_HASH          @"a455deea71bdc9015b78eb49f4acfbce8baa7ccbedd28e549bb025bd0f751930"
#define TPK_TWITCH_GQL_INVENTORY_OPERATION      @"Inventory"
#define TPK_TWITCH_GQL_INVENTORY_HASH           @"09acb7d3d7e605a92bdfdcc465f6aa481b71c234d8686a9ba38ea5ed51507592"
#define TPK_TWITCH_GQL_PINNED_FIELD             @"pinnedChatMessages"

#define TPK_TWITCH_EVENT_PIN                    @"pin-message"
#define TPK_TWITCH_EVENT_PIN_UPDATE             @"update-message"
#define TPK_TWITCH_EVENT_UNPIN                  @"unpin-message"
#define TPK_TWITCH_EVENT_AUTOMOD                @"automod_caught_message"
// The iPad app's own drop claim (TwitchGraphQLAPI.framework, ClaimDropRewardsMutation).
#define TPK_TWITCH_GQL_IOS_CLAIM_DROP_OPERATION  @"ClaimDropRewards"
#define TPK_TWITCH_GQL_IOS_CLAIM_DROP_HASH       @"7820e39e2fbf8bb65f6d19a8a147841e3f0123f1be38af0046e49086639bc279"
#define TPK_TWITCH_EVENT_DROP_CLAIM             @"drop-claim"

#define TPK_7TV_EVENTS_URL                      @"wss://events.7tv.io/v3?app=twitchplusk&version=2.0.1"
#define TPK_7TV_BRIDGE_URL                      @"https://7tv.io/v3/bridge/event-api"
#define TPK_7TV_EMOTE_SET_URL_FORMAT            @"https://7tv.io/v3/emote-sets/%@"
#define TPK_7TV_USER_URL_FORMAT                 @"https://7tv.io/v3/users/twitch/%@"
#define TPK_FFZ_BADGES_URL                      @"https://api.frankerfacez.com/v1/badges/ids"
#define TPK_CHATTERINO_BADGES_URL               @"https://api.chatterino.com/badges"

#endif
