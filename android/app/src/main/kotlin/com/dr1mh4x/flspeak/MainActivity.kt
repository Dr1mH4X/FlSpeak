package com.dr1mh4x.flspeak

import android.Manifest
import android.app.PictureInPictureParams
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import android.util.Log
import android.util.Rational
import android.view.WindowManager
import android.webkit.MimeTypeMap
import com.cloudwebrtc.webrtc.audio.AudioSwitchManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale

class MainActivity : FlutterActivity() {
    companion object {
        private const val LOG_TAG = "FlSpeakMainActivity"
        private const val MIC_PERMISSION_REQUEST_CODE = 1001
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 1002
        private val DEFAULT_PIP_ASPECT_RATIO = Rational(16, 9)
        private val MIN_PIP_RATIONAL = Rational(100, 239)
        private val MAX_PIP_RATIONAL = Rational(239, 100)

        init {
            System.loadLibrary("flspeak_ffi")
        }
    }

    private class PendingSessionSync(
        val result: MethodChannel.Result,
        var requestId: Long? = null,
    )

    private var dnsCallback: ConnectivityManager.NetworkCallback? = null
    private var audioRouteController: AndroidAudioRouteController? = null
    private var filesChannel: MethodChannel? = null
    private var networkDnsChannel: MethodChannel? = null
    private var networkDnsEventsChannel: EventChannel? = null
    private var audioPermissionsChannel: MethodChannel? = null
    private var audioRoutingChannel: MethodChannel? = null
    private var appLifecycleChannel: MethodChannel? = null
    private var sessionServiceChannel: MethodChannel? = null
    private var sessionServiceActionsChannel: EventChannel? = null
    private var pendingMicPermissionResult: MethodChannel.Result? = null
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null
    private val pendingSessionSyncs = mutableSetOf<PendingSessionSync>()
    private var sessionActionSink: EventChannel.EventSink? = null
    private var sessionActionListener: ((String) -> Unit)? = null
    private var pipEnabled = false
    private var pipAspectWidth: Int? = null
    private var pipAspectHeight: Int? = null

