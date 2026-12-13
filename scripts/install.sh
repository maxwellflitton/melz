#!/usr/bin/env bash
# Install libcomb, comb.h, comb.pc and comb-stdio into a prefix.
#
#   scripts/install.sh [options] [SOURCE]
#   scripts/install.sh [--prefix DIR] --uninstall
#
# SOURCE is one of
#   nothing, or dist/           this checkout's native build
#   a directory                 one with lib/ and include/, such as dist/core/<target>
#   a .tar.gz or .zip           a release archive
#   an https:// URL             a release archive to download and verify
#
# Options
#   --prefix DIR    where to install (default /usr/local)
#   --force         replace another version, or files this script did not install
#   --sha256 HEX    the checksum a download must have; without it, the
#                   SHA256SUMS file beside the URL is used
#   --uninstall     remove exactly what was installed into the prefix
#
# The network is used only when SOURCE is a URL.
set -euo pipefail

fail() { echo "error: $*" >&2; exit 1; }
help() { sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; }
usage() { help >&2; exit 2; }

prefix=/usr/local
force=false
uninstall=false
sha256=""
source_arg=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --prefix)    [[ $# -ge 2 ]] || usage; prefix="$2"; shift 2 ;;
    --prefix=*)  prefix="${1#*=}"; shift ;;
    --sha256)    [[ $# -ge 2 ]] || usage; sha256="$2"; shift 2 ;;
    --force)     force=true; shift ;;
    --uninstall) uninstall=true; shift ;;
    -h|--help)   help; exit 0 ;;
    -*)          usage ;;
    *)           [[ -z "$source_arg" ]] || usage; source_arg="$1"; shift ;;
  esac
done

[[ -n "$prefix" ]] || fail "--prefix is empty"
[[ "$prefix" == /* ]] || prefix="$PWD/$prefix"
prefix="${prefix%/}"
manifest="$prefix/share/comb/manifest"

# The value of the first line "<key> <value>" of the manifest.
manifest_values() { [[ -f "$manifest" ]] && sed -n "s/^$1 //p" "$manifest" || true; }

# A manifest is only trusted to name things inside the prefix.
check_relative() {
  case "/$1/" in
    //*|*/../*) fail "$manifest names '$1', which is outside the prefix" ;;
  esac
}

run_ldconfig() {
  if [[ "$(uname -s)" == Linux && "$(id -u)" == 0 ]] && command -v ldconfig >/dev/null; then
    ldconfig && echo "ran ldconfig"
  fi
}

# Removes the directories listed on stdin, deepest first, if they are empty.
remove_empty_directories() {
  local directory
  sort -r | while IFS= read -r directory; do
    [[ -n "$directory" ]] || continue
    check_relative "$directory"
    if rmdir "$prefix/$directory" 2>/dev/null; then echo "removed $prefix/$directory/"; fi
  done
}

if $uninstall; then
  [[ -z "$source_arg" ]] || usage
  [[ -f "$manifest" ]] || fail "nothing to uninstall: $manifest does not exist"
  [[ -w "$prefix/share/comb" ]] || fail "cannot write to $prefix; run again with sudo"
  version="$(manifest_values version)"
  directories="$(manifest_values dir)"
  manifest_values file | while IFS= read -r file; do
    check_relative "$file"
    if [[ -e "$prefix/$file" || -L "$prefix/$file" ]]; then
      rm -f "$prefix/$file"
      echo "removed $prefix/$file"
    fi
  done
  rm -f "$manifest"
  printf '%s\n' "$directories" | remove_empty_directories
  run_ldconfig
  echo "uninstalled libcomb $version from $prefix"
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

sha256_of() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# Downloads an archive, checks it, and leaves its path in $archive.
download() {
  local url="$1" name expected actual
  name="${url##*/}"
  case "$name" in
    *.tar.gz|*.zip) ;;
    *) fail "$url does not end in the name of a .tar.gz or .zip" ;;
  esac
  command -v curl >/dev/null || fail "curl is needed to download"
  archive="$work/$name"
  curl -fsSL -o "$archive" "$url" || fail "cannot download $url"
  expected="$sha256"
  if [[ -z "$expected" ]]; then
    curl -fsSL -o "$work/SHA256SUMS" "${url%/*}/SHA256SUMS" ||
      fail "cannot download ${url%/*}/SHA256SUMS; give the checksum with --sha256"
    expected="$(awk -v name="$name" '$2 == name || $2 == "*" name { print $1; exit }' "$work/SHA256SUMS")"
    [[ -n "$expected" ]] || fail "SHA256SUMS does not list $name"
  fi
  actual="$(sha256_of "$archive")"
  [[ "$actual" == "$(printf '%s' "$expected" | tr 'A-F' 'a-f')" ]] ||
    fail "checksum mismatch for $name: expected $expected, got $actual"
  echo "downloaded $url (sha256 verified)"
}

extract() {
  mkdir "$work/tree"
  case "$1" in
    *.tar.gz) tar -xzf "$1" -C "$work/tree" ;;
    *.zip)
      command -v unzip >/dev/null || fail "unzip is needed for $1"
      unzip -q "$1" -d "$work/tree" ;;
    *) fail "$1 is not a .tar.gz, a .zip or a directory" ;;
  esac
}

