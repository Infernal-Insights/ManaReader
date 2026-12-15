plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val previewSigning = providers.environmentVariable("MANA_ANDROID_PREVIEW").orNull == "1"
val signingVariables = listOf(
    "MANA_ANDROID_KEYSTORE",
    "MANA_ANDROID_KEY_ALIAS",
    "MANA_ANDROID_STORE_PASSWORD",
    "MANA_ANDROID_KEY_PASSWORD",
)
val signingValues = signingVariables.associateWith {
    providers.environmentVariable(it).orNull?.takeIf(String::isNotBlank)
}

if (previewSigning) {
    require(signingValues.values.none { it != null }) {
        "Preview signing cannot be enabled when production signing credentials are present."
    }
}

android {
    namespace = "com.infernalinsights.manareader"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.infernalinsights.manareader"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("production") {
            storeFile = signingValues["MANA_ANDROID_KEYSTORE"]?.let { rootProject.file(it) }
            keyAlias = signingValues["MANA_ANDROID_KEY_ALIAS"]
            storePassword = signingValues["MANA_ANDROID_STORE_PASSWORD"]
            keyPassword = signingValues["MANA_ANDROID_KEY_PASSWORD"]
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(
                if (previewSigning) "debug" else "production"
            )
        }
    }
}

val checkProductionSigning = tasks.register("checkProductionSigning") {
    doLast {
        if (!previewSigning) {
            val missing = signingVariables.filter { signingValues[it] == null }
            check(missing.isEmpty()) {
                "Android release requires signing variables: " + missing.joinToString()
            }
        }
    }
}

tasks.matching { it.name == "preReleaseBuild" || it.name == "validateSigningRelease" }
    .configureEach { dependsOn(checkProductionSigning) }

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
