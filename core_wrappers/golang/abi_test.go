package comb

import (
	"strings"
	"testing"
)

func TestCheckABI(t *testing.T) {
	if err := checkABI(ABIVersion()); err != nil {
		t.Fatal(err)
	}
	err := checkABI(99)
	if err == nil {
		t.Fatal("ABI 99 accepted")
	}
	for _, part := range []string{"99", "written for 1", "libcomb"} {
		if !strings.Contains(err.Error(), part) {
			t.Errorf("%q lacks %q", err, part)
		}
	}
}
