package app.privacybrowser.blocking

import android.content.Context

/**
 * Switches that turn a fragile feature off for everyone without a new
 * release, for when a site change makes it break pages. They arrive in the
 * `switches` part of the signed onebrowser-lists manifest, which the app
 * already reads (see ListUpdater), so they add no request, no account and no
 * identifier. A switch that isn't listed is on; a switch only ever turns a
 * feature off, never on against the person's own setting.
 */
class RemoteSwitches(context: Context) {
    private val prefs = context.getSharedPreferences("onebrowser_signed_switches", Context.MODE_PRIVATE)

    /** The features that are off now. */
    val off: Set<String> get() = prefs.getStringSet(K_OFF, null).orEmpty().toSet()

    fun isOn(name: String): Boolean = name !in off

    /** Replaces the stored switches with the manifest's; names mapped to false are off. */
    fun save(switches: Map<String, Boolean>) {
        val off = switches.filterValues { !it }.keys
        prefs.edit().apply { if (off.isEmpty()) remove(K_OFF) else putStringSet(K_OFF, off.toSet()) }.apply()
    }

    companion object {
        const val COOKIE_BANNERS = "cookieBanners"
        const val FINGERPRINT = "fingerprint"
        /** The video ad script for every site. */
        const val VIDEO_ADS = "videoAds"
        /** The video ad script for YouTube's own player. */
        const val YOUTUBE = "youtube"
        const val PHISHING_WARNINGS = "phishingWarnings"
        private const val K_OFF = "off"
    }
}
