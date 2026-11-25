package com.smartnotesai.app.widget

import android.content.SharedPreferences
import org.json.JSONObject

data class WidgetNote(val id: String, val title: String, val locked: Boolean)

data class WidgetState(val signedIn: Boolean, val notes: List<WidgetNote>) {
    companion object {
        const val SNAPSHOT_KEY = "widget_snapshot"
        private const val MAX_NOTES = 3

        /** Anything missing or unreadable becomes the safe "signed out / empty" state. */
        fun read(prefs: SharedPreferences): WidgetState {
            val raw = prefs.getString(SNAPSHOT_KEY, null) ?: return WidgetState(false, emptyList())
            return try {
                val json = JSONObject(raw)
                val array = json.optJSONArray("notes")
                val notes = ArrayList<WidgetNote>()
                if (array != null) {
                    for (i in 0 until minOf(array.length(), MAX_NOTES)) {
                        val item = array.optJSONObject(i) ?: continue
                        val id = item.optString("id")
                        if (id.isEmpty()) continue
                        notes.add(
                            WidgetNote(
                                id = id,
                                title = item.optString("title"),
                                locked = item.optBoolean("locked", false),
                            )
                        )
                    }
                }
                WidgetState(json.optBoolean("signedIn", false), notes)
            } catch (e: Exception) {
                WidgetState(false, emptyList())
            }
        }
    }
}
