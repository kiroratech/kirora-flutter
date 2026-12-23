@file:OptIn(KiroraInternalApi::class)

package io.kirora.flutter

import android.app.Activity
import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.kirora.androidsdk.Kirora
import com.kirora.androidsdk.KiroraInternalApi
import com.kirora.androidsdk.model.AuthFailureReason
import com.kirora.androidsdk.model.KiroraInAppAction
import com.kirora.androidsdk.model.KiroraInAppEvent
import com.kirora.androidsdk.model.KiroraInAppOptions
import com.kirora.androidsdk.model.KiroraInboxButtonType
import com.kirora.androidsdk.model.KiroraInboxMessage
import com.kirora.androidsdk.model.KiroraInboxState
import com.kirora.androidsdk.model.KiroraInboxTheme
import com.kirora.androidsdk.model.KiroraOptions
import com.kirora.androidsdk.model.KiroraPushOptions
import com.kirora.androidsdk.model.LogLevel
import com.kirora.androidsdk.model.KiroraApiError
import com.kirora.androidsdk.model.UserTokenError
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Hands the Dart `Kirora` class to the native Kirora Android SDK, which does the work. The SDK's
 * questions (user tokens, deep links, foreground display) are asked of Dart over the same channel,
 * through the SDK's wrapper hooks; push at launch is installed by [KiroraLaunchProvider].
 */
class KiroraFlutterPlugin : FlutterPlugin, MethodCallHandler, ActivityAware {

    private lateinit var channel: MethodChannel
    private lateinit var appContext: Context
    private var activity: Activity? = null

    /** This engine has shown an activity: the app's UI, not a headless one (an FCM background handler, WorkManager). */
    private var hasUi = false
    private var kirora: Kirora? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var isListeningForClicks = false
    private var isListeningForReceived = false
    private var isListeningForInApp = false
    private var isListeningForInbox = false
    private var elements: ElementMarkers? = null

    /** This engine set Kirora up, and has a client to end when it goes. */
    private var configured = false

    /** The app's `logLevel`, for what the plugin itself has to say. */
    private var logLevel = LogLevel.ERROR

    /** This engine set Kirora up last, so the process-wide wrapper callbacks are its own. */
    private val ownsCallbacks get() = owner === this
    private val clickListener: (Map<String, String>) -> Unit = { data -> invokeDart("notificationClicked", data) }
    private val receivedListener: (Map<String, String>) -> Unit = { data -> invokeDart("notificationReceived", data) }

    private val inAppListener: (KiroraInAppEvent) -> Unit = { event ->
        invokeDart(
            "inAppEvent",
            mapOf(
                "type" to event.type.name.lowercase(),
                "messageId" to event.messageId,
                "dispatchId" to event.dispatchId,
                "componentId" to event.componentId,
                "reason" to event.reason,
                "extras" to event.extras
            )
        )
    }
    private val inboxListener: (KiroraInboxState) -> Unit = { state ->
        invokeDart(
            "inboxChanged",
            mapOf("unreadCount" to state.unreadCount, "messages" to state.messages.map(::toWire), "hasMore" to state.hasMore)
        )
    }

    // Results and channel calls must happen on the main thread; the SDK's own calls are main-safe.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
        elements = ElementMarkers(binding.binaryMessenger, binding.flutterEngine)
        binding.platformViewRegistry?.apply {
            registerViewFactory("io.kirora.flutter/placement", PlacementFactory(binding.binaryMessenger))
            registerViewFactory("io.kirora.flutter/inbox_button", SdkViewFactory.inboxButton)
            registerViewFactory("io.kirora.flutter/inbox", SdkViewFactory.inbox)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        elements?.dispose()
        elements = null
        // The engine is gone (back on the root activity) but the process may live on: its client must
        // not keep running beside the one the next engine sets up. Only the engine that set Kirora up
        // last clears the process-wide callbacks; an older or background engine never touches them.
        if (configured) {
            endClient()
            configured = false
        }
        if (ownsCallbacks) {
            // Not setWrapperCallbacks(null, null), which means "set up, with no handler": the next
            // tap's link must wait for the next engine's callbacks (10 s at most), not open at once.
            Kirora.wrapperDetached()
            owner = null
        }
        scope.cancel()
    }

