# Kotlin (Android)

The Android library puts the engine inside your app. It is an AAR: a thin Kotlin
layer, and one native library for each processor type. It needs Android 10 (API
29) or later, runs on `arm64-v8a` and `x86_64`, and depends on nothing but
Kotlin's standard library.

## Install

There is no published release yet, so build the AAR from a checkout of the
repository. This needs a JDK, Gradle, the Android SDK and the pinned Zig version,
but not the NDK:

```sh
export ANDROID_HOME=/path/to/android/sdk
scripts/wrappers/kotlin_android/build.sh
```

Copy `dist/wrappers/kotlin_android/comb-0.0.0.aar` into your app's `libs`
directory and add it in the app's `build.gradle.kts`:

```kotlin
android {
    defaultConfig {
        minSdk = 29
    }
}

dependencies {
    implementation(files("libs/comb-0.0.0.aar"))
}
```

The AAR carries the R8 rules it needs, so a minified release build takes no extra
set-up. Build and copy it again after changing the core.

The native libraries work on devices with 16 KB memory pages, which Google Play
requires. There is no 32-bit build: on a 32-bit device, opening a store throws
`UnsatisfiedLinkError`.

## Open a store

```kotlin
import io.github.maxwellflitton.comb.Comb

Comb.open(mapOf("backend" to "disk", "root" to "/path/to/notes")).use { store ->
    println("${Comb.version} ${Comb.abiVersion}")
}
```

