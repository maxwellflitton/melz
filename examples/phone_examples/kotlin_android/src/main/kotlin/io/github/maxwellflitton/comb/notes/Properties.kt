package io.github.maxwellflitton.comb.notes

import java.math.BigDecimal
import org.json.JSONArray
import org.json.JSONObject

/**
 * Writes frontmatter, which Obsidian calls properties, back as YAML. `write_note`
 * replaces the whole file, but `get_note` returns the frontmatter as values and not
 * as it was written. So comments and layout are lost, and a nested map becomes text.
 *
 * The title comes first, then the rest by name, as in the iOS app.
 */
fun properties(fields: JSONObject): String {
    if (fields.length() == 0) return ""
    val names = fields.keys().asSequence().sortedWith(compareBy({ it != "title" }, { it }))
    return names.joinToString("", "---\n", "---\n") { "${quotedIfNeeded(it)}: ${yaml(fields.get(it))}\n" }
}

private fun yaml(value: Any): String = when (value) {
    is String -> quotedIfNeeded(value)
    is JSONArray -> (0 until value.length()).joinToString(", ", "[", "]") { yaml(value.get(it)) }
    // Without an exponent, which YAML reads as a number only in some forms.
    is Double -> BigDecimal(value.toString()).toPlainString()
    else -> value.toString() // a whole number, true, false or null
}

private val date = Regex("""\d{4}-\d\d-\d\d(T\d\d:\d\d:\d\d)?""")
private val words = Regex("""[A-Za-z][A-Za-z0-9_/-]*( [A-Za-z0-9_/-]+)*""")

/** What YAML would not read as text. */
private val reserved = setOf("true", "false", "yes", "no", "on", "off", "null", "y", "n")

/**
 * Plain words and dates stay as they are. The rest is quoted as in JSON, which YAML
 * reads the same way.
 */
private fun quotedIfNeeded(text: String): String = when {
    date.matches(text) -> text
    words.matches(text) && text.lowercase() !in reserved -> text
    else -> JSONObject.quote(text)
}
