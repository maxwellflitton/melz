// FOR TESTS ONLY. Never use this to protect anything: it gives a token with any
// claims to anyone who asks.
//
// Stands in for an identity provider. It makes a key pair when it starts, keeps it
// in memory only, publishes the public half, and signs whatever it is asked to.
//
//   node idp.js [--port 9000]
//
//   GET  /jwks.json    the public keys
//   POST /token        a token; the body is a JSON object of claims that are added
//                      to the usual ones, or that remove one if they are null
//   POST /token?forge= the same, but wrong: "stranger" signs with a key that is not
//                      published, "encryption" with one published for another use,
//                      "tampered" changes the claims afterwards, "none" does not
//                      sign, "hs256" uses the public key as a shared secret, and
//                      "crit" needs an extension that nobody has
//   POST /rotate       replaces the key

import { createHmac, generateKeyPairSync, randomUUID, sign } from "node:crypto";
import { createServer } from "node:http";
import { parseArgs } from "node:util";

const { values: args } = parseArgs({ options: { port: { type: "string", default: "9000" } } });
const issuer = `http://127.0.0.1:${args.port}`;

const newKey = () => ({ kid: randomUUID(), ...generateKeyPairSync("rsa", { modulusLength: 2048 }) });
const stranger = newKey();
const encryption = newKey();
const elliptic = { kid: randomUUID(), ...generateKeyPairSync("ec", { namedCurve: "P-256" }) };
let current = newKey();

const publish = ({ kid, publicKey }, use, alg) => ({ ...publicKey.export({ format: "jwk" }), kid, use, alg });

// Real issuers publish keys of other kinds too, some of them newer than the program
// that reads them.
const jwks = () => ({
  keys: [
    { kty: "FUTURE", kid: randomUUID(), use: "sig", alg: "FUTURE-1", pub: "AAAA" },
    publish(elliptic, "sig", "ES256"),
    publish(encryption, "enc", "RSA-OAEP"),
    publish(current, "sig", "RS256"),
  ],
});

const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");

function mint(changes, forge) {
  const now = Math.floor(Date.now() / 1000);
  const claims = {
    iss: issuer,
    aud: "http://127.0.0.1:8080/mcp",
    sub: "test-user",
    client_id: "test-client",
    scope: "notes:read",
    iat: now,
    nbf: now,
    exp: now + 3600,
    jti: randomUUID(),
    ...changes,
  };
  for (const name in claims) if (claims[name] === null) delete claims[name];

  const key = forge === "encryption" ? encryption : current;
  const header = { alg: "RS256", typ: "at+jwt", kid: key.kid };
  if (forge === "none") header.alg = "none";
  if (forge === "hs256") header.alg = "HS256";
  if (forge === "crit") Object.assign(header, { crit: ["test"], test: true });

  const signed = `${encode(header)}.${encode(claims)}`;
  const rs256 = (privateKey) => sign("sha256", Buffer.from(signed), privateKey).toString("base64url");
  if (forge === "none") return `${signed}.`;
  if (forge === "hs256") {
    const secret = current.publicKey.export({ type: "spki", format: "pem" });
    return `${signed}.${createHmac("sha256", secret).update(signed).digest("base64url")}`;
  }
  if (forge === "stranger") return `${signed}.${rs256(stranger.privateKey)}`;
  if (forge === "tampered") {
    const more = encode({ ...claims, scope: "notes:read notes:write" });
    return `${encode(header)}.${more}.${rs256(key.privateKey)}`;
  }
  return `${signed}.${rs256(key.privateKey)}`;
}

const server = createServer(async (request, response) => {
  const url = new URL(request.url, issuer);
  const route = `${request.method} ${url.pathname}`;
  console.error(route);
  try {
    if (route === "GET /jwks.json") {
      response.setHeader("Content-Type", "application/json").end(JSON.stringify(jwks()));
    } else if (route === "POST /token") {
      const body = Buffer.concat(await request.toArray()).toString() || "{}";
      response.end(`${mint(JSON.parse(body), url.searchParams.get("forge"))}\n`);
    } else if (route === "POST /rotate") {
      current = newKey();
      response.end();
    } else {
      response.writeHead(404).end();
    }
  } catch (error) {
    response.writeHead(400).end(`${error.message}\n`);
  }
});
server.listen(Number(args.port), "127.0.0.1", () => console.error(`issuing test tokens on ${issuer}`));
