// Copyright 2026 Google LLC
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

import android.app.Activity
import android.os.Bundle
import android.util.Log
import kotlin.math.abs

/**
 * Full Space OpenXR Activity rendering Polytope spheres and cylinders
 * stereoscopically in passthrough/VR via OpenGL ES 3.0 instancing.
 */
class PolytopeXrActivity : Activity() {
    @Volatile
    private var subMenu = PolytopeXrPanel.SUB_MAIN

    @Volatile
    private var hoveredId: String? = null

    @Volatile
    private var draggingSlider = false

    @Volatile
    private var modeIndex = 0

    @Volatile
    private var dim = 4

    @Volatile
    private var polyIndex = 0

    @Volatile
    private var sliceOn = false

    @Volatile
    private var sliceFrac = 0.5f

    @Volatile
    private var opaque = false

    // Slice animation matching lib/webxr_menu.dart (0=paused, 1=1x, 2=2x, 3=3x).
    @Volatile
    private var sliceSpeedLevel = 0
    private var sliceDir = 1f
    private var lastTickNs = 0L
    private var lastSliceDispatchNs = 0L
    @Volatile
    private var smoothedComputeMs = 0f

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Log.i("PolytopeXrActivity", "onCreate: launching OpenXR Full Space session")
        dim = intent?.getIntExtra("dim", 4) ?: 4
        polyIndex = intent?.getIntExtra("polyIndex", 0) ?: 0
        sliceOn = intent?.getBooleanExtra("sliceActive", false) ?: false
        sliceFrac = intent?.getFloatExtra("sliceFrac", 0.5f) ?: 0.5f
        opaque = intent?.getBooleanExtra("opaque", false) ?: false
    }

    override fun onStart() {
        super.onStart()
        lastTickNs = System.nanoTime()
        PolytopeXrBridge.activeActivity = this
        pushPanelTexture()
        PolytopeXrBridge.nativeStart(this, opaque)
    }

    override fun onStop() {
        if (PolytopeXrBridge.activeActivity === this) {
            PolytopeXrBridge.activeActivity = null
        }
        PolytopeXrBridge.nativeStop()
        super.onStop()
    }

    fun updateSliceComputeMs(computeMs: Float) {
        val clamped = computeMs.coerceIn(0f, 5000f)
        smoothedComputeMs = if (smoothedComputeMs <= 0f) {
            clamped
        } else {
            smoothedComputeMs * 0.6f + clamped * 0.4f
        }
    }

    fun updateSceneState(
        newDim: Int,
        newPolyIndex: Int,
        newSliceOn: Boolean,
        newSliceFrac: Float,
    ) {
        val polyOrDimChanged = newDim != dim || newPolyIndex != polyIndex
        val changed = polyOrDimChanged || newSliceOn != sliceOn ||
            abs(newSliceFrac - sliceFrac) > 0.002f
        if (changed) {
            if (polyOrDimChanged) {
                smoothedComputeMs = 0f
            }
            dim = newDim
            polyIndex = newPolyIndex
            sliceOn = newSliceOn
            sliceFrac = newSliceFrac
            if (!sliceOn) sliceSpeedLevel = 0
            pushPanelTexture()
        }
    }

    /**
     * Handles ray hover/click/slider-drag/grab-bar on the floating panel
     * and ticks smooth slice animation.
     */
    fun handlePanelPointer(u: Float, v: Float, pressed: Boolean, held: Boolean): Int {
        var needsRedraw = false

        // Advance slice animation when playing.
        val nowNs = System.nanoTime()
        val dt = ((nowNs - lastTickNs) / 1e9).toFloat().coerceIn(0f, 0.1f)
        lastTickNs = nowNs
        if (sliceSpeedLevel > 0 && sliceOn && !draggingSlider) {
            val baseSpeed = 0.08f / 3f
            // Automatically slow down when heavy polytopes (120-cell/600-cell)
            // take longer than ~40ms per slice update in Dart.
            val adaptiveFactor = if (smoothedComputeMs > 40f) {
                (40f / smoothedComputeMs).coerceIn(0.10f, 1.0f)
            } else {
                1.0f
            }
            val speedFrac = baseSpeed * sliceSpeedLevel * adaptiveFactor
            var next = sliceFrac + sliceDir * speedFrac * dt
            if (next >= 1f) {
                next = 1f
                sliceDir = -1f
            } else if (next <= 0f) {
                next = 0f
                sliceDir = 1f
            }
            sliceFrac = next
            needsRedraw = true
            // Pace dispatches at least as slow as Dart's measured compute time.
            val minIntervalNs = ((smoothedComputeMs * 1.1f).coerceAtLeast(66f) * 1_000_000L).toLong()
            if (nowNs - lastSliceDispatchNs >= minIntervalNs) {
                lastSliceDispatchNs = nowNs
                PolytopeXrBridge.dispatchPanelAction("setSlice:$sliceFrac")
            }
        }

        if (!held) {
            draggingSlider = false
        }

        val hitId = if (u >= 0f && v >= 0f) {
            PolytopeXrPanel.hitTest(u, v, subMenu, dim, polyIndex, modeIndex, sliceOn)
        } else {
            null
        }

        if (hitId != hoveredId) {
            hoveredId = hitId
            needsRedraw = true
        }

        // Top grab bar: signal C++ to move the panel with the hand.
        if (pressed && hitId == "grab_bar") {
            if (needsRedraw) pushPanelTexture()
            return PolytopeXrBridge.RESULT_GRAB_PANEL
        }

        // Handle active slider dragging.
        if ((draggingSlider && held && u >= 0f) || (pressed && hitId == "slice_slider")) {
            draggingSlider = true
            sliceSpeedLevel = 0
            val frac = PolytopeXrPanel.sliderFracFromU(u)
            if (!sliceOn || abs(frac - sliceFrac) > 0.004f) {
                sliceOn = true
                sliceFrac = frac
                needsRedraw = true
                if (nowNs - lastSliceDispatchNs >= 50_000_000L) {
                    lastSliceDispatchNs = nowNs
                    PolytopeXrBridge.dispatchPanelAction("setSlice:$frac")
                }
            }
            if (needsRedraw) pushPanelTexture()
            return PolytopeXrBridge.RESULT_NONE
        }

        var result = PolytopeXrBridge.RESULT_NONE
        if (pressed && hitId != null) {
            when {
                hitId == "open_mode" -> {
                    subMenu = PolytopeXrPanel.SUB_MODE
                    needsRedraw = true
                }
                hitId == "open_dim" -> {
                    subMenu = PolytopeXrPanel.SUB_DIM
                    needsRedraw = true
                }
                hitId == "open_poly" -> {
                    subMenu = PolytopeXrPanel.SUB_POLY
                    needsRedraw = true
                }
                hitId == "open_orient" -> {
                    subMenu = PolytopeXrPanel.SUB_ORIENT
                    needsRedraw = true
                }
                hitId == "back" -> {
                    subMenu = PolytopeXrPanel.SUB_MAIN
                    needsRedraw = true
                }
                hitId.startsWith("mode_") -> {
                    val m = hitId.removePrefix("mode_").toIntOrNull()
                    if (m != null) {
                        modeIndex = m
                        subMenu = PolytopeXrPanel.SUB_MAIN
                        needsRedraw = true
                        result = PolytopeXrBridge.RESULT_MODE_R3 + m
                    }
                }
                hitId.startsWith("snap_") -> {
                    val idx = hitId.removePrefix("snap_").toIntOrNull()
                    if (idx != null) {
                        subMenu = PolytopeXrPanel.SUB_MAIN
                        needsRedraw = true
                        PolytopeXrBridge.dispatchPanelAction("snap:$idx")
                        result = PolytopeXrBridge.RESULT_STOP_SPIN
                    }
                }
                hitId == "toggle_slice" -> {
                    sliceOn = !sliceOn
                    if (!sliceOn) sliceSpeedLevel = 0
                    needsRedraw = true
                    PolytopeXrBridge.dispatchPanelAction("toggleSlice")
                }
                hitId == "slice_faster" -> {
                    if (!sliceOn) {
                        sliceOn = true
                        PolytopeXrBridge.dispatchPanelAction("toggleSlice")
                    }
                    sliceSpeedLevel = (sliceSpeedLevel + 1).coerceAtMost(3)
                    needsRedraw = true
                }
                hitId == "slice_slower" -> {
                    sliceSpeedLevel = (sliceSpeedLevel - 1).coerceAtLeast(0)
                    needsRedraw = true
                }
                hitId == "stop_spin" -> {
                    subMenu = PolytopeXrPanel.SUB_MAIN
                    needsRedraw = true
                    result = PolytopeXrBridge.RESULT_STOP_SPIN
                }
                hitId == "reset" -> {
                    subMenu = PolytopeXrPanel.SUB_MAIN
                    needsRedraw = true
                    result = PolytopeXrBridge.RESULT_RESET
                }
                hitId == "exit" -> {
                    result = PolytopeXrBridge.RESULT_EXIT
                }
                hitId.startsWith("dim_") -> {
                    val d = hitId.removePrefix("dim_").toIntOrNull()
                    if (d != null) {
                        dim = d
                        if (modeIndex == 1 && dim < 4) {
                            modeIndex = 0
                            result = PolytopeXrBridge.RESULT_MODE_R3
                        } else if (modeIndex == 2 && dim < 5) {
                            modeIndex = 0
                            result = PolytopeXrBridge.RESULT_MODE_R3
                        }
                        subMenu = PolytopeXrPanel.SUB_MAIN
                        needsRedraw = true
                        PolytopeXrBridge.dispatchPanelAction("setDim:$d")
                    }
                }
                hitId.startsWith("poly_") -> {
                    val idx = hitId.removePrefix("poly_").toIntOrNull()
                    if (idx != null) {
                        polyIndex = idx
                        sliceOn = false
                        sliceSpeedLevel = 0
                        smoothedComputeMs = 0f
                        subMenu = PolytopeXrPanel.SUB_MAIN
                        needsRedraw = true
                        PolytopeXrBridge.dispatchPanelAction("setPoly:$idx")
                    }
                }
            }
        }

        if (needsRedraw) {
            pushPanelTexture()
        }
        return result
    }

    private fun pushPanelTexture() {
        val rgba = PolytopeXrPanel.renderRgba(
            subMenu,
            hoveredId,
            dim,
            polyIndex,
            modeIndex,
            sliceOn,
            sliceFrac,
            sliceSpeedLevel,
        )
        PolytopeXrBridge.nativeUpdatePanelTexture(
            rgba,
            PolytopeXrPanel.WIDTH,
            PolytopeXrPanel.HEIGHT,
        )
    }
}
