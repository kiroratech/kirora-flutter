package io.kirora.flutter

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.View.MeasureSpec
import android.view.ViewGroup
import android.widget.FrameLayout
import com.kirora.androidsdk.ui.KiroraElements
import io.flutter.embedding.android.FlutterView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.ArgumentCaptor
import org.mockito.Mockito.eq
import org.mockito.Mockito.isNull
import org.mockito.Mockito.mock
import org.mockito.Mockito.verify
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.nio.ByteBuffer

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class InAppViewsTest {
    private val activity: Activity = Robolectric.buildActivity(Activity::class.java).setup().get()
    private val flutterView = FlutterView(activity).also { activity.setContentView(it) }
    private val before = flutterView.childCount
    private val messenger = mock(BinaryMessenger::class.java)
    private val markers = ElementMarkers(messenger, null)

    private fun call(method: String, vararg args: Pair<String, Any?>): MethodChannel.Result {
        val result = mock(MethodChannel.Result::class.java)
        markers.onMethodCall(MethodCall(method, mapOf(*args)), result)
        shadowOf(Looper.getMainLooper()).idle()
        return result
    }

    private fun set(visible: Boolean = true, id: String = "export") =
        call("set", "key" to 1, "id" to id, "visible" to visible, "x" to 10.0, "y" to 20.0, "width" to 30.0, "height" to 40.0)

    private val marker: View get() = flutterView.getChildAt(before)

    @Test
    fun aMarkerLiesOverItsWidgetAndHidesWithIt() {
        markers.activity = activity
        set()
        val density = activity.resources.displayMetrics.density
        val place = marker.layoutParams as FrameLayout.LayoutParams
        assertEquals("export", KiroraElements.getElementId(marker))
        assertEquals(listOf(10f, 20f, 30f, 40f), listOf(place.leftMargin, place.topMargin, place.width, place.height).map { it / density })
        assertEquals(View.VISIBLE, marker.visibility)

        call("set", "key" to 1, "id" to "export", "visible" to false)
        assertEquals("still there, to be scrolled to", before + 1, flutterView.childCount)
        assertEquals(View.INVISIBLE, marker.visibility)

        val gone = marker
        call("remove", "key" to 1)
        assertEquals(before, flutterView.childCount)
        assertNull(KiroraElements.getElementId(gone))
    }

    @Test
    fun markersSetBeforeTheScreenAreAddedWithItAndAResetClearsThem() {
        set()
        assertEquals(before, flutterView.childCount)
        markers.activity = activity
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("export", KiroraElements.getElementId(marker))
        call("reset")
        assertEquals(before, flutterView.childCount)
    }

    @Test
    fun dartHearsWhetherAMarkerWasPlaced() {
        verify(set()).success(false)
        verify(set(visible = false)).success(false)
        markers.activity = activity
        shadowOf(Looper.getMainLooper()).idle()
        verify(set()).success(true)
    }

    @Test
    fun aScreenWithNoFlutterViewYetAsksDartToSendTheElementsAgain() {
        activity.setContentView(View(activity))
        set()
        markers.activity = activity
        shadowOf(Looper.getMainLooper()).idle()
        val sent = ArgumentCaptor.forClass(ByteBuffer::class.java)
        verify(messenger).send(eq("io.kirora.flutter/elements"), sent.capture(), isNull())
        assertEquals("sendAgain", StandardMethodCodec.INSTANCE.decodeMethodCall(sent.value.apply { flip() }).method)
        verify(set()).success(false)

        activity.setContentView(flutterView)
        verify(set()).success(true)
        assertEquals("export", KiroraElements.getElementId(marker))
    }

    @Test
    fun aMarkerMovesToANewFlutterViewOnTheSameScreen() {
        markers.activity = activity
        set()
        val old = marker
        val newView = FlutterView(activity)
        val children = newView.childCount
        activity.setContentView(newView)
        verify(set()).success(true)
        assertEquals(before, flutterView.childCount)
        assertEquals(old, newView.getChildAt(children))
    }

    @Test
    fun aMarkerMovesWhenBothFlutterViewsStayOnTheScreen() {
        markers.activity = activity
        set()
        val old = marker
        val newView = FlutterView(activity)
        val children = newView.childCount
        // First, so it is the one found: a test has no engine to tell the two apart.
        (flutterView.parent as ViewGroup).addView(newView, 0)
        verify(set()).success(true)
        assertEquals(before, flutterView.childCount)
        assertEquals(old, newView.getChildAt(children))
    }

    @Test
    fun aPlacementMeasuredBeforeItIsInAWindowDoesNotCrash() {
        val container = PlacementContainer(activity) {}
        container.measure(MeasureSpec.makeMeasureSpec(300, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(1, MeasureSpec.EXACTLY))
        assertEquals(300, container.measuredWidth)
    }

    @Test
    fun aPlacementTakesFluttersSizeAndTellsItsOwn() {
        val told = mutableListOf<Int>()
        val container = PlacementContainer(activity) { told += it }
        container.placement.placementId = "home_top"
        activity.setContentView(container)
        container.measure(MeasureSpec.makeMeasureSpec(300, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(1, MeasureSpec.EXACTLY))
        container.layout(0, 0, 300, 1)
        assertEquals(1, container.height)
        assertEquals("no message, no height", 0, container.placement.height)
        container.placement.minimumHeight = 120
        container.measure(MeasureSpec.makeMeasureSpec(300, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(1, MeasureSpec.EXACTLY))
        container.layout(0, 0, 300, 1)
        assertEquals("not Flutter's 1", 120, container.placement.height)
        assertEquals(listOf(120), told)
    }
}
