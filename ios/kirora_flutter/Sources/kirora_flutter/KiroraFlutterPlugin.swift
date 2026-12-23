@preconcurrency import Flutter
import UIKit
import os.log
// Swift Package Manager links the Kirora package. CocoaPods builds the bundled SDK into this
// module (KIRORA_BUNDLED, set by the podspec), where its Wrapper SPI is visible without an import.
#if !KIRORA_BUNDLED
@_spi(Wrapper) import Kirora
#endif

/// The iOS side of `io.kirora.flutter/sdk`: forwards Dart's calls to the Kirora iOS SDK and the
/// SDK's questions (user tokens, deep links, foreground display) and taps back to Dart. The SDK
/// does the work; nothing here reimplements it. The same channel contract as the Android plugin.
public final class KiroraFlutterPlugin: NSObject, FlutterPlugin {
    private static let channelName = "io.kirora.flutter/sdk"

    private let channel: FlutterMethodChannel
    private var kirora: Kirora?
    private var tokenRequests: KiroraWrapper.TokenRequests?
    private var isListeningForTaps = false
    /// This engine set Kirora up, and has a client to end when it goes.
    private var configured = false
    /// False when the app's `logLevel` is `none`.
    private var logsErrors = true
    /// Read for its view controller: none means a headless engine (a background task's).
    private weak var registrar: FlutterPluginRegistrar?
    /// This engine has shown the app's UI.
    private var hasUi = false
    private var inAppRegistration: KiroraListenerRegistration?
    private var inboxRegistration: KiroraListenerRegistration?
    private var elements: ElementMarkers?

    /// The engine that set Kirora up last: only it may change the process-wide callbacks and tap
    /// listener. Used on the main thread only.
    private static weak var owner: KiroraFlutterPlugin?
    private var ownsCallbacks: Bool { Self.owner === self }

    init(channel: FlutterMethodChannel) {
        self.channel = channel
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        // GeneratedPluginRegistrant runs this during didFinishLaunching: early enough for the tap
        // that launched the app, long before Dart creates the client.
        KiroraWrapper.installPushIntegration()
        let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
        let instance = KiroraFlutterPlugin(channel: channel)
        instance.registrar = registrar
        SdkViewFactory.register(with: registrar)
        instance.elements = MainActor.assumeIsolated { ElementMarkers(registrar: registrar) }
        registrar.addMethodCallDelegate(instance, channel: channel)
        // Published, or the engine never calls detachFromEngine and its client outlives it.
        registrar.publish(instance)
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        MainActor.assumeIsolated { elements?.dispose() }
        elements = nil
        guard configured else { return }
        configured = false
        endClient()
        // Only the engine that set Kirora up last clears the process-wide callbacks. Not the nil
        // setters, which mean "set up, with no handler": taps are held again, and the next tap's link
        // waits (10 s at most) for the next engine's handler.
        guard ownsCallbacks else { return }
        Self.owner = nil
        KiroraWrapper.wrapperDetached()
    }

    /// Destroys the client and detaches the tap listener, so taps are held for the next client
    /// instead of sent to a Dart side that no longer listens.
    private func endClient() {
        inAppRegistration?.remove()
        inboxRegistration?.remove()
        inAppRegistration = nil
        inboxRegistration = nil
        kirora?.destroy()
        kirora = nil
        setTapListening(on: false)
    }

