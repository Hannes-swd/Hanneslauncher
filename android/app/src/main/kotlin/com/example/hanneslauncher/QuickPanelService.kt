package com.example.hanneslauncher

import android.accessibilityservice.AccessibilityButtonController
import android.accessibilityservice.AccessibilityService
import android.app.ActivityManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * The quick panel: a small window at the bottom of the screen with a handful
 * of the user's own action buttons, on top of whatever app is open.
 *
 * An accessibility service because that is the one thing Android lets the
 * volume-key shortcut (both volume keys held) - and the accessibility button
 * in the navigation bar - start. Asking for flagRequestAccessibilityButton
 * is what turns that shortcut from "switch this service on and off" into
 * "call [onClicked]" once the service is on. The same service also gets to
 * draw TYPE_ACCESSIBILITY_OVERLAY windows without the "draw over other apps"
 * permission, and to press back/home/recents on the user's behalf.
 *
 * Flutter is not running here - the launcher may not even be in memory - so
 * every action is carried out natively. Which actions exist is decided in
 * quick_panel_controller.dart; this reads the JSON it hands over through
 * [saveConfig] and must know every kind listed there.
 */
class QuickPanelService : AccessibilityService() {
    private val main = Handler(Looper.getMainLooper())
    private var panel: View? = null
    private var buttonCallback: Any? = null

    // The app in front, from window events, so "close app" knows which one
    // it is closing. The panel itself and the system UI are not "an app".
    private var foregroundPackage: String? = null

