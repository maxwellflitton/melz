plugins {
    // Compiles Kotlin too.
    id("com.android.library") version "9.5.3"
}

val cases = layout.projectDirectory.dir("../../core/tests/conformance/cases")

android {
    namespace = "io.github.maxwellflitton.comb"
    compileSdk = 36

    defaultConfig {
        // The native library uses thread-local storage, which came with API 29.
        minSdk = 29
        consumerProguardFiles("consumer-rules.pro")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // Zig has stripped them. Stripping them here would take the NDK.
    packaging.jniLibs.keepDebugSymbols += "**/*.so"

    // The same tests run on a desktop JVM and on a device.
    sourceSets {
        getByName("test").kotlin.directories += "src/sharedTest/kotlin"
        getByName("androidTest") {
            kotlin.directories += "src/sharedTest/kotlin"
            assets.directories += cases.asFile.path
        }
    }
}

kotlin {
    explicitApi()
}

// For tests only. The library itself depends on nothing but Kotlin's standard
// library, which the Android Gradle plugin adds.
dependencies {
    testImplementation("junit:junit:4.13.2")
    // On a desktop, Android's own org.json is a stub that throws.
    testImplementation("org.json:json:20260814")
    androidTestImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.7.0")
}

tasks.withType<Test>().configureEach {
    // Where test.sh puts the JNI library for this machine.
    val hostLibrary = layout.buildDirectory.dir("host/lib")
    inputs.dir(hostLibrary)
    inputs.dir(cases)
    systemProperty("java.library.path", hostLibrary.get().asFile.path)
    systemProperty("comb.cases", cases.asFile.path)
}
