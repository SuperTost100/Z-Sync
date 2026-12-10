package de.kjell.zencompanion

import android.content.pm.ActivityInfo
import de.kjell.zencompanion.ui.browser.pictureInPictureAspect
import de.kjell.zencompanion.ui.screens.fittedVideoRect
import de.kjell.zencompanion.ui.screens.fullscreenVideoOrientation
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * A fullscreen web video turns the screen to its own shape, and its Picture in
 * Picture window takes that shape within what Android accepts.
 */
class FullscreenVideoTests {

    @Test
    fun aWideVideoGoesSideways() {
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE, fullscreenVideoOrientation(1920, 1080))
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE, fullscreenVideoOrientation(641, 640))
    }

    @Test
    fun aTallVideoStaysUpright() {
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT, fullscreenVideoOrientation(1080, 1920))
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT, fullscreenVideoOrientation(640, 641))
    }

    @Test
    fun aSquareVideoTurnsWithThePhone() {
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR, fullscreenVideoOrientation(720, 720))
    }

    @Test
    fun aVideoOfUnknownSizeIsTakenAsWide() {
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE, fullscreenVideoOrientation(0, 0))
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE, fullscreenVideoOrientation(1280, 0))
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE, fullscreenVideoOrientation(-1, 720))
    }

    @Test
    fun aWideVideoOnAnUprightScreenSitsInABandAcrossTheMiddle() {
        // 16:9 on a 1080×2400 phone: 1080×607, centred.
        assertArrayEquals(intArrayOf(0, 896, 1080, 1503), fittedVideoRect(1080, 2400, 1920, 1080))
    }

    @Test
    fun aWideVideoOnAWiderScreenHasBarsAtTheSides() {
        // 16:9 on a 2400×1080 phone held sideways: 1920×1080, centred.
        assertArrayEquals(intArrayOf(240, 0, 2160, 1080), fittedVideoRect(2400, 1080, 1920, 1080))
    }

    @Test
    fun aVideoOfTheScreensShapeFillsIt() {
        assertArrayEquals(intArrayOf(0, 0, 2400, 1080), fittedVideoRect(2400, 1080, 1200, 540))
    }

    @Test
    fun anUnknownVideoSizeTakesTheWholeScreen() {
        assertArrayEquals(intArrayOf(0, 0, 1080, 2400), fittedVideoRect(1080, 2400, 0, 0))
        assertArrayEquals(intArrayOf(0, 0, 0, 0), fittedVideoRect(0, 0, 1920, 1080))
    }

    @Test
    fun aHugeVideoSizeDoesNotOverflow() {
        // 1:2 in billions: Int products would wrap and pick the wrong side.
        assertArrayEquals(
            intArrayOf(0, 120, 1080, 2280),
            fittedVideoRect(1080, 2400, 1_000_000_000, 2_000_000_000),
        )
        assertArrayEquals(intArrayOf(0, 1200, 1080, 1200), fittedVideoRect(1080, 2400, Int.MAX_VALUE, 1))
    }

    @Test
    fun thePictureInPictureWindowTakesTheVideosShape() {
        assertEquals(1920 to 1080, pictureInPictureAspect(1920, 1080))
        assertEquals(1080 to 1920, pictureInPictureAspect(1080, 1920))
        assertEquals(16 to 9, pictureInPictureAspect(0, 0))
        assertEquals(16 to 9, pictureInPictureAspect(1920, -1))
    }

    @Test
    fun thePictureInPictureWindowStaysWithinAndroidsLimits() {
        // Exactly 2.39:1 and 1:2.39 are allowed; anything beyond is clamped.
        assertEquals(239 to 100, pictureInPictureAspect(239, 100))
        assertEquals(100 to 239, pictureInPictureAspect(100, 239))
        assertEquals(239 to 100, pictureInPictureAspect(2400, 1000))
        assertEquals(100 to 239, pictureInPictureAspect(1000, 2400))
        assertEquals(239 to 100, pictureInPictureAspect(Int.MAX_VALUE, 1))
        assertEquals(100 to 239, pictureInPictureAspect(1, Int.MAX_VALUE))
    }
}
