package com.dr1mh4x.flspeak

import android.app.Activity
import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.annotation.RequiresApi

/**
 * Dynamically manages Android AudioManager mode, communication device routing,
 * and Activity volumeControlStream for FlSpeak voice sessions.
 *
 * Keeps AudioManager.MODE_NORMAL and AudioManager.STREAM_MUSIC for speakerphone,
 * wired headsets/headphones, USB audio, Bluetooth A2DP listen-only, and muted
 * Bluetooth microphones. Enters AudioManager.MODE_IN_COMMUNICATION and
 * AudioManager.STREAM_VOICE_CALL only for built-in earpiece output or an active
 * Bluetooth communication microphone (SCO or BLE headset), and restores media
 * defaults on route change, disconnect, hot-unplug (debounced), or teardown.
 */
class AndroidAudioRouteController(
    activity: Activity,
    onDevicesChanged: (() -> Unit)? = null,
) {
    private data class RouteRequest(
        val outputDeviceId: String?,
        val inputDeviceId: String?,
        val micActive: Boolean,
    )

    private data class DeviceDescriptor(
        val id: Int,
        val type: Int,
        val isSource: Boolean,
    )

    companion object {
        private const val TAG = "AndroidAudioRoute"
        private const val AAUDIO_DEVICE_PREFIX = "aaudio:"
        private const val DEVICE_CHANGE_DEBOUNCE_MS = 150L
        private const val ROUTE_TRANSITION_TIMEOUT_MS = 2000L
        private const val FAILED_ROUTE_COOLDOWN_MS = 5000L
        private val audioLock = Any()

        /**
         * Restores system audio mode to MODE_NORMAL and clears any active
         * communication device or Bluetooth SCO link unless a telephony call is active.
         * Safe to invoke from FlSpeakSessionService after MainActivity is destroyed.
         */
        fun resetSystemAudioMode(context: Context) {
            val audioManager =
                context.applicationContext.getSystemService(AudioManager::class.java) ?: return
            synchronized(audioLock) {
                if (isTelephonyCallActive(audioManager)) {
                    return
                }
                clearPlatformCommunicationRoute(audioManager)
                if (audioManager.mode != AudioManager.MODE_NORMAL) {
                    setModeSafely(audioManager, AudioManager.MODE_NORMAL)
                }
            }
        }

        internal fun parseAndroidDeviceId(deviceId: String?): Int? =
            deviceId
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.removePrefix(AAUDIO_DEVICE_PREFIX)
                ?.toIntOrNull()
                ?.takeIf { it > 0 }

        private fun isTelephonyCallActive(audioManager: AudioManager): Boolean {
            val mode = audioManager.mode
            if (mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_RINGTONE) {
                return true
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                mode == AudioManager.MODE_CALL_SCREENING
            ) {
                return true
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                mode == AudioManager.MODE_CALL_REDIRECT
            ) {
                return true
            }
            return false
        }

        private fun isBluetoothCommInput(device: AudioDeviceInfo): Boolean {
            if (device.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO) {
                return true
            }
            return Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                Api31Impl.isBleHeadset(device)
        }

        private fun setModeSafely(audioManager: AudioManager, targetMode: Int): Boolean {
            if (audioManager.mode == targetMode) {
                return true
            }
            return try {
                audioManager.mode = targetMode
                true
            } catch (error: SecurityException) {
                Log.w(TAG, "Failed to switch AudioManager mode to $targetMode", error)
                false
            } catch (error: RuntimeException) {
                Log.w(TAG, "Unexpected error switching AudioManager mode to $targetMode", error)
                false
            }
        }

        private fun clearPlatformCommunicationRoute(audioManager: AudioManager) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                Api31Impl.clearCommunicationDeviceSafely(audioManager)
            } else {
                LegacyAudioRouteImpl.clearCommunicationRouting(audioManager)
            }
        }
    }

    private val appContext: Context = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())

    private var activity: Activity? = activity
    private var onDevicesChangedCallback: (() -> Unit)? = onDevicesChanged
    private var latestRoute: RouteRequest? = null
    private var failedRouteRequest: RouteRequest? = null
    private var failedRouteSinceMs: Long = 0L
    private var deviceCallbackRegistered = false
    private var lastDeviceTopology: Set<DeviceDescriptor>? = null
    private var hasCommunicationRoute = false
    private var activeCommunicationDeviceId: Int? = null
    private var pendingCommunicationDeviceId: Int? = null
    private var pendingCommunicationSinceMs: Long = 0L
    private var scoRequested = false
    private var scoPending = false
    private var scoPendingSinceMs: Long = 0L
    private var released = false

    private val notifyDevicesChangedRunnable = Runnable {
        if (released) {
            return@Runnable
        }
        val request = latestRoute
        val audioManager = audioManager()
        if (request != null && audioManager != null) {
            val streamType =
                synchronized(audioLock) {
                    applyActiveRouteLocked(audioManager, request)
                }
            if (streamType != null) {
                setVolumeControlStream(streamType)
            }
        }
        onDevicesChangedCallback?.let { callback ->
            Log.d(TAG, "Forwarding debounced audio device change")
            callback.invoke()
        }
    }

    private val audioDeviceCallback =
        object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                handleAudioDevicesChanged()
            }

            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                handleAudioDevicesChanged()
            }
        }

    fun applyMediaDefaults() {
        runOnMain {
            if (released) {
                return@runOnMain
            }
            resetRouteOnMain()
            audioManager()?.let { ensureDeviceCallbackRegistered(it) }
        }
    }

    fun syncRoute(
        sessionActive: Boolean,
        outputDeviceId: String?,
        inputDeviceId: String?,
        micActive: Boolean,
    ) {
        runOnMain {
            if (released) {
                return@runOnMain
            }
            if (!sessionActive) {
                resetRouteOnMain()
                return@runOnMain
            }

            val request =
                RouteRequest(
                    outputDeviceId = outputDeviceId,
                    inputDeviceId = inputDeviceId,
                    micActive = micActive,
                )
            if (latestRoute != request) {
                clearFailedRouteRequest()
            }
            latestRoute = request

            val audioManager = audioManager()
            if (audioManager == null) {
                setVolumeControlStream(AudioManager.STREAM_MUSIC)
                return@runOnMain
            }

            ensureDeviceCallbackRegistered(audioManager)
            val streamType =
                synchronized(audioLock) {
                    applyActiveRouteLocked(audioManager, request)
                }
            if (streamType != null) {
                setVolumeControlStream(streamType)
            }
        }
    }

    fun resetRoute() {
        runOnMain {
            if (released) {
                return@runOnMain
            }
            resetRouteOnMain()
        }
    }

    fun release() {
        runOnMain {
            if (released) {
                return@runOnMain
            }
            released = true
            mainHandler.removeCallbacks(notifyDevicesChangedRunnable)
            onDevicesChangedCallback = null
            audioManager()?.let { unregisterDeviceCallback(it) }
            resetRouteOnMain()
            activity = null
        }
    }

    private fun resetRouteOnMain() {
        latestRoute = null
        clearFailedRouteRequest()
        val audioManager = audioManager()
        if (audioManager != null) {
            synchronized(audioLock) {
                applyMediaRouteLocked(audioManager, forceClear = true)
            }
        } else {
            clearTrackedRoutingState()
        }
        setVolumeControlStream(AudioManager.STREAM_MUSIC)
    }

    private fun handleAudioDevicesChanged() {
        if (released) {
            return
        }
        val audioManager = audioManager() ?: return
        val currentTopology = captureDeviceTopology(audioManager)
        if (lastDeviceTopology != null && currentTopology == lastDeviceTopology) {
            Log.d(TAG, "Ignoring audio device callback with unchanged topology")
            return
        }
        lastDeviceTopology = currentTopology
        clearFailedRouteRequest()
        mainHandler.removeCallbacks(notifyDevicesChangedRunnable)
        mainHandler.postDelayed(notifyDevicesChangedRunnable, DEVICE_CHANGE_DEBOUNCE_MS)
    }

    private fun captureDeviceTopology(audioManager: AudioManager): Set<DeviceDescriptor> {
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_ALL)
        return devices.mapTo(HashSet(devices.size)) { device ->
            DeviceDescriptor(
                id = device.id,
                type = device.type,
                isSource = device.isSource,
            )
        }
    }

    private fun applyActiveRouteLocked(
        audioManager: AudioManager,
        request: RouteRequest,
    ): Int? {
        if (isTelephonyCallActive(audioManager)) {
            return null
        }

        val outputId = parseAndroidDeviceId(request.outputDeviceId)
        val selectedOutput =
            if (outputId != null) {
                audioManager
                    .getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                    .firstOrNull { it.id == outputId }
            } else {
                null
            }

        // Case A: Built-in earpiece output requires communication mode.
        if (selectedOutput?.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) {
            if (isRouteRequestFailed(request)) {
                applyMediaRouteLocked(audioManager, forceClear = false)
                return AudioManager.STREAM_MUSIC
            }
            if (applyEarpieceRouteLocked(audioManager, selectedOutput, request)) {
                return AudioManager.STREAM_VOICE_CALL
            }
            applyMediaRouteLocked(audioManager, forceClear = false)
            return AudioManager.STREAM_MUSIC
        }

        // Case B: Active Bluetooth communication mic (SCO or BLE headset).
        if (request.micActive) {
            val inputId = parseAndroidDeviceId(request.inputDeviceId)
            val selectedInput =
                if (inputId != null) {
                    audioManager
                        .getDevices(AudioManager.GET_DEVICES_INPUTS)
                        .firstOrNull { it.id == inputId }
                } else {
                    null
                }
            if (selectedInput != null && isBluetoothCommInput(selectedInput)) {
                if (isRouteRequestFailed(request)) {
                    applyMediaRouteLocked(audioManager, forceClear = false)
                    return AudioManager.STREAM_MUSIC
                }
                if (applyBluetoothCommunicationRouteLocked(audioManager, selectedInput, request)) {
                    return AudioManager.STREAM_VOICE_CALL
                }
                applyMediaRouteLocked(audioManager, forceClear = false)
                return AudioManager.STREAM_MUSIC
            }
        }

        // Case C: Speakerphone, wired headset/headphones, USB audio, BT A2DP, or muted BT mic.
        clearFailedRouteRequest()
        applyMediaRouteLocked(audioManager, forceClear = false)
        return AudioManager.STREAM_MUSIC
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun applyApi31CommunicationDeviceLocked(
        audioManager: AudioManager,
        device: AudioDeviceInfo,
        request: RouteRequest,
    ): Boolean {
        val currentCommId = Api31Impl.currentCommunicationDeviceId(audioManager)
        val inCommRoute =
            audioManager.mode == AudioManager.MODE_IN_COMMUNICATION &&
                hasCommunicationRoute &&
                activeCommunicationDeviceId == device.id
        if (!inCommRoute || currentCommId == device.id) {
            clearPendingCommunicationRoute()
        }
        val pendingSameDevice = inCommRoute && isPendingCommunicationDevice(device.id)
        val alreadyRouted = inCommRoute && (currentCommId == device.id || pendingSameDevice)
        if (alreadyRouted) {
            clearFailedRouteRequest()
            return true
        }
        if (!Api31Impl.setCommunicationDeviceSafely(audioManager, device)) {
            markRouteRequestFailed(request)
            clearPendingCommunicationRoute()
            return false
        }
        if (currentCommId != device.id) {
            markPendingCommunicationDevice(device.id)
        }
        // Only enter MODE_IN_COMMUNICATION after setCommunicationDevice succeeds.
        if (!setModeSafely(audioManager, AudioManager.MODE_IN_COMMUNICATION)) {
            Api31Impl.clearCommunicationDeviceSafely(audioManager)
            activeCommunicationDeviceId = null
            clearPendingCommunicationRoute()
            markRouteRequestFailed(request)
            return false
        }
        activeCommunicationDeviceId = device.id
        hasCommunicationRoute = true
        scoRequested = false
        clearScoPending()
        clearFailedRouteRequest()
        return true
    }

    private fun applyEarpieceRouteLocked(
        audioManager: AudioManager,
        selectedOutput: AudioDeviceInfo,
        request: RouteRequest,
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val earpiece =
                try {
                    Api31Impl.findEarpieceCommunicationDevice(audioManager, selectedOutput.id)
                } catch (error: SecurityException) {
                    Log.w(TAG, "Failed to query communication devices for earpiece", error)
                    null
                }
            if (earpiece == null) {
                Log.w(TAG, "Built-in earpiece unavailable in communication devices")
                markRouteRequestFailed(request)
                return false
            }
            return applyApi31CommunicationDeviceLocked(audioManager, earpiece, request)
        }

        val wasInCommMode = audioManager.mode == AudioManager.MODE_IN_COMMUNICATION
        if (!setModeSafely(audioManager, AudioManager.MODE_IN_COMMUNICATION)) {
            markRouteRequestFailed(request)
            return false
        }
        val alreadyRouted =
            wasInCommMode &&
                hasCommunicationRoute &&
                !scoRequested &&
                !LegacyAudioRouteImpl.isBluetoothScoOrSpeakerphoneOn(audioManager)
        if (!alreadyRouted) {
            LegacyAudioRouteImpl.routeToEarpiece(audioManager)
        }
        activeCommunicationDeviceId = null
        hasCommunicationRoute = true
        scoRequested = false
        clearScoPending()
        clearPendingCommunicationRoute()
        clearFailedRouteRequest()
        return true
    }

    private fun applyBluetoothCommunicationRouteLocked(
        audioManager: AudioManager,
        selectedInput: AudioDeviceInfo,
        request: RouteRequest,
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val btDevice =
                try {
                    Api31Impl.findBluetoothCommunicationDevice(audioManager, selectedInput)
                } catch (error: SecurityException) {
                    Log.w(TAG, "Bluetooth communication device query denied", error)
                    null
                }
            if (btDevice == null) {
                markRouteRequestFailed(request)
                return false
            }
            return applyApi31CommunicationDeviceLocked(audioManager, btDevice, request)
        }

        val wasInCommMode = audioManager.mode == AudioManager.MODE_IN_COMMUNICATION
        if (!setModeSafely(audioManager, AudioManager.MODE_IN_COMMUNICATION)) {
            markRouteRequestFailed(request)
            return false
        }
        val scoActive = LegacyAudioRouteImpl.isBluetoothScoActiveWithoutSpeakerphone(audioManager)
        if (scoActive) {
            clearScoPending()
        }
        val alreadyRouted =
            wasInCommMode &&
                hasCommunicationRoute &&
                scoRequested &&
                (scoActive || isScoPending())
        if (!alreadyRouted && !LegacyAudioRouteImpl.routeToBluetoothSco(audioManager)) {
            clearScoPending()
            markRouteRequestFailed(request)
            return false
        }
        if (!scoActive && !alreadyRouted) {
            markScoPending()
        }
        activeCommunicationDeviceId = null
        hasCommunicationRoute = true
        scoRequested = true
        clearPendingCommunicationRoute()
        clearFailedRouteRequest()
        return true
    }

    private fun applyMediaRouteLocked(audioManager: AudioManager, forceClear: Boolean) {
        if (!isTelephonyCallActive(audioManager)) {
            val shouldClear =
                forceClear ||
                    hasCommunicationRoute ||
                    activeCommunicationDeviceId != null ||
                    scoRequested ||
                    audioManager.mode != AudioManager.MODE_NORMAL
            if (shouldClear) {
                clearPlatformCommunicationRoute(audioManager)
            }
            if (audioManager.mode != AudioManager.MODE_NORMAL) {
                setModeSafely(audioManager, AudioManager.MODE_NORMAL)
            }
        }
        clearTrackedRoutingState()
    }

    private fun isPendingCommunicationDevice(deviceId: Int): Boolean =
        pendingCommunicationDeviceId == deviceId &&
            SystemClock.elapsedRealtime() - pendingCommunicationSinceMs <
            ROUTE_TRANSITION_TIMEOUT_MS

    private fun markPendingCommunicationDevice(deviceId: Int) {
        pendingCommunicationDeviceId = deviceId
        pendingCommunicationSinceMs = SystemClock.elapsedRealtime()
    }

    private fun clearPendingCommunicationRoute() {
        pendingCommunicationDeviceId = null
        pendingCommunicationSinceMs = 0L
    }

    private fun isRouteRequestFailed(request: RouteRequest): Boolean =
        failedRouteRequest == request &&
            SystemClock.elapsedRealtime() - failedRouteSinceMs < FAILED_ROUTE_COOLDOWN_MS

    private fun markRouteRequestFailed(request: RouteRequest) {
        failedRouteRequest = request
        failedRouteSinceMs = SystemClock.elapsedRealtime()
    }

    private fun clearFailedRouteRequest() {
        failedRouteRequest = null
        failedRouteSinceMs = 0L
    }

    private fun isScoPending(): Boolean =
        scoPending &&
            SystemClock.elapsedRealtime() - scoPendingSinceMs < ROUTE_TRANSITION_TIMEOUT_MS

    private fun markScoPending() {
        scoPending = true
        scoPendingSinceMs = SystemClock.elapsedRealtime()
    }

    private fun clearScoPending() {
        scoPending = false
        scoPendingSinceMs = 0L
    }

    private fun clearTrackedRoutingState() {
        hasCommunicationRoute = false
        activeCommunicationDeviceId = null
        clearPendingCommunicationRoute()
        scoRequested = false
        clearScoPending()
    }

    private fun ensureDeviceCallbackRegistered(audioManager: AudioManager) {
        if (deviceCallbackRegistered) {
            return
        }
        lastDeviceTopology = captureDeviceTopology(audioManager)
        audioManager.registerAudioDeviceCallback(audioDeviceCallback, mainHandler)
        deviceCallbackRegistered = true
        Log.i(TAG, "Registered AudioDeviceCallback")
    }

    private fun unregisterDeviceCallback(audioManager: AudioManager) {
        lastDeviceTopology = null
        if (!deviceCallbackRegistered) {
            return
        }
        deviceCallbackRegistered = false
        try {
            audioManager.unregisterAudioDeviceCallback(audioDeviceCallback)
            Log.i(TAG, "Unregistered AudioDeviceCallback")
        } catch (_: IllegalArgumentException) {
        }
    }

    private fun setVolumeControlStream(streamType: Int) {
        val currentActivity = activity ?: return
        if (currentActivity.volumeControlStream != streamType) {
            currentActivity.volumeControlStream = streamType
        }
    }

    private fun audioManager(): AudioManager? =
        appContext.getSystemService(AudioManager::class.java)

    private fun runOnMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private object Api31Impl {
        fun isBleHeadset(device: AudioDeviceInfo): Boolean =
            device.type == AudioDeviceInfo.TYPE_BLE_HEADSET

        fun currentCommunicationDeviceId(audioManager: AudioManager): Int? =
            try {
                audioManager.communicationDevice?.id
            } catch (_: SecurityException) {
                null
            }

        fun findEarpieceCommunicationDevice(
            audioManager: AudioManager,
            preferredDeviceId: Int,
        ): AudioDeviceInfo? {
            val candidates =
                audioManager.availableCommunicationDevices.filter {
                    it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
                }
            return candidates.firstOrNull { it.id == preferredDeviceId }
                ?: candidates.firstOrNull()
        }

        fun findBluetoothCommunicationDevice(
            audioManager: AudioManager,
            selectedInput: AudioDeviceInfo,
        ): AudioDeviceInfo? {
            val candidates =
                audioManager.availableCommunicationDevices.filter { device ->
                    device.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        device.type == AudioDeviceInfo.TYPE_BLE_HEADSET
                }
            if (candidates.isEmpty()) {
                return null
            }

            val inputAddress = selectedInput.address.trim().takeIf { it.isNotEmpty() }
            if (inputAddress != null) {
                candidates
                    .firstOrNull {
                        it.type == selectedInput.type &&
                            it.address.trim().equals(inputAddress, ignoreCase = true)
                    }
                    ?.let { return it }
                candidates
                    .firstOrNull { it.address.trim().equals(inputAddress, ignoreCase = true) }
                    ?.let { return it }
            }

            val inputName =
                selectedInput.productName.toString().trim().takeIf { it.isNotEmpty() }
            if (inputName != null) {
                candidates
                    .firstOrNull {
                        it.type == selectedInput.type &&
                            it.productName.toString().trim().equals(inputName, ignoreCase = true)
                    }
                    ?.let { return it }
                candidates
                    .firstOrNull {
                        it.productName.toString().trim().equals(inputName, ignoreCase = true)
                    }
                    ?.let { return it }
            }

            return candidates.firstOrNull { it.type == selectedInput.type }
                ?: candidates.firstOrNull()
        }

        fun setCommunicationDeviceSafely(
            audioManager: AudioManager,
            device: AudioDeviceInfo,
        ): Boolean {
            return try {
                audioManager.setCommunicationDevice(device)
            } catch (error: SecurityException) {
                Log.w(TAG, "setCommunicationDevice denied by security policy", error)
                false
            } catch (error: IllegalArgumentException) {
                Log.w(TAG, "Communication device is no longer available", error)
                false
            }
        }

        fun clearCommunicationDeviceSafely(audioManager: AudioManager) {
            try {
                audioManager.clearCommunicationDevice()
            } catch (error: SecurityException) {
                Log.w(TAG, "clearCommunicationDevice denied by security policy", error)
            } catch (error: RuntimeException) {
                Log.w(TAG, "Failed to clear communication device cleanly", error)
            }
        }
    }

    private object LegacyAudioRouteImpl {
        @Suppress("DEPRECATION")
        fun isBluetoothScoOrSpeakerphoneOn(audioManager: AudioManager): Boolean =
            try {
                audioManager.isBluetoothScoOn || audioManager.isSpeakerphoneOn
            } catch (_: RuntimeException) {
                false
            }

        @Suppress("DEPRECATION")
        fun isBluetoothScoActiveWithoutSpeakerphone(audioManager: AudioManager): Boolean =
            try {
                audioManager.isBluetoothScoOn && !audioManager.isSpeakerphoneOn
            } catch (_: RuntimeException) {
                false
            }

        @Suppress("DEPRECATION")
        fun routeToEarpiece(audioManager: AudioManager) {
            try {
                audioManager.isBluetoothScoOn = false
                audioManager.stopBluetoothSco()
                audioManager.isSpeakerphoneOn = false
            } catch (error: SecurityException) {
                Log.w(TAG, "Failed to configure legacy earpiece route", error)
            } catch (error: RuntimeException) {
                Log.w(TAG, "Unexpected error configuring legacy earpiece route", error)
            }
        }

        @Suppress("DEPRECATION")
        fun routeToBluetoothSco(audioManager: AudioManager): Boolean {
            return try {
                audioManager.isSpeakerphoneOn = false
                audioManager.startBluetoothSco()
                audioManager.isBluetoothScoOn = true
                true
            } catch (error: SecurityException) {
                Log.w(TAG, "Failed to start legacy Bluetooth SCO route", error)
                false
            } catch (error: RuntimeException) {
                Log.w(TAG, "Unexpected error starting legacy Bluetooth SCO route", error)
                false
            }
        }

        @Suppress("DEPRECATION")
        fun clearCommunicationRouting(audioManager: AudioManager) {
            try {
                audioManager.isBluetoothScoOn = false
                audioManager.stopBluetoothSco()
                audioManager.isSpeakerphoneOn = false
            } catch (error: SecurityException) {
                Log.w(TAG, "Failed to clear legacy communication audio routing", error)
            } catch (error: RuntimeException) {
                Log.w(TAG, "Unexpected error clearing legacy communication audio routing", error)
            }
        }
    }
}
