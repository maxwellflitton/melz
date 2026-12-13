package io.github.maxwellflitton.comb

import dalvik.system.BaseDexClassLoader

/** The `COMB_ABI_VERSION` of comb.h that this library was written against. */
private const val ABI_VERSION = 1

/**
 * The JNI library, written in Zig in `jni/`. It refers to the members by name.
 * Call [load] before any of them.
 */
internal object Native {
    private const val LIBRARY = "comb_jni"

    // If this throws, the next call tries again.
    private val loaded by lazy {
        System.loadLibrary(LIBRARY)
        checkAbi(nativeAbiVersion()) { libraryPath() }
    }

    /** Loads the library and checks its ABI, the first time. */
    fun load() = loaded

    @JvmStatic external fun nativeOpen(config: ByteArray): Long

    @JvmStatic external fun nativeHandle(store: Long, request: ByteArray): ByteArray?

    @JvmStatic external fun nativeClose(store: Long)

    @JvmStatic external fun nativeVersion(): ByteArray

    @JvmStatic external fun nativeAbiVersion(): Int

    /** The native methods call this to throw. */
    @JvmStatic
    fun fail(code: Int, name: ByteArray, message: ByteArray) {
        throw CombException(code, name.decodeToString(), message.decodeToString())
    }

    private fun libraryPath(): String =
        (Native::class.java.classLoader as? BaseDexClassLoader)?.findLibrary(LIBRARY)
            ?: System.mapLibraryName(LIBRARY)
}

internal fun checkAbi(found: Int, libraryPath: () -> String) {
    if (found == ABI_VERSION) return
    throw CombException(
        6,
        "COMB_ERR_OPEN_FAILED",
        "${libraryPath()} has ABI version $found, but this package needs ABI version $ABI_VERSION",
    )
}
