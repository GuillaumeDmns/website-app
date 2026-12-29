package com.guillaumedamiens.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProviderInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.text.format.DateFormat
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import androidx.core.content.ContextCompat
import androidx.core.content.edit
import androidx.core.net.toUri
import es.antonborri.home_widget.HomeWidgetBackgroundIntent
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import kotlin.math.ceil
import java.util.Date

/**
 * Home screen widget (designs 1A and 1C): the next departures of the stop its user chose for it
 * ([WidgetConfigureActivity], the app's `WidgetSetupScreen`), one row per line and direction. Each widget has its own
 * stop: the app writes its departures under `w<id>_…` keys (`android_widgets.dart`), with their times, and the widget
 * makes what it shows of them each time it is drawn: the departures that left are dropped, and within the hour it
 * says how long until them ("4 min") when it can be drawn again every minute ([canShowTimeLeft]), the clock time
 * otherwise. It is drawn again by an alarm that doesn't wake the device ([scheduleRedraw]); the departures are fetched
 * again by the app, its refresh button, [WidgetRefreshWorker] and, once the screen is back on, by that alarm.
 *
 * Plain RemoteViews and size options, so that it looks the same from Android 7 (the app's minimum) to the latest.
 */
class NextDepartures : HomeWidgetProvider() {

    /** A line and direction as the app writes it: `line|background|text color|mode|destination|times` */
    private data class Row(
        val line: String,
        val background: Int,
        val foreground: Int,
        val mode: String,
        val destination: String,
        val departures: List<Departure>,
    )

    /** `seconds:state` (`l` real time, `d` late, `s` scheduled) */
    private data class Departure(val at: Long, val state: Char)

    companion object {
        private const val ACTION_REDRAW = "com.guillaumedamiens.app.widget.REDRAW"

        /** The refresh button, or the message of departures all gone: says so at once, then fetches them */
        private const val ACTION_REFRESH = "com.guillaumedamiens.app.widget.REFRESH"

        /** When the user last asked for them, removed by the app once it has answered (`android_widgets.dart`) */
        private const val TAPPED_AT = "widgets_tapped_at"

        /** Narrower than this (dp, more with a large text), a row leaves its following departure out rather than cut its destination */
        private const val NARROW_WIDTH = 260

        /** Fetched longer ago, the widget asks for its departures again as the screen comes back on */
        private const val STALE_MS = 10 * 60_000L

        /**
         * Fetched longer ago, its departures are said old: "Données de 18:12" in its header, their times without the
         * real-time color (the periodic fetch comes every 15 min while the screen is on)
         */
        private const val OLD_MS = 20 * 60_000L

        /** When the app last fetched the widgets' departures (ms since the epoch, written by the app) */
        private const val FETCHED_AT = "widgets_fetched_at"

        /** When the picker's preview was last drawn from a widget's own departures */
        private const val PREVIEW_AT = "widgets_preview_at"

        /** The system only takes a few previews an hour: one is enough */
        private const val PREVIEW_EVERY_MS = 60 * 60_000L

        /** When the widget last asked for them, so that a failure doesn't ask again at every redraw */
        private const val ASKED_AT = "widgets_asked_at"

        private fun key(widgetId: Int, name: String) = "w${widgetId}_$name"

        private fun ids(context: Context): IntArray =
            AppWidgetManager.getInstance(context).getAppWidgetIds(ComponentName(context, NextDepartures::class.java))

        /** Whether a departures widget has its stop */
        fun hasStops(context: Context): Boolean {
            val data = HomeWidgetPlugin.getData(context)
            return ids(context).any { data.contains(key(it, "stop_id")) }
        }

        /** Whether the widget can be drawn every minute on time (exact alarms), so as to show the time left */
        fun canShowTimeLeft(context: Context): Boolean =
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

        /** Draws every widget again, from what the app last wrote */
        fun redrawAll(context: Context) {
            val ids = ids(context)
            if (ids.isNotEmpty()) {
                context.sendBroadcast(Intent(context, NextDepartures::class.java).apply {
                    action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
                    putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
                })
            }
        }

        /** The app fetches the departures of every widget's stop in the background (`homeWidgetBackgroundCallback`) */
        fun requestRefresh(context: Context) {
            HomeWidgetPlugin.getData(context).edit { putString(ASKED_AT, System.currentTimeMillis().toString()) }
            HomeWidgetBackgroundIntent.getBroadcast(context, "guillaumedamiens://refreshdepartures".toUri()).send()
        }
    }

