plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// The build of this version, from 1, which the app shows. tools/release/release.py
// writes it, and versionName below.
val shortBuild = 1

android {
    namespace = "app.privacybrowser"
    // 37.2, because the Tor library asks for it.
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    // Strips the native libraries and keeps their names for Google Play. Without
    // it, Gradle wants one exact version (tools/build.sh and GitHub set this).
    System.getenv("ANDROID_NDK_HOME")?.let { ndkPath = it }

    defaultConfig {
        applicationId = "app.onebrowser"
        minSdk = 26
        targetSdk = 36
        // Google Play takes each number once, and only higher ones. GitHub's builds for
        // Play set their own, from 101 (.github/workflows/android.yml).
        versionCode = System.getenv("ONEBROWSER_VERSION_CODE")?.toInt() ?: 2
        versionName = "0.3.0"
        buildConfigField("int", "SHORT_BUILD", "$shortBuild")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // What onecore.aar has (tools/build_netcore.sh). Without this, a 32-bit Intel
        // phone would get an app whose network engine is missing.
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
    }

    // Open-source licenses and the privacy policy, shared with iOS (tools/build_licenses.py).
    sourceSets {
        getByName("main") { assets.srcDirs("../../legal/app", "../../lists") }
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // Play upload key, kept outside the repo:
    // ~/.android-keys/onebrowser-upload.jks, password from ONEBROWSER_KS_PASS.
    // Release: ONEBROWSER_KS_PASS=$(cat ~/.android-keys/onebrowser-upload.pass) ./gradlew bundleRelease
    signingConfigs {
        create("release") {
            val ks = file(System.getProperty("user.home") + "/.android-keys/onebrowser-upload.jks")
            if (ks.exists()) {
                storeFile = ks
                storePassword = System.getenv("ONEBROWSER_KS_PASS") ?: ""
                keyAlias = "upload"
                keyPassword = System.getenv("ONEBROWSER_KS_PASS") ?: ""
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Without the key (on GitHub) the bundle is built, but not signed.
            signingConfig = signingConfigs.getByName("release").takeIf { it.storeFile != null }
            // The bundle carries what Google Play needs to show real names in its own crash
            // reports: R8's code map always, and with this the names in native libraries that
            // weren't built without them.
            ndk { debugSymbolLevel = "SYMBOL_TABLE" }
        }
    }

    // Android Lint, run by tools/release/check.sh (./gradlew :app:lintRelease).
    // Errors stop the release; accessibility problems count as errors.
    lint {
        abortOnError = true
        checkReleaseBuilds = true
        error += setOf("ContentDescription", "ClickableViewAccessibility", "LabelFor", "KeyboardInaccessibleWidget")
        disable += setOf("GradleDependency", "NewerVersionAvailable", "AndroidGradlePluginVersion")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2026.12.00")
    implementation(composeBom)
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.core:core-ktx:1.20.0")
    // WebView profiles keep each private tab's cookies and storage apart.
    implementation("androidx.webkit:webkit:1.12.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")

    // The network engine (netcore/, built by tools/build_netcore.sh) and Tor.
    implementation(files("libs/onecore.aar"))
    implementation("info.guardianproject:tor-android:0.4.9.18.1")

    // Unit tests run on the computer; Robolectric supplies Uri and SharedPreferences.
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.18.1")
    testImplementation("androidx.test:core:1.6.1")

    // UI tests run on an emulator or a phone.
    androidTestImplementation(composeBom)
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    // Accessibility Test Framework checks in UI tests (Compose 1.8+).
    androidTestImplementation("androidx.compose.ui:ui-test-junit4-accessibility")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
