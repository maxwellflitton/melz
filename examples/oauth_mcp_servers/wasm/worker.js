// An MCP server that serves notes to whoever has a valid OAuth access token. It
// checks tokens; it does not issue them. Everything here is standard in browsers,
// edge runtimes, Node, Deno and Bun: a request goes in and a response comes out.

const metadataPath = "/.well-known/oauth-protected-resource/mcp";
const leeway = 30; // seconds that the issuer's clock may differ from ours
const maxMessage = 16 * 1024 * 1024; // the engine's own limit

// `comb` is the loaded engine, `notes` what to serve, and `env` the settings.
export function createWorker(comb, notes, env) {
  // 1. Read the configuration from the environment. READ_ONLY is checked to match
  //    the other languages, but changes nothing: see step 2.
  const setting = (name) => {
    if (!env[name]) throw new Error(`set ${name}`);
    return env[name];
  };
  const issuer = setting("OAUTH_ISSUER"); // exactly as in the tokens
  const jwksUrl = setting("OAUTH_JWKS_URL"); // the issuer's public keys
  const audience = setting("OAUTH_AUDIENCE"); // this server's URL, as clients know it
  if (!audience.endsWith("/mcp")) throw new Error("OAUTH_AUDIENCE must end in /mcp");
  if (!["true", "false"].includes(env.READ_ONLY || "false")) throw new Error("READ_ONLY must be true or false");
  const metadataUrl = audience.slice(0, -"/mcp".length) + metadataPath;

  // 2. Open the notes once, read-only. The engine holds copies of them in memory, so
  //    a change would be lost when the worker stops, after the model was told that it
  //    was saved. With notes:write, callers can still only read.
  const reader = comb.open({ backend: "memory", notes, read_only: true });
  const scopes = ["notes:read"];

  // 3. Get the issuer's keys when they are first needed, and again every ten minutes
  //    or when a token names a key we do not have, because issuers replace them. Not
  //    more than once in ten seconds, as anyone can send a token that names a key.
  //    Requests that arrive meanwhile do the same: edge runtimes do not let one
  //    request wait for what another is doing.
  let keys = new Map();
  let fetched = -Infinity;

  async function findKey(id) {
    const age = Date.now() - fetched;
    if (age > 600_000 || (age > 10_000 && !keys.has(id))) {
      try {
        keys = await fetchKeys();
      } catch (error) {
        console.error(`cannot get the keys: ${error.message}`);
      }
      fetched = Date.now();
    }
    return keys.get(id);
  }

  async function fetchKeys() {
    const response = await fetch(jwksUrl, { signal: AbortSignal.timeout(5000) });
    if (!response.ok) throw new Error(`status ${response.status}`);
    const { keys } = await response.json();
    const usable = keys.filter((key) => key.kty === "RSA" && (key.use ?? "sig") === "sig");
    return new Map(await Promise.all(usable.map(async (key) => [key.kid, await importKey(key)])));
  }

  // 4. Check a token, and return the scopes it grants. Throws if it is not valid.
  async function checkToken(token) {
    const [header, claims, signature, ...rest] = token.split(".");
    if (signature === undefined || rest.length > 0) throw new Error("not a JWT");
    const decode = (part) => JSON.parse(new TextDecoder().decode(fromBase64Url(part)));

    // The algorithm is ours to choose, not the token's. A token could ask for "none".
    const { alg, kid, crit } = decode(header);
    if (alg !== "RS256" || crit !== undefined) throw new Error("not a plain RS256 token");
    const key = await findKey(kid);
    if (!key) throw new Error("unknown key");
    const signed = new TextEncoder().encode(`${header}.${claims}`);
    const valid = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, fromBase64Url(signature), signed);
    if (!valid) throw new Error("bad signature");

    // Without the audience check, a token that the same issuer gave out for another
    // service would work here too.
    const { iss, aud, exp, nbf = 0, scope = "" } = decode(claims);
    const now = Date.now() / 1000;
    if (iss !== issuer) throw new Error("wrong issuer");
    if (![aud].flat().includes(audience)) throw new Error("wrong audience");
    if (!(now < exp + leeway)) throw new Error("expired");
    if (!(now >= nbf - leeway)) throw new Error("not valid yet");
    return scope.split(" ");
  }

  // Refuse, and tell the client where to find out how to get a token.
  function challenge(status, error) {
    const parameters = [`resource_metadata="${metadataUrl}"`, `scope="${scopes.join(" ")}"`];
    if (error) parameters.unshift(`error="${error}"`);
    return new Response(null, { status, headers: { "WWW-Authenticate": `Bearer ${parameters.join(", ")}` } });
  }

  async function serve(request) {
    const path = new URL(request.url).pathname;

    // 5. Say which issuer to get a token from. Anyone may read this.
    if (request.method === "GET" && path === metadataPath) {
      return Response.json({
        resource: audience,
        authorization_servers: [issuer],
        scopes_supported: scopes,
        bearer_methods_supported: ["header"],
      });
    }

    // 6. Each POST to /mcp is one JSON-RPC message. Other methods get a 405, which
    //    tells clients that there are no event streams.
    if (path !== "/mcp") return new Response(null, { status: 404 });
    if (request.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST" } });
    if (request.headers.has("Origin")) return new Response(null, { status: 403 }); // from a web page

    // 7. No message is read without a valid token. The scope picks the store.
    const [, token] = /^Bearer +(.+)$/i.exec(request.headers.get("Authorization") ?? "") ?? [];
    if (!token) return challenge(401);
    let granted;
    try {
      granted = await checkToken(token);
    } catch (error) {
      console.error(`refused a token: ${error.message}`);
      return challenge(401, "invalid_token");
    }
    const store = granted.includes("notes:write") || granted.includes("notes:read") ? reader : null;
    if (!store) return challenge(403, "insufficient_scope");

    // 8. Pass the message to the engine, which knows nothing of all this. Answer with
    //    JSON, or with an empty 202 if it was a notification.
    const [type] = (request.headers.get("Content-Type") ?? "").split(";");
    if (type.trim().toLowerCase() !== "application/json") return new Response(null, { status: 415 });
    const chunks = [];
    let size = 0; // read to the end even if too large, so that the client sees why
    for await (const chunk of request.body ?? []) {
      size += chunk.length;
      if (size <= maxMessage) chunks.push(chunk);
    }
    if (size > maxMessage) return new Response(null, { status: 413 });
    const answer = store.handle(await new Blob(chunks).text());
    if (answer === null) return new Response(null, { status: 202 });
    return new Response(answer, { headers: { "Content-Type": "application/json" } });
  }

  return { fetch: serve };
}

const importKey = (key) =>
  crypto.subtle.importKey("jwk", { kty: "RSA", n: key.n, e: key.e }, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, [
    "verify",
  ]);

const fromBase64Url = (text) =>
  Uint8Array.from(atob(text.replaceAll("-", "+").replaceAll("_", "/")), (character) => character.charCodeAt(0));
