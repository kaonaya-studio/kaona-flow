package fr.lucasmoreau.kaonaspeech

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.view.View
import kotlin.math.max
import kotlin.math.sin

/**
 * Real-time 16-bar voice spectrum visualizer for the Kaona Flow Floating Bubble,
 * Companion App sandbox, and Voice IME Keyboard.
 */
class WaveformBarsView(context: Context) : View(context) {

    companion object {
        const val BAR_COUNT = 16
    }

    private val currentLevels = FloatArray(BAR_COUNT) { 0.14f }
    private val targetLevels = FloatArray(BAR_COUNT) { 0.14f }
    private val barRect = RectF()
    private val barPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }

    private var colorStart: Int = 0xFF8B7CFF.toInt()
    private var colorEnd: Int = 0xFF5EEAD4.toInt()
    private var isProcessingPulse: Boolean = false
    private var pulsePhase: Float = 0f

    fun setAccentColors(primaryColor: Int, secondaryColor: Int) {
        colorStart = primaryColor
        colorEnd = secondaryColor
        postInvalidateOnAnimation()
    }

    fun updateLevels(levels: FloatArray) {
        isProcessingPulse = false
        for (i in 0 until BAR_COUNT) {
            val v = if (i < levels.size) levels[i].coerceIn(0.08f, 1.0f) else 0.10f
            targetLevels[i] = v
            // Fast attack, smooth release
            currentLevels[i] = if (v > currentLevels[i]) {
                currentLevels[i] * 0.35f + v * 0.65f
            } else {
                currentLevels[i] * 0.68f + v * 0.32f
            }
        }
        postInvalidateOnAnimation()
    }

    fun setProcessingState(processing: Boolean) {
        isProcessingPulse = processing
        if (!processing) {
            for (i in 0 until BAR_COUNT) {
                currentLevels[i] = 0.14f
                targetLevels[i] = 0.14f
            }
        }
        postInvalidateOnAnimation()
    }

    fun resetIdle() {
        isProcessingPulse = false
        for (i in 0 until BAR_COUNT) {
            val centerCurve = 1f - kotlin.math.abs(i - (BAR_COUNT - 1) / 2f) / (BAR_COUNT / 2f)
            val base = 0.14f + centerCurve * 0.14f
            currentLevels[i] = base
            targetLevels[i] = base
        }
        postInvalidateOnAnimation()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        val density = resources.displayMetrics.density
        val gap = max(2f * density, w / (BAR_COUNT * 2.8f))
        val totalGaps = gap * (BAR_COUNT - 1)
        val barWidth = ((w - totalGaps) / BAR_COUNT).coerceAtLeast(2f * density)
        val usedWidth = barWidth * BAR_COUNT + totalGaps
        var x = (w - usedWidth) / 2f
        val minBarHeight = max(3.5f * density, h * 0.15f)

        if (isProcessingPulse) {
            pulsePhase += 0.22f
        }

        for (i in 0 until BAR_COUNT) {
            val t = i.toFloat() / (BAR_COUNT - 1).coerceAtLeast(1).toFloat()
            barPaint.color = interpolateColor(colorStart, colorEnd, t)

            val level = if (isProcessingPulse) {
                0.28f + 0.42f * ((sin(pulsePhase + i * 0.45f) + 1f) * 0.5f)
            } else {
                currentLevels[i].coerceIn(0.10f, 1.0f)
            }

            val barH = (h * level).coerceIn(minBarHeight, h)
            val top = (h - barH) * 0.5f
            barRect.set(x, top, x + barWidth, top + barH)
            val radius = barWidth * 0.5f
            canvas.drawRoundRect(barRect, radius, radius, barPaint)
            x += barWidth + gap
        }

        if (isProcessingPulse) {
            postInvalidateDelayed(36L)
        }
    }

    private fun interpolateColor(c1: Int, c2: Int, fraction: Float): Int {
        val f = fraction.coerceIn(0f, 1f)
        val inv = 1f - f
        return Color.argb(
            255,
            (Color.red(c1) * inv + Color.red(c2) * f).toInt().coerceIn(0, 255),
            (Color.green(c1) * inv + Color.green(c2) * f).toInt().coerceIn(0, 255),
            (Color.blue(c1) * inv + Color.blue(c2) * f).toInt().coerceIn(0, 255)
        )
    }
}
