import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.bacchus.browser"
    // GeckoView 161 needs compileSdk 37.2 (newer than Flutter's default).
    compileSdk = maxOf(37, flutter.compileSdkVersion)
    compileSdkMinor = 2
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.bacchus.browser"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(26, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // CI builds one APK per ABI. GeckoView and the Rust core ship native
        // libraries for every ABI, so filter them to the one being built.
        System.getenv("BACCHUS_ABI")?.takeIf { it.isNotBlank() }?.let { abi ->
            ndk { abiFilters += abi }
        }
    }

    // Release signing comes from CI secrets (see docs/RELEASING.md). Without
    // them, release builds fall back to the debug key so local builds work.
    val keystoreB64 = System.getenv("ANDROID_KEYSTORE_B64")
    signingConfigs {
        if (!keystoreB64.isNullOrBlank()) {
            create("release") {
                val file = layout.buildDirectory.file("release.p12").get().asFile
                file.parentFile.mkdirs()
                file.writeBytes(Base64.getMimeDecoder().decode(keystoreB64))
                storeFile = file
                storeType = "PKCS12"
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ANDROID_KEY_ALIAS") ?: "bacchus"
                keyPassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                enableV1Signing = false
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Mozilla GeckoView (MPL-2.0), release channel. Bump promptly for security
    // fixes; see docs/PLAN.md section 2.1.
    implementation("org.mozilla.geckoview:geckoview:161.0.20261118180411")
}
