## 0.2.0 (unreleased)

- **In-app messages and the inbox.** Pop-ups, banners, full-screen messages, inline messages,
  tooltips and surveys, and an inbox with an unread count, for signed-in users on Android and iOS.
  - New widgets: `KiroraPlacement`, `KiroraElement`, `KiroraInboxButton` and `KiroraInbox`.
  - New options: `inApp`, `linkSchemes`, `allowCustomHtml`, `handleInAppAction`,
    `colorScheme`, `language` and `inboxTheme`.
  - New methods and streams: `showMessage`, `pauseInApp`, `resumeInApp`, `openInbox`, `closeInbox`,
    `setColorScheme`, `setLanguage`, `setInboxTheme`, `getInboxMessages`, `fetchNextInboxPage`,
    `openInboxMessage`, `markInboxMessageRead`, `markAllInboxMessagesRead`, `deleteInboxMessage`,
    `onInAppEvent` and `onInboxChange`.
  - **When you upgrade:** in-app messages are on by default and follow your workspace's setting. To
    keep them off in this app, set `inApp: KiroraInAppOptions.off`.
- `handleDeepLink` also gets the links in in-app and inbox messages.
- **iOS:** `identify()`, `logout()`, `track()` and `setPushConsent()` now take effect in the order
  you call them, even if you don't wait for each one. Before, an event tracked right after
  `logout()` could go to the user who was signing out.
- `setPushEnabled()` now saves the choice as soon as you call it, so closing the app can't lose it.
  If you call it several times without waiting, the last choice wins.
- **iOS:** an event no longer loses its properties when a string in them contains half an emoji, as
  `substring()` can leave. That half is now sent as `�`, on Android too.
- **Android:** a link now opens only a screen whose intent filter has the `BROWSABLE` category,
  including links from push notifications.
- **Android:** the SDK now includes Jetpack Compose, which it uses to draw messages.

## 0.1.0

- Initial release: events, screens, visits, consent and push for signed-in users on Android and
  iOS, wrapping the native Kirora SDKs (Android `io.kirora:android-sdk` 0.1.0, iOS `kirora-ios`
  0.1.0).
