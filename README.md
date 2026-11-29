# ChimeraRuntime

A sandbox for running untrusted WebAssembly plugins safely, controlled by AI agents and observed from a live dashboard. Built for Kiroween.

ChimeraRuntime accepts a Wasm module, audits and compiles it, runs it inside a hard-limited sandbox, and records every execution. Faulty plugins are contained and quarantined, and healthy ones are served over HTTP and MCP.

## Asymmetric Symbiosis

Four parts with very different strengths work together. Each does only what it is best at.

| Part | Role |
| --- | --- |
| **BEAM** (Erlang/OTP) | Supervision and isolation. Every run happens in a supervised task with a timeout, so a crashing or looping plugin cannot take the server down. |
| **Wasmex** | The Wasm engine (Wasmtime). WASI is disabled, so plugins are pure functions with no filesystem, network, clock or environment access. |
| **Ash** | The domain layer. `Plugin` (a state machine: draft, compiled, active, quarantined), `Execution` records, paper-trail history, and the actions exposed as MCP tools. |
| **Kiro Crew** | Three AI agents that write, audit and verify plugins through the MCP endpoint. |

The BEAM provides fault tolerance, Wasm provides memory and capability isolation, Ash provides a single typed domain model, and the Kiro Crew supplies the creative work that a fixed runtime cannot.

## Local quickstart

Requirements: Elixir 1.17+, Erlang/OTP, Git. SQLite is embedded, so no database server is needed.

```bash
mix setup            # deps, database, migrations, Showcase seed, assets
mix phx.server       # http://localhost:4000
```

`mix setup` seeds three Showcase plugins:

| Plugin | Behavior |
| --- | --- |
| `math-adder` | Active. `add(i32, i32) -> i32`. |
| `divide-fault` | Active. `run()` traps with a division by zero. |
| `rogue-looper` | Not active. Loops forever, to demonstrate the timeout. |

Seeding is idempotent. Run it again any time with `mix run priv/repo/seeds.exs`.

In dev and test, the MCP and run endpoints accept requests from loopback without a token.

Run the full check (compile with warnings as errors, format, tests):

```bash
mix precommit
```

## Deploy on Render

The repo includes a `Dockerfile` (Phoenix release) and a `render.yaml` Blueprint.

1. Push the repo to GitHub.
2. In Render, choose **New > Blueprint** and select the repo.
3. When prompted, set `PHX_HOST` to your service hostname (for example `chimera-runtime.onrender.com`).
4. Deploy. Render generates `SECRET_KEY_BASE` and `CHIMERA_MCP_TOKEN`. Read the token from the service's **Environment** tab.

| Variable | Value |
| --- | --- |
| `PHX_SERVER` | `true` |
| `DATABASE_PATH` | `/tmp/chimera_runtime_prod.db` |
| `SECRET_KEY_BASE` | Generated. Values shorter than 64 bytes are stretched with SHA-512. |
| `PHX_HOST` | Your public hostname. |
| `CHIMERA_MCP_TOKEN` | Generated. Must be at least 32 bytes. |

The container starts with `/app/bin/migrate && /app/bin/server`. `migrate` runs Ecto migrations and then `ChimeraRuntime.Seeds.Showcase.run/0`. Both are idempotent.

The free tier has an ephemeral disk and sleeps when idle. The SQLite file in `/tmp` is lost on every restart, and the boot step recreates the schema and the three Showcase plugins, so the demo is always ready. Anything you publish at runtime is lost on restart.

## Control room walkthrough

Open `/control-room`. It has no authentication, by design for the demo.

1. **Plugins and metrics.** See each plugin, its state, and live execution metrics.
2. **Deploy.** Open the deploy form, click **Load sample** for a ready module, and submit it. The plugin is compiled and moves through the publish saga.
3. **Console.** Pick an active plugin, enter a function name and arguments, and run it. Try `math-adder` with `add` and `2, 3`.
4. **Fault containment.** Run `divide-fault`. The trap is recorded as a failed execution and the server keeps running.
5. **Chaos.** Click **Inject chaos** to run the looping plugin. It is stopped at its timeout, and the failure shows in the metrics.

## API usage

### Run a plugin: `POST /api/plugins/:name/run`

```bash
curl -X POST https://YOUR_HOST/api/plugins/math-adder/run \
  -H "authorization: Bearer $CHIMERA_MCP_TOKEN" \
  -H "content-type: application/json" \
  -d '{"function_name": "add", "args": [2, 3]}'
```

```json
{"output": [5], "duration_ms": 1}
```

Errors are always JSON and never contain Wasm bytes or engine text: `404` unknown plugin, `409` plugin not active, `422` invalid request, `503` runtime busy, and `401`/`403`/`413` from the guard.

### MCP: `/mcp`

An MCP server (Ash AI) exposes these tools: `list_plugins`, `inspect_execution_metrics`, `run_plugin`, `publish_plugin`, `quarantine_plugin`.

In production, every request needs `Authorization: Bearer <CHIMERA_MCP_TOKEN>`, and browser `Origin` headers are checked. Loopback is admitted without a token only in dev and test. Example MCP client config:

```json
{
  "mcpServers": {
    "chimera": {
      "url": "https://YOUR_HOST/mcp",
      "headers": { "Authorization": "Bearer <CHIMERA_MCP_TOKEN>" }
    }
  }
}
```

## Kiro Crew workflow

The agents live in `.kiro/agents/`, share the rules in `.kiro/steering/chimera_rules.md`, and talk to the `/mcp` endpoint.

1. **The Conjurer** (architect and coder) writes a pure-function Wasm module as WAT.
2. **The Inquisitor** (safety auditor) checks it against the project rules and returns `APPROVED` or `REJECTED`.
3. The Conjurer calls `publish_plugin` only for the exact module that was `APPROVED`.
4. **The Gravedigger** (SRE) smoke-tests active plugins with `run_plugin` and calls `quarantine_plugin` on the unhealthy ones.

The `.kiro/` directory is tracked in Git, including the specs that drove the build (`.kiro/specs/`).

## v1 boundary and v2 roadmap

**In v1**

- Pure-function Wasm only, with WASI disabled.
- Numeric arguments and results.
- Per-plugin timeouts and a concurrency guard.
- SQLite storage.
- Token-guarded MCP and run API. The control room is open (demo posture).

**Planned for v2**

- Authentication for `/control-room`.
- Persistent storage (PostgreSQL) so plugins survive restarts.
- Memory and string arguments, and richer return types.
- Per-plugin fuel and memory limits.
- Multi-node clustering.
- Plugin versioning and rollback.

## License

[MIT](LICENSE)
