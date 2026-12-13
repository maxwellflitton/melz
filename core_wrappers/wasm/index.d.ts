/// <reference lib="esnext.disposable" />

/** What to open. The same fields as the C API's config. */
export interface Config {
  /** There is no disk backend. */
  backend: "memory";
  /** The notes to start with, possibly none. */
  notes: {
    /** Path in the store, such as "folder/note.md". */
    key: string;
    body: string;
    /**
     * Nanoseconds since the Unix epoch. A number this large is rounded to the
     * nearest few hundred; pass the config as a JSON string for exact values.
     */
    modified: number;
  }[];
  /** Refuse writes, and hide the tools that write. Default false. */
  read_only?: boolean;
}

/** A tool definition, as `tools/list` gives it. */
export interface Tool {
  name: string;
  description: string;
  /** A JSON Schema. */
  inputSchema: Record<string, unknown>;
  [field: string]: unknown;
}

/** What a tool returned, as `tools/call` gives it. */
export interface ToolResult {
  content: { type: string; text?: string; [field: string]: unknown }[];
  structuredContent?: Record<string, unknown>;
  /** The tool failed, and `content` says why. */
  isError?: boolean;
}

export interface Store {
  /**
   * Handles one JSON-RPC message. Returns the response, or null if the message
   * was a notification.
   */
  handle(request: string): string | null;
  listTools(): Tool[];
  /**
   * Calls a tool. A tool that fails returns a result with `isError`. Throws
   * `CombError` if there is no such tool.
   */
  callTool(name: string, args?: Record<string, unknown>): ToolResult;
  /** Closes the store and drops its notes. Closing it again does nothing. */
  close(): void;
  [Symbol.dispose](): void;
}

/** A loaded engine. Its stores share one memory, which grows but never shrinks. */
export interface Comb {
  /** Opens a store. `config` may also be JSON text. */
  open(config: Config | string): Store;
  version(): string;
  abiVersion(): number;
}

/** A `Response`, a `Blob`, or anything else that holds bytes. */
export interface ByteSource {
  arrayBuffer(): Promise<ArrayBuffer>;
}

/** A `WebAssembly.Module`. Its type is in the DOM library, which you may not use. */
export type CompiledModule = object;

export type Source = ArrayBuffer | ArrayBufferView | ByteSource | CompiledModule;

/** Loads the engine: from `source`, or from the comb.wasm in this package. */
export function load(source?: Source | Promise<Source>): Promise<Comb>;

export class CombError extends Error {
  private constructor();
  /**
   * A `comb_code` from comb.h. From `listTools` and `callTool` it can also be a
   * JSON-RPC error code, which is negative.
   */
  readonly code: number;
  /** The code's name, such as "COMB_ERR_INVALID_CONFIG", or "JSONRPC_ERROR". */
  readonly name: string;
}
