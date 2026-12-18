package fr.lucasmoreau.kaonaspeech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.util.Base64

class KaonaClipboardTest {

    @Before
    fun relayOfTheTestBuild() = KaonaServices.configure("https://api.example.com", "https://relay.example.com")

    @After
    fun backToTheBuild() = KaonaServices.configure(null, null)

    private val key = "0123456789abcdef0123456789abcdef"

    @Test
    fun pairingLinkFromTheDesktopQrIsAccepted() {
        assertEquals(key, KaonaClipboard.parsePairingKey("https://relay.example.com/clip#key=$key"))
        assertEquals(key, KaonaClipboard.parsePairingKey("Scanned: https://relay.example.com/clip/#key=$key thanks"))
    }

    @Test
    fun pairingLinkFromAnotherHostIsRefused() {
        assertNull(KaonaClipboard.parsePairingKey("https://evil.example/clip#key=$key"))
        assertNull(KaonaClipboard.parsePairingKey("https://relay.example.com.evil.example/clip#key=$key"))
        assertNull(KaonaClipboard.parsePairingKey("http://relay.example.com/clip#key=$key"))
        assertNull(KaonaClipboard.parsePairingKey("https://relay.example.com/other#key=$key"))
        assertNull(KaonaClipboard.parsePairingKey("https://evil.example/?u=https://relay.example.com/clip#key=$key"))
        assertNull(KaonaClipboard.parsePairingKey("https://relay.example.com/clip#key=$key&x=1"))
    }

    @Test
    fun noRelayInTheBuildPairsNothing() {
        KaonaServices.configure(null, "")
        assertNull(KaonaClipboard.parsePairingKey("https://relay.example.com/clip#key=$key"))
        assertEquals("", KaonaClipboard.SHARE_ENDPOINT)
        assertEquals("", KaonaClipboard.ITEMS_ENDPOINT)
        assertEquals(KaonaClipboard.NOT_CONFIGURED, KaonaClipboard.upload(key, KaonaClipboard.Item(text = "x")))
        assertEquals(KaonaClipboard.NOT_CONFIGURED, KaonaClipboard.fetchItems(key).error)
    }

    @Test
    fun onlyHttpsOriginsAreTakenAsServiceAddresses() {
        for (bad in listOf("http://relay.example.com", "https://relay.example.com/path", "https://u@relay.example.com",
            "https://relay.example.com:8443", "https://relay.example.com/?q=1", "relay.example.com", "", " ")) {
            assertEquals(bad, "", KaonaServices.origin(bad))
        }
        assertEquals("https://relay.example.com", KaonaServices.origin("HTTPS://Relay.Example.com/"))
    }

    @Test
    fun malformedOrShortKeysAreRefused() {
        assertNull(KaonaClipboard.parsePairingKey("https://relay.example.com/clip#key=short"))
        assertNull(KaonaClipboard.parsePairingKey("https://relay.example.com/clip#key=abc%22%3Cscript%3E0123456"))
        assertNull(KaonaClipboard.parsePairingKey(null))
        assertNull(KaonaClipboard.parsePairingKey("just some shared text"))
    }

    @Test
    fun textPayloadMatchesTheRelayContract() {
        val json = KaonaClipboard.buildPayload(
            KaonaClipboard.Item(text = "Hello \"world\"\nsecond line"), "a".repeat(32), 1_700_000_000_000L
        ) { "" }
        assertTrue(json.contains("\"kind\":\"text\""))
        assertTrue(json.contains("\"slug\":\"${"a".repeat(32)}\""))
        assertTrue(json.contains("\"text\":\"Hello \\\"world\\\"\\nsecond line\""))
        assertTrue(json.contains("\"title\":\"Hello \\\"world\\\"\""))
        assertTrue(json.contains("\"deviceName\":\"Android\""))
        assertTrue(json.contains("\"expiresIn\":\"7d\""))
        assertFalse(json.contains("dataBase64"))
    }

    @Test
    fun filePayloadCarriesBase64AndKind() {
        val bytes = byteArrayOf(1, 2, 3, 4)
        val json = KaonaClipboard.buildPayload(
            KaonaClipboard.Item(bytes = bytes, fileName = "../../photo.jpg", mimeType = "image/jpeg"),
            "b".repeat(32),
            1L
        ) { Base64.getEncoder().encodeToString(it) }
        assertTrue(json.contains("\"kind\":\"image\""))
        assertTrue(json.contains("\"fileName\":\"photo.jpg\""))
        assertTrue(json.contains("\"dataBase64\":\"AQIDBA==\""))
    }

    @Test
    fun idAndSlugSatisfyTheRelayRules() {
        val slug = KaonaClipboard.newSlug()
        assertTrue(Regex("^[0-9a-f]{32}$").matches(slug))
        val json = KaonaClipboard.buildPayload(KaonaClipboard.Item(text = "x"), slug, System.currentTimeMillis()) { "" }
        val id = Regex("\"id\":\"([^\"]+)\"").find(json)!!.groupValues[1]
        assertTrue(Regex("^[A-Za-z0-9_-]{1,80}$").matches(id))
    }

    @Test
    fun controlCharactersAreEscaped() {
        assertEquals("\"a\\u0001b\\u2028\"", KaonaClipboard.jsonString("a\u0001b "))
    }

    @Test
    fun fileLimitIsTheRelayOne() {
        // The relay refuses (413) a file over MAX_UPLOAD_MB, 20 MB by default, counted once decoded.
        assertEquals(20L * 1024 * 1024, KaonaClipboard.MAX_ITEM_BYTES)
    }

    @Test
    fun largestFileFitsTheRelayBody() {
        // The relay refuses a body over 4/3 of its file limit + 256 KiB. 0xFF bytes give a base64
        // made of '/' only: an escaped slash would double it.
        val max = KaonaClipboard.MAX_ITEM_BYTES.toInt()
        val bytes = ByteArray(max) { 0xFF.toByte() }
        val json = KaonaClipboard.buildPayload(
            KaonaClipboard.Item(bytes = bytes, fileName = "big.bin", mimeType = "application/octet-stream"),
            "c".repeat(32),
            1L
        ) { Base64.getEncoder().encodeToString(it) }
        val relayBodyLimit = Math.ceil(max * 4.0 / 3).toLong() + 256 * 1024
        assertTrue("${json.length} > $relayBodyLimit", json.toByteArray(Charsets.UTF_8).size <= relayBodyLimit)
    }

    @Test
    fun tooBigMessageGivesTheRelayLimit() {
        for (lang in KaonaClipboard.LANGUAGES) {
            val msg = KaonaClipboard.string(lang, "too_big")!!
            assertTrue("$lang: $msg", msg.contains("20"))
            assertFalse("$lang: $msg", msg.contains("25"))
            assertTrue("$lang keeps the file name", msg.contains("%s"))
        }
    }

    @Test
    fun fifteenLanguagesCarryEveryString() {
        assertEquals(15, KaonaClipboard.LANGUAGES.size)
        for (lang in KaonaClipboard.LANGUAGES) {
            for (k in KaonaClipboard.STRING_KEYS) {
                assertTrue("$lang is missing $k", KaonaClipboard.hasString(lang, k))
            }
        }
    }
}
