package fr.lucasmoreau.kaonaspeech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Confirmation d'appairage qui nomme l'ancienne et la nouvelle clé. */
class KaonaClipboardPairingPromptTest {

    private val oldKey = "0123456789abcdef0123456789abcdef"
    private val newKey = "ffffffffffffffffffffffffffffffff"

    @Test
    fun fingerprintMatchesTheDesktopVector() {
        // Même vecteur que apps/desktop/scripts/check-clipboard.mjs (syncKeyFingerprint).
        assertEquals("3EB1-BD43", KaonaClipboardPairingPrompt.fingerprint(oldKey))
    }

    @Test
    fun replacingAPairingNamesBothKeysWithoutShowingThem() {
        val msg = KaonaClipboardPairingPrompt.message("fr", oldKey, newKey, "Appairer ?")
        assertTrue(msg.contains("3EB1-BD43"))
        assertTrue(msg.contains(KaonaClipboardPairingPrompt.fingerprint(newKey)))
        assertFalse(msg.contains(oldKey))
        assertFalse(msg.contains(newKey))
    }

    @Test
    fun firstPairingStillAsksAndShowsTheNewKey() {
        val msg = KaonaClipboardPairingPrompt.message("en", null, newKey, "Pair this phone?")
        assertTrue(msg.startsWith("Pair this phone?"))
        assertTrue(msg.contains(KaonaClipboardPairingPrompt.fingerprint(newKey)))
    }

    @Test
    fun unknownLanguageFallsBackToEnglish() {
        val msg = KaonaClipboardPairingPrompt.message("xx", oldKey, newKey, "")
        assertTrue(msg.startsWith("Already paired"))
    }
}
