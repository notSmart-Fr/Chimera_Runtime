# Design Document

## Overview

Phase 3 adds two deliverables and changes no Phase 1 or Phase 2 contract.

1. Three Kiro Crew agent profiles in `.kiro/agents/` (`the-conjurer.md`, `the-inquisitor.md`, `the-gravedigger.md`). They are static markdown with YAML front matter. They talk to the existing MCP_Server at `http://localhost:4000/mcp` and use only the four existing MCP_Tools.
2. An idempotent seed that loads `math-adder`, `divide-fault` and `rogue-looper` through the Sandbox_Domain code interface.

### Research findings that shape the design

| Finding (source in repo) | Design consequence |
|---|---|
| `test/support/wasm_fixtures.ex` is compiled only in `:test` (`elixirc_paths`). `ChimeraRuntime.WasmFixtures.add/0` and `divide_by_zero/0` already contain the exact bytes needed. | `seeds.exs` runs in dev, so it cannot call `WasmFixtures`. The bytes are copied into a `lib/` module, and a test asserts they equal the fixtures. |
| `ChimeraRuntime.Chaos.Plugin.wasm/0` is a public function returning the infinite-loop module (`run() -> ()`). | The Looper_Plugin calls `Chaos.Plugin.wasm/0`. That module is not modified, which satisfies Requirement 8.5. |
| `Chaos.Plugin.create_and_activate/1` already implements the create, compile, activate sequence and detects a unique-name error through `%{field: :name}` in `error.errors`. | The seed reuses the same pattern and the same error detection. |
| `mix.exs` aliases `ecto.setup` to `ecto.create, ecto.migrate, run priv/repo/seeds.exs`. | The seed already runs on `mix setup`. It must be safe to run on every setup, which is the idempotence requirement. |
| `priv/repo/seeds.exs` exists and holds only the Phoenix comment template. | The file is replaced by a thin caller. |
| `mix.exs` has `stream_data` but no YAML parser. | Agent-profile tests parse front matter with a small regex parser. Front matter uses only flat keys and one flow-style list and map, so no dependency is needed. |
| `Wasmex.Module.compile/2` takes a `Wasmex.StoreOrCaller` and `Wasmex.Module.imports/1` returns a map of imports. | The "empty import section" test compiles each binary and asserts `imports == %{}`. |
| `Engine.run/4` is total, records an Execution, and uses `Task.Supervisor` with a deadline. `PublishPluginReactor.publish/3` quarantines on a failed verification. | Fault and Looper behavior is verified through these existing entry points. No new runtime code is needed for them. |
| Existing tests (`publish_plugin_reactor_test.exs`, `engine_*_property_test.exs`) use `ChimeraRuntime.DataCase, async: false` and the SQL sandbox. | Phase 3 tests use the same case template, which satisfies Requirement 10.12. |

### Design decisions

- **Seed logic lives in a `lib/` module, and `seeds.exs` is a thin wrapper.** The script cannot be unit tested in a sandbox transaction reliably when it is a top-level script (it would be evaluated by `Code.eval_file` and would call `System.halt/1`). A module `ChimeraRuntime.Seeds.Showcase` with `run/1` returns data. `seeds.exs` prints and halts. Tests call the module directly.
- **No new Ash actions, no migration.** The seed uses `Sandbox.create_plugin/1`, `compile_plugin/1`, `activate_plugin/1` and one read through `Ash.read_one` with a name filter, the same read `Chaos.Plugin` uses.
- **Existence check, then create, with unique-name fallback.** The `name` identity is unique, so a concurrent insert surfaces as an error on `:name`. The seed treats that as `:skipped`.
- **Agent profiles are plain files with no Elixir code.** Their correctness is checked by file-content tests plus manual review of the prompt prose.

## Architecture

```mermaid
flowchart TD
    subgraph Kiro IDE
        C[the-conjurer.md]
        I[the-inquisitor.md]
        G[the-gravedigger.md]
        R[.kiro/steering/chimera_rules.md]
    end
    C -- WAT + bytes --> I
    R -. resources glob .-> C
    R -. resources glob .-> I
    R -. resources glob .-> G
    C -- list_plugins --> MCP
    I -- list_plugins --> MCP
    G -- list_plugins / run_plugin / inspect_execution_metrics / quarantine_plugin --> MCP
    MCP[/mcp AshAi.Mcp.Router + McpGuard/] --> D[Sandbox domain tools]

    subgraph Seed
        S[priv/repo/seeds.exs] --> M[Seeds.Showcase.run/0]
        M --> D2[Sandbox code interface]
        M --> CP[Chaos.Plugin.wasm/0]
    end
    D2 --> DB[(SQLite)]
    D --> DB
    DB --> CR[Control_Room registry]
```

