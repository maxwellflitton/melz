/// <reference lib="esnext.disposable" />

/** What to open. The same fields as the C API's config. */
export type Config = DiskConfig | MemoryConfig;

export interface DiskConfig {
  backend: "disk";
  /** An existing directory. */
  root: string;
  /** Refuse writes, and hide the tools that write. Default false. */
  read_only?: boolean;
}

export interface MemoryConfig {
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

export interface Options {
  /**
   * The library to use instead of the installed one: a `.node` addon in Node,
   * a `libcomb` shared library in Bun and Deno.
   */
  libraryPath?: string;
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
  /** Closes the store. Closing it again does nothing. */
  close(): void;
  [Symbol.dispose](): void;
}

/** Opens a store. `config` may also be JSON text. */
export function open(config: Config | string, options?: Options): Store;

/** Version of the loaded library. */
export function version(options?: Options): string;

/** ABI version of the loaded library. */
export function abiVersion(options?: Options): number;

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
