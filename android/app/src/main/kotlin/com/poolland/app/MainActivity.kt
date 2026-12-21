package com.poolland.app

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Bundle
import android.os.SystemClock
import android.provider.MediaStore
import android.view.WindowManager
import java.io.File
import java.util.Locale
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Extends FlutterFragmentActivity rather than FlutterActivity because
 * androidx.biometric's BiometricPrompt, which local_auth uses, can only be
 * shown from a FragmentActivity. On a plain FlutterActivity every
 * authenticate() call fails with "The current Activity must be a
 * FragmentActivity".
 *
 * Bank SMS features are explicitly permission-gated. Inbox sync uses READ_SMS
 * only when the user requests a sync. Optional arrival alerts use RECEIVE_SMS
 * only after the user enables them; candidate matching stays on-device, and a
 * notification opens review without recording a transaction automatically.
 */
class MainActivity : FlutterFragmentActivity() {

    companion object {
        private const val PERMISSION_REQUEST_SOUND_STORAGE = 1018
        private const val REQUEST_PICK_NOTIFICATION_SOUND = 1019
        private const val PERMISSION_REQUEST_READ_SMS = 1020
        private const val PERMISSION_REQUEST_RECEIVE_SMS = 1021
        private const val SOUND_CHANNEL_NAME = "poolland/notification_sound"
        private const val SMS_CHANNEL_NAME = "poolland/sms"
        private const val RECORD_SALES_CHANNEL_NAME = "poolland/record_sales"
        private const val APP_TASK_CHANNEL_NAME = "poolland/app_task"
        private const val WINDOW_SECURITY_CHANNEL_NAME = "poolland/window_security"
        private const val CLOCK_CHANNEL_NAME = "poolland/clock"
        private const val WINDOW_SECURITY_PREFS = "poolland_window_security"
        private const val WINDOW_SECURITY_KEY = "flag_secure"
    }

    private var pendingSystemSoundResult: MethodChannel.Result? = null
    private var pendingSoundImport: PendingSoundImport? = null
    private var pendingSmsPermissionResult: MethodChannel.Result? = null
    private var pendingReceiveSmsPermissionResult: MethodChannel.Result? = null
    private var smsMethodChannel: MethodChannel? = null
    private var recordSalesMethodChannel: MethodChannel? = null

