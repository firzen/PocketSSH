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
        versionCode = 12
        versionName = "0.3.8"
        ndk { abiFilters += "arm64-v8a" }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}
