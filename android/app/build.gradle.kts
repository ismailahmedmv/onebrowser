plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("io.sentry.android.gradle")
}

android {
    namespace = "app.privacybrowser"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.onebrowser"
        minSdk = 26
        targetSdk = 36
        versionCode = 2
        versionName = "0.2.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        val sentryDsn = (project.findProperty("sentryDsn") as String?).orEmpty()
        buildConfigField("String", "SENTRY_DSN", "\"$sentryDsn\"")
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
            signingConfig = signingConfigs.getByName("release")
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
    kotlinOptions { jvmTarget = "17" }
}

// Crash reports: the plugin only adds the ProGuard code map's ID to the app
// and, when an upload token is set (tools/sentry-env.sh), uploads the map.
// Everything else it can do (adding the SDK, tracing, source upload,
// telemetry) is off; the SDK is pinned below.
sentry {
    org.set((findProperty("sentryOrg") as String?).orEmpty())
    projectName.set((findProperty("sentryProject") as String?).orEmpty())
    val token = System.getenv("SENTRY_AUTH_TOKEN").orEmpty()
    authToken.set(token)
    includeProguardMapping.set(true)
    autoUploadProguardMapping.set(token.isNotEmpty())
    uploadNativeSymbols.set(false)
    includeNativeSources.set(false)
    includeSourceContext.set(false)
    includeDependenciesReport.set(false)
    telemetry.set(false)
    autoInstallation { enabled.set(false) }
    tracingInstrumentation { enabled.set(false) }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2025.08.00")
    implementation(composeBom)
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.core:core-ktx:1.15.0")
    // WebView profiles keep each private tab's cookies and storage apart.
    implementation("androidx.webkit:webkit:1.12.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")

    // The network engine (netcore/, built by tools/build_netcore.sh) and Tor.
    implementation(files("libs/onecore.aar"))
    implementation("info.guardianproject:tor-android:0.4.9.18.1")
    implementation("info.guardianproject:jtorctl:0.4.5.7")

    // Crash reports (settings/CrashReporting.kt), only when the user turns them on.
    // ndk catches crashes in the native code (network engine, Tor).
    implementation("io.sentry:sentry-android-core:8.68.0")
    implementation("io.sentry:sentry-android-ndk:8.68.0")

    // Unit tests run on the computer; Robolectric supplies Uri and SharedPreferences.
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.16")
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
