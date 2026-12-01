package com.rc.android.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Optically normalized icon asset for the macOS-style Dock.
 *
 * Windows HICON / PNG app icons arrive with wildly inconsistent transparent padding,
 * off-center drop shadows, and mixed silhouettes (some full-bleed squircles, others
 * thin triangles or wide rectangles). Normalizing once on decode gives every Dock tile
 * identical visual weight, exact optical centering, and zero "frame-inside-frame" clutter.
 */
data class DockIconAsset(
    val bitmap: ImageBitmap,
    /** True when the original icon already fills a square/squircle badge edge-to-edge. */
    val isFullBleed: Boolean,
    /** True when the opaque pixels are predominantly dark (needs a lighter dark-mode tile). */
    val isDarkGlyph: Boolean,
)

object DockIconNormalizer {
    private const val OUT_SIZE = 128
    private const val ALPHA_THRESHOLD = 20

    fun normalize(src: Bitmap): DockIconAsset {
        val w = src.width
        val h = src.height
        if (w <= 0 || h <= 0) {
            return DockIconAsset(src.asImageBitmap(), isFullBleed = false, isDarkGlyph = false)
        }

        val pixels = IntArray(w * h)
        src.getPixels(pixels, 0, w, 0, 0, w, h)

        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        var opaqueCount = 0
        var lumaSum = 0.0

        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                val argb = pixels[row + x]
                val a = (argb ushr 24) and 0xFF
                if (a >= ALPHA_THRESHOLD) {
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                    opaqueCount++
                    val r = (argb ushr 16) and 0xFF
                    val g = (argb ushr 8) and 0xFF
                    val b = argb and 0xFF
                    lumaSum += (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
                }
            }
        }

        if (maxX < minX || maxY < minY || opaqueCount == 0) {
            return DockIconAsset(src.asImageBitmap(), isFullBleed = false, isDarkGlyph = false)
        }

        val cw = maxX - minX + 1
        val ch = maxY - minY + 1
        val boxArea = (cw * ch).coerceAtLeast(1)
        val fillRatio = opaqueCount.toFloat() / boxArea.toFloat()
        val aspect = cw.toFloat() / ch.toFloat()
        val avgLuma = (lumaSum / opaqueCount.toDouble()).toFloat()

        // Detect full-bleed square/squircle icons (like WeChat, Antigravity-tools, Terminal badges)
        // by verifying near-1:1 bounds, high fill ratio, and solid coverage along all 4 mid-edges.
        val isSquareEnough = aspect in 0.88f..1.14f
        val fullBleed = isSquareEnough && fillRatio >= 0.82f && hasSolidMidEdges(
            pixels, w, minX, minY, maxX, maxY,
        )

        val out = Bitmap.createBitmap(OUT_SIZE, OUT_SIZE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG or Paint.DITHER_FLAG)
        val srcRect = Rect(minX, minY, maxX + 1, maxY + 1)

        if (fullBleed) {
            // Slight 1% bleed crop eliminates 1px anti-aliased fringes at icon borders
            val bleedX = (cw * 0.015f).roundToInt().coerceAtMost(2)
            val bleedY = (ch * 0.015f).roundToInt().coerceAtMost(2)
            val tightSrc = Rect(
                (minX + bleedX).coerceAtMost(maxX),
                (minY + bleedY).coerceAtMost(maxY),
                (maxX + 1 - bleedX).coerceAtLeast(minX + 1),
                (maxY + 1 - bleedY).coerceAtLeast(minY + 1),
            )
            canvas.drawBitmap(src, tightSrc, RectF(0f, 0f, OUT_SIZE.toFloat(), OUT_SIZE.toFloat()), paint)
        } else {
            // Optical mass compensation: sparse shapes (triangles, ribbons, rings) get a slightly
            // larger bounding box than dense squares so every icon has identical visual weight.
            val targetFrac = (0.76f - 0.16f * fillRatio).coerceIn(0.61f, 0.74f)
            val maxDim = max(cw, ch).toFloat()
            val scale = (OUT_SIZE * targetFrac) / maxDim
            val dstW = cw * scale
            val dstH = ch * scale
            val left = (OUT_SIZE - dstW) * 0.5f
            val top = (OUT_SIZE - dstH) * 0.5f
            canvas.drawBitmap(src, srcRect, RectF(left, top, left + dstW, top + dstH), paint)
        }

        return DockIconAsset(
            bitmap = out.asImageBitmap(),
            isFullBleed = fullBleed,
            isDarkGlyph = avgLuma < 0.28f,
        )
    }

    private fun hasSolidMidEdges(
        pixels: IntArray,
        stride: Int,
        minX: Int,
        minY: Int,
        maxX: Int,
        maxY: Int,
    ): Boolean {
        val cw = maxX - minX + 1
        val ch = maxY - minY + 1
        val insetX = (cw * 0.06f).roundToInt().coerceIn(0, max(0, cw / 4))
        val insetY = (ch * 0.06f).roundToInt().coerceIn(0, max(0, ch / 4))
        val midX = (minX + maxX) / 2
        val midY = (minY + maxY) / 2

        fun opaqueAt(x: Int, y: Int): Boolean {
            val a = (pixels[y * stride + x] ushr 24) and 0xFF
            return a >= 180
        }

        val topOk = opaqueAt(midX, minY + insetY)
        val botOk = opaqueAt(midX, maxY - insetY)
        val leftOk = opaqueAt(minX + insetX, midY)
        val rightOk = opaqueAt(maxX - insetX, midY)
        return topOk && botOk && leftOk && rightOk
    }
}
