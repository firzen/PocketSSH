pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
plugins {
    id("com.android.application") version "9.3.1" apply false
}
rootProject.name = "PocketSSH"
include(":app")
