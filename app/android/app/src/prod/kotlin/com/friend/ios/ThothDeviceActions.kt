package com.friend.ios

import android.app.Activity
import io.flutter.embedding.engine.FlutterEngine

/** No device control service or administrator in the public variant. */
internal object ThothDeviceActions {
    fun register(activity: Activity, engine: FlutterEngine) = Unit
}
