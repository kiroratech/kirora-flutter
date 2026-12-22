/// In-app messages in this app. On by default, following the workspace's setting.
class KiroraInAppOptions {
  const KiroraInAppOptions({this.enabled = true, this.startPaused = false});

  /// No in-app messages and no inbox in this app.
  static const off = KiroraInAppOptions(enabled: false);

  final bool enabled;

  /// Shows no message until `resumeInApp()`, so nothing covers a splash screen.
  final bool startPaused;
}

/// An app action a message ran, for `KiroraOptions.handleInAppAction`.
class KiroraInAppAction {
  const KiroraInAppAction({required this.action, this.value, required this.messageId, required this.dispatchId});

  /// The name agreed with whoever writes the messages, such as `open_chat`.
  final String action;

  /// The detail sent with it, if any.
  final String? value;
  final String messageId;
  final String dispatchId;

  @override
  String toString() => 'KiroraInAppAction($action, messageId: $messageId)';
}

/// What happened to an in-app message.
enum KiroraInAppEventType {
  /// It has been in view for a second, or the user used it sooner.
  shown,

  /// The user used a part of it that does something: see [KiroraInAppEvent.componentId].
  clicked,

  /// The user closed it, or it closed by itself.
  dismissed,

  /// It can't be shown, or it closed because it failed: see [KiroraInAppEvent.reason].
  failed,
}

/// What `onInAppEvent` hears. Never holds the message's content or the user's answers.
class KiroraInAppEvent {
  const KiroraInAppEvent({
    required this.type,
    required this.messageId,
    required this.dispatchId,
    this.componentId,
    this.reason,
    this.extras = const {},
  });

  final KiroraInAppEventType type;
  final String messageId;
  final String dispatchId;

  /// The part the user used, for [KiroraInAppEventType.clicked].
  final String? componentId;

  /// `invalid`, `htmlFailed` or `unsupported`, for [KiroraInAppEventType.failed].
  final String? reason;

  /// Keys and words set on the message for the app's own code.
  final Map<String, String> extras;

  @override
  String toString() => 'KiroraInAppEvent(${type.name}, messageId: $messageId)';
}

/// A button on an inbox message.
class KiroraInboxMessageButton {
  const KiroraInboxMessageButton({required this.title, required this.url});

  final String title;
  final String url;
}

/// Which of an inbox message's buttons the user pressed: the first is primary, the second secondary.
enum KiroraInboxButtonType { primary, secondary }

/// An inbox message, for an app that draws its own list. Show the whole [title] and [body], and
/// offer Delete only where [deletable] is true.
class KiroraInboxMessage {
  const KiroraInboxMessage({
    required this.messageId,
    required this.dispatchId,
    required this.title,
    this.body,
    this.iconUrl,
    this.imageUrl,
    this.actionUrl,
    this.buttons = const [],
    required this.sentAt,
    this.read = false,
    this.deletable = false,
  });

  final String messageId;
  final String dispatchId;
  final String title;
  final String? body;

  /// A small square image beside the title.
  final String? iconUrl;

  /// A wide picture under the words.
  final String? imageUrl;

  /// Where the message goes when opened. Open it with `openInboxMessage`, which also reports it.
  final String? actionUrl;
  final List<KiroraInboxMessageButton> buttons;
  final DateTime sentAt;
  final bool read;
  final bool deletable;

  @override
  String toString() => 'KiroraInboxMessage($messageId, read: $read)';
}

/// The inbox, as `onInboxChange` hears it.
class KiroraInboxState {
  const KiroraInboxState({this.unreadCount = 0, this.messages = const [], this.hasMore = false});

  /// For the whole inbox, not only the messages loaded so far.
  final int unreadCount;

  /// Newest first.
  final List<KiroraInboxMessage> messages;

  /// Whether `fetchNextInboxPage()` has older messages to load.
  final bool hasMore;

  @override
  String toString() => 'KiroraInboxState(unreadCount: $unreadCount, messages: ${messages.length}, hasMore: $hasMore)';
}

/// A colour as hex text (`#rgb`, `#rrggbb` or `#rrggbbaa`) for light and dark mode.
class KiroraInboxColor {
  /// The same colour in both modes.
  const KiroraInboxColor(String hex)
      : light = hex,
        dark = hex;

