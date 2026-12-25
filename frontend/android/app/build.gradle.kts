plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val appId = (findProperty("garrison.appId") as String?)?.takeIf { it.isNotBlank() }
    ?: System.getenv("GARRISON_APP_ID")?.takeIf { it.isNotBlank() }
    ?: "dev.sideral.garrison"
val authCallbackScheme =
    (findProperty("garrison.authCallbackScheme") as String?)?.takeIf { it.isNotBlank() }
        ?: System.getenv("GARRISON_AUTH_CALLBACK_SCHEME")?.takeIf { it.isNotBlank() }
        ?: appId

android {
    namespace = "garrison.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = appId
        manifestPlaceholders["authCallbackScheme"] = authCallbackScheme
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val releaseKeystorePath = System.getenv("GARRISON_ANDROID_KEYSTORE_PATH")
    val allowDebugSigning = System.getenv("GARRISON_ALLOW_DEBUG_SIGNING") == "true" ||
        (findProperty("garrison.allowDebugSigning") as String?) == "true"
    if (!releaseKeystorePath.isNullOrBlank()) {
        signingConfigs {
            create("release") {
                storeFile = file(releaseKeystorePath)
                storePassword = System.getenv("GARRISON_ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("GARRISON_ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("GARRISON_ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (!releaseKeystorePath.isNullOrBlank()) {
                signingConfigs.getByName("release")
            } else if (allowDebugSigning) {
                logger.warn(
                    "GARRISON_ANDROID_KEYSTORE_PATH is unset; signing release build with " +
                        "the debug keystore because GARRISON_ALLOW_DEBUG_SIGNING=true.",
                )
                signingConfigs.getByName("debug")
            } else {
                null
            }
        }
    }

    gradle.taskGraph.whenReady {
        val runsReleasePackaging = allTasks.any { task ->
            task.name.contains("Release") &&
                (task.name.startsWith("assemble") ||
                    task.name.startsWith("bundle") ||
                    task.name.startsWith("package"))
        }
        if (runsReleasePackaging && releaseKeystorePath.isNullOrBlank() && !allowDebugSigning) {
            throw GradleException(
                "Release Android builds require GARRISON_ANDROID_KEYSTORE_PATH " +
                    "(or set GARRISON_ALLOW_DEBUG_SIGNING=true for local/CI verification builds).",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
