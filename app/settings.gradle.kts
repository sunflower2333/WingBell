pluginManagement {
    repositories {
        google { content { includeGroupByRegex("com[.]android.*"); includeGroupByRegex("androidx.*"); includeGroupByRegex("com[.]google.*") } }
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositories {
        google { content { includeGroupByRegex("com[.]android.*"); includeGroupByRegex("androidx.*"); includeGroupByRegex("com[.]google.*") } }
        mavenCentral()
        maven("https://developer.huawei.com/repo/") { content { includeGroupByRegex("com[.]huawei.*") } }
        maven("https://developer.hihonor.com/repo/") { content { includeGroupByRegex("com[.]hihonor.*") } }
        maven("https://repos.vivo.com.cn/maven/repository/external-lib/") { content { includeGroup("vivo") } }
        maven("https://jitpack.io") { content { includeGroup("com.github.mvn-repository") } }
    }
}
rootProject.name = "WingBell"
include(":shared", ":androidApp")
