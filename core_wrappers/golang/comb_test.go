package comb_test

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	comb "github.com/maxwellflitton/melz/core_wrappers/golang"
)

const ping = `{"jsonrpc":"2.0","id":1,"method":"ping"}`

func openMemory(t *testing.T) *comb.Store {
	t.Helper()
	store, err := comb.Open(map[string]any{"backend": "memory", "notes": []any{}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	return store
}

type toolResult struct {
	Content    json.RawMessage `json:"content"`
	Structured map[string]any  `json:"structuredContent"`
	IsError    bool            `json:"isError"`
}

func callTool(t *testing.T, store *comb.Store, name string, arguments map[string]any) toolResult {
	t.Helper()
	raw, err := store.CallTool(name, arguments)
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	var result toolResult
	if err := json.Unmarshal(raw, &result); err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	return result
}

func TestVersions(t *testing.T) {
	if comb.Version() == "" {
		t.Error("empty version")
	}
	if got := comb.ABIVersion(); got != 1 {
		t.Errorf("ABI version %d", got)
	}
}

func TestOpenErrors(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "missing")
	for _, test := range []struct {
		name   string
		open   func() (*comb.Store, error)
		code   int
		symbol string
	}{
		{"not JSON", func() (*comb.Store, error) { return comb.OpenJSON("nope") },
			3, "COMB_ERR_INVALID_CONFIG"},
		{"empty", func() (*comb.Store, error) { return comb.OpenJSON("") },
			3, "COMB_ERR_INVALID_CONFIG"},
		{"nil config", func() (*comb.Store, error) { return comb.Open(nil) },
			3, "COMB_ERR_INVALID_CONFIG"},
		{"unknown field", func() (*comb.Store, error) {
			return comb.Open(map[string]any{"backend": "memory", "notes": []any{}, "readonly": true})
		}, 3, "COMB_ERR_INVALID_CONFIG"},
		{"not encodable", func() (*comb.Store, error) {
			return comb.Open(map[string]any{"backend": make(chan int)})
		}, 3, "COMB_ERR_INVALID_CONFIG"},
		{"missing root", func() (*comb.Store, error) {
			return comb.Open(map[string]any{"backend": "disk", "root": missing})
		}, 4, "COMB_ERR_ROOT_NOT_FOUND"},
	} {
		t.Run(test.name, func(t *testing.T) {
			store, err := test.open()
			if store != nil {
				t.Error("got a store")
			}
			var failure *comb.Error
			if !errors.As(err, &failure) {
				t.Fatalf("not a *comb.Error: %v", err)
			}
			if failure.Code != test.code || failure.Name != test.symbol {
				t.Errorf("got %d %s", failure.Code, failure.Name)
			}
			if failure.Message == "" || !strings.Contains(err.Error(), test.symbol) {
				t.Errorf("message %q, text %q", failure.Message, err)
			}
		})
	}
}

func TestHandle(t *testing.T) {
	store := openMemory(t)

	reply, ok, err := store.Handle([]byte(`{"jsonrpc":"2.0","method":"notifications/initialized"}`))
	if reply != nil || ok || err != nil {
		t.Errorf("notification: %q %v %v", reply, ok, err)
	}
	// Bad messages are answered, not failed.
	for _, request := range [][]byte{nil, {}, []byte("{"), {0xff, 0}} {
		reply, ok, err := store.Handle(request)
		if !ok || err != nil || !strings.Contains(string(reply), "-32700") {
			t.Errorf("%q: %q %v %v", request, reply, ok, err)
		}
	}
}

func TestClose(t *testing.T) {
	store := openMemory(t)
	for range 2 {
		if err := store.Close(); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := store.Handle([]byte(ping)); !errors.Is(err, comb.ErrClosed) {
		t.Errorf("Handle: %v", err)
	}
	if _, err := store.ListTools(); !errors.Is(err, comb.ErrClosed) {
		t.Errorf("ListTools: %v", err)
	}
	var failure *comb.Error
	if _, err := store.CallTool("browse", nil); !errors.As(err, &failure) {
		t.Errorf("CallTool: %v", err)
	}
}

func TestHelpers(t *testing.T) {
	store := openMemory(t)

	tools, err := store.ListTools()
	if err != nil {
		t.Fatal(err)
	}
	names := map[string]bool{}
	for _, raw := range tools {
		var tool struct{ Name string }
		if err := json.Unmarshal(raw, &tool); err != nil {
			t.Fatal(err)
		}
		names[tool.Name] = true
	}
	if !names["get_note"] || !names["write_note"] {
		t.Errorf("tools: %v", names)
	}

	if result := callTool(t, store, "browse", nil); result.IsError {
		t.Error("browse with no arguments failed")
	}
	if result := callTool(t, store, "get_note", map[string]any{"path": "absent"}); !result.IsError {
		t.Error("a missing note is not a tool error")
	}

	var failure *comb.RPCError
	if _, err := store.CallTool("no_such_tool", nil); !errors.As(err, &failure) || failure.Code != -32602 {
		t.Errorf("unknown tool: %v", err)
	}
}

// Run with -race.
func TestConcurrentUse(t *testing.T) {
	store := openMemory(t)
	var group sync.WaitGroup
	for worker := range 8 {
		group.Add(1)
		go func() {
			defer group.Done()
			for i := range 50 {
				path := fmt.Sprintf("w%d/n%d.md", worker, i)
				body := fmt.Sprintf("# %s\n", path)
				if _, err := store.CallTool("write_note", map[string]any{"path": path, "content": body}); err != nil {
					t.Error(err)
					return
				}
				reply, ok, err := store.Handle(fmt.Appendf(nil,
					`{"jsonrpc":"2.0","id":%q,"method":"tools/call","params":{"name":"get_note","arguments":{"path":%q}}}`,
					path, path))
				if err != nil || !ok || !strings.Contains(string(reply), path) {
					t.Errorf("%s: %q %v %v", path, reply, ok, err)
					return
				}
			}
		}()
	}
	group.Wait()
}

func TestCloseDuringCalls(t *testing.T) {
	store := openMemory(t)
	var started, group sync.WaitGroup
	for range 8 {
		started.Add(1)
		group.Add(1)
		go func() {
			defer group.Done()
			for i := 0; ; i++ {
				_, _, err := store.Handle([]byte(ping))
				if i == 0 {
					started.Done()
				}
				if err != nil {
					if !errors.Is(err, comb.ErrClosed) {
						t.Error(err)
					}
					return
				}
			}
		}()
	}
	started.Wait()
	store.Close()
	group.Wait()
}

func TestDisk(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "first.md"), []byte("# First\n\nSee [[second]].\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	store, err := comb.Open(map[string]any{"backend": "disk", "root": root})
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()

	written := callTool(t, store, "write_note", map[string]any{"path": "sub/second.md", "content": "# Second ✓\n"})
	if written.IsError {
		t.Fatalf("write: %s", written.Content)
	}
	onDisk, err := os.ReadFile(filepath.Join(root, "sub", "second.md"))
	if err != nil || string(onDisk) != "# Second ✓\n" {
		t.Fatalf("on disk: %q %v", onDisk, err)
	}
	read := callTool(t, store, "get_note", map[string]any{"path": "first"})
	if read.IsError || read.Structured["path"] != "first.md" {
		t.Fatalf("read: %v", read.Structured)
	}

	// A read-only store on the same folder has no write tools.
	readOnly, err := comb.Open(map[string]any{"backend": "disk", "root": root, "read_only": true})
	if err != nil {
		t.Fatal(err)
	}
	defer readOnly.Close()
	var failure *comb.RPCError
	if _, err := readOnly.CallTool("delete_note", map[string]any{"path": "first"}); !errors.As(err, &failure) {
		t.Errorf("delete on a read-only store: %v", err)
	}
}