    // MARK: - Calls from Dart

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        if call.method == "configure" {
            // One client per process. A headless engine never takes it from the app's UI: that would
            // leave the UI with no client. Refused, its Kirora tracks nothing and identify() throws.
            hasUi = hasUi || registrar?.viewController != nil
            if !hasUi, let owner = Self.owner, owner !== self, owner.hasUi, owner.kirora != nil {
                result(FlutterError(code: "CONFIGURE_ERROR",
                                    message: "the app's UI already set Kirora up: set it up in the main isolate only",
                                    details: nil))
                return
            }
            configure(args)
            // Whether tracking is allowed now, so Dart's beforeSend never sees an event it isn't.
            // Not getState(), which reads the event queue from disk on the main thread.
            // Null when unknown, as on Android: Dart then uses its default.
            result(["trackingConsent": Self.orNull(kirora?.trackingConsent)])
            return
        }
        if call.method == "setNotificationEvents" {
            // The tap listener is process-wide, not the client's: Dart can stop listening at any time.
            setTapListening(on: args["clicked"] as? Bool == true)
            result(nil)
            return
        }
        guard let kirora = kirora else {
            result(FlutterError(code: "NOT_CONFIGURED", message: "Kirora was not set up", details: nil))
            return
        }
        let messageId = args["messageId"] as? String ?? ""
        switch call.method {
        case "identify":
            let token = (args["token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            // Not inside the task: it takes its place among identify(), logout() and track() now.
            let signIn = kirora.startIdentify(token)
            answerOrFail(result) { try await signIn.value }
        case "logout":
            let signOut = kirora.startLogout()
            answerOrFail(result) { await signOut.value }
        case "track":
            let properties = Self.propertiesFromJson(args["properties"])
            if properties == nil { logError("An event's properties could not be read: tracked without them") }
            kirora.track(args["name"] as? String ?? "", properties: properties ?? [:])
            result(nil)
        case "trackScreenView":
            kirora.trackScreenView(args["name"] as? String ?? "")
            result(nil)
        case "setTrackingConsent":
            kirora.setTrackingConsent(args["granted"] as? Bool == true)
            result(nil)
        case "setPushConsent":
            // Not inside the task: it is the choice of whoever is signed in, or signing in, now.
            let consent = kirora.startSetPushConsent(args["granted"] as? Bool == true)
            answerOrFail(result) { try await consent.value }
        case "requestPushPermission":
            Task { @MainActor in result(await kirora.requestPushPermission().rawValue) }
        case "getPushStatus":
            Task { @MainActor in result(await kirora.getPushStatus().rawValue) }
        case "setPushEnabled":
            // Not inside the task: the choice is saved now, and the last of several calls wins.
            let change = kirora.startSetPushEnabled(args["enabled"] as? Bool == true)
            answerOrFail(result) { await change.value }
        case "flush":
            answerOrFail(result) { await kirora.flush() }
        case "getState":
            let state = kirora.getState()
            result([
                "isInitialized": state.isInitialized,
                "isIdentified": state.isIdentified,
                "deviceId": KiroraFlutterPlugin.orNull(state.deviceId),
                "sessionId": KiroraFlutterPlugin.orNull(state.sessionId),
                "pushToken": KiroraFlutterPlugin.orNull(state.pushToken),
                "trackingConsent": state.trackingConsent,
                "pushConsent": state.pushConsent,
                "queuedEventCount": state.queuedEventCount,
            ] as [String: Any])
        case "setInAppEvents":
            setInAppEvents(kirora, events: args["events"] as? Bool == true, inbox: args["inbox"] as? Bool == true)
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
        case "setInboxTheme":
            kirora.setInboxTheme(Self.inboxThemeFromWire(args["theme"]))
            result(nil)
        case "getInboxMessages":
            result(kirora.getInboxMessages().map(Self.toWire))
        case "openInboxMessage":
            kirora.openInboxMessage(messageId, button: (args["button"] as? String).flatMap(KiroraInboxButtonType.init(rawValue:)))
            result(nil)
        case "showMessage":
            let campaignId = args["campaignId"] as? String ?? ""
            answerOrFail(result) { try await kirora.showMessage(campaignId) }
        case "fetchNextInboxPage":
            answerOrFail(result) { try await kirora.fetchNextInboxPage() }
        case "markInboxMessageRead":
            let read = args["read"] as? Bool != false
            answerOrFail(result) { try await kirora.markInboxMessageRead(messageId, read: read) }
        case "markAllInboxMessagesRead":
            answerOrFail(result) { try await kirora.markAllInboxMessagesRead() }
        case "deleteInboxMessage":
            answerOrFail(result) { try await kirora.deleteInboxMessage(messageId) }
        case "onNewPushToken":
            // The SDK reads the APNs token itself (installPushIntegration).
            result(nil)
        case "destroy":
            endClient()
            // Process-wide in the SDK: without a client, a tapped push must not ask Dart. Not when a
            // newer engine has set Kirora up since: the handlers are its own.
            if ownsCallbacks {
                KiroraWrapper.setDeepLinkHandler(nil)
                KiroraWrapper.setForegroundPresentationHandler(nil)
            }
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    /// A call whose failure the app hears.
    private func answerOrFail(_ result: @escaping FlutterResult, _ body: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await body()
                result(nil)
            } catch {
                result(Self.flutterError(error))
            }
        }
    }

    private func setInAppEvents(_ kirora: Kirora, events: Bool, inbox: Bool) {
        let channel = self.channel
        if !events {
            inAppRegistration?.remove()
            inAppRegistration = nil
        } else if inAppRegistration == nil {
            inAppRegistration = kirora.addInAppListener { event in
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
                    "messages": change.messages.map(KiroraFlutterPlugin.toWire),
                    "hasMore": change.hasMore,
                ] as [String: Any])
            }
        }
    }

    private func configure(_ args: [String: Any]) {
        // A second configure (hot restart) replaces the client, and Dart's listeners start over.
        endClient()
        configured = true
        logsErrors = args["logLevel"] as? String != "none"
        if let previous = Self.owner, previous !== self {
            // One native client per process, and this setup replaces it: the older engine's calls
            // now answer "not set up", and its tap listener stops taking this engine's taps.
            previous.endClient()
        }
        Self.owner = self
        if let version = args["sdkVersion"] as? String { KiroraWrapper.setSDK(name: "kirora-flutter", version: version) }

        var fetchUserToken: (@Sendable () async throws -> String?)?
        if args["hasTokenProvider"] as? Bool == true {
            let channel = self.channel
            // The request closure can't name the object it is passed to: it reaches it here.
            let box = TokenRequestsBox()
            let requests = KiroraWrapper.TokenRequests { requestId in
                DispatchQueue.main.async {
                    channel.invokeMethod("fetchUserToken", arguments: nil) { answer in
                        KiroraFlutterPlugin.answerToken(box.requests, requestId, answer)
                    }
                }
            }
            box.requests = requests
            tokenRequests = requests
            fetchUserToken = { try await requests.fetchUserToken() }
        } else {
            tokenRequests = nil
        }

        // A token that fails outside a call (a background refresh): Dart hears the spec's reason,
        // tagged with this setup's generation so a newer Dart instance ignores it.
        var onAuthenticationFailed: (@MainActor @Sendable (AuthenticationFailureReason) -> Void)?
        if args["hasAuthenticationFailedHandler"] as? Bool == true {
            let channel = self.channel
            let generation = (args["generation"] as? NSNumber)?.int64Value ?? 0
            onAuthenticationFailed = { reason in
                channel.invokeMethod(
                    "authenticationFailed", arguments: ["reason": reason.rawValue, "generation": generation])
            }
        }

        // Only when the app has one: with a handler, the SDK counts the action as done.
        var handleInAppAction: (@MainActor @Sendable (KiroraInAppAction) -> Void)?
        if args["hasInAppActionHandler"] as? Bool == true {
            let channel = self.channel
            handleInAppAction = { action in
                channel.invokeMethod("inAppAction", arguments: [
                    "action": action.action,
                    "value": KiroraFlutterPlugin.orNull(action.value),
                    "messageId": action.messageId,
                    "dispatchId": action.dispatchId,
                ] as [String: Any])
            }
        }

        let push = args["push"] as? Bool == true
            ? KiroraPushOptions(pushAppId: (args["pushAppId"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            : nil
        kirora = Kirora(options: KiroraOptions(
            clientKey: (args["clientKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            fetchUserToken: fetchUserToken,
            onAuthenticationFailed: onAuthenticationFailed,
            push: push,
            requireTrackingConsent: args["requireTrackingConsent"] as? Bool == true,
            trackSessions: args["trackSessions"] as? Bool ?? true,
            trackAppLifecycle: args["trackAppLifecycle"] as? Bool == true,
            logLevel: LogLevel(rawValue: args["logLevel"] as? String ?? "") ?? .error,
            apiUrl: args["apiUrl"] as? String ?? "https://api.kirora.io",
            inApp: KiroraInAppOptions(
                enabled: args["inAppEnabled"] as? Bool != false, startPaused: args["inAppStartPaused"] as? Bool == true),
            linkSchemes: args["linkSchemes"] as? [String] ?? [],
            allowCustomHtml: args["allowCustomHtml"] as? Bool == true,
            handleInAppAction: handleInAppAction,
            inboxTheme: Self.inboxThemeFromWire(args["inboxTheme"])
        ))

        // Asked over the channel; the SDK waits 1.5 seconds at most, then acts as if unset.
        let channel = self.channel
        if args["hasDeepLinkHandler"] as? Bool == true {
            KiroraWrapper.setDeepLinkHandler { url in
                // Dart skips the app's handler once the SDK has stopped waiting (1.5 s).
                let deadline = Int((Date().timeIntervalSince1970 + 1.5) * 1000)
                return await KiroraFlutterPlugin.askDart(
                    channel, "handleDeepLink", ["url": url.absoluteString, "deadline": deadline], fallback: false)
            }
        } else {
            KiroraWrapper.setDeepLinkHandler(nil)
        }
        if let elements = elements {
            KiroraWrapper.setElementScroller { [weak elements] id in await elements?.scroll(to: id) ?? false }
        }
        if args["hasForegroundHandler"] as? Bool == true {
            KiroraWrapper.setForegroundPresentationHandler { data in
                await KiroraFlutterPlugin.askDart(channel, "foregroundNotification", KiroraFlutterPlugin.stringMap(data), fallback: true)
            }
        } else {
            KiroraWrapper.setForegroundPresentationHandler(nil)
        }
    }

    // MARK: - Calls to Dart

    /// Dart's answer to one `fetchUserToken` request: a token, or the app's failure.
    private static func answerToken(_ tokenRequests: KiroraWrapper.TokenRequests?, _ requestId: String, _ answer: Any?) {
        guard let tokenRequests = tokenRequests else { return }
        if let token = answer as? String, !token.isEmpty {
            tokenRequests.answer(requestId, token: token)
        } else if let error = answer as? FlutterError {
            tokenRequests.fail(requestId, message: error.message ?? error.code)
        } else {
            tokenRequests.fail(requestId, message: "fetchUserToken gave no token")
        }
    }

    /// Asks Dart a yes/no question. A missing or odd answer is `fallback`.
    private static func askDart(_ channel: FlutterMethodChannel, _ method: String, _ arguments: Any, fallback: Bool) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.main.async {
                let reply = AnswerOnce(continuation)
                channel.invokeMethod(method, arguments: arguments) { answer in
                    reply.resume(answer as? Bool ?? fallback)
                }
                // The SDK stops waiting after 1.5 s. If the engine goes away and no reply ever comes,
                // the question still ends, rather than leaving its task suspended for good.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { reply.resume(fallback) }
            }
        }
    }

    private func setTapListening(on: Bool) {
        // An engine that no longer owns Kirora never takes the listener from the one that does.
        guard on != isListeningForTaps, ownsCallbacks else { return }
        isListeningForTaps = on
        guard on else {
            // Taps are held again until Dart listens.
            KiroraWrapper.setTapListener(nil)
            return
        }
        let channel = self.channel
        // Attaching delivers the held taps, the one that launched the app among them.
        KiroraWrapper.setTapListener { tap in
            var data = KiroraFlutterPlugin.stringMap(tap.data)
            data["kirora_action_identifier"] = tap.actionIdentifier
            if let index = tap.buttonIndex { data["kirora_button_index"] = String(index) }
            if let link = tap.link { data["kirora_link"] = link.absoluteString }
            DispatchQueue.main.async { channel.invokeMethod("notificationClicked", arguments: data) }
        }
    }

    // MARK: - Values

    /// The SDK's error as Dart's: KiroraApiError, UserTokenError, or KiroraError for a setup or
    /// network problem.
    private static func flutterError(_ error: Error) -> FlutterError {
        switch error {
        case let error as KiroraApiError:
            return FlutterError(code: "KIRORA_API_ERROR", message: error.message, details: [
                "status": error.status,
                "code": KiroraFlutterPlugin.orNull(error.code),
                "retryAfterMs": KiroraFlutterPlugin.orNull(error.retryAfterMs),
            ] as [String: Any])
        case let error as UserTokenError:
            return FlutterError(code: "USER_TOKEN_ERROR", message: error.description, details: nil)
        case let error as KiroraError:
            return FlutterError(code: "KIRORA_ERROR", message: error.message, details: nil)
        default:
            return FlutterError(code: "KIRORA_ERROR", message: "\(error)", details: nil)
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

    /// Dart's `KiroraInboxTheme`. The SDK checks the values and logs any it leaves out.
    private static func inboxThemeFromWire(_ value: Any?) -> KiroraInboxTheme? {
        guard let theme = value as? [String: Any] else { return nil }
        let colors = theme["colors"] as? [String: [String: String]] ?? [:]
        return KiroraInboxTheme(
            colors: colors.mapValues { KiroraInboxTheme.Color(light: $0["light"] ?? "", dark: $0["dark"] ?? "") },
            fontFamily: theme["fontFamily"] as? String,
            baseFontSize: theme["baseFontSize"] as? Int,
            borderRadius: theme["borderRadius"] as? Int,
            shadow: (theme["shadow"] as? String).flatMap(KiroraInboxTheme.Shadow.init(rawValue:)),
            mode: (theme["mode"] as? String).flatMap(KiroraInboxTheme.Mode.init(rawValue:)) ?? .system
        )
    }

    /// Dart sends properties as a JSON string, or none. Nil when it can't be read.
    private static func propertiesFromJson(_ value: Any?) -> [String: Any]? {
        guard let json = value as? String else { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    /// Dart's null.
    private static func orNull(_ value: Any?) -> Any { value ?? NSNull() }

    /// Never what a message, link or event said.
    private func logError(_ message: String) {
        if logsErrors { os_log("Kirora: %{public}@", type: .error, message) }
    }

    /// A push's data as Dart's `NotificationData`: strings, with anything else as JSON text.
    private static func stringMap(_ data: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in data {
            if let string = value as? String {
                out[key] = string
            } else if value is NSNull {
                continue
            } else if JSONSerialization.isValidJSONObject(value),
                      let encoded = try? JSONSerialization.data(withJSONObject: value),
                      let text = String(data: encoded, encoding: .utf8) {
                out[key] = text
            } else {
                out[key] = "\(value)"
            }
        }
        return out
    }
}

/// Holds a client's token requests for the closure that sends them to Dart. Set once, before any
/// request can be made, then only read. Weak: the requests hold this box (through their closure),
/// and the plugin holds the requests, so a strong reference here would keep them alive for good.
private final class TokenRequestsBox: @unchecked Sendable {
    weak var requests: KiroraWrapper.TokenRequests?
}

/// Resumes a question to Dart exactly once, by its reply or its deadline. Used on the main thread only.
final class AnswerOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(_ answer: Bool) {
        guard let continuation = continuation else { return }
        self.continuation = nil
        continuation.resume(returning: answer)
    }
}