### Seed flow per Showcase_Plugin

```mermaid
flowchart TD
    A[spec] --> B{plugin with name exists?}
    B -- yes, any state --> K[:skipped]
    B -- no --> C[create_plugin]
    C -- unique name error --> K
    C -- other error --> E[error]
    C -- ok --> D{spec.activate?}
    D -- no --> X[:created, state draft]
    D -- yes --> F[compile_plugin] --> H[activate_plugin] --> Y[:created, state active]
    F -- error --> E
    H -- error --> E
```

A failure after `create_plugin` succeeds leaves a partially built Plugin (for example `:compiling`). A second run skips it, because the name exists. This follows Requirement 5.3, and it is reported to the operator through the error output of the first run.

## Components and Interfaces

### 1. Agent profiles (`.kiro/agents/*.md`)

Layout shared by all three files:

```markdown
---
name: the-conjurer
description: Architect and coder. Writes safe, pure-function Wasm modules.
resources: ["file://.kiro/steering/**/*.md"]
mcpServers: {"chimera": {"url": "http://localhost:4000/mcp"}}
---

# The Conjurer

## Role
## Allowed Tools
## Procedure
## Output Format
```

Front matter rules:

- Flat `key: value` lines only. `resources` and `mcpServers` use flow style, so a regex parser is enough and the same text is valid YAML.
- `mcpServers` has one entry, whose `url` is `http://localhost:4000/mcp`.
- No `headers` or token value in front matter. The auth paragraph in the body states that loopback requests need no token in dev and test, and that other environments need `Authorization: Bearer` with the value of the environment variable `CHIMERA_MCP_TOKEN`. The text never contains a token literal.

Per-profile content:

| Profile | MCP_Tools | Key prompt content |
|---|---|---|
| Conjurer | `list_plugins` | WAT plus assembled bytes. Pure_Module, no Forbidden_Import. Every exported function bounded (counter loop or none). States export name, param types, result types, `timeout_ms` in 1..600000. Says no MCP_Tool creates a Plugin. Hands output to The Inquisitor before storage. Assumes Wasmex with WASI disabled. |
| Inquisitor | `list_plugins` | Reads `chimera_rules.md` at the start of each audit and cites the rule text. WAT: inspects `import`, `loop`, `br`, `br_if`, `br_table`. Bytecode: inspects section id 2 (import) and 10 (code). Verdict `APPROVED` with checks, or `REJECTED` with one finding per violation (location and rule). WASI import cites the WASI-disabled rule. Refuses requests to alter `mix.exs`, citing Strict Dependency Lock. Does not state rules the file does not contain. |
| Gravedigger | all four | Pass procedure: `list_plugins`, then for each `:active` Plugin `run_plugin` with an operator-supplied function and args, then `inspect_execution_metrics`. Quarantine when Failure_Rate >= 0.5 with total runs >= 3, or on a `:timeout` smoke result. Skips non-active Plugins and reports state. Quarantines only ids seen in this pass. On a tool error, records it and continues. Ends with a report table (name, state, smoke outcome, Failure_Rate, action). States that the Publish_Saga owns `:compiling` verification. |

The rogue-looper case (Requirement 8.4): the Gravedigger reports `rogue-looper` in `:draft` as "not smoke-tested". It quarantines only on a reported threshold breach or an explicit operator instruction.

### 2. `ChimeraRuntime.Seeds.Showcase` (`lib/chimera_runtime/seeds/showcase.ex`)

```elixir
@type outcome :: :created | :skipped
@type result :: {String.t(), outcome()}

@spec specs() :: [map()]
@spec run() :: {:ok, [result()]} | {:error, {String.t(), term()}}
@spec run([map()], keyword()) :: {:ok, [result()]} | {:error, {String.t(), term()}}
```