The config is a map or a JSON string, with the fields of the
[store config](../reference/c-api.md#store-config). Add `"read_only" to true` to
hide the tools that write.

`use` closes the store at the end of the block. If you keep a store in a field,
call `store.close()` when you are done with it, because nothing closes it for
you. Closing twice is fine.

### Where to keep the notes

Use a directory inside the app's own `filesDir`. The root has to exist before you
open it:

```kotlin
import android.content.Context
import io.github.maxwellflitton.comb.Comb
import io.github.maxwellflitton.comb.Store
import java.io.File

fun openNotes(context: Context): Store {
    val root = File(context.filesDir, "notes")
    root.mkdirs()
    return Comb.open(mapOf("backend" to "disk", "root" to root.path))
}
```

| Directory | Who can read it | Good for |
|---|---|---|
| `filesDir` | only your app | almost always |
| `getExternalFilesDir(null)` | your app, and a computer connected by USB | notes the user copies on and off |
| `cacheDir` | only your app, but Android may empty it | nothing you want to keep |

Neither of the first two needs a permission. Android deletes both when the app is
uninstalled. Its automatic backup covers both, but only up to 25 MB for the whole
app, so a large set of notes needs a backup of its own.

A folder the user picks with the system's file picker does not work. The picker
gives your app a `content://` address, and the engine needs a real path. Copy the
notes into `filesDir` instead.

### Threads

Calls block until they finish, so make them off the main thread. A store may be
shared between threads; calls on one store run one at a time. With coroutines,
which your app has to add itself:

```kotlin
import io.github.maxwellflitton.comb.Store
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

suspend fun readNote(store: Store, path: String): String? = withContext(Dispatchers.IO) {
    val result = store.callTool("get_note", mapOf("path" to path))
    result.optJSONObject("structuredContent")?.getString("body")
}
```

## List tools and call one

```kotlin
for (tool in store.listTools()) {
    println(tool.getString("name"))
}

val result = store.callTool("get_note", mapOf("path" to "projects/comb"))
println(result.getJSONArray("content").getJSONObject(0).getString("text"))
```

Results are `JSONObject`s from `org.json`, which is part of Android. `callTool`
returns the MCP tool result: `content`, `isError` and, on success,
`structuredContent`. A tool that fails, say because there is no such note, does
not throw: `isError` is true and the text says what to correct.

Both are a few lines over `handle`, which takes any one JSON-RPC message:

```kotlin
val response = store.handle("""{"jsonrpc":"2.0","id":1,"method":"tools/list"}""")
```

`response` is a `String?`, and null if the message was a notification.

## Wire it into a model's tool calling

This answers a question from the notes with Claude. It needs Anthropic's Java
SDK, which the library itself does not, and the `INTERNET` permission in your
app's manifest:

```kotlin
dependencies {
    implementation("com.anthropic:anthropic-java:3.16.0")
}
```

If your release build is minified, that SDK also needs this line in your
`proguard-rules.pro`:

```text
-dontwarn com.google.auto.value.AutoValue
```

Do not put an API key in an app you give to other people, because they can
extract it. Here the app sends its messages to a server of yours, which checks
who the user is, adds the key and passes them on to the Claude API. The notes
and the tool calls stay on the phone, apart from what the model reads.

```kotlin
import com.anthropic.client.AnthropicClient
import com.anthropic.client.okhttp.AnthropicOkHttpClient
import com.anthropic.core.jsonMapper
import com.anthropic.models.beta.AnthropicBeta
import com.anthropic.models.beta.messages.BetaContentBlockParam
import com.anthropic.models.beta.messages.BetaStopReason
import com.anthropic.models.beta.messages.BetaTool
import com.anthropic.models.beta.messages.BetaToolResultBlockParam
import com.anthropic.models.beta.messages.BetaToolUseBlock
import com.anthropic.models.beta.messages.MessageCreateParams
import io.github.maxwellflitton.comb.Store
import org.json.JSONObject

/** [server] is the address of your server, [session] what it knows the user by. */
fun connect(server: String, session: String): AnthropicClient =
    AnthropicOkHttpClient.builder().baseUrl(server).authToken(session).build()

/** MCP says inputSchema, the Messages API says input_schema. */
private fun toBetaTool(tool: JSONObject): BetaTool = BetaTool.builder()
    .name(tool.getString("name"))
    .description(tool.getString("description"))
    .inputSchema(
        jsonMapper().readValue(tool.getJSONObject("inputSchema").toString(), BetaTool.InputSchema::class.java)
    )
    .build()

/** Runs one tool call from the model and returns its tool_result. */
private fun runTool(store: Store, call: BetaToolUseBlock): BetaContentBlockParam {
    val result = BetaToolResultBlockParam.builder().toolUseId(call.id())
    try {
        @Suppress("UNCHECKED_CAST")
        val arguments = call._input().convert(Map::class.java) as Map<String, Any?>
        val output = store.callTool(call.name(), arguments)
        result.content(output.getJSONArray("content").getJSONObject(0).getString("text"))
        result.isError(output.getBoolean("isError"))
    } catch (error: RuntimeException) { // such as a tool that does not exist
        result.content(error.toString()).isError(true)
    }
    return BetaContentBlockParam.ofToolResult(result.build())
}

/** Blocks until the model has answered, so call it off the main thread. */
fun ask(client: AnthropicClient, store: Store, question: String): String {
    val request = MessageCreateParams.builder()
        .model("claude-opus-5-5")
        .maxTokens(16000)
        // If the model declines a request, retry it on another model.
        .addBeta(AnthropicBeta.SERVER_SIDE_FALLBACK_2026_07_01)
        .fallbacksDefault()
        .addUserMessage(question)
    store.listTools().forEach { request.addTool(toBetaTool(it)) }

    while (true) {
        val reply = client.beta().messages().create(request.build())
        when (val reason = reply.stopReason().orElse(null)) {
            BetaStopReason.END_TURN ->
                return reply.content().filter { it.isText() }.joinToString("") { it.asText().text() }
            BetaStopReason.TOOL_USE -> {
                // All the results of one turn go back in one message.
                request.addMessage(reply)
                val calls = reply.content().filter { it.isToolUse() }.map { it.asToolUse() }
                request.addUserMessageOfContentBlockParams(calls.map { runTool(store, it) })
            }
            else -> error("the model stopped early: $reason")
        }
    }
}
```

Open the store with `"read_only" to true` unless the model should be able to
change the notes.

## Use a system library instead of the bundled one

The Android library does not offer this, unlike most of the other wrappers.
Android has no place to install a library for other apps to use, so each app
carries its own copy. The engine is compiled into the AAR's native library, so
there is no path to set and `COMB_LIBRARY_PATH` is not read.

To use an engine you have changed, build the AAR again.

## Errors

A call that fails throws `CombException`, which is unchecked:

```kotlin
import io.github.maxwellflitton.comb.CombException

try {
    Comb.open(mapOf("backend" to "disk", "root" to "/no/such/folder"))
} catch (error: CombException) {
    println("${error.code} ${error.name}") // 4 COMB_ERR_ROOT_NOT_FOUND
    println(error.message) // root does not exist: /no/such/folder
}
```

`code` and `name` are the [return codes](../reference/c-api.md#return-codes) of
`comb.h`. Calling a closed store throws `COMB_ERR_INVALID_ARGUMENT`.

`listTools` and `callTool` also throw `CombException` when the reply is a JSON-RPC
error, such as for an unknown tool; `code` is then the JSON-RPC code and `name` is
`"JSONRPC_ERROR"`. `handle` returns such replies as they are. A map with something
in it that JSON does not have, such as a `Date`, throws
`IllegalArgumentException`.

The first use checks the library's ABI version. If the Kotlin code was written
for another one, it throws `COMB_ERR_OPEN_FAILED` with both versions and the file
the library is in.
