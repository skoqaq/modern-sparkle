plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing comes from key.properties next to this module's parent
// (android/key.properties, git-ignored). Without it the release build falls
// back to the debug key so local packaging still works.
import java.util.Properties

val allowDebugReleaseSigning =
    (findProperty("allowDebugReleaseSigning")?.toString()?.toBoolean() == true) ||
    (System.getenv("CFW_ALLOW_DEBUG_RELEASE_SIGNING") == "1")

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

gradle.taskGraph.whenReady {
    val signingTaskPattern = Regex("^(assemble|bundle|package|sign).*Release", RegexOption.IGNORE_CASE)
    val hasReleaseTask = allTasks.any { task ->
        task.path.startsWith(":app:") && signingTaskPattern.containsMatchIn(task.name)
    }
    if (hasReleaseTask && !keystorePropertiesFile.exists() && !allowDebugReleaseSigning) {
        throw GradleException(
            "Missing android/key.properties for release signing. Provide key.properties or pass -PallowDebugReleaseSigning=true (or CFW_ALLOW_DEBUG_RELEASE_SIGNING=1) for unsigned/CI-resigned builds."
        )
    }
}

android {
    namespace = "com.clashmodern.clashmodern"
    compileSdk = 37
    ndkVersion = "30.0.16248370"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.clashmodern.clashmodern"
        minSdk = flutter.minSdkVersion
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    sourceSets {
        getByName("main") {
            jniLibs.srcDirs("src/main/jniLibs")
        }
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = rootProject.file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Release keystore when key.properties exists; fail closed unless explicitly opted in.
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else if (allowDebugReleaseSigning) {
                signingConfigs.getByName("debug")
            } else {
                null
            }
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

// Flutter 3.50.4 still writes the integration_test dev plugin into
// GeneratedPluginRegistrant.java for release builds, but the plugin is
// omitted from the release classpath, so compileReleaseJavaWithJavac fails.
// Strip that registration after Flutter generates the file and before javac.
fun stripIntegrationTestFromReleaseRegistrant() {
    val registrant = file("src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java")
    if (!registrant.exists()) {
        return
    }
    val original = registrant.readText()
    val stripped = original.replace(
        Regex(
            """(?s)\s*try \{\s*flutterEngine\.getPlugins\(\)\.add\(new dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin\(\)\);\s*\} catch \(Exception e\) \{\s*Log\.e\(TAG, "Error registering plugin integration_test, dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin", e\);\s*\}"""
        ),
        ""
    )
    if (stripped != original) {
        registrant.writeText(stripped)
    }
}

tasks.configureEach {
    if (name == "compileReleaseJavaWithJavac") {
        doFirst {
            stripIntegrationTestFromReleaseRegistrant()
        }
    }
}
