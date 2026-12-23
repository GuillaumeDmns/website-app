package com.guillaumedamiens.app

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.util.TypedValue
import android.widget.RemoteViews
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

    /**
     * The text [view] of [size] sp in a small widget, [width] by [height] dp free for it: with a large system text it
     * grows as far as it is whole there, never cut nor broken within a word
     */
    fun fitText(views: RemoteViews, context: Context, view: Int, text: String, size: Int, width: Int, height: Int) {
        views.setTextViewTextSize(view, TypedValue.COMPLEX_UNIT_DIP, fittedSize(context, text, size, width, height).toFloat())
    }

    /** The size in dp [fitText] gives [text] */
    fun fittedSize(context: Context, text: String, size: Int, width: Int, height: Int): Int {
        if (width <= 0 || height <= 0) return sp(context, size)
        val longest = text.split(' ').maxOf { it.length }
        var dp = sp(context, size)
        // About 0.55 em a letter, a line more than the letters fill for the words that don't end where the lines do
        fun fits() = longest * dp * 0.55 <= width && ceil(text.length * dp * 0.5 / width) * dp * 1.34 <= height
        while (dp > size && !fits()) dp--
        return dp
    }

    /** The height in dp of a line of text of [size] sp, its font's own margins included */
    fun line(context: Context, size: Int): Int = ceil(sp(context, size) * 1.34).toInt()

    /** A refresh asked for by the user is said ("Actualisation…") until the app answers, this long at most */
    private const val REFRESHING_MS = 20_000L

    /** Until when the refresh asked for at [key] is said to be going on; null once answered (the app removes it) or too old */
    fun refreshingUntil(data: SharedPreferences, key: String, now: Long): Long? =
        data.getString(key, null)?.toLongOrNull()?.let { it + REFRESHING_MS }?.takeIf { it > now }

    /**
     * A line's badge as the app draws it (`LineBadge`): a round metro, a rounded train, a square bus, a tram between
     * two bars of its color, the buses replacing a train white, framed in the train's color, a bus before its name
     */
    fun setBadge(views: RemoteViews, name: String, mode: String, background: Int, foreground: Int) = views.run {
        val onWhite = mode == "tram" || mode == "replacement"
        setTextViewText(R.id.tv_line, name)
        setTextColor(R.id.tv_line, if (onWhite) Color.BLACK else foreground)
        setTextViewCompoundDrawablesRelative(
            R.id.tv_line, if (mode == "replacement") R.drawable.widget_badge_bus_pictogram else 0, 0, 0, 0,
        )
        setImageViewResource(R.id.iv_badge, when (mode) {
            "metro" -> R.drawable.widget_badge_round
            "bus", "noctilien" -> R.drawable.widget_badge_bus
            "tram" -> R.drawable.widget_badge_tram
            "replacement" -> R.drawable.widget_badge_replacement
            else -> R.drawable.widget_badge_rail
        })
        setInt(R.id.iv_badge, "setColorFilter", background)
        // Not tinted: behind the bars and the frame
        setInt(R.id.iv_badge, "setBackgroundResource", when (mode) {
            "tram" -> R.color.badge_white
            "replacement" -> R.drawable.widget_badge_bus
            else -> 0
        })
    }
}
