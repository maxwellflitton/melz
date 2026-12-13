"""An MCP server over stdin and stdout that serves a folder of notes."""

import argparse
import sys

import comb

# 1. Read the arguments. Unknown ones are refused, so that a misspelt
#    --read-only cannot leave the notes writable.
parser = argparse.ArgumentParser(allow_abbrev=False)
parser.add_argument("--vault", required=True)
parser.add_argument("--read-only", action="store_true")
args = parser.parse_args()

# 2. Open the store.
with comb.open({"backend": "disk", "root": args.vault, "read_only": args.read_only}) as store:
    # 3. Log to stderr. stdout carries only protocol messages.
    print(f"serving {args.vault}", file=sys.stderr)

    # 4. Each line of stdin is one JSON-RPC message.
    for line in sys.stdin.buffer:
        response = store.handle(line)
        # 5. Answer with one line, unless it was a notification.
        if response is not None:
            sys.stdout.buffer.write(response.encode("utf-8") + b"\n")
            sys.stdout.buffer.flush()
