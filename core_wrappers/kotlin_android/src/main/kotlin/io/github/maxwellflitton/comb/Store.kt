package io.github.maxwellflitton.comb

import org.json.JSONObject

/**
 * An open store of notes. Make one with [Comb.open], and close it when done:
 * nothing closes it for you.
 *
 * A store may be shared between threads. Calls on one store run one at a time,
 * and block until they finish.
 */
public class Store internal constructor(private var address: Long) : AutoCloseable {
    // Guards `address`, which is 0 once closed. Held during calls, because the
    // engine does not allow closing a store that is in use.
    private val lock = Any()

    /**
     * Handles one JSON-RPC message. Returns the response, or null if there is
     * none because the message was a notification.
     */
    public fun handle(request: String): String? {
        val bytes = utf8(request)
        val response = synchronized(lock) {
            if (address == 0L) throw CombException(1, "COMB_ERR_INVALID_ARGUMENT", "the store is closed")
            Native.nativeHandle(address, bytes)
        }
        return response?.decodeToString()
    }

    /** The tools, each with `name`, `description` and `inputSchema`. */
    public fun listTools(): List<JSONObject> {
        val tools = call("tools/list", emptyMap()).getJSONArray("tools")
        return List(tools.length()) { tools.getJSONObject(it) }
    }

    /**
     * Calls a tool and returns its result: `content`, `isError` and, on success,
     * `structuredContent`. A tool that fails does not throw.
     */
    @JvmOverloads
    public fun callTool(name: String, arguments: Map<String, Any?> = emptyMap()): JSONObject =
        call("tools/call", mapOf("name" to name, "arguments" to arguments))

    private fun call(method: String, params: Map<String, Any?>): JSONObject {
        val request = toJson(mapOf("jsonrpc" to "2.0", "id" to 1, "method" to method, "params" to params))
        val response = JSONObject(checkNotNull(handle(request.toString())))
        val error = response.optJSONObject("error") ?: return response.getJSONObject("result")
        val detail = if (error.has("data")) ": ${error.get("data")}" else ""
        throw CombException(error.getInt("code"), "JSONRPC_ERROR", error.getString("message") + detail)
    }

    /** Closes the store. Closing it again does nothing. Later calls throw. */
    override fun close() {
        synchronized(lock) {
            if (address != 0L) Native.nativeClose(address)
            address = 0
        }
    }
}
