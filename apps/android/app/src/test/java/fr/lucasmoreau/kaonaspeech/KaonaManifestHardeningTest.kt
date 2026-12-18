package fr.lucasmoreau.kaonaspeech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Manifest: cleartext limited to the PC on the LAN / VPN, no backup or
 * device transfer. Also the Play release notes, which were wrong for 2.4.3 (243).
 * Gradle runs JVM tests from the module directory (apps/android/app).
 */
class KaonaManifestHardeningTest {

    private fun read(path: String) = File(path).readText(Charsets.UTF_8)

    @Test
    fun cleartextOnlyTowardsPrivateOrTailscaleHosts() {
        for (ok in listOf(
            "http://192.168.5.10:18766",
            "http://10.0.0.2:18766/api/mobile/transcribe",
            "http://172.20.1.1:18766",
            "http://100.101.102.103:18766",
            "http://my-pc.tail1234.ts.net:18766",
            "http://my-pc.local:18766",
            "http://127.0.0.1:18766",
            "https://my-pc.example.com",
            "HTTPS://anything.example"
        )) assertTrue(ok, KaonaConfigStore.isCleartextAllowed(ok))

        for (bad in listOf(
            "http://8.8.8.8:18766",
            "http://example.com:18766",
            "http://relay.example.com",
            "http://172.32.0.1:18766",
            "http://100.128.0.1:18766",
            "http://192.168.5.1@evil.example/",
            "http://evil.example@192.168.5.1/",
            "http://192.168.5.1\\@evil.example/",
            "http://192.168.5.1.evil.example",
            "ftp://192.168.5.1",
            "192.168.5.1:18766",
            ""
        )) assertFalse(bad, KaonaConfigStore.isCleartextAllowed(bad))
    }

    @Test
    fun manifestHasNoGlobalCleartextAndNoBackup() {
        val manifest = read("src/main/AndroidManifest.xml")
        assertFalse(manifest.contains("usesCleartextTraffic"))
        assertTrue(manifest.contains("android:networkSecurityConfig=\"@xml/network_security_config\""))
        assertTrue(manifest.contains("android:allowBackup=\"false\""))
        assertTrue(manifest.contains("android:fullBackupContent=\"false\""))
        assertTrue(manifest.contains("android:dataExtractionRules=\"@xml/data_extraction_rules\""))

        // Written at build time from this template, with the service hosts of the build.
        val nsc = read("src/main/network_security_config.template.xml")
        assertFalse("generated only", File("src/main/res/xml/network_security_config.xml").exists())
        assertTrue(nsc.contains("        <!-- KAONA_SERVICE_DOMAINS -->"))
        for (host in listOf("googleapis.com", "groq.com", "openai.com")) {
            assertTrue(host, nsc.contains("<domain includeSubdomains=\"true\">$host</domain>"))
        }
        assertTrue(nsc.contains("<domain-config cleartextTrafficPermitted=\"false\">"))
        assertFalse("no user CA", nsc.contains("src=\"user\""))

        val rules = read("src/main/res/xml/data_extraction_rules.xml")
        for (section in listOf("cloud-backup", "device-transfer")) {
            val body = rules.substringAfter("<$section>").substringBefore("</$section>")
            for (domain in listOf("root", "file", "database", "sharedpref", "external")) {
                assertTrue("$section $domain", body.contains("<exclude domain=\"$domain\" path=\".\" />"))
            }
            assertFalse(body.contains("<include"))
        }
    }

    @Test
    fun playNotesAreShortAndNoLongerWrong() {
        val en = read("../play/whatsnew/en-US.txt").trim()
        val fr = read("../play/whatsnew/fr-FR.txt").trim()
        for (notes in listOf(en, fr)) {
            assertTrue("Play limit: ${notes.length} characters", notes.length in 1..500)
        }
        // The 243 notes said "(and back) through your Kaona account": pairing is by the desktop's QR.
        assertFalse(en.contains("through your Kaona account"))
        assertFalse(fr.contains("par votre compte Kaona"))
        assertTrue(en.contains("QR code"))
        assertTrue(fr.contains("QR code"))
        assertEquals(true, en.contains("not your Kaona account"))
    }
}
