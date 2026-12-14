import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.batonvpn.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.batonvpn.app"
        // VpnService и foreground-сервисы работают с Android 7.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Только 64-битные телефоны: движок Xray собирается под arm64.
        ndk { abiFilters += listOf("arm64-v8a") }
        externalNativeBuild { ndkBuild { abiFilters += listOf("arm64-v8a") } }
    }

    // Движок Xray лежит в приложении как libxray.so и запускается как
    // программа, поэтому библиотеки должны быть распакованы на диск.
    packaging {
        jniLibs {
            useLegacyPackaging = true
            keepDebugSymbols += "**/libxray.so"
        }
    }

    // Туннель tun2socks (hev-socks5-tunnel): CI кладёт исходники в src/main/jni.
    externalNativeBuild {
        ndkBuild {
            path = file("src/main/jni/Android.mk")
        }
    }

    // Подпись: CI кладёт android/key.properties с ключом из секретов репозитория.
    // Ключ должен быть один и тот же в каждой сборке, иначе Android не даст
    // обновить приложение поверх старого. Без файла (локальная сборка)
    // подписываем отладочным ключом.
    val keyFile = rootProject.file("key.properties")
    signingConfigs {
        if (keyFile.exists()) {
            create("baton") {
                val props = Properties()
                keyFile.inputStream().use { props.load(it) }
                storeFile = rootProject.file(props.getProperty("storeFile"))
                storePassword = props.getProperty("storePassword")
                keyAlias = props.getProperty("keyAlias")
                keyPassword = props.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (keyFile.exists()) "baton" else "debug")
            isMinifyEnabled = false
            isShrinkResources = false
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
