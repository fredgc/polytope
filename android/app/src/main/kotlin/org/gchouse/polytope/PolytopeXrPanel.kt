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

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import java.nio.ByteBuffer

/**
 * Single-source-of-truth floating 3D OpenXR menu renderer & hit-tester.
 * Wide 2-row layout with a top grab tab for repositioning in 3D:
 * - Top tab: grab bar to move the panel out of the way
 * - Row 1: Mode ▾ | Dim ▾ | Polytope ▾ | Orient ▾ | Exit XR
 * - Row 2: ☑ Slice | − | Wide Draggable Slice Slider | +
 */
object PolytopeXrPanel {
    const val WIDTH = 960
    const val HEIGHT = 280

    const val SUB_MAIN = 0
    const val SUB_MODE = 1
    const val SUB_DIM = 2
    const val SUB_POLY = 3
    const val SUB_ORIENT = 4

    val MODE_LABELS = arrayOf("R3", "R4", "R5", "Zolly", "Move", "Scale")

    val POLY_NAMES = arrayOf(
        "Simplex",
        "Cube",
        "Cross Type",
        "Dodecahedron",
        "Icosahedron",
        "24 Cell",
        "120 Cell",
        "600 Cell",
    )

    private val SNAP_LABELS = arrayOf(
        "Vertex First",
        "Edge First",
        "Face First",
        "3-Cell First",
    )

    private const val PAD = 16f
    private const val GAP = 12f
    private const val GRAB_H = 38f

    // Row 2 slider geometry.
    private const val SLICE_CHECK_W = 140f
    private const val SPEED_BTN_W = 68f
    const val SLIDER_BOX_LEFT = PAD + SLICE_CHECK_W + GAP + SPEED_BTN_W + GAP
    const val SLIDER_BOX_RIGHT = WIDTH - PAD - SPEED_BTN_W - GAP
    const val SLIDER_TRACK_LEFT = SLIDER_BOX_LEFT + 26f
    const val SLIDER_TRACK_RIGHT = SLIDER_BOX_RIGHT - 26f
    const val ROW2_TOP = 164f
    const val ROW2_BOTTOM = 262f

    data class Button(
        val id: String,
        val label: String,
        val rect: RectF,
        val active: Boolean = false,
        val danger: Boolean = false,
        val enabled: Boolean = true,
        val isCheckbox: Boolean = false,
        val isSlider: Boolean = false,
        val isGrabBar: Boolean = false,
    )

