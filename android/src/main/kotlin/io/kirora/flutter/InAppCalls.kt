package io.kirora.flutter

import com.kirora.androidsdk.Kirora
import com.kirora.androidsdk.model.KiroraInAppAction
import com.kirora.androidsdk.model.KiroraInAppEvent
import com.kirora.androidsdk.model.KiroraInboxButtonType
import com.kirora.androidsdk.model.KiroraInboxMessage
import com.kirora.androidsdk.model.KiroraInboxState
import com.kirora.androidsdk.model.KiroraColorScheme
import com.kirora.androidsdk.model.KiroraInboxTheme
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result

/** The in-app message and inbox calls of [plugin]'s channel, and what the SDK tells Dart about them. */
internal class InAppCalls(private val plugin: KiroraFlutterPlugin) {
    private var isListeningForEvents = false
    private var isListeningForInbox = false

    private val eventListener: (KiroraInAppEvent) -> Unit = { event ->
        plugin.invokeDart(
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
        plugin.invokeDart(
            "inboxChanged",
            mapOf("unreadCount" to state.unreadCount, "messages" to state.messages.map(::toWire), "hasMore" to state.hasMore)
        )
    }

    /** False when [call] is something else. */
    fun handle(call: MethodCall, result: Result): Boolean {
        when (call.method) {
            "setInAppEvents" -> plugin.fireAndForget(result) { kirora ->
                val events = call.argument<Boolean>("events") == true
                val inbox = call.argument<Boolean>("inbox") == true
                if (events != isListeningForEvents) {
                    isListeningForEvents = events
                    if (events) kirora.addInAppListener(eventListener) else kirora.removeInAppListener(eventListener)
                }
                if (inbox != isListeningForInbox) {
                    isListeningForInbox = inbox
                    // Attaching tells Dart the inbox as it is now.
                    if (inbox) kirora.addInboxListener(inboxListener) else kirora.removeInboxListener(inboxListener)
                }
            }
            "pauseInApp" -> plugin.fireAndForget(result) { it.pauseInApp() }
            "resumeInApp" -> plugin.fireAndForget(result) { it.resumeInApp() }
            "showMessage" -> plugin.answerOrFail(result) { it.showMessage(call.argument<String>("campaignId") ?: "") }
            "openInbox" -> plugin.fireAndForget(result) { it.openInbox() }
            "closeInbox" -> plugin.fireAndForget(result) { it.closeInbox() }
            "setColorScheme" -> plugin.fireAndForget(result) {
                it.setColorScheme(colorSchemeFromWire(call.argument<Any>("colorScheme")) ?: KiroraColorScheme.SYSTEM)
            }
            "setLanguage" -> plugin.fireAndForget(result) { it.setLanguage(call.argument<String>("language")) }
            "setInboxTheme" -> plugin.fireAndForget(result) { it.setInboxTheme(themeFromWire(call.argument<Any>("theme"))) }
            "getInboxMessages" -> plugin.withKirora(result) { result.success(it.getInboxMessages().map(::toWire)) }
            "fetchNextInboxPage" -> plugin.answerOrFail(result) { it.fetchNextInboxPage() }
            "markInboxMessageRead" -> plugin.answerOrFail(result) {
                it.markInboxMessageRead(call.argument<String>("messageId") ?: "", call.argument<Boolean>("read") != false)
            }
            "markAllInboxMessagesRead" -> plugin.answerOrFail(result) { it.markAllInboxMessagesRead() }
            "deleteInboxMessage" -> plugin.answerOrFail(result) { it.deleteInboxMessage(call.argument<String>("messageId") ?: "") }
            "openInboxMessage" -> plugin.fireAndForget(result) { kirora ->
                val button = call.argument<String>("button")?.let { name -> KiroraInboxButtonType.entries.find { it.name.equals(name, true) } }
                kirora.openInboxMessage(call.argument<String>("messageId") ?: "", button)
            }
            else -> return false
        }
        return true
    }

    /** Before [client] is destroyed. Dart's listeners start over with the next one. */
    fun removeListeners(client: Kirora) {
        if (isListeningForEvents) client.removeInAppListener(eventListener)
        if (isListeningForInbox) client.removeInboxListener(inboxListener)
        isListeningForEvents = false
        isListeningForInbox = false
    }

    fun sendAction(action: KiroraInAppAction) = plugin.invokeDart(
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

    /** Dart's `KiroraColorScheme`. Null when it isn't set. */
    fun colorSchemeFromWire(value: Any?): KiroraColorScheme? =
        KiroraColorScheme.entries.find { it.name.equals(value as? String, true) }

    /** Dart's `KiroraInboxTheme`. The SDK checks the values and logs any it leaves out. */
    fun themeFromWire(value: Any?): KiroraInboxTheme? {
        val theme = value as? Map<*, *> ?: return null
        val builder = KiroraInboxTheme.Builder()
            .fontFamily(theme["fontFamily"] as? String)
            .baseFontSize((theme["baseFontSize"] as? Number)?.toInt())
            .borderRadius((theme["borderRadius"] as? Number)?.toInt())
            .shadow(KiroraInboxTheme.Shadow.entries.find { it.name.equals(theme["shadow"] as? String, true) })
            .mode(colorSchemeFromWire(theme["mode"]))
        (theme["colors"] as? Map<*, *>)?.forEach { (name, color) ->
            val modes = color as? Map<*, *> ?: return@forEach
            builder.color(name.toString(), modes["light"].toString(), modes["dark"].toString())
        }
        return builder.build()
    }
}
