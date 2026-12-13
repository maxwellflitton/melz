// An MCP server over HTTP that serves a folder of notes to whoever has a valid
// OAuth access token. It checks tokens; it does not issue them.
package main

import (
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math/big"
	"mime"
	"net"
	"net/http"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	comb "github.com/maxwellflitton/melz/core_wrappers/golang"
)

const (
	metadataPath = "/.well-known/oauth-protected-resource/mcp"
	leeway       = 30       // seconds that the issuer's clock may differ from ours
	maxMessage   = 16 << 20 // the engine's own limit
)

var (
	issuer, jwksURL, audience, metadataURL string
	scopes                                 = []string{"notes:read", "notes:write"}
)

func setting(name string) string {
	value := os.Getenv(name)
	if value == "" {
		log.Fatalf("set %s", name)
	}
	return value
}

func main() {
	// 1. Read the configuration from the environment.
	vault := setting("VAULT_PATH")
	issuer = setting("OAUTH_ISSUER")     // exactly as in the tokens
	jwksURL = setting("OAUTH_JWKS_URL")  // the issuer's public keys
	audience = setting("OAUTH_AUDIENCE") // this server's URL, as clients know it
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	base, ok := strings.CutSuffix(audience, "/mcp")
	if !ok {
		log.Fatal("OAUTH_AUDIENCE must end in /mcp")
	}
	metadataURL = base + metadataPath
	readOnly := os.Getenv("READ_ONLY")
	if !slices.Contains([]string{"", "true", "false"}, readOnly) {
		log.Fatal("READ_ONLY must be true or false")
	}

	// 2. Open the same notes twice. The read-only store does not have the tools that
	//    write, so which store a caller gets decides what they can do.
	reader, err := comb.Open(map[string]any{"backend": "disk", "root": vault, "read_only": true})
	if err != nil {
		log.Fatal(err)
	}
	writer := reader
	if readOnly == "true" {
		scopes = []string{"notes:read"}
	} else if writer, err = comb.Open(map[string]any{"backend": "disk", "root": vault}); err != nil {
		log.Fatal(err)
	}

	// 5. Say which issuer to get a token from. Anyone may read this.
	http.HandleFunc("GET "+metadataPath, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"resource":                 audience,
			"authorization_servers":    []string{issuer},
			"scopes_supported":         scopes,
			"bearer_methods_supported": []string{"header"},
		})
	})

	// 6. Each POST to /mcp is one JSON-RPC message. Other methods get a 405, which
	//    tells clients that there are no event streams.
	http.HandleFunc("POST /mcp", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Origin") != "" { // from a web page
			w.WriteHeader(http.StatusForbidden)
			return
		}

		// 7. No message is read without a valid token. The scope picks the store.
		scheme, token, _ := strings.Cut(r.Header.Get("Authorization"), " ")
		if !strings.EqualFold(scheme, "Bearer") {
			challenge(w, http.StatusUnauthorized, "")
			return
		}
		granted, err := checkToken(strings.TrimSpace(token))
		if err != nil {
			log.Printf("refused a token: %v", err)
			challenge(w, http.StatusUnauthorized, "invalid_token")
			return
		}
		var store *comb.Store
		if slices.Contains(granted, "notes:write") {
			store = writer
		} else if slices.Contains(granted, "notes:read") {
			store = reader
		} else {
			challenge(w, http.StatusForbidden, "insufficient_scope")
			return
		}

		// 8. Pass the message to the engine, which knows nothing of all this. Answer
		//    with JSON, or with an empty 202 if it was a notification.
		if mediaType, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type")); mediaType != "application/json" {
			w.WriteHeader(http.StatusUnsupportedMediaType)
			return
		}
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxMessage))
		if err != nil {
			w.WriteHeader(http.StatusRequestEntityTooLarge)
			return
		}
		answer, ok, err := store.Handle(body)
		if err != nil {
			log.Print(err)
			w.WriteHeader(http.StatusInternalServerError)
		} else if !ok {
			w.WriteHeader(http.StatusAccepted)
		} else {
			w.Header().Set("Content-Type", "application/json")
			w.Write(answer)
		}
	})

	// 9. Listen on this machine only. Others connect through a proxy that adds HTTPS,
	//    without which tokens could be read on the way.
	listener, err := net.Listen("tcp", "127.0.0.1:"+port)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("listening on http://127.0.0.1:%s/mcp", port)
	server := &http.Server{ReadTimeout: time.Minute}
	log.Fatal(server.Serve(listener))
}