    /** Destroys this engine's client and forgets which listeners Dart had, for the next client. */
    private fun endClient() {
        kirora?.let { client ->
            if (isListeningForClicks) client.removeNotificationClickListener(clickListener)
            if (isListeningForReceived) client.removeForegroundNotificationListener(receivedListener)
            if (isListeningForInApp) client.removeInAppListener(inAppListener)
            if (isListeningForInbox) client.removeInboxListener(inboxListener)
            client.destroy()
        }
        kirora = null
        isListeningForClicks = false
        isListeningForReceived = false
        isListeningForInApp = false
        isListeningForInbox = false
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        elements?.activity = activity
        hasUi = true
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
        elements?.activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        elements?.activity = activity
        hasUi = true
    }

    override fun onDetachedFromActivity() {
        activity = null
        elements?.activity = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        try {
            handle(call, result)
        } catch (e: Throwable) {
            // A synchronous call the SDK failed (an older SDK without the method, say): answer, never crash.
            answerQuietly { result.error("KIRORA_ERROR", e.reason, null) }
        }
    }

    private fun handle(call: MethodCall, result: Result) {
        when (call.method) {
            "configure" -> configure(call, result)
            "identify" -> answerOrFail(result) { kirora ->
                kirora.identify(call.argument<String>("token")?.takeIf { it.isNotEmpty() })
            }
            "logout" -> answerOrFail(result) { it.logout() }
            "track" -> fireAndForget(result) { kirora ->
                val properties = try {
                    call.argument<String>("properties")?.let { JSONObject(it).toMap() }
                } catch (e: Exception) {
                    logError("An event's properties could not be read (${e.javaClass.simpleName}): tracked without them")
                    null
                }
                kirora.track(call.argument<String>("name") ?: "", properties)
            }
            "trackScreenView" -> fireAndForget(result) { it.trackScreenView(call.argument<String>("name") ?: "") }
            "setTrackingConsent" -> fireAndForget(result) { it.setTrackingConsent(call.argument<Boolean>("granted") == true) }
            "setPushConsent" -> answerOrFail(result) { kirora ->
                kirora.setPushConsent(call.argument<Boolean>("granted") == true)
            }
            "setNotificationEvents" -> fireAndForget(result) { kirora ->
                val clicked = call.argument<Boolean>("clicked") == true
                val received = call.argument<Boolean>("received") == true
                if (clicked != isListeningForClicks) {
                    isListeningForClicks = clicked
                    // Attaching delivers a tap that launched the app before Dart was listening.
                    if (clicked) kirora.addNotificationClickListener(clickListener) else kirora.removeNotificationClickListener(clickListener)
                }
                if (received != isListeningForReceived) {
                    isListeningForReceived = received
                    if (received) kirora.addForegroundNotificationListener(receivedListener) else kirora.removeForegroundNotificationListener(receivedListener)
                }
            }
            "setInAppEvents" -> fireAndForget(result) { kirora ->
                val events = call.argument<Boolean>("events") == true
                val inbox = call.argument<Boolean>("inbox") == true
                if (events != isListeningForInApp) {
                    isListeningForInApp = events
                    if (events) kirora.addInAppListener(inAppListener) else kirora.removeInAppListener(inAppListener)
                }
                if (inbox != isListeningForInbox) {
                    isListeningForInbox = inbox
                    // Attaching tells Dart the inbox as it is now.
                    if (inbox) kirora.addInboxListener(inboxListener) else kirora.removeInboxListener(inboxListener)
                }
            }
            "pauseInApp" -> fireAndForget(result) { it.pauseInApp() }
            "resumeInApp" -> fireAndForget(result) { it.resumeInApp() }
            "showMessage" -> answerOrFail(result) { it.showMessage(call.argument<String>("campaignId") ?: "") }
            "openInbox" -> fireAndForget(result) { it.openInbox() }
            "closeInbox" -> fireAndForget(result) { it.closeInbox() }
            "setInboxTheme" -> fireAndForget(result) { it.setInboxTheme(inboxThemeFromWire(call.argument<Any>("theme"))) }
            "getInboxMessages" -> withKirora(result) { result.success(it.getInboxMessages().map(::toWire)) }
            "fetchNextInboxPage" -> answerOrFail(result) { it.fetchNextInboxPage() }
            "markInboxMessageRead" -> answerOrFail(result) {
                it.markInboxMessageRead(call.argument<String>("messageId") ?: "", call.argument<Boolean>("read") != false)
            }
            "markAllInboxMessagesRead" -> answerOrFail(result) { it.markAllInboxMessagesRead() }
            "deleteInboxMessage" -> answerOrFail(result) { it.deleteInboxMessage(call.argument<String>("messageId") ?: "") }
            "openInboxMessage" -> fireAndForget(result) { kirora ->
                val button = call.argument<String>("button")?.let { name -> KiroraInboxButtonType.entries.find { it.name.equals(name, true) } }
                kirora.openInboxMessage(call.argument<String>("messageId") ?: "", button)
            }
            "onNewPushToken" -> {
                // Kept even with no client (a refused setup): it's registered once one signs a user in.
                val token = call.argument<String>("token")
                if (!token.isNullOrEmpty()) answerQuietly { Kirora.handleNewPushToken(appContext, token) }
                result.success(null)
            }
            "requestPushPermission" -> withKirora(result) { kirora ->
                val caller: Context = activity ?: appContext
                result.success(kirora.requestPushPermission(caller).wireValue)
            }
            "getPushStatus" -> withKirora(result) { kirora ->
                result.success(kirora.getPushStatus().wireValue)
            }
            "setPushEnabled" -> answerOrFail(result) { it.setPushEnabled(call.argument<Boolean>("enabled") == true) }
            "destroy" -> {
                endClient()
                // The app stopped Kirora on purpose: set up, with no handler, so a tapped push's link
                // opens natively at once rather than waiting for a client that may never come. Not
                // when a newer engine has set Kirora up since: the callbacks are its own.
                if (ownsCallbacks) Kirora.setWrapperCallbacks(null, null)
                result.success(null)
            }
            "flush" -> answerOrFail(result) { it.flush() }
            "getState" -> withKirora(result) { kirora ->
                val state = kirora.getState()
                result.success(
                    mapOf(
                        "isInitialized" to state.isInitialized,
                        "isIdentified" to state.isIdentified,
                        "deviceId" to state.deviceId,
                        "sessionId" to state.sessionId,
                        "pushToken" to state.pushToken,
                        "trackingConsent" to state.trackingConsent,
                        "pushConsent" to state.pushConsent,
                        "queuedEventCount" to state.queuedEventCount
                    )
                )
            }
            else -> result.notImplemented()
        }
    }

