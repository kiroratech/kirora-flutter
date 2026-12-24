package io.kirora.flutter

import android.app.Activity
import android.view.Choreographer
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.kirora.androidsdk.ui.KiroraElements
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.math.roundToInt

/**
 * `KiroraElement` in Dart: a widget isn't a view, so each has an invisible one here, over it in the
 * Flutter view, for the SDK's tooltips to point at. Dart says where, and when the widget can't be seen.
 */
internal class ElementMarkers(messenger: BinaryMessenger, private val engine: FlutterEngine?) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "io.kirora.flutter/elements").also { it.setMethodCallHandler(this) }
    private val markers = HashMap<Int, Marker>()

    /** The screen the Flutter view is in; its markers move with it. */
    var activity: Activity? = null
        set(value) {
            field = value
            markers.values.forEach { it.view?.remove(); it.view = null }
            value?.window?.decorView?.post {
                // The Flutter view isn't there yet: Dart sends the elements again until it is.
                if (markers.values.map(::place).contains(false)) channel.invokeMethod("sendAgain", null)
            }
        }

    private class Marker(val id: String, val visible: Boolean, val x: Double, val y: Double, val width: Double, val height: Double) {
        var view: View? = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "set" -> {
                val key = call.argument<Int>("key") ?: return result.success(null)
                fun number(name: String) = call.argument<Number>(name)?.toDouble() ?: 0.0
                val marker = Marker(
                    call.argument<String>("id") ?: "", call.argument<Boolean>("visible") == true,
                    number("x"), number("y"), number("width"), number("height")
                )
                marker.view = markers[key]?.view
                markers[key] = marker
                result.success(place(marker))
            }
            "remove" -> {
                markers.remove(call.argument<Int>("key"))?.view?.remove()
                result.success(null)
            }
            "reset" -> {
                clear()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** False when there is no Flutter view to put the marker in: Dart sends the element again. */
    private fun place(marker: Marker): Boolean {
        val parent = flutterView() ?: return false
        val view = marker.view ?: View(parent.context).also {
            it.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            marker.view = it
        }
        // The app may show this engine in another Flutter view by now.
        if (view.parent !== parent) {
            (view.parent as? ViewGroup)?.removeView(view)
            parent.addView(view, FrameLayout.LayoutParams(0, 0))
        }
        if (KiroraElements.getElementId(view) != marker.id) KiroraElements.setElementId(view, marker.id)
        if (marker.visible) {
            val density = view.resources.displayMetrics.density
            // Laid out, not translated: the SDK notices an element when the layout changes.
            view.layoutParams = FrameLayout.LayoutParams((marker.width * density).roundToInt(), (marker.height * density).roundToInt()).apply {
                leftMargin = (marker.x * density).roundToInt()
                topMargin = (marker.y * density).roundToInt()
                gravity = android.view.Gravity.TOP or android.view.Gravity.LEFT
            }
        }
        view.visibility = if (marker.visible) View.VISIBLE else View.INVISIBLE
        return true
    }

    private fun flutterView(): FlutterView? {
        fun find(view: View): FlutterView? {
            if (view is FlutterView && (engine == null || view.attachedFlutterEngine === engine)) return view
            return (view as? ViewGroup)?.let { group -> (0 until group.childCount).firstNotNullOfOrNull { find(group.getChildAt(it)) } }
        }
        return activity?.window?.decorView?.let(::find)
    }

    /** Asks Dart to scroll the element into view. Dart moves its marker before it answers. */
    suspend fun scrollTo(elementId: String): Boolean = suspendCancellableCoroutine { continuation ->
        channel.invokeMethod("scrollToElement", elementId, object : MethodChannel.Result {
            override fun success(result: Any?) {
                // The marker's new place is laid out during the next frame: answer in the one after.
                val frames = Choreographer.getInstance()
                frames.postFrameCallback { frames.postFrameCallback { answer(result == true) } }
            }

            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) = answer(false)
            override fun notImplemented() = answer(false)

            private fun answer(shown: Boolean) {
                if (continuation.isActive) continuation.resume(shown)
            }
        })
    }

    private fun View.remove() {
        KiroraElements.setElementId(this, null)
        (parent as? ViewGroup)?.removeView(this)
    }

    private fun clear() {
        markers.values.forEach { it.view?.remove() }
        markers.clear()
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        clear()
    }
}
