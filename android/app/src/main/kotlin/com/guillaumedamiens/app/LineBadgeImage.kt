package com.guillaumedamiens.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import androidx.core.content.ContextCompat
import androidx.core.graphics.toColorInt

/**
 * A line's badge as an image, for a notification's large icon: the app's own (`LineBadge`), a round metro, a rounded
 * train, a square bus, a tram between two bars of its color, and the buses replacing a train white, framed in the
 * train's color, under a bus.
 */
internal object LineBadgeImage {
    private const val SIZE = 48

    /** @param line `name`, `color` and `textColor` (`#RRGGBB`), `mode` (`TransportMode.name`, or `replacement`) */
    fun of(context: Context, line: Map<String, String>): Bitmap? {
        val name = line["name"]?.takeIf { it.isNotEmpty() } ?: return null
        val size = SIZE * context.resources.displayMetrics.density
        val bitmap = Bitmap.createBitmap(size.toInt(), size.toInt(), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val color = runCatching { (line["color"] ?: "").toColorInt() }.getOrDefault(Color.DKGRAY)
        var foreground = runCatching { (line["textColor"] ?: "").toColorInt() }.getOrDefault(Color.WHITE)
        val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }
        val white = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = Color.WHITE }
        val box = RectF(0f, 0f, size, size)
        var middle = size / 2
        when (line["mode"]) {
            "metro" -> canvas.drawOval(box, fill)
            "bus", "noctilien" -> canvas.drawRoundRect(box, size * 0.12f, size * 0.12f, fill)
            "tram" -> {
                canvas.drawRect(box, fill)
                canvas.drawRect(0f, size * 0.14f, size, size * 0.86f, white)
                foreground = Color.BLACK
            }
            "replacement" -> {
                canvas.drawRoundRect(box, size * 0.12f, size * 0.12f, fill)
                box.inset(size * 0.08f, size * 0.08f)
                canvas.drawRoundRect(box, size * 0.06f, size * 0.06f, white)
                foreground = Color.BLACK
                ContextCompat.getDrawable(context, R.drawable.ic_bus)?.mutate()?.apply {
                    setTint(Color.BLACK)
                    setBounds((size * 0.31f).toInt(), (size * 0.12f).toInt(), (size * 0.69f).toInt(), (size * 0.5f).toInt())
                    draw(canvas)
                }
                middle = size * 0.69f
            }
            else -> canvas.drawRoundRect(box, size * 0.25f, size * 0.25f, fill)
        }
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            this.color = foreground
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            textAlign = Paint.Align.CENTER
            textSize = size * if (line["mode"] == "replacement") 0.36f else 0.46f
        }
        // A long name (N153, ORLYVAL) smaller, whole within its badge
        val room = size * if (line["mode"] == "metro") 0.74f else 0.82f
        text.textSize *= minOf(1f, room / text.measureText(name))
        canvas.drawText(name, size / 2, middle - (text.descent() + text.ascent()) / 2, text)
        return bitmap
    }
}
