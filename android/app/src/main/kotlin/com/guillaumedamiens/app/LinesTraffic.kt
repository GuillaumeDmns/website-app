package com.guillaumedamiens.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.PowerManager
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

/**
 * Home screen widget "Mes lignes": the traffic of the user's favorite lines, the interrupted and disrupted ones first
 * with their first disruption's title. No setup: every such widget shows the same lines, which the app writes
 * (`traffic_widget.dart`): `traffic_rows` (`id|name|background|text color|mode|state|title`, state `b` interrupted,
 * `d` disrupted, `w` works alone, `n` normal), `traffic_message`, `traffic_updated`, `traffic_old` ("Données de 18:12",
 * said instead once they are [OLD_MS] old), `traffic_fetched_at`. Fetched by the app's home
 * page, its refresh button, [WidgetRefreshWorker] every 15 min while the screen is on, and as the screen comes back on
 * when over 10 min old; the traffic is the backend's snapshot of the whole network, which costs no PRIM quota.
 * Tapping a line opens it, the rest of the widget the traffic page.
 */
class LinesTraffic : HomeWidgetProvider() {

    private data class Row(
        val id: String,
        val name: String,
        val background: Int,
        val foreground: Int,
        val mode: String,
        val state: Char,
        val title: String,
    )

    companion object {
        private const val ACTION_REDRAW = "com.guillaumedamiens.app.widget.REDRAW_TRAFFIC"

        /** The refresh button: says so at once, then fetches the traffic */
        private const val ACTION_REFRESH = "com.guillaumedamiens.app.widget.TRAFFIC_REFRESH"

        /** When the user last asked for it, removed by the app once it has answered (`traffic_widget.dart`) */
        private const val TAPPED_AT = "traffic_tapped_at"
        private const val STALE_MS = 10 * 60_000L

        /** Fetched longer ago, the traffic is said old, as the departures widget's times ([NextDepartures]) */
        private const val OLD_MS = 20 * 60_000L

        /** The height (sp) of a line's row without a disruption's title */
        private const val ROW = 34
        private const val FETCHED_AT = "traffic_fetched_at"
        private const val ASKED_AT = "traffic_asked_at"

        fun ids(context: Context): IntArray =
            AppWidgetManager.getInstance(context).getAppWidgetIds(ComponentName(context, LinesTraffic::class.java))

        /** The app fetches the traffic of the favorite lines in the background (`homeWidgetBackgroundCallback`) */
        fun requestRefresh(context: Context) {
            HomeWidgetPlugin.getData(context).edit { putString(ASKED_AT, System.currentTimeMillis().toString()) }
            HomeWidgetBackgroundIntent.getBroadcast(context, "guillaumedamiens://refreshtraffic".toUri()).send()
        }

        private fun refreshIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
            context,
            1,
            Intent(context, LinesTraffic::class.java).setAction(ACTION_REFRESH),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    private fun color(hex: String?, fallback: Int): Int =
        try {
            if (hex.isNullOrEmpty()) fallback else Color.parseColor("#$hex")
        } catch (e: IllegalArgumentException) {
            fallback
        }

    private fun parse(data: String?): List<Row> = data.orEmpty().split('\n').mapNotNull { line ->
        val parts = line.split('|')
        if (parts.size < 7 || parts[0].isEmpty()) return@mapNotNull null
        Row(
            id = parts[0],
            name = parts[1],
            background = color(parts[2], Color.DKGRAY),
            foreground = color(parts[3], Color.WHITE),
            mode = parts[4],
            state = parts[5].firstOrNull() ?: 'n',
            title = parts[6],
        )
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        draw(context, appWidgetManager, appWidgetIds, widgetData)
        WidgetRefreshWorker.update(context)
    }

    private fun draw(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        appWidgetIds.forEach { render(context, appWidgetManager, it, widgetData) }
        afterRender(context, widgetData)
    }

    override fun onAppWidgetOptionsChanged(context: Context, appWidgetManager: AppWidgetManager, appWidgetId: Int, newOptions: Bundle) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        render(context, appWidgetManager, appWidgetId, HomeWidgetPlugin.getData(context))
    }

