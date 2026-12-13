// An MCP server over HTTP that serves a folder of notes. No authentication.
package main

import (
	"flag"
	"fmt"
	"io"
	"log"
	"mime"
	"net"
	"net/http"

	comb "github.com/maxwellflitton/melz/core_wrappers/golang"
)

const maxMessage = 16 << 20 // the engine's own limit

func main() {
	// 1. Read the arguments. Unknown ones are refused, so that a misspelt
	//    --read-only cannot leave the notes writable.
	vault := flag.String("vault", "", "the folder of notes")
	readOnly := flag.Bool("read-only", false, "refuse changes")
	port := flag.Uint("port", 8080, "the port to listen on")
	flag.Parse()
	if *vault == "" || flag.NArg() > 0 {
		log.Fatal("usage: simple-mcp-http-server --vault <path> [--read-only] [--port <port>]")
	}

	// 2. Open the store. All requests share it.
	store, err := comb.Open(map[string]any{"backend": "disk", "root": *vault, "read_only": *readOnly})
	if err != nil {
		log.Fatal(err)
	}

	// 3. Each POST to /mcp is one JSON-RPC message. Other methods get a 405, which
	//    tells clients that there are no event streams.
	http.HandleFunc("POST /mcp", func(w http.ResponseWriter, r *http.Request) {
		// 4. Refuse web pages. Browsers send an Origin with every POST, and without
		//    this any page you visit could reach the server on your machine.
		if r.Header.Get("Origin") != "" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		if mediaType, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type")); mediaType != "application/json" {
			w.WriteHeader(http.StatusUnsupportedMediaType)
			return
		}
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxMessage))
		if err != nil {
			w.WriteHeader(http.StatusRequestEntityTooLarge)
			return
		}

		// 5. Answer with JSON, or with an empty 202 if it was a notification.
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

	// 6. Listen on this machine only, because anyone who can connect can use the notes.
	listener, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", *port))
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("listening on http://127.0.0.1:%d/mcp", *port)
	log.Fatal(http.Serve(listener, nil))
}