    fun buildButtons(
        subMenu: Int,
        dim: Int,
        polyIndex: Int,
        modeIndex: Int,
        sliceOn: Boolean,
    ): List<Button> {
        val list = mutableListOf<Button>()

        // Always include the top grab tab so the panel can be moved from any view.
        list.add(
            Button(
                id = "grab_bar",
                label = "",
                rect = RectF(WIDTH * 0.25f, 4f, WIDTH * 0.75f, GRAB_H),
                isGrabBar = true,
            )
        )

        when (subMenu) {
            SUB_MAIN -> {
                // Row 1: 4 menus (Mode, Dim, Polytope, Orient) + Exit XR
                val row1Top = GRAB_H + 10f
                val row1H = 100f
                val exitW = 140f
                val menusTotalW = WIDTH - PAD * 2f - exitW - GAP * 4f
                val modeW = menusTotalW * 0.24f
                val dimW = menusTotalW * 0.20f
                val polyW = menusTotalW * 0.34f
                val orientW = menusTotalW - modeW - dimW - polyW

                val modeLabel = MODE_LABELS.getOrElse(modeIndex) { "R3" }
                val polyName = POLY_NAMES.getOrElse(polyIndex) { "Simplex" }
                val shortPoly = if (polyName.length > 13) polyName.take(12) else polyName

                var x = PAD
                list.add(Button("open_mode", "Mode: $modeLabel ▾", RectF(x, row1Top, x + modeW, row1Top + row1H), active = modeIndex > 0))
                x += modeW + GAP
                list.add(Button("open_dim", "Dim: ${dim}D ▾", RectF(x, row1Top, x + dimW, row1Top + row1H)))
                x += dimW + GAP
                list.add(Button("open_poly", "$shortPoly ▾", RectF(x, row1Top, x + polyW, row1Top + row1H)))
                x += polyW + GAP
                list.add(Button("open_orient", "Orient ▾", RectF(x, row1Top, x + orientW, row1Top + row1H)))
                x += orientW + GAP
                list.add(Button("exit", "Exit XR", RectF(x, row1Top, WIDTH - PAD, row1Top + row1H), danger = true))

                // Row 2: Slice Checkbox | − | Wide Slider | +
                list.add(
                    Button(
                        id = "toggle_slice",
                        label = "Slice",
                        rect = RectF(PAD, ROW2_TOP, PAD + SLICE_CHECK_W, ROW2_BOTTOM),
                        active = sliceOn,
                        isCheckbox = true,
                    )
                )
                val minusLeft = PAD + SLICE_CHECK_W + GAP
                list.add(
                    Button(
                        id = "slice_slower",
                        label = "−",
                        rect = RectF(minusLeft, ROW2_TOP, minusLeft + SPEED_BTN_W, ROW2_BOTTOM),
                    )
                )
                list.add(
                    Button(
                        id = "slice_slider",
                        label = "",
                        rect = RectF(SLIDER_BOX_LEFT, ROW2_TOP, SLIDER_BOX_RIGHT, ROW2_BOTTOM),
                        active = sliceOn,
                        isSlider = true,
                    )
                )
                val plusLeft = WIDTH - PAD - SPEED_BTN_W
                list.add(
                    Button(
                        id = "slice_faster",
                        label = "+",
                        rect = RectF(plusLeft, ROW2_TOP, WIDTH - PAD, ROW2_BOTTOM),
                    )
                )
            }

            SUB_MODE -> {
                // 6 pointer modes in one clean row + Back.
                val top = 86f
                val h = 104f
                val btnW = (WIDTH - PAD * 2f - GAP * 5f) / 6f
                for (i in MODE_LABELS.indices) {
                    val left = PAD + i * (btnW + GAP)
                    val enabled = when (i) {
                        1 -> dim >= 4
                        2 -> dim >= 5
                        else -> true
                    }
                    list.add(
                        Button(
                            id = "mode_$i",
                            label = MODE_LABELS[i],
                            rect = RectF(left, top, left + btnW, top + h),
                            active = (modeIndex == i),
                            enabled = enabled,
                        )
                    )
                }
                list.add(Button("back", "← Back", RectF(PAD, 206f, WIDTH - PAD, 264f)))
            }

            SUB_DIM -> {
                val btnW = (WIDTH - PAD * 2f - GAP * 3f) / 4f
                val top = 86f
                val h = 104f
                for (i in 0 until 4) {
                    val d = i + 2
                    val left = PAD + i * (btnW + GAP)
                    list.add(
                        Button(
                            id = "dim_$d",
                            label = "${d}D",
                            rect = RectF(left, top, left + btnW, top + h),
                            active = (d == dim),
                        )
                    )
                }
                list.add(Button("back", "← Back", RectF(PAD, 206f, WIDTH - PAD, 264f)))
            }

            SUB_POLY -> {
                val btnW = (WIDTH - PAD * 2f - GAP * 3f) / 4f
                val btnH = 54f
                val startY = 82f
                for (i in POLY_NAMES.indices) {
                    val col = i % 4
                    val row = i / 4
                    val left = PAD + col * (btnW + GAP)
                    val top = startY + row * (btnH + 10f)
                    val name = POLY_NAMES[i]
                    val short = if (name.length > 13) name.take(12) else name
                    list.add(
                        Button(
                            id = "poly_$i",
                            label = short,
                            rect = RectF(left, top, left + btnW, top + btnH),
                            active = (i == polyIndex),
                        )
                    )
                }
                list.add(Button("back", "← Back", RectF(PAD, 210f, WIDTH - PAD, 264f)))
            }

            SUB_ORIENT -> {
                val top = 86f
                val h = 104f
                val btnW = (WIDTH - PAD * 2f - GAP * 5f) / 6f
                for (i in SNAP_LABELS.indices) {
                    val left = PAD + i * (btnW + GAP)
                    val shortSnap = SNAP_LABELS[i].replace(" First", "")
                    list.add(
                        Button(
                            id = "snap_$i",
                            label = shortSnap,
                            rect = RectF(left, top, left + btnW, top + h),
                            enabled = (i < dim),
                        )
                    )
                }
                val stopLeft = PAD + 4 * (btnW + GAP)
                list.add(Button("stop_spin", "Stop Spin", RectF(stopLeft, top, stopLeft + btnW, top + h)))
                val resetLeft = PAD + 5 * (btnW + GAP)
                list.add(Button("reset", "Reset", RectF(resetLeft, top, WIDTH - PAD, top + h)))
                list.add(Button("back", "← Back", RectF(PAD, 206f, WIDTH - PAD, 264f)))
            }
        }
        return list
    }

