# TwitchPlusK Changelog

This file keeps the cumulative release history of TwitchPlusK, with the newest release listed first.

## [2.0.7] (Twitch 32.3) - 2026-12-16

### Added

- Added support for Twitch 32.5.

- Added 7TV, BTTV, and FFZ emotes directly to Twitch’s native picker.

- Added inline previews for third-party emotes in the message composer, with their original proportions.

- Added separate channel and global categories for each provider, with an option to combine them into one Third-party Emotes section.

- Added two-cell tiles for wide emotes across all picker sections, including favorites, recents, and search results.

- Added alphabetic sorting within three width groups in third-party categories.

- Added a search button that finds emotes by name or alias, with an option to clear the search.

- Added a Favorites section and controls to add or remove emotes directly from the native picker.

- Added an option to place recently used emotes above or below third-party categories.

- Added an option to choose the default stream quality on Wi-Fi and cellular, in Settings → Content → Home & Playback.

- Added 7TV name paints and badges in chat, each with its own setting, off by default, at the bottom of Settings → Appearance → Emotes. [@Eiteatea9](https://github.com/Eiteatea9).

- Added an option for a full-width stream on iPhone and iPad, showing it larger in uncropped 16:9 in landscape; enabled by default in Settings → Appearance → Interface. [@Eiteatea9](https://github.com/Eiteatea9).

- The stream is no longer covered by the keyboard when the chat is open in landscape on iPhone and iPad. [@Eiteatea9](https://github.com/Eiteatea9).

- Added a blocker that hides Twitch's update prompt. [@Eiteatea9](https://github.com/Eiteatea9).

- Added emote suggestions while typing in chat, with Off, `:` and always modes in Settings → Appearance → Emotes, off by default. Suggestions stay open after inserting an emote for quick consecutive inserts and adapt to OLED Mode. [@Eiteatea9](https://github.com/Eiteatea9).

### Changed

- Rebuilt the settings to make them easier to maintain in the future, and changed the design.

- Moved the Tabs and Launch setting from Appearance to Content, at the top of the Home & Playback section.

- Combined the Local VAFT diagnostic toggle and log shortcut in one row. The log stays accessible when recording is off, with copy and clear actions inside the viewer.

- Reduced background work when in-app logs are disabled, including emote image metrics and Channel Points Auto Claim logging.

- Changed how the emote card opens when you tap an emote in chat. It uses Twitch’s native card flow instead of the Hermes patch. This change is not visible on screen, but it makes the card more stable across Twitch updates.

- Simplified the emote cache, catalog, and transport to make them lighter and simpler, leaving more of the work to Twitch and iOS instead of managing everything ourselves.

### Fixes

- Fixed the favorite star on third-party emote cards so it appears on repeated openings and displays without clipping.

- Fixed the cache size displayed in Advanced settings and let the Local VAFT help text wrap across lines.

- Reworked the emote menu on long press in the native picker: the emote name no longer shows a leading colon, and one Add or Remove favorite line sits below it.

- Fixed third-party emotes not appearing in the native emote picker when 7TV badges were enabled.

### Deleted

- Removed the custom emote picker, its chat button, and its layout and animation settings. Existing favorites carry over to the native picker.

- Removed emote compositions from the retired picker.

- Removed the workaround for the black gap behind the Liquid Glass tab bar, because Twitch now fixes it.

## [2.0.6] (Twitch 32.3) - 2026-12-02

### Added

- Added support for Twitch 32.3.

- Third-party emotes now render in messages you send in React Native live chat.

- Tap a third-party emote in React Native live chat to open its native card, preview it, check its provider and origin, or manage its favorite status.

### Changed

- Redesigned player feedback for volume, brightness, and rotation lock, with adaptive sizing and Liquid Glass on supported iOS versions.

- Removed a repetitive text-entry warning from the emote picker logs.

- Renamed the settings to “Hide Chat Banners” and “Rotation Lock” for clarity.

### Fixes

- Improved chat banner filtering across network paths, including Hype Trains.

- Fixed OLED backgrounds for settings tooltips.

- Fixed gray backgrounds in OLED mode on native sheets, including emote cards and the video quality menu.

- Fixed the black gap behind the tab bar on the React Native Home feed.

- Fixed the double outline on the settings back button by using the native button on iOS 26 and later.

### Deleted

- Removed the Liquid Glass toggle because Twitch now enables Liquid Glass by default.

## [2.0.5] (Twitch 32.0) - 2026-11-29

### Added

- Added an optional native Liquid Glass mode on iOS 26 and later, available in Tab Bar & Launch settings.

- Added individual controls for hiding chat banners, including pinned messages, Hype Trains, predictions, polls, subscription goals, and Drops.

### Changed

- Refined settings visual with rounder sections, wider switches, and an updated back button when Liquid Glass is off.

- Reworked Channel Points Auto Claim to react to Twitch’s bonus events.

- Simplified channel detection and reduced unnecessary work when opening streams.

- Rebuilt player controls, playback gestures, and rotation lock with simpler player detection and fewer view scans.

- Improved emote diagnostics with logs for catalog loading failures and dedicated Emote Proxy logs for images in native chat.

### Fixes

- Fixed slow loading of badges, emotes, and icons when joining a stream by registering AdBlock defaults only once per launch.

- Fixed a potential crash when opening the emote picker while subscription goals were hidden.

- Fixed the black gap behind the Liquid Glass tab bar on the React Native Home feed.

- Fixed channel detection when opening a React Native live stream from Search.

- Fixed the video stats panel disappearing when player controls auto-hide.

## [2.0.4] (Twitch 32.0) - 2026-11-17

The custom chat has been completely removed in favor of Twitch's native chat, with TwitchPlusK features integrated directly for a cleaner, more efficient experience. 7TV, BTTV, and FFZ emotes, the emote picker, first-time chatter highlighting, deleted-message display, and customizable event backgrounds alongside Twitch's built-in chat features.

### Added

- Added 7TV, BTTV, and FFZ emotes to React Native live chat, legacy live chat, and VOD chat, including wide and animated emotes.

- Added first-time chatter highlighting for the first message only, with a customizable color.

- Added separate switches for third-party chat emotes and the emote picker button in Appearance settings.

- Added the ability to read deleted messages directly in chat, with timeout durations, permanent ban labels, tap-to-reveal or always-visible content, and customizable dimming, strikethrough, and opacity.

- Added subtle OLED backgrounds to distinguish chat events, including subscriptions, gifts, raids, announcements, Cheers, watch streaks, and custom channel point rewards.

- Added customizable chat-event backgrounds by category.

- Added an optional custom background color for deleted messages.

- Added adjustable emote sizes, with a default height of 28 points.

- Added synchronized playback for repeated animated custom emotes in native chat.

### Changed

- Replaced the logo with a cleaner white design and refined its settings layout.

- Simplified emote loading, catalog management, and favorites handling while preserving existing behavior.

- Combined color selection and toggles on the same row for chat events and first-time chatter highlighting.

- Simplified Appearance settings and grouped portrait and landscape picker dimensions into a dedicated screen.

- Switched to Twitch's native chat on Twitch 32.0, keeping the TwitchPlusK emote picker and its button.

- Moved emote sizes, picker dimensions, first-message color, and deleted-message options to Appearance settings.

- Emote providers use a fixed 7TV > BTTV > FFZ priority.

- Reduced repeated emote lookups, unnecessary text allocations, and chat redraws.

- Improved emote caching and shared downloads to reduce repeated requests and speed up loading in chat and the picker.

- Reduced retained chat data and released inactive picker animations, with bounded caches and memory-pressure cleanup.

- Kept moderation data separate for each chat session, including messages delayed by Twitch.

- Simplified the emote pipeline and removed unused custom-renderer code.

- Renamed the Custom Chat diagnostic log category to Chat.

- Reduced UI scanning when hiding Twitch Turbo.

- Matched custom chat-event background transparency to first-time chatter highlighting.

### Fixes

- Fixed channel detection in VODs and legacy live chat.

- Fixed misleading emote-provider availability statuses in Diagnostics and updated the hook checklist for the current native chat and React Native integrations.

- Fixed inaccurate cached-emote counts and delayed counter updates in Advanced settings.

- Fixed a picker crash on keyboard frame changes after removing the old chat preview.

- Fixed unreliable startup selection for Home's Following, Live, and Clips pages, Browse's Categories and Live Channels pages, Activity, and Profile.

- Reduced excess spacing in first-time chatter highlights.

- Fixed partial emote matches: emote codes now require an exact, case-sensitive word match.

- Fixed wide emotes overlapping surrounding text by reserving their actual width.

- Improved loading when the same emote appears multiple times.

- Deleted-message status and revealed content now share one row and use Twitch's native font size.

- Preserved username and badge colors when dimming deleted messages.

### Deleted

- Removed obsolete legacy emote-cache migration code.

- Removed the custom chat renderer, its setting, dedicated reply/thread panels, and custom user-card bridge.

- Removed the size panel and chat preview from the emote picker.

- Removed unused translations.

- Removed obsolete emote provider-selection logic.

## [2.0.3] (Twitch 31.9) - 2026-11-08

### Added

- Added support for opening Twitch user cards by tapping usernames in custom chat.

### Fixes

- Fixed source update detection for releases targeting the same Twitch version by adding a TwitchPlusK-specific suffix to the IPA version (e.g. 31.9.20003) and incrementing its build number.

- Fixed the emote picker button missing when Twitch’s Bits button is unavailable: it now appears directly to the left of the native emote button.

## [2.0.2] (Twitch 31.9) - 2026-11-04

### New Features

- Added an [AltStore / SideStore / FlareStore source](https://raw.githubusercontent.com/Knoks1111/TwitchPlusK/main/update.json) to install TwitchPlusK and receive updates.

  ```text
  https://raw.githubusercontent.com/Knoks1111/TwitchPlusK/main/update.json
  ```

- Added Hide From Channels You Follow in the former Stories setting location and fixed custom chat initialization after installing React Native feed hooks.

- Redesigned Tab Bar & Launch settings with an interactive preview, drag-to-reorder tabs, and simpler visibility and launch-page controls.

### Added

- Added opt-in VAFT playback diagnostics for alternate-to-original HLS transitions, playlist continuity, IVS player progress and errors; no automatic recovery is applied.

### Changed

- Chat emote picker opens faster and smoother: catalog updates are batched into a single refresh, redundant rebuilds and forced layouts removed, and first-screen images pre-loaded before display.

- Local (VAFT) now uses asynchronous HLS transport with request cancellation and protection against callbacks after loading stops.

- Updated Keep Live Feed Playing for React Native, including the first-page preload and both watch-limit fields, while keeping its setting independent of AdBlock.

- Hardened Channel Resolver against false channel detections from preview playlists and stale responses, with chat-confirmed identities, stricter session checks, and dedicated logs.

### Fixes

- Fixed Local (VAFT) streams freezing with audio only or stopping completely during ad transitions: audio-only alternatives are excluded for video playback, missing resolutions no longer win quality selection, and source changes preserve increasing HLS sequence numbers, previously announced segments, initialization maps, discontinuity markers, and the original target duration.

- Fixed multiple chats being displayed at the same time when entering or leaving fullscreen: only the active chat stays visible.

- Fixed black areas and missing pinned messages or chat input after fullscreen and rotation: the TwitchPlusK emote button used to hide Twitch's bits button and pin itself with layout constraints, breaking the whole chat layout — it now sits on top without touching the native button or its layout.

- The Reply/Thread menu now closes automatically when the message is sent.

- Fixed 1440p streams not always showing up in Local (VAFT) mode.

- Startup proxy prewarm now probes the exact list for the active method (combo list in Proxy + Local, video list in Proxy-only) instead of both.

- Mention and emote insertion into the chatbox now goes through the normal iOS text pipeline instead of synthetic delegate calls (robustness, no visible change on its own).

- Fixed Auto Collect sometimes never restarting after its watcher stopped: channel detection now restarts on channel changes and only scans while a channel is actually detected, with a short grace period for brief chat hiccups.

- Added ad filtering before the Live feed preload reaches React Native to remove reserved ad slots; feed cleanup now covers Proxy, Local (VAFT), and Proxy + Local.

- Launch destinations now retry during startup and stop overriding the selected tab after manual navigation, while preserving hidden-tab mappings and the existing RN selection path.

- Restored custom chat and emote picker support for streams using Twitch’s old interface, alongside React Native support.

### Deleted

- Removed the Hide Twitch Stories setting and its UI/GraphQL hooks, following the reported removal of Stories from Twitch 31.9.

## [2.0.1] (Twitch 31.5) - 2026-10-11

### New Features

- Settings show the installed TwitchPlusK and Twitch versions below GitHub, plus the available update when there is one.

### Changed

- Built IPAs are now named `tpK-X-Twitch-Y.ipa`.

- Emote proxy defaults now use the combo list (RTE inside), proxy4 selected.

### Fixes

- A failed proxy check at startup no longer sticks around: it retries after 60s, and proxies get re-probed shortly after launch. Covers emotes and video.

- Emote proxy status now checks itself when you open settings.

## [2.0.0] (Twitch 31.5) - 2026-10-11

> Back up your settings from the transfer screen BEFORE updating: settings were reset for 2.0.0, and your old backup can be re-imported afterwards if needed.

Twitch 31.5 rebuilds large parts of the app in React Native, which broke a lot of TwitchPlusK features. This release brings everything back: chat, player, gestures, OLED mode, channel detection, auto-claim and more were reworked for the new architecture, alongside the usual round of fixes and polish. If you run into any issue, even a small one, please report it with as much detail as possible — it really helps.

### New Features

- Added a new Proxy + Local (VAFT) combo mode for networks blocking live or 1440p: relay proxy for access and quality, VAFT for local ad decisions, with its own separate proxy list.

- Chat announcements now render with colored side bars, a megaphone header and the full message body.

### Changed

- Settings: mixed-providers row and "All" tab now show the TwitchPlusK logo, player controls icons have their own colors with a tap icon for gestures, Chat custom labeled as debug with its info bubble removed, all popups now use the accent color, and the floating button is now black with a white outline and the TwitchPlusK logo.

- First message and mention highlights now sit flush against the accent bar, with no empty icon gap.

- Cleaned up the diagnostics screen so it accurately reports hook status on current Twitch versions.

- Removed the legacy _TtC6Twitch27AssetResourceLoaderDelegate hook (Twitch's old stream resource-loader class, long gone from the app) and its diagnostics entry — proxy adblocking now runs entirely through our own loader.

- Renamed all internal symbols, files and settings keys from 7TV/S7TV to TPK for the 2.0.0 codebase.

- Settings start fresh on this version (no automatic migration), but backups from older versions can still be imported from the settings transfer screen, with old keys translated automatically.

- Default video and emote proxy lists trimmed to the reliable endpoints, with the extra relays moved to the opt-in Proxy + Local combo list.

- Built IPAs are now named with both versions (`twitchplusk-vX-twitch-Y.ipa`) so the TwitchPlusK version is visible directly from the file name.

### Fixes

- Fixed player controls and overlays for Twitch 31.5: custom buttons appear in the video, the Lock bubble follows rotation while preserving its VOD placement, the stats panel stays draggable when controls hide, and Refresh reloads the active IVS stream URL.

- OLED mode stopped applying across most React Native surfaces after Twitch’s rendering changes; the targeted hooks were updated to restore the dark backgrounds.

- Twitch’s Bits button became a React Native component, breaking the old replacement; the new component is now replaced with the TwitchPlusK picker button.

- Twitch’s player rework broke gesture detection and re-enabled the swipe-down that opens the dock; detection was retargeted so brightness and volume respond again on the stream page, the dock swipe is blocked all the way down, and the value HUD now stays glued to the video through rotations.

- Fixed the TwitchPlusK entry not appearing in the native Twitch settings and causing crash.

- Fixed live channel detection on recent Twitch versions, restoring channel emotes, badges, and channel-dependent features.

- Restored live chat on recent Twitch versions with support for the React Native chat socket.

- Restored Channel Points auto-claim on recent Twitch versions by detecting the React Native claim chest and tapping it, with balance-change logging. If anything misbehaves, please send the Channel Points logs from TwitchPlusK Advanced settings.

- Fixed launch destinations for the Home section, currently the only part rebuilt in React Native.

- Chat stays pinned to the bottom when rotating the phone.

- Fixed the size-panel live chat preview not showing with the new chat, and touches on it no longer trigger the stream gestures behind it.

- Fixed the reply thread panel and the standalone reply preview not following the keyboard and rotation: both are now hosted inside the custom chat itself, so they track it automatically with no manual repositioning.

- Fixed the "new messages" pill rendering tiny with clipped text: it is now sized from the custom chat instead of the narrow text input.

- Fixed the size-panel live chat preview misplacing itself above the chat input: it now measures the settled input bar position before placing, so it no longer lands on the old position when the keyboard opens or the phone rotates.

## [1.0.8] (Twitch 31.0.2) - 2026-10-07

### New Features

- Added support for prefix-style video proxies (e.g. rte.net.ru) alongside Luminous, enabling 1440p playback with automatic auth token.

- Added an independent emote proxy for countries where 7TV, BTTV, or FFZ are blocked, with its own proxy selection.

- Added 4 new default video proxies.

## [1.0.7] (Twitch 31.0.2) - 2026-10-03

### New Features

- Emote picker height can now be set independently for portrait and landscape, each with its own adjustable range — so the picker stays compact in landscape and keeps a comfortable size in portrait.

- The size of the emotes in the picker can now be adjusted, with independent settings for portrait and landscape.

- Chat elements to hide now also removes the bar with the Subscribe and Gift Sub buttons, clearing up the top of the chat entirely.

### Fixes

- Fixed chat elements not being fully removed: hidden banners now detach from the interface instead of staying visible, subclasses are matched correctly.

## [1.0.6] (Twitch 31.0.2) - 2026-09-24

### New Features

- Added tab bar customization (Appearance → Interface → Tab Bar & Launch) to hide any tab (Home, Browse, Create, Activity or Profile) from Twitch's main bar, with the remaining tabs redistributing natively without flicker.

- Added grouped settings (Appearance → Interface → Chat elements to hide) to hide pinned messages and announcements, or creator goals and leaderboard banners.

- reduced the message display delay from 150 ms to 50 ms for faster updates.

### Changed

- Improved the custom launch screen and tab bar settings page: merged into a single page with a permanent description, Launch/Visible column headers, per-tab colored icons, and automatic remapping of the launch destination when its tab gets hidden.

- Removed unnecessary logs and cleaned up the Advanced settings category.

- Cleaned up the Diagnostics screen by removing duplicate entries and adding missing hook checks for channel resolution and player tools.

### Fixes

- Fixed various UI issues in the tab bar settings page (duplicate icons, wrong chevron color, alignment and text overflow).

- Fixed auto-lock crashes when leaving the app or entering Picture in Picture.

## [1.0.5] (Twitch 31.0.2) - 2026-09-15

### New Features

- Added a GitHub repository link to the settings.

- Added a dedicated TwitchPlusK logo, replacing the 7TV logo in the tweak’s own UI.

- Added in-app update notifications with a direct link to the latest release.

### Fixes

- Fixed orientation lock visual rotation visual bug and corrected the lock/unlock overlay position during rotation.

- Fixed the keyboard and word suggestions being invisible in OLED mode on iOS 27.

## [1.0.4] (Twitch 31.0.2) - 2026-09-13

### New Features

- Added a delay button to show latency and reload the stream.

- Added a movable Video Player Stats panel with key stream stats.

- Added volume and brightness gestures to the video player, with configurable sides, sensitivity and dead zone.

- Added fake brightness, allowing the screen to go below iOS minimum brightness down to -70%.

- Added custom chat support for VODs.

- Targeted subscription gifts are now supported in chat.

- Improved the visual design of subscription messages.

### Fixes

- Reworked channel detection for reliable rapid channel switching.

- Fixed player delay and stats buttons appearing on VODs.

- Fix Chat preview now shows all messages.

- Deleted messages keep their badges and visual effects.

- Fixed various bugs and stability issues across the app.

## [1.0.3] (Twitch 31.0.2) - 2026-09-05

### New Features

- Added native viewer cards to the custom chat: tap any username to open their Twitch profile card directly.

- Added native Twitch GIF support in the custom chat.

- Added a configurable GIF size option.

- Added custom Twitch chat support for the other native chat overlay.

- Reworked emote caching: emotes are now cached on demand instead of pre-caching every channel emote when joining a channel, reducing startup delays, network traffic, and unnecessary memory/disk usage.

### Fixes

- Fixed the fake chat preview opening unexpectedly or remaining visible after closing the picker.

- Fixed chat messages sometimes appearing partially cut off.

- Improved OLED support for SwiftUI-hosted screens and viewer cards, with instant black backgrounds.

- Fixed thread layout so the main message stays fully visible and replies remain accessible in portrait and landscape mode.

- Fixed 7TV PC favorites import compatibility with nested export formats and future format variations.

- Improved moderation messages in the custom chat with French and English support.

## [1.0.2] (Twitch 30.9) - 2026-08-31

### New Features

- Rebuilt the emote system around a unified 7TV, BTTV, and FFZ architecture.

- Added BTTV and FrankerFaceZ emote support.

- Added provider tabs with Channel and Global sections.

- Added an optional mixed mode displaying all providers together.

- Added 7TV Zero-Width emote compositions with multiple overlay layers.

- Added provider-aware favorites for 7TV, BTTV, and FFZ.

- Added configurable provider priority for duplicate emote names.

- Added a shared emote resolution setting from 1X to 4X.

- Added provider logos to the picker and emote previews.

- Added independent 7TV, BTTV, and FFZ API diagnostics.

- Added selectable default video proxies.

- Added two additional default video proxies.

- Added manual and automatic proxy status checks.

- Completely rebuilt Channel Points Auto Claim from scratch.

- Added Auto Claim status and checks to Diagnostics.

- Added a restart notice when enabling or disabling OLED mode.

### Changed

- Native Twitch emotes remain prioritized over external providers.

- Mixed mode now interleaves providers instead of grouping them separately.

- Emotes are sorted consistently by size in every picker category.

- Added picker opening options:
  - Favorites
  - 7TV Channel
  - BTTV Channel
  - FFZ Channel
  - Last Used
- Replaced animation toggles with a three-option selector:
  - Disabled
  - Enabled
  - Favorites only
- Auto Claim Channel Points now works with both Proxy and Local (VAFT) AdBlock modes. [@appletrapz](https://github.com/appletrapz).

- Removed the previous behavior that disabled Auto Claim when AdBlock was enabled.

- Improved provider-aware cache handling and legacy data migration.

- Improved custom chat compatibility with emote sizing and rendering options.

- Improved OLED mode support for chat, emote previews, threads, and replies.

- Extended OLED Mode to the iOS keyboard for a true-black keyboard experience.

### Fixes

- Fixed emotes missing from the picker because they were shared between providers.

- Fixed emotes failing to load on the first picker opening.

- Fixed picker freezes during provider loading.

- Fixed Zero-Width favorites saving only the first emote.

- Fixed Zero-Width compositions not being reinserted correctly from favorites.

- Fixed provider information missing from emote previews.

- Fixed cache counts showing fewer cached emotes than actually stored.

- Fixed stale proxy checks incorrectly reporting proxies as online.

- Fixed custom proxy entries not being removable.

- Fixed settings text and category headers jumping when changing options.

- Improved rendering consistency across normal chat, replies, threads, and previews.

- Added various fixes and improvements across the app.

## [1.0.1] (Twitch 30.9) - 2026-08-27

### New Features

- Added OLED Mode with a true-black interface for OLED displays.

- Added Custom Home Screen controls for tailoring the Twitch landing experience.

- Added options to hide Twitch Stories and Twitch Turbo.

- Added an option to keep live playback running while using Watch or Follow actions.

- Added Proxy and Local (VAFT) AdBlock engines.

- Added a tool for clearing cached emote data.

- Added TwitchPlusK settings export and import.

- Added runtime hook diagnostics to help identify compatibility issues after Twitch updates.

### Changed

- Expanded custom chat support for newer Twitch chat events.

- Reworked thread handling in custom chat.

- Redesigned the TwitchPlusK settings interface and improved its organization.

- Improved AdBlock integration and compatibility with runtime hooks.

### Fixed

- Fixed landscape-mode chat scrolling and layout issues.

- Fixed several custom chat and emote picker issues.

- Fixed choppy scrolling caused by AdBlock Swift runtime hooks, with thanks to [@appletrapz](https://github.com/appletrapz).

### Performance

- Improved emote picker responsiveness.

- Reduced chat lag and made scrolling smoother.

- Improved overall TwitchPlusK compatibility and safeguards for future Twitch updates.