    /** The last one removed: the periodic fetch stops unless a departures widget still needs it */
    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        context.getSystemService(AlarmManager::class.java).cancel(redrawIntent(context))
        WidgetRefreshWorker.update(context)
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_REFRESH -> {
                val now = System.currentTimeMillis().toString()
                val data = HomeWidgetPlugin.getData(context)
                data.edit { putString(TAPPED_AT, now).putString(ASKED_AT, now) }
                onUpdate(context, AppWidgetManager.getInstance(context), ids(context), data)
                requestRefresh(context)
            }
            ACTION_REDRAW -> draw(context, AppWidgetManager.getInstance(context), ids(context), HomeWidgetPlugin.getData(context))
            else -> super.onReceive(context, intent)
        }
    }

    private fun render(context: Context, appWidgetManager: AppWidgetManager, widgetId: Int, widgetData: SharedPreferences) {
        val options = appWidgetManager.getAppWidgetOptions(widgetId)
        // Portrait height, which phones use; unknown (0) on some old launchers: as placed at first
        val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)
        val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
        val small = width in 1 until WidgetLayout.SMALL_WIDTH
        val rows = parse(widgetData.getString("traffic_rows", null))
        // Nothing written yet: the app has never run since the widget came
        val message = widgetData.getString("traffic_message", null)
            ?: context.getString(if (widgetData.contains("traffic_lines")) R.string.traffic_widget_loading else R.string.traffic_widget_open_app)
        val fetchedAt = widgetData.getString(FETCHED_AT, null)?.toLongOrNull() ?: 0
        val oldText = if (rows.isNotEmpty() && System.currentTimeMillis() - fetchedAt >= OLD_MS) widgetData.getString("traffic_old", null) else null
        val views = RemoteViews(context.packageName, R.layout.lines_traffic).apply {
            val refreshing = WidgetLayout.refreshingUntil(widgetData, TAPPED_AT, System.currentTimeMillis()) != null
            setTextViewText(R.id.tv_updated, when {
                refreshing -> context.getString(R.string.widget_refreshing)
                else -> oldText ?: widgetData.getString("traffic_updated", null).orEmpty()
            })
            setTextColor(R.id.tv_updated, ContextCompat.getColor(context, if (oldText != null && !refreshing) R.color.widget_late else R.color.widget_text_muted))
            // Room for one of them only: the title, or how old the data are
            val said = oldText != null || refreshing
            setViewVisibility(R.id.tv_updated, if (small && !said) View.GONE else View.VISIBLE)
            setViewVisibility(R.id.tv_widget_title, if (small && said) View.GONE else View.VISIBLE)
            if (small) WidgetLayout.fitText(this, context, R.id.tv_widget_title, context.getString(R.string.traffic_widget_title).replace(' ', '\u00a0'), 15, width - 70, 30)
            // A single cell high: its line that goes the worst rather than a title over nothing
            val titled = 6 + WidgetLayout.line(context, 14) + WidgetLayout.line(context, 12)
            val bare = height in 1 until
                maxOf(WidgetLayout.HEADER + WidgetLayout.sp(context, ROW), if (small || rows.firstOrNull()?.title.isNullOrEmpty()) 0 else WidgetLayout.HEADER - 10 + titled)
            setViewVisibility(R.id.header, if (bare) View.GONE else View.VISIBLE)
            setViewVisibility(R.id.btn_refresh, if (bare) View.GONE else View.VISIBLE)
            // A row under the title in a single cell: the bottom of its second line's letters was cut by the margin
            val tight = height in 1 until WidgetLayout.HEADER + titled
            if (bare || tight) {
                val density = context.resources.displayMetrics.density
                setViewPadding(R.id.content, (16 * density).toInt(), (6 * density).toInt(), (16 * density).toInt(), 0)
            }
            setOnClickPendingIntent(R.id.btn_refresh, refreshIntent(context))
            setOnClickPendingIntent(R.id.widget_root, open(context, "guillaumedamiens://traffic"))
            removeAllViews(R.id.rows)
            fill(context, rows, width, if (height <= 0) 130 else height - if (bare) 10 else WidgetLayout.HEADER, small, oldText != null)
            setViewVisibility(R.id.rows, if (rows.isEmpty()) View.GONE else View.VISIBLE)
            setViewVisibility(R.id.tv_status_message, if (rows.isEmpty()) View.VISIBLE else View.GONE)
            setTextViewText(R.id.tv_status_message, message)
            if (bare) {
                // How to add a line, as much of it as one cell holds
                setTextViewTextSize(R.id.tv_status_message, TypedValue.COMPLEX_UNIT_SP, 12f)
                setInt(R.id.tv_status_message, "setMaxLines", maxOf(1, (height - 16) / WidgetLayout.line(context, 12)))
            }
        }
        appWidgetManager.updateAppWidget(widgetId, views)
    }

    /**
     * The rows [room] dp hold: one per line when they all fit, their titles on two lines if some room is left; else
     * the lines that go wrong, then the others on a single row, their traffic said once.
     */
    private fun RemoteViews.fill(context: Context, rows: List<Row>, width: Int, room: Int, small: Boolean, old: Boolean) {
        val one = WidgetLayout.sp(context, ROW)
        val titled = 6 + WidgetLayout.line(context, 14) + WidgetLayout.line(context, 12)
        // Two cells wide with a large text: every state at the one size that keeps "Perturbation" whole
        val stateSize = if (!small) 0 else WidgetLayout.fittedSize(context, context.getString(R.string.traffic_widget_interrupted), 14,
            width - 42 - WidgetLayout.sp(context, 22), 2 * WidgetLayout.line(context, 14))
        val stateLine = ceil(stateSize * 1.34).toInt()
        fun height(row: Row) = when {
            small && row.state != 'n' -> maxOf(one, 6 + 2 * stateLine)
            !small && row.title.isNotEmpty() -> maxOf(one, titled)
            else -> one
        }
        fun fitting(rows: List<Row>, room: Int): List<Row> {
            var left = room
            return rows.takeWhile { row -> left -= height(row); left >= 0 }
        }
        val (normal, wrong) = rows.partition { it.state == 'n' }
        val together = normal.size > 1 && rows.sumOf(::height) > room
        val normalHeight = if (small) 6 + WidgetLayout.sp(context, 22) + stateLine else one
        // The lines that go wrong first: the row of the others only once they are all there
        val rest = together && wrong.sumOf(::height) + normalHeight <= room
        val alone = if (rest) wrong else fitting(rows, room).ifEmpty { rows.take(1) }
        // The titles too long for a line (about 0.5 em a letter beside the badge) on two, first ones first, as far as what
        // the rows leave holds them
        val titleWidth = if (width <= 0) 0 else width - 42 - WidgetLayout.sp(context, 22)
        var spare = room - alone.sumOf(::height) - if (rest) normalHeight else 0
        fun twoLines(row: Row): Boolean {
            val more = WidgetLayout.line(context, 12)
            if (row.title.length * WidgetLayout.sp(context, 12) * 0.48 <= titleWidth || spare < more) return false
            spare -= more
            return true
        }
        // "Perturbation majeure" whole rather than its sign beside it cut: three cells wide, or a large text
        val noSign = width > 0 && width < 84 + 10 * WidgetLayout.sp(context, 14)
        alone.forEach { addView(R.id.rows, row(context, it, stateSize, twoLines(it), noSign, old)) }
        if (rest) {
            addView(R.id.rows, normalRow(context, normal, if (width <= 0) 250 else width, stateSize, old))
        }
    }

    private fun RemoteViews.setBadge(row: Row) {
        WidgetLayout.setBadge(this, row.name, row.mode, row.background, row.foreground)
    }

    /** Old data ([OLD_MS]) are no longer said normal in green */
    private fun normalColor(context: Context, old: Boolean) = ContextCompat.getColor(context, if (old) R.color.widget_text else R.color.widget_live)

    private fun row(context: Context, row: Row, stateSize: Int, twoLines: Boolean, noSign: Boolean, old: Boolean) =
        RemoteViews(context.packageName, R.layout.lines_traffic_row).apply {
            setBadge(row)
            val small = stateSize > 0
            val (text, icon, color) = when (row.state) {
                'b' -> Triple(R.string.traffic_widget_interrupted, R.drawable.ic_state_interrupted, ContextCompat.getColor(context, R.color.widget_cancelled))
                'd' -> Triple(R.string.traffic_widget_disrupted, R.drawable.ic_state_disrupted, ContextCompat.getColor(context, R.color.widget_late))
                'w' -> Triple(R.string.traffic_widget_works, R.drawable.ic_state_works, ContextCompat.getColor(context, R.color.widget_late))
                else -> Triple(R.string.traffic_widget_normal, R.drawable.ic_state_normal, normalColor(context, old))
            }
            setTextViewText(R.id.tv_state, context.getString(text))
            setTextColor(R.id.tv_state, color)
            setImageViewResource(R.id.iv_state, icon)
            setInt(R.id.iv_state, "setColorFilter", color)
            // Two cells wide: the state alone, whole on two lines
            setViewVisibility(R.id.iv_state, if (small || noSign) View.GONE else View.VISIBLE)
            setInt(R.id.tv_state, "setMaxLines", if (small) 2 else 1)
            if (small) setTextViewTextSize(R.id.tv_state, TypedValue.COMPLEX_UNIT_DIP, stateSize.toFloat())
            // A disruption IDFM titles "Trafic perturbé" too: said once
            val titled = !small && row.title.isNotEmpty() && row.title != context.getString(text)
            setViewVisibility(R.id.tv_title, if (!titled) View.GONE else View.VISIBLE)
            setInt(R.id.tv_title, "setMaxLines", if (twoLines) 2 else 1)
            setTextViewText(R.id.tv_title, row.title)
            setContentDescription(R.id.row_root, "${row.name}, ${context.getString(text)}. ${row.title}".trim())
            setOnClickPendingIntent(R.id.row_root, open(context, "guillaumedamiens://line?id=${Uri.encode(row.id)}"))
        }

    /** The lines whose traffic is normal: as many badges as the row holds beside its words, then how many more */
    private fun normalRow(context: Context, rows: List<Row>, width: Int, stateSize: Int, old: Boolean) =
        RemoteViews(context.packageName, if (stateSize > 0) R.layout.lines_traffic_normal_row_small else R.layout.lines_traffic_normal_row).apply {
            fun badgeWidth(name: String, mode: String = "") = (if (mode == "replacement") 14 else 4) + maxOf(WidgetLayout.sp(context, 22), 8 + name.length * WidgetLayout.sp(context, 11) * 2 / 3)
            // "Trafic normal" is about six times as wide as its letters are high
            var left = width - 32 - if (stateSize > 0) 0 else 6 + 6 * WidgetLayout.sp(context, 14)
            var shown = rows.takeWhile { row -> left -= badgeWidth(row.name, row.mode); left >= 0 }.size
            if (shown < rows.size && left + badgeWidth(rows[shown].name, rows[shown].mode) < badgeWidth("+9")) shown--
            shown = shown.coerceAtLeast(1)
            removeAllViews(R.id.badges)
            rows.take(shown).forEach { row ->
                addView(R.id.badges, RemoteViews(context.packageName, R.layout.lines_traffic_badge).apply { setBadge(row) })
            }
            if (shown < rows.size) {
                addView(R.id.badges, RemoteViews(context.packageName, R.layout.lines_traffic_badge).apply {
                    setViewVisibility(R.id.iv_badge, View.GONE)
                    setTextViewText(R.id.tv_line, "+${rows.size - shown}")
                    setTextColor(R.id.tv_line, ContextCompat.getColor(context, R.color.widget_text_muted))
                })
            }
            setTextColor(R.id.tv_state, normalColor(context, old))
            if (stateSize > 0) setTextViewTextSize(R.id.tv_state, TypedValue.COMPLEX_UNIT_DIP, stateSize.toFloat())
            setContentDescription(R.id.row_root, "${rows.joinToString(", ") { it.name }}. ${context.getString(R.string.traffic_widget_normal)}")
        }

    /** Opens the app at [uri]: each link its own pending intent (they differ by their data) */
    private fun open(context: Context, uri: String): PendingIntent =
        HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, uri.toUri())

    /** After drawing: the traffic again once the screen is back on if stale */
    private fun afterRender(context: Context, widgetData: SharedPreferences) {
        val now = System.currentTimeMillis()
        val fetchedAt = widgetData.getString(FETCHED_AT, null)?.toLongOrNull() ?: 0
        val askedAt = widgetData.getString(ASKED_AT, null)?.toLongOrNull() ?: 0
        val interactive = context.getSystemService(PowerManager::class.java).isInteractive
        if (interactive && widgetData.contains("traffic_lines") && now - fetchedAt > STALE_MS && now - askedAt > STALE_MS / 2) {
            requestRefresh(context)
        }
        // A refresh that never answered is said no longer
        scheduleRedraw(context, WidgetLayout.refreshingUntil(widgetData, TAPPED_AT, now) ?: (fetchedAt + OLD_MS), now)
    }

    /**
     * Drawn again once its traffic is old, to say so and ask for it again: put off by each fetch, so it only comes when
     * [WidgetRefreshWorker] is held back or fails. It doesn't wake the device: screen off, it waits for it to be on.
     */
    private fun scheduleRedraw(context: Context, at: Long, now: Long) {
        val alarms = context.getSystemService(AlarmManager::class.java)
        if (at > now && ids(context).isNotEmpty()) alarms.set(AlarmManager.RTC, at + 1000, redrawIntent(context)) else alarms.cancel(redrawIntent(context))
    }

    private fun redrawIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context,
        0,
        Intent(context, LinesTraffic::class.java).setAction(ACTION_REDRAW),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