    // A warm record-sales link waiting for Dart's ack (or its
    // takePending call). Kept so a link that arrives before the Dart
    // handler is registered is delivered, not dropped.
    private var pendingRecordSalesLink: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // FLAG_SECURE follows the app PIN lock (see WindowSecurity in
        // Dart): secure while the lock is on, so screenshots, recordings,
        // and the recents thumbnail cannot expose the ledger; cleared
        // while it is off, so the owner can screenshot their own app.
        // The last value Dart reported is persisted and applied here,
        // before Dart runs. A fresh install defaults to secure until the
        // first sync reports the real lock state — fail closed, never a
        // capturable flash of a lock-enabled ledger at startup.
        val secure = getSharedPreferences(WINDOW_SECURITY_PREFS, MODE_PRIVATE)
            .getBoolean(WINDOW_SECURITY_KEY, true)
        applyWindowSecurity(secure)
        SmsArrivalPreferences.reassert(this)
    }

    private fun applyWindowSecurity(secure: Boolean) {
        if (secure) {
            window.setFlags(
                WindowManager.LayoutParams.FLAG_SECURE,
                WindowManager.LayoutParams.FLAG_SECURE,
            )
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    private data class PendingSoundImport(
        val name: String,
        val extension: String,
        val bytes: ByteArray,
        val result: MethodChannel.Result,
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            WINDOW_SECURITY_CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    // Missing/garbled argument fails closed.
                    val secure = call.argument<Boolean>("enabled") ?: true
                    getSharedPreferences(WINDOW_SECURITY_PREFS, MODE_PRIVATE)
                        .edit()
                        .putBoolean(WINDOW_SECURITY_KEY, secure)
                        .apply()
                    applyWindowSecurity(secure)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Time since boot for the PIN throttle: unlike the wall clock, the
        // user cannot move it forward to end a lockout early.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CLOCK_CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "elapsedRealtime" -> result.success(SystemClock.elapsedRealtime())
                else -> result.notImplemented()
            }
        }

        // Handing the screen back to the previous app after a
        // record-sales queue or a bank-SMS notification recording.
        // moveTaskToBack steps this task behind the previous one
        // (the panel manager, the previous app, or the launcher)
        // without destroying anything, exactly like pressing Home.
        // Dart decides when; this only performs the step.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            APP_TASK_CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "moveTaskToBack" -> {
                    val moved = moveTaskToBack(true)
                    if (!moved) {
                        // Root activity of its task with nowhere to
                        // step back to: finishing reveals whatever
                        // was in front before. Stored data is in
                        // Hive, untouched either way.
                        finish()
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SOUND_CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickSystemNotificationSound" -> pickSystemNotificationSound(call, result)
                "importNotificationSound" -> importNotificationSound(call, result)
                else -> result.notImplemented()
            }
        }

        val smsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SMS_CHANNEL_NAME,
        )
        smsMethodChannel = smsChannel
        smsChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "hasReadPermission" -> result.success(hasReadSmsPermission())
                "requestReadPermission" -> requestReadSmsPermission(result)
                "hasReceivePermission" -> result.success(hasReceiveSmsPermission())
                "requestReceivePermission" -> requestReceiveSmsPermission(result)
                "readInbox" -> readSmsInbox(call, result)
                "arrivalNotificationsEnabled" ->
                    result.success(SmsArrivalPreferences.isEnabled(this))
                "setArrivalNotificationsEnabled" ->
                    setArrivalNotificationsEnabled(call, result)
                "syncArrivalRules" -> syncArrivalRules(call, result)
                SmsArrivalContract.METHOD_TAKE_PENDING -> {
                    val payload = pendingSmsNotification(intent)
                    if (payload != null) clearPendingSmsNotification()
                    result.success(payload)
                }
                SmsArrivalContract.METHOD_ACK_PENDING ->
                    result.success(acknowledgePendingSmsNotification(call))
                "openAppSettings" -> openAppSettings(result)
                else -> result.notImplemented()
            }
        }

        // poolland://record-sales links. Only the URI string crosses
        // to Dart; parsing, deduplication, the PIN gate, and every
        // recording decision live there. A cold link stays on the
        // launch intent until Dart takes it (repository ready); a
        // warm link is pushed from onNewIntent and acked back.
        val recordSalesChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            RECORD_SALES_CHANNEL_NAME,
        )
        recordSalesMethodChannel = recordSalesChannel
        recordSalesChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "takePendingRecordSalesLink" -> {
                    val link = pendingRecordSalesLink
                        ?: recordSalesLink(intent)
                    if (link != null) clearRecordSalesLink(link)
                    result.success(link)
                }
                "ackRecordSalesLink" -> {
                    val link = call.arguments as? String
                    if (link != null) clearRecordSalesLink(link)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        recordSalesLink(intent)?.let { link ->
            pendingRecordSalesLink = link
            recordSalesMethodChannel?.invokeMethod("recordSalesLink", link)
        }
        val payload = pendingSmsNotification(intent) ?: return
        smsMethodChannel?.invokeMethod(
            SmsArrivalContract.METHOD_NOTIFICATION_TAPPED,
            payload,
        )
    }

    private fun hasReadSmsPermission(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            checkSelfPermission(Manifest.permission.READ_SMS) ==
            PackageManager.PERMISSION_GRANTED

    private fun hasReceiveSmsPermission(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            checkSelfPermission(Manifest.permission.RECEIVE_SMS) ==
            PackageManager.PERMISSION_GRANTED

    private fun requestReceiveSmsPermission(result: MethodChannel.Result) {
        if (hasReceiveSmsPermission()) {
            result.success(true)
            return
        }
        if (pendingReceiveSmsPermissionResult != null) {
            result.error(
                "receive_sms_permission_busy",
                "An incoming SMS permission request is already in progress.",
                null,
            )
            return
        }

        pendingReceiveSmsPermissionResult = result
        try {
            requestPermissions(
                arrayOf(Manifest.permission.RECEIVE_SMS),
                PERMISSION_REQUEST_RECEIVE_SMS,
            )
        } catch (error: Exception) {
            pendingReceiveSmsPermissionResult = null
            result.error(
                "receive_sms_permission_request_failed",
                error.message ?: "Could not request incoming SMS access.",
                null,
            )
        }
    }

    private fun setArrivalNotificationsEnabled(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val enabled = call.argument<Boolean>("enabled") ?: false
        if (enabled && !hasReceiveSmsPermission()) {
            result.error(
                "receive_sms_permission_denied",
                "RECEIVE_SMS permission has not been granted.",
                null,
            )
            return
        }
        if (enabled && Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            result.error(
                "notification_permission_denied",
                "Notification permission has not been granted.",
                null,
            )
            return
        }
        SmsArrivalPreferences.setEnabled(this, enabled)
        result.success(true)
    }

    private fun syncArrivalRules(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val senderHints = call.argument<List<String>>("senderHints")
            .orEmpty()
            .map { it.trim() }
            .filter { it.isNotEmpty() }
        val bodyHints = call.argument<List<String>>("bodyHints")
            .orEmpty()
            .map { it.trim() }
            .filter { it.isNotEmpty() }
        SmsArrivalPreferences.updateRules(this, senderHints, bodyHints)
        result.success(null)
    }

    // MainActivity is exported (launcher), so any app can send it
    // ACTION_OPEN_REVIEW. The payload is therefore never read from the
    // intent: only a random token is, and the SMS is looked up in the
    // receiver's app-private store. An unknown token (a forged intent) is
    // ignored, so no other app can plant a "bank" SMS in the review queue.
    private fun pendingSmsNotification(source: Intent?): Map<String, Any>? {
        if (source?.action != SmsArrivalContract.ACTION_OPEN_REVIEW) return null
        val token = source.getStringExtra(SmsArrivalContract.EXTRA_TOKEN)
        val payload = SmsArrivalPayloads.load(this, token) ?: return null
        return mapOf(
            "id" to "arrival-${payload.date}-${payload.body.hashCode()}",
            "address" to payload.address,
            "body" to payload.body,
            "date" to payload.date,
        )
    }

    private fun clearPendingSmsNotification() {
        val current = intent ?: return
        if (current.action != SmsArrivalContract.ACTION_OPEN_REVIEW) return
        SmsArrivalPayloads.remove(
            this,
            current.getStringExtra(SmsArrivalContract.EXTRA_TOKEN),
        )
        current.action = null
        current.removeExtra(SmsArrivalContract.EXTRA_TOKEN)
    }

    private fun acknowledgePendingSmsNotification(call: MethodCall): Boolean {
        val expectedAddress = call.argument<String>("address") ?: return false
        val expectedBody = call.argument<String>("body") ?: return false
        val expectedDate = call.argument<Number>("date")?.toLong() ?: return false
        val current = pendingSmsNotification(intent) ?: return false
        if (current["address"] != expectedAddress ||
            current["body"] != expectedBody ||
            current["date"] != expectedDate
        ) {
            return false
        }
        clearPendingSmsNotification()
        return true
    }

    // The record-sales URI an intent carries, or null. The manifest
    // intent filter already restricts delivery to this scheme/host;
    // checking again keeps a stray explicit intent from feeding Dart
    // something that is not a contract link at all.
    private fun recordSalesLink(source: Intent?): String? {
        if (source?.action != Intent.ACTION_VIEW) return null
        val data = source.data ?: return null
        if (data.scheme != "poolland" || data.host != "record-sales") {
            return null
        }
        return data.toString()
    }

    // Drop a delivered link so the same intent is never handed over
    // twice. Only the matching link is cleared: a newer link that
    // arrived in the meantime stays pending.
    private fun clearRecordSalesLink(link: String) {
        if (pendingRecordSalesLink == link) pendingRecordSalesLink = null
        val current = intent ?: return
        if (recordSalesLink(current) == link) {
            current.action = null
            current.data = null
        }
    }

    private fun requestReadSmsPermission(result: MethodChannel.Result) {
        if (hasReadSmsPermission()) {
            result.success(true)
            return
        }
        if (pendingSmsPermissionResult != null) {
            result.error(
                "sms_permission_busy",
                "An SMS permission request is already in progress.",
                null,
            )
            return
        }

        pendingSmsPermissionResult = result
        try {
            requestPermissions(
                arrayOf(Manifest.permission.READ_SMS),
                PERMISSION_REQUEST_READ_SMS,
            )
        } catch (error: Exception) {
            pendingSmsPermissionResult = null
            result.error(
                "sms_permission_request_failed",
                error.message ?: "Could not request SMS access.",
                null,
            )
        }
    }

    private fun readSmsInbox(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (!hasReadSmsPermission()) {
            result.error(
                "sms_permission_denied",
                "READ_SMS permission has not been granted.",
                null,
            )
            return
        }

        val senderHints = call.argument<List<String>>("senderHints")
        val bodyHints = call.argument<List<String>>("bodyHints")
        // With hints, only bank messages are returned and the whole window
        // is walked; without them (older Dart side), the old newest-N read.
        val filtered = senderHints != null || bodyHints != null
        val requestedLimit = call.argument<Int>("limit") ?: 500
        val limit = requestedLimit.coerceIn(1, if (filtered) 2000 else 1000)
        val sinceMillis = call.argument<Number>("sinceMillis")?.toLong()
            ?: System.currentTimeMillis() - 30L * 24 * 60 * 60 * 1000
        val senderHintSet = senderHints.orEmpty().toSet()
        val bodyHintSet = bodyHints.orEmpty().toSet()

        // Inbox queries can touch hundreds of provider rows; keep that work
        // off the UI thread. Only the bounded recent window is returned to Dart.
        Thread {
            try {
                val messages = mutableListOf<Map<String, Any>>()
                val cursor = contentResolver.query(
                    Uri.parse("content://sms/inbox"),
                    arrayOf("_id", "address", "body", "date"),
                    "date >= ?",
                    arrayOf(sinceMillis.toString()),
                    "date DESC",
                )
                var truncated = false
                cursor?.use { rows ->
                    val idColumn = rows.getColumnIndexOrThrow("_id")
                    val addressColumn = rows.getColumnIndexOrThrow("address")
                    val bodyColumn = rows.getColumnIndexOrThrow("body")
                    val dateColumn = rows.getColumnIndexOrThrow("date")
                    while (rows.moveToNext()) {
                        val body = rows.getString(bodyColumn).orEmpty()
                        if (body.isBlank()) continue
                        val address = rows.getString(addressColumn).orEmpty()
                        if (filtered &&
                            !SmsCandidateDetector.matchesBankRule(
                                address,
                                body,
                                senderHintSet,
                                bodyHintSet,
                            )
                        ) {
                            continue
                        }
                        if (messages.size >= limit) {
                            truncated = true
                            break
                        }
                        messages.add(
                            mapOf(
                                "id" to rows.getLong(idColumn).toString(),
                                "address" to address,
                                "body" to body,
                                "date" to rows.getLong(dateColumn),
                            ),
                        )
                    }
                }
                if (filtered) {
                    val payload = mapOf(
                        "messages" to messages,
                        "truncated" to truncated,
                    )
                    runOnUiThread { result.success(payload) }
                } else {
                    runOnUiThread { result.success(messages) }
                }
            } catch (_: SecurityException) {
                runOnUiThread {
                    result.error(
                        "sms_permission_denied",
                        "Android did not allow access to the SMS inbox.",
                        null,
                    )
                }
            } catch (_: Exception) {
                runOnUiThread {
                    result.error(
                        "sms_read_failed",
                        "Could not read recent SMS messages.",
                        null,
                    )
                }
            }
        }.start()
    }

    private fun openAppSettings(result: MethodChannel.Result) {
        try {
            val intent = Intent(
                android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", packageName, null),
            )
            startActivity(intent)
            result.success(null)
        } catch (error: Exception) {
            result.error(
                "app_settings_unavailable",
                error.message ?: "Could not open app settings.",
                null,
            )
        }
    }

    private fun pickSystemNotificationSound(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (pendingSystemSoundResult != null) {
            result.error("sound_picker_busy", "A sound picker is already open.", null)
            return
        }
        val intent = Intent(RingtoneManager.ACTION_RINGTONE_PICKER).apply {
            putExtra(
                RingtoneManager.EXTRA_RINGTONE_TYPE,
                RingtoneManager.TYPE_NOTIFICATION,
            )
            putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, true)
            putExtra(
                RingtoneManager.EXTRA_RINGTONE_DEFAULT_URI,
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
            )
            putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
            call.argument<String>("existingUri")?.takeIf { it.isNotBlank() }?.let {
                putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, Uri.parse(it))
            }
        }
        pendingSystemSoundResult = result
        try {
            startActivityForResult(intent, REQUEST_PICK_NOTIFICATION_SOUND)
        } catch (error: Exception) {
            pendingSystemSoundResult = null
            result.error("sound_picker_unavailable", error.message, null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PICK_NOTIFICATION_SOUND) return

        val pending = pendingSystemSoundResult ?: return
        pendingSystemSoundResult = null
        if (resultCode != Activity.RESULT_OK) {
            pending.success(null)
            return
        }

        val selectedUri = if (Build.VERSION.SDK_INT >= 33) {
            data?.getParcelableExtra(
                RingtoneManager.EXTRA_RINGTONE_PICKED_URI,
                Uri::class.java,
            )
        } else {
            data?.getParcelableExtra<Uri>(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
        }
        val defaultUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        if (selectedUri == null || selectedUri == defaultUri) {
            pending.success(mapOf("uri" to null, "name" to null))
            return
        }

        val title = try {
            RingtoneManager.getRingtone(this, selectedUri)?.getTitle(this)
        } catch (_: Exception) {
            null
        }
        pending.success(
            mapOf(
                "uri" to selectedUri.toString(),
                "name" to (title ?: selectedUri.lastPathSegment ?: "Notification sound"),
            ),
        )
    }

    private fun importNotificationSound(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val name = call.argument<String>("name") ?: "notification-sound"
        val extension = call.argument<String>("extension")
            ?.lowercase(Locale.ROOT)
            ?.trim()
            .orEmpty()
        val bytes = call.argument<ByteArray>("bytes")
        if (bytes == null || bytes.isEmpty() || bytes.size > 10 * 1024 * 1024) {
            result.error(
                "invalid_sound_file",
                "The audio file is empty or too large.",
                null,
            )
            return
        }
        if (extension !in setOf("aac", "flac", "m4a", "mp3", "ogg", "wav")) {
            result.error(
                "unsupported_sound_file",
                "Unsupported audio format.",
                null,
            )
            return
        }

        val pending = PendingSoundImport(name, extension, bytes, result)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingSoundImport != null) {
                result.error("sound_import_busy", "An audio import is already in progress.", null)
                return
            }
            pendingSoundImport = pending
            requestPermissions(
                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                PERMISSION_REQUEST_SOUND_STORAGE,
            )
            return
        }
        finishSoundImport(pending)
    }

    private fun finishSoundImport(pending: PendingSoundImport) {
        try {
            val uri = writeNotificationSound(
                pending.name,
                pending.extension,
                pending.bytes,
            )
            pending.result.success(mapOf("uri" to uri.toString()))
        } catch (error: Exception) {
            pending.result.error(
                "sound_import_failed",
                error.message ?: "Could not import the audio file.",
                null,
            )
        }
    }

    private fun writeNotificationSound(
        originalName: String,
        extension: String,
        bytes: ByteArray,
    ): Uri {
        val originalBase = originalName.substringAfterLast('/').substringAfterLast('\\')
        val baseName = originalBase.substringBeforeLast('.', originalBase)
            .replace(Regex("[^A-Za-z0-9_-]"), "_")
            .take(48)
            .ifBlank { "sound" }
        val displayName = "poolland_${System.currentTimeMillis()}_${baseName}.$extension"
        val mimeType = when (extension) {
            "aac" -> "audio/aac"
            "flac" -> "audio/flac"
            "m4a" -> "audio/mp4"
            "mp3" -> "audio/mpeg"
            "ogg" -> "audio/ogg"
            "wav" -> "audio/wav"
            else -> "application/octet-stream"
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH,
                    "${Environment.DIRECTORY_NOTIFICATIONS}/Poolland")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
                put(MediaStore.Audio.AudioColumns.IS_NOTIFICATION, 1)
            }
            val uri = contentResolver.insert(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                values,
            ) ?: throw IllegalStateException("Could not create the notification audio file.")
            try {
                contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                    ?: throw IllegalStateException("Could not write the notification audio file.")
                val completed = ContentValues().apply {
                    put(MediaStore.MediaColumns.IS_PENDING, 0)
                }
                contentResolver.update(uri, completed, null, null)
            } catch (error: Exception) {
                contentResolver.delete(uri, null, null)
                throw error
            }
            return uri
        }

        @Suppress("DEPRECATION")
        val directory = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_NOTIFICATIONS),
            "Poolland",
        )
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Could not create the notifications folder.")
        }
        @Suppress("DEPRECATION")
        val file = File(directory, displayName)
        file.writeBytes(bytes)
        val values = ContentValues().apply {
            put(MediaStore.Audio.Media.DATA, file.absolutePath)
            put(MediaStore.Audio.Media.DISPLAY_NAME, displayName)
            put(MediaStore.Audio.Media.TITLE, baseName)
            put(MediaStore.Audio.Media.MIME_TYPE, mimeType)
            put(MediaStore.Audio.AudioColumns.IS_NOTIFICATION, 1)
            put(MediaStore.Audio.AudioColumns.IS_MUSIC, 0)
        }
        return contentResolver.insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("Could not register the notification audio file.")
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST_READ_SMS) {
            val pending = pendingSmsPermissionResult
            pendingSmsPermissionResult = null
            pending?.success(
                grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED,
            )
            return
        }
        if (requestCode == PERMISSION_REQUEST_RECEIVE_SMS) {
            val pending = pendingReceiveSmsPermissionResult
            pendingReceiveSmsPermissionResult = null
            pending?.success(
                grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED,
            )
            return
        }
        if (requestCode != PERMISSION_REQUEST_SOUND_STORAGE) return

        val pending = pendingSoundImport
        pendingSoundImport = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            pending?.let(::finishSoundImport)
        } else {
            pending?.result?.error(
                "sound_storage_permission_denied",
                "Storage permission is required to import an audio file.",
                null,
            )
        }
    }
}
