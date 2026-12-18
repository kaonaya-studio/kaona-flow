package fr.lucasmoreau.kaonaspeech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.After
import org.junit.Before
import org.junit.Test

/** Kaona Clipboard receiving: the list of `GET /api/kaona-clipboard/items`, as the desktop reads it. */
class KaonaClipboardReceiveTest {

    @Before
    fun relayOfTheTestBuild() = KaonaServices.configure("https://api.example.com", "https://relay.example.com")

    @After
    fun backToTheBuild() = KaonaServices.configure(null, null)

    private val slugA = "a".repeat(32)
    private val slugB = "b".repeat(32)

    @Test
    fun textClipFromTheDesktopIsCopyable() {
        val clips = KaonaClipboard.parseItems(
            """{"items":[{"id":"kc_x_$slugA","slug":"$slugA","kind":"text","title":"Note",""" +
                """"textPreview":"Hello\nfrom the PC","deviceName":"DESKTOP-42","shareUrl":"https://relay.example.com/s/$slugA"}]}"""
        )
        assertEquals(1, clips.size)
        val c = clips[0]
        assertEquals("text", c.kind)
        assertEquals("Hello\nfrom the PC", c.text)
        assertEquals("Hello\nfrom the PC", c.copyValue)
        assertEquals("DESKTOP-42", c.deviceName)
        assertEquals("Note", c.title)
    }

    @Test
    fun fileClipCopiesItsOfficialLinkOnly() {
        val ok = KaonaClipboard.parseItems(
            """[{"slug":"$slugA","kind":"image","fileName":"photo.jpg","shareUrl":"https://relay.example.com/s/$slugA"}]"""
        )
        assertEquals("https://relay.example.com/s/$slugA", ok.single().copyValue)
        assertEquals("photo.jpg", ok.single().title)

        // A file whose link is not on an official host has nothing to copy: it is not listed.
        for (bad in listOf(
            "http://relay.example.com/s/$slugA",
            "https://relay.example.com.evil.example/s/$slugA",
            "https://evil.example/?u=https://relay.example.com/s/$slugA",
            "javascript:alert(1)"
        )) {
            val clips = KaonaClipboard.parseItems("""[{"slug":"$slugA","kind":"file","shareUrl":"$bad"}]""")
            assertTrue("listed with $bad", clips.isEmpty())
        }
    }

    @Test
    fun malformedEntriesAreSkippedNeverThrown() {
        assertTrue(KaonaClipboard.parseItems("not json").isEmpty())
        assertTrue(KaonaClipboard.parseItems("{}").isEmpty())
        assertTrue(KaonaClipboard.parseItems("""{"items":"nope"}""").isEmpty())
        val clips = KaonaClipboard.parseItems(
            """{"items":[1,null,{"kind":"text","textPreview":"no slug"},""" +
                """{"slug":"../etc","kind":"text","textPreview":"bad slug"},""" +
                """{"slug":"$slugA","kind":"text","textPreview":""},""" +
                """{"slug":"$slugB","kind":"weird","textPreview":"x"}]}"""
        )
        // Only nothing copyable is left: empty text, and an unknown kind treated as a file without link.
        assertTrue(clips.isEmpty())
    }

    @Test
    fun listIsCappedAndKeepsTheRelayOrder() {
        val items = (0 until 30).joinToString(",") { i ->
            """{"slug":"s$i","kind":"text","textPreview":"t$i"}"""
        }
        val clips = KaonaClipboard.parseItems("""{"items":[$items]}""")
        assertEquals(KaonaClipboard.MAX_LISTED_CLIPS, clips.size)
        assertEquals("t0", clips.first().text)
    }

    @Test
    fun controlCharactersAreDroppedAndLongFieldsCut() {
        assertEquals("ab\ncd\te", KaonaClipboard.cleanText("a\u0000b\ncd\te\u001b", 100))
        assertEquals("abc", KaonaClipboard.cleanText("abcdef", 3))
        assertNull(KaonaClipboard.cleanText(null, 3))
        val long = "x".repeat(20000)
        val clip = KaonaClipboard.parseItems("""[{"slug":"$slugA","kind":"text","textPreview":"$long","deviceName":"${"d".repeat(100)}"}]""").single()
        assertEquals(16000, clip.text!!.length)
        assertEquals(64, clip.deviceName.length)
    }

    @Test
    fun receivingStringsExistInTheFifteenLanguages() {
        val keys = listOf(
            "recv_title", "recv_empty", "recv_loading", "recv_refresh", "recv_failed",
            "recv_strict", "copy_btn", "copy_link_btn", "copied"
        )
        assertEquals(15, KaonaClipboard.LANGUAGES.size)
        for (lang in KaonaClipboard.LANGUAGES) for (k in keys) {
            assertTrue("$lang is missing $k", KaonaClipboard.hasString(lang, k))
        }
    }
}
