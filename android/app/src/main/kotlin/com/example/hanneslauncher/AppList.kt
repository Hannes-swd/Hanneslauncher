package com.example.hanneslauncher

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Process
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The installed apps, read the way a launcher reads them.
 *
 * This replaces `InstalledApps.getInstalledApps` from the installed_apps
 * plugin, which did far more than this launcher needs on every call: it
 * opened every installed APK as a zip file and walked all of its entries to
 * guess which framework the app was written in, and it encoded every icon
 * as a full-size PNG (often 400 px and more) at quality 100. With a hundred
 * or more apps that was seconds of work and megabytes over the channel on
 * each read.
 *
 * Here:
 * - the list comes from LauncherApps' own activity list - exactly the apps
 *   with a launcher entry, which is what `excludeNonLaunchableApps` asked
 *   for, without first listing every package on the phone;
 * - the icon is the same one as before (the application's icon), rendered
 *   at a fixed size that is still sharper than anywhere the launcher draws
 *   it, see [iconPx];
 * - a rendered icon is kept in memory until its app is updated, so reading
 *   the list again after an install only renders the new app's icon.
 *
 * The map has the same keys the plugin used, so `AppInfo.create` on the
 * Dart side reads it unchanged.
 */
object AppList {
    private class CachedIcon(val key: String, val bytes: ByteArray)

    // Package name -> the icon rendered for its current version. Lives as
    // long as the process; the Dart side keeps its own copy on disk.
    private val iconCache = HashMap<String, CachedIcon>()

    fun list(context: Context): List<Map<String, Any?>> {
        val pm = context.packageManager
        val launcherApps =
            context.getSystemService(Context.LAUNCHER_APPS_SERVICE) as LauncherApps
        val activities = launcherApps.getActivityList(null, Process.myUserHandle())
        val size = iconPx(context)
        // The icon looks different in dark mode for some apps, and a new
        // density needs a new size, so both are part of what an icon is
        // remembered by.
        val config = context.resources.configuration
        val look = "${config.uiMode}/${config.densityDpi}/$size"

        val seen = HashSet<String>()
        val apps = ArrayList<Map<String, Any?>>(activities.size)
        for (activity in activities) {
            val app = activity.applicationInfo ?: continue
            val packageName = app.packageName
            // One row per app, as before - an app with two launcher entries
            // was one app to the plugin too.
            if (!seen.add(packageName)) continue
            try {
                apps.add(describe(pm, app, size, look))
            } catch (e: Exception) {
                // An app removed in the middle of the read, or one whose
                // resources can't be loaded: left out this time, which is
                // what the plugin did with an app it couldn't read too.
            }
        }
        synchronized(iconCache) {
            iconCache.keys.retainAll(seen)
        }
        return apps
    }

    private fun describe(
        pm: PackageManager,
        app: ApplicationInfo,
        size: Int,
        look: String,
    ): Map<String, Any?> {
        val info = pm.getPackageInfo(app.packageName, 0)
        val iconKey = "${info.lastUpdateTime}/$look"
        val icon = synchronized(iconCache) {
            iconCache[app.packageName]?.takeIf { it.key == iconKey }?.bytes
        } ?: render(app.loadIcon(pm), size).also { bytes ->
            synchronized(iconCache) {
                iconCache[app.packageName] = CachedIcon(iconKey, bytes)
            }
        }
        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
        val map = HashMap<String, Any?>()
        map["name"] = pm.getApplicationLabel(app).toString()
        map["package_name"] = app.packageName
        map["icon"] = icon
        map["version_name"] = info.versionName
        map["version_code"] = versionCode
        map["installed_timestamp"] = info.lastUpdateTime
        map["is_system_app"] = (app.flags and ApplicationInfo.FLAG_SYSTEM) != 0
        map["is_launchable_app"] = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            app.category != ApplicationInfo.CATEGORY_UNDEFINED
        ) {
            map["category"] = app.category
        }
        return map
    }

    /**
     * How big an icon is rendered: 72 dp in pixels, at least 96. The
     * largest place the launcher draws an app icon is 56 dp (the circles in
     * the home edit sheet), most are 36 to 48 dp, so this is never scaled
     * up on screen - only down, which keeps it sharp. Never above the
     * icon's own size either, see [render].
     */
    private fun iconPx(context: Context): Int =
        max(96, (72 * context.resources.displayMetrics.density).roundToInt())

    private fun render(drawable: Drawable, size: Int): ByteArray {
        val intrinsicW = drawable.intrinsicWidth
        val intrinsicH = drawable.intrinsicHeight
        val bitmap: Bitmap = if (
            drawable is BitmapDrawable &&
            drawable.bitmap != null &&
            drawable.bitmap.width <= size &&
            drawable.bitmap.height <= size
        ) {
            // Already small enough: sent as it is, like the plugin did.
            drawable.bitmap
        } else {
            // Square, like every launcher icon; an icon with no size of its
            // own (a plain colour) gets the target size.
            val side = if (intrinsicW > 0 && intrinsicH > 0) {
                min(size, max(intrinsicW, intrinsicH))
            } else {
                size
            }
            val w = if (intrinsicW > 0 && intrinsicH > 0) {
                max(1, (side.toFloat() * intrinsicW / max(intrinsicW, intrinsicH)).roundToInt())
            } else {
                side
            }
            val h = if (intrinsicW > 0 && intrinsicH > 0) {
                max(1, (side.toFloat() * intrinsicH / max(intrinsicW, intrinsicH)).roundToInt())
            } else {
                side
            }
            val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(out)
            val oldBounds = drawable.copyBounds()
            drawable.setBounds(0, 0, w, h)
            drawable.draw(canvas)
            drawable.bounds = oldBounds
            out
        }
        ByteArrayOutputStream().use { stream ->
            // PNG ignores the quality argument; it is lossless either way.
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
            return stream.toByteArray()
        }
    }
}