    private fun color(hex: String?, fallback: Int): Int =
        try {
            if (hex.isNullOrEmpty()) fallback else Color.parseColor("#$hex")
        } catch (e: IllegalArgumentException) {
            fallback
        }

    private fun parse(data: String?): List<Row> = data.orEmpty().split('\n').mapNotNull { line ->
        val parts = line.split('|')
        if (parts.size < 6) return@mapNotNull null
        Row(
            line = parts[0],
            background = color(parts[1], Color.DKGRAY),
            foreground = color(parts[2], Color.WHITE),
            mode = parts[3],
            destination = parts[4],
            departures = parts[5].split(',').mapNotNull { departure ->
                val at = departure.substringBefore(':').toLongOrNull() ?: return@mapNotNull null
                Departure(at * 1000, departure.substringAfter(':', "s").firstOrNull() ?: 's')
            },
        )
    }

    /** The rows still to come at [now]: their departures that left dropped, the soonest first */
    private fun upcoming(rows: List<Row>, now: Long): List<Row> = rows
        .map { row -> row.copy(departures = row.departures.filter { it.at > now }) }
        .filter { it.departures.isNotEmpty() }
        .sortedBy { it.departures.first().at }

    /** "4 min" within the hour when the widget is drawn every minute, else the clock time in the device's format */
    private fun label(context: Context, departure: Departure, now: Long, timeLeft: Boolean): String {
        val minutes = (departure.at - now) / 60_000
        return when {
            timeLeft && minutes < 1 -> context.getString(R.string.widget_soon)
            timeLeft && minutes < 60 -> context.getString(R.string.widget_minutes, minutes)
            // The time of Paris wherever the device is, as in the app (`parisTime`)
            else -> DateFormat.getTimeFormat(context)
                .apply { timeZone = java.util.TimeZone.getTimeZone("Europe/Paris") }
                .format(Date(departure.at))
        }
    }

    /** Old data ([OLD_MS]): no real-time color, nothing says those times are live any more */
    private fun stateColor(context: Context, departure: Departure, old: Boolean): Int = ContextCompat.getColor(context, when {
        old -> R.color.widget_text
        departure.state == 'l' -> R.color.widget_live
        departure.state == 'd' -> R.color.widget_late
        else -> R.color.widget_text
    })

    /** The departures shown after the first one: the next [count] that don't read the same ("18:57 18:57" for two trains) */
    private fun following(context: Context, row: Row, now: Long, timeLeft: Boolean, count: Int = 1): List<Departure> =
        row.departures.distinctBy { label(context, it, now, timeLeft) }.drop(1).take(count)

    /** "puis 12 et 47 min", as under the app's rows: one unit, clock times as soon as one is an hour away */
    private fun then(context: Context, following: List<Departure>, now: Long, timeLeft: Boolean): String? {
        if (following.isEmpty()) {
            return null
        }
        val minutes = following.map { (it.at - now) / 60_000 }
        if (following.size == 1 || !timeLeft || minutes.any { it >= 60 }) {
            val inMinutes = timeLeft && minutes.all { it < 60 }
            val labels = following.map { label(context, it, now, inMinutes) }
            return if (labels.size == 1) context.getString(R.string.widget_then, labels[0])
            else context.getString(R.string.widget_then_two, labels[0], labels[1])
        }
        return context.getString(R.string.widget_then_minutes, minutes[0], minutes[1])
    }

    /** What a screen reader says of the widget: its stop, how old its data are, then every row it shows */
    private fun description(context: Context, stopName: String, oldText: String?, rows: List<Row>, message: String, now: Long, timeLeft: Boolean) =
        buildList {
            add(context.getString(R.string.widget_departures_of, stopName))
            oldText?.let { add(it) }
            if (rows.isEmpty()) add(message)
            rows.forEach { row ->
                val first = label(context, row.departures.first(), now, timeLeft)
                add(listOfNotNull("${row.line} ${row.destination}", first, then(context, following(context, row, now, timeLeft), now, timeLeft)).joinToString(", "))
            }
        }.joinToString(". ")

