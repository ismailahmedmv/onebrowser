package app.privacybrowser.browser

import android.net.Uri
import android.view.View
import android.webkit.ValueCallback
import android.webkit.WebChromeClient

/**
 * What a page needs from the screen it's on: picking files to upload,
 * full-screen video, and asking the person before a site uses the camera,
 * microphone or location. MainActivity provides it.
 */
interface PageHost {
    /** Returns false if no file picker could be shown; the page then gets nothing. */
    fun chooseFiles(params: WebChromeClient.FileChooserParams, callback: ValueCallback<Array<Uri>?>): Boolean

    fun showFullScreen(view: View, onExit: () -> Unit)

    fun hideFullScreen()

    /**
     * Asks whether [site] may use [what] ("your camera", "your location").
     * [androidPermissions] are the app permissions it also needs.
     */
    fun askSitePermission(site: String, what: String, androidPermissions: List<String>, onAnswer: (Boolean) -> Unit)

    /** Asks for fingerprint, face or screen lock. True if the person passed, or the phone has no lock. */
    fun authenticate(reason: String, onResult: (Boolean) -> Unit)

    /** A short message at the bottom of the screen. */
    fun toast(message: String)
}
