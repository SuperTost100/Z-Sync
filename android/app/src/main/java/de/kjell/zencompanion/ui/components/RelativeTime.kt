package de.kjell.zencompanion.ui.components

import android.text.format.DateUtils
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import de.kjell.zencompanion.R
import kotlin.math.abs

/**
 * How long ago [millis] was, in whole minutes and up, the way the lists print
 * it. Under a minute it says "Just now": DateUtils would say "0 minutes ago".
 */
@Composable
internal fun relativeTime(millis: Long): String {
    val justNow = stringResource(R.string.common_just_now)
    val now = System.currentTimeMillis()
    if (isJustNow(millis, now)) return justNow
    return DateUtils.getRelativeTimeSpanString(millis, now, DateUtils.MINUTE_IN_MILLIS).toString()
}

/**
 * Less than a minute apart, either way: a clock a few seconds ahead of the
 * one that wrote the time would otherwise read "In 0 minutes".
 */
internal fun isJustNow(millis: Long, now: Long): Boolean =
    abs(now - millis) < DateUtils.MINUTE_IN_MILLIS
