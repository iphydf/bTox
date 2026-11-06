pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.5.0" apply false
}

// Gradle has to be able to write to every project, but the Flutter SDK can be
// read-only (such as with Nix). Use copies of its plugins in that case.
rootProject.children.filterNot { it.projectDir.canWrite() }.forEach {
    val copy = rootDir.resolve("../build/plugins/${it.name}")
    it.projectDir.copyRecursively(copy, overwrite = true)
    it.projectDir = copy
}

include(":app")
