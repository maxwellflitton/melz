//go:build comb_system

package comb

// -tags comb_system: a libcomb that the system linker finds. CGO_LDFLAGS adds
// other places to look.

/*
#cgo LDFLAGS: -lcomb
#cgo linux CFLAGS: -D_GNU_SOURCE
#cgo linux LDFLAGS: -ldl

#ifndef _WIN32
#include <dlfcn.h>
#endif
#include "comb.h"

// The file that comb_abi_version was loaded from, or NULL if unknown.
static const char *comb_go_library_path(void) {
#ifndef _WIN32
    Dl_info info;
    if (dladdr((void *)comb_abi_version, &info) != 0) return info.dli_fname;
#endif
    return NULL;
}
*/
import "C"

// libraryPath says which libcomb this program uses, for error messages.
func libraryPath() string {
	if path := C.comb_go_library_path(); path != nil {
		return C.GoString(path)
	}
	return "the system libcomb"
}
