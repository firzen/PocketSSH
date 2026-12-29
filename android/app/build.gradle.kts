plugins {
    id("com.android.application")
}
android {
    namespace = "com.example.pocketssh"
    compileSdk = 36
    ndkVersion = "28.2.13676358"
    defaultConfig {
        applicationId = "com.example.pocketssh"
        minSdk = 26
        targetSdk = 36
        versionCode = 29
        versionName = "0.8.0"
        ndk { abiFilters += "arm64-v8a" }
    }
    sourceSets["main"].assets.srcDir("../../macos/Sources/PocketSSH/Resources/Editor")
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    // ZXing uses ContextCompat and ActivityCompat but does not publish Core transitively.
    implementation("androidx.core:core:1.15.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20250107")
}
