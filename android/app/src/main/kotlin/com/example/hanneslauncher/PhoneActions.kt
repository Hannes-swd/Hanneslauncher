package com.example.hanneslauncher

import android.content.Context
import android.content.Intent
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.AlarmClock
import android.provider.MediaStore
import android.provider.Settings
import android.view.KeyEvent
import java.net.HttpURLConnection
import java.net.URL

/**
 * The things the phone does on the user's behalf, in one place: the quick
 * panel's buttons and the steps of a sequence both come through here, so a
 * torch that works in one works in the other.
 *
 * Every function answers with null when it worked and a short German message
 * when it did not - the same message whether it ends up in a toast from the
 * quick panel or next to a step in the sequence editor.
 */
object PhoneActions {
    private val main = Handler(Looper.getMainLooper())

    // --- Apps and addresses -------------------------------------------------

    fun launchApp(context: Context, pkg: String): String? {
        val intent = context.packageManager.getLaunchIntentForPackage(pkg)
            ?: return "App nicht gefunden"
        return start(context, intent)
    }

    fun openUrl(context: Context, address: String, browser: String? = null): String? {
        val uri = try {
            Uri.parse(address.trim())
        } catch (_: Exception) {
            return "Ungültige Adresse"
        }
        if (browser != null) {
            val inBrowser = Intent(Intent.ACTION_VIEW, uri).setPackage(browser)
            if (start(context, inBrowser) == null) return null
        }
        return start(context, Intent(Intent.ACTION_VIEW, uri))
            ?.let { "Keine App kann diese Adresse öffnen" }
    }

    /** Two apps side by side - the same order and pause MainActivity uses. */
    fun launchPair(context: Context, first: String, second: String): String? {
        launchApp(context, first)?.let { return it }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return null
        val intent = context.packageManager.getLaunchIntentForPackage(second)
            ?: return "App nicht gefunden"
        intent.addFlags(Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
        intent.addFlags(Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        Thread.sleep(700)
        return start(context, intent)
    }

    fun start(context: Context, intent: Intent): String? = try {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
        null
    } catch (_: Exception) {
        "Konnte nicht geöffnet werden"
    }

    // --- Phone --------------------------------------------------------------

    @Volatile
    private var torchOn = false
    private var torchTracked = false

    /**
     * Follows the torch from the first use on, whoever switched it - the
     * quick settings tile, another app - so "toggle" flips what is really
     * there rather than what this app last did.
     */
    fun trackTorch(context: Context) {
        if (torchTracked) return
        val cameras = context.applicationContext
            .getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return
        torchTracked = true
        cameras.registerTorchCallback(
            object : CameraManager.TorchCallback() {
                override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
                    torchOn = enabled
                }
            },
            main,
        )
    }

    /** [mode] is "on", "off" or "toggle". */
    fun torch(context: Context, mode: String): String? {
        trackTorch(context)
        val cameras = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            ?: return "Keine Taschenlampe gefunden"
        return try {
            val id = cameras.cameraIdList.firstOrNull {
                cameras.getCameraCharacteristics(it)
                    .get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            } ?: return "Keine Taschenlampe gefunden"
            val on = when (mode) {
                "on" -> true
                "off" -> false
                else -> !torchOn
            }
            cameras.setTorchMode(id, on)
            torchOn = on
            null
        } catch (_: Exception) {
            "Taschenlampe gerade nicht verfügbar"
        }
    }

    /**
     * Opens the camera app, ready to take a photo or a video. Taking one
     * without the user is not something Android lets an app like this do,
     * and not something a launcher should do anyway.
     */
    fun camera(context: Context, mode: String): String? {
        val action = if (mode == "video") {
            MediaStore.INTENT_ACTION_VIDEO_CAMERA
        } else {
            MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA
        }
        return start(context, Intent(action))?.let { "Keine Kamera-App gefunden" }
    }

    fun timer(context: Context, seconds: Int): String? {
        if (seconds <= 0) return "Keine Dauer"
        val intent = Intent(AlarmClock.ACTION_SET_TIMER)
            .putExtra(AlarmClock.EXTRA_LENGTH, seconds)
            .putExtra(AlarmClock.EXTRA_SKIP_UI, true)
        return start(context, intent)?.let { "Keine Uhr-App gefunden" }
    }

    /** [command] is "playPause", "next" or "previous". */
    fun media(context: Context, command: String): String? {
        val code = when (command) {
            "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
            "previous" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            else -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
        }
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return "Kein Audio"
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
        return null
    }

    fun vibrate(context: Context): String? {
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)
                ?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        } ?: return "Kein Vibrationsmotor"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator.vibrate(VibrationEffect.createOneShot(180, VibrationEffect.DEFAULT_AMPLITUDE))
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(180)
        }
        return null
    }

    fun canWriteSecureSettings(context: Context): Boolean =
        QuickPanelService.canWriteSecureSettings(context)

    /**
     * Flips the battery saver. It is behind WRITE_SECURE_SETTINGS, which only
     * adb can hand to an app like this one: with it the switch flips right
     * here, without it the settings page opens instead of nothing happening.
     * Answers with what happened, for a toast - not an error either way.
     */
    fun batterySaver(context: Context): String {
        if (canWriteSecureSettings(context)) {
            try {
                val on = Settings.Global.getInt(context.contentResolver, "low_power", 0) == 1
                Settings.Global.putInt(context.contentResolver, "low_power", if (on) 0 else 1)
                return if (on) "Energiesparmodus aus" else "Energiesparmodus an"
            } catch (_: Exception) {
            }
        }
        return if (start(context, Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS)) == null) {
            "Energiespar-Einstellungen geöffnet"
        } else {
            "Energiespar-Einstellungen nicht gefunden"
        }
    }

    // --- Network ------------------------------------------------------------

    /**
     * A smart home switch, a webhook. Blocks, so never on the main thread.
     * Plain http:// is allowed on purpose: almost every device on the home
     * network has no certificate at all.
     */
    fun http(
        method: String,
        address: String,
        headers: Map<String, String> = emptyMap(),
        body: String? = null,
        receive: ((String) -> Unit)? = null,
    ): String? {
        val url = try {
            URL(address.trim())
        } catch (_: Exception) {
            return "Ungültige Adresse"
        }
        if (url.protocol != "http" && url.protocol != "https") return "Ungültige Adresse"
        return try {
            val connection = url.openConnection() as HttpURLConnection
            try {
                connection.connectTimeout = 10000
                connection.readTimeout = 10000
                connection.requestMethod = method.uppercase()
                for ((key, value) in headers) connection.setRequestProperty(key, value)
                if (body != null && method.uppercase() != "GET") {
                    connection.doOutput = true
                    connection.outputStream.use { it.write(body.toByteArray()) }
                }
                val code = connection.responseCode
                if (code !in 200..299) return "HTTP $code"
                if (receive != null) {
                    connection.inputStream.bufferedReader().use { reader ->
                        val result = StringBuilder()
                        val buffer = CharArray(4096)
                        while (true) {
                            val count = reader.read(buffer)
                            if (count < 0) break
                            if (result.length + count > 1048576) return "HTTP-Antwort zu groß"
                            result.append(buffer, 0, count)
                        }
                        receive(result.toString())
                    }
                }
                null
            } finally {
                connection.disconnect()
            }
        } catch (_: Exception) {
            "Nicht erreichbar"
        }
    }
}
