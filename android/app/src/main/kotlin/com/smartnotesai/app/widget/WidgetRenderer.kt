package com.smartnotesai.app.widget

import android.app.PendingIntent
import android.content.Context
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import com.smartnotesai.app.MainActivity
import com.smartnotesai.app.R
import es.antonborri.home_widget.HomeWidgetLaunchIntent

/** Builds the RemoteViews for both widget sizes from the shared snapshot. */
object WidgetRenderer {
    private const val OPEN_APP = "smartnotes://open"
    private const val NEW_NOTE = "smartnotes://new-note"

    private val rowIds = intArrayOf(R.id.note_1, R.id.note_2, R.id.note_3)

    private fun launch(context: Context, uri: String): PendingIntent =
        HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse(uri))

    private fun noteUri(id: String) = "smartnotes://note/" + Uri.encode(id)

    private fun emptyText(context: Context, state: WidgetState): String =
        context.getString(if (state.signedIn) R.string.widget_empty else R.string.widget_signed_out)

    private fun emptyTarget(state: WidgetState) = if (state.signedIn) NEW_NOTE else OPEN_APP

    private fun setLockIcon(views: RemoteViews, viewId: Int, locked: Boolean) {
        views.setTextViewCompoundDrawablesRelative(
            viewId, if (locked) R.drawable.ic_widget_lock else 0, 0, 0, 0
        )
    }

    private fun bindHeader(context: Context, views: RemoteViews) {
        views.setOnClickPendingIntent(R.id.header, launch(context, OPEN_APP))
        views.setOnClickPendingIntent(R.id.add_button, launch(context, NEW_NOTE))
    }

    fun small(context: Context, state: WidgetState): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_small)
        bindHeader(context, views)

        val first = state.notes.firstOrNull()
        if (first == null) {
            views.setTextViewText(R.id.small_preview, emptyText(context, state))
            views.setTextColor(
                R.id.small_preview, context.getColor(R.color.widget_text_secondary)
            )
            setLockIcon(views, R.id.small_preview, false)
            views.setOnClickPendingIntent(
                R.id.small_preview, launch(context, emptyTarget(state))
            )
        } else {
            views.setTextViewText(R.id.small_preview, first.title)
            views.setTextColor(
                R.id.small_preview,
                context.getColor(
                    if (first.locked) R.color.widget_text_secondary
                    else R.color.widget_text_primary
                )
            )
            setLockIcon(views, R.id.small_preview, first.locked)
            views.setOnClickPendingIntent(
                R.id.small_preview, launch(context, noteUri(first.id))
            )
        }
        return views
    }

    fun medium(context: Context, state: WidgetState): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_medium)
        bindHeader(context, views)

        rowIds.forEachIndexed { index, rowId ->
            val note = state.notes.getOrNull(index)
            if (note == null) {
                views.setViewVisibility(rowId, View.GONE)
            } else {
                views.setViewVisibility(rowId, View.VISIBLE)
                views.setTextViewText(rowId, note.title)
                views.setTextColor(
                    rowId,
                    context.getColor(
                        if (note.locked) R.color.widget_text_secondary
                        else R.color.widget_text_primary
                    )
                )
                setLockIcon(views, rowId, note.locked)
                views.setOnClickPendingIntent(rowId, launch(context, noteUri(note.id)))
            }
        }

        if (state.notes.isEmpty()) {
            views.setViewVisibility(R.id.empty_message, View.VISIBLE)
            views.setTextViewText(R.id.empty_message, emptyText(context, state))
            views.setOnClickPendingIntent(
                R.id.empty_message, launch(context, emptyTarget(state))
            )
        } else {
            views.setViewVisibility(R.id.empty_message, View.GONE)
        }
        return views
    }
}
