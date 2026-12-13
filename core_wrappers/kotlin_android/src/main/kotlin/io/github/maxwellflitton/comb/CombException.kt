package io.github.maxwellflitton.comb

/**
 * A call that failed.
 *
 * [code] and [name] are a return code of comb.h, such as 3 and
 * `"COMB_ERR_INVALID_CONFIG"`. [Store.listTools] and [Store.callTool] also throw
 * this for a JSON-RPC error response, with its code, which is negative, and the
 * name `"JSONRPC_ERROR"`.
 *
 * The message is for people. Its text may change in any release.
 */
public class CombException internal constructor(
    public val code: Int,
    public val name: String,
    override val message: String,
) : RuntimeException(message) {
    override fun toString(): String = "CombException: $name: $message"
}