- `specs/0` returns three maps `%{name:, wasm:, timeout_ms:, activate?:}` in the fixed order `math-adder`, `divide-fault`, `rogue-looper`.
- `run/2` takes the specs and an options list. The only option is `:create`, a one-arity function defaulting to `&Sandbox.create_plugin/1`. It exists so tests can simulate a unique-name race and a hard failure without a mock library.
- `run/2` processes the specs in order with `Enum.reduce_while/3`. It stops on the first error and returns `{:error, {name, reason}}`. `run/0` is `run(specs(), [])`.
- Private functions: `seed_one/2`, `find/1` (`Ash.Query.filter(name == ^name) |> Ash.read_one(domain: Sandbox)`), `create/2`, `activate/1`, `unique_name_error?/1` (the same pattern as `Chaos.Plugin`).
- The module creates no Execution and never calls `Engine`.

Wasm literals. The binaries are the hand-assembled byte literals already in `WasmFixtures`, copied into the module as attributes with comments describing each section:

| Plugin | Source of bytes | Export | `timeout_ms` | Final state |
|---|---|---|---|---|
| `math-adder` | copy of `WasmFixtures.add/0` | `add(i32, i32) -> i32`; body `local.get 0; local.get 1; i32.add` (wraps modulo 2^32) | 500 | `:active` |
| `divide-fault` | copy of `WasmFixtures.divide_by_zero/0` | `run() -> i32`; body `i32.const 1; i32.const 0; i32.div_s` | 500 | `:active` |
| `rogue-looper` | `Chaos.Plugin.wasm/0` | `run() -> ()`; body `loop; br 0; end` | 250 | `:draft` |

A test asserts that the copied binaries equal `WasmFixtures.add/0` and `WasmFixtures.divide_by_zero/0` and that the Looper bytes equal `WasmFixtures.infinite_loop/0`, so drift fails the build.

### 3. `priv/repo/seeds.exs`

```elixir
alias ChimeraRuntime.Seeds.Showcase

case Showcase.run() do
  {:ok, results} ->
    for {name, outcome} <- results, do: IO.puts("#{name}: #{outcome}")

  {:error, {name, reason}} ->
    IO.puts(:stderr, "#{name}: seed failed: #{inspect(reason)}")
    System.halt(1)
end
```

Output is three lines, each stating `created` or `skipped` (Requirement 5.5, 11.1, 11.2). The script contains no raw SQL and no `Repo.insert`.

### 4. Existing components used unchanged

- `Sandbox` domain: `create_plugin/1`, `compile_plugin/1`, `activate_plugin/1`, `get_plugin/1`, `list_executions/0`, and the four MCP tools.
- `Engine.run/4`, `PublishPluginReactor.publish/3`, `Chaos.Plugin.wasm/0`.
- `DashboardLive` at `/control-room` (Registry_Panel and Console_Panel), exercised only by tests.

### 5. Test support

- `ChimeraRuntime.DataCase` (sandbox) and `ChimeraRuntime.WasmFixtures` already exist. No new support module is required.
- A helper in the test file reads `.kiro/agents/*.md` and parses front matter with `Regex.run(~r/\A---\n(.*?)\n---\n/s, text)`.

## Data Models

No schema change and no migration.

Seed spec (internal, not persisted):

```elixir
%{
  name: String.t(),        # unique Plugin name
  wasm: binary(),          # Wasm module bytes
  timeout_ms: 1..600_000,
  activate?: boolean()     # true: compile and activate; false: leave :draft
}
```

Persisted attributes written by the seed through `create_plugin`: `name`, `wasm_binary`, `timeout_ms`. `source_code` is omitted and stays `nil`. Lifecycle_State is set only by `compile_plugin` and `activate_plugin`.

Expected state after one run on an empty database:

| name | state | timeout_ms | source_code | total_runs | failure_rate |
|---|---|---|---|---|---|
| `math-adder` | `:active` | 500 | `nil` | 0 | 0.0 |
| `divide-fault` | `:active` | 500 | `nil` | 0 | 0.0 |
| `rogue-looper` | `:draft` | 250 | `nil` | 0 | 0.0 |

Agent profile front matter (parsed in tests):

```elixir
%{
  "name" => String.t(),
  "description" => String.t(),
  "resources" => ~s(["file://.kiro/steering/**/*.md"]),
  "mcpServers" => ~s({"chimera": {"url": "http://localhost:4000/mcp"}})
}
```

