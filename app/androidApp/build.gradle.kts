plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

val releaseVersion = rootProject.file("version.yaml").readText().trim().substringAfter("version: ").split("+")
// Source archives have no git metadata; build those without a revision suffix.
fun git(vararg args: String) = providers.exec {
    workingDir(rootDir)
    commandLine("git", *args)
    isIgnoreExitValue = true
}.standardOutput.asText.get().trim()
val revision = git("rev-parse", "--short=7", "HEAD").takeIf { it.matches(Regex("[0-9a-f]{7,40}")) }
val dirty = revision != null && git("status", "--porcelain", "--", ".").isNotBlank()
val aboutVersion = listOfNotNull(releaseVersion.first(), revision, "dirty".takeIf { dirty }).joinToString("-")
val withPush = providers.environmentVariable("WINGBELL_NATIVE_PUSH").orNull == "true"
val legacy = providers.environmentVariable("WINGBELL_CLIENT_JSON").orNull
    ?.takeIf { withPush && it.isNotBlank() }
    ?.let { groovy.json.JsonSlurper().parseText(it) as Map<*, *> }
val clientSettings = listOf("MI_APP_ID","MI_APP_KEY","HONOR_APP_ID","HUAWEI_APP_ID","OPPO_APP_KEY",
    "OPPO_CLIENT_SECRET","VIVO_APP_ID","VIVO_APP_KEY","FIREBASE_ANDROID_APP_ID","FIREBASE_PROJECT_ID",
    "FIREBASE_ANDROID_API_KEY","FIREBASE_SENDER_ID").associateWith { key ->
    providers.environmentVariable(key).orNull?.takeIf { it.isNotBlank() } ?: (legacy?.get(key) as? String).orEmpty()
}
require(clientSettings.getValue("OPPO_APP_KEY").isBlank() == clientSettings.getValue("OPPO_CLIENT_SECRET").isBlank()) {
    "Set both OPPO_APP_KEY and OPPO_CLIENT_SECRET or omit both"
}

android {
    namespace = "life.kancy.wingbell"
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    defaultConfig {
        applicationId = "life.kancy.wingbell"
        minSdk = 24
        targetSdk = 35
        versionName = releaseVersion.first()
        versionCode = releaseVersion.last().toInt()
        buildConfigField("String", "ABOUT_VERSION", "\"$aboutVersion\"")
        for ((key,value) in clientSettings) {
            val safe = value.replace("\\","\\\\").replace("\"","\\\"")
            buildConfigField("String",key,"\"$safe\"")
            manifestPlaceholders[key] = value.ifEmpty { "0" }
        }
    }
    if (providers.environmentVariable("WINGBELL_RELEASE_APKS").orNull == "true") {
        splits.abi {
            isEnable = true
            reset()
            include("arm64-v8a","x86_64")
            isUniversalApk = true
        }
        packaging.jniLibs.excludes += setOf("**/armeabi-v7a/*.so","**/x86/*.so")
    }
    buildTypes {
        release {
            isMinifyEnabled = false
            isShrinkResources = false
            signingConfig = signingConfigs.getByName("debug")
        }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    if(withPush) {
        for (name in listOf("debug","release")) sourceSets.getByName(name).manifest.srcFile("src/push/AndroidManifest.xml")
    }
    sourceSets.getByName("main").kotlin.srcDir(if (withPush) "src/push/kotlin" else "src/plain/kotlin")
}
dependencies {
    implementation(project(":shared"))
    implementation("androidx.activity:activity-compose:1.12.2")
    implementation("androidx.fragment:fragment:1.7.1")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    implementation("com.google.zxing:core:3.5.3")
    if(withPush) {
        implementation("com.huawei.hms:push:6.13.0.301")
        implementation("com.hihonor.mcs:push:8.0.12.307")
        implementation("com.github.mvn-repository:mi-push:6.0.1")
        implementation("com.github.mvn-repository:heytap-push:3.7.1")
        implementation("vivo:vpush:4.1.0.0")
        implementation("com.google.firebase:firebase-messaging:24.1.2")
    }
}
