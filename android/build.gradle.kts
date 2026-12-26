plugins {
    id("com.android.application") version "9.5.3" apply false
    id("org.jetbrains.kotlin.android") version "2.5.0" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.5.0" apply false
    // Uploads the ProGuard code map so crash reports show real names.
    id("io.sentry.android.gradle") version "6.30.0" apply false
}