## Correctness Properties

*A property is a characteristic or behavior that should hold true across all valid executions of a system-essentially, a formal statement about what the system should do. Properties serve as the bridge between human-readable specifications and machine-verifiable correctness guarantees.*

Reflection on redundancy: criteria 5.3 and 5.4 both describe the seed against a database that may already hold showcase names. They are combined into Property 1. Criterion 6.4 is an instance of Property 2 and stays an example test. The agent-profile, UI, and Wasm-fixture criteria are fixed content with no input space, so they are example tests and not properties.

### Property 1: Seeding is idempotent and preserves existing records

*For any* subset of the three Showcase_Plugin names that already exists in the database, each in any Lifecycle_State (`:draft`, `:compiling`, `:active`, `:quarantined`) and with any valid `timeout_ms`, running the seed twice in a row SHALL leave exactly one Plugin per Showcase_Plugin name and no other Plugin. Every pre-existing record SHALL keep its Lifecycle_State, `wasm_binary` and `timeout_ms`. The first run SHALL report `skipped` for exactly the pre-existing names and `created` for the others, and the second run SHALL report `skipped` for all three.

**Validates: Requirements 5.2, 5.3, 5.4, 5.5, 10.7, 10.8**

### Property 2: Adder returns the wrapped 32-bit sum

*For any* pair of signed 32-bit integers `a` and `b`, running `add` on the seeded `math-adder` Plugin through the Engine SHALL return `{:ok, [s]}` where `s` is `a + b` wrapped into the signed 32-bit two's-complement range.

**Validates: Requirements 6.4, 6.6, 10.3, 10.4**

## Error Handling

| Condition | Behavior |
|---|---|
| `create_plugin`, `compile_plugin` or `activate_plugin` returns an error | `run/2` returns `{:error, {name, reason}}` and stops. `seeds.exs` prints the name and reason to stderr and halts with status 1. |
| Unique-name error from `create_plugin` (concurrent seed) | Detected through `%{field: :name}` in `error.errors`. The Plugin is reported `:skipped`. |
| Existing Plugin in any state | Reported `:skipped`. The record is not read for its state and not modified. |
| Read of the existing Plugin fails | Returned as `{:error, {name, reason}}`. |
| Partial failure after `create_plugin` | The partial Plugin remains. A later run skips it. The first run's non-zero exit and stderr line tell the operator. |
| Fault_Plugin trap | Handled by the existing Engine. The Execution is recorded with status `:error`, and the caller sees `{:error, reason}`. |
| Looper_Plugin run through the Publish_Saga | Handled by the existing saga. The run ends at 250 ms, the Plugin is quarantined, and the result is `{:error, %{plugin_state: :quarantined}}`. |
| MCP error during an agent pass | The Gravedigger prompt records the error and continues with the next Plugin. |
| Missing token outside dev and test | `McpGuard` rejects the request. The profiles document the Bearer requirement. |

## Testing Strategy

PBT applies to two behaviors: seed idempotence (Property 1) and Adder arithmetic (Property 2). Both have a large input space, run in memory or on SQLite, and cost little per iteration. The rest of the feature is fixed content (agent files, three binaries, UI display) and is covered by example tests. The prompt prose cannot be machine-verified beyond keyword checks, so it is reviewed manually.

Library: StreamData (`ExUnitProperties`), already in `mix.exs`. No property testing is implemented from scratch. Each property is a single test with `max_runs: 100` or more, tagged with a comment in the form `Feature: kiro-crew-demo-seeds, Property N: ...`. Test modules use `ChimeraRuntime.DataCase, async: false` because the Task.Supervisor count and SQLite are shared, as in the existing Engine tests.

### Property tests

- `test/chimera_runtime/seeds/showcase_property_test.exs`: Property 1. The generator picks, for each of the three names, `nil` or a `{state, timeout_ms}` pair. The setup creates each pre-existing Plugin with `WasmFixtures.add/0` and moves it to the chosen state through `compile_plugin`, `activate_plugin` and `quarantine_plugin`. The test captures the plugin rows, runs `Showcase.run/0` twice, and compares. The test needs per-iteration cleanup, so it deletes all Plugins at the start of each iteration or runs each iteration in a rolled-back transaction.
- `test/chimera_runtime/seeds/adder_property_test.exs`: Property 2. The generator is `StreamData.integer(-2_147_483_648..2_147_483_647)` for both arguments. The seed runs once in setup. The expected value is computed with a pure wrap function.

