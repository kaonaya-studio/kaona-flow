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
    }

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

dependencies {
    // Pure Android SDK & Kotlin stdlib — zero proprietary or bloated external dependencies
    // Tests only (JVM, never in the app): Kaona Clipboard pairing and payload helpers.
    testImplementation("junit:junit:4.13.2")
    // The real org.json for the JVM tests (android.jar only has stubs): relay list parsing.
    testImplementation("org.json:json:20240303")
}
