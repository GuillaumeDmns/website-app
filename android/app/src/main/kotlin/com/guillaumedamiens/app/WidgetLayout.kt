package com.guillaumedamiens.app

import android.content.Context
import android.content.SharedPreferences
import android.util.TypedValue
import kotlin.math.ceil

/** What the home screen widgets count their rows with ([NextDepartures], [LinesTraffic]) */
internal object WidgetLayout {
    /** The header of the lists and the padding under them, in dp */
    const val HEADER = 52

    /** Narrower than this (dp, the launcher's minimum width in portrait): the small layouts */
    const val SMALL_WIDTH = 200

    /**
     * [size] sp in dp with the system's text size, as the layouts' heights in sp are laid out (Android 14+ enlarges
     * big sizes less than small ones): the rows counted are the ones that fit, whatever the text's size
     */
    fun sp(context: Context, size: Int): Int {
        val metrics = context.resources.displayMetrics
        return ceil(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, size.toFloat(), metrics) / metrics.density).toInt()
    }

    /** The height in dp of a line of text of [size] sp, its font's own margins included */
    fun line(context: Context, size: Int): Int = ceil(sp(context, size) * 1.34).toInt()

    /** A refresh asked for by the user is said ("Actualisation…") until the app answers, this long at most */
    private const val REFRESHING_MS = 20_000L

    /** Until when the refresh asked for at [key] is said to be going on; null once answered (the app removes it) or too old */
    fun refreshingUntil(data: SharedPreferences, key: String, now: Long): Long? =
        data.getString(key, null)?.toLongOrNull()?.let { it + REFRESHING_MS }?.takeIf { it > now }
}
