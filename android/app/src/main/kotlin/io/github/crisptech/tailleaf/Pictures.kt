package io.github.crisptech.tailleaf

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlin.concurrent.thread
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Lets the owner choose pictures and makes them ready for a note: upright, no side
 * longer than 2560 pixels, as JPEG or PNG, and without anything the camera wrote into
 * the file, such as the place. Android shows its own page for it, so this app needs
 * no permission and sees only what was chosen.
 */
object Pictures {
    const val QUESTION = 2

    private const val LONGEST_SIDE = 2560

    /** A screenshot stays sharp as PNG. Beyond this size it is more of a photo. */
    private const val LARGEST_PNG = 2 shl 20
    private const val AT_ONCE = 20

    private var answer: ((Map<String, Any>?) -> Unit)? = null

    /** Gives the pictures and how many could not be read, or null if none was chosen. */
    fun ask(activity: Activity, onAnswer: (Map<String, Any>?) -> Unit) {
        // Of a page that Android threw away.
        answer?.invoke(null)
        answer = onAnswer
        val pages = listOf(
            Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*")
                .putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, AT_ONCE)
                .takeIf { Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU },
            Intent(Intent.ACTION_OPEN_DOCUMENT).setType("image/*").addCategory(Intent.CATEGORY_OPENABLE)
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true),
        )
        for (page in pages.filterNotNull()) {
            try {
                @Suppress("DEPRECATION")
                return activity.startActivityForResult(page, QUESTION)
            } catch (_: ActivityNotFoundException) {
                // The next one is older.
            }
        }
        say(null)
    }

    private fun say(pictures: Map<String, Any>?) {
        answer?.invoke(pictures)
        answer = null
    }

    fun answered(context: Context, data: Intent?) {
        val many = data?.clipData
        val chosen = if (many != null) {
            (0 until many.itemCount).mapNotNull { many.getItemAt(it).uri }
        } else {
            listOfNotNull(data?.data)
        }
        if (chosen.isEmpty()) return say(null)
        val app = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        thread {
            val ready = chosen.take(AT_ONCE).map { prepare(app, it) }
            val pictures = ready.filterNotNull()
            main.post { say(mapOf("pictures" to pictures, "failed" to chosen.size - pictures.size)) }
        }
    }

    /** Null if it cannot be read. */
    private fun prepare(context: Context, uri: Uri): ByteArray? = try {
        val type = context.contentResolver.getType(uri)
        val picture =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) decode(context, uri) else decodeOld(context, uri)
        picture?.let { encode(it, type in listOf("image/png", "image/bmp", "image/x-ms-bmp", "image/gif")) }
    } catch (_: IOException) {
        null
    } catch (_: SecurityException) {
        null
    } catch (_: IllegalArgumentException) {
        null
    } catch (_: OutOfMemoryError) {
        null
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun decode(context: Context, uri: Uri): Bitmap =
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            val (width, height) = info.size.run { width to height }
            val longest = max(width, height)
            if (longest > LONGEST_SIDE) {
                decoder.setTargetSize(shorter(width, longest), shorter(height, longest))
            }
        }

    /** Before Android 9 nothing turns a picture upright by itself. */
    private fun decodeOld(context: Context, uri: Uri): Bitmap? {
        val open = { context.contentResolver.openInputStream(uri) ?: throw IOException() }
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open().use { BitmapFactory.decodeStream(it, null, size) }
        val longest = max(size.outWidth, size.outHeight)
        if (longest <= 0) return null
        val half = BitmapFactory.Options()
        while (longest / (half.inSampleSize.coerceAtLeast(1) * 2) >= LONGEST_SIDE) {
            half.inSampleSize = half.inSampleSize.coerceAtLeast(1) * 2
        }
        val picture = open().use { BitmapFactory.decodeStream(it, null, half) } ?: return null
        val turned = try {
            open().use { ExifInterface(it) }
                .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        } catch (_: IOException) {
            ExifInterface.ORIENTATION_NORMAL
        }
        val scale = LONGEST_SIDE.toFloat() / max(picture.width, picture.height)
        val change = Matrix().apply {
            if (scale < 1) setScale(scale, scale)
            when (turned) {
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> postScale(-1f, 1f)
                ExifInterface.ORIENTATION_ROTATE_180 -> postRotate(180f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> { postRotate(90f); postScale(-1f, 1f) }
                ExifInterface.ORIENTATION_ROTATE_90 -> postRotate(90f)
                ExifInterface.ORIENTATION_TRANSVERSE -> { postRotate(270f); postScale(-1f, 1f) }
                ExifInterface.ORIENTATION_ROTATE_270 -> postRotate(270f)
            }
        }
        return Bitmap.createBitmap(picture, 0, 0, picture.width, picture.height, change, true)
    }

    private fun shorter(side: Int, longest: Int) =
        (side.toFloat() * LONGEST_SIDE / longest).roundToInt().coerceAtLeast(1)

    private fun encode(picture: Bitmap, sharp: Boolean): ByteArray {
        fun bytes(format: Bitmap.CompressFormat) =
            ByteArrayOutputStream().also { picture.compress(format, 85, it) }.toByteArray()

        val alpha = picture.hasAlpha() && isTransparent(picture)
        if (sharp || alpha) {
            val png = bytes(Bitmap.CompressFormat.PNG)
            if (alpha || png.size <= LARGEST_PNG) return png
        }
        return bytes(Bitmap.CompressFormat.JPEG)
    }

    /** Whether any pixel really lets something through. Many files only could. */
    private fun isTransparent(picture: Bitmap): Boolean {
        val row = IntArray(picture.width)
        for (y in 0 until picture.height) {
            picture.getPixels(row, 0, picture.width, 0, y, picture.width, 1)
            if (row.any { it ushr 24 != 255 }) return true
        }
        return false
    }
}
