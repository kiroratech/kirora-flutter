package io.kirora.flutter

import android.content.Context
import android.view.View
import android.view.View.MeasureSpec
import android.widget.FrameLayout
import com.kirora.androidsdk.ui.KiroraInboxButtonView
import com.kirora.androidsdk.ui.KiroraInboxView
import com.kirora.androidsdk.ui.KiroraPlacementView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/** The SDK's inbox button or inbox list, as a Flutter widget shows it. */
internal class SdkViewFactory(private val create: (Context) -> View) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val view = create(context)
        return object : PlatformView {
            override fun getView() = view
            override fun dispose() = Unit
        }
    }

    companion object {
        val inboxButton = SdkViewFactory { KiroraInboxButtonView(it) }
        val inbox = SdkViewFactory { KiroraInboxView(it) }
    }
}

/** `KiroraPlacement` in Dart: the SDK's placement, and a channel that tells Dart how tall its message is. */
internal class PlacementFactory(private val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val channel = MethodChannel(messenger, "io.kirora.flutter/placement_$viewId")
        val container = PlacementContainer(context) { height ->
            // Read each time: the user can change the display size while the app is open.
            channel.invokeMethod("height", (height / context.resources.displayMetrics.density).toDouble())
        }
        container.placement.placementId = (args as? Map<*, *>)?.get("placementId") as? String
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> {
                    container.reportHeight()
                    result.success(null)
                }
                "drawn" -> {
                    // Invisible, not gone: it keeps its height, so the page doesn't jump.
                    container.placement.visibility = if (call.arguments == false) View.INVISIBLE else View.VISIBLE
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        return object : PlatformView {
            override fun getView() = container
            override fun dispose() = channel.setMethodCallHandler(null)
        }
    }
}

/**
 * Takes the size Flutter gives, and lets the message be as tall as it wants inside. Measured at
 * Flutter's height, a message not yet given any would count as one pixel tall, and as seen.
 */
internal class PlacementContainer(context: Context, private val onHeightChange: (Int) -> Unit) : FrameLayout(context) {
    val placement = KiroraPlacementView(context)
    private var reportedHeight = 0

    init {
        addView(placement)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        // Compose can't be measured outside a window. Being added to one measures it again.
        if (isAttachedToWindow) {
            placement.measure(
                MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
            )
        }
        setMeasuredDimension(width, MeasureSpec.getSize(heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        placement.layout(0, 0, placement.measuredWidth, placement.measuredHeight)
        if (placement.measuredHeight != reportedHeight) reportHeight()
    }

    fun reportHeight() {
        reportedHeight = placement.measuredHeight
        onHeightChange(reportedHeight)
    }
}
