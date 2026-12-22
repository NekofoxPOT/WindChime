import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    // Read as UTF-8 (stripping optional Windows UTF-8 BOM) so non-ASCII key aliases decode cleanly.
    keystorePropertiesFile
        .readText(Charsets.UTF_8)
        .removePrefix("\uFEFF")
        .reader()
        .use { keystoreProperties.load(it) }
}

android {
    namespace = "com.nekofox.windchime"
    // Flutter 3.50.2 / AndroidX 编译期要求 compileSdk >= 36；最低兼容 Android 7 (API 24)，目标 Android 14 (API 34)
    compileSdk = 36
    ndkVersion = System.getenv("ANDROID_NDK_VERSION") ?: "30.0.16248370"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.nekofox.windchime"
        // 最低支持 Android 7.0 (API 24，AAudio 运行时 dlopen 并自动回退 OpenSL ES)，目标平台 Android 14 (API 34)
        minSdk = 24
        targetSdk = 34
        // 仅打包 64 位 arm64-v8a，不构建/打包 32 位 armeabi-v7a
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                val storeFilePath = keystoreProperties.getProperty("storeFile")?.trim()
                    ?: error("android/key.properties is missing 'storeFile'")
                val rawFile = File(storeFilePath)
                val resolvedStoreFile = when {
                    rawFile.isAbsolute -> rawFile
                    file(storeFilePath).exists() -> file(storeFilePath)
                    else -> rootProject.file(storeFilePath)
                }
                require(resolvedStoreFile.exists()) {
                    "Release keystore file not found: ${resolvedStoreFile.absolutePath}"
                }
                storeFile = resolvedStoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
                    ?: error("android/key.properties is missing 'storePassword'")
                keyAlias = keystoreProperties.getProperty("keyAlias")?.trim()
                    ?: error("android/key.properties is missing 'keyAlias'")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                    ?: error("android/key.properties is missing 'keyPassword'")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                // Local/CI fallback when android/key.properties is not present.
                signingConfigs.getByName("debug")
            }
        }
    }

    lint {
        // 本项目为独立分发且目标平台为 Android 14 (API 34)，不受 Google Play 商店 targetSdk 门槛限制
        disable += "ExpiredTargetSdkVersion"
    }

    packaging {
        jniLibs {
            // 仅保留 64 位 arm64-v8a，剥离三方插件（如 jni/libdartjni.so）自带的 32 位与 x86 产物
            excludes += setOf(
                "**/armeabi-v7a/**",
                "**/armeabi/**",
                "**/x86/**",
                "**/x86_64/**",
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
