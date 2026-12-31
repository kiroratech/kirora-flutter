@preconcurrency import Flutter
import Foundation
#if !KIRORA_BUNDLED
@_spi(Wrapper) import Kirora
#endif

/// The in-app message and inbox calls of the plugin's channel, and what the SDK tells Dart about
/// them. Used on the main thread only.
final class InAppCalls {
    private let channel: FlutterMethodChannel
    private var eventRegistration: KiroraListenerRegistration?
    private var inboxRegistration: KiroraListenerRegistration?

    init(channel: FlutterMethodChannel) {
        self.channel = channel
    }

    /// False when `method` is something else.
    func handle(_ method: String, _ args: [String: Any], _ kirora: Kirora, _ result: @escaping FlutterResult) -> Bool {
        let messageId = args["messageId"] as? String ?? ""
        switch method {
        case "setInAppEvents":
            listen(kirora, events: args["events"] as? Bool == true, inbox: args["inbox"] as? Bool == true)
            result(nil)
        case "pauseInApp":
            kirora.pauseInApp()
            result(nil)
        case "resumeInApp":
            kirora.resumeInApp()
            result(nil)
        case "openInbox":
            kirora.openInbox()
            result(nil)
        case "closeInbox":
            kirora.closeInbox()
            result(nil)
        case "setColorScheme":
            kirora.setColorScheme(Self.colorSchemeFromWire(args["colorScheme"]) ?? .system)
            result(nil)
        case "setLanguage":
            kirora.setLanguage(args["language"] as? String)
            result(nil)
        case "setInboxTheme":
            kirora.setInboxTheme(Self.themeFromWire(args["theme"]))
            result(nil)
        case "getInboxMessages":
            result(kirora.getInboxMessages().map(Self.toWire))
        case "openInboxMessage":
            kirora.openInboxMessage(messageId, button: (args["button"] as? String).flatMap(KiroraInboxButtonType.init(rawValue:)))
            result(nil)
        case "showMessage":
            let campaignId = args["campaignId"] as? String ?? ""
            KiroraFlutterPlugin.answerOrFail(result) { try await kirora.showMessage(campaignId) }
        case "fetchNextInboxPage":
            KiroraFlutterPlugin.answerOrFail(result) { try await kirora.fetchNextInboxPage() }
        // These three start outside the task, so they keep their order, with logout() too.
        case "markInboxMessageRead":
            let change = kirora.startMarkInboxMessageRead(messageId, read: args["read"] as? Bool != false)
            KiroraFlutterPlugin.answerOrFail(result) { try await change.value }
        case "markAllInboxMessagesRead":
            let change = kirora.startMarkAllInboxMessagesRead()
            KiroraFlutterPlugin.answerOrFail(result) { try await change.value }
        case "deleteInboxMessage":
            let change = kirora.startDeleteInboxMessage(messageId)
            KiroraFlutterPlugin.answerOrFail(result) { try await change.value }
        default:
            return false
        }
        return true
    }

    /// Before the client is destroyed. Dart's listeners start over with the next one.
    func removeListeners() {
        eventRegistration?.remove()
        inboxRegistration?.remove()
        eventRegistration = nil
        inboxRegistration = nil
    }

    /// Tells Dart about the app's own actions.
    func actionHandler() -> @MainActor @Sendable (KiroraInAppAction) -> Void {
        let channel = self.channel
        return { action in
            channel.invokeMethod("inAppAction", arguments: [
                "action": action.action,
                "value": KiroraFlutterPlugin.orNull(action.value),
                "messageId": action.messageId,
                "dispatchId": action.dispatchId,
            ] as [String: Any])
        }
    }

    private func listen(_ kirora: Kirora, events: Bool, inbox: Bool) {
        let channel = self.channel
        if !events {
            eventRegistration?.remove()
            eventRegistration = nil
        } else if eventRegistration == nil {
            eventRegistration = kirora.addInAppListener { event in
                channel.invokeMethod("inAppEvent", arguments: [
                    "type": event.kind.rawValue,
                    "messageId": event.messageId,
                    "dispatchId": event.dispatchId,
                    "componentId": KiroraFlutterPlugin.orNull(event.componentId),
                    "reason": KiroraFlutterPlugin.orNull(event.reason),
                    "extras": event.extras,
                ] as [String: Any])
            }
        }
        if !inbox {
            inboxRegistration?.remove()
            inboxRegistration = nil
        } else if inboxRegistration == nil {
            // Attaching tells Dart the inbox as it is now.
            inboxRegistration = kirora.addInboxListener { change in
                channel.invokeMethod("inboxChanged", arguments: [
                    "unreadCount": change.unreadCount,
                    "messages": change.messages.map(InAppCalls.toWire),
                    "hasMore": change.hasMore,
                ] as [String: Any])
            }
        }
    }

    private static func toWire(_ message: KiroraInboxMessage) -> [String: Any] {
        [
            "messageId": message.messageId,
            "dispatchId": message.dispatchId,
            "title": message.title,
            "body": KiroraFlutterPlugin.orNull(message.body),
            "iconUrl": KiroraFlutterPlugin.orNull(message.iconUrl),
            "imageUrl": KiroraFlutterPlugin.orNull(message.imageUrl),
            "actionUrl": KiroraFlutterPlugin.orNull(message.actionUrl),
            "buttons": (message.buttons ?? []).map { ["title": $0.title, "url": $0.url] },
            "sentAt": Int64(message.sentAt.timeIntervalSince1970 * 1000),
            "read": message.read,
            "deletable": message.deletable,
        ]
    }

    /// Dart's `KiroraColorScheme`. Nil when it isn't set.
    static func colorSchemeFromWire(_ value: Any?) -> KiroraColorScheme? {
        (value as? String).flatMap(KiroraColorScheme.init(rawValue:))
    }

    /// Dart's `KiroraInboxTheme`. The SDK checks the values and logs any it leaves out.
    static func themeFromWire(_ value: Any?) -> KiroraInboxTheme? {
        guard let theme = value as? [String: Any] else { return nil }
        let colors = theme["colors"] as? [String: [String: String]] ?? [:]
        return KiroraInboxTheme(
            colors: colors.mapValues { KiroraInboxTheme.Color(light: $0["light"] ?? "", dark: $0["dark"] ?? "") },
            fontFamily: theme["fontFamily"] as? String,
            baseFontSize: theme["baseFontSize"] as? Int,
            borderRadius: theme["borderRadius"] as? Int,
            shadow: (theme["shadow"] as? String).flatMap(KiroraInboxTheme.Shadow.init(rawValue:)),
            mode: colorSchemeFromWire(theme["mode"])
        )
    }
}
