package io.github.maxwellflitton.comb

/** Opens stores of notes. */
public object Comb {
    /** The version of the library, such as `"0.1.0"`. */
    @JvmStatic
    public val version: String
        get() {
            Native.load()
            return Native.nativeVersion().decodeToString()
        }

    /** The version of the library's ABI. */
    @JvmStatic
    public val abiVersion: Int
        get() {
            Native.load()
            return Native.nativeAbiVersion()
        }

    /**
     * Opens a store from a config, such as
     * `mapOf("backend" to "disk", "root" to path, "read_only" to true)`.
     */
    @JvmStatic
    public fun open(config: Map<String, Any?>): Store = open(toJson(config).toString())

    /** Opens a store from a config that is already JSON text. */
    @JvmStatic
    public fun open(config: String): Store {
        Native.load()
        return Store(Native.nativeOpen(utf8(config)))
    }
}
