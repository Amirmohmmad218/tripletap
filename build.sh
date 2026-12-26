#!/usr/bin/env bash
set -e

[ "$(uname -m)" = "x86_64" ] || { echo "ERROR: x86_64 server required"; exit 1; }
SUDO=""; [ "$(id -u)" = 0 ] || SUDO="sudo"

$SUDO apt-get update
$SUDO apt-get install -y openjdk-17-jdk-headless wget unzip
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64

TOOLS="$HOME/tripletap-tools"
export ANDROID_HOME="$TOOLS/sdk"
mkdir -p "$ANDROID_HOME/cmdline-tools"
cd "$TOOLS"

if [ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
  wget -O cmd.zip https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
  unzip -qo cmd.zip -d "$ANDROID_HOME/cmdline-tools"
  mv "$ANDROID_HOME/cmdline-tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
fi
SDKM="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
yes | "$SDKM" --licenses >/dev/null
"$SDKM" "platforms;android-34" "build-tools;34.0.0"

if [ ! -x "$TOOLS/gradle-8.7/bin/gradle" ]; then
  wget -O gradle.zip https://services.gradle.org/distributions/gradle-8.7-bin.zip
  unzip -qo gradle.zip
fi

P="$HOME/tripletap"
SRC="$P/app/src/main"
mkdir -p "$SRC/java/com/example/tripletap" "$SRC/res/xml"
cd "$P"

cat > settings.gradle <<'EOF'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "tripletap"
include ':app'
EOF

cat > build.gradle <<'EOF'
plugins {
    id 'com.android.application' version '8.5.2' apply false
    id 'org.jetbrains.kotlin.android' version '1.9.24' apply false
}
EOF

echo "org.gradle.jvmargs=-Xmx2g" > gradle.properties

cat > app/build.gradle <<'EOF'
plugins {
    id 'com.android.application'
    id 'org.jetbrains.kotlin.android'
}
android {
    namespace 'com.example.tripletap'
    compileSdk 34
    defaultConfig {
        applicationId 'com.example.tripletap'
        minSdk 26
        targetSdk 34
        versionCode 1
        versionName '1.0'
    }
    compileOptions {
        sourceCompatibility JavaVersion.VERSION_17
        targetCompatibility JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = '17' }
}
EOF

cat > "$SRC/AndroidManifest.xml" <<'EOF'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
  <application android:label="TripleTap" android:theme="@android:style/Theme.Material.Light">
    <activity android:name=".MainActivity" android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.MAIN"/>
        <category android:name="android.intent.category.LAUNCHER"/>
      </intent-filter>
    </activity>
    <service android:name=".TapService" android:exported="false"
        android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
      <intent-filter>
        <action android:name="android.accessibilityservice.AccessibilityService"/>
      </intent-filter>
      <meta-data android:name="android.accessibilityservice" android:resource="@xml/service"/>
    </service>
  </application>
</manifest>
EOF

cat > "$SRC/res/xml/service.xml" <<'EOF'
<accessibility-service xmlns:android="http://schemas.android.com/apk/res/android"
    android:accessibilityFeedbackType="feedbackGeneric"
    android:canPerformGestures="true"/>
EOF

cat > "$SRC/java/com/example/tripletap/MainActivity.kt" <<'EOF'
package com.example.tripletap

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import android.widget.Button

class MainActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val button = Button(this)
        button.text = "Open Accessibility Settings"
        button.setOnClickListener {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }
        setContentView(button)
    }
}
EOF

cat > "$SRC/java/com/example/tripletap/TapService.kt" <<'EOF'
package com.example.tripletap

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.view.WindowManager.LayoutParams
import android.view.accessibility.AccessibilityEvent
import android.widget.Button
import kotlin.math.hypot

class TapService : AccessibilityService() {
    private lateinit var wm: WindowManager
    private lateinit var catcher: View
    private lateinit var toggle: Button
    private lateinit var catcherParams: LayoutParams
    private val handler = Handler(Looper.getMainLooper())
    private var on = false

    private val passFlags = LayoutParams.FLAG_NOT_FOCUSABLE or
        LayoutParams.FLAG_LAYOUT_IN_SCREEN or LayoutParams.FLAG_NOT_TOUCHABLE
    private val catchFlags = LayoutParams.FLAG_NOT_FOCUSABLE or
        LayoutParams.FLAG_LAYOUT_IN_SCREEN

    override fun onServiceConnected() {
        wm = getSystemService(WINDOW_SERVICE) as WindowManager

        catcher = View(this)
        catcherParams = LayoutParams(
            LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT,
            LayoutParams.TYPE_ACCESSIBILITY_OVERLAY, passFlags, PixelFormat.TRANSLUCENT)
        val slop = ViewConfiguration.get(this).scaledTouchSlop
        var path = Path()
        var startX = 0f
        var startY = 0f
        var moved = false
        catcher.setOnTouchListener { _, e ->
            val x = e.rawX.coerceAtLeast(0f)
            val y = e.rawY.coerceAtLeast(0f)
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    path = Path().apply { moveTo(x, y) }
                    startX = x
                    startY = y
                    moved = false
                }
                MotionEvent.ACTION_MOVE -> {
                    path.lineTo(x, y)
                    if (hypot(x - startX, y - startY) > slop) moved = true
                }
                MotionEvent.ACTION_UP -> {
                    val time = (e.eventTime - e.downTime).coerceIn(40L, 10000L)
                    val long = time >= ViewConfiguration.getLongPressTimeout()
                    setCatching(false)
                    val gesturePath = path
                    handler.postDelayed({
                        if (moved) play(gesturePath, time, 1)
                        else play(Path().apply { moveTo(startX, startY) },
                            if (long) time else 40L, if (long) 1 else 3)
                    }, 60)
                }
            }
            true
        }
        wm.addView(catcher, catcherParams)

        toggle = Button(this)
        toggle.text = "3x OFF"
        toggle.setOnClickListener {
            on = !on
            toggle.text = if (on) "3x ON" else "3x OFF"
            setCatching(on)
        }
        val p = LayoutParams(
            LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT,
            LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT)
        p.gravity = Gravity.START or Gravity.CENTER_VERTICAL
        wm.addView(toggle, p)
    }

    private fun setCatching(catching: Boolean) {
        catcherParams.flags = if (catching) catchFlags else passFlags
        wm.updateViewLayout(catcher, catcherParams)
    }

    private fun play(path: Path, time: Long, left: Int) {
        if (left == 0) {
            setCatching(on)
            return
        }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, time))
            .build()
        val sent = dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(g: GestureDescription?) {
                handler.postDelayed({ play(path, time, left - 1) }, 80)
            }
            override fun onCancelled(g: GestureDescription?) {
                setCatching(on)
            }
        }, null)
        if (!sent) setCatching(on)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (::toggle.isInitialized) {
            wm.removeView(toggle)
            wm.removeView(catcher)
        }
        super.onDestroy()
    }
}
EOF

"$TOOLS/gradle-8.7/bin/gradle" --no-daemon assembleDebug

mkdir -p "$HOME/apk"
cp app/build/outputs/apk/debug/app-debug.apk "$HOME/apk/tripletap.apk"
echo "DONE: $HOME/apk/tripletap.apk"
