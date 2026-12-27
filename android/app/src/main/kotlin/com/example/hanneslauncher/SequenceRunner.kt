package com.example.hanneslauncher

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Runs the user's sequences: a list of plain steps, one after the other, on
 * a thread of its own.
 *
 * Which steps a sequence has is decided in sequence_runner.dart, which hands
 * them over already compiled - a launcher key turned into a package, every
 * placeholder filled in. That keeps this side free of anything but doing:
 * each "op" below is one thing the phone can do, and every one of them is
 * listed in SequenceRunner.compile on the Dart side.
 *
 * Running here rather than in Dart is the point. A sequence usually opens
 * an app early on, and the rest of it then happens with the launcher in the
 * background; the quick panel starts sequences where Flutter may not be
 * running at all.
 */
object SequenceRunner {
    private const val PREFS = "action_sequences"
    private const val KEY = "compiled"

    private val main = Handler(Looper.getMainLooper())
    private val cancelled = ConcurrentHashMap<String, AtomicBoolean>()

    /** Set while the launcher's Flutter side is alive - see MainActivity. */
    @Volatile
    var channel: MethodChannel? = null

    /**
     * A step that needed the launcher's own screen while it was not running.
     * Collected by the Dart side once it is up.
     */
    @Volatile
    private var pendingLauncherStep: String? = null

    fun takePendingLauncherStep(): String? {
        val key = pendingLauncherStep
        pendingLauncherStep = null
        return key
    }

    // --- Storage, for the quick panel ---------------------------------------

