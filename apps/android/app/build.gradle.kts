import java.net.URI
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Clé de signature release (jamais dans le dépôt), lue seulement par variables d'environnement,
// sans emplacement par défaut : KAONA_ANDROID_KEYSTORE (chemin du magasin de clés), et
// KAONA_ANDROID_KEYSTORE_PASSWORD ou KAONA_ANDROID_KEYSTORE_PASSWORD_FILE (fichier qui contient le
// mot de passe). Sans elles, le .aab release sort non signé ; un build debug n'en a pas besoin.
val releaseKeystore = System.getenv("KAONA_ANDROID_KEYSTORE")?.takeIf { it.isNotBlank() }?.let(::File)
val releasePassword = System.getenv("KAONA_ANDROID_KEYSTORE_PASSWORD")?.takeIf { it.isNotBlank() }
    ?: System.getenv("KAONA_ANDROID_KEYSTORE_PASSWORD_FILE")?.takeIf { it.isNotBlank() }
        ?.let(::File)?.let { if (it.exists()) it.readText().trim() else null }

// Adresses des services en ligne (aucune dans le dépôt). Lues dans local.properties (ignoré par git)
// ou, à défaut, dans l'environnement :
//   kaona.apiUrl    / KAONA_API        compte Kaona ID (origine https)
//   kaona.relayUrl  / KAONA_RELAY_URL  relais de partage et de signalement (origine https)
// Une adresse absente ou invalide vaut "" : la fonction qui en dépend est désactivée.
val localProps = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

/** `https://host` pour une origine https sans chemin, identifiants, requête ni port autre que 443 ; sinon "". */
fun httpsOrigin(raw: String?): String {
    val value = raw?.trim().orEmpty()
    if (value.isEmpty()) return ""
    return try {
        val u = URI(value)
        val host = u.host?.lowercase().orEmpty()
        val okPath = u.rawPath.isNullOrEmpty() || u.rawPath == "/"
        val okPort = u.port == -1 || u.port == 443
        if (u.scheme?.lowercase() == "https" && host.matches(Regex("^[a-z0-9.-]+\\.[a-z0-9-]+$")) &&
            u.rawUserInfo == null && okPath && okPort && u.rawQuery == null && u.rawFragment == null
        ) "https://$host" else ""
    } catch (_: Exception) {
        ""
    }
}

fun serviceOrigin(prop: String, env: String): String =
    httpsOrigin(localProps.getProperty(prop)?.takeIf { it.isNotBlank() } ?: System.getenv(env))

val kaonaApiUrl = serviceOrigin("kaona.apiUrl", "KAONA_API")
val kaonaRelayUrl = serviceOrigin("kaona.relayUrl", "KAONA_RELAY_URL")

// Configuration de sécurité réseau, écrite à chaque build : les hôtes des services configurés sont
// HTTPS seulement, sous-domaines compris, comme les fournisseurs de transcription.
val networkConfigDir = layout.buildDirectory.dir("generated/kaonaNetworkConfig/res")
val generateNetworkSecurityConfig by tasks.registering {
    val hosts = listOf(kaonaApiUrl, kaonaRelayUrl).filter { it.isNotEmpty() }
        .map { it.removePrefix("https://") }.distinct()
    val template = file("src/main/network_security_config.template.xml")
    inputs.property("hosts", hosts)
    inputs.file(template)
    outputs.dir(networkConfigDir)
    doLast {
        val domains = hosts.joinToString("") { "        <domain includeSubdomains=\"true\">$it</domain>\n" }
        val out = networkConfigDir.get().file("xml/network_security_config.xml").asFile
        out.parentFile.mkdirs()
        out.writeText(template.readText(Charsets.UTF_8).replace(Regex(" *<!-- KAONA_SERVICE_DOMAINS -->\\r?\n"), Regex.escapeReplacement(domains)), Charsets.UTF_8)
    }
}

android {
    // Le code reste dans le paquet Kotlin fr.lucasmoreau.kaonaspeech ; seul l'identifiant publié change.
    namespace = "fr.lucasmoreau.kaonaspeech"
    compileSdk = 36

    signingConfigs {
        if (releaseKeystore != null && releaseKeystore.exists() && releasePassword != null) {
            create("release") {
                storeFile = releaseKeystore
                storePassword = releasePassword
                keyAlias = System.getenv("KAONA_ANDROID_KEY_ALIAS") ?: "kaona-player"
                keyPassword = releasePassword
            }
        }
    }

    defaultConfig {
        // Kaona Flow (ex-Kaona Speech), fiche 05 : identifiant de la fiche Google Play.
        applicationId = "fr.lucasmoreau.kaona.flow"
        minSdk = 26
        targetSdk = 36
        versionCode = 244
        versionName = "2.4.4"
        buildConfigField("String", "KAONA_API_URL", "\"$kaonaApiUrl\"")
        buildConfigField("String", "KAONA_RELAY_URL", "\"$kaonaRelayUrl\"")
    }

    buildFeatures {
        buildConfig = true
    }

    sourceSets["main"].res.srcDir(networkConfigDir)

    buildTypes {
        release {
            signingConfigs.findByName("release")?.let { signingConfig = it }
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
        debug {
            applicationIdSuffix = ""
            versionNameSuffix = ""
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }
}

tasks.named("preBuild") { dependsOn(generateNetworkSecurityConfig) }

dependencies {
    // Pure Android SDK & Kotlin stdlib — zero proprietary or bloated external dependencies
    // Tests only (JVM, never in the app): Kaona Clipboard pairing and payload helpers.
    testImplementation("junit:junit:4.13.2")
    // The real org.json for the JVM tests (android.jar only has stubs): relay list parsing.
    testImplementation("org.json:json:20240303")
}
