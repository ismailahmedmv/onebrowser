package app.privacybrowser

import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ActivityInfo
import android.app.KeyguardManager
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.widget.FrameLayout
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import app.privacybrowser.browser.PageHost
import app.privacybrowser.browser.TabManager
import app.privacybrowser.ui.OneBrowserApp
import app.privacybrowser.ui.OneBrowserTheme

class MainActivity : ComponentActivity(), PageHost {
    private lateinit var tabs: TabManager
    private var fontScale = 1f

    private var fileCallback: ValueCallback<Array<Uri>?>? = null
    /** True while the file picker is open, which isn't leaving the app. */
    private var pickingFiles = false
    private val pickFiles = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        fileCallback?.onReceiveValue(WebChromeClient.FileChooserParams.parseResult(result.resultCode, result.data))
        fileCallback = null
        pickingFiles = false
    }

    private var permissionAnswer: ((Boolean) -> Unit)? = null
    private val askPermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        permissionAnswer?.invoke(granted.values.any { it })
        permissionAnswer = null
    }

    private var fullScreenView: View? = null
    private var fullScreenExit: (() -> Unit)? = null
    private val exitFullScreenOnBack = object : OnBackPressedCallback(false) {
        override fun handleOnBackPressed() {
            fullScreenExit?.invoke()
            hideFullScreen()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        fontScale = resources.configuration.fontScale
        val app = application as OneBrowserApplication
        tabs = TabManager(this, app.settings, app.blocker, app.network)
        tabs.host = this
        onBackPressedDispatcher.addCallback(this, exitFullScreenOnBack)
        // A link opened from another app (One Browser as the default browser).
        if (savedInstanceState == null) openLink(intent)
        setContent {
            OneBrowserTheme {
                OneBrowserApp(tabs, onPrivateOnScreen = ::hideFromScreenshots)
            }
        }
    }

    /**
     * Keeps private tabs out of screenshots, screen recordings and the
     * recent-apps preview, like incognito tabs in other browsers.
     */
    private fun hideFromScreenshots(hide: Boolean) {
        if (hide) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    /** The screen isn't remade for a new text size (configChanges in the manifest), which would end private tabs. */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (newConfig.fontScale != fontScale) tabs.setTextSize(newConfig.fontScale)
        fontScale = newConfig.fontScale
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        openLink(intent)
    }

    /** Opens an http or https link that another app sent, in a new tab. */
    private fun openLink(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        // Coming back from Recents can bring the link that started the app once more.
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        val uri = intent.data ?: return
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") return
        // A video that fills the screen would cover the new page.
        if (fullScreenView != null) exitFullScreenOnBack.handleOnBackPressed()
        tabs.openFromOtherApp(uri.toString())
    }

    private val sleepCheck = object : Runnable {
        override fun run() {
            tabs.sleepIdleTabs()
            window.decorView.postDelayed(this, 5 * 60 * 1000L)
        }
    }

    override fun onStart() {
        super.onStart()
        tabs.checkLists()
        (application as OneBrowserApplication).network.keepBridgesFresh()
        window.decorView.postDelayed(sleepCheck, 5 * 60 * 1000L)
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) tabs.sleepIdleTabs(all = true)
    }

    override fun onStop() {
        window.decorView.removeCallbacks(sleepCheck)
        tabs.saveSession()
        if (!isChangingConfigurations && !pickingFiles) tabs.lockPrivateTabsIfWanted()
        // "Clear when leaving": Home, Recents, another app, or the screen
        // turning off, but not the file picker or turning the phone.
        if ((application as OneBrowserApplication).settings.clearOnExit && !isChangingConfigurations && !pickingFiles) {
            tabs.burnEverything()
        }
        super.onStop()
    }

    override fun onDestroy() {
        tabs.host = null
        // If Android only remakes the screen, the new one opens the saved tabs again.
        tabs.shutDown()
        super.onDestroy()
    }

    // region PageHost

    override fun chooseFiles(params: WebChromeClient.FileChooserParams, callback: ValueCallback<Array<Uri>?>): Boolean {
        fileCallback?.onReceiveValue(null)
        fileCallback = callback
        return try {
            pickingFiles = true
            pickFiles.launch(params.createIntent())
            true
        } catch (_: ActivityNotFoundException) {
            fileCallback = null
            false
        }
    }

    override fun showFullScreen(view: View, onExit: () -> Unit) {
        if (fullScreenView != null) hideFullScreen()
        fullScreenView = view
        fullScreenExit = onExit
        view.setBackgroundColor(Color.BLACK)
        (window.decorView as ViewGroup).addView(
            view,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        WindowCompat.getInsetsController(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        // Videos are usually wide: let the phone turn.
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_FULL_USER
        exitFullScreenOnBack.isEnabled = true
    }

    override fun hideFullScreen() {
        val view = fullScreenView ?: return
        (window.decorView as ViewGroup).removeView(view)
        fullScreenView = null
        fullScreenExit = null
        WindowCompat.getInsetsController(window, window.decorView).show(WindowInsetsCompat.Type.systemBars())
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        exitFullScreenOnBack.isEnabled = false
    }

    override fun askSitePermission(site: String, what: String, androidPermissions: List<String>, onAnswer: (Boolean) -> Unit) {
        AlertDialog.Builder(this)
            .setTitle("Allow $site to use $what?")
            .setMessage("Only for this visit. You'll be asked again next time.")
            .setPositiveButton("Allow") { _, _ ->
                val missing = androidPermissions.filter {
                    ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
                }
                if (missing.isEmpty()) {
                    onAnswer(true)
                } else {
                    permissionAnswer?.invoke(false)
                    permissionAnswer = onAnswer
                    askPermissions.launch(missing.toTypedArray())
                }
            }
            .setNegativeButton("Don't allow") { _, _ -> onAnswer(false) }
            .setOnCancelListener { onAnswer(false) }
            .show()
    }

    private var authResult: ((Boolean) -> Unit)? = null
    private val confirmCredential = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        pickingFiles = false
        authResult?.invoke(result.resultCode == RESULT_OK)
        authResult = null
    }

    override fun authenticate(reason: String, onResult: (Boolean) -> Unit) {
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (keyguard == null || !keyguard.isDeviceSecure) return onResult(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val prompt = BiometricPrompt.Builder(this)
                .setTitle(reason)
                .setAllowedAuthenticators(
                    BiometricManager.Authenticators.BIOMETRIC_WEAK or BiometricManager.Authenticators.DEVICE_CREDENTIAL,
                )
                .build()
            prompt.authenticate(CancellationSignal(), mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = onResult(true)
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) = onResult(false)
            })
        } else {
            @Suppress("DEPRECATION")
            val intent = keyguard.createConfirmDeviceCredentialIntent(reason, null) ?: return onResult(true)
            authResult = onResult
            pickingFiles = true
            confirmCredential.launch(intent)
        }
    }

    override fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }

    // endregion
}
