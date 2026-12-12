package com.kineo.app

import android.app.PictureInPictureParams
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Rational
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val PLATFORM_MEDIA_CHANNEL = "com.kineo.app/platform_media"
        private const val MEDIA_SESSION_ACTIONS =
            PlaybackState.ACTION_PLAY or
                PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or
                PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                PlaybackState.ACTION_SEEK_TO or
                PlaybackState.ACTION_STOP
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var platformMediaChannel: MethodChannel? = null
    private var mediaSession: MediaSession? = null
    private var audioFocusRequest: Any? = null
    private var hasAudioFocus = false
    private var noisyReceiverRegistered = false
    private var backgroundPlaybackEnabled = false

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                emitMediaCommand("audioBecomingNoisy")
            }
        }
    }

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                hasAudioFocus = false
                emitMediaCommand("audioInterruptionBegan")
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                emitMediaCommand("audioInterruptionBegan")
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasAudioFocus = true
                emitMediaCommand("audioInterruptionEnded")
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PLATFORM_MEDIA_CHANNEL
        )
        channel.setMethodCallHandler { call, result ->
            handlePlatformMediaCall(call, result)
        }
        platformMediaChannel = channel
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        platformMediaChannel?.setMethodCallHandler(null)
        platformMediaChannel = null
        releaseMediaResources()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        releaseMediaResources()
        super.onDestroy()
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        disableDefaultFocusHighlights(window?.decorView)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            disableDefaultFocusHighlights(window?.decorView)
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        }
        mainHandler.post {
            platformMediaChannel?.invokeMethod("onPipModeChanged", isInPictureInPictureMode)
        }
    }

    private fun handlePlatformMediaCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getBrightness" -> {
                result.success(getCurrentBrightness())
            }
            "setBrightness" -> {
                val raw = (call.argument<Number>("value"))?.toDouble() ?: 0.5
                setWindowBrightness(raw)
                result.success(null)
            }
            "resetBrightness" -> {
                resetWindowBrightness()
                result.success(null)
            }
            "getBatteryInfo" -> {
                result.success(getBatteryInfoMap())
            }
            "getNetworkType" -> {
                result.success(getCurrentNetworkType())
            }
            "isPipSupported" -> {
                result.success(isPictureInPictureSupported())
            }
            "enterPip" -> {
                val width = call.argument<Number>("aspectWidth")?.toInt() ?: 16
                val height = call.argument<Number>("aspectHeight")?.toInt() ?: 9
                result.success(enterPipMode(width, height))
            }
            "setBackgroundPlayback" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                backgroundPlaybackEnabled = enabled
                if (enabled) {
                    ensureMediaSession()
                    requestAudioFocus()
                    registerNoisyReceiver()
                }
                result.success(null)
            }
            "setWakelock" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                setKeepScreenOn(enabled)
                result.success(null)
            }
            "updateNowPlaying" -> {
                updateNowPlayingSession(call)
                result.success(null)
            }
            "clearNowPlaying" -> {
                clearNowPlayingSession()
                result.success(null)
            }
            "showAirPlayPicker" -> {
                result.success(false)
            }
            "openUrl" -> {
                val url = call.argument<String>("url")?.trim().orEmpty()
                result.success(openExternalUrl(url))
            }
            else -> result.notImplemented()
        }
    }

    private fun openExternalUrl(rawUrl: String): Boolean {
        if (rawUrl.isEmpty()) return false
        return try {
            val uri = Uri.parse(rawUrl)
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return false
            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun getCurrentBrightness(): Double {
        val winBrightness = window?.attributes?.screenBrightness
            ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        if (winBrightness >= 0f) {
            return winBrightness.toDouble().coerceIn(0.0, 1.0)
        }
        return try {
            val sysBrightness = Settings.System.getInt(
                contentResolver,
                Settings.System.SCREEN_BRIGHTNESS,
                128
            )
            (sysBrightness / 255.0).coerceIn(0.0, 1.0)
        } catch (_: Exception) {
            0.5
        }
    }

    private fun setWindowBrightness(value: Double) {
        val clamped = value.toFloat().coerceIn(0.0f, 1.0f)
        runOnUiThread {
            val w = window ?: return@runOnUiThread
            val lp = w.attributes
            lp.screenBrightness = clamped
            w.attributes = lp
        }
    }

    private fun resetWindowBrightness() {
        runOnUiThread {
            val w = window ?: return@runOnUiThread
            val lp = w.attributes
            lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            w.attributes = lp
        }
    }

    private fun getBatteryInfoMap(): Map<String, Any> {
        val bm = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        val intent = try {
            registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        } catch (_: Exception) {
            null
        }

        var level = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
        if (level < 0 || level > 100) {
            val rawLevel = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
            level = if (rawLevel >= 0 && scale > 0) {
                ((rawLevel * 100) / scale).coerceIn(0, 100)
            } else {
                -1
            }
        }

        val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL ||
            (bm?.isCharging == true)

        return mapOf(
            "level" to level,
            "isCharging" to isCharging
        )
    }

    private fun getCurrentNetworkType(): String {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return "unknown"
            val network = cm.activeNetwork ?: return "none"
            val caps = cm.getNetworkCapabilities(network) ?: return "none"
            when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "unknown"
                else -> "none"
            }
        } catch (_: SecurityException) {
            "unknown"
        } catch (_: Exception) {
            "unknown"
        }
    }

    private fun isPictureInPictureSupported(): Boolean {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
    }

    private fun enterPipMode(aspectWidth: Int, aspectHeight: Int): Boolean {
        if (!isPictureInPictureSupported() || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return false
        }
        return try {
            val safeW = if (aspectWidth > 0) aspectWidth else 16
            val safeH = if (aspectHeight > 0) aspectHeight else 9
            val ratio = safeW.toDouble() / safeH.toDouble()
            val rational = when {
                ratio < 0.42 -> Rational(42, 100)
                ratio > 2.38 -> Rational(238, 100)
                else -> Rational(safeW, safeH)
            }
            val params = PictureInPictureParams.Builder()
                .setAspectRatio(rational)
                .build()
            enterPictureInPictureMode(params)
        } catch (_: Exception) {
            false
        }
    }

    private fun setKeepScreenOn(enabled: Boolean) {
        runOnUiThread {
            val w = window ?: return@runOnUiThread
            if (enabled) {
                w.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                w.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }

    private fun ensureMediaSession(): MediaSession {
        mediaSession?.let { return it }
        val session = MediaSession(this, "KineoMediaSession")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            @Suppress("DEPRECATION")
            session.setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
            )
        }
        session.setCallback(
            object : MediaSession.Callback() {
                override fun onPlay() {
                    emitMediaCommand("play")
                }

                override fun onPause() {
                    emitMediaCommand("pause")
                }

                override fun onSkipToNext() {
                    emitMediaCommand("next")
                }

                override fun onSkipToPrevious() {
                    emitMediaCommand("previous")
                }

                override fun onSeekTo(pos: Long) {
                    emitMediaCommand("seekTo", pos.coerceAtLeast(0L))
                }

                override fun onStop() {
                    emitMediaCommand("pause")
                }
            },
            mainHandler
        )
        mediaSession = session
        return session
    }

    private fun updateNowPlayingSession(call: MethodCall) {
        val title = call.argument<String>("title") ?: ""
        val artist = call.argument<String>("artist") ?: ""
        val album = call.argument<String>("album") ?: ""
        val durationMs = call.argument<Number>("durationMs")?.toLong() ?: 0L
        val positionMs = call.argument<Number>("positionMs")?.toLong() ?: 0L
        val isPlaying = call.argument<Boolean>("isPlaying") ?: false
        val speed = call.argument<Number>("speed")?.toFloat() ?: 1.0f

        val session = ensureMediaSession()
        val metaBuilder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
        if (artist.isNotEmpty()) {
            metaBuilder.putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
        }
        if (album.isNotEmpty()) {
            metaBuilder.putString(MediaMetadata.METADATA_KEY_ALBUM, album)
        }
        if (durationMs > 0L) {
            metaBuilder.putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
        }
        session.setMetadata(metaBuilder.build())

        val stateCode = if (isPlaying) {
            PlaybackState.STATE_PLAYING
        } else {
            PlaybackState.STATE_PAUSED
        }
        val playbackSpeed = if (isPlaying) speed.coerceIn(0.25f, 4.0f) else 0f
        val state = PlaybackState.Builder()
            .setActions(MEDIA_SESSION_ACTIONS)
            .setState(stateCode, positionMs.coerceAtLeast(0L), playbackSpeed)
            .build()
        session.setPlaybackState(state)
        session.isActive = true

        if (isPlaying || backgroundPlaybackEnabled) {
            requestAudioFocus()
            registerNoisyReceiver()
        }
    }

    private fun clearNowPlayingSession() {
        mediaSession?.let { session ->
            val stopped = PlaybackState.Builder()
                .setActions(0L)
                .setState(PlaybackState.STATE_STOPPED, 0L, 0f)
                .build()
            session.setPlaybackState(stopped)
            session.isActive = false
        }
        abandonAudioFocus()
        unregisterNoisyReceiver()
    }

    private fun requestAudioFocus() {
        if (hasAudioFocus) return
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        val grantResult = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build()
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attrs)
                .setAcceptsDelayedFocusGain(true)
                .setOnAudioFocusChangeListener(audioFocusListener, mainHandler)
                .build()
            audioFocusRequest = req
            am.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            am.requestAudioFocus(
                audioFocusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN
            )
        }
        hasAudioFocus = (grantResult == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
    }

    private fun abandonAudioFocus() {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (am != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                (audioFocusRequest as? AudioFocusRequest)?.let { am.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(audioFocusListener)
            }
        }
        audioFocusRequest = null
        hasAudioFocus = false
    }

    private fun registerNoisyReceiver() {
        if (noisyReceiverRegistered) return
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(noisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(noisyReceiver, filter)
            }
            noisyReceiverRegistered = true
        } catch (_: Exception) {
            noisyReceiverRegistered = false
        }
    }

    private fun unregisterNoisyReceiver() {
        if (!noisyReceiverRegistered) return
        try {
            unregisterReceiver(noisyReceiver)
        } catch (_: IllegalArgumentException) {
            // Receiver was already unregistered.
        } finally {
            noisyReceiverRegistered = false
        }
    }

    private fun emitMediaCommand(command: String, positionMs: Long? = null) {
        mainHandler.post {
            val payload: Any = if (positionMs != null) {
                mapOf("command" to command, "positionMs" to positionMs)
            } else {
                mapOf("command" to command)
            }
            platformMediaChannel?.invokeMethod("onMediaCommand", payload)
        }
    }

    private fun releaseMediaResources() {
        unregisterNoisyReceiver()
        abandonAudioFocus()
        mediaSession?.let { session ->
            session.isActive = false
            session.release()
        }
        mediaSession = null
    }

    private fun disableDefaultFocusHighlights(view: View?) {
        if (view == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        view.defaultFocusHighlightEnabled = false
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                disableDefaultFocusHighlights(view.getChildAt(i))
            }
        }
    }
}
