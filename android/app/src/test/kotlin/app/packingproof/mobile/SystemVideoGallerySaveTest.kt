package app.packingproof.mobile

import android.content.ContentProvider
import android.content.ContentUris
import android.content.ContentValues
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import java.io.File
import java.io.IOException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [29])
class SystemVideoGallerySaveTest {
    // Robolectric 不提供系统相册。用真实文件描述符读写，查询时从落盘文件取大小。
    class GalleryProvider : ContentProvider() {
        lateinit var file: File
        var truncateOnPublish = false
        private var pending = -1
        private lateinit var item: Uri

        override fun onCreate() = true
        override fun getType(uri: Uri) = "video/mp4"

        override fun insert(uri: Uri, values: ContentValues?): Uri {
            pending = requireNotNull(values).getAsInteger(MediaStore.Video.Media.IS_PENDING)
            file = File.createTempFile("gallery-", ".mp4", requireNotNull(context).cacheDir)
            item = ContentUris.withAppendedId(uri, 1)
            return item
        }

        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
            check(uri == item)
            return ParcelFileDescriptor.open(file, ParcelFileDescriptor.parseMode(mode))
        }

        override fun update(
            uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?,
        ): Int {
            check(uri == item && pending == 1)
            pending = requireNotNull(values).getAsInteger(MediaStore.Video.Media.IS_PENDING)
            if (truncateOnPublish) file.writeBytes(byteArrayOf())
            return 1
        }

        override fun query(
            uri: Uri, projection: Array<out String>?, selection: String?,
            selectionArgs: Array<out String>?, sortOrder: String?,
        ) = MatrixCursor(arrayOf(MediaStore.Video.Media.IS_PENDING, MediaStore.Video.Media.SIZE)).apply {
            if (uri == item && file.exists()) addRow(arrayOf<Any>(pending, file.length()))
        }

        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) =
            if (uri == item && file.delete()) 1 else 0
    }

    private lateinit var gallery: GalleryProvider

    @Before
    fun registerGallery() {
        gallery = Robolectric.setupContentProvider(GalleryProvider::class.java, MediaStore.AUTHORITY)
    }

    @Test
    fun incompleteCopyIsRejectedAndOnlyGalleryEntryIsRemoved() {
        val context = RuntimeEnvironment.getApplication()
        val source = File(context.cacheDir, "incomplete.mp4").apply { writeText("video") }
        gallery.truncateOnPublish = true
        assertThrows(IOException::class.java) {
            saveVideoToGalleryOnQPlus(context.contentResolver, source)
        }
        assertFalse(gallery.file.exists())
        assertEquals("video", source.readText())
    }

    @Test
    fun finalizedVideoIsVisibleAndComplete() {
        val context = RuntimeEnvironment.getApplication()
        val source = File(context.cacheDir, "gallery-save-test.mp4").apply {
            writeBytes(ByteArray(4096) { (it % 251).toByte() })
        }
        val resolver = context.contentResolver

        val uri = saveVideoToGalleryOnQPlus(resolver, source)
        val row = resolver.query(
            uri,
            arrayOf(
                MediaStore.Video.Media.IS_PENDING,
                MediaStore.Video.Media.SIZE,
            ),
            null,
            null,
            null,
        )?.use { cursor ->
            if (!cursor.moveToFirst()) return@use null
            cursor.getInt(
                cursor.getColumnIndexOrThrow(
                    MediaStore.Video.Media.IS_PENDING,
                ),
            ) to
                cursor.getLong(
                    cursor.getColumnIndexOrThrow(
                        MediaStore.Video.Media.SIZE,
                    ),
                )
        }
        assertNotNull(row)

        assertEquals(0, row!!.first)
        assertEquals(source.length(), row.second)
        val stored = resolver.openInputStream(uri)
        assertNotNull(stored)
        assertArrayEquals(source.readBytes(), stored!!.use { it.readBytes() })

        assertEquals(1, resolver.delete(uri, null, null))
        source.delete()
    }

    @Test
    fun fileNameAlwaysKeepsVideoExtension() {
        assertEquals("PackingProof.mp4", galleryDisplayName("  "))
        assertEquals("recording.mp4", galleryDisplayName("recording"))
        assertEquals("recording.mp4", galleryDisplayName("recording.mp4"))
    }
}