# Work out where the files come from: $tree, and $bin_tree for comb-stdio.
if [[ "$source_arg" == *://* ]]; then
  download "$source_arg"
  extract "$archive"
  tree="$work/tree"
  bin_tree="$tree"
else
  [[ -z "$sha256" ]] || fail "--sha256 is only for downloads"
  source_arg="${source_arg:-$(cd "$(dirname "$0")/.." && pwd)/dist}"
  if [[ -f "$source_arg" ]]; then
    extract "$source_arg"
    tree="$work/tree"
    bin_tree="$tree"
  elif [[ -d "$source_arg/core/native" ]]; then
    tree="$source_arg/core/native"
    bin_tree="$source_arg/interfaces/native"
  elif [[ -d "$source_arg/lib" && -d "$source_arg/include" ]]; then
    tree="$(cd "$source_arg" && pwd)"
    bin_tree="$tree"
    # dist/core/<target> has its executables in dist/interfaces/<target>.
    sibling="${tree%/core/*}/interfaces/${tree##*/}"
    if [[ ! -d "$tree/bin" || "$tree" == */core/* ]] && [[ -d "$sibling/bin" ]]; then
      bin_tree="$sibling"
    fi
  else
    fail "$source_arg has nothing to install; run scripts/build_core.sh, or name an archive"
  fi
fi

pc="$tree/lib/pkgconfig/comb.pc"
[[ -f "$pc" && -f "$tree/include/comb.h" ]] || fail "$tree is not a build of libcomb"
version="$(sed -n 's/^Version: //p' "$pc")"
[[ -n "$version" ]] || fail "$pc has no version"

# The files to install, one "<path in the prefix>|<source>" per line.
plan="$work/plan"
: > "$plan"
add() { # directory, path in it
  if [[ -f "$1/$2" && ! -L "$1/$2" ]]; then printf '%s|%s\n' "$2" "$1/$2" >> "$plan"; fi
}
for name in include/comb.h lib/libcomb.a lib/libcomb.so lib/libcomb.dylib lib/comb.lib \
  lib/comb_static.lib lib/pkgconfig/comb.pc; do
  add "$tree" "$name"
done
add "$tree" bin/comb.dll
add "$bin_tree" bin/comb-stdio
add "$bin_tree" bin/comb-stdio.exe
if ! grep -q '^bin/comb-stdio' "$plan"; then
  echo "note: comb-stdio is not built, so it is not installed (scripts/build_interfaces.sh)"
fi

# Refuse before changing anything.
installed="$(manifest_values version)"
installed_pc="$prefix/lib/pkgconfig/comb.pc"
if [[ -z "$installed" && -f "$installed_pc" ]]; then
  installed="$(sed -n 's/^Version: //p' "$installed_pc")"
fi
if ! $force; then
  if [[ -n "$installed" && "$installed" != "$version" ]]; then
    fail "$prefix has libcomb $installed and this is $version; use --force to replace it"
  fi
  while IFS='|' read -r file _; do
    if [[ -e "$prefix/$file" || -L "$prefix/$file" ]] &&
      ! manifest_values file | grep -qxF "$file"; then
      fail "$prefix/$file exists and this script did not install it; use --force to replace it"
    fi
  done < "$plan"
fi

# Directories that are missing now are ours to remove later, as are those a
# previous install created.
directories="$work/directories"
manifest_values dir > "$directories"
for file in share/comb/manifest $(cut -d'|' -f1 "$plan"); do
  directory="${file%/*}"
  while :; do
    [[ -d "$prefix/$directory" ]] || echo "$directory" >> "$directories"
    [[ "$directory" == */* ]] || break
    directory="${directory%/*}"
  done
done
sort -u -o "$directories" "$directories"

writable="$prefix"
while [[ ! -e "$writable" ]]; do writable="$(dirname "$writable")"; done
if ! mkdir -p "$prefix/share/comb" 2>/dev/null || [[ ! -w "$writable" || ! -w "$prefix/share/comb" ]]; then
  fail "cannot write to $prefix; run again with sudo, or choose another --prefix"
fi

# Files of the previous install that this one does not have.
manifest_values file | while IFS= read -r file; do
  check_relative "$file"
  if ! cut -d'|' -f1 "$plan" | grep -qxF "$file" && [[ -e "$prefix/$file" ]]; then
    rm -f "$prefix/$file"
    echo "removed $prefix/$file (from libcomb $installed)"
  fi
done

# The manifest is written first, so that a half-finished install can be removed.
{
  echo "version $version"
  cut -d'|' -f1 "$plan" | sed 's/^/file /'
  sed 's/^/dir /' "$directories"
} > "$manifest.tmp"
mv -f "$manifest.tmp" "$manifest"

while IFS='|' read -r file from; do
  to="$prefix/$file"
  [[ ! -d "$to" ]] || fail "$to is a directory"
  mkdir -p "$(dirname "$to")"
  # Copied aside and renamed, so a program using the old library is not disturbed.
  cp "$from" "$to.comb-tmp"
  case "$file" in
    bin/*|*.so|*.dylib|*.dll) chmod 755 "$to.comb-tmp" ;;
    *) chmod 644 "$to.comb-tmp" ;;
  esac
  # The library is built to be found through an rpath. An installed one says
  # where it is, so programs that link it run with no further flags.
  if [[ "$file" == lib/libcomb.dylib ]]; then
    if [[ "$(uname -s)" == Darwin ]] && command -v install_name_tool >/dev/null &&
      install_name_tool -id "$to" "$to.comb-tmp" 2>/dev/null &&
      codesign --force --sign - "$to.comb-tmp" 2>/dev/null; then
      echo "set the install name of libcomb.dylib to $to"
    else
      cp "$from" "$to.comb-tmp"
      echo "note: the install name is still @rpath/libcomb.dylib; link with -Wl,-rpath,$prefix/lib"
    fi
  fi
  mv -f "$to.comb-tmp" "$to"
  echo "installed $to"
done < "$plan"

run_ldconfig
echo "installed libcomb $version into $prefix"
echo "to remove it: $0 --prefix $prefix --uninstall"
