// Copyright 2024 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package org.gchouse.polytope

import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Bundle
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

class MainActivity: FlutterActivity() {
    private val platformChannel = "org.gchouse.polytope/platform"
    private val xrChannel = "org.gchouse.polytope/xr"
    private var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var glesRenderer: PolytopeGlesRenderer? = null
    private var xrMethodChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, platformChannel)
            .setMethodCallHandler { call, result ->
                if (call.method == "isAndroidTv") {
                    val uiModeManager =
                        getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
                    val isTv =
                        uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
                        packageManager.hasSystemFeature(PackageManager.FEATURE_TELEVISION)
                    result.success(isTv)
                } else {
                    result.notImplemented()
                }
            }
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, xrChannel)
        xrMethodChannel = channel
        PolytopeXrBridge.onActionListener = { action ->
            runOnUiThread {
                xrMethodChannel?.invokeMethod("onXrAction", action)
            }
        }
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkXrSupport" -> {
                        val hasOpenXr = packageManager.hasSystemFeature(
                            "android.software.xr.api.openxr"
                        )
                        val hasAndroidXr = packageManager.hasSystemFeature(
                            "android.software.xr.api.spatial"
                        )
                        val hasArCore = isPackageInstalled("com.google.ar.core")
                        result.success(
                            mapOf(
                                "arCore" to hasArCore,
                                "openXr" to hasOpenXr,
                                "androidXr" to hasAndroidXr,
                            )
                        )
                    }
                    "startSession" -> {
                        stopXrSession()
                        val width = (call.argument<Number>("width")?.toInt() ?: 1280).coerceAtLeast(1)
                        val height = (call.argument<Number>("height")?.toInt() ?: 720).coerceAtLeast(1)
                        val entry = flutterEngine.renderer.createSurfaceTexture()
                        val renderer = PolytopeGlesRenderer(entry.surfaceTexture(), width, height)
                        renderer.start()
                        textureEntry = entry
                        glesRenderer = renderer
                        result.success(entry.id())
                    }
                    "resizeSession" -> {
                        val width = call.argument<Number>("width")?.toInt() ?: 1280
                        val height = call.argument<Number>("height")?.toInt() ?: 720
                        glesRenderer?.resize(width, height)
                        result.success(true)
                    }
                    "launchOpenXr" -> {
                        val spheres = call.argument<FloatArray>("spheres") ?: FloatArray(0)
                        val cylinders = call.argument<FloatArray>("cylinders") ?: FloatArray(0)
                        val sliceActive = call.argument<Boolean>("sliceActive") ?: false
                        val dim = call.argument<Int>("dim") ?: 4
                        val polyIndex = call.argument<Int>("polyIndex") ?: 0
                        val sliceFrac = call.argument<Number>("sliceFrac")?.toFloat() ?: 0.5f
                        val opaque = call.argument<Boolean>("opaque") ?: false
                        PolytopeXrBridge.nativeUpdateGeometry(spheres, cylinders)
                        val intent = Intent(this, PolytopeXrActivity::class.java).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            putExtra("sliceActive", sliceActive)
                            putExtra("dim", dim)
                            putExtra("polyIndex", polyIndex)
                            putExtra("sliceFrac", sliceFrac)
                            putExtra("opaque", opaque)
                        }
                        startActivity(intent)
                        result.success(true)
                    }
                    "updateXrState" -> {
                        val dim = call.argument<Int>("dim") ?: 4
                        val polyIndex = call.argument<Int>("polyIndex") ?: 0
                        val sliceActive = call.argument<Boolean>("sliceActive") ?: false
                        val sliceFrac = call.argument<Number>("sliceFrac")?.toFloat() ?: 0.5f
                        PolytopeXrBridge.activeActivity?.updateSceneState(
                            dim, polyIndex, sliceActive, sliceFrac
                        )
                        result.success(true)
                    }
                    "updateSliceComputeMs" -> {
                        val ms = call.argument<Number>("computeMs")?.toFloat() ?: 0f
                        PolytopeXrBridge.activeActivity?.updateSliceComputeMs(ms)
                        result.success(true)
                    }
                    "updateGeometry" -> {
                        val spheres = call.argument<FloatArray>("spheres") ?: FloatArray(0)
                        val cylinders = call.argument<FloatArray>("cylinders") ?: FloatArray(0)
                        glesRenderer?.updateGeometry(spheres, cylinders)
                        PolytopeXrBridge.nativeUpdateGeometry(spheres, cylinders)
                        result.success(true)
                    }
                    "updateCamera" -> {
                        val yaw = call.argument<Number>("yaw")?.toFloat() ?: 0f
                        val pitch = call.argument<Number>("pitch")?.toFloat() ?: 0.25f
                        val distance = call.argument<Number>("distance")?.toFloat() ?: 1.15f
                        glesRenderer?.updateCamera(yaw, pitch, distance)
                        result.success(true)
                    }
                    "stopSession" -> {
                        stopXrSession()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        PolytopeXrBridge.onActionListener = null
        stopXrSession()
        super.onDestroy()
    }

    private fun stopXrSession() {
        glesRenderer?.stop()
        glesRenderer = null
        textureEntry?.release()
        textureEntry = null
    }

    private fun isPackageInstalled(packageName: String): Boolean {
        return try {
            packageManager.getPackageInfo(packageName, 0)
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }
}
