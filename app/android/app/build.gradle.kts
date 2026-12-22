import java.util.Base64

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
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
        val preview = providers.gradleProperty("wingbellPreview").orNull == "true"
        if (preview) applicationIdSuffix = ".preview"
        manifestPlaceholders["wingbellLabel"] = if (preview) "WingBell Live" else "WingBell"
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
