package app.privacybrowser

import android.app.Application
import app.privacybrowser.blocking.Blocker
import app.privacybrowser.network.AppNetwork
import app.privacybrowser.settings.AppSettings
import app.privacybrowser.settings.CrashScrubber

/** Holds what every screen shares: the settings, the blocklist and the network. */
class OneBrowserApplication : Application() {
    lateinit var settings: AppSettings
        private set
    val blocker = Blocker()
    /** Country profiles, Tor and private DNS. Started before any page loads. */
    lateinit var network: AppNetwork
        private set

    override fun onCreate() {
        super.onCreate()
        CrashScrubber.install()
        settings = AppSettings(this)
        blocker.load(this)
        network = AppNetwork(this)
        network.apply()
        network.refreshBridgesIfDue()
    }
}