    fun saveCompiled(context: Context, json: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY, json).apply()
    }

    private fun readCompiled(context: Context): JSONObject = try {
        JSONObject(
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY, null) ?: "{}",
        )
    } catch (_: Exception) {
        JSONObject()
    }

    /**
     * Starts the sequence with [id] from outside the launcher - the quick
     * panel. While the launcher is alive it is asked to compile it fresh, so
     * placeholders say what they say now; otherwise the copy it last handed
     * over is run as it is.
     */
    fun requestRun(context: Context, id: String) {
        val app = context.applicationContext
        val live = channel
        if (live == null) {
            runStored(app, id)
            return
        }
        main.post {
            live.invokeMethod("runRequested", id, object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (result != true) runStored(app, id)
                }

                override fun error(code: String, message: String?, details: Any?) {
                    runStored(app, id)
                }

                override fun notImplemented() {
                    runStored(app, id)
                }
            })
        }
    }

    private fun runStored(context: Context, id: String) {
        val sequence = readCompiled(context).optJSONObject(id)
        if (sequence == null) {
            toast(context, "Ablauf nicht gefunden")
            return
        }
        run(
            context,
            runId = "panel-$id-${System.nanoTime()}",
            name = sequence.optString("name"),
            steps = sequence.optJSONArray("steps") ?: JSONArray(),
            stopOnError = sequence.optBoolean("stopOnError", true),
        )
    }

    // --- Running ------------------------------------------------------------

    fun cancel(runId: String) {
        cancelled[runId]?.set(true)
    }

    fun run(
        context: Context,
        runId: String,
        name: String,
        steps: JSONArray,
        stopOnError: Boolean,
    ) {
        val app = context.applicationContext
        val stop = AtomicBoolean(false)
        cancelled[runId] = stop
        Thread {
            val flow = SequenceFlow(stop) { step, receive -> execute(app, step, stop, receive) }
            val capture = SequenceFlow.hasConditions(steps)
            var ok = true
            for (i in 0 until steps.length()) {
                if (stop.get()) {
                    ok = false
                    break
                }
                val step = steps.optJSONObject(i) ?: continue
                val index = step.optInt("index", i)
                report(runId, index, "running", null)
                val error = try {
                    flow.run(step, capture)
                } catch (e: Exception) {
                    e.message ?: "Fehler"
                }
                report(runId, index, if (error == null) "done" else "failed", error)
                if (error != null) {
                    ok = false
                    if (stopOnError || step.optString("op") in setOf("ifJson", "whileJson")) {
                        toast(app, "$name: $error")
                        break
                    }
                }
            }
            cancelled.remove(runId)
            main.post {
                channel?.invokeMethod("finished", mapOf("runId" to runId, "ok" to ok))
            }
        }.apply { setName("sequence-$runId") }.start()
    }

    private fun report(runId: String, index: Int, state: String, message: String?) {
        main.post {
            channel?.invokeMethod(
                "progress",
                mapOf(
                    "runId" to runId,
                    "index" to index,
                    "state" to state,
                    "message" to message,
                ),
            )
        }
    }

    /**
     * The context activities are started from. The accessibility service
     * when it runs: Android lets a bound accessibility service open apps from
     * the background, which is where a sequence is from its second step on.
     */
    private fun starter(app: Context): Context = QuickPanelService.running ?: app

    /** Null when the step worked, otherwise what went wrong. */
    private fun execute(app: Context, step: JSONObject, stop: AtomicBoolean, receive: ((String) -> Unit)?): String? {
        return when (step.optString("op")) {
            "fail" -> step.optString("message", "Fehler")
            "app" -> PhoneActions.launchApp(starter(app), step.optString("pkg"))
            "shortcut" -> if (AppShortcuts.launch(app, step.optString("pkg"), step.optString("id"))) {
                null
            } else {
                "Shortcut nicht verfügbar"
            }
            "pair" -> PhoneActions.launchPair(
                starter(app),
                step.optString("first"),
                step.optString("second"),
            )
            "url" -> PhoneActions.openUrl(
                starter(app),
                step.optString("url"),
                step.optString("browser").ifEmpty { null },
            )
            "launcher" -> openInLauncher(app, step.optString("key"))
            "closeApp" -> onService { it.closeApp(step.optString("pkg").ifEmpty { null }) }
            "global" -> onService { service ->
                val action = globalAction(step.optString("action"))
                    ?: return@onService "Braucht ein neueres Android"
                if (service.performGlobalAction(action)) null else "Nicht möglich"
            }
            "batterySaver" -> {
                toast(app, PhoneActions.batterySaver(starter(app)))
                null
            }
            "torch" -> PhoneActions.torch(app, step.optString("mode", "toggle"))
            "camera" -> PhoneActions.camera(starter(app), step.optString("mode", "photo"))
            "timer" -> PhoneActions.timer(starter(app), step.optInt("seconds"))
            "media" -> PhoneActions.media(app, step.optString("command", "playPause"))
            "vibrate" -> PhoneActions.vibrate(app)
            "toast" -> {
                toast(app, step.optString("text"))
                null
            }
            "http" -> {
                val headers = mutableMapOf<String, String>()
                step.optJSONObject("headers")?.let { json ->
                    for (key in json.keys()) headers[key] = json.optString(key)
                }
                PhoneActions.http(
                    step.optString("method", "GET"),
                    step.optString("url"),
                    headers,
                    if (step.has("body")) step.optString("body") else null,
                    receive,
                )
            }
            "wait" -> {
                // In slices, so stopping a run does not have to sit out a
                // long wait first.
                var left = step.optLong("ms").coerceIn(0, 60 * 60 * 1000)
                while (left > 0 && !stop.get()) {
                    val slice = minOf(left, 100L)
                    Thread.sleep(slice)
                    left -= slice
                }
                null
            }
            else -> "Unbekannter Schritt"
        }
    }

    /**
     * Runs [action] on the accessibility service, on the main thread, and
     * waits for its answer. The service is the only thing Android lets press
     * back or home for the user.
     */
    private fun onService(action: (QuickPanelService) -> String?): String? {
        val service = QuickPanelService.running
            ?: return "Bedienungshilfe ist aus (Einstellungen → Schnellpanel)"
        var result: String? = null
        val done = java.util.concurrent.CountDownLatch(1)
        main.post {
            result = try {
                action(service)
            } catch (e: Exception) {
                e.message ?: "Fehler"
            }
            done.countDown()
        }
        done.await(3, java.util.concurrent.TimeUnit.SECONDS)
        // A global action needs a moment to take effect before the next step
        // looks at the screen it left behind.
        Thread.sleep(250)
        return result
    }

    private fun globalAction(name: String): Int? = when (name) {
        "back" -> AccessibilityService.GLOBAL_ACTION_BACK
        "home" -> AccessibilityService.GLOBAL_ACTION_HOME
        "recents" -> AccessibilityService.GLOBAL_ACTION_RECENTS
        "notifications" -> AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS
        "quickSettings" -> AccessibilityService.GLOBAL_ACTION_QUICK_SETTINGS
        "powerDialog" -> AccessibilityService.GLOBAL_ACTION_POWER_DIALOG
        "lockScreen" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN
        } else {
            null
        }
        "screenshot" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            AccessibilityService.GLOBAL_ACTION_TAKE_SCREENSHOT
        } else {
            null
        }
        else -> null
    }

    /**
     * A folder, a built-in screen, the panel: brings the launcher to the
     * front and lets its Flutter side show it. When Flutter is not up yet,
     * the step waits until it asks for it.
     */
    private fun openInLauncher(app: Context, key: String): String? {
        val intent = Intent(app, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        PhoneActions.start(starter(app), intent)?.let { return it }
        val live = channel
        if (live == null) {
            pendingLauncherStep = key
            return null
        }
        // A beat for the launcher to be in front before it opens anything on
        // top of itself.
        main.postDelayed({ live.invokeMethod("launcherStep", key) }, 250)
        Thread.sleep(400)
        return null
    }

    private fun toast(context: Context, message: String) {
        if (message.isEmpty()) return
        main.post { Toast.makeText(context, message, Toast.LENGTH_SHORT).show() }
    }
}
