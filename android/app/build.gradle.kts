plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.nekofox.windchime"
    // Flutter 3.50.2 / AndroidX 编译期要求 compileSdk >= 36；运行时目标为 API 31 (Android 12)，
    // 并向下兼容 Android 7.0+ (API 24+)。API 24–25 上 AAudio 不可用，音频自动回退 OpenSL ES。
    compileSdk = 36
    ndkVersion = System.getenv("ANDROID_NDK_VERSION") ?: "30.0.16248370"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.nekofox.windchime"
        // 主干目标平台为 Android 12 (API 31)；最低兼容 Android 7.0 (API 24)
        minSdk = 24
        targetSdk = 31
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    lint {
        // 本项目为独立分发且明确以 Android 12 (API 31) 为目标平台，不受 Google Play targetSdk 门槛限制
        disable += "ExpiredTargetSdkVersion"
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
