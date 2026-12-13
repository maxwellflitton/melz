//go:build !comb_system

package comb

// The default: the static library inside the module, one per platform.
// scripts/wrappers/golang/build.sh puts them in lib/.
//
// iOS also satisfies "darwin" and Android "linux", hence the exclusions.

/*
#cgo darwin,!ios,amd64 LDFLAGS: ${SRCDIR}/lib/darwin_amd64/libcomb.a
#cgo darwin,!ios,arm64 LDFLAGS: ${SRCDIR}/lib/darwin_arm64/libcomb.a
#cgo linux,!android,amd64 LDFLAGS: ${SRCDIR}/lib/linux_amd64/libcomb.a
#cgo linux,!android,arm64 LDFLAGS: ${SRCDIR}/lib/linux_arm64/libcomb.a
#cgo windows,amd64 LDFLAGS: ${SRCDIR}/lib/windows_amd64/libcomb.a -lntdll -lkernel32
#cgo windows,arm64 LDFLAGS: ${SRCDIR}/lib/windows_arm64/libcomb.a -lntdll -lkernel32
*/
import "C"

import "runtime"

// libraryPath says which libcomb this program uses, for error messages.
func libraryPath() string {
	return "lib/" + runtime.GOOS + "_" + runtime.GOARCH + "/libcomb.a, linked into this program"
}
