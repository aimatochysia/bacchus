import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    // Keep folders that start with "_" in assets (uBlock Origin's _locales);
    // the default pattern drops them. Hidden files stay out.
    androidResources {
        ignoreAssetsPattern = "!.svn:!.git:!.ds_store:!*.scc:.*:!CVS:!thumbs.db:!picasa.ini:!*~"
    }
    namespace = "app.bacchus.browser"
    // GeckoView 161 needs compileSdk 37.2 (newer than Flutter's default).
    compileSdk = maxOf(37, flutter.compileSdkVersion)
    compileSdkMinor = 2
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        buildConfig = true
    }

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
        // Dev builds (BACCHUS_DEV=true, emulator smoke test only) send Gecko's
        // web console to logcat so extension errors show up in CI.
        buildConfigField("boolean", "DEV", (System.getenv("BACCHUS_DEV") == "true").toString())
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

    packaging {
        jniLibs {
            // Compress native libraries: Gecko's libxul is ~130 MB uncompressed.
            useLegacyPackaging = true
            // CI builds one APK per ABI (BACCHUS_ABI). GeckoView ships libraries
            // for every ABI, so drop the others.
            val abi = System.getenv("BACCHUS_ABI")
            if (!abi.isNullOrBlank()) {
                listOf("arm64-v8a", "armeabi-v7a", "x86_64", "x86")
                    .filter { it != abi }
                    .forEach { excludes += "lib/$it/**" }
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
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
    // Fingerprint unlock for the app lock and the vault (Apache-2.0).
    implementation("androidx.biometric:biometric:1.1.0")
}
