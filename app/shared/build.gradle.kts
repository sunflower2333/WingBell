plugins {
    kotlin("multiplatform")
    id("com.android.kotlin.multiplatform.library")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.compose")
}
kotlin {
    android {
        namespace = "life.kancy.wingbell.shared"
        compileSdk { version = release(37) { minorApiLevel = 2 } }
        minSdk = 24
    }
    jvm()
    listOf(iosArm64(), iosSimulatorArm64()).forEach { target ->
        target.binaries.framework {
            baseName = "WingBellKit"
            isStatic = true
        }
    }
    sourceSets {
        commonMain.dependencies {
            implementation("androidx.sqlite:sqlite-bundled:2.6.2")
            implementation("org.jetbrains.compose.runtime:runtime:1.13.0")
            implementation("org.jetbrains.compose.foundation:foundation:1.13.0")
            api("org.jetbrains.compose.material3:material3:1.13.0")
            implementation("androidx.navigationevent:navigationevent-compose:1.2.0")
            implementation("org.jetbrains.compose.material:material-icons-core:1.7.3")
            implementation("top.yukonga.miuix.kmp:miuix-glass:0.9.5-rc06")
            implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
            api("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
            implementation("org.jetbrains.kotlinx:kotlinx-datetime:0.7.1")
            implementation("io.ktor:ktor-client-core:3.3.3")
            implementation("io.ktor:ktor-client-websockets:3.3.3")
            implementation("org.jetbrains:markdown:0.7.3")
        }
        androidMain.dependencies { implementation("io.ktor:ktor-client-okhttp:3.3.3") }
        iosMain.dependencies { implementation("io.ktor:ktor-client-darwin:3.3.3") }
        jvmMain.dependencies { implementation("io.ktor:ktor-client-okhttp:3.3.3") }
        commonTest.dependencies {
            implementation(kotlin("test"))
            implementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
        }
        jvmTest.dependencies { implementation(compose.desktop.currentOs) }
    }
}
