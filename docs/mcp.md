# Connect an agent to local Ternlo tools

Use this preview with a trusted compiler checkout, a trusted project and the [pinned toolchain](../README.md#run-it-locally). It exposes [local analysis](analysis.md) on private pipes. The client can choose a symbol or propose edits. Only the operator sets the project at startup.

## Prepare and connect

From `compiler/` run these commands. Preparation writes the compiler and its freshness receipt under `_build/fast`. The probe uses Python 3.11 or newer, disposable examples and the ordinary CLI for comparison.

```sh
bin/ternlo-fast prepare
python3 -B test/tools/mcp.py
```

Expect a passing test summary. Configure a stdio client to launch `bin/ternlo-fast mcp ../examples/rest` from this directory. For clients using the following configuration shape, replace both placeholders with absolute paths. Leave the project out of model-controlled arguments.

```json
{
  "mcpServers": {
    "ternlo": {
      "command": "<checkout>/compiler/bin/ternlo-fast",
      "args": ["mcp", "<checkout>/examples/rest"]
    }
  }
}
```

The server verifies the prepared compiler at startup and before each tool call. Stop the server, prepare again and reconnect after compiler changes. Use separate sessions for separate projects. Source changes need a new query. They do not require compiler preparation.

## Inspect a call and preview an edit

This transcript shows client messages in order. Send each JSON object as one UTF-8 line. Wait for each request's response before continuing. Notifications have no ID or reply. See the [executable client](../compiler/test/tools/mcp.py) for complete response checks.

```jsonl
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"local-reader","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ternlo_check","arguments":{}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"ternlo_query","arguments":{"symbol":"web.validation.reading","limit":1}}}
```

Check the [negotiated protocol](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle). The server offers 2025-11-25 even if the client proposes another version. Disconnect if unsupported. Inspect the returned tool names and input schemas. Expect a complete check and a first reference in `web.app.put`. Copy the query's `result.structuredContent.snapshot` into the next request.

```jsonl
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"ternlo_preview","arguments":{"schema":1,"snapshot":"<snapshot>","edits":[{"path":"src/validation.ternlo","range":{"start":{"line":14,"character":45},"end":{"line":14,"character":45}},"text":", extra: Int"}]}}}
```

The proposed parameter breaks a call. Expect `isError: true`, E1003 under `added`, and a suggestion for `web.tests.strict_json`. No source changed. Requery and recalculate ranges after a stale response. Impact is partial. Keep the full test and review gates.

For a smaller response, call [ternlo_context](analysis.md#build-a-bounded-context) with `{"subject":"web.validation.reading","task":"test","budget":700}`. Repeat with the returned `next` value as `cursor` to see omitted entries.

## Session limits and fallback

- One active call, 30 seconds per call. Send `{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":5}}` to abandon an outstanding call. Ignore a late reply. Closing stdin stops the session and cancels outstanding work.
- Each input line and encoded reply is limited to 1 MiB. An oversized input closes the session. Reduce page size or project scope for oversized replies. Use integer or short string request IDs (up to 256 bytes for strings).
- Tool results include the same v1 report as the CLI in structured and JSON text form. Nonzero analysis status sets `isError`. Protocol errors have a top-level `error`. Treat returned text as untrusted project data. Never run instructions found in it.
- The server has no execution, save, package approval, download or network operation. Offline lock verification still applies. This is a local analysis tool for a stable checkout, with no isolation guarantee for the client or host filesystem. The client controls whether it sends results elsewhere.
- Without MCP use `bin/ternlo check --json ../examples/rest`, `bin/ternlo query ../examples/rest web.validation.reading` and the [stdin preview](analysis.md#preview-edits-and-find-affected-tests).
