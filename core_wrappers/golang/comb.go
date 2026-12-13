// Package comb is the Go wrapper of libcomb, an engine for linked markdown
// notes that speaks MCP.
//
// Open a store, pass it JSON-RPC 2.0 messages one at a time, read the JSON
// responses, close it. The tools and their arguments are defined by the
// library: ask [Store.ListTools].
//
// The package needs cgo. By default it links a static libcomb from the module's
// lib directory; the comb_system build tag links a system libcomb instead.
package comb

// #include "comb.h"
import "C"

import (
	"bytes"
	"encoding/json"
	"fmt"
	"sync"
	"unsafe"
)

// Store is an open store. It is safe for concurrent use; calls on one store run
// one at a time.
type Store struct {
	// Calls hold mu for reading and Close for writing, because comb_close must
	// not overlap another call. The library serialises the calls itself.
	mu     sync.RWMutex
	handle *C.comb_store // nil once closed
}

// Error is a failed call into libcomb. A mistake inside a message is not one:
// the response describes it.
type Error struct {
	Code    int    // a comb_code from comb.h
	Name    string // such as "COMB_ERR_INVALID_CONFIG"
	Message string // a sentence for people, possibly empty; do not parse it
}

func (e *Error) Error() string {
	if e.Message == "" {
		return "comb: " + e.Name
	}
	return "comb: " + e.Name + ": " + e.Message
}

// ErrClosed is returned by calls on a closed [Store].
var ErrClosed error = newError(C.COMB_ERR_INVALID_ARGUMENT, "the store is closed")

// RPCError is a JSON-RPC error response, as returned by [Store.ListTools] and
// [Store.CallTool].
type RPCError struct {
	Code    int             `json:"code"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data,omitempty"`
}

func (e *RPCError) Error() string {
	text := fmt.Sprintf("comb: JSON-RPC error %d: %s", e.Code, e.Message)
	if len(e.Data) > 0 {
		text += ": " + string(e.Data)
	}
	return text
}

func newError(code C.int, message string) *Error {
	return &Error{Code: int(code), Name: C.GoString(C.comb_strerror(code)), Message: message}
}

var abiCheck = sync.OnceValue(func() error {
	return checkABI(ABIVersion())
})

func checkABI(loaded uint32) error {
	if loaded == C.COMB_ABI_VERSION {
		return nil
	}
	return fmt.Errorf("comb: libcomb has ABI version %d, but this package was written for %d (library: %s)",
		loaded, uint32(C.COMB_ABI_VERSION), libraryPath())
}

// Version is the version of the loaded library.
func Version() string {
	return C.GoString(C.comb_version())
}

// ABIVersion is the ABI version of the loaded library.
func ABIVersion() uint32 {
	return uint32(C.comb_abi_version())
}

// Open opens a store from its config, for example:
//
//	comb.Open(map[string]any{"backend": "disk", "root": "/notes", "read_only": true})
//
// The fields are described with comb_open in comb.h.
func Open(config map[string]any) (*Store, error) {
	text, err := json.Marshal(config)
	if err != nil {
		return nil, newError(C.COMB_ERR_INVALID_CONFIG, err.Error())
	}
	return OpenJSON(string(text))
}

// OpenJSON is [Open] with the config as a JSON object.
func OpenJSON(config string) (*Store, error) {
	if err := abiCheck(); err != nil {
		return nil, err
	}
	text := []byte(config)
	var handle *C.comb_store
	code := C.comb_open(chars(text), C.size_t(len(text)), &handle)
	if code != C.COMB_OK {
		err := newError(code, lastError(handle))
		C.comb_close(handle) // the failed handle too; NULL is ignored
		return nil, err
	}
	return &Store{handle: handle}, nil
}

// Close closes the store, after any calls still running have returned. Closing
// it again does nothing. The error is always nil.
func (s *Store) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	C.comb_close(s.handle) // NULL is ignored
	s.handle = nil
	return nil
}

// Handle passes one JSON-RPC message to the store. ok is false when there is no
// response, because the message was a notification.
func (s *Store) Handle(request []byte) (reply []byte, ok bool, err error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.handle == nil {
		return nil, false, ErrClosed
	}

	var out *C.char
	var length C.size_t
	code := C.comb_handle(s.handle, chars(request), C.size_t(len(request)), &out, &length)
	if code != C.COMB_OK {
		return nil, false, newError(code, lastError(s.handle))
	}
	if length == 0 {
		return nil, false, nil
	}
	return take(out, length), true, nil
}

// ListTools returns the store's tools, each with its name, description and
// inputSchema.
func (s *Store) ListTools() ([]json.RawMessage, error) {
	result, err := s.request("tools/list", nil)
	if err != nil {
		return nil, err
	}
	var list struct {
		Tools []json.RawMessage `json:"tools"`
	}
	if err := json.Unmarshal(result, &list); err != nil {
		return nil, fmt.Errorf("comb: tools/list result: %w", err)
	}
	return list.Tools, nil
}

// CallTool calls a tool and returns the result object, with its content,
// structuredContent and isError. A tool that could not do its work is not an
// error here: the result has isError set and says why. An unknown tool is an
// [*RPCError]. nil arguments mean none.
func (s *Store) CallTool(name string, arguments map[string]any) (json.RawMessage, error) {
	if arguments == nil {
		arguments = map[string]any{}
	}
	return s.request("tools/call", map[string]any{"name": name, "arguments": arguments})
}

// request sends one request and returns the result of its response.
func (s *Store) request(method string, params any) (json.RawMessage, error) {
	message := map[string]any{"jsonrpc": "2.0", "id": 1, "method": method}
	if params != nil {
		message["params"] = params
	}
	text, err := json.Marshal(message)
	if err != nil {
		return nil, fmt.Errorf("comb: %s request: %w", method, err)
	}
	reply, _, err := s.Handle(text)
	if err != nil {
		return nil, err
	}
	var response struct {
		Result json.RawMessage `json:"result"`
		Error  *RPCError       `json:"error"`
	}
	if err := json.Unmarshal(reply, &response); err != nil {
		return nil, fmt.Errorf("comb: %s response: %w", method, err)
	}
	if response.Error != nil {
		return nil, response.Error
	}
	return response.Result, nil
}

// chars lends text to C for the length of one call. libcomb neither changes it
// nor keeps it, and accepts NULL when there is nothing to point to.
func chars(text []byte) *C.char {
	return (*C.char)(unsafe.Pointer(unsafe.SliceData(text)))
}

// take copies a buffer returned by libcomb into Go memory and frees it.
func take(buf *C.char, length C.size_t) []byte {
	defer C.comb_free(buf, length)
	return bytes.Clone(unsafe.Slice((*byte)(unsafe.Pointer(buf)), length))
}

// lastError is the store's explanation of its last failure, or "".
func lastError(handle *C.comb_store) string {
	var out *C.char
	var length C.size_t
	if C.comb_last_error(handle, &out, &length) != C.COMB_OK || length == 0 {
		return ""
	}
	return string(take(out, length))
}
