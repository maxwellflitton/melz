package comb_test

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	comb "github.com/maxwellflitton/melz/core_wrappers/golang"
)

// The shared suite, described in the book under Reference, Conformance Suite.
const casesDir = "../../core/tests/conformance/cases"

func TestConformance(t *testing.T) {
	paths, err := filepath.Glob(filepath.Join(casesDir, "*.json"))
	if err != nil {
		t.Fatal(err)
	}
	if len(paths) == 0 {
		t.Fatalf("no cases found in %s", casesDir)
	}
	for _, path := range paths {
		t.Run(filepath.Base(path), func(t *testing.T) { runCase(t, path) })
	}
}

func runCase(t *testing.T, path string) {
	text, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	text = bytes.ReplaceAll(text, []byte("{{comb_version}}"), []byte(comb.Version()))

	// The config and requests stay as written.
	var testCase struct {
		Config json.RawMessage `json:"config"`
		Steps  []struct {
			Request  json.RawMessage `json:"request"`
			Response json.RawMessage `json:"response"`
		} `json:"steps"`
	}
	if err := json.Unmarshal(text, &testCase); err != nil {
		t.Fatal(err)
	}
	if len(testCase.Steps) == 0 {
		t.Fatal("no steps")
	}

	store, err := comb.OpenJSON(string(testCase.Config))
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()

	for number, step := range testCase.Steps {
		reply, ok, err := store.Handle(step.Request)
		if err != nil {
			t.Fatalf("step %d: %v", number+1, err)
		}
		var got any
		if ok {
			got = decode(t, reply)
			foldStructured(t, got)
		} else if reply != nil {
			t.Fatalf("step %d: a reply with ok false", number+1)
		}
		// A null expected response decodes to nil, as no reply does. The
		// decoder is never given an empty one: a missing "response" fails.
		if want := decode(t, step.Response); !matches(want, got) {
			t.Fatalf("step %d:\nwant %.2000s\ngot  %.2000s", number+1, step.Response, reply)
		}
	}
}

// decode parses one JSON value, keeping numbers exactly as written.
func decode(t *testing.T, text []byte) any {
	t.Helper()
	decoder := json.NewDecoder(bytes.NewReader(text))
	decoder.UseNumber()
	var value any
	if err := decoder.Decode(&value); err != nil {
		t.Fatalf("bad JSON: %v: %.200s", err, text)
	}
	if _, err := decoder.Token(); err != io.EOF {
		t.Fatalf("text after the JSON value: %.200s", text)
	}
	return value
}

// foldStructured replaces content[0].text with "{{structured}}" when it is the
// same JSON as structuredContent.
func foldStructured(t *testing.T, response any) {
	t.Helper()
	object, _ := response.(map[string]any)
	result, _ := object["result"].(map[string]any)
	structured, ok := result["structuredContent"]
	if !ok {
		return
	}
	content, _ := result["content"].([]any)
	if len(content) == 0 {
		return
	}
	block, _ := content[0].(map[string]any)
	text, _ := block["text"].(string)
	if strings.HasPrefix(text, "{") && reflect.DeepEqual(decode(t, []byte(text)), structured) {
		block["text"] = "{{structured}}"
	}
}

func matches(want, got any) bool {
	if want == "{{since}}" {
		_, ok := got.(string)
		return ok
	}
	switch want := want.(type) {
	case map[string]any:
		got, ok := got.(map[string]any)
		if !ok || len(want) != len(got) {
			return false
		}
		for key, value := range want {
			other, ok := got[key]
			if !ok || !matches(value, other) {
				return false
			}
		}
		return true
	case []any:
		got, ok := got.([]any)
		if !ok || len(want) != len(got) {
			return false
		}
		for i := range want {
			if !matches(want[i], got[i]) {
				return false
			}
		}
		return true
	default:
		// nil, bool, string and json.Number, compared by type and value.
		return want == got
	}
}
