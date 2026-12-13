# An Embedded Engine

Comb is a library. It runs inside your program, in the same process, the way
SQLite does. There is nothing to start, nothing to connect to and nothing to
keep running.

## What that means in practice

- **No server.** You call a function and get an answer. When your program
  exits, Comb is gone.
- **No account and no network.** Comb never opens a socket. Your notes go
  where your program sends them and nowhere else.
- **No background work.** The library starts no threads, watches no files and
  keeps no index. Each call reads what it needs from the store and returns.

The last point has a useful consequence: if you edit a note in Obsidian while
a program has the vault open, the next call sees the edit. There is nothing to
refresh.

## One core, many wrappers

The engine is written once, in Zig, and compiled to a C library with eight
functions. Every language wrapper is a thin layer over those functions: load
the library, pass text in, get text out, turn error codes into the language's
own errors.

So the wrappers cannot disagree about behaviour. A link resolves the same way
from Python on a server as from Swift on a phone, because the same code does
it. A shared set of test cases, run by the core and by every wrapper, holds
them to that: see [Conformance Suite](../reference/conformance.md).

It also means a wrapper has no tool-specific methods. When the engine gains a
tool, every language has it without a new wrapper release.

## No third-party dependencies

The core uses the Zig standard library and nothing else. Each wrapper uses
its language's standard library and nothing else.

This is a rule of the project, for three reasons:

- **It goes where you need it.** The same source builds for Linux, macOS,
  Windows, iOS and Android from one machine, with no toolchain to assemble
  for each.
- **Installing it pulls in nothing else.** Adding Comb to a project adds
  Comb.
- **You can read all of it.** Everything that touches your notes is in one
  repository.

## Transports are separate

The engine does not know how messages reach it. It has no HTTP, no sessions
and no stdio framing. A transport is a small program around the engine that
moves bytes: see [Interfaces](../interfaces/README.md) for the ready-made
ones, or write your own in a few lines with any wrapper.

Authentication belongs to the transport for the same reason. The engine
answers whoever can call it, so deciding who that is happens in your program.
