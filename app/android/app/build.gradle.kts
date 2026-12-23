import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Refresh before each assemble, including IDE and local builds.
val stampRevision = tasks.register<Exec>("stampRevision") {
    val sdk = Properties().apply {
        rootProject.file("local.properties").inputStream().use { load(it) }
    }.getProperty("flutter.sdk")
    val dart = if (System.getProperty("os.name").startsWith("Windows")) "dart.exe" else "dart"
    workingDir(rootProject.projectDir.parentFile)
    commandLine("$sdk/bin/cache/dart-sdk/bin/$dart", "tool/revision.dart")
}
tasks.matching { it.name.startsWith("compileFlutterBuild") }.configureEach {
    dependsOn(stampRevision)
}

val clientSettings = (project.findProperty("dart-defines") as? String).orEmpty()
    .split(",").filter { it.isNotBlank() }
    .map { String(Base64.getDecoder().decode(it)) }
    .associate { it.substringBefore("=") to it.substringAfter("=", "") }

dependencies {
    implementation("com.huawei.hms:push:6.13.0.301")
}

android {
    namespace = "life.kancy.wingbell"
    compileSdk = 36
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {

        applicationId = "life.kancy.wingbell"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 23
        targetSdk = 35
        for (key in listOf("HUAWEI_APP_ID", "HONOR_APP_ID", "VIVO_APP_ID", "VIVO_APP_KEY")) {
            manifestPlaceholders[key] = clientSettings[key]?.ifBlank { "0" } ?: "0"
        }
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {

            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

flutter {
    source = "../.."
}