    private external fun nativeInitAndroidContext(context: Context)
    private external fun nativeInitAndroidKeyStore(keyStore: AndroidSecretKeyStore)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        nativeInitAndroidContext(applicationContext)
        nativeInitAndroidKeyStore(AndroidSecretKeyStore())
        // FlSpeak owns voice audio through Rust cpal/AAudio; disable flutter_webrtc's
        // AudioSwitch so WebRTC never steals audio focus, enters MODE_IN_COMMUNICATION,
        // or switches Bluetooth headsets into SCO mode.
        AudioSwitchManager.setAudioSessionManagementEnabled(false)
        super.configureFlutterEngine(flutterEngine)
        audioRouteController?.release()
        audioRouteController =
            AndroidAudioRouteController(
                this,
                onDevicesChanged = {
                    audioRoutingChannel?.invokeMethod("onAudioDevicesChanged", null)
                },
            ).also { controller ->
                controller.applyMediaDefaults()
            }
        registerFilesChannel(flutterEngine)
        registerNetworkDnsChannels(flutterEngine)
        registerAudioPermissionChannel(flutterEngine)
        registerAudioRoutingChannel(flutterEngine)
        registerAppLifecycleChannel(flutterEngine)
        registerSessionServiceChannels(flutterEngine)
    }

    override fun onDestroy() {
        audioRouteController?.release()
        audioRouteController = null
        clearPlatformChannels()
        pendingMicPermissionResult?.success("denied")
        pendingMicPermissionResult = null
        pendingNotificationPermissionResult?.success(false)
        pendingNotificationPermissionResult = null
        val pendingSyncs = pendingSessionSyncs.toList()
        pendingSessionSyncs.clear()
        for (pending in pendingSyncs) {
            pending.requestId?.let { FlSpeakSessionService.cancelSync(it) }
            pending.result.success(false)
        }
        sessionActionSink = null
        sessionActionListener?.let { FlSpeakSessionService.clearActionListener(it) }
        sessionActionListener = null
        unregisterDnsCallback()
        window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.onDestroy()
    }

    private fun clearPlatformChannels() {
        pipEnabled = false
        pipAspectWidth = null
        pipAspectHeight = null
        filesChannel?.setMethodCallHandler(null)
        filesChannel = null
        networkDnsChannel?.setMethodCallHandler(null)
        networkDnsChannel = null
        networkDnsEventsChannel?.setStreamHandler(null)
        networkDnsEventsChannel = null
        audioPermissionsChannel?.setMethodCallHandler(null)
        audioPermissionsChannel = null
        audioRoutingChannel?.setMethodCallHandler(null)
        audioRoutingChannel = null
        appLifecycleChannel?.setMethodCallHandler(null)
        appLifecycleChannel = null
        sessionServiceChannel?.setMethodCallHandler(null)
        sessionServiceChannel = null
        sessionServiceActionsChannel?.setStreamHandler(null)
        sessionServiceActionsChannel = null
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return
        }
        if (
            !isPictureInPictureSupported() ||
                !pipEnabled ||
                isInPictureInPictureMode ||
                isFinishing ||
                isDestroyed
        ) {
            return
        }
        try {
            if (!enterPictureInPictureMode(buildPipParams())) {
                Log.w(LOG_TAG, "Picture-in-picture entry was declined")
            }
        } catch (error: IllegalArgumentException) {
            Log.w(LOG_TAG, "Invalid picture-in-picture params", error)
        } catch (error: IllegalStateException) {
            Log.w(LOG_TAG, "Failed to enter picture-in-picture mode", error)
        } catch (error: UnsupportedOperationException) {
            Log.w(LOG_TAG, "Picture-in-picture mode is unsupported", error)
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        appLifecycleChannel?.invokeMethod(
            "onPictureInPictureModeChanged",
            isInPictureInPictureMode,
        )
    }

    private fun isPictureInPictureSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun resolvePipAspectRatio(width: Int?, height: Int?): Rational {
        if (width == null || height == null || width <= 0 || height <= 0) {
            return DEFAULT_PIP_ASPECT_RATIO
        }
        val w = width.toLong()
        val h = height.toLong()
        return when {
            w * 239L < h * 100L -> MIN_PIP_RATIONAL
            w * 100L > h * 239L -> MAX_PIP_RATIONAL
            else -> Rational(width, height)
        }
    }

    private fun buildPipParams(): PictureInPictureParams {
        val builder =
            PictureInPictureParams.Builder()
                .setAspectRatio(resolvePipAspectRatio(pipAspectWidth, pipAspectHeight))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(pipEnabled)
        }
        return builder.build()
    }

    private fun updatePictureInPictureParams() {
        if (!isPictureInPictureSupported() || isFinishing || isDestroyed) {
            return
        }
        // On API 26-30, entry passes params from onUserLeaveHint(); only update live
        // params while already inside PiP to avoid unnecessary calls on older ROMs.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S && !isInPictureInPictureMode) {
            return
        }
        try {
            setPictureInPictureParams(buildPipParams())
        } catch (error: IllegalArgumentException) {
            Log.w(LOG_TAG, "Invalid picture-in-picture params", error)
        } catch (error: IllegalStateException) {
            Log.w(LOG_TAG, "Failed to update picture-in-picture params", error)
        } catch (error: UnsupportedOperationException) {
            Log.w(LOG_TAG, "Picture-in-picture params update is unsupported", error)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            MIC_PERMISSION_REQUEST_CODE -> {
                val result = pendingMicPermissionResult ?: return
                pendingMicPermissionResult = null
                val granted =
                    grantResults.isNotEmpty() &&
                        grantResults[0] == PackageManager.PERMISSION_GRANTED
                val status =
                    when {
                        granted -> "granted"
                        !shouldShowRequestPermissionRationale(
                            Manifest.permission.RECORD_AUDIO,
                        ) -> "permanentlyDenied"
                        else -> "denied"
                    }
                result.success(status)
            }
            NOTIFICATION_PERMISSION_REQUEST_CODE -> {
                val result = pendingNotificationPermissionResult ?: return
                pendingNotificationPermissionResult = null
                val granted =
                    grantResults.isNotEmpty() &&
                        grantResults[0] == PackageManager.PERMISSION_GRANTED
                result.success(granted)
            }
        }
    }

    private fun registerAudioPermissionChannel(flutterEngine: FlutterEngine) {
        val channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "flspeak/audio_permissions")
        audioPermissionsChannel = channel
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestMicrophonePermission" -> {
                        if (
                            checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                                PackageManager.PERMISSION_GRANTED
                        ) {
                            result.success("granted")
                            return@setMethodCallHandler
                        }
                        if (pendingMicPermissionResult != null) {
                            result.error(
                                "permission_in_progress",
                                "Microphone permission request already in progress",
                                null,
                            )
                            return@setMethodCallHandler
                        }
                        pendingMicPermissionResult = result
                        requestPermissions(
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            MIC_PERMISSION_REQUEST_CODE,
                        )
                    }
                    "openAppSettings" -> {
                        val intent =
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", packageName, null),
                            )
                        val launched =
                            try {
                                startActivity(intent)
                                true
                            } catch (_: Exception) {
                                false
                            }
                        result.success(launched)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun registerAudioRoutingChannel(flutterEngine: FlutterEngine) {
        val channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "flspeak/audio_routing")
        audioRoutingChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "syncAudioRoute" -> {
                    val sessionActive = call.argument<Boolean>("sessionActive") ?: false
                    val outputDeviceId = call.argument<String>("outputDeviceId")
                    val inputDeviceId = call.argument<String>("inputDeviceId")
                    val micActive = call.argument<Boolean>("micActive") ?: false
                    audioRouteController?.syncRoute(
                        sessionActive = sessionActive,
                        outputDeviceId = outputDeviceId,
                        inputDeviceId = inputDeviceId,
                        micActive = micActive,
                    )
                    result.success(true)
                }
                "resetAudioRoute" -> {
                    audioRouteController?.resetRoute()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun registerAppLifecycleChannel(flutterEngine: FlutterEngine) {
        val channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "flspeak/app_lifecycle")
        appLifecycleChannel = channel
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "moveToBackground" -> result.success(moveTaskToBack(true))
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled")
                        if (enabled == null) {
                            result.error(
                                "invalid_argument",
                                "Missing boolean argument 'enabled'",
                                null,
                            )
                            return@setMethodCallHandler
                        }
                        runOnUiThread {
                            if (isFinishing || isDestroyed) {
                                result.success(null)
                                return@runOnUiThread
                            }
                            val currentWindow = window
                            if (currentWindow == null) {
                                result.error(
                                    "window_unavailable",
                                    "Activity window is unavailable",
                                    null,
                                )
                                return@runOnUiThread
                            }
                            if (enabled) {
                                currentWindow.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                currentWindow.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                            result.success(null)
                        }
                    }
                    "setPictureInPictureConfig" -> {
                        val enabled = call.argument<Boolean>("enabled")
                        if (enabled == null) {
                            result.error(
                                "invalid_argument",
                                "Missing boolean argument 'enabled'",
                                null,
                            )
                            return@setMethodCallHandler
                        }
                        val width = call.argument<Number>("width")?.toInt()
                        val height = call.argument<Number>("height")?.toInt()
                        runOnUiThread {
                            if (isFinishing || isDestroyed) {
                                result.success(null)
                                return@runOnUiThread
                            }
                            pipEnabled = enabled
                            pipAspectWidth = width
                            pipAspectHeight = height
                            updatePictureInPictureParams()
                            result.success(null)
                        }
                    }
                    "isInPictureInPictureMode" -> {
                        result.success(
                            isPictureInPictureSupported() && isInPictureInPictureMode,
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun registerSessionServiceChannels(flutterEngine: FlutterEngine) {
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val methodChannel = MethodChannel(messenger, "flspeak/session_service")
        sessionServiceChannel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                            result.success(true)
                            return@setMethodCallHandler
                        }
                        if (
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                                PackageManager.PERMISSION_GRANTED
                        ) {
                            result.success(true)
                            return@setMethodCallHandler
                        }
                        if (pendingNotificationPermissionResult != null) {
                            result.error(
                                "permission_in_progress",
                                "Notification permission request already in progress",
                                null,
                            )
                            return@setMethodCallHandler
                        }
                        pendingNotificationPermissionResult = result
                        requestPermissions(
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            NOTIFICATION_PERMISSION_REQUEST_CODE,
                        )
                    }
                    "syncSession" -> {
                        val payload =
                            FlSpeakSessionService.SessionNotificationPayload(
                                title = call.argument<String>("title").orEmpty(),
                                subtitle = call.argument<String>("subtitle").orEmpty(),
                                channelName = call.argument<String>("channelName").orEmpty(),
                                muteActionLabel =
                                    call.argument<String>("muteActionLabel").orEmpty(),
                                stopScreenShareActionLabel =
                                    call.argument<String>("stopScreenShareActionLabel").orEmpty(),
                                disconnectActionLabel =
                                    call.argument<String>("disconnectActionLabel").orEmpty(),
                                isMuted = call.argument<Boolean>("isMuted") ?: false,
                                isSharingScreen =
                                    call.argument<Boolean>("isSharingScreen") ?: false,
                                includeMediaProjection =
                                    call.argument<Boolean>("includeMediaProjection") ?: false,
                                sessionEpoch =
                                    call.argument<Number>("sessionEpoch")?.toInt() ?: 0,
                            )
                        val pending = PendingSessionSync(result)
                        pendingSessionSyncs.add(pending)
                        val requestId =
                            FlSpeakSessionService.sync(applicationContext, payload) { ok ->
                                runOnUiThread {
                                    if (pendingSessionSyncs.remove(pending)) {
                                        pending.result.success(ok)
                                    }
                                }
                            }
                        if (requestId != null) {
                            if (pendingSessionSyncs.contains(pending)) {
                                pending.requestId = requestId
                            } else {
                                FlSpeakSessionService.cancelSync(requestId)
                            }
                        }
                    }
                    "stopSession" -> {
                        FlSpeakSessionService.stop(applicationContext)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        val eventChannel = EventChannel(messenger, "flspeak/session_service_actions")
        sessionServiceActionsChannel = eventChannel
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sessionActionListener?.let { FlSpeakSessionService.clearActionListener(it) }
                    sessionActionListener = null
                    sessionActionSink = events
                    val sink = events ?: return
                    val listener: (String) -> Unit = { action ->
                        runOnUiThread {
                            if (sessionActionSink === sink) {
                                sink.success(action)
                            }
                        }
                    }
                    sessionActionListener = listener
                    FlSpeakSessionService.setActionListener(listener)
                }

                override fun onCancel(arguments: Any?) {
                    sessionActionSink = null
                    sessionActionListener?.let { FlSpeakSessionService.clearActionListener(it) }
                    sessionActionListener = null
                }
            })
    }

    private fun registerFilesChannel(flutterEngine: FlutterEngine) {
        val channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "flspeak/files")
        filesChannel = channel
        channel.setMethodCallHandler { call, result ->
                if (call.method != "saveDownload") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val name = call.argument<String>("name")
                if (path == null || name.isNullOrEmpty() || name.contains('/') || name.contains('\\') || name == "." || name == "..") {
                    result.error("invalid_file", "Invalid download file", null)
                    return@setMethodCallHandler
                }
                Thread {
                    try {
                        val saved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            val ext = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
                            val mimeType =
                                ext.takeIf { it.isNotEmpty() }
                                    ?.let { MimeTypeMap.getSingleton().getMimeTypeFromExtension(it) }
                                    ?: "application/octet-stream"
                            val values = ContentValues().apply {
                                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                                put(MediaStore.MediaColumns.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/FlSpeak")
                                put(MediaStore.MediaColumns.IS_PENDING, 1)
                            }
                            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                                ?: error("Cannot create download")
                            try {
                                contentResolver.openOutputStream(uri)?.use { output ->
                                    File(path).inputStream().use { input -> input.copyTo(output) }
                                } ?: error("Cannot write download")
                                values.clear()
                                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                                check(contentResolver.update(uri, values, null, null) > 0) { "Cannot publish download" }
                            } catch (error: Exception) {
                                contentResolver.delete(uri, null, null)
                                throw error
                            }
                            uri.toString()
                        } else {
                            val directory = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
                                ?: error("Downloads unavailable")
                            val target = File.createTempFile("flspeak-", "-$name", directory)
                            try {
                                File(path).inputStream().use { input -> target.outputStream().use { output -> input.copyTo(output) } }
                            } catch (error: Exception) {
                                target.delete()
                                throw error
                            }
                            target.absolutePath
                        }
                        runOnUiThread { result.success(saved) }
                    } catch (error: Exception) {
                        runOnUiThread { result.error("save_failed", error.message, null) }
                    }
                }.start()
            }
    }

    private fun registerNetworkDnsChannels(flutterEngine: FlutterEngine) {
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val methodChannel = MethodChannel(messenger, "flspeak/network_dns")
        networkDnsChannel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
                if (call.method == "getDnsServers") {
                    result.success(currentDnsServers())
                } else {
                    result.notImplemented()
                }
            }

        val eventChannel = EventChannel(messenger, "flspeak/network_dns_events")
        networkDnsEventsChannel = eventChannel
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    unregisterDnsCallback()
                    val sink = events ?: return
                    val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                    if (manager == null) {
                        sink.success(emptyList<String>())
                        return
                    }
                    var lastSent: List<String>? = null
                    fun emitIfChanged(servers: List<String>, force: Boolean = false) {
                        runOnUiThread {
                            if (dnsCallback == null) return@runOnUiThread
                            if (force || lastSent != servers) {
                                lastSent = servers
                                sink.success(servers)
                            }
                        }
                    }
                    val callback = object : ConnectivityManager.NetworkCallback() {
                        override fun onAvailable(network: Network) {
                            emitIfChanged(currentDnsServers(), force = true)
                        }

                        override fun onLinkPropertiesChanged(
                            network: Network,
                            linkProperties: LinkProperties,
                        ) {
                            emitIfChanged(extractDnsServers(linkProperties))
                        }

                        override fun onLost(network: Network) {
                            emitIfChanged(currentDnsServers(), force = true)
                        }
                    }
                    dnsCallback = callback
                    try {
                        manager.registerDefaultNetworkCallback(callback)
                        emitIfChanged(currentDnsServers())
                    } catch (error: SecurityException) {
                        Log.w(LOG_TAG, "Failed to register Android DNS callback", error)
                        dnsCallback = null
                        sink.success(emptyList<String>())
                    }
                }

                override fun onCancel(arguments: Any?) {
                    unregisterDnsCallback()
                }
            })
    }

    private fun unregisterDnsCallback() {
        val callback = dnsCallback ?: return
        dnsCallback = null
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        try {
            manager.unregisterNetworkCallback(callback)
        } catch (_: IllegalArgumentException) {
        }
    }

    private fun currentDnsServers(): List<String> {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return emptyList()
        return try {
            val network = manager.activeNetwork ?: return emptyList()
            extractDnsServers(manager.getLinkProperties(network))
        } catch (error: SecurityException) {
            Log.w(LOG_TAG, "Failed to read Android DNS servers", error)
            emptyList()
        }
    }

    private fun extractDnsServers(linkProperties: LinkProperties?): List<String> {
        if (linkProperties == null) return emptyList()
        return linkProperties.dnsServers
            .asSequence()
            .filter { !it.isLinkLocalAddress && !it.isAnyLocalAddress && !it.isMulticastAddress }
            .mapNotNull { it.hostAddress?.substringBefore('%') }
            .distinct()
            .toList()
    }
}