### Example and integration tests

- `showcase_test.exs`:
  - Fresh database: three Plugins with the names, states, `timeout_ms` and `source_code: nil` from the table above (Requirements 6.1, 6.2, 7.1, 7.2, 8.1, 8.2, 10.7).
  - Output lines: `capture_io` of the script wrapper logic shows `created` on the first run and `skipped` on the second (Requirements 5.5, 11.1, 11.2).
  - Error path: `run/2` with a failing `:create` function returns `{:error, {name, reason}}`. The `:create` function returning a unique-name error, with the Plugin present, yields `:skipped` (Requirements 5.6, 5.7).
  - No Execution records exist after a run (Requirement 5.9).
  - `list_plugins` through the Ash tool returns three entries and no `wasm_binary` or `source_code` (Requirement 9.3).
- `showcase_wasm_test.exs`:
  - Each binary starts with `<<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00>>` (Requirement 10.1).
  - Each binary compiles through `Wasmex.Module.compile/2` and `Wasmex.Module.imports/1` returns `%{}` (Requirements 6.3, 7.3, 10.2).
  - Bytes equal `WasmFixtures.add/0`, `divide_by_zero/0`, `infinite_loop/0` and `Chaos.Plugin.wasm/0` (Requirement 8.5).
- `showcase_engine_test.exs`:
  - `add [2, 3]` returns `{:ok, [5]}` (Requirement 6.4).
  - `divide-fault` `run` returns `{:error, _}`, records an Execution with status `:error`, finishes well below 500 ms, and a following `add [2, 3]` still returns `{:ok, [5]}` (Requirements 7.4, 7.5, 7.6, 10.5).
  - `PublishPluginReactor.publish/3` on the seeded `rogue-looper` with `"run"` returns `{:error, %{plugin_state: :quarantined}}` and records a `:timeout` Execution (Requirements 8.3, 10.6). The seeded looper is in `:draft`, so the test relies on the saga's existing `:draft` to `:compiling` step.
- `dashboard_live_seeds_test.exs`: after the seed, the Registry_Panel shows `math-adder` and `divide-fault` as `:active`, `rogue-looper` as `:draft`, each with 0 runs and a Failure_Rate of 0.0. Submitting `add` with `[2, 3]` in the Console_Panel displays 5 (Requirements 6.5, 9.1, 9.2). The test reuses the selectors of the existing Phase 2 LiveView tests.
- `test/kiro/agent_profiles_test.exs` (no DB, `async: true`):
  - The Agent_Directory holds exactly the three expected files in the Phase 3 set.
  - Each file has the four front matter keys. `resources` equals `["file://.kiro/steering/**/*.md"]`. The MCP URL equals `http://localhost:4000/mcp`.
  - Each file has the headings Role, Allowed Tools, Procedure, Output Format.
  - Tool names found in each Allowed Tools section are a subset of the four MCP_Tools. The Gravedigger declares all four. The Conjurer and the Inquisitor declare only `list_plugins`.
  - Every `Bearer` occurrence is within a `CHIMERA_MCP_TOKEN` reference. No file matches a token-like literal.
  - Keyword checks for key prompt rules: `APPROVED`, `REJECTED`, `0.5`, `3` runs, `Strict Dependency Lock`, `section id 2`, `section id 10`.
- Manual or CI-script checks: `mix run priv/repo/seeds.exs` twice against a migrated dev database prints three lines each time, exit status 0 (Requirements 11.1, 11.2). `git diff` confirms `mix.exs`, `mix.lock`, `deps/` and Phase 1 and 2 files are unchanged (Requirements 5.8, 11.4, 11.5). `mix precommit` exits 0 (Requirement 11.3).

### Notes and risks

- `mix setup` already runs `seeds.exs`, so a failing seed would break setup. This is intended, and the non-zero exit makes it visible.
- Property 1 builds many database states per run. If SQLite sandbox cleanup per iteration proves slow, reduce `max_runs` to 100, which is the required minimum.
- The test file for the agent profiles lives in a new `test/kiro/` directory. If the maintainers prefer another location, it can move without a design change.
