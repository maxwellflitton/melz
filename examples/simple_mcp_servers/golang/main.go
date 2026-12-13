// An MCP server over stdin and stdout that serves a folder of notes.
package main

import (
	"bufio"
	"flag"
	"io"
	"log"
	"os"

	comb "github.com/maxwellflitton/melz/core_wrappers/golang"
)

func main() {
	// 1. Read the arguments. Unknown ones are refused, so that a misspelt
	//    --read-only cannot leave the notes writable.
	vault := flag.String("vault", "", "the folder of notes")
	readOnly := flag.Bool("read-only", false, "refuse changes")
	flag.Parse()
	if *vault == "" || flag.NArg() > 0 {
		log.Fatal("usage: simple-mcp-server --vault <path> [--read-only]")
	}

	// 2. Open the store.
	store, err := comb.Open(map[string]any{"backend": "disk", "root": *vault, "read_only": *readOnly})
	if err != nil {
		log.Fatal(err)
	}
	defer store.Close()

	// 3. Log to stderr. stdout carries only protocol messages.
	log.Printf("serving %s", *vault)

	// 4. Each line of stdin is one JSON-RPC message. bufio.Scanner would refuse
	//    long ones.
	in := bufio.NewReader(os.Stdin)
	for {
		line, readErr := in.ReadBytes('\n')
		if len(line) > 0 {
			response, ok, err := store.Handle(line)
			if err != nil {
				log.Fatal(err)
			}
			// 5. Answer with one line, unless it was a notification.
			if ok {
				if _, err := os.Stdout.Write(append(response, '\n')); err != nil {
					log.Fatal(err)
				}
			}
		}
		if readErr == io.EOF {
			return
		} else if readErr != nil {
			log.Fatal(readErr)
		}
	}
}
