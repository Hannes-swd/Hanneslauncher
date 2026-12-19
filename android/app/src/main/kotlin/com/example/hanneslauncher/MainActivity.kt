package com.example.hanneslauncher

import android.Manifest
import android.app.Activity
import android.app.ActivityOptions
import android.app.AppOpsManager
import android.app.role.RoleManager
import android.app.WallpaperManager
import android.app.usage.UsageStatsManager
import android.content.ComponentName
import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.Rect
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.Uri
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Bundle
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.view.View
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.util.Calendar
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val gestureChannelName = "hanneslauncher/system_gestures"
    private val calendarChannelName = "hanneslauncher/calendar"
    private val systemAppsChannelName = "hanneslauncher/system_apps"
    private val backupChannelName = "hanneslauncher/backup"
    private val deviceStatsChannelName = "hanneslauncher/device_stats"
    private val appInfoChannelName = "hanneslauncher/app_info"
    private val browsersChannelName = "hanneslauncher/browsers"
    private val offlineModeChannelName = "hanneslauncher/offline_mode"
    private val mediaChannelName = "hanneslauncher/media"
    private val contactsChannelName = "hanneslauncher/contacts"
    private val notificationsChannelName = "hanneslauncher/notifications"
    private val iconPacksChannelName = "hanneslauncher/icon_packs"
    private val appShortcutsChannelName = "hanneslauncher/app_shortcuts"
    private val launchChannelName = "hanneslauncher/launch"
    private val packagesChannelName = "hanneslauncher/packages"
    private val appListChannelName = "hanneslauncher/app_list"
    private val wallpaperChannelName = "hanneslauncher/wallpaper"
    private val terminalChannelName = "hanneslauncher/terminal"
    private val appWidgetsChannelName = "hanneslauncher/app_widgets"
    private val quickPanelChannelName = "hanneslauncher/quick_panel"
    private val sequencesChannelName = "hanneslauncher/sequences"
    private var sequencesChannel: MethodChannel? = null
    private val calendarPermissionRequestCode = 4201
    private val importFileRequestCode = 4202
    private val stepsPermissionRequestCode = 4203
    private val homeRoleRequestCode = 4204
    private val contactsPermissionRequestCode = 4205
    private val storagePermissionRequestCode = 4206

    // A plugin (device_calendar) returning every field as null on some
    // Android versions is what this replaces - reading Android's own
    // CalendarContract directly, with no library in between to disagree
    // with the platform about column types.
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingImportResult: MethodChannel.Result? = null
    private var pendingStepsPermissionResult: MethodChannel.Result? = null
    private var pendingContactsPermissionResult: MethodChannel.Result? = null

    // Flutter draws on this app's main thread now - the UI thread and
    // Android's were merged - so a channel handler that takes its time there
    // is a frame the launcher does not draw. Opening the panel is where it
    // showed: the calendar query, the notification list, the usage stats and
    // the daily backup all answered at once, and the first pull-down of the
    // day stood still for most of a second.
    //
    // Two queues rather than one, so a backup file being written cannot hold
    // the calendar back behind it. Each is one thread, so calls on the same
    // queue still run in the order they were made.
    private val queryWorker: ExecutorService = Executors.newSingleThreadExecutor()
    private val fileWorker: ExecutorService = Executors.newSingleThreadExecutor()
    // Its own thread, so reading the app list never holds up the badge
    // counts or calendar reads queued on queryWorker.
    private val appListWorker: ExecutorService = Executors.newSingleThreadExecutor()

    // Runs [work] on [worker] and answers on the main thread, where the
    // channel expects to be answered. A throw comes back as an error, the
    // same as it would from a handler running it inline.
    private fun answerOff(
        worker: ExecutorService,
        result: MethodChannel.Result,
        work: () -> Any?,
    ) {
        worker.execute {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread { result.error("failed", e.message, null) }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, gestureChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setExclusionRect" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            val left = (call.argument<Double>("left") ?: 0.0).toInt()
                            val top = (call.argument<Double>("top") ?: 0.0).toInt()
                            val right = (call.argument<Double>("right") ?: 0.0).toInt()
                            val bottom = (call.argument<Double>("bottom") ?: 0.0).toInt()
                            window.decorView.systemGestureExclusionRects =
                                listOf(Rect(left, top, right, bottom))
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // Searching the phone's own contacts from a widget card's search
        // field. Read straight off ContactsContract for the same reason the
        // calendar is: no library in between to disagree with the platform.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, contactsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasContactsPermission())
                    "requestPermission" -> {
                        if (hasContactsPermission()) {
                            result.success(true)
                        } else {
                            // A stale request must not hang forever - it
                            // loses, the new one takes over.
                            pendingContactsPermissionResult?.success(false)
                            pendingContactsPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.READ_CONTACTS),
                                contactsPermissionRequestCode,
                            )
                        }
                    }
                    "search" -> {
                        val query = call.argument<String>("query") ?: ""
                        val limit = call.argument<Int>("limit") ?: 5
                        result.success(
                            if (hasContactsPermission()) {
                                searchContacts(query, limit)
                            } else {
                                emptyList<Map<String, Any?>>()
                            },
                        )
                    }
                    // ACTION_DIAL, not ACTION_CALL: it puts the number in the
                    // dialer and lets the user press the button, which needs
                    // no CALL_PHONE permission and can't dial by accident.
                    "dial" -> {
                        val number = call.argument<String>("number") ?: ""
                        result.success(
                            startIntentSafely(
                                Intent(Intent.ACTION_DIAL, Uri.parse("tel:" + Uri.encode(number))),
                            ),
                        )
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, calendarChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasCalendarPermission())
                    "requestPermission" -> {
                        if (hasCalendarPermission()) {
                            result.success(true)
                        } else {
                            // A stale request (e.g. a very fast double tap)
                            // must not be left to hang forever - it loses,
                            // the new one takes over.
                            pendingPermissionResult?.success(false)
                            pendingPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.READ_CALENDAR),
                                calendarPermissionRequestCode,
                            )
                        }
                    }
                    "getCalendars" -> answerOff(queryWorker, result) {
                        if (hasCalendarPermission()) queryCalendars() else emptyList<Map<String, Any?>>()
                    }
                    "getEvents" -> {
                        val calendarIds =
                            (call.argument<List<String>>("calendarIds") ?: emptyList()).toSet()
                        val start = (call.argument<Number>("start") ?: 0).toLong()
                        val end = (call.argument<Number>("end") ?: 0).toLong()
                        answerOff(queryWorker, result) {
                            if (hasCalendarPermission()) {
                                queryEvents(calendarIds, start, end)
                            } else {
                                emptyList<Map<String, Any?>>()
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // Opens the device's default clock/calendar app, the same way the
        // stock status bar clock does - not by guessing a package name
        // (which varies by OEM) but through the intents/categories Android
        // itself resolves to whatever app is registered as the default.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, systemAppsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // ACTION_SHOW_ALARMS is what SystemUI fires when the
                    // status bar clock is tapped; every clock app is
                    // expected to handle it per the CTS "AlarmClock" contract.
                    "openClock" -> result.success(
                        startIfResolvable(Intent("android.intent.action.SHOW_ALARMS")),
                    )
                    "openCalendar" -> result.success(
                        startIfResolvable(
                            Intent(Intent.ACTION_MAIN)
                                .addCategory(Intent.CATEGORY_APP_CALENDAR),
                        ),
                    )
                    // A shape drawn on the home screen can start a
                    // countdown. Handed to the phone's own clock app rather
                    // than counted down in here: the launcher is not running
                    // most of the time, and a timer that only rings while
                    // its app happens to be open is not a timer.
                    //
                    // SKIP_UI so it starts straight away instead of opening
                    // the clock app with the fields pre-filled - the whole
                    // point of the gesture is not having to touch anything.
                    "startTimer" -> {
                        val seconds = call.argument<Int>("seconds") ?: 0
                        result.success(
                            seconds > 0 &&
                                startIfResolvable(
                                    Intent(AlarmClock.ACTION_SET_TIMER)
                                        .putExtra(AlarmClock.EXTRA_LENGTH, seconds)
                                        .putExtra(AlarmClock.EXTRA_SKIP_UI, true)
                                        .putExtra(
                                            AlarmClock.EXTRA_MESSAGE,
                                            call.argument<String>("label") ?: "",
                                        ),
                                ),
                        )
                    }
                    "defaultLauncher" -> result.success(defaultLauncher())
                    "chooseDefaultLauncher" ->
                        result.success(chooseDefaultLauncher())
                    // The way back out. The role dialog only asks to *take*
                    // the role, so handing it to another launcher goes
                    // through the system's own home-app list instead.
                    "openHomeSettings" -> result.success(
                        startOrFalse(Intent(Settings.ACTION_HOME_SETTINGS)) ||
                            startOrFalse(Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS)),
                    )
                    // Android's own uninstall confirmation for this app.
                    "uninstallSelf" -> result.success(
                        startOrFalse(
                            Intent(Intent.ACTION_DELETE, android.net.Uri.parse("package:$packageName")),
                        ),
                    )
                    else -> result.notImplemented()
                }
            }

        // A settings backup as a real file, so it can go through Android's
        // own share sheet (Drive, email, Files, ...) and come back the same
        // way - rather than a plugin dependency for the one-off job of
        // sending/picking a single file.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, backupChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "export" -> {
                        val json = call.argument<String>("json")
                        result.success(if (json == null) false else exportAndShare(json))
                    }
                    "import" -> {
                        pendingImportResult?.success(null)
                        pendingImportResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        startActivityForResult(intent, importFileRequestCode)
                    }
                    "saveToDownloads" -> {
                        val json = call.argument<String>("json")
                        val name = call.argument<String>("name")
                        answerOff(fileWorker, result) {
                            if (json == null || name == null) null
                            else saveToDownloads(name, json)
                        }
                    }
                    "listDownloads" -> answerOff(fileWorker, result) { listDownloadBackups() }
                    "readDownload" -> {
                        val name = call.argument<String>("name")
                        answerOff(fileWorker, result) {
                            if (name == null) null else readDownloadBackup(name)
                        }
                    }
                    "deleteDownload" -> {
                        val name = call.argument<String>("name")
                        answerOff(fileWorker, result) {
                            name != null && deleteDownloadBackup(name)
                        }
                    }
                    "shareFile" -> {
                        val path = call.argument<String>("path")
                        result.success(path != null && shareLocalFile(path))
                    }
                    else -> result.notImplemented()
                }
            }

        // The installed apps with their icons - see AppList.kt for why this
        // is no longer the installed_apps plugin's job.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appListChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "list" -> answerOff(appListWorker, result) { AppList.list(this) }
                    else -> result.notImplemented()
                }
            }

        // Tells Dart when the set of installed apps changes, so the app
        // list never has to go and find out for itself.
        //
        // Before this, the launcher re-read every installed app - icons
        // included, which is megabytes of bitmaps over the channel - each
        // time it came back to the foreground, i.e. after every single app
        // the user opened and closed. Almost always to learn that nothing
        // had changed. Android will simply say when something does.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, packagesChannelName)
            .also { packagesChannel = it }
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Dart asks for this once it is listening, so a change
                    // that arrived during startup is not lost.
                    "ready" -> {
                        val pending = pendingPackageChange
                        pendingPackageChange = false
                        result.success(pending)
                    }
                    else -> result.notImplemented()
                }
            }

        // Starting apps, with two things the plain launch intent cannot do.
        //
        // The first is the animation. Android will grow the opening app out
        // of a rectangle on screen if it is handed one, which is what makes a
        // tapped icon feel like the thing that opened rather than like a
        // button that happened to be nearby. Without it every app arrives
        // with the same system cross-fade from nowhere.
        //
        // The second is the pair: FLAG_ACTIVITY_LAUNCH_ADJACENT asks for the
        // app to open beside whatever is already up, which is how two apps
        // get on screen together without going through the recents screen.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, launchChannelName)
            .also { launchChannel = it }
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "launch" -> {
                        val packageName = call.argument<String>("package")
                        result.success(
                            packageName != null && launchPackage(
                                packageName,
                                sourceBoundsOf(call),
                                adjacent = false,
                                animation = call.argument<String>("animation"),
                            )
                        )
                    }
                    "launchPair" -> {
                        val first = call.argument<String>("first")
                        val second = call.argument<String>("second")
                        result.success(
                            first != null && second != null &&
                                launchPair(
                                    first,
                                    second,
                                    sourceBoundsOf(call),
                                    call.argument<String>("animation"),
                                )
                        )
                    }
                    "supportsSplitScreen" ->
                        result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.N)
                    else -> result.notImplemented()
                }
            }

        // Device-local numbers for the widget placeholders in
        // data_packages_controller.dart - each queried fresh on every call
        // rather than kept updating in the background, since a panel
        // opened once in a while has no use for a live stream of them.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, deviceStatsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "battery" -> result.success(batteryInfo())
                    "storage" -> answerOff(queryWorker, result) { storageInfo() }
                    "connectionType" -> result.success(connectionType())
                    "hasStepsPermission" -> result.success(hasStepsPermission())
                    "requestStepsPermission" -> {
                        if (hasStepsPermission()) {
                            result.success(true)
                        } else {
                            pendingStepsPermissionResult?.success(false)
                            pendingStepsPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.ACTIVITY_RECOGNITION),
                                stepsPermissionRequestCode,
                            )
                        }
                    }
                    "stepCounterRaw" -> readStepCounter(result)
                    "hasUsageAccess" -> result.success(hasUsageAccess())
                    "requestUsageAccess" -> {
                        // Not grantable through a runtime prompt - this is
                        // the one and only way an app can be turned on in
                        // the system's "Usage access" list.
                        startActivity(
                            Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                        result.success(null)
                    }
                    "mostUsedApp" -> answerOff(queryWorker, result) { mostUsedAppToday() }
                    else -> result.notImplemented()
                }
            }

        // The version this APK was actually built as, read from the installed
        // package itself rather than from a constant in the Dart code - a
        // constant is one more thing to remember to bump on a release, and
        // forgetting it would mean the update check compares against the
        // wrong number and either never or always reports an update.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appInfoChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "version" -> result.success(installedVersion())
                    "device" -> result.success(deviceInfo())
                    "canInstallApks" -> result.success(canInstallApks())
                    "requestInstallPermission" -> result.success(requestInstallPermission())
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        result.success(if (path == null) false else installApk(path))
                    }
                    else -> result.notImplemented()
                }
            }

        // Lets a web app be opened in one browser in particular instead of
        // whatever Android's default is. url_launcher can only ask for "a
        // browser", so both listing them and aiming at one happen here.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, browsersChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "list" -> result.success(installedBrowsers())
                    "open" -> {
                        val url = call.argument<String>("url")
                        val browserPackage = call.argument<String>("package")
                        result.success(
                            if (url == null || browserPackage == null) {
                                false
                            } else {
                                openInBrowser(url, browserPackage)
                            },
                        )
                    }
                    else -> result.notImplemented()
                }
            }

        // The launcher draws its own home screen background, but the lock
        // screen belongs to Android - the only way a picture gets onto it is
        // WallpaperManager, so that is what this channel is. FLAG_LOCK on
        // purpose: setting the lock screen must leave whatever the system
        // wallpaper is alone, which is the wallpaper other launchers and the
        // recents screen show.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, wallpaperChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "supportsLockScreen" -> result.success(supportsLockScreen())
                    "setLockScreen" -> {
                        val path = call.argument<String>("path")
                        result.success(if (path == null) false else setLockScreen(path))
                    }
                    "clearLockScreen" -> result.success(clearLockScreen())
                    else -> result.notImplemented()
                }
            }

        // The terminal runs the phone's own /system/bin/sh as this app, so
        // all it can reach is what this app can. The shared storage
        // (/sdcard) is the one place worth unlocking for it, and on Android
        // 11+ that is "all files access" - a switch in the system settings,
        // not a runtime prompt. Nothing about apps goes either way over this.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, terminalChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasStorageAccess" -> result.success(hasAllFilesAccess())
                    "requestStorageAccess" -> result.success(requestAllFilesAccess())
                    else -> result.notImplemented()
                }
            }

        // The offline mode is meant to be looked at from across the room
        // while the phone charges, so the screen must not turn itself off
        // for as long as it is open. A window flag rather than a wakelock:
        // it is tied to this window, so it can't outlive the app and drain
        // the battery if something goes wrong on the way out.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, offlineModeChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Android's own battery saver can only be switched by a
                    // system app (it is behind WRITE_SECURE_SETTINGS), so
                    // this opens the screen where the user does it instead
                    // of pretending the app could.
                    "openBatterySaverSettings" -> result.success(
                        openSettings(Settings.ACTION_BATTERY_SAVER_SETTINGS),
                    )
                    "keepScreenOn" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        runOnUiThread {
                            if (on) {
                                window.addFlags(
                                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                                )
                            } else {
                                window.clearFlags(
                                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                                )
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // The quick panel (QuickPanelService.kt). Its actions run without
        // Flutter, so the configuration is handed over as JSON and kept on
        // the native side; the Dart side keeps its own copy for backups.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, quickPanelChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setConfig" -> {
                        QuickPanelService.saveConfig(this, call.argument<String>("json") ?: "{}")
                        result.success(null)
                    }
                    "isEnabled" -> result.success(QuickPanelService.isEnabled(this))
                    "openAccessibilitySettings" -> result.success(
                        openSettings(Settings.ACTION_ACCESSIBILITY_SETTINGS),
                    )
                    "canWriteSecureSettings" -> result.success(
                        QuickPanelService.canWriteSecureSettings(this),
                    )
                    "showNow" -> {
                        val service = QuickPanelService.running
                        service?.toggle()
                        result.success(service != null)
                    }
                    else -> result.notImplemented()
                }
            }

        // The user's sequences (SequenceRunner.kt). Compiled on the Dart side,
        // run here - see sequence_runner.dart for why.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, sequencesChannelName)
            .also {
                sequencesChannel = it
                SequenceRunner.channel = it
            }
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "sync" -> {
                        SequenceRunner.saveCompiled(this, call.argument<String>("json") ?: "{}")
                        result.success(null)
                    }
                    "run" -> {
                        val steps = try {
                            org.json.JSONArray(call.argument<String>("steps") ?: "[]")
                        } catch (_: Exception) {
                            org.json.JSONArray()
                        }
                        SequenceRunner.run(
                            this,
                            runId = call.argument<String>("runId") ?: "",
                            name = call.argument<String>("name") ?: "",
                            steps = steps,
                            stopOnError = call.argument<Boolean>("stopOnError") ?: true,
                        )
                        result.success(true)
                    }
                    "cancel" -> {
                        SequenceRunner.cancel(call.argument<String>("runId") ?: "")
                        result.success(null)
                    }
                    "takePendingLauncherStep" ->
                        result.success(SequenceRunner.takePendingLauncherStep())
                    else -> result.notImplemented()
                }
            }

        // What's playing right now, read from Android's own media sessions -
        // the same thing the lock screen shows. That covers every player at
        // once (Spotify, YouTube Music, a podcast app) with no account, no
        // login and no subscription, which no single service's API can.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, mediaChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasNotificationAccess())
                    "requestPermission" -> result.success(requestNotificationAccess())
                    "current" -> result.success(currentMedia())
                    "next" -> result.success(sendMediaCommand(next = true))
                    "previous" -> result.success(sendMediaCommand(next = false))
                    "playPause" -> result.success(sendPlayPause())
                    else -> result.notImplemented()
                }
            }

        // How many notifications each package currently has waiting, for the
        // badge on a pinned app. Same permission as the media line above -
        // the notification listener is what Android hands both to - so the
        // badge setting can ask for it without knowing anything about music.
        //
        // It asks with "state" rather than the media line's "hasPermission"
        // because the badge needs one answer more: reading what is waiting
        // needs the listener to be bound, not merely switched on, and those
        // two come apart routinely (see [notificationState]).
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            notificationsChannelName,
        )
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" -> result.success(notificationState())
                    "requestPermission" -> result.success(requestNotificationAccess())
                    "openAppSettings" -> result.success(openAppDetails())
                    "counts" -> answerOff(queryWorker, result) { notificationCounts() }
                    "list" -> answerOff(queryWorker, result) { notificationList() }
                    "dismiss" -> {
                        val key = call.argument<String>("key")
                        result.success(
                            key != null && MediaNotificationListener.dismiss(key)
                        )
                    }
                    "open" -> {
                        val key = call.argument<String>("key")
                        result.success(key != null && openNotification(key))
                    }
                    else -> result.notImplemented()
                }
            }

        // Icon packs: which ones are installed, and the rendered icons from
        // the one that is switched on. Android has no API for either - a pack
        // is an ordinary app whose drawings are addressed by name - so
        // IconPacks.kt reads them the way every other launcher does.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, iconPacksChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "formats" -> result.success(IconPacks.supportedActions)
                    "list" -> result.success(IconPacks.installed(this))
                    "resolve" -> {
                        val pack = call.argument<String>("pack")
                        val packages =
                            call.argument<List<String>>("packages") ?: emptyList()
                        if (pack == null) {
                            result.success(emptyMap<String, String>())
                        } else {
                            // A few hundred PNGs get decoded, composed and
                            // written on the first run for a pack. On the
                            // main thread that is a visibly frozen launcher,
                            // so it goes to a thread of its own and the Dart
                            // side simply draws the old icons until it lands.
                            val context = applicationContext
                            Thread {
                                val icons = try {
                                    IconPacks.resolve(context, pack, packages)
                                } catch (_: Exception) {
                                    emptyMap<String, String>()
                                }
                                runOnUiThread { result.success(icons) }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // The shortcuts an app publishes about itself - a chat, "new tab", a
        // playlist. Readable only by the current home app, so every method
        // here answers empty rather than failing when this launcher isn't it
        // yet; see AppShortcuts.kt.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appShortcutsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "available" -> result.success(AppShortcuts.available(this))
                    "list" -> {
                        val pkg = call.argument<String>("package")
                        if (pkg == null) {
                            result.success(emptyList<Map<String, Any?>>())
                        } else {
                            // One icon per shortcut gets decoded and written
                            // here. A handful is quick, but it is still file
                            // I/O on the thread that draws the long-press
                            // menu, so it goes to the side the same way the
                            // icon packs do.
                            val context = applicationContext
                            Thread {
                                val shortcuts = try {
                                    AppShortcuts.list(context, pkg)
                                } catch (_: Exception) {
                                    emptyList()
                                }
                                runOnUiThread { result.success(shortcuts) }
                            }.start()
                        }
                    }
                    "launch" -> {
                        val pkg = call.argument<String>("package")
                        val id = call.argument<String>("id")
                        result.success(
                            if (pkg == null || id == null) {
                                false
                            } else {
                                AppShortcuts.launch(this, pkg, id)
                            },
                        )
                    }
                    "pin" -> {
                        val pkg = call.argument<String>("package")
                        val ids = call.argument<List<String>>("ids") ?: emptyList()
                        result.success(
                            if (pkg == null) false else AppShortcuts.pin(this, pkg, ids),
                        )
                    }
                    // Both answer null for a shortcut that is gone, which is
                    // how the Dart side notices a saved one has died.
                    "icon" -> {
                        val pkg = call.argument<String>("package")
                        val id = call.argument<String>("id")
                        result.success(
                            if (pkg == null || id == null) {
                                null
                            } else {
                                AppShortcuts.icon(this, pkg, id)
                            },
                        )
                    }
                    "label" -> {
                        val pkg = call.argument<String>("package")
                        val id = call.argument<String>("id")
                        result.success(
                            if (pkg == null || id == null) {
                                null
                            } else {
                                AppShortcuts.label(this, pkg, id)
                            },
                        )
                    }
                    else -> result.notImplemented()
                }
            }

        // Real Android widgets on the panel; see AppWidgets.kt.
        flutterEngine.platformViewsController.registry.registerViewFactory(
            AppWidgets.VIEW_TYPE,
            AppWidgets.Factory(this),
        )
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appWidgetsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "providers" -> {
                        val context = applicationContext
                        Thread {
                            val providers = try {
                                AppWidgets.providers(context)
                            } catch (_: Exception) {
                                emptyList()
                            }
                            runOnUiThread { result.success(providers) }
                        }.start()
                    }
                    "preview" -> {
                        val provider = call.argument<String>("provider")
                        val context = applicationContext
                        AppWidgets.previewExecutor.execute {
                            val bytes = try {
                                provider?.let { AppWidgets.preview(context, it) }
                            } catch (_: Exception) {
                                null
                            }
                            runOnUiThread { result.success(bytes) }
                        }
                    }
                    "create" -> {
                        val provider = call.argument<String>("provider")
                        if (provider == null) {
                            result.success(null)
                        } else {
                            AppWidgets.create(this, provider, result)
                        }
                    }
                    "delete" -> {
                        call.argument<Int>("id")?.let { AppWidgets.delete(this, it) }
                        result.success(null)
                    }
                    "providerOf" -> {
                        val id = call.argument<Int>("id")
                        result.success(id?.let { AppWidgets.providerOf(this, it) })
                    }
                    else -> result.notImplemented()
                }
            }

        // The charging animation. Dart only listens; the receiver below says
        // when a cable went in.
        chargingChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, chargingChannelName)

        // Last, once every channel above exists: the receiver can fire the
        // moment it is registered.
        registerPackageReceiver()
        registerPowerReceiver()
    }

    private val chargingChannelName = "hanneslauncher/charging"
    private var chargingChannel: MethodChannel? = null

    // ACTION_POWER_CONNECTED cannot be declared in the manifest since
    // Android 8 either, but a running launcher is a running process - and an
    // animation only makes sense while the launcher is there to draw it.
    private val powerReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_POWER_CONNECTED) return
            val level = (batteryInfo()["percent"] as? Number)?.toInt()
            chargingChannel?.invokeMethod("powerConnected", mapOf("level" to level))
        }
    }

    private fun registerPowerReceiver() {
        try {
            registerReceiver(powerReceiver, IntentFilter(Intent.ACTION_POWER_CONNECTED))
        } catch (e: Exception) {
            // No animation then; nothing else depends on it.
        }
    }

    // Empty whenever the permission is missing, which the Dart side tells
    // apart by asking "hasPermission" - here it is simply "no badges".
    //
    // The listener service can also be switched on and yet not bound: after
    // an update, or after Android stopped this app's process. requestRebind
    // is the documented way to ask for it back; this call still answers
    // empty, and the next poll a few seconds later finds it connected.
    private fun notificationList(): List<Map<String, Any?>> {
        if (!hasNotificationAccess()) return emptyList()
        if (!MediaNotificationListener.isConnected) {
            requestListenerRebind()
            return emptyList()
        }
        return MediaNotificationListener.activeNotifications()
    }

    // Fires the notification's own intent, which is what tapping it in the
    // system shade does - straight into the chat it came from rather than
    // just into the app.
    private fun openNotification(key: String): Boolean {
        val intent = MediaNotificationListener.contentIntent(key) ?: return false
        return try {
            intent.send()
            true
        } catch (e: Exception) {
            // A cancelled PendingIntent throws; the notification is stale and
            // there is nothing to open.
            false
        }
    }

    private fun notificationCounts(): Map<String, Int> {
        if (!hasNotificationAccess()) return emptyMap()
        if (!MediaNotificationListener.isConnected) {
            requestListenerRebind()
            return emptyMap()
        }
        return MediaNotificationListener.countsByPackage()
    }

    // Two answers rather than one, because they fail differently and need
    // different words on the settings screen: "enabled" is the switch the
    // user flips under Android's "Notification access", "connected" is
    // whether Android has actually bound the listener behind it.
    //
    // They come apart routinely - installing a new APK over the old one
    // leaves the switch on and the binding gone - and the old single
    // "granted" answer then reported everything as fine while no badge was
    // ever drawn. Asking is also the moment to ask for the binding back.
    private fun notificationState(): Map<String, Boolean> {
        val enabled = hasNotificationAccess()
        if (enabled && !MediaNotificationListener.isConnected) {
            requestListenerRebind()
        }
        return mapOf(
            "enabled" to enabled,
            "connected" to MediaNotificationListener.isConnected,
        )
    }

    // The documented way to ask for a listener that is switched on but not
    // bound. It answers nothing: the binding arrives later, and the next
    // poll a few seconds on is what finds it.
    private fun requestListenerRebind() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        try {
            NotificationListenerService.requestRebind(
                ComponentName(this, MediaNotificationListener::class.java),
            )
        } catch (_: Exception) {
        }
    }

    // This app's own page in Android's settings. That is where "Allow
    // restricted settings" lives, and it is the only way in for an app
    // installed from a file rather than a store: Android refuses
    // notification access to one until that menu item has been used, and
    // there is no intent that opens the item itself.
    private fun openAppDetails(): Boolean {
        return try {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.fromParts("package", packageName, null))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    // Started without resolveActivity() on purpose, like the other settings
    // screens here: one isn't reliably visible to a package visibility
    // query, and a null answer would leave no way in at all.
    private fun hasAllFilesAccess(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return Environment.isExternalStorageManager()
        }
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.WRITE_EXTERNAL_STORAGE,
        ) == PackageManager.PERMISSION_GRANTED
    }

    // Opens the switch for this app directly where the phone has that
    // screen, and the list of all apps with the switch where it doesn't.
    // Below Android 11 it is still an ordinary runtime prompt. Answers
    // whether something was opened, not whether access was granted - that
    // is only known once the user comes back.
    private fun requestAllFilesAccess(): Boolean {
        if (hasAllFilesAccess()) return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return try {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                        Uri.parse("package:$packageName"),
                    ),
                )
                true
            } catch (_: Exception) {
                openSettings(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
            }
        }
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
            storagePermissionRequestCode,
        )
        return true
    }

    private fun openSettings(action: String): Boolean {
        return try {
            startActivity(Intent(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: Exception) {
            false
        }
    }

    // Reading the media sessions needs this app to be an enabled
    // notification listener, which is not a runtime permission - there is no
    // prompt for it, only a system settings screen the user has to walk
    // through themselves. Android names the enabled ones in one flat
    // secure setting, so that is what gets searched for this package.
    private fun hasNotificationAccess(): Boolean {
        val enabled = Settings.Secure.getString(
            contentResolver,
            "enabled_notification_listeners",
        ) ?: return false
        return enabled.split(':').any {
            ComponentName.unflattenFromString(it)?.packageName == packageName
        }
    }

    // Opens that screen.
    private fun requestNotificationAccess(): Boolean =
        openSettings(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)

    // The session worth showing: the one actually playing, or else the first
    // one there is, so a track paused mid-listen still names itself instead
    // of the screen going blank. Null when nothing is playing at all, or
    // when the permission hasn't been granted - both mean "show nothing",
    // and the Dart side doesn't need to tell them apart.
    private fun activeMediaController(): MediaController? {
        if (!hasNotificationAccess()) return null
        return try {
            val manager = getSystemService(MediaSessionManager::class.java)
                ?: return null
            val listener = ComponentName(this, MediaNotificationListener::class.java)
            val sessions = manager.getActiveSessions(listener)
            sessions.firstOrNull {
                it.playbackState?.state == PlaybackState.STATE_PLAYING
            } ?: sessions.firstOrNull()
        } catch (_: Exception) {
            // getActiveSessions throws rather than returning empty when the
            // listener isn't accepted (yet) - just as much a "nothing to
            // show" as an empty list.
            null
        }
    }

    private fun currentMedia(): Map<String, Any?>? {
        val controller = activeMediaController() ?: return null
        val metadata = controller.metadata ?: return null
        val title = metadata.getString(MediaMetadata.METADATA_KEY_TITLE)
        val artist =
            metadata.getString(MediaMetadata.METADATA_KEY_ARTIST)
                ?: metadata.getString(
                    MediaMetadata.METADATA_KEY_ALBUM_ARTIST,
                )
        // A session with no title at all is a player that has started but
        // has nothing loaded - there would be nothing to draw.
        if (title.isNullOrBlank()) return null
        return mapOf(
            "title" to title,
            "artist" to artist,
            "playing" to
                (controller.playbackState?.state == PlaybackState.STATE_PLAYING),
        )
    }

    private fun sendMediaCommand(next: Boolean): Boolean {
        val controller = activeMediaController() ?: return false
        return try {
            if (next) {
                controller.transportControls.skipToNext()
            } else {
                controller.transportControls.skipToPrevious()
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    // Toggles rather than always sending "play": a code widget's button is
    // one icon that has to do both, and asking the caller to first read
    // [currentMedia] to know which one to send would just move this same
    // check onto the Dart side.
    private fun sendPlayPause(): Boolean {
        val controller = activeMediaController() ?: return false
        return try {
            if (controller.playbackState?.state == PlaybackState.STATE_PLAYING) {
                controller.transportControls.pause()
            } else {
                controller.transportControls.play()
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    // Which app the home button currently opens, so the settings can say
    // whether this launcher is it. With no default set at all Android answers
    // with its own chooser (package "android"), which is a "no" with no name
    // to show.
    private fun defaultLauncher(): Map<String, Any?> {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val resolved =
            packageManager.resolveActivity(home, PackageManager.MATCH_DEFAULT_ONLY)
        val resolvedPackage = resolved?.activityInfo?.packageName
        if (resolvedPackage == null || resolvedPackage == "android") {
            return mapOf("isThisApp" to false, "package" to null, "name" to null)
        }
        return mapOf(
            "isThisApp" to (resolvedPackage == packageName),
            "package" to resolvedPackage,
            "name" to resolved.loadLabel(packageManager).toString(),
        )
    }

    // Three ways in, best first, because no single one works everywhere:
    //
    // From Android 10 the system can ask "make this your home app?" right
    // here, which is one tap and needs no hunting through settings.
    //
    // Where that isn't offered (older Android, or a ROM that dropped the
    // role) the system's own "Default home app" screen is opened instead,
    // then the wider default-apps list. Started without resolveActivity()
    // on purpose - a settings screen isn't always visible to a package
    // visibility query, and a null answer there would leave no way in at
    // all. Returns false only if none of them opened, which is what the
    // written instructions on the screen are there for.
    private fun chooseDefaultLauncher(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val roleManager = getSystemService(RoleManager::class.java)
            if (roleManager != null &&
                roleManager.isRoleAvailable(RoleManager.ROLE_HOME) &&
                !roleManager.isRoleHeld(RoleManager.ROLE_HOME)
            ) {
                try {
                    // For a result, not because the answer is read (the
                    // screen re-checks when it comes back anyway) but
                    // because that is how the role dialog is documented to
                    // be started - launched as a plain activity it can close
                    // again without ever showing.
                    startActivityForResult(
                        roleManager.createRequestRoleIntent(RoleManager.ROLE_HOME),
                        homeRoleRequestCode,
                    )
                    return true
                } catch (e: Exception) {
                    // Falls through to the settings screens below.
                }
            }
        }
        if (startOrFalse(Intent(Settings.ACTION_HOME_SETTINGS))) return true
        return startOrFalse(Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS))
    }

    private fun startOrFalse(intent: Intent): Boolean {
        return try {
            startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: Exception) {
            false
        }
    }

    // The apps that can show any web page - the same set Android's own
    // "default browser" screen offers, and queried the same way it does.
    //
    // Two details decide whether this returns all of them or just one:
    //
    // MATCH_ALL, because without it the query honours the user's default
    // browser and answers with that single app - every other installed
    // browser silently disappears from the list.
    //
    // A host under the reserved ".invalid" domain, because an app that only
    // claims links of its own (YouTube, a bank app, ...) filters on its own
    // host and won't answer for one that cannot exist, while a real browser
    // takes any host. Leaving the host off entirely would instead drop the
    // browsers whose filter is written as host="*".
    private fun installedBrowsers(): List<Map<String, Any?>> {
        val probe =
            Intent(Intent.ACTION_VIEW, Uri.parse("https://browser.invalid"))
                .addCategory(Intent.CATEGORY_BROWSABLE)
        return packageManager.queryIntentActivities(probe, PackageManager.MATCH_ALL)
            .map {
                mapOf<String, Any?>(
                    "package" to it.activityInfo.packageName,
                    "name" to it.loadLabel(packageManager).toString(),
                )
            }
            // A browser registering several activities would otherwise be
            // listed once per activity.
            .distinctBy { it["package"] }
            .sortedBy { (it["name"] as String).lowercase() }
    }

    // False rather than an exception when the chosen browser was uninstalled
    // or disabled since it was picked - the Dart side then falls back to the
    // default browser, so the page still opens.
    private fun openInBrowser(url: String, browserPackage: String): Boolean {
        return try {
            startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(url))
                    .addCategory(Intent.CATEGORY_BROWSABLE)
                    .setPackage(browserPackage)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (e: Exception) {
            false
        }
    }

    // Not a runtime prompt: "install unknown apps" is a per-app switch in
    // the system settings, and sending the user there is the only way to get
    // it turned on. Started without resolveActivity() on purpose - the
    // settings screen isn't always visible to a package-visibility query,
    // and a null result there would leave the user with no way in at all.
    private fun requestInstallPermission(): Boolean {
        return try {
            startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                    .setData(Uri.parse("package:$packageName"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (e: Exception) {
            // Some vendor ROMs don't carry the per-app screen: the general
            // one at least gets the user to the right list.
            startIfResolvable(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES))
        }
    }

    // Whether this phone lets an app put a picture on the lock screen.
    //
    // A separate lock screen wallpaper only exists from Android 7 on, and a
    // managed device can have the whole thing switched off - in both cases
    // the settings screen leaves the section out rather than offering a
    // button that quietly does nothing.
    private fun supportsLockScreen(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        return try {
            val manager = WallpaperManager.getInstance(this)
            manager.isWallpaperSupported && manager.isSetWallpaperAllowed
        } catch (e: Exception) {
            false
        }
    }

    // Hands the picture at [path] to Android as the lock screen wallpaper.
    //
    // Streamed rather than decoded here: the system does the decoding and
    // the scaling to the screen it knows the size of, so a picture larger
    // than this process could hold in memory is still fine.
    private fun setLockScreen(path: String): Boolean {
        if (!supportsLockScreen()) return false
        return try {
            val file = File(path)
            if (!file.exists()) {
                false
            } else {
                FileInputStream(file).use { stream ->
                    WallpaperManager.getInstance(this).setStream(
                        stream,
                        null,
                        true,
                        WallpaperManager.FLAG_LOCK,
                    )
                }
                true
            }
        } catch (e: Throwable) {
            // Throwable, not Exception: a picture too big lands here as an
            // OutOfMemoryError on some OEM builds, and a lock screen that
            // stayed as it was is not worth taking the launcher down for.
            false
        }
    }

    // Takes this app's picture off the lock screen, which puts Android back
    // to showing the system wallpaper there.
    private fun clearLockScreen(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        return try {
            WallpaperManager.getInstance(this).clear(WallpaperManager.FLAG_LOCK)
            true
        } catch (e: Throwable) {
            false
        }
    }

    private fun canInstallApks(): Boolean {
        // The permission only exists from Android 8 on; below that any app
        // could hand a file to the installer.
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    // Hands a downloaded APK to Android's own installer. The file lives in
    // this app's cache dir, so the installer - a different app - can only
    // read it through the FileProvider plus a one-off read grant.
    private fun installApk(path: String): Boolean {
        return try {
            val file = File(path)
            if (!file.exists()) return false
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun installedVersion(): Map<String, Any?> {
        val info = packageManager.getPackageInfo(packageName, 0)
        val code =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
        return mapOf(
            "versionName" to (info.versionName ?: ""),
            "versionCode" to code,
        )
    }

    // Only what a bug report needs to be readable at the other end: which
    // phone, and which Android. Nothing here identifies the device - these
    // are the same values for every phone of that model.
    private fun deviceInfo(): Map<String, Any?> {
        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "androidRelease" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
        )
    }

    private fun batteryInfo(): Map<String, Any?> {
        // A sticky broadcast - registering for it with a null receiver hands
        // back the last one immediately, so this reads as a plain
        // synchronous query instead of an actual broadcast subscription.
        val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val percent = if (level >= 0 && scale > 0) level * 100 / scale else -1
        val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val charging =
            status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
        return mapOf("percent" to percent, "charging" to charging)
    }

    private fun storageInfo(): Map<String, Any?> {
        // filesDir sits on the internal storage partition, so its free/total
        // space is the device's own, not some per-app quota.
        return mapOf(
            "freeBytes" to filesDir.freeSpace,
            "totalBytes" to filesDir.totalSpace,
        )
    }

    private fun connectionType(): String {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = cm.activeNetwork ?: return "none"
        val caps = cm.getNetworkCapabilities(network) ?: return "none"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
    }

    private fun hasStepsPermission(): Boolean =
        ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACTIVITY_RECOGNITION,
        ) == PackageManager.PERMISSION_GRANTED

    // The step counter sensor only reports on change, not on demand - this
    // registers a listener just long enough to catch the next (usually
    // near-immediate) reading, then drops it again. A timeout answers with
    // null instead of hanging forever if the device never fires one (no
    // sensor, or one that's stuck).
    private fun readStepCounter(result: MethodChannel.Result) {
        if (!hasStepsPermission()) {
            result.success(null)
            return
        }
        val sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        val sensor = sensorManager.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)
        if (sensor == null) {
            result.success(null)
            return
        }
        var answered = false
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                if (answered) return
                answered = true
                sensorManager.unregisterListener(this)
                result.success(event.values[0].toInt())
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        sensorManager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_NORMAL)
        Handler(Looper.getMainLooper()).postDelayed({
            if (!answered) {
                answered = true
                sensorManager.unregisterListener(listener)
                result.success(null)
            }
        }, 3000)
    }

    private fun hasUsageAccess(): Boolean {
        val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        val mode =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appOps.unsafeCheckOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    Process.myUid(),
                    packageName,
                )
            } else {
                @Suppress("DEPRECATION")
                appOps.checkOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    Process.myUid(),
                    packageName,
                )
            }
        return mode == AppOpsManager.MODE_ALLOWED
    }

    // Returns the package alongside the label: the Dart side hides apps that
    // are in the secret folder, and it can only match those by package name.
    private fun mostUsedAppToday(): Map<String, Any?>? {
        if (!hasUsageAccess()) return null
        val usm = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val end = System.currentTimeMillis()
        val midnight =
            Calendar.getInstance().apply {
                set(Calendar.HOUR_OF_DAY, 0)
                set(Calendar.MINUTE, 0)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
            }
        val top =
            usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, midnight.timeInMillis, end)
                ?.filter { it.totalTimeInForeground > 0 && it.packageName != packageName }
                ?.maxByOrNull { it.totalTimeInForeground }
                ?: return null
        val label =
            try {
                val appInfo = packageManager.getApplicationInfo(top.packageName, 0)
                packageManager.getApplicationLabel(appInfo).toString()
            } catch (e: Exception) {
                top.packageName
            }
        return mapOf(
            "package" to top.packageName,
            "name" to label,
        )
    }

    private fun exportAndShare(json: String): Boolean {
        return try {
            val backupDir = File(filesDir, "backup")
            if (!backupDir.exists()) backupDir.mkdirs()
            val file = File(backupDir, "hanneslauncher_backup.json")
            file.writeText(json)
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(intent, null))
            true
        } catch (e: Exception) {
            false
        }
    }

    // Where the automatic snapshots go: the shared Downloads folder, under a
    // subfolder of our own.
    //
    // The app's own filesDir would be the obvious place and is the wrong one.
    // Everything in there is deleted with the app, and "the app is gone" is
    // exactly the situation a backup exists for - an uninstall, or an APK
    // that refuses to install over the old one because it was signed with
    // another key, which is how this launcher actually gets updated. A copy
    // that dies with the thing it protects protects nothing.
    //
    // Downloads needs no permission for files we put there ourselves on any
    // Android this app runs on, and it survives the uninstall.
    private val backupFolderName = "hanneslauncher"

    private fun backupCollection(): Uri =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        } else {
            MediaStore.Files.getContentUri("external")
        }

    // Android 9 and older, where MediaStore will not take a file of ours
    // without WRITE_EXTERNAL_STORAGE.
    //
    // This app's own external directory rather than the public Downloads
    // folder, because the public one would mean asking for a storage
    // permission - and a launcher that opens with a permission dialog about
    // a backup nobody asked for is a launcher that gets the backup switched
    // off. The trade is real and worth naming: this folder is deleted with
    // the app, so on those versions a snapshot survives an update but not an
    // uninstall. It is reachable over USB either way, which is where a copy
    // would be taken from before a deliberate uninstall.
    private fun legacyBackupDir(): File =
        File(
            getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir,
            backupFolderName,
        )

    // Finds an existing snapshot by file name, so writing the same name twice
    // replaces it instead of leaving "backup (1).json" behind. The rotation in
    // auto_backup_service.dart owns the naming and counts on that.
    private fun findDownload(name: String): Uri? {
        return try {
            contentResolver.query(
                backupCollection(),
                arrayOf(MediaStore.MediaColumns._ID),
                MediaStore.MediaColumns.DISPLAY_NAME + " = ? AND " +
                    MediaStore.MediaColumns.RELATIVE_PATH + " LIKE ?",
                arrayOf(name, "%" + backupFolderName + "%"),
                null,
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                ContentUris.withAppendedId(backupCollection(), cursor.getLong(0))
            }
        } catch (e: Exception) {
            null
        }
    }

    private fun saveToDownloads(name: String, json: String): String? {
        return try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                val dir = legacyBackupDir()
                if (!dir.exists()) dir.mkdirs()
                val file = File(dir, name)
                file.writeText(json)
                return file.absolutePath
            }
            val existing = findDownload(name)
            val uri = existing ?: contentResolver.insert(
                backupCollection(),
                ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                    put(MediaStore.MediaColumns.MIME_TYPE, "application/json")
                    put(
                        MediaStore.MediaColumns.RELATIVE_PATH,
                        Environment.DIRECTORY_DOWNLOADS + "/" + backupFolderName,
                    )
                },
            ) ?: return null
            // Truncating mode on purpose: reopening an existing row for
            // writing leaves whatever was longer than the new content sitting
            // at the end, and a backup with JSON glued to the tail of an
            // older, larger one parses as neither.
            contentResolver.openOutputStream(uri, "wt")?.use {
                it.write(json.toByteArray())
            } ?: return null
            uri.toString()
        } catch (e: Exception) {
            null
        }
    }

    // Every snapshot in that folder, newest first: name, size, and when it was
    // written. The contents are left alone - listing twenty backups would
    // otherwise mean reading twenty documents for a screen that shows dates.
    private fun listDownloadBackups(): List<Map<String, Any?>> {
        return try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                return (legacyBackupDir().listFiles() ?: emptyArray())
                    .filter { it.isFile && it.name.endsWith(".json") }
                    .sortedByDescending { it.lastModified() }
                    .map {
                        mapOf(
                            "name" to it.name,
                            "bytes" to it.length(),
                            "modifiedAt" to it.lastModified(),
                        )
                    }
            }
            val rows = mutableListOf<Map<String, Any?>>()
            contentResolver.query(
                backupCollection(),
                arrayOf(
                    MediaStore.MediaColumns.DISPLAY_NAME,
                    MediaStore.MediaColumns.SIZE,
                    MediaStore.MediaColumns.DATE_MODIFIED,
                ),
                MediaStore.MediaColumns.RELATIVE_PATH + " LIKE ?",
                arrayOf("%" + backupFolderName + "%"),
                MediaStore.MediaColumns.DATE_MODIFIED + " DESC",
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val name = cursor.getString(0) ?: continue
                    if (!name.endsWith(".json")) continue
                    rows.add(
                        mapOf(
                            "name" to name,
                            "bytes" to cursor.getLong(1),
                            // MediaStore counts in seconds, the rest of the
                            // app in milliseconds.
                            "modifiedAt" to cursor.getLong(2) * 1000L,
                        )
                    )
                }
            }
            rows
        } catch (e: Exception) {
            emptyList()
        }
    }

    private fun readDownloadBackup(name: String): String? {
        return try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                val file = File(legacyBackupDir(), name)
                return if (file.exists()) file.readText() else null
            }
            val uri = findDownload(name) ?: return null
            contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
        } catch (e: Exception) {
            null
        }
    }

    private fun deleteDownloadBackup(name: String): Boolean {
        return try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                return File(legacyBackupDir(), name).delete()
            }
            val uri = findDownload(name) ?: return false
            contentResolver.delete(uri, null, null) > 0
        } catch (e: Exception) {
            false
        }
    }

    // Hands one already-written snapshot to the share sheet, so a file the app
    // wrote by itself can still be sent somewhere off the phone.
    private fun shareLocalFile(path: String): Boolean {
        return try {
            val uri = if (path.startsWith("content://")) {
                Uri.parse(path)
            } else {
                FileProvider.getUriForFile(this, packageName + ".fileprovider", File(path))
            }
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(intent, null))
            true
        } catch (e: Exception) {
            false
        }
    }

    private var packagesChannel: MethodChannel? = null

    // Set when a package changed before Dart was listening - during a cold
    // start, or while the engine was being rebuilt. Handed over by "ready".
    private var pendingPackageChange = false

    // ACTION_PACKAGE_* cannot be declared in the manifest since Android 8;
    // a receiver registered by a running process still gets them, which is
    // all a launcher needs - if the process was gone, it reads the full list
    // when it starts again anyway.
    private val packageReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            // REPLACED arrives alongside REMOVED+ADDED for an update; all
            // three mean the same thing here, and the debounce on the Dart
            // side collapses them into one reload.
            if (action != Intent.ACTION_PACKAGE_ADDED &&
                action != Intent.ACTION_PACKAGE_REMOVED &&
                action != Intent.ACTION_PACKAGE_REPLACED &&
                action != Intent.ACTION_PACKAGE_CHANGED
            ) {
                return
            }
            val channel = packagesChannel
            if (channel == null) {
                pendingPackageChange = true
                return
            }
            // Deliberately without the package name. Which one changed is
            // not enough to update the list correctly anyway - a rename, a
            // new icon and a new launchable activity all arrive as
            // "changed" - so the answer is always to re-read. Sending it
            // would only be one more route by which a package name reaches
            // Dart outside the entries controller, and that is the route the
            // secret folder depends on there being only one of.
            channel.invokeMethod("packagesChanged", null)
        }
    }

    private fun registerPackageReceiver() {
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addAction(Intent.ACTION_PACKAGE_REPLACED)
            addAction(Intent.ACTION_PACKAGE_CHANGED)
            // Without this the filter matches nothing: every one of these
            // carries the package as a package: uri.
            addDataScheme("package")
        }
        try {
            registerReceiver(packageReceiver, filter)
        } catch (e: Exception) {
            // A phone that refuses the registration falls back to the old
            // behaviour on the Dart side, which still reloads on resume when
            // it has heard nothing.
        }
    }

    private var launchChannel: MethodChannel? = null

    // The rectangle the tap came from, in screen pixels, or null when the
    // caller had none to give (a drawn shape, a panel block off screen).
    private fun sourceBoundsOf(call: io.flutter.plugin.common.MethodCall): Rect? {
        val left = call.argument<Double>("left") ?: return null
        val top = call.argument<Double>("top") ?: return null
        val width = call.argument<Double>("width") ?: return null
        val height = call.argument<Double>("height") ?: return null
        if (width <= 0 || height <= 0) return null
        return Rect(
            left.toInt(),
            top.toInt(),
            (left + width).toInt(),
            (top + height).toInt(),
        )
    }

    // The opening animation picked in the design settings (AppOpenAnimation
    // on the Dart side), turned into the one thing Android lets a launcher
    // hand over: a rectangle to grow or reveal the app from. A launcher's own
    // XML animations are ignored for anything opening in a new task since
    // Android 12, so the variety has to come from the rectangle alone.
    //
    // From an icon it is makeScaleUpAnimation, not makeClipRevealAnimation:
    // an icon is small and square and the app is the whole screen, so growing
    // the window out of it reads as the same object getting bigger. A clip
    // reveal wipes the app in from that corner instead, which at icon size
    // looks like a glitch. From a strip as wide as a whole screen edge the
    // same reveal is a clean wipe from that edge, which is what the edge
    // choices use it for.
    private fun animationFor(bounds: Rect?, style: String?): Bundle? {
        val root = window?.decorView ?: return null
        val width = root.width
        val height = root.height
        if (width <= 0 || height <= 0) return null
        val edgeY = height / 12
        val edgeX = width / 8
        val dot = minOf(width, height) / 5
        return try {
            when (style) {
                "system" -> null
                "center" -> scaleUpFrom(
                    root,
                    Rect(
                        (width - dot) / 2,
                        (height - dot) / 2,
                        (width + dot) / 2,
                        (height + dot) / 2,
                    ),
                )
                "bottom" -> revealFrom(root, Rect(0, height - edgeY, width, height))
                "top" -> revealFrom(root, Rect(0, 0, width, edgeY))
                "left" -> revealFrom(root, Rect(0, 0, edgeX, height))
                "right" -> revealFrom(root, Rect(width - edgeX, 0, width, height))
                // "icon", and anything this build does not know yet.
                else -> bounds?.let { scaleUpFrom(root, it) }
            }
        } catch (e: Exception) {
            // A phone that will not make one still has to start the app.
            null
        }
    }

    private fun scaleUpFrom(root: View, rect: Rect): Bundle =
        ActivityOptions.makeScaleUpAnimation(
            root,
            rect.left,
            rect.top,
            rect.width(),
            rect.height(),
        ).toBundle()

    private fun revealFrom(root: View, rect: Rect): Bundle =
        ActivityOptions.makeClipRevealAnimation(
            root,
            rect.left,
            rect.top,
            rect.width(),
            rect.height(),
        ).toBundle()

    private fun launchIntentFor(packageName: String): Intent? =
        packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
        }

    private fun launchPackage(
        packageName: String,
        bounds: Rect?,
        adjacent: Boolean,
        animation: String? = null,
    ): Boolean {
        val intent = launchIntentFor(packageName) ?: return false
        if (adjacent && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            intent.addFlags(Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
            intent.addFlags(Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        }
        // sourceBounds as well as the animation: some system animations and a
        // few apps read it to know where they were opened from.
        intent.sourceBounds = bounds
        return try {
            startActivity(intent, animationFor(bounds, animation))
            true
        } catch (e: Exception) {
            false
        }
    }

    // Two apps side by side. The first goes up on its own and the second is
    // asked for adjacent to it, which is the only order Android accepts:
    // there is nothing to be adjacent *to* until the first one is showing.
    //
    // The delay is the awkward part and cannot be avoided. The window manager
    // needs the first app to actually be up before it will split for the
    // second, and there is no callback for "it is up" available to a launcher
    // - so this waits a beat, which is long enough on every phone tried and
    // costs nothing but a moment if it was already enough.
    private fun launchPair(
        first: String,
        second: String,
        bounds: Rect?,
        animation: String?,
    ): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
            // No split screen: opening the first one alone is a better answer
            // than doing nothing, and it is what the entry says it does.
            return launchPackage(first, bounds, adjacent = false, animation)
        }
        if (launchIntentFor(second) == null) return false
        if (!launchPackage(first, bounds, adjacent = false, animation)) return false
        Handler(Looper.getMainLooper()).postDelayed({
            launchPackage(second, null, adjacent = true)
        }, 700)
        return true
    }

    // Pressing home while already home. Android delivers it here rather than
    // restarting the activity, so without this the launcher answers the home
    // button by doing nothing at all - the panel stays open, the app list
    // stays scrolled where it was. Everywhere else, home means "back to the
    // start", and the one app that is supposed to *be* the start was the one
    // app that ignored it.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == Intent.ACTION_MAIN &&
            intent.hasCategory(Intent.CATEGORY_HOME)
        ) {
            launchChannel?.invokeMethod("homePressed", null)
        }
    }

    // A widget only redraws while its host listens, and listening while
    // nothing is on screen would only wake the launcher for nothing.
    override fun onStart() {
        super.onStart()
        AppWidgets.startListening(this)
    }

    override fun onStop() {
        AppWidgets.stopListening(this)
        super.onStop()
    }

    override fun onDestroy() {
        // The runner keeps going without Flutter; it just stops reporting.
        if (SequenceRunner.channel === sequencesChannel) SequenceRunner.channel = null
        try {
            unregisterReceiver(packageReceiver)
        } catch (e: Exception) {
            // Never registered, or already gone.
        }
        try {
            unregisterReceiver(powerReceiver)
        } catch (e: Exception) {
            // Same.
        }
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (AppWidgets.onActivityResult(this, requestCode, resultCode)) return
        if (requestCode == importFileRequestCode) {
            val result = pendingImportResult
            pendingImportResult = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null) {
                result?.success(null)
                return
            }
            try {
                val text = contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                result?.success(text)
            } catch (e: Exception) {
                result?.success(null)
            }
        }
    }

    private fun startIfResolvable(intent: Intent): Boolean {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return if (packageManager.resolveActivity(intent, 0) != null) {
            startActivity(intent)
            true
        } else {
            false
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted =
            grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (requestCode == calendarPermissionRequestCode) {
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        } else if (requestCode == stepsPermissionRequestCode) {
            pendingStepsPermissionResult?.success(granted)
            pendingStepsPermissionResult = null
        } else if (requestCode == contactsPermissionRequestCode) {
            pendingContactsPermissionResult?.success(granted)
            pendingContactsPermissionResult = null
        }
    }

    private fun hasContactsPermission(): Boolean =
        ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_CONTACTS,
        ) == PackageManager.PERMISSION_GRANTED

    // Matches [query] against names and numbers alike - CONTENT_FILTER_URI
    // is what Android's own dialer search uses, so typing "mei" and typing
    // "0171" both land where the user expects.
    //
    // Only contacts that have a phone number can appear: the search goes
    // through the Phone table, which is also what makes a result callable
    // with one tap. A contact stored with nothing but an email is invisible
    // here.
    private fun searchContacts(
        query: String,
        limit: Int,
    ): List<Map<String, Any?>> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()

        val uri =
            Uri.withAppendedPath(
                ContactsContract.CommonDataKinds.Phone.CONTENT_FILTER_URI,
                Uri.encode(trimmed),
            )
        val projection =
            arrayOf(
                ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                ContactsContract.CommonDataKinds.Phone.NUMBER,
            )

        val hits = mutableListOf<Map<String, Any?>>()
        // One row per number, so somebody with a mobile and a landline comes
        // back twice. The first number wins - a search result list is not
        // the place to make the user pick which of the two it is.
        val seen = mutableSetOf<Long>()
        val cursor: Cursor? =
            contentResolver.query(
                uri,
                projection,
                null,
                null,
                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " ASC",
            )
        cursor?.use {
            while (it.moveToNext() && hits.size < limit) {
                val id = it.getLong(0)
                if (!seen.add(id)) continue
                hits.add(
                    mapOf(
                        "id" to id,
                        "name" to (it.getString(1) ?: ""),
                        "number" to (it.getString(2) ?: ""),
                    ),
                )
            }
        }
        return hits
    }

    // Nothing on the phone may answer the intent (a tablet with no dialer,
    // a contacts app that has been disabled), and that throws rather than
    // returning false.
    private fun startIntentSafely(intent: Intent): Boolean =
        try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (error: Exception) {
            false
        }

    private fun hasCalendarPermission(): Boolean =
        ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_CALENDAR,
        ) == PackageManager.PERMISSION_GRANTED

    private fun queryCalendars(): List<Map<String, Any?>> {
        val calendars = mutableListOf<Map<String, Any?>>()
        val projection =
            arrayOf(
                CalendarContract.Calendars._ID,
                CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
                CalendarContract.Calendars.ACCOUNT_NAME,
                CalendarContract.Calendars.CALENDAR_COLOR,
            )
        val cursor: Cursor? =
            contentResolver.query(CalendarContract.Calendars.CONTENT_URI, projection, null, null, null)
        cursor?.use {
            while (it.moveToNext()) {
                calendars.add(
                    mapOf(
                        "id" to it.getLong(0).toString(),
                        "name" to (it.getString(1) ?: ""),
                        "accountName" to it.getString(2),
                        "color" to if (it.isNull(3)) null else it.getInt(3),
                    ),
                )
            }
        }
        return calendars
    }

    // The Instances table (rather than Events) is what expands recurring
    // events into concrete occurrences inside [start]..[end], so a weekly
    // meeting shows up on every date it actually falls on.
    private fun queryEvents(
        calendarIds: Set<String>,
        start: Long,
        end: Long,
    ): List<Map<String, Any?>> {
        val events = mutableListOf<Map<String, Any?>>()
        val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
        ContentUris.appendId(builder, start)
        ContentUris.appendId(builder, end)
        val projection =
            arrayOf(
                CalendarContract.Instances.EVENT_ID,
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END,
                CalendarContract.Instances.ALL_DAY,
                CalendarContract.Instances.CALENDAR_ID,
                // The event's own color if it was given one, the calendar's
                // color otherwise - the same rule the real Calendar app
                // uses to color an event.
                CalendarContract.Instances.DISPLAY_COLOR,
            )
        val cursor: Cursor? = contentResolver.query(builder.build(), projection, null, null, null)
        cursor?.use {
            while (it.moveToNext()) {
                val calendarId = it.getLong(5).toString()
                // Filtered here rather than in the query itself - building
                // a safe "IN (...)" selection for an arbitrary-length list
                // buys nothing when the whole window is already a handful
                // of rows.
                if (calendarIds.isNotEmpty() && !calendarIds.contains(calendarId)) continue
                events.add(
                    mapOf(
                        "eventId" to it.getLong(0).toString(),
                        "title" to (it.getString(1) ?: ""),
                        "begin" to it.getLong(2),
                        "end" to it.getLong(3),
                        "allDay" to (it.getInt(4) != 0),
                        "calendarId" to calendarId,
                        "color" to if (it.isNull(6)) null else it.getInt(6),
                    ),
                )
            }
        }
        return events
    }
}
