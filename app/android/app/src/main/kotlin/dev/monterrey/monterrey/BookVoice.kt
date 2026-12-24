package dev.monterrey.monterrey

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.MediaPlayer
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

/**
 * Reads sentences aloud with the device's own voices, on with the screen locked, and hands the lock
 * screen's and headphones' controls to the app (B15.5): lib/reader/device_voice.dart.
 */
class BookVoice(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "dev.monterrey/speech").apply { setMethodCallHandler(::handle) }
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)

    private var speech: TextToSpeech? = null
    private var ready: Boolean? = null
    private val waiting = mutableListOf<(TextToSpeech?) -> Unit>()

    /** What's being said, and who is told when it's over. */
    private var saying: Pair<String, MethodChannel.Result>? = null
    private var count = 0

    /** A book's own recording (B15.6): the file it's playing, and what looks for the end of the part. */
    private var player: Pair<String, MediaPlayer>? = null
    private var watch: Runnable? = null

    internal var session: MediaSession? = null
        private set
    private var playing = false
    private var title = ""
    private var author = ""

    private val spoken = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    /** A call, an alarm or another app's sound. */
    private val lost = AudioManager.OnAudioFocusChangeListener { change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) tell("pause")
    }
    private val focus = if (Build.VERSION.SDK_INT >= 26) {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(spoken).setWillPauseWhenDucked(true).setOnAudioFocusChangeListener(lost, main).build()
    } else {
        null
    }

    /** Headphones pulled out: nobody wants the book read to the whole train. */
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = tell("pause")
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "voices" -> withSpeech { speech ->
                result.success(
                    runCatching { speech?.voices }.getOrNull().orEmpty()
                        .filter { TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features.orEmpty() }
                        .sortedBy { it.name }
                        .map {
                            mapOf(
                                "id" to it.name, "name" to it.name, "language" to it.locale.toLanguageTag(),
                                "network" to it.isNetworkConnectionRequired,
                            )
                        },
                )
            }
            "begin" -> {
                title = call.argument<String>("title").orEmpty()
                author = call.argument<String>("author").orEmpty()
                begin()
                result.success(null)
            }
            "speak" -> withSpeech { speech ->
                if (speech == null) {
                    return@withSpeech result.error("unavailable", "This device has no speech service", null)
                }
                stop()
                val voice = call.argument<String>("voice")
                // Never another one: that could be a voice that needs a network.
                val own = runCatching { speech.voices }.getOrNull()
                    ?.firstOrNull { it.name == voice && !it.isNetworkConnectionRequired }
                if (own == null || speech.setVoice(own) != TextToSpeech.SUCCESS) {
                    return@withSpeech result.error("unavailable", "This voice is gone", null)
                }
                speech.setSpeechRate((call.argument<Double>("speed") ?: 1.0).toFloat())
                val id = "aloud-${++count}"
                saying = id to result
                if (speech.speak(call.argument<String>("text").orEmpty(), TextToSpeech.QUEUE_FLUSH, Bundle(), id) !=
                    TextToSpeech.SUCCESS
                ) {
                    saying = null
                    result.error("unavailable", "This device could not read aloud", null)
                }
            }
            "play" -> play(call, result)
            "stop" -> {
                stop()
                result.success(null)
            }
            "playing" -> {
                playing = call.argument<Boolean>("playing") == true
                if (playing) takeFocus()
                show()
                result.success(null)
            }
            "end" -> {
                end()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** The speech service, once it has started; null when the device has none. */
    private fun withSpeech(use: (TextToSpeech?) -> Unit) {
        when (ready) {
            true -> return use(speech)
            false -> return use(null)
            null -> waiting += use
        }
        if (speech != null) return
        speech = TextToSpeech(context) { status ->
            main.post {
                ready = status == TextToSpeech.SUCCESS
                speech?.setAudioAttributes(spoken)
                speech?.setOnUtteranceProgressListener(progress)
                waiting.toList().also { waiting.clear() }.forEach { it(speech.takeIf { ready == true }) }
                // It may be there the next time: a service can be installed or turned on.
                if (ready == false) {
                    speech = null
                    ready = null
                }
            }
        }
    }

    private val progress = object : UtteranceProgressListener() {
        override fun onStart(id: String) {}
        override fun onDone(id: String) = over(id) { it.success(true) }

        @Deprecated("Deprecated in Java")
        override fun onError(id: String) = over(id) { it.error("unavailable", "This device could not read aloud", null) }
        override fun onStop(id: String, interrupted: Boolean) = over(id) { it.success(false) }
    }

    private fun over(id: String, tell: (MethodChannel.Result) -> Unit) {
        main.post {
            // One that was stopped may be reported after the next has begun.
            val now = saying?.takeIf { it.first == id } ?: return@post
            saying = null
            tell(now.second)
        }
    }

    private fun stop() {
        val now = saying
        saying = null
        speech?.stop()
        watch?.let(main::removeCallbacks)
        watch = null
        player?.second?.run { if (isPlaying) pause() }
        now?.second?.success(false)
    }

    /**
     * A part of a recording. The sound goes on after it, so that the next part, asked for at once,
     * follows without a gap.
     */
    private fun play(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path").orEmpty()
        val begin = ((call.argument<Double>("begin") ?: 0.0) * 1000).toInt()
        val end = call.argument<Double>("end")?.let { (it * 1000).toInt() } ?: Int.MAX_VALUE
        val speed = (call.argument<Double>("speed") ?: 1.0).toFloat()
        watch?.let(main::removeCallbacks)
        saying?.second?.success(false)
        val id = "part-${++count}"
        saying = id to result
        fun failed() = over(id) { it.error("unavailable", "The recording could not be played", null) }
        fun start(sound: MediaPlayer) {
            if (saying?.first != id) return
            try {
                sound.playbackParams = sound.playbackParams.setSpeed(speed) // starts it too
                if (!sound.isPlaying) sound.start()
            } catch (_: IllegalStateException) {
                return failed()
            }
            val look = object : Runnable {
                override fun run() {
                    if (saying?.first != id) return
                    // It stops by itself at its very end.
                    if (!sound.isPlaying || sound.currentPosition >= end - 20) return over(id) { it.success(true) }
                    main.postDelayed(this, 30)
                }
            }
            watch = look
            main.postDelayed(look, 30)
        }
        val open = player?.takeIf { it.first == path }?.second
        if (open != null) {
            if (open.isPlaying && abs(open.currentPosition - begin) <= 350) return start(open)
            open.setOnSeekCompleteListener { start(it) }
            open.seekTo(begin)
            return
        }
        player?.second?.release()
        player = null
        val sound = MediaPlayer()
        try {
            sound.setAudioAttributes(spoken)
            sound.setWakeMode(context, PowerManager.PARTIAL_WAKE_LOCK)
            sound.setDataSource(path)
        } catch (_: Exception) {
            sound.release()
            return failed()
        }
        player = path to sound
        sound.setOnErrorListener { _, _, _ ->
            if (player?.second === sound) player = null
            sound.release()
            failed()
            true
        }
        sound.setOnPreparedListener {
            it.setOnSeekCompleteListener { ready -> start(ready) }
            it.seekTo(begin)
        }
        sound.prepareAsync()
    }

    internal fun tell(command: String) {
        main.post { if (session != null) channel.invokeMethod("command", command) }
    }

    private fun begin() {
        if (session == null) {
            session = MediaSession(context, "Cafe").apply {
                setCallback(object : MediaSession.Callback() {
                    override fun onPlay() = tell("play")
                    override fun onPause() = tell("pause")
                    override fun onSkipToNext() = tell("next")
                    override fun onSkipToPrevious() = tell("previous")
                    override fun onStop() = tell("pause")
                }, main)
                isActive = true
            }
            context.registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        }
        session?.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, author)
                .build(),
        )
        playing = true
        takeFocus()
        show()
        reading = this
        val service = Intent(context, BookVoiceService::class.java)
        if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(service) else context.startService(service)
    }

    private fun takeFocus() {
        if (Build.VERSION.SDK_INT >= 26) {
            audio.requestAudioFocus(focus!!)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(lost, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        }
    }

    private fun show() {
        val session = session ?: return
        session.setPlaybackState(
            PlaybackState.Builder()
                .setActions(
                    PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
                        PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS,
                )
                .setState(
                    if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    PlaybackState.PLAYBACK_POSITION_UNKNOWN, if (playing) 1f else 0f,
                )
                .build(),
        )
        if (reading === this) {
            context.getSystemService(NotificationManager::class.java).notify(BookVoiceService.ID, notification())
        }
    }

    internal fun notification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            context.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Read aloud", NotificationManager.IMPORTANCE_LOW),
            )
            Notification.Builder(context, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        fun action(icon: Int, label: String, command: String) = Notification.Action.Builder(
            Icon.createWithResource(context, icon), label,
            PendingIntent.getService(
                context, command.hashCode(), Intent(context, BookVoiceService::class.java).setAction(command),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            ),
        ).build()
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
            PendingIntent.getActivity(context, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_lock_silent_mode_off)
            .setContentTitle(title)
            .setContentText(author)
            .setContentIntent(open)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(playing)
            .addAction(action(android.R.drawable.ic_media_previous, "Previous sentence", "previous"))
            .addAction(
                if (playing) action(android.R.drawable.ic_media_pause, "Pause", "pause")
                else action(android.R.drawable.ic_media_play, "Play", "play"),
            )
            .addAction(action(android.R.drawable.ic_media_next, "Next sentence", "next"))
            .setStyle(Notification.MediaStyle().setMediaSession(session?.sessionToken).setShowActionsInCompactView(0, 1, 2))
            .build()
    }

    private fun end() {
        stop()
        player?.second?.release()
        player = null
        val session = session ?: return
        this.session = null
        session.isActive = false
        session.release()
        context.unregisterReceiver(unplugged)
        if (Build.VERSION.SDK_INT >= 26) {
            audio.abandonAudioFocusRequest(focus!!)
        } else {
            @Suppress("DEPRECATION")
            audio.abandonAudioFocus(lost)
        }
        if (reading === this) {
            reading = null
            // One that hasn't begun may not be stopped yet: it sees that nothing is read, and stops itself.
            if (BookVoiceService.begun) context.stopService(Intent(context, BookVoiceService::class.java))
        }
    }

    /** The app is closing. */
    fun close() {
        channel.setMethodCallHandler(null)
        end()
        speech?.shutdown()
        speech = null
        ready = null
    }

    companion object {
        private const val CHANNEL = "read-aloud"

        /** The one whose book is being read, for the service. */
        internal var reading: BookVoice? = null
    }
}

/** Keeps the app reading with the screen locked, and shows its controls. */
class BookVoiceService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    @SuppressLint("InlinedApi")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val voice = BookVoice.reading
        if (voice?.session == null) {
            // Ended before the service had begun, which must show something all the same.
            if (Build.VERSION.SDK_INT >= 26 && intent?.action == null) {
                startForeground(ID, Notification.Builder(this, "read-aloud").setSmallIcon(android.R.drawable.ic_media_pause).build())
            }
            stopSelf()
            return START_NOT_STICKY
        }
        val command = intent?.action
        if (command != null) {
            voice.tell(command)
        } else if (Build.VERSION.SDK_INT >= 29) {
            startForeground(ID, voice.notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(ID, voice.notification())
        }
        if (command == null) begun = true
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        begun = false
        super.onDestroy()
    }

    /** Swiped away: the app's own part is gone, and so are the pages. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        BookVoice.reading?.tell("pause")
        stopSelf()
    }

    companion object {
        const val ID = 15_005

        /** Whether it has shown its notification. */
        internal var begun = false
    }
}