    /** The badge, the destination and the next departure, the same in every row's layout */
    private fun RemoteViews.setRow(context: Context, row: Row, now: Long, timeLeft: Boolean, old: Boolean) {
        val first = row.departures.first()
        WidgetLayout.setBadge(this, row.line, row.mode, row.background, row.foreground)
        setTextViewText(R.id.tv_destination, row.destination)
        setTextViewText(R.id.tv_time, label(context, first, now, timeLeft))
        setTextColor(R.id.tv_time, stateColor(context, first, old))
    }

    /** Whether the widget's departures were fetched [OLD_MS] ago or more */
    private fun isOld(widgetData: SharedPreferences, widgetId: Int, now: Long): Boolean {
        val at = widgetData.getString(key(widgetId, "updated_at"), null)?.toLongOrNull() ?: return false
        return now - at >= OLD_MS
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_REFRESH -> {
                val now = System.currentTimeMillis().toString()
                val data = HomeWidgetPlugin.getData(context)
                data.edit { putString(TAPPED_AT, now).putString(ASKED_AT, now) }
                // The app takes seconds to start and fetch: without a word, the button seemed to do nothing
                onUpdate(context, AppWidgetManager.getInstance(context), ids(context), data)
                requestRefresh(context)
            }
            ACTION_REDRAW, AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED -> {
                draw(context, AppWidgetManager.getInstance(context), ids(context), HomeWidgetPlugin.getData(context))
            }
            else -> super.onReceive(context, intent)
        }
    }

    /** Placed, its stop chosen, new departures, the device started again: the periodic fetch is looked at too */
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        draw(context, appWidgetManager, appWidgetIds, widgetData)
        WidgetRefreshWorker.update(context)
    }

    /** Alone for the redraws: every minute the time left changes, the periodic fetch doesn't */
    private fun draw(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        val now = System.currentTimeMillis()
        appWidgetIds.forEach { widgetId -> render(context, appWidgetManager, widgetId, widgetData, now) }
        afterRender(context, widgetData, now)
    }

    /** Resized: the layout and the rows it holds may change (on every launcher, since Android 4.1) */
    override fun onAppWidgetOptionsChanged(context: Context, appWidgetManager: AppWidgetManager, appWidgetId: Int, newOptions: Bundle) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        render(context, appWidgetManager, appWidgetId, HomeWidgetPlugin.getData(context), System.currentTimeMillis())
    }

    /** A widget removed: its stop and departures are forgotten */
    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        HomeWidgetPlugin.getData(context).edit {
            for (id in appWidgetIds) {
                listOf("stop_id", "stop_name", "filter", "directions", "rows", "message", "stale", "updated", "updated_at", "old", "gone").forEach { remove(key(id, it)) }
            }
        }
    }

    /** The last widget removed: nothing left to draw nor fetch */
    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        context.getSystemService(AlarmManager::class.java).cancel(redrawIntent(context))
        WidgetRefreshWorker.update(context)
        // The picker shows the made-up stop again, not one the user no longer has
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            try {
                AppWidgetManager.getInstance(context)
                    .removeWidgetPreview(ComponentName(context, NextDepartures::class.java), AppWidgetProviderInfo.WIDGET_CATEGORY_HOME_SCREEN)
            } catch (e: Exception) {
                // Nothing to remove
            }
            HomeWidgetPlugin.getData(context).edit { remove(PREVIEW_AT) }
        }
    }

    private fun render(context: Context, appWidgetManager: AppWidgetManager, widgetId: Int, widgetData: SharedPreferences, now: Long) {
        val stopId = widgetData.getString(key(widgetId, "stop_id"), null)
        val options = appWidgetManager.getAppWidgetOptions(widgetId)
        val views = if (stopId == null) {
            choose(context, options, widgetId)
        } else {
            val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
            // Portrait height, which phones use; unknown (0) on some old launchers: as placed at first
            val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)
            val written = parse(widgetData.getString(key(widgetId, "rows"), null))
            val rows = upcoming(written, now)
            val refreshing = WidgetLayout.refreshingUntil(widgetData, TAPPED_AT, now) != null
            // Departures written, all of them left since: the data is old, not the stop without departures (it said
            // "Aucun départ prochainement" 11 hours on); a tap on the message fetches them again
            val stale = written.isNotEmpty() && rows.isEmpty()
            val message = (if (refreshing) context.getString(R.string.widget_refreshing) else null)
                ?: (if (stale) widgetData.getString(key(widgetId, "stale"), null) else null)
                ?: widgetData.getString(key(widgetId, "message"), null)
                ?: context.getString(R.string.widget_no_departure)
            val stopName = widgetData.getString(key(widgetId, "stop_name"), null).orEmpty()
            val timeLeft = canShowTimeLeft(context)
            val small = width in 1 until WidgetLayout.SMALL_WIDTH
            val old = isOld(widgetData, widgetId, now)
            // Old: when the data date from, in the warning color, rather than the time of the last fetch alone
            val oldText = if (old) widgetData.getString(key(widgetId, "old"), null) else null
            val shown = rows.take(if (small) smallFits(context, height) else listFits(context, height, rows.size).first)
            (if (small) small(context, width, height, stopName, shown, message, now, timeLeft, oldText)
            else list(context, widgetData, widgetId, width, height, stopName, rows, message, now, timeLeft, oldText)).apply {
                setContentDescription(R.id.widget_root, description(context, stopName, oldText, shown, message, now, timeLeft))
                // Its stop no longer exists: another one to choose, rather than its page, not found
                val gone = widgetData.getString(key(widgetId, "gone"), null) == "yes"
                setOnClickPendingIntent(R.id.widget_root, open(context,
                    if (gone) "guillaumedamiens://widget?id=$widgetId" else "guillaumedamiens://stop?id=${Uri.encode(stopId)}"))
                if (stale) {
                    setOnClickPendingIntent(R.id.tv_status_message, refreshIntent(context))
                }
            }
        }
        appWidgetManager.updateAppWidget(widgetId, views)
    }

    /** No stop yet: tapping it opens the choice of its stop in the app */
    private fun choose(context: Context, options: Bundle, widgetId: Int) = RemoteViews(context.packageName, R.layout.next_departures_choose).apply {
        // Under its sign
        WidgetLayout.fitText(this, context, R.id.tv_choose, context.getString(R.string.widget_choose_stop), 14,
            options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0) - 32, options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0) - 60)
        setOnClickPendingIntent(R.id.widget_root, open(context, "guillaumedamiens://widget?id=$widgetId"))
    }

    /** How many of [count] rows the list holds under [height] dp, and whether they all fit in their large form */
    private fun listFits(context: Context, height: Int, count: Int): Pair<Int, Boolean> {
        val room = height - WidgetLayout.HEADER
        return when {
            // Unknown on some old launchers: as placed at first
            height <= 0 -> 3 to false
            count * WidgetLayout.sp(context, 46) <= room -> count to true
            else -> (room / WidgetLayout.sp(context, 30)).coerceIn(1, 8) to false
        }
    }

    private fun list(
        context: Context, widgetData: SharedPreferences, widgetId: Int, width: Int, height: Int, stopName: String, rows: List<Row>,
        message: String, now: Long, timeLeft: Boolean, oldText: String?,
    ) = RemoteViews(context.packageName, R.layout.next_departures).apply {
        setTextViewText(R.id.tv_stop_name, stopName)
        val refreshing = WidgetLayout.refreshingUntil(widgetData, TAPPED_AT, now) != null
        setTextViewText(R.id.tv_updated, when {
            // Without departures, the message says it
            refreshing -> if (rows.isEmpty()) "" else context.getString(R.string.widget_refreshing)
            else -> oldText ?: widgetData.getString(key(widgetId, "updated"), null).orEmpty()
        })
        setTextColor(R.id.tv_updated, ContextCompat.getColor(context, if (oldText != null && !refreshing) R.color.widget_late else R.color.widget_text_muted))
        setOnClickPendingIntent(R.id.btn_refresh, refreshIntent(context))
        val (fits, large) = listFits(context, height, rows.size)
        val narrow = width > 0 && width < NARROW_WIDTH * WidgetLayout.sp(context, 16) / 16
        // The destinations whole on two lines where every row has the room ("Marne-…" three cells wide otherwise)
        val wholeNames = large &&
            rows.size * (WidgetLayout.sp(context, 46) + WidgetLayout.line(context, 15)) <= height - WidgetLayout.HEADER
        // In the compact form, the longest destinations on two lines as far as what the rows leave holds them, first ones
        // first (about 0.5 em a letter beside the badge and the times)
        val destinationWidth = width - 34 - WidgetLayout.sp(context, 22) - 18 - WidgetLayout.sp(context, 48) - if (narrow) 0 else 48
        val secondLine = maxOf(0, twoLines(14) - WidgetLayout.sp(context, 30))
        var spare = if (large || height <= 0) 0 else height - WidgetLayout.HEADER - minOf(fits, rows.size) * WidgetLayout.sp(context, 30)
        val whole = if (wholeNames) rows else rows.take(fits).filter { row ->
            (width > 0 && row.destination.length * WidgetLayout.sp(context, 14) * 0.5 > destinationWidth && (secondLine == 0 || spare >= secondLine)).also { if (it) spare -= secondLine }
        }
        val size = if (large) WidgetLayout.sp(context, 15) else nameSize(context, rows.take(fits), whole, 14, destinationWidth, WidgetLayout.sp(context, 30))
        removeAllViews(R.id.rows)
        rows.take(fits).forEach { row ->
            addView(R.id.rows, RemoteViews(context.packageName, if (large) R.layout.next_departures_row_large else R.layout.next_departures_row).apply {
                setRow(context, row, now, timeLeft, oldText != null)
                setDestination(row.destination, size, row in whole)
                val following = following(context, row, now, timeLeft, if (large && !narrow) 2 else 1)
                val shown = following.isNotEmpty() && (large || !narrow)
                setViewVisibility(R.id.tv_next, if (shown) View.VISIBLE else if (large || narrow) View.GONE else View.INVISIBLE)
                if (shown) {
                    setTextViewText(R.id.tv_next, if (large) then(context, following, now, timeLeft) else label(context, following.first(), now, timeLeft))
                }
            })
        }
        setViewVisibility(R.id.rows, if (rows.isEmpty()) View.GONE else View.VISIBLE)
        setViewVisibility(R.id.tv_status_message, if (rows.isEmpty()) View.VISIBLE else View.GONE)
        setTextViewText(R.id.tv_status_message, message)
    }

    /** What the paddings (17 dp) and the stop's name leave to the rows: a badge's line over a time's */
    private fun smallRoom(context: Context, height: Int) = height - 17 - WidgetLayout.line(context, 14)

    private fun smallRow(context: Context) = 6 + WidgetLayout.sp(context, 20) + WidgetLayout.line(context, 22)

    private fun smallFits(context: Context, height: Int): Int =
        if (height <= 0) 1 else (smallRoom(context, height) / smallRow(context)).coerceIn(1, 4)

    /** A name on two lines: Android doesn't end one after a hyphen by itself ("Saint-Germain-en-La / ye") */
    private fun breakable(name: String) = name.replace("-", "-\u200B")

    /** A row's destination on two lines or one, at [size] dp ([nameSize]) */
    private fun RemoteViews.setDestination(name: String, size: Int, twoLines: Boolean) {
        if (twoLines) {
            setTextViewText(R.id.tv_destination, breakable(name))
            setInt(R.id.tv_destination, "setMaxLines", 2)
        }
        setTextViewTextSize(R.id.tv_destination, TypedValue.COMPLEX_UNIT_DIP, size.toFloat())
    }

    /** The height in dp of a destination on two lines of [size] dp, the smallest it is made: often a row's own with a large text */
    private fun twoLines(size: Int) = 2 * ceil(size * 1.34).toInt()

    /**
     * The size in dp of the destinations of [rows], of [size] sp: with a large system text, as large as they are all
     * whole in [width] dp, those of [wholeNames] on two lines (which seldom end where their words do); one for them all
     */
    private fun nameSize(context: Context, rows: List<Row>, wholeNames: Collection<Row>, size: Int, width: Int, rowHeight: Int) = rows.minOfOrNull { row ->
        if (row in wholeNames) {
            WidgetLayout.fittedSize(context, row.destination.replace('-', ' '), size, width * 4 / 5, maxOf(rowHeight, twoLines(size)))
        } else {
            WidgetLayout.fittedSize(context, row.destination.replace(' ', '\u00a0'), size, width, WidgetLayout.line(context, size))
        }
    } ?: size

    private fun small(
        context: Context, width: Int, height: Int, stopName: String, rows: List<Row>, message: String, now: Long, timeLeft: Boolean, oldText: String?,
    ) = RemoteViews(context.packageName, R.layout.next_departures_small).apply {
        setTextViewText(R.id.tv_stop_name, breakable(stopName))
        // A second line for a long name (about 0.55 em a letter), or for the age of old data, where the rows leave one
        val left = if (height <= 0) 0 else smallRoom(context, height) - rows.size * smallRow(context)
        val second = if (oldText != null || stopName.length * WidgetLayout.sp(context, 14) * 0.55 > width - 34) WidgetLayout.line(context, 14) else 0
        setViewVisibility(R.id.tv_updated, if (oldText != null && rows.isNotEmpty() && left >= WidgetLayout.line(context, 12)) View.VISIBLE else View.GONE)
        setTextViewText(R.id.tv_updated, oldText.orEmpty())
        // Then the long destinations whole on two lines ("Marne-la-Vallée Chessy"), first ones first, as far as what is left
        // holds them
        val nameWidth = width - 28 - WidgetLayout.sp(context, 20)
        val secondLine = maxOf(0, twoLines(13) - WidgetLayout.sp(context, 20))
        var spare = left - second
        val wholeNames = rows.filter { row ->
            (width > 0 && row.destination.length * WidgetLayout.sp(context, 13) * 0.5 > nameWidth && (secondLine == 0 || spare >= secondLine)).also { if (it) spare -= secondLine }
        }
        val stopRoom = spare + second
        val size = nameSize(context, rows, wholeNames, 13, nameWidth, WidgetLayout.sp(context, 20))
        // A single row higher than its room (a large text in the lowest widget): the stop's name at its usual size, then
        // the time as large as what is left, rather than the name cut under the row
        val timeSize = if (height <= 0 || rows.isEmpty() || left >= 0) 0 else {
            setTextViewTextSize(R.id.tv_stop_name, TypedValue.COMPLEX_UNIT_DIP, 14f)
            ((height - 17 - 19 - 6 - WidgetLayout.sp(context, 20)) / 1.34).toInt().coerceIn(14, WidgetLayout.sp(context, 22))
        }
        setInt(R.id.tv_stop_name, "setMaxLines", if (oldText == null && stopRoom >= WidgetLayout.line(context, 14)) 2 else 1)
        // The following departure beside the next one only where both are whole ("11:04 PM 11:09 PM", a large text): never
        // a figure cut
        fun both(first: String, next: String) = width <= 0 ||
            first.length * WidgetLayout.sp(context, 22) * 0.46 + 8 + next.length * WidgetLayout.sp(context, 13) * 0.5 <= width - 34
        removeAllViews(R.id.rows)
        rows.forEach { row ->
            addView(R.id.rows, RemoteViews(context.packageName, R.layout.next_departures_small_row).apply {
                setRow(context, row, now, timeLeft, oldText != null)
                setDestination(row.destination, size, row in wholeNames)
                if (timeSize > 0) setTextViewTextSize(R.id.tv_time, TypedValue.COMPLEX_UNIT_DIP, timeSize.toFloat())
                val next = following(context, row, now, timeLeft).firstOrNull()?.let { label(context, it, now, timeLeft) }.orEmpty()
                setTextViewText(R.id.tv_next, if (both(label(context, row.departures.first(), now, timeLeft), next)) next else "")
            })
        }
        setViewVisibility(R.id.rows, if (rows.isEmpty()) View.GONE else View.VISIBLE)
        setViewVisibility(R.id.tv_status_message, if (rows.isEmpty()) View.VISIBLE else View.GONE)
        setTextViewText(R.id.tv_status_message, message)
        WidgetLayout.fitText(this, context, R.id.tv_status_message, message, 13, width - 34, smallRoom(context, height))
    }

    /**
     * In the launcher's widget picker, the widget as it looks with the user's own stop instead of the made-up one of
     * `next_departures_preview.xml` (Android 15, generated previews): the first widget that has departures, its times as
     * clock times (the picker doesn't redraw them), at most once an hour. Nothing before Android 15, nor without a
     * widget placed yet: the layout's preview stays.
     */
    private fun updatePreview(context: Context, widgetData: SharedPreferences, configured: List<Int>, now: Long) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            return
        }
        val last = widgetData.getString(PREVIEW_AT, null)?.toLongOrNull() ?: 0
        if (now - last < PREVIEW_EVERY_MS) {
            return
        }
        val widgetId = configured.firstOrNull { upcoming(parse(widgetData.getString(key(it, "rows"), null)), now).isNotEmpty() } ?: return
        val rows = upcoming(parse(widgetData.getString(key(widgetId, "rows"), null)), now)
        val stopName = widgetData.getString(key(widgetId, "stop_name"), null).orEmpty()
        val preview = list(context, widgetData, widgetId, 0, 0, stopName, rows, "", now, timeLeft = false, oldText = null)
        try {
            val set = AppWidgetManager.getInstance(context).setWidgetPreview(
                ComponentName(context, NextDepartures::class.java), AppWidgetProviderInfo.WIDGET_CATEGORY_HOME_SCREEN, preview)
            if (set) {
                widgetData.edit { putString(PREVIEW_AT, now.toString()) }
            }
        } catch (e: Exception) {
            // A launcher or a system that refuses it: the layout's preview stays
        }
    }

    /** Fetches the departures of every widget's stop again, without opening the app */
    private fun refreshIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context,
        1,
        Intent(context, NextDepartures::class.java).setAction(ACTION_REFRESH),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    /** Opens the app at [uri] (its stop, or the choice of its stop) */
    private fun open(context: Context, uri: String): PendingIntent =
        HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, uri.toUri())

    /** After drawing: the next redraw, and new departures once the screen is back on if stale */
    private fun afterRender(context: Context, widgetData: SharedPreferences, now: Long) {
        val configured = ids(context).filter { widgetData.contains(key(it, "stop_id")) }
        if (configured.isEmpty()) {
            return
        }
        updatePreview(context, widgetData, configured, now)
        scheduleRedraw(context, configured.flatMap { parse(widgetData.getString(key(it, "rows"), null)) }, now,
            // A refresh that never answered is said no longer; departures that become old are said so
            configured.mapNotNull { widgetData.getString(key(it, "updated_at"), null)?.toLongOrNull()?.plus(OLD_MS) } +
                listOfNotNull(WidgetLayout.refreshingUntil(widgetData, TAPPED_AT, now)))

        val fetchedAt = widgetData.getString(FETCHED_AT, null)?.toLongOrNull() ?: 0
        val askedAt = widgetData.getString(ASKED_AT, null)?.toLongOrNull() ?: 0
        val interactive = context.getSystemService(PowerManager::class.java).isInteractive
        if (interactive && now - fetchedAt > STALE_MS && now - askedAt > STALE_MS / 2) {
            requestRefresh(context)
        }
    }

    /**
     * The next time a widget changes by itself: a departure leaves, comes within the hour, or its minutes left change
     * (when shown). An alarm that doesn't wake the device: while the screen is off it waits, and comes as it is on
     * again, so the widget is up to date when seen. Exact when Android allows it, so that the minutes are on time.
     * Without any departure left, one more after [STALE_MS] all the same: the redraw it brings with the screen on asks
     * for new departures ([afterRender]); without it, nothing asked for them but [WidgetRefreshWorker], which runs
     * with the screen on only and which the system holds back for hours for an app seldom opened. At [others]
     * too: a refresh asked for that never answered being said no longer, departures getting old ([OLD_MS]) being said so.
     */
    private fun scheduleRedraw(context: Context, rows: List<Row>, now: Long, others: List<Long>) {
        val timeLeft = canShowTimeLeft(context)
        val next = rows.flatMap { it.departures }.filter { it.at > now }.flatMap { departure ->
            val left = departure.at - now
            buildList {
                add(departure.at + 1000)
                if (timeLeft) {
                    if (left >= 3_600_000) add(departure.at - 3_600_000 + 500)
                    // The minutes shown go down when the time left goes under a whole number of minutes
                    else add(departure.at - (left / 60_000) * 60_000 + 500)
                }
            }
        }.plus(others).filter { it > now }.minOrNull()
        val alarms = context.getSystemService(AlarmManager::class.java)
        val intent = redrawIntent(context)
        when {
            next == null -> alarms.set(AlarmManager.RTC, now + STALE_MS, intent)
            timeLeft -> alarms.setExact(AlarmManager.RTC, next, intent)
            else -> alarms.set(AlarmManager.RTC, next, intent)
        }
    }

    private fun redrawIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context,
        0,
        Intent(context, NextDepartures::class.java).setAction(ACTION_REDRAW),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
