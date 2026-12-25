plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.magicschedule.magic_schedule"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.magicschedule.magic_schedule"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        // 固定测试签名（仅用于 GitHub 侧载发行版的自更新；正式上架请替换为私有签名并妥善保管）
        create("sqtaksRelease") {
            storeFile = file("sqtaks-test.p12")
            storeType = "PKCS12"
            storePassword = "sqtaks-test-2026"
            keyAlias = "sqtaks"
            keyPassword = "sqtaks-test-2026"
        }
    }

    buildTypes {
        release {
            // 固定同一签名证书，保证 v0.0.6 之后应用内更新可覆盖安装
            signingConfig = signingConfigs.getByName("sqtaksRelease")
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

dependencies {
    // flutter_local_notifications v19+ 定时通知所需的核心库脱糖
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // v0.0.9：原生后台周期同步 Worker（与 workmanager 插件同一 WorkManager 版本）
    implementation("androidx.work:work-runtime:2.11.2")
}
