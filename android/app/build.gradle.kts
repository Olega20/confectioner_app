import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
val usePermanentReleaseSigning =
    System.getenv("USE_PERMANENT_RELEASE_SIGNING") == "true"

if (usePermanentReleaseSigning && !keystorePropertiesFile.exists()) {
    throw GradleException(
        "USE_PERMANENT_RELEASE_SIGNING=true, но android/key.properties не найден"
    )
}

android {
    namespace = "com.olega20.confectioner_app"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.olega20.confectioner_app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        multiDexEnabled = true
    }

    if (usePermanentReleaseSigning) {
        signingConfigs.create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
                ?: throw GradleException("keyAlias отсутствует в android/key.properties")
            keyPassword = keystoreProperties.getProperty("keyPassword")
                ?: throw GradleException("keyPassword отсутствует в android/key.properties")
            storeFile = file(
                keystoreProperties.getProperty("storeFile")
                    ?: throw GradleException("storeFile отсутствует в android/key.properties")
            )
            storePassword = keystoreProperties.getProperty("storePassword")
                ?: throw GradleException("storePassword отсутствует в android/key.properties")
        }
    }

    buildTypes {
        release {
            // Keep the existing local debug certificate by default so current
            // installations remain updateable. Opt in only after verifying
            // that the configured release certificate matches the installed app.
            signingConfig = if (usePermanentReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}


flutter {
    source = "../.."
}

// После успешной Release-сборки сохраняем дополнительную APK-копию
// с последовательным номером: confectioner_app_001.apk, _002.apk и т.д.
val copyNumberedReleaseApk = tasks.register("copyNumberedReleaseApk") {
    doLast {
        val sourceApk = layout.buildDirectory
            .file("outputs/apk/release/app-release.apk")
            .get()
            .asFile

        if (!sourceApk.exists()) {
            throw GradleException("Release APK не найден: ${sourceApk.absolutePath}")
        }

        val counterFile = rootProject.file(".apk-build-number")
        val previousNumber = counterFile.takeIf { it.exists() }
            ?.readText()
            ?.trim()
            ?.toIntOrNull() ?: 0
        val nextNumber = previousNumber + 1
        counterFile.writeText(nextNumber.toString())

        val outputDirectory = layout.buildDirectory
            .dir("outputs/flutter-apk")
            .get()
            .asFile
        outputDirectory.mkdirs()

        val numberedName = "confectioner_app_${nextNumber.toString().padStart(3, '0')}.apk"
        sourceApk.copyTo(File(outputDirectory, numberedName), overwrite = true)
        println("Создан APK: ${File(outputDirectory, numberedName).absolutePath}")
    }
}

tasks.matching { it.name == "assembleRelease" }.configureEach {
    finalizedBy(copyNumberedReleaseApk)
}
