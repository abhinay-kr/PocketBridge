import java.util.Properties

pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "PocketBridge"

include(":core-protocol")
include(":core-network")

val localProps = Properties().apply {
    val file = File(rootDir, "local.properties")
    if (file.isFile) file.inputStream().use { load(it) }
}
val sdkDir = localProps.getProperty("sdk.dir")
    ?: System.getenv("ANDROID_HOME")
    ?: System.getenv("ANDROID_SDK_ROOT")

if (!sdkDir.isNullOrBlank() && File(sdkDir).isDirectory) {
    include(":app")
} else {
    logger.warn("Android SDK not found (set android/local.properties sdk.dir or ANDROID_HOME); skipping :app module.")
}
