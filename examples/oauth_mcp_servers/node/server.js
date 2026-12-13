// An MCP server over HTTP that serves a folder of notes to whoever has a valid
// OAuth access token. It checks tokens; it does not issue them.

import { createPublicKey, verify } from "node:crypto";
import { createServer } from "node:http";
import { open } from "libcomb";

// 1. Read the configuration from the environment.
const setting = (name) => {
  if (!process.env[name]) throw new Error(`set ${name}`);
  return process.env[name];
};
const vault = setting("VAULT_PATH");
const issuer = setting("OAUTH_ISSUER"); // exactly as in the tokens
const jwksUrl = setting("OAUTH_JWKS_URL"); // the issuer's public keys
const audience = setting("OAUTH_AUDIENCE"); // this server's URL, as clients know it
const port = Number(process.env.PORT || 8080);
const readOnly = process.env.READ_ONLY || "false";
if (!audience.endsWith("/mcp")) throw new Error("OAUTH_AUDIENCE must end in /mcp");
if (!["true", "false"].includes(readOnly)) throw new Error("READ_ONLY must be true or false");

const metadataPath = "/.well-known/oauth-protected-resource/mcp";
const metadataUrl = audience.slice(0, -"/mcp".length) + metadataPath;
const scopes = readOnly === "true" ? ["notes:read"] : ["notes:read", "notes:write"];
const leeway = 30; // seconds that the issuer's clock may differ from ours
const maxMessage = 16 * 1024 * 1024; // the engine's own limit

// 2. Open the same notes twice. The read-only store does not have the tools that
//    write, so which store a caller gets decides what they can do.
const reader = open({ backend: "disk", root: vault, read_only: true });
const writer = readOnly === "true" ? reader : open({ backend: "disk", root: vault });

// 3. Get the issuer's keys when they are first needed, and again every ten minutes
//    or when a token names a key we do not have, because issuers replace them. Not
//    more than once in ten seconds, as anyone can send a token that names a key.
let keys = Promise.resolve(new Map());
let fetched = -Infinity;

async function findKey(id) {
  const old = await keys;
  const age = performance.now() - fetched;
  if (age > 600_000 || (age > 10_000 && !old.has(id))) {
    fetched = performance.now();
    keys = fetchKeys().catch((error) => {
      console.error(`cannot get the keys: ${error.message}`);
      return old;
    });
  }
  return (await keys).get(id);
}

async function fetchKeys() {
  const response = await fetch(jwksUrl, { signal: AbortSignal.timeout(5000) });
  if (!response.ok) throw new Error(`status ${response.status}`);
  const { keys } = await response.json();
  return new Map(
    keys
      .filter((key) => key.kty === "RSA" && (key.use ?? "sig") === "sig")
      .map((key) => [key.kid, createPublicKey({ key, format: "jwk" })]),
  );
}

// 4. Check a token, and return the scopes it grants. Throws if it is not valid.
async function checkToken(token) {
  const [header, claims, signature, ...rest] = token.split(".");
  if (signature === undefined || rest.length > 0) throw new Error("not a JWT");
  const decode = (part) => JSON.parse(Buffer.from(part, "base64url"));

  // The algorithm is ours to choose, not the token's. A token could ask for "none".
  const { alg, kid, crit } = decode(header);
  if (alg !== "RS256" || crit !== undefined) throw new Error("not a plain RS256 token");
  const key = await findKey(kid);
  if (!key) throw new Error("unknown key");
  const signed = Buffer.from(`${header}.${claims}`);
  if (!verify("sha256", signed, key, Buffer.from(signature, "base64url"))) throw new Error("bad signature");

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
function challenge(response, status, error) {
  const parameters = [`resource_metadata="${metadataUrl}"`, `scope="${scopes.join(" ")}"`];
  if (error) parameters.unshift(`error="${error}"`);
  response.writeHead(status, { "WWW-Authenticate": `Bearer ${parameters.join(", ")}` }).end();
}

async function serve(request, response) {
  const [path] = request.url.split("?");
  const route = `${request.method} ${path}`;

  // 5. Say which issuer to get a token from. Anyone may read this.
  if (route === `GET ${metadataPath}`) {
    const metadata = {
      resource: audience,
      authorization_servers: [issuer],
      scopes_supported: scopes,
      bearer_methods_supported: ["header"],
    };
    return response.setHeader("Content-Type", "application/json").end(JSON.stringify(metadata));
  }

  // 6. Each POST to /mcp is one JSON-RPC message. Other methods get a 405, which
  //    tells clients that there are no event streams.
  if (path !== "/mcp") return response.writeHead(404).end();
  if (request.method !== "POST") return response.writeHead(405, { Allow: "POST" }).end();
  if (request.headers.origin) return response.writeHead(403).end(); // from a web page

  // 7. No message is read without a valid token. The scope picks the store.
  const [, token] = /^Bearer +(.+)$/i.exec(request.headers.authorization ?? "") ?? [];
  if (!token) return challenge(response, 401);
  let granted;
  try {
    granted = await checkToken(token);
  } catch (error) {
    console.error(`refused a token: ${error.message}`);
    return challenge(response, 401, "invalid_token");
  }
  const store = granted.includes("notes:write") ? writer : granted.includes("notes:read") ? reader : null;
  if (!store) return challenge(response, 403, "insufficient_scope");

  // 8. Pass the message to the engine, which knows nothing of all this. Answer with
  //    JSON, or with an empty 202 if it was a notification.
  const [type] = (request.headers["content-type"] ?? "").split(";");
  if (type.trim().toLowerCase() !== "application/json") return response.writeHead(415).end();
  const chunks = [];
  let size = 0; // read to the end even if too large, so that the client sees why
  for await (const chunk of request) {
    size += chunk.length;
    if (size <= maxMessage) chunks.push(chunk);
  }
  if (size > maxMessage) return response.writeHead(413).end();
  const answer = store.handle(Buffer.concat(chunks).toString());
  if (answer === null) return response.writeHead(202).end();
  response.setHeader("Content-Type", "application/json").end(answer);
}

// 9. Listen on this machine only. Others connect through a proxy that adds HTTPS,
//    without which tokens could be read on the way.
const server = createServer((request, response) => {
  serve(request, response).catch((error) => {
    console.error(error);
    if (response.headersSent) response.destroy();
    else response.writeHead(500).end();
  });
});
server.listen(port, "127.0.0.1", () => console.error(`listening on http://127.0.0.1:${port}/mcp`));
