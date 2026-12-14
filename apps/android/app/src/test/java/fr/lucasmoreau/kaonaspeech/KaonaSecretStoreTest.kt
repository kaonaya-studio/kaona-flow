package fr.lucasmoreau.kaonaspeech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class KaonaSecretStoreTest {

    private class MapKv : KaonaSecretStore.Kv {
        val m = HashMap<String, String>()
        override fun get(key: String) = m[key]
        override fun put(key: String, value: String) { m[key] = value }
        override fun remove(key: String) { m.remove(key) }
    }

    /** Reversible fake: the stored value must never equal the token. */
    private object FakeCipher : KaonaSecretStore.SecretCipher {
        override fun encrypt(plain: String) = "v1:" + plain.reversed()
        override fun decrypt(sealed: String): String {
            require(sealed.startsWith("v1:"))
            return sealed.removePrefix("v1:").reversed()
        }
    }

    private object BrokenCipher : KaonaSecretStore.SecretCipher {
        override fun encrypt(plain: String): String = throw IllegalStateException("keystore")
        override fun decrypt(sealed: String): String = throw IllegalStateException("keystore")
    }

    private val plainKey = KaonaSecretStore.PLAIN_KEY
    private val sealedKey = KaonaSecretStore.SEALED_KEY

    @Test
    fun existingPlainTokenIsMigratedOnFirstRead() {
        val plain = MapKv().apply { put(plainKey, " tok-123 ") }
        val secure = MapKv()
        assertEquals("tok-123", KaonaSecretStore.readToken(plain, secure, FakeCipher))
        assertNull(plain.get(plainKey))
        assertTrue(secure.get(sealedKey)!!.isNotEmpty())
        assertFalse(secure.get(sealedKey)!!.contains("tok-123"))
        // Second read comes from the encrypted store.
        assertEquals("tok-123", KaonaSecretStore.readToken(plain, secure, FakeCipher))
    }

    @Test
    fun saveNeverWritesThePlainToken() {
        val plain = MapKv().apply { put(plainKey, "old") }
        val secure = MapKv()
        KaonaSecretStore.saveToken(plain, secure, FakeCipher, "new-token")
        assertNull(plain.get(plainKey))
        assertEquals("new-token", KaonaSecretStore.readToken(plain, secure, FakeCipher))
    }

    @Test
    fun clearRemovesBothCopies() {
        val plain = MapKv().apply { put(plainKey, "a") }
        val secure = MapKv()
        KaonaSecretStore.saveToken(plain, secure, FakeCipher, "b")
        plain.put(plainKey, "a")
        KaonaSecretStore.clearToken(plain, secure)
        assertEquals("", KaonaSecretStore.readToken(plain, secure, FakeCipher))
        assertTrue(plain.m.isEmpty() && secure.m.isEmpty())
    }

    @Test
    fun brokenKeystoreKeepsTheSessionInsteadOfSigningOut() {
        val plain = MapKv().apply { put(plainKey, "tok") }
        val secure = MapKv()
        assertEquals("tok", KaonaSecretStore.readToken(plain, secure, BrokenCipher))
        assertEquals("tok", plain.get(plainKey))
        KaonaSecretStore.saveToken(plain, secure, BrokenCipher, "tok2")
        assertEquals("tok2", plain.get(plainKey))
        assertNull(secure.get(sealedKey))
        // Keystore works again later: migrated then.
        assertEquals("tok2", KaonaSecretStore.readToken(plain, secure, FakeCipher))
        assertNull(plain.get(plainKey))
    }

    @Test
    fun unreadableSealedValueMeansSignedOut() {
        val plain = MapKv()
        val secure = MapKv().apply { put(sealedKey, "v1:garbage") }
        assertEquals("", KaonaSecretStore.readToken(plain, secure, BrokenCipher))
        assertNull(secure.get(sealedKey))
    }

    @Test
    fun leftoverPlainCopyIsDroppedOnceSealedReads() {
        val plain = MapKv().apply { put(plainKey, "stale") }
        val secure = MapKv().apply { put(sealedKey, FakeCipher.encrypt("good")) }
        assertEquals("good", KaonaSecretStore.readToken(plain, secure, FakeCipher))
        assertNull(plain.get(plainKey))
    }
}