// Refuse, and tell the client where to find out how to get a token.
func challenge(w http.ResponseWriter, status int, code string) {
	header := fmt.Sprintf(`resource_metadata="%s", scope="%s"`, metadataURL, strings.Join(scopes, " "))
	if code != "" {
		header = fmt.Sprintf(`error="%s", %s`, code, header)
	}
	w.Header().Set("WWW-Authenticate", "Bearer "+header)
	w.WriteHeader(status)
}

// 3. Get the issuer's keys when they are first needed, and again every ten minutes
// or when a token names a key we do not have, because issuers replace them. Not
// more than once in ten seconds, as anyone can send a token that names a key.
var (
	keysMutex sync.Mutex
	keys      map[string]*rsa.PublicKey
	fetched   time.Time
)

func findKey(id string) *rsa.PublicKey {
	keysMutex.Lock()
	defer keysMutex.Unlock()
	age := time.Since(fetched)
	if age > 10*time.Minute || (age > 10*time.Second && keys[id] == nil) {
		if fresh, err := fetchKeys(); err != nil {
			log.Printf("cannot get the keys: %v", err)
		} else {
			keys = fresh
		}
		fetched = time.Now()
	}
	return keys[id]
}

func fetchKeys() (map[string]*rsa.PublicKey, error) {
	client := http.Client{Timeout: 5 * time.Second}
	response, err := client.Get(jwksURL)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, errors.New(response.Status)
	}
	var set struct {
		Keys []struct{ Kty, Use, Kid, N, E string }
	}
	if err := json.NewDecoder(response.Body).Decode(&set); err != nil {
		return nil, err
	}
	fresh := map[string]*rsa.PublicKey{}
	for _, key := range set.Keys {
		if key.Kty != "RSA" || (key.Use != "" && key.Use != "sig") {
			continue
		}
		n, err := base64.RawURLEncoding.DecodeString(key.N)
		if err != nil {
			return nil, err
		}
		e, err := base64.RawURLEncoding.DecodeString(key.E)
		if err != nil {
			return nil, err
		}
		fresh[key.Kid] = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: int(new(big.Int).SetBytes(e).Int64())}
	}
	return fresh, nil
}

// 4. Check a token, and return the scopes it grants. Fails if it is not valid.
func checkToken(token string) ([]string, error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return nil, errors.New("not a JWT")
	}

	// The algorithm is ours to choose, not the token's. A token could ask for "none".
	header, err := decode(parts[0])
	if err != nil {
		return nil, err
	}
	if header["alg"] != "RS256" || header["crit"] != nil {
		return nil, errors.New("not a plain RS256 token")
	}
	id, _ := header["kid"].(string)
	key := findKey(id)
	if key == nil {
		return nil, errors.New("unknown key")
	}
	signature, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return nil, err
	}
	hash := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if rsa.VerifyPKCS1v15(key, crypto.SHA256, hash[:], signature) != nil {
		return nil, errors.New("bad signature")
	}

	// Without the audience check, a token that the same issuer gave out for another
	// service would work here too.
	claims, err := decode(parts[1])
	if err != nil {
		return nil, err
	}
	audiences, isList := claims["aud"].([]any)
	if !isList {
		audiences = []any{claims["aud"]}
	}
	expires, _ := claims["exp"].(float64)
	notBefore, _ := claims["nbf"].(float64)
	scope, _ := claims["scope"].(string)
	now := float64(time.Now().Unix())
	switch {
	case claims["iss"] != issuer:
		return nil, errors.New("wrong issuer")
	case !slices.Contains(audiences, any(audience)):
		return nil, errors.New("wrong audience")
	case now >= expires+leeway:
		return nil, errors.New("expired")
	case now < notBefore-leeway:
		return nil, errors.New("not valid yet")
	}
	return strings.Split(scope, " "), nil
}

func decode(part string) (value map[string]any, err error) {
	bytes, err := base64.RawURLEncoding.DecodeString(part)
	if err != nil {
		return nil, err
	}
	return value, json.Unmarshal(bytes, &value)
}