  const KiroraInboxColor.modes({required this.light, required this.dark});

  final String light;
  final String dark;
}

enum KiroraInboxShadow { none, small, large }

enum KiroraInboxMode { system, light, dark }

/// Restyles Kirora's inbox button, panel and list. A value left out keeps the workspace's own.
/// Never changes in-app messages.
class KiroraInboxTheme {
  const KiroraInboxTheme({
    this.colors = const {},
    this.fontFamily,
    this.baseFontSize,
    this.borderRadius,
    this.shadow,
    this.mode = KiroraInboxMode.system,
  });

  /// By the theme's names: `background`, `text`, `accent`, `buttonText`, `error`.
  final Map<String, KiroraInboxColor> colors;

  /// A font the native app knows. A font declared only in `pubspec.yaml` isn't one.
  final String? fontFamily;

  /// 12 to 20.
  final int? baseFontSize;

  /// 0 to 64.
  final int? borderRadius;
  final KiroraInboxShadow? shadow;

  /// For an app with its own dark mode switch.
  final KiroraInboxMode mode;
}

// Between Dart and the native SDKs. Not exported.

Map<String, Object?>? inboxThemeToWire(KiroraInboxTheme? theme) => theme == null
    ? null
    : {
        'colors': {
          for (final e in theme.colors.entries) e.key: {'light': e.value.light, 'dark': e.value.dark},
        },
        'fontFamily': theme.fontFamily,
        'baseFontSize': theme.baseFontSize,
        'borderRadius': theme.borderRadius,
        'shadow': theme.shadow?.name,
        'mode': theme.mode.name,
      };

KiroraInAppAction? inAppActionFromWire(Object? value) {
  if (value is! Map || value['action'] is! String) return null;
  return KiroraInAppAction(
    action: value['action'] as String,
    value: _text(value['value']),
    messageId: _text(value['messageId']) ?? '',
    dispatchId: _text(value['dispatchId']) ?? '',
  );
}

KiroraInAppEvent? inAppEventFromWire(Object? value) {
  if (value is! Map) return null;
  final type = KiroraInAppEventType.values.where((t) => t.name == value['type']).firstOrNull;
  if (type == null) return null;
  final extras = value['extras'];
  return KiroraInAppEvent(
    type: type,
    messageId: _text(value['messageId']) ?? '',
    dispatchId: _text(value['dispatchId']) ?? '',
    componentId: _text(value['componentId']),
    reason: _text(value['reason']),
    extras: extras is Map ? {for (final e in extras.entries) '${e.key}': '${e.value}'} : const {},
  );
}

KiroraInboxState inboxStateFromWire(Object? value) {
  if (value is! Map) return const KiroraInboxState();
  final unread = value['unreadCount'];
  return KiroraInboxState(
    unreadCount: unread is num ? unread.toInt() : 0,
    messages: inboxMessagesFromWire(value['messages']),
    hasMore: value['hasMore'] == true,
  );
}

List<KiroraInboxMessage> inboxMessagesFromWire(Object? value) => value is! List
    ? const []
    : List.unmodifiable([
        for (final m in value)
          if (m is Map && m['messageId'] is String)
            KiroraInboxMessage(
              messageId: m['messageId'] as String,
              dispatchId: _text(m['dispatchId']) ?? '',
              title: _text(m['title']) ?? '',
              body: _text(m['body']),
              iconUrl: _text(m['iconUrl']),
              imageUrl: _text(m['imageUrl']),
              actionUrl: _text(m['actionUrl']),
              buttons: [
                if (m['buttons'] case final List<Object?> buttons)
                  for (final b in buttons)
                    if (b is Map) KiroraInboxMessageButton(title: _text(b['title']) ?? '', url: _text(b['url']) ?? ''),
              ],
              sentAt: DateTime.fromMillisecondsSinceEpoch((m['sentAt'] as num?)?.toInt() ?? 0),
              read: m['read'] == true,
              deletable: m['deletable'] == true,
            ),
      ]);

String? _text(Object? value) => value is String ? value : null;
