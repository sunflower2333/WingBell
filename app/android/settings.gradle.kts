pluginManagement {
    val flutterSdkPath = run {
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
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.1.0" apply false
}

include(":app")

// The four plugins generate Pigeon types such as FlutterError in the default
// JVM package. Namespace their generated bindings in isolated build copies.
// The pub cache and the platform channel names must stay unchanged.
for (name in listOf("mi_push", "oppo_push", "honor_push", "vivo_push")) {
    val descriptor = project(":" + name)
    val source = descriptor.projectDir
    val target = settingsDir.resolve(".gradle/wingbell/" + name + "/android")
    target.mkdirs()
    source.parentFile.resolve("pubspec.yaml").copyTo(target.parentFile.resolve("pubspec.yaml"), overwrite = true)
    for (file in listOf("build.gradle", "consumer-rules.pro", "settings.gradle")) {
        source.resolve(file).copyTo(target.resolve(file), overwrite = true)
    }
    source.resolve("src/main").copyRecursively(target.resolve("src/main"), overwrite = true)
    val pkg = "com.skyza." + name
    target.resolve("src/main/kotlin").walkTopDown().filter { it.extension == "kt" }.forEach { file ->
        val text = file.readText()
        if (file.name == "Messages.g.kt") {
            check(!text.contains("package ")) { "Check upstream Pigeon package in " + name }
            val firstImport = text.indexOf("import android.util.Log")
            check(firstImport >= 0)
            file.writeText(text.substring(0, firstImport) + "package " + pkg + "\n\n" + text.substring(firstImport))
        } else {
            file.writeText(text.replace(Regex("(?m)^import [A-Z]\\w*\\r?$"), ""))
        }
    }
    descriptor.projectDir = target
}