    private fun configure(call: MethodCall, result: Result) {
        // One native client per process. A headless engine never takes it from the app's UI: that
        // would leave the UI with no client. Refused, its Kirora tracks nothing and identify() throws.
        val current = owner
        if (!hasUi && current != null && current !== this && current.hasUi && current.kirora != null) {
            result.error("CONFIGURE_ERROR", "the app's UI already set Kirora up: set it up in the main isolate only", null)
            return
        }
        try {
            val fetchUserToken: (suspend () -> String?)? =
                if (call.argument<Boolean>("hasTokenProvider") == true) ({ requestUserToken() }) else null
            // A second configure (hot restart) replaces the client, and Dart's listeners start over.
            endClient()
            logLevel = when (call.argument<String>("logLevel")) {
                "none" -> LogLevel.NONE
                "debug" -> LogLevel.DEBUG
                else -> LogLevel.ERROR
            }
            val push = if (call.argument<Boolean>("push") == true) pushOptions(call) else null
            // One native client per process, and this setup replaces it: an older engine's calls now
            // answer "not set up", and its listeners stop receiving taps meant for this engine.
            owner?.takeIf { it !== this }?.endClient()
            configured = true
            owner = this
            // Before the client exists: Kirora-SDK names this wrapper.
            call.argument<String>("sdkVersion")?.let { Kirora.setWrapperSdk("kirora-flutter", it) }
            val handleDeepLink: (suspend (String) -> Boolean)? =
                if (call.argument<Boolean>("hasDeepLinkHandler") == true) {
                    { url: String ->
                        // Dart skips the app's handler once the SDK has stopped waiting (1.5 s).
                        val deadline = System.currentTimeMillis() + DEEP_LINK_WAIT_MS
                        askDart("handleDeepLink", mapOf("url" to url, "deadline" to deadline), fallback = false)
                    }
                } else {
                    null
                }
            val onForegroundNotification: (suspend (Map<String, String>) -> Boolean)? =
                if (call.argument<Boolean>("hasForegroundHandler") == true) {
                    { data: Map<String, String> -> askDart("foregroundNotification", data, fallback = true) }
                } else {
                    null
                }
            Kirora.setWrapperCallbacks(handleDeepLink = handleDeepLink, onForegroundNotification = onForegroundNotification)
            Kirora.setWrapperElementScroller { id -> elements?.scrollTo(id) ?: false }
            // A token that fails outside a call (a background refresh): Dart hears the spec's reason,
            // tagged with this setup's generation so a newer Dart instance ignores it.
            val generation = call.argument<Number>("generation")?.toLong()
            val onAuthenticationFailed: ((AuthFailureReason) -> Unit)? =
                if (call.argument<Boolean>("hasAuthenticationFailedHandler") == true) {
                    { reason: AuthFailureReason ->
                        val wire = when (reason) {
                            AuthFailureReason.FETCH_FAILED -> "fetch_failed"
                            AuthFailureReason.REFUSED -> "refused"
                        }
                        invokeDart("authenticationFailed", mapOf("reason" to wire, "generation" to generation))
                    }
                } else {
                    null
                }
            kirora = Kirora(
                appContext,
                KiroraOptions(
                    clientKey = call.argument<String>("clientKey") ?: "",
                    fetchUserToken = fetchUserToken,
                    onAuthenticationFailed = onAuthenticationFailed,
                    push = push,
                    requireTrackingConsent = call.argument<Boolean>("requireTrackingConsent") == true,
                    trackSessions = call.argument<Boolean>("trackSessions") != false,
                    trackAppLifecycle = call.argument<Boolean>("trackAppLifecycle") == true,
                    logLevel = logLevel,
                    apiUrl = call.argument<String>("apiUrl") ?: "https://api.kirora.io",
                    inApp = KiroraInAppOptions(
                        enabled = call.argument<Boolean>("inAppEnabled") != false,
                        startPaused = call.argument<Boolean>("inAppStartPaused") == true
                    ),
                    allowCustomHtml = call.argument<Boolean>("allowCustomHtml") == true,
                    // Only when the app has one: with a handler, the SDK counts the action as done.
                    handleInAppAction = if (call.argument<Boolean>("hasInAppActionHandler") == true) ::sendInAppAction else null,
                    linkSchemes = call.argument<List<String>>("linkSchemes").orEmpty().toSet(),
                    inboxTheme = inboxThemeFromWire(call.argument<Any>("inboxTheme"))
                )
            )
            // Whether tracking is allowed now, so Dart's beforeSend never sees an event it isn't.
            // Read off the main thread: it may wait for the SDK's first read of its storage. Dart
            // holds every later call until this answer, so order is kept.
            val client = kirora
            scope.launch {
                // Null when unknown, and Dart then uses its default. Cancellation (the engine's
                // teardown) is caught too: the coroutine ends here, and no Dart call is left waiting.
                val consent = try {
                    withContext(Dispatchers.IO) { client?.trackingConsent }
                } catch (_: Throwable) {
                    null
                }
                answerQuietly { result.success(mapOf("trackingConsent" to consent)) }
            }
        } catch (e: Throwable) {
            // Rare: the SDK's constructor catches its own setup failures. The callbacks installed above
            // stay: the SDK asks them without a client, and Dart is alive to answer. This engine still
            // owns them, so its teardown detaches them.
            result.error("CONFIGURE_ERROR", e.reason, null)
        }
    }

