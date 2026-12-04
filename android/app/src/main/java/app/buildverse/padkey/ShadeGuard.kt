package app.buildverse.padkey

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent

/**
 * Keeps the notification shade closed while PadKey is on screen, so a swipe down from the top edge can't pull it over
 * the touchpad. Apps targeting Android 13+ can no longer collapse the shade themselves; an accessibility service can
 * (GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE, Android 12+). It does nothing while PadKey is in the background, reads no
 * screen content (only "a System UI window changed"), and the user switches it on once in Accessibility settings.
 * Swipe-up Home / Recents is untouched.
 */
class ShadeGuard : AccessibilityService() {
    private val main = Handler(Looper.getMainLooper())

    override fun onServiceConnected() { instance = this }
    override fun onDestroy() { if (instance === this) instance = null; super.onDestroy() }
    override fun onInterrupt() {}

    override fun onAccessibilityEvent(e: AccessibilityEvent) {
        if (e.packageName == "com.android.systemui") dismissSoon()
    }

    /** Collapse now and once more shortly after, in case the shade was still animating open. */
    fun dismissSoon() {
        if (!active()) return
        dismiss()
        main.postDelayed({ dismiss() }, 120)
    }

    private fun dismiss() {
        if (active() && Build.VERSION.SDK_INT >= 31) performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
    }

    companion object {
        @Volatile var instance: ShadeGuard? = null
        /** True while MainActivity is resumed (set from onResume / onPause). */
        @Volatile var foreground = false

        fun active() = foreground && Prefs.blockShade

        fun enabled(ctx: Context): Boolean {
            val me = ComponentName(ctx, ShadeGuard::class.java).flattenToString()
            val list = Settings.Secure.getString(ctx.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: ""
            return list.split(':').any { it.equals(me, ignoreCase = true) }
        }
    }
}
