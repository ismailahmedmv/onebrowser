package app.privacybrowser.settings

import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings

/**
 * Whether links from other apps open in One Browser, and how to choose that.
 * Android offers the app because the manifest has an activity that opens
 * http and https links.
 */
object DefaultBrowser {
    fun isOneBrowser(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return context.getSystemService(RoleManager::class.java)?.isRoleHeld(RoleManager.ROLE_BROWSER) == true
        }
        val link = Intent(Intent.ACTION_VIEW, Uri.parse("http://example.com")).addCategory(Intent.CATEGORY_BROWSABLE)
        val opens = context.packageManager.resolveActivity(link, PackageManager.MATCH_DEFAULT_ONLY)
        return opens?.activityInfo?.packageName == context.packageName
    }

    /**
     * Android's own question (Android 10 and newer), or with [ask] false its
     * default apps settings. Start it for a result, as the question needs.
     */
    fun chooser(context: Context, ask: Boolean): Intent {
        if (ask && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val roles = context.getSystemService(RoleManager::class.java)
            if (roles != null && roles.isRoleAvailable(RoleManager.ROLE_BROWSER) && !roles.isRoleHeld(RoleManager.ROLE_BROWSER)) {
                return roles.createRequestRoleIntent(RoleManager.ROLE_BROWSER)
            }
        }
        return Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS)
    }
}