    private fun sendInAppAction(action: KiroraInAppAction) = invokeDart(
        "inAppAction",
        mapOf("action" to action.action, "value" to action.value, "messageId" to action.messageId, "dispatchId" to action.dispatchId)
    )

    private fun toWire(message: KiroraInboxMessage): Map<String, Any?> = mapOf(
        "messageId" to message.messageId,
        "dispatchId" to message.dispatchId,
        "title" to message.title,
        "body" to message.body,
        "iconUrl" to message.iconUrl,
        "imageUrl" to message.imageUrl,
        "actionUrl" to message.actionUrl,
        "buttons" to message.buttons.map { mapOf("title" to it.title, "url" to it.url) },
        "sentAt" to message.sentAt,
        "read" to message.read,
        "deletable" to message.deletable
    )

    /** Dart's `KiroraInboxTheme`. The SDK checks the values and logs any it leaves out. */
    private fun inboxThemeFromWire(value: Any?): KiroraInboxTheme? {
        val theme = value as? Map<*, *> ?: return null
        val builder = KiroraInboxTheme.Builder()
            .fontFamily(theme["fontFamily"] as? String)
            .baseFontSize((theme["baseFontSize"] as? Number)?.toInt())
            .borderRadius((theme["borderRadius"] as? Number)?.toInt())
            .shadow(KiroraInboxTheme.Shadow.entries.find { it.name.equals(theme["shadow"] as? String, true) })
            .mode(KiroraInboxTheme.Mode.entries.find { it.name.equals(theme["mode"] as? String, true) } ?: KiroraInboxTheme.Mode.SYSTEM)
        (theme["colors"] as? Map<*, *>)?.forEach { (name, color) ->
            val modes = color as? Map<*, *> ?: return@forEach
            builder.color(name.toString(), modes["light"].toString(), modes["dark"].toString())
        }
        return builder.build()
    }

