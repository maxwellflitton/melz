plugins {
    // Compiles Kotlin too.
    id("com.android.application") version "9.5.3"
    // The Compose compiler. Its version is that of the Kotlin in the plugin above.
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.10"
}

android {
    namespace = "io.github.maxwellflitton.comb.notes"
    compileSdk = 36

    defaultConfig {
        // The oldest that Comb runs on.
        minSdk = 29
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
    }

    buildFeatures.compose = true

    // Zig has stripped them. Stripping them here would take the NDK.
    packaging.jniLibs.keepDebugSymbols += "**/*.so"
}

// Puts the sample notes from the repository into the app's assets.
abstract class CopySample : DefaultTask() {
    @get:InputDirectory
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val sample: DirectoryProperty

    @get:OutputDirectory
    abstract val assets: DirectoryProperty

    @get:Inject
    abstract val files: FileSystemOperations

    @TaskAction
    fun copy() {
        files.sync {
            from(sample)
            into(assets.dir("sample"))
        }
    }
}

val copySample = tasks.register<CopySample>("copySample") {
    sample = layout.projectDirectory.dir("../../../core/tests/fixtures/vaults/basic")
}

androidComponents.onVariants { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(copySample, CopySample::assets)
}

dependencies {
    // From scripts/wrappers/kotlin_android/build.sh.
    implementation(files("../../../dist/wrappers/kotlin_android/comb-0.0.0.aar"))

    // Jetpack Compose, which is not part of the Android SDK itself. This is the last
    // release that builds with SDK 36.
    implementation(platform("androidx.compose:compose-bom:2026.06.01"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.0")

    // The tests run on a desktop JVM, where Android's own org.json is a stub that
    // throws.
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20260814")
}

tasks.withType<Test>().configureEach {
    // The AAR has the engine for Android only. The README says how to build it for
    // this machine.
    val hostLibrary = layout.buildDirectory.dir("host/lib")
    inputs.dir(hostLibrary)
    systemProperty("java.library.path", hostLibrary.get().asFile.path)
}
