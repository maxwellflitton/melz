package io.github.maxwellflitton.comb

import org.json.JSONArray
import org.json.JSONObject

/**
 * Converts maps, collections and arrays, at any depth, to what org.json writes.
 *
 * org.json can do this itself, but turns what it does not know into text or
 * drops it, and treats null differently from one Android version to another.
 */
internal fun toJson(value: Any?): Any = when (value) {
    null -> JSONObject.NULL
    is String, is Boolean, is Int, is Long, is JSONObject, is JSONArray, JSONObject.NULL -> value
    is Short, is Byte -> (value as Number).toLong()
    is Double, is Float -> {
        val number = (value as Number).toDouble()
        require(number.isFinite()) { "$number cannot be written as JSON" }
        number
    }
    is Map<*, *> -> JSONObject().also { json ->
        for ((key, member) in value) {
            require(key is String) { "a key of a JSON object must be a String, not $key" }
            json.put(key, toJson(member))
        }
    }
    is Iterable<*> -> JSONArray().also { json -> value.forEach { json.put(toJson(it)) } }
    is Array<*> -> toJson(value.asList())
    else -> throw IllegalArgumentException("a ${value.javaClass.name} cannot be written as JSON")
}

/**
 * A string can hold half of a surrogate pair, which UTF-8 cannot. The usual
 * conversion puts another character there, and a note would be saved with it.
 * This returns bytes that are not UTF-8, which the engine refuses.
 */
internal fun utf8(text: String): ByteArray = try {
    text.encodeToByteArray(throwOnInvalidSequence = true)
} catch (_: CharacterCodingException) {
    byteArrayOf(-1)
}
