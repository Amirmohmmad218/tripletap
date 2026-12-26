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
        versionCode 5
        versionName '1.4'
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
import android.graphics.Color
import android.graphics.Path
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.WindowManager
import android.view.WindowManager.LayoutParams
import android.view.accessibility.AccessibilityEvent
import android.widget.Button
import android.widget.TextView

private const val TAP_MS = 40L   // length of each tap
private const val GAP_MS = 80L   // pause between taps

class TapService : AccessibilityService() {
    private lateinit var wm: WindowManager
    private lateinit var target: TextView
    private lateinit var button: Button
    private lateinit var targetParams: LayoutParams
    private val handler = Handler(Looper.getMainLooper())
    private var editing = true
    private var busy = false
    private var pending = 0   // taps still waiting to be sent
    private var retries = 0

    override fun onServiceConnected() {
        wm = getSystemService(WINDOW_SERVICE) as WindowManager
        val size = (48 * resources.displayMetrics.density).toInt()

        target = TextView(this)
        target.text = "+"
        target.textSize = 24f
        target.gravity = Gravity.CENTER
        target.setTextColor(Color.WHITE)
        target.setBackgroundColor(Color.argb(140, 255, 0, 0))
        targetParams = LayoutParams(
            size, size, LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT)
        targetParams.gravity = Gravity.TOP or Gravity.START
        targetParams.x = resources.displayMetrics.widthPixels / 2
        targetParams.y = resources.displayMetrics.heightPixels / 2

        var startX = 0
        var startY = 0
        var downX = 0f
        var downY = 0f
        target.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    startX = targetParams.x
                    startY = targetParams.y
                    downX = e.rawX
                    downY = e.rawY
                }
                MotionEvent.ACTION_MOVE -> {
                    targetParams.x = startX + (e.rawX - downX).toInt()
                    targetParams.y = startY + (e.rawY - downY).toInt()
                    wm.updateViewLayout(target, targetParams)
                }
            }
            true
        }
        wm.addView(target, targetParams)

        button = Button(this)
        button.text = "SET"
        val editAgain = Runnable {
            pending = 0
            setEditing(true)
        }
        // react as soon as the finger goes down, even if other fingers are held
        button.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    if (editing) setEditing(false)
                    else {
                        fire()
                        handler.postDelayed(editAgain, 700)
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL ->
                    handler.removeCallbacks(editAgain)
            }
            true
        }
        val p = LayoutParams(
            LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT,
            LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            LayoutParams.FLAG_NOT_FOCUSABLE or LayoutParams.FLAG_SPLIT_TOUCH,
            PixelFormat.TRANSLUCENT)
        p.gravity = Gravity.START or Gravity.CENTER_VERTICAL
        wm.addView(button, p)
    }

    private fun setEditing(value: Boolean) {
        editing = value
        button.text = if (value) "SET" else "3x"
        targetParams.flags = if (value) LayoutParams.FLAG_NOT_FOCUSABLE
            else LayoutParams.FLAG_NOT_FOCUSABLE or LayoutParams.FLAG_NOT_TOUCHABLE
        wm.updateViewLayout(target, targetParams)
    }

    private fun fire() {
        pending += 3
        if (busy) return
        busy = true
        handler.postDelayed({ tapNext() }, 50)
    }

    private fun tapNext() {
        if (pending == 0) {
            busy = false
            return
        }
        val pos = IntArray(2)
        target.getLocationOnScreen(pos)
        val path = Path().apply {
            moveTo(pos[0] + target.width / 2f, pos[1] + target.height / 2f)
        }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, TAP_MS))
            .build()
        val sent = dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(g: GestureDescription?) {
                done()
            }
            override fun onCancelled(g: GestureDescription?) {
                retry()
            }
        }, null)
        if (!sent) retry()
    }

    private fun done() {
        if (pending > 0) pending--
        retries = 0
        handler.postDelayed({ tapNext() }, GAP_MS)
    }

    // a real finger can cancel a tap, so try it again a few times
    private fun retry() {
        if (++retries > 5) done()
        else handler.postDelayed({ tapNext() }, GAP_MS)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (::button.isInitialized) {
            wm.removeView(button)
            wm.removeView(target)
        }
        super.onDestroy()
    }
}
EOF

"$TOOLS/gradle-8.7/bin/gradle" --no-daemon assembleDebug

mkdir -p "$HOME/apk"
cp app/build/outputs/apk/debug/app-debug.apk "$HOME/apk/tripletap.apk"
echo "DONE: $HOME/apk/tripletap.apk"
