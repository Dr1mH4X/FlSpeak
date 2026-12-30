package com.dr1mh4x.flspeak

import android.app.Activity
import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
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
 * defaults immediately on route change, disconnect, hot-unplug, or teardown.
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

    companion object {
        private const val TAG = "AndroidAudioRoute"
        private const val AAUDIO_DEVICE_PREFIX = "aaudio:"
        private const val DEVICE_CHANGE_DEBOUNCE_MS = 150L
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
    private var deviceCallbackRegistered = false
    private var ignoreNextInitialAddedCallback = false
    private var hasCommunicationRoute = false
    private var activeCommunicationDeviceId: Int? = null
    private var scoRequested = false
    private var released = false

    private val notifyDevicesChangedRunnable = Runnable {
        if (!released) {
            onDevicesChangedCallback?.let { callback ->
                Log.d(TAG, "Forwarding debounced audio device change")
                callback.invoke()
            }
        }
    }

    private val audioDeviceCallback =
        object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                if (ignoreNextInitialAddedCallback) {
                    ignoreNextInitialAddedCallback = false
                    return
                }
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
            ignoreNextInitialAddedCallback = false
            mainHandler.removeCallbacks(notifyDevicesChangedRunnable)
            onDevicesChangedCallback = null
            audioManager()?.let { unregisterDeviceCallback(it) }
            resetRouteOnMain()
            activity = null
        }
    }

    private fun resetRouteOnMain() {
        latestRoute = null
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
        mainHandler.removeCallbacks(notifyDevicesChangedRunnable)
        mainHandler.postDelayed(notifyDevicesChangedRunnable, DEVICE_CHANGE_DEBOUNCE_MS)
        val request = latestRoute ?: return
        val audioManager = audioManager() ?: return
        val streamType =
            synchronized(audioLock) {
                applyActiveRouteLocked(audioManager, request)
            }
        if (streamType != null) {
            setVolumeControlStream(streamType)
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
            if (applyEarpieceRouteLocked(audioManager, selectedOutput)) {
                return AudioManager.STREAM_VOICE_CALL
            }
            applyMediaRouteLocked(audioManager, forceClear = true)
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
                if (applyBluetoothCommunicationRouteLocked(audioManager, selectedInput)) {
                    return AudioManager.STREAM_VOICE_CALL
                }
                applyMediaRouteLocked(audioManager, forceClear = true)
                return AudioManager.STREAM_MUSIC
            }
        }

        // Case C: Speakerphone, wired headset/headphones, USB audio, BT A2DP, or muted BT mic.
        applyMediaRouteLocked(audioManager, forceClear = false)
        return AudioManager.STREAM_MUSIC
    }

    private fun applyEarpieceRouteLocked(
        audioManager: AudioManager,
        selectedOutput: AudioDeviceInfo,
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
                return false
            }
            val wasInCommMode = audioManager.mode == AudioManager.MODE_IN_COMMUNICATION
            if (!setModeSafely(audioManager, AudioManager.MODE_IN_COMMUNICATION)) {
                return false
            }
            val alreadyRouted =
                wasInCommMode &&
                    hasCommunicationRoute &&
                    activeCommunicationDeviceId == earpiece.id &&
                    Api31Impl.currentCommunicationDeviceId(audioManager) == earpiece.id
            if (!alreadyRouted && !Api31Impl.setCommunicationDeviceSafely(audioManager, earpiece)) {
                return false
            }
            activeCommunicationDeviceId = earpiece.id
            hasCommunicationRoute = true
            scoRequested = false
            return true
        }

        val wasInCommMode = audioManager.mode == AudioManager.MODE_IN_COMMUNICATION
        if (!setModeSafely(audioManager, AudioManager.MODE_IN_COMMUNICATION)) {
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
        return true
    }

    private fun applyBluetoothCommunicationRouteLocked(
        audioManager: AudioManager,
        selectedInput: AudioDeviceInfo,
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
                return false
            }
            val alreadyRouted =
                audioManager.mode == AudioManager.MODE_IN_COMMUNICATION &&
                    hasCommunicationRoute &&
                    activeCommunicationDeviceId == btDevice.id &&
                    Api31Impl.currentCommunicationDeviceId(audioManager) == btDevice.id
            if (!alreadyRouted && !Api31Impl.setCommunicationDeviceSafely(audioManager, btDevice)) {
                return false
            }
            // Only enter MODE_IN_COMMUNICATION after setCommunicationDevice succeeds.
            if (!setModeSafely(audioManager, AudioManager.MODE_IN_COMMUNICATION)) {
                Api31Impl.clearCommunicationDeviceSafely(audioManager)
                activeCommunicationDeviceId = null
                return false
            }
            activeCommunicationDeviceId = btDevice.id
            hasCommunicationRoute = true
            scoRequested = false
            return true
        }

        val wasInCommMode = audioManager.mode == AudioManager.MODE_IN_COMMUNICATION
        if (!setModeSafely(audioManager, AudioManager.MODE_IN_COMMUNICATION)) {
            return false
        }
        val alreadyRouted =
            wasInCommMode &&
                hasCommunicationRoute &&
                scoRequested &&
                LegacyAudioRouteImpl.isBluetoothScoActiveWithoutSpeakerphone(audioManager)
        if (!alreadyRouted && !LegacyAudioRouteImpl.routeToBluetoothSco(audioManager)) {
            return false
        }
        activeCommunicationDeviceId = null
        hasCommunicationRoute = true
        scoRequested = true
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

    private fun clearTrackedRoutingState() {
        hasCommunicationRoute = false
        activeCommunicationDeviceId = null
        scoRequested = false
    }

    private fun ensureDeviceCallbackRegistered(audioManager: AudioManager) {
        if (deviceCallbackRegistered) {
            return
        }
        ignoreNextInitialAddedCallback = true
        audioManager.registerAudioDeviceCallback(audioDeviceCallback, mainHandler)
        deviceCallbackRegistered = true
        Log.i(TAG, "Registered AudioDeviceCallback")
    }

    private fun unregisterDeviceCallback(audioManager: AudioManager) {
        ignoreNextInitialAddedCallback = false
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
