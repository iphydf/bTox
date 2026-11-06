package chat.tox.btox.call_media

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import java.nio.ByteBuffer

internal enum class Route {
    EARPIECE,
    SPEAKER,
    WIRED,
    BLUETOOTH,
}

/**
 * The microphone on the voice communication source, with the echo canceller
 * where there is one. The friend's voice on the voice call stream, which the
 * echo canceller hears and the in-call volume applies to.
 */
internal class CallAudio(
    context: Context,
    sampleRate: Int,
    private val frameSamples: Int,
    // Whether to use the loudspeaker without a headset (for video).
    private val speaker: Boolean,
    private val onFrame: (ByteArray) -> Unit,
    private val onRoutes: (Route, Set<Route>) -> Unit,
    // The microphone stopped, as when Android couldn't restore it.
    private val onFailed: () -> Unit,
) {
    private val audio = context.getSystemService(AudioManager::class.java)
    private val attributes =
        AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
    private val focus =
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(attributes)
            .build()
    private val proximity =
        context.getSystemService(PowerManager::class.java).let { power ->
            if (power.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK)) {
                power.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "btox:call")
            } else {
                null
            }
        }

    private val frameBytes = frameSamples * 2
    private val record =
        AudioRecord(
            MediaRecorder.AudioSource.VOICE_COMMUNICATION,
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            maxOf(
                AudioRecord.getMinBufferSize(
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                ),
                frameBytes * 4,
            ),
        )
    // Each releases those before it when it can't be made.
    private val track =
        try {
            AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(sampleRate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                .setBufferSizeInBytes(
                    maxOf(
                        AudioTrack.getMinBufferSize(
                            sampleRate,
                            AudioFormat.CHANNEL_OUT_MONO,
                            AudioFormat.ENCODING_PCM_16BIT,
                        ),
                        frameBytes * 4,
                    ),
                )
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
        } catch (e: Exception) {
            record.release()
            throw e
        }
    private val effects = mutableListOf<AudioEffect>()
    private val ringback =
        try {
            ToneGenerator(AudioManager.STREAM_VOICE_CALL, RINGBACK_VOLUME)
        } catch (e: Exception) {
            record.release()
            track.release()
            throw e
        }

    @Volatile private var running = false
    private var reader: Thread? = null

    private val handler = Handler(Looper.getMainLooper())

    // The requested route (cleared when a headset connects).
    private var chosen: Route? = null
    private val devices =
        object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) {
                // Switch to a headset when it connects (like a normal phone).
                if (added.any { routeOf(it.type) in HEADSETS }) {
                    chosen = null
                }
                update()
            }

            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = update()
        }

    fun choose(route: Route) {
        chosen = route
        route()
    }

    fun ringBack(on: Boolean) {
        if (on) {
            ringback.startTone(ToneGenerator.TONE_SUP_RINGTONE)
        } else {
            ringback.stopTone()
        }
    }

    fun start() {
        try {
            begin()
        } catch (e: Exception) {
            stop()
            throw e
        }
    }

    private fun begin() {
        audio.mode = AudioManager.MODE_IN_COMMUNICATION
        audio.requestAudioFocus(focus)
        val session = record.audioSessionId
        if (AcousticEchoCanceler.isAvailable()) {
            AcousticEchoCanceler.create(session)?.let { effects.add(it) }
        }
        if (NoiseSuppressor.isAvailable()) {
            NoiseSuppressor.create(session)?.let { effects.add(it) }
        }
        if (AutomaticGainControl.isAvailable()) {
            AutomaticGainControl.create(session)?.let { effects.add(it) }
        }
        effects.forEach { it.enabled = true }
        audio.registerAudioDeviceCallback(devices, handler)
        route()
        record.startRecording()
        track.play()
        running = true
        reader =
            Thread({
                    while (running) {
                        val frame = ByteArray(frameBytes)
                        var read = 0
                        while (running && read < frameBytes) {
                            val n = record.read(frame, read, frameBytes - read)
                            if (n < 0) {
                                val failed = running
                                running = false
                                if (failed) {
                                    onFailed()
                                }
                            } else {
                                read += n
                            }
                        }
                        if (read == frameBytes) {
                            onFrame(frame)
                        }
                    }
                }, "btox call audio")
                .also { it.start() }
    }

    /**
     * Play as much of [pcm] as fits without blocking because calls cannot wait.
     */
    fun play(pcm: ByteBuffer) {
        track.write(pcm, pcm.remaining(), AudioTrack.WRITE_NON_BLOCKING)
    }

    fun stop() {
        audio.unregisterAudioDeviceCallback(devices)
        handler.removeCallbacksAndMessages(null)
        ringback.release()
        running = false
        reader?.join()
        // Skip stop() on unstarted streams so we still release the rest.
        if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
            record.stop()
        }
        record.release()
        if (track.playState != AudioTrack.PLAYSTATE_STOPPED) {
            track.stop()
        }
        track.release()
        effects.forEach { it.release() }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            audio.clearCommunicationDevice()
        } else {
            @Suppress("DEPRECATION")
            audio.isSpeakerphoneOn = false
        }
        audio.abandonAudioFocusRequest(focus)
        audio.mode = AudioManager.MODE_NORMAL
        proximity?.let { if (it.isHeld) it.release() }
    }

    /**
     * Route the call again. If we can't use all connected devices yet, retry
     * after [retry] milliseconds, and wait twice as long each time after that.
     */
    private fun update(retry: Long = FIRST_RETRY_MS) {
        // Check this first. A device can become available at any time.
        if (!settled()) {
            handler.postDelayed({ update(2 * retry) }, retry)
        }
        route()
    }

    private fun route() {
        val devices = available()
        val route =
            chosen?.takeIf { it in devices }
                ?: listOf(Route.BLUETOOTH, Route.WIRED, if (speaker) Route.SPEAKER else Route.EARPIECE)
                    .firstOrNull { it in devices }
                ?: Route.SPEAKER
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            devices[route]?.let { audio.setCommunicationDevice(it) }
        } else {
            @Suppress("DEPRECATION")
            audio.isSpeakerphoneOn = route == Route.SPEAKER
        }
        proximity?.let {
            if (route != Route.EARPIECE && it.isHeld) {
                it.release()
            } else if (route == Route.EARPIECE && !it.isHeld) {
                it.acquire()
            }
        }
        onRoutes(route, devices.keys)
    }

    /**
     * Return available audio routes. Before Android 12, we only report earpiece
     * and loudspeaker because a wired headset replaces the earpiece
     * automatically.
     */
    private fun available(): Map<Route, AudioDeviceInfo?> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            routes(audio.availableCommunicationDevices)
        } else {
            mapOf(Route.EARPIECE to null, Route.SPEAKER to null)
        }

    /**
     * Return true if we can use all connected devices. Android can tell us about
     * a device before that.
     */
    private fun settled(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            available().keys == routes(audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).asList()).keys

    private companion object {
        const val RINGBACK_VOLUME = 80
        const val FIRST_RETRY_MS = 50L
        val HEADSETS = setOf(Route.WIRED, Route.BLUETOOTH)

        fun routeOf(type: Int): Route? =
            when (type) {
                AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> Route.EARPIECE
                AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> Route.SPEAKER
                AudioDeviceInfo.TYPE_WIRED_HEADSET,
                AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                AudioDeviceInfo.TYPE_USB_HEADSET,
                AudioDeviceInfo.TYPE_USB_DEVICE -> Route.WIRED
                AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                AudioDeviceInfo.TYPE_BLE_HEADSET,
                AudioDeviceInfo.TYPE_HEARING_AID -> Route.BLUETOOTH
                else -> null
            }

        /** Get the routes of [devices] and the first device for each route. */
        fun routes(devices: List<AudioDeviceInfo>): Map<Route, AudioDeviceInfo> =
            devices.mapNotNull { device -> routeOf(device.type)?.let { it to device } }.distinctBy { it.first }.toMap()
    }
}