    private var torchOn = false
    private var torchCallback: CameraManager.TorchCallback? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        running = this
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val callback = object : AccessibilityButtonController.AccessibilityButtonCallback() {
                override fun onClicked(controller: AccessibilityButtonController) {
                    toggle()
                }
            }
            accessibilityButtonController.registerAccessibilityButtonCallback(callback, main)
            buttonCallback = callback
        }
        val cameras = getSystemService(Context.CAMERA_SERVICE) as? CameraManager
        if (cameras != null) {
            val callback = object : CameraManager.TorchCallback() {
                override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
                    torchOn = enabled
                }
            }
            cameras.registerTorchCallback(callback, main)
            torchCallback = callback
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg == packageName || pkg == "com.android.systemui") return
        foregroundPackage = pkg
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        hide()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            (buttonCallback as? AccessibilityButtonController.AccessibilityButtonCallback)
                ?.let { accessibilityButtonController.unregisterAccessibilityButtonCallback(it) }
        }
        torchCallback?.let {
            (getSystemService(Context.CAMERA_SERVICE) as? CameraManager)?.unregisterTorchCallback(it)
        }
        if (running === this) running = null
        super.onDestroy()
    }

    // --- The window ---------------------------------------------------------

    fun toggle() {
        if (panel != null) hide() else show()
    }

    private fun dp(value: Int): Int = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP,
        value.toFloat(),
        resources.displayMetrics,
    ).toInt()

    private fun show() {
        val config = readConfig(this)
        val actions = config.optJSONArray("actions")
        val dark = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        // The launcher's own design colours, handed over by
        // quick_panel_controller.dart; the system light/dark look until then.
        val theme = config.optJSONObject("theme")
        fun themed(key: String, fallback: Int): Int =
            if (theme != null && theme.has(key)) theme.optLong(key).toInt() else fallback
        val cardColor = themed("card", if (dark) Color.rgb(32, 33, 36) else Color.rgb(250, 250, 252))
        val textColor = themed("text", if (dark) Color.WHITE else Color.rgb(28, 28, 30))
        val bubbleColor = themed("bubble", if (dark) Color.rgb(52, 54, 58) else Color.rgb(232, 234, 240))
        val accentColor = themed("accent", textColor)

        // The whole screen, dimmed a little: a tap anywhere off the card
        // closes it, the way a bottom sheet does.
        val root = FrameLayout(this)
        root.setBackgroundColor(Color.argb(70, 0, 0, 0))
        root.setOnClickListener { hide() }

        val card = LinearLayout(this)
        card.orientation = LinearLayout.VERTICAL
        card.setPadding(dp(16), dp(14), dp(16), dp(18))
        card.background = GradientDrawable().apply {
            setColor(cardColor)
            cornerRadius = dp(28).toFloat()
        }
        card.elevation = dp(8).toFloat()
        card.isClickable = true // swallows taps so they don't reach the scrim

        val title = config.optString("title").ifBlank { "Schnellaktionen" }
        card.addView(TextView(this).apply {
            text = title
            setTextColor(textColor)
            alpha = 0.7f
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setPadding(dp(4), 0, 0, dp(10))
        })

        val row = LinearLayout(this)
        row.orientation = LinearLayout.HORIZONTAL
        row.gravity = Gravity.CENTER
        if (actions == null || actions.length() == 0) {
            row.addView(TextView(this).apply {
                text = "Noch keine Aktionen - im Launcher unter Einstellungen › Schnellpanel anlegen."
                setTextColor(textColor)
                setPadding(dp(4), dp(8), dp(4), dp(8))
            })
        } else {
            for (i in 0 until actions.length()) {
                val action = actions.optJSONObject(i) ?: continue
                row.addView(button(action, textColor, bubbleColor, accentColor), LinearLayout.LayoutParams(
                    0,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    1f,
                ))
            }
        }
        card.addView(row)

        val cardParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM,
        )
        cardParams.setMargins(dp(12), 0, dp(12), dp(24))
        root.addView(card, cardParams)

        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        )
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try {
            wm.addView(root, params)
        } catch (e: Exception) {
            return
        }
        panel = root
        card.translationY = dp(200).toFloat()
        card.alpha = 0f
        card.animate().translationY(0f).alpha(1f).setDuration(180).start()
    }

    private fun hide() {
        val view = panel ?: return
        panel = null
        try {
            (getSystemService(Context.WINDOW_SERVICE) as WindowManager).removeView(view)
        } catch (_: Exception) {
        }
    }

    private fun button(action: JSONObject, textColor: Int, bubbleColor: Int, accentColor: Int): View {
        val kind = action.optString("kind")
        val target = action.optString("target")
        val column = LinearLayout(this)
        column.orientation = LinearLayout.VERTICAL
        column.gravity = Gravity.CENTER_HORIZONTAL
        column.setPadding(dp(2), dp(4), dp(2), dp(4))

        val bubble = FrameLayout(this)
        bubble.background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(bubbleColor)
        }
        val appIcon = if (kind == "app") {
            try {
                packageManager.getApplicationIcon(target)
            } catch (_: PackageManager.NameNotFoundException) {
                null
            }
        } else {
            null
        }
        if (appIcon != null) {
            bubble.addView(ImageView(this).apply { setImageDrawable(appIcon) }, FrameLayout.LayoutParams(
                dp(36), dp(36), Gravity.CENTER,
            ))
        } else {
            bubble.addView(TextView(this).apply {
                val code = action.optInt("icon", 0)
                val font = materialIcons()
                if (code != 0 && font != null) {
                    text = String(Character.toChars(code))
                    typeface = font
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 26f)
                } else {
                    text = symbolFor(kind)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
                }
                setTextColor(accentColor)
                gravity = Gravity.CENTER
            }, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER,
            ))
        }
        column.addView(bubble, LinearLayout.LayoutParams(dp(56), dp(56)))
        column.addView(TextView(this).apply {
            text = action.optString("label")
            setTextColor(textColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            gravity = Gravity.CENTER
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, dp(6), 0, 0)
        })
        column.isClickable = true
        column.setOnClickListener {
            hide()
            // A moment for the window to go, so "back" and "screenshot" act
            // on the app underneath and not on the panel.
            main.postDelayed({ run(kind, target) }, 120)
        }
        return column
    }

    // Flutter's own MaterialIcons font, which is in every build of this
    // app because the settings screen draws the same icons. Loaded once.
    private var iconFont: Typeface? = null
    private var iconFontTried = false

    private fun materialIcons(): Typeface? {
        if (!iconFontTried) {
            iconFontTried = true
            iconFont = try {
                Typeface.createFromAsset(assets, "flutter_assets/fonts/MaterialIcons-Regular.otf")
            } catch (_: Exception) {
                null
            }
        }
        return iconFont
    }

    private fun symbolFor(kind: String): String = when (kind) {
        "closeApp" -> "✖️"
        "back" -> "↩️"
        "home" -> "🏠"
        "recents" -> "🗂️"
        "notifications" -> "🔔"
        "quickSettings" -> "⚙️"
        "lockScreen" -> "🔒"
        "screenshot" -> "📷"
        "powerDialog" -> "📴"
        "flashlight" -> "🔦"
        "batterySaver" -> "🔋"
        "playPause" -> "⏯️"
        "openUrl" -> "🌐"
        "httpRequest" -> "⚡"
        else -> "•"
    }

    // --- The actions --------------------------------------------------------

    private fun run(kind: String, target: String) {
        when (kind) {
            "app" -> {
                val intent = packageManager.getLaunchIntentForPackage(target)
                if (intent == null) {
                    toast("App nicht gefunden")
                } else {
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(intent)
                }
            }
            "closeApp" -> closeForegroundApp()
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            "quickSettings" -> performGlobalAction(GLOBAL_ACTION_QUICK_SETTINGS)
            "powerDialog" -> performGlobalAction(GLOBAL_ACTION_POWER_DIALOG)
            "lockScreen" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
            } else {
                toast("Braucht Android 9")
            }
            "screenshot" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                performGlobalAction(GLOBAL_ACTION_TAKE_SCREENSHOT)
            } else {
                toast("Braucht Android 9")
            }
            "flashlight" -> toggleTorch()
            "batterySaver" -> toggleBatterySaver()
            "playPause" -> {
                val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
                audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
            }
            "openUrl" -> try {
                startActivity(
                    Intent(Intent.ACTION_VIEW, Uri.parse(target.trim()))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            } catch (_: Exception) {
                toast("Keine App kann diese Adresse öffnen")
            }
            "httpRequest" -> callUrl(target.trim())
            else -> toast("Unbekannte Aktion")
        }
    }

    // Android lets no app end another one in front. What it does allow is
    // ending one in the background: so home first, then the process of the
    // app that was in front - which is what "closing" it amounts to.
    private fun closeForegroundApp() {
        val pkg = foregroundPackage
        performGlobalAction(GLOBAL_ACTION_HOME)
        if (pkg == null || isLauncherPackage(pkg)) return
        main.postDelayed({
            val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            am.killBackgroundProcesses(pkg)
        }, 600)
        foregroundPackage = null
    }

    private fun isLauncherPackage(pkg: String): Boolean {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val resolved = packageManager.resolveActivity(home, PackageManager.MATCH_DEFAULT_ONLY)
        return resolved?.activityInfo?.packageName == pkg
    }

    private fun toggleTorch() {
        val cameras = getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return
        try {
            val id = cameras.cameraIdList.firstOrNull {
                cameras.getCameraCharacteristics(it)
                    .get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            }
            if (id == null) {
                toast("Keine Taschenlampe gefunden")
                return
            }
            cameras.setTorchMode(id, !torchOn)
        } catch (e: Exception) {
            toast("Taschenlampe gerade nicht verfügbar")
        }
    }

    // The battery saver is behind WRITE_SECURE_SETTINGS, which only adb can
    // hand to an app like this one. With it, the switch flips right here;
    // without it, its settings page opens instead of nothing happening.
    private fun toggleBatterySaver() {
        if (canWriteSecureSettings(this)) {
            try {
                val on = Settings.Global.getInt(contentResolver, "low_power", 0) == 1
                Settings.Global.putInt(contentResolver, "low_power", if (on) 0 else 1)
                toast(if (on) "Energiesparmodus aus" else "Energiesparmodus an")
                return
            } catch (_: Exception) {
            }
        }
        try {
            startActivity(
                Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (_: Exception) {
            toast("Energiespar-Einstellungen nicht gefunden")
        }
    }

    // A smart home switch, a webhook: called in the background, and only the
    // outcome is shown.
    private fun callUrl(address: String) {
        Thread {
            val message = try {
                val connection = URL(address).openConnection() as HttpURLConnection
                connection.connectTimeout = 8000
                connection.readTimeout = 8000
                val code = connection.responseCode
                connection.disconnect()
                if (code in 200..299) "Erledigt" else "Fehler: HTTP $code"
            } catch (e: Exception) {
                "Nicht erreichbar"
            }
            main.post { toast(message) }
        }.start()
    }

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }

    companion object {
        private const val PREFS = "quick_panel"
        private const val CONFIG_KEY = "config"

        /** The service while it runs, so the launcher can open the panel itself. */
        var running: QuickPanelService? = null
            private set

        fun saveConfig(context: Context, json: String) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString(CONFIG_KEY, json).apply()
        }

        fun readConfig(context: Context): JSONObject = try {
            JSONObject(
                context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                    .getString(CONFIG_KEY, null) ?: "{}",
            )
        } catch (_: Exception) {
            JSONObject()
        }

        // Compared as components rather than strings: the package is
        // ...hanneslouncher, the class ...hanneslauncher, and Android writes
        // either the short or the long form into this list.
        fun isEnabled(context: Context): Boolean {
            val mine = ComponentName(context, QuickPanelService::class.java)
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ) ?: return false
            return enabled.split(':').any { ComponentName.unflattenFromString(it) == mine }
        }

        fun canWriteSecureSettings(context: Context): Boolean =
            context.packageManager.checkPermission(
                "android.permission.WRITE_SECURE_SETTINGS",
                context.packageName,
            ) == PackageManager.PERMISSION_GRANTED
    }
}
