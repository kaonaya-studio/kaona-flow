package fr.lucasmoreau.kaonaspeech

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Kaona ID token at rest, encrypted with an AES-256-GCM key that never leaves the
 * Android Keystore (the token used to sit in plain SharedPreferences).
 *
 * Stored value: "v1:<base64 iv>:<base64 ciphertext+tag>" in its own prefs file.
 * Existing users: the plain "kaona_id_token" is moved into the encrypted store the
 * first time it is read, then removed from the plain prefs (no new sign-in needed).
 * If the Keystore refuses (rare OEM bugs), the plain value is kept rather than
 * signing the user out, and moved on a later read.
 */
object KaonaSecretStore {

    /** What the store needs from SharedPreferences: lets the JVM tests use a map. */
    interface Kv {
        fun get(key: String): String?
        fun put(key: String, value: String)
        fun remove(key: String)
    }

    /** Encryption, replaced by a fake in the JVM tests (no Keystore there). */
    interface SecretCipher {
        fun encrypt(plain: String): String
        fun decrypt(sealed: String): String
    }

    const val SECURE_PREFS = "kaona_secure_prefs"
    const val PLAIN_KEY = "kaona_id_token"
    const val SEALED_KEY = "kaona_id_token_v1"

    fun readToken(plain: Kv, secure: Kv, cipher: SecretCipher): String {
        val sealed = secure.get(SEALED_KEY).orEmpty()
        if (sealed.isNotEmpty()) {
            val token = try {
                cipher.decrypt(sealed)
            } catch (_: Exception) {
                // Key gone (app data restored elsewhere, Keystore reset): signed out.
                secure.remove(SEALED_KEY)
                ""
            }
            // A plain copy can be left by a failed earlier migration: never keep both.
            if (token.isNotEmpty()) plain.remove(PLAIN_KEY)
            return token
        }
        val legacy = plain.get(PLAIN_KEY)?.trim().orEmpty()
        if (legacy.isNotEmpty() && writeSealed(secure, cipher, legacy)) plain.remove(PLAIN_KEY)
        return legacy
    }

    fun saveToken(plain: Kv, secure: Kv, cipher: SecretCipher, token: String) {
        val clean = token.trim()
        if (clean.isEmpty()) {
            clearToken(plain, secure)
            return
        }
        if (writeSealed(secure, cipher, clean)) {
            plain.remove(PLAIN_KEY)
        } else {
            secure.remove(SEALED_KEY)
            plain.put(PLAIN_KEY, clean)
        }
    }

    fun clearToken(plain: Kv, secure: Kv) {
        secure.remove(SEALED_KEY)
        plain.remove(PLAIN_KEY)
    }

    private fun writeSealed(secure: Kv, cipher: SecretCipher, token: String): Boolean = try {
        val sealed = cipher.encrypt(token)
        // Only trust a value that reads back: a broken Keystore must not lose the session.
        if (cipher.decrypt(sealed) == token) {
            secure.put(SEALED_KEY, sealed)
            true
        } else false
    } catch (_: Exception) {
        false
    }

    // --- Android implementations ---

    fun prefsKv(context: Context, name: String): Kv {
        val p = context.applicationContext.getSharedPreferences(name, Context.MODE_PRIVATE)
        return object : Kv {
            override fun get(key: String): String? = p.getString(key, null)
            // commit(): the plain copy is removed only once the sealed one is on disk.
            override fun put(key: String, value: String) { p.edit().putString(key, value).commit() }
            override fun remove(key: String) { p.edit().remove(key).commit() }
        }
    }

    object KeystoreCipher : SecretCipher by AesKeystoreCipher("kaona_id_token_key")

    /** Secret of the v3 pairing with the PC gateway: its own Keystore key. */
    object GatewayKeystoreCipher : SecretCipher by AesKeystoreCipher("kaona_gateway_device_key")

    /** AES-256-GCM with a non-exportable key of the Android Keystore, under [alias]. */
    class AesKeystoreCipher(private val alias: String) : SecretCipher {
        private val transformation = "AES/GCM/NoPadding"

        @Synchronized
        private fun key(): SecretKey {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (ks.getKey(alias, null) as? SecretKey)?.let { return it }
            val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            gen.init(
                KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
            )
            return gen.generateKey()
        }

        override fun encrypt(plain: String): String {
            val c = Cipher.getInstance(transformation)
            c.init(Cipher.ENCRYPT_MODE, key())
            val ct = c.doFinal(plain.toByteArray(Charsets.UTF_8))
            val b64 = Base64.getEncoder()
            return "v1:" + b64.encodeToString(c.iv) + ":" + b64.encodeToString(ct)
        }

        override fun decrypt(sealed: String): String {
            val parts = sealed.split(":")
            require(parts.size == 3 && parts[0] == "v1") { "unknown format" }
            val b64 = Base64.getDecoder()
            val c = Cipher.getInstance(transformation)
            c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b64.decode(parts[1])))
            return String(c.doFinal(b64.decode(parts[2])), Charsets.UTF_8)
        }
    }
}
