package chat.tox.btox

import io.flutter.embedding.engine.FlutterEngine
import org.unifiedpush.flutter.connector.Plugin
import org.unifiedpush.flutter.connector.UnifiedPushService

/**
 * We start Dart for a push if no engine is listening. The plugin only does that
 * in a process that never had an engine, but when bTox stops, Android may keep
 * its process without one. A push would then wait until bTox opens again.
 */
class PushService : UnifiedPushService() {
    override fun onCreate() {
        if (Plugin.count > 0 && Plugin.calls.subscriptionCount.value == 0) {
            // A new engine would take the calls kept for engines that are gone.
            // They are out of date, and the push app sends the endpoint again
            // when bTox starts.
            Plugin.calls.resetReplayCache()
            engine?.destroy()
            engine = getEngine(this).also {
                if (it.plugins.get(Plugin::class.java) == null) {
                    it.plugins.add(Plugin())
                }
            }
        }
        super.onCreate()
    }

    private companion object {
        // The engine we started last. It stops listening when bTox opens.
        var engine: FlutterEngine? = null
    }
}
