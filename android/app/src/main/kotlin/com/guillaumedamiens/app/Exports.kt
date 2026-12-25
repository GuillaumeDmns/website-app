package com.guillaumedamiens.app

import android.content.Context
import java.io.File
import java.util.concurrent.Executors

/**
 * The files handed over to other apps (the account's export, GO's traces), written in the app's cache: the app chosen
 * reads one after the share sheet is gone, so it stays a while, never longer than an hour nor past the account. One
 * at a time and off the screen's thread: a trace is several megabytes.
 */
object Exports {
    private const val KEPT_MS = 60 * 60_000L
    private val files = Executors.newSingleThreadExecutor()

    private fun folder(context: Context) = File(context.cacheDir, "exports")

    /** Writes [text] into the file [name], then gives it to [then] on that thread; null when it couldn't be written */
    fun write(context: Context, name: String, text: String, then: (File?) -> Unit) = files.execute {
        forgetBefore(context, System.currentTimeMillis() - KEPT_MS)
        then(
            try {
                File(folder(context).apply { mkdirs() }, File(name).name).apply { writeText(text) }
            } catch (e: Exception) {
                // No space left
                null
            }
        )
    }

    /** As the app starts: those of an hour ago and more */
    fun forgetOld(context: Context) = files.execute { forgetBefore(context, System.currentTimeMillis() - KEPT_MS) }

    /** The account signed out or deleted: all of them */
    fun clear(context: Context) = files.execute { forgetBefore(context, Long.MAX_VALUE) }

    private fun forgetBefore(context: Context, time: Long) {
        folder(context).listFiles()?.filter { it.lastModified() < time }?.forEach { it.delete() }
    }
}
