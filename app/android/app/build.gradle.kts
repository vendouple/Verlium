import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.verlium.verlium"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.verlium.verlium"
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

    // Release APKs must always be signed with the same key, or Android refuses to install a new one
    // over the old ("app not installed" / signature conflict). The key comes from, in order:
    //   1. env vars (CI): ANDROID_KEYSTORE_PATH, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS,
    //      ANDROID_KEY_PASSWORD (defaults to the store password)
    //   2. app/android/key.properties (local): storeFile, storePassword, keyAlias, keyPassword
    // Neither present: release builds use the debug key, which differs per machine, so such an APK
    // can't update an installed release. Both key.properties and keystores are git-ignored.
    val keyProps = Properties()
    val keyPropsFile = rootProject.file("key.properties")
    if (keyPropsFile.exists()) keyPropsFile.inputStream().use { stream -> keyProps.load(stream) }
    // Trimmed: secrets set through a pipe can end in a stray CR/LF.
    fun signing(env: String, prop: String): String? =
        System.getenv(env)?.trim()?.takeIf { it.isNotEmpty() } ?: keyProps.getProperty(prop)?.trim()?.takeIf { it.isNotEmpty() }

    val storePath = signing("ANDROID_KEYSTORE_PATH", "storeFile")
    val storePass = signing("ANDROID_KEYSTORE_PASSWORD", "storePassword")
    signingConfigs {
        if (storePath != null && storePass != null) {
            create("release") {
                // Relative paths in key.properties resolve against app/android/.
                storeFile = rootProject.file(storePath)
                storePassword = storePass
                keyAlias = signing("ANDROID_KEY_ALIAS", "keyAlias") ?: "verlium"
                keyPassword = signing("ANDROID_KEY_PASSWORD", "keyPassword") ?: storePass
            }
        }
    }

    // 2.0.0, smaller APK: keep native libraries (media_kit's libmpv is most of the app) compressed in the APK
    // instead of stored uncompressed. The download roughly halves; Android unpacks them once at install.
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    buildTypes {
        release {
            // R8: shrink, optimise and drop unused Java/Kotlin code and resources from the plugins.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            val release = signingConfigs.findByName("release")
            if (release == null) {
                logger.warn(
                    "WARNING: no release keystore (env ANDROID_KEYSTORE_* or android/key.properties); " +
                        "signing the release APK with the DEBUG key. It will not install over a released build."
                )
            }
            signingConfig = release ?: signingConfigs.getByName("debug")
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