    private fun pushOptions(call: MethodCall): KiroraPushOptions {
        val icon = call.argument<String>("smallIcon")?.let { name ->
            appContext.resources.getIdentifier(name, "drawable", appContext.packageName).takeIf { it != 0 }
                ?: appContext.resources.getIdentifier(name, "mipmap", appContext.packageName).takeIf { it != 0 }
                ?: null.also { logError("smallIcon \"$name\" is not a drawable or mipmap in this app: not used") }
        }
        val color = call.argument<String>("accentColor")?.let {
            try {
                Color.parseColor(it)
            } catch (_: IllegalArgumentException) {
                logError("accentColor \"$it\" is not a colour such as #FF5500: not used")
                null
            }
        }
        return KiroraPushOptions(
            pushAppId = call.argument<String>("pushAppId"),
            smallIconResId = icon,
            accentColor = color,
            defaultChannelId = call.argument<String>("defaultChannelId") ?: "kirora_default",
            defaultChannelName = call.argument<String>("defaultChannelName") ?: "Notifications"
        )
    }

    /**
     * Asks Dart a yes/no question (a deep link, a push in the foreground). The SDK waits 1.5 seconds
     * at most, then acts as if there were no callback; a missing or odd answer is [fallback].
     */
    private suspend fun askDart(method: String, arguments: Any, fallback: Boolean): Boolean =
        suspendCancellableCoroutine { continuation ->
            mainHandler.post {
                try {
                    channel.invokeMethod(method, arguments, object : Result {
                        override fun success(result: Any?) = continuation.resume(result as? Boolean ?: fallback)
                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) =
                            continuation.resume(fallback)

                        override fun notImplemented() = continuation.resume(fallback)
                    })
                } catch (_: Exception) {
                    continuation.resume(fallback)
                }
            }
        }

    /** Tells Dart about a tap or a push (events can come from any thread). */
    private fun invokeDart(method: String, data: Map<String, Any?>) {
        mainHandler.post {
            try {
                channel.invokeMethod(method, data)
            } catch (e: Exception) {
                logError("$method did not reach Dart: ${e.javaClass.simpleName}")
            }
        }
    }

    /**
     * Asks Dart for a user token (the app's `fetchUserToken`). The SDK's 30-second limit covers the
     * round trip and discards a late answer. Channel calls must be made on the main thread.
     */
    private suspend fun requestUserToken(): String? = suspendCancellableCoroutine { continuation ->
        mainHandler.post {
            try {
                channel.invokeMethod("fetchUserToken", null, object : Result {
                    override fun success(result: Any?) = continuation.resume(result as? String)
                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) =
                        continuation.resumeWithException(IllegalStateException(errorMessage ?: errorCode))

                    override fun notImplemented() = continuation.resume(null)
                })
            } catch (e: Exception) {
                continuation.resumeWithException(e)
            }
        }
    }

    private fun withKirora(result: Result, block: suspend (Kirora) -> Unit) {
        val kirora = kirora
        if (kirora == null) {
            result.error("NOT_CONFIGURED", "Kirora was not set up", null)
            return
        }
        scope.launch {
            try {
                block(kirora)
            } catch (e: CancellationException) {
                // The engine is going away: answer anyway, so no Dart call is left waiting.
                answerQuietly { result.error("CANCELLED", "Kirora's call was cancelled", null) }
                throw e
            } catch (e: Throwable) {
                // Throwable, not Exception: an older SDK without a method throws NoSuchMethodError,
                // which must answer Dart rather than crash the app.
                answerQuietly { result.error("KIRORA_ERROR", e.reason, null) }
            }
        }
    }

    private inline fun answerQuietly(answer: () -> Unit) {
        try {
            answer()
        } catch (_: Throwable) {
        }
    }

    /**
     * A call whose failure the app hears: answers null once [block] returns, or the SDK's error as
     * Dart's UserTokenError, KiroraApiError or KiroraError (setup and network problems).
     */
    private fun answerOrFail(result: Result, block: suspend (Kirora) -> Unit) = withKirora(result) { kirora ->
        try {
            block(kirora)
            result.success(null)
        } catch (e: CancellationException) {
            throw e
        } catch (e: UserTokenError) {
            result.error("USER_TOKEN_ERROR", e.message, null)
        } catch (e: KiroraApiError) {
            result.error(
                "KIRORA_API_ERROR",
                e.message,
                mapOf("status" to e.status, "code" to e.code, "retryAfterMs" to e.retryAfterMs)
            )
        } catch (e: Throwable) {
            result.error("KIRORA_ERROR", e.reason, null)
        }
    }

    private fun fireAndForget(result: Result, block: (Kirora) -> Unit) {
        try {
            kirora?.let(block)
        } catch (e: Throwable) {
            logError("A call to the Kirora SDK failed: ${e.javaClass.simpleName}")
        }
        result.success(null)
    }

    private val Throwable.reason: String get() = message ?: javaClass.simpleName

    /** Never what a message, link or event said. */
    private fun logError(message: String) {
        if (logLevel != LogLevel.NONE) Log.e("KiroraSDK", message)
    }

    private fun JSONObject.toMap(): Map<String, Any?> = keys().asSequence().associateWith { unwrap(get(it)) }

    private fun unwrap(value: Any?): Any? = when {
        value == null || value == JSONObject.NULL -> null
        value is JSONObject -> value.toMap()
        value is JSONArray -> (0 until value.length()).map { unwrap(value.get(it)) }
        else -> value
    }

    private companion object {
        const val CHANNEL = "io.kirora.flutter/sdk"
        const val DEEP_LINK_WAIT_MS = 1_500L

        /** The engine that set Kirora up last: only it may clear the process-wide callbacks. */
        @Volatile
        var owner: KiroraFlutterPlugin? = null
    }
}