    fun hitTest(
        u: Float,
        v: Float,
        subMenu: Int,
        dim: Int,
        polyIndex: Int,
        modeIndex: Int,
        sliceOn: Boolean,
    ): String? {
        val px = u * WIDTH
        val py = v * HEIGHT
        for (b in buildButtons(subMenu, dim, polyIndex, modeIndex, sliceOn)) {
            if (b.enabled && b.rect.contains(px, py)) return b.id
        }
        return null
    }

    fun sliderFracFromU(u: Float): Float {
        val px = u * WIDTH
        return ((px - SLIDER_TRACK_LEFT) / (SLIDER_TRACK_RIGHT - SLIDER_TRACK_LEFT)).coerceIn(0f, 1f)
    }

    fun renderRgba(
        subMenu: Int,
        hoveredId: String?,
        dim: Int,
        polyIndex: Int,
        modeIndex: Int,
        sliceOn: Boolean,
        sliceFrac: Float,
        sliceSpeedLevel: Int,
    ): ByteArray {
        val bitmap = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(Color.TRANSPARENT)

        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(232, 16, 22, 34)
        }
        val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 3f
            color = Color.argb(210, 100, 180, 230)
        }
        val panelRect = RectF(6f, 6f, WIDTH - 6f, HEIGHT - 6f)
        canvas.drawRoundRect(panelRect, 26f, 26f, bgPaint)
        canvas.drawRoundRect(panelRect, 26f, 26f, borderPaint)

        // Draw top grab tab handle.
        val grabHovered = (hoveredId == "grab_bar")
        val grabPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (grabHovered) Color.argb(255, 110, 225, 255) else Color.argb(190, 140, 170, 205)
        }
        canvas.drawRoundRect(
            RectF(WIDTH * 0.36f, 14f, WIDTH * 0.64f, 28f),
            7f, 7f, grabPaint,
        )

        if (subMenu != SUB_MAIN) {
            val headerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                textAlign = Paint.Align.CENTER
                textSize = 27f
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                color = Color.argb(235, 200, 230, 255)
            }
            val title = when (subMenu) {
                SUB_MODE -> "Pointer Control Mode"
                SUB_DIM -> "Select Dimension"
                SUB_POLY -> "Select Polytope (${dim}D)"
                else -> "Orient / Align (${dim}D)"
            }
            canvas.drawText(title, WIDTH * 0.5f, 68f, headerPaint)
        }

        val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
        }
        val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.CENTER
            textSize = when (subMenu) {
                SUB_POLY -> 23f
                SUB_MODE, SUB_ORIENT -> 25f
                else -> 26f
            }
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val fm = textPaint.fontMetrics
        val textCenterOffset = -(fm.ascent + fm.descent) * 0.5f

        val buttons = buildButtons(subMenu, dim, polyIndex, modeIndex, sliceOn)
        for (b in buttons) {
            if (b.isGrabBar) continue
            val hovered = b.enabled && (b.id == hoveredId)
            if (b.isSlider) {
                drawSliceSlider(canvas, b.rect, sliceOn, sliceFrac, sliceSpeedLevel, hovered)
                continue
            }

            fillPaint.color = when {
                !b.enabled -> Color.argb(140, 30, 36, 48)
                b.danger && hovered -> Color.argb(255, 225, 65, 65)
                b.danger -> Color.argb(235, 165, 42, 42)
                hovered -> Color.argb(255, 52, 130, 195)
                b.active -> Color.argb(245, 36, 108, 168)
                else -> Color.argb(230, 38, 48, 66)
            }
            strokePaint.strokeWidth = if (hovered) 5f else 2f
            strokePaint.color = when {
                !b.enabled -> Color.argb(90, 100, 115, 135)
                hovered -> Color.argb(255, 130, 240, 255)
                b.danger -> Color.argb(220, 255, 135, 135)
                b.active -> Color.argb(225, 110, 215, 255)
                else -> Color.argb(145, 150, 175, 210)
            }

            canvas.drawRoundRect(b.rect, 16f, 16f, fillPaint)
            canvas.drawRoundRect(b.rect, 16f, 16f, strokePaint)

            textPaint.color = if (b.enabled) Color.WHITE else Color.argb(120, 190, 200, 215)
            if (b.isCheckbox) {
                val boxSize = 28f
                val boxLeft = b.rect.left + 16f
                val boxTop = b.rect.centerY() - boxSize * 0.5f
                val boxRect = RectF(boxLeft, boxTop, boxLeft + boxSize, boxTop + boxSize)
                fillPaint.color = if (b.active) Color.argb(255, 72, 198, 255) else Color.argb(180, 24, 30, 42)
                canvas.drawRoundRect(boxRect, 6f, 6f, fillPaint)
                strokePaint.strokeWidth = 3f
                strokePaint.color = if (b.active) Color.WHITE else Color.argb(200, 175, 195, 225)
                canvas.drawRoundRect(boxRect, 6f, 6f, strokePaint)
                if (b.active) {
                    val checkPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color.argb(255, 12, 24, 38)
                        strokeWidth = 4.5f
                        style = Paint.Style.STROKE
                        strokeCap = Paint.Cap.ROUND
                        strokeJoin = Paint.Join.ROUND
                    }
                    canvas.drawLine(boxLeft + 5f, boxTop + 15f, boxLeft + 12f, boxTop + 21f, checkPaint)
                    canvas.drawLine(boxLeft + 12f, boxTop + 21f, boxLeft + 23f, boxTop + 7f, checkPaint)
                }
                canvas.drawText(
                    b.label,
                    b.rect.centerX() + 18f,
                    b.rect.centerY() + textCenterOffset,
                    textPaint,
                )
            } else {
                val oldSize = textPaint.textSize
                if (b.id == "slice_slower" || b.id == "slice_faster") {
                    textPaint.textSize = 38f
                }
                canvas.drawText(
                    b.label,
                    b.rect.centerX(),
                    b.rect.centerY() + textCenterOffset,
                    textPaint,
                )
                textPaint.textSize = oldSize
            }
        }

        val buffer = ByteBuffer.allocateDirect(WIDTH * HEIGHT * 4)
        bitmap.copyPixelsToBuffer(buffer)
        bitmap.recycle()
        val bytes = ByteArray(WIDTH * HEIGHT * 4)
        buffer.rewind()
        buffer.get(bytes)
        return bytes
    }

    private fun drawSliceSlider(
        canvas: Canvas,
        boxRect: RectF,
        sliceOn: Boolean,
        sliceFrac: Float,
        sliceSpeedLevel: Int,
        hovered: Boolean,
    ) {
        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (hovered) Color.argb(235, 38, 62, 92) else Color.argb(205, 28, 36, 52)
        }
        canvas.drawRoundRect(boxRect, 16f, 16f, bgPaint)

        val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = if (hovered) 4f else 2f
            color = if (hovered) Color.argb(255, 130, 240, 255) else Color.argb(130, 140, 170, 200)
        }
        canvas.drawRoundRect(boxRect, 16f, 16f, borderPaint)

        val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = 20f
            color = if (sliceOn) Color.argb(235, 190, 230, 255) else Color.argb(150, 180, 195, 215)
        }
        val pct = (sliceFrac.coerceIn(0f, 1f) * 100f).toInt()
        val speedText = if (sliceSpeedLevel == 0) "" else "  (${sliceSpeedLevel}× ▶)"
        canvas.drawText(
            if (sliceOn) "Slice: $pct%$speedText" else "Drag to Slice",
            SLIDER_TRACK_LEFT,
            boxRect.top + 30f,
            labelPaint,
        )

        val trackY = boxRect.centerY() + 16f
        val trackPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(220, 62, 74, 96)
        }
        canvas.drawRoundRect(
            RectF(SLIDER_TRACK_LEFT, trackY - 7f, SLIDER_TRACK_RIGHT, trackY + 7f),
            7f, 7f, trackPaint,
        )

        val clamped = sliceFrac.coerceIn(0f, 1f)
        val thumbX = SLIDER_TRACK_LEFT + clamped * (SLIDER_TRACK_RIGHT - SLIDER_TRACK_LEFT)
        val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (sliceOn) Color.argb(255, 72, 198, 255) else Color.argb(150, 110, 140, 170)
        }
        canvas.drawRoundRect(
            RectF(SLIDER_TRACK_LEFT, trackY - 7f, thumbX, trackY + 7f),
            7f, 7f, fillPaint,
        )

        val thumbPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (hovered) Color.argb(255, 225, 250, 255) else Color.WHITE
        }
        canvas.drawCircle(thumbX, trackY, if (hovered) 18f else 15f, thumbPaint)
    }
}
