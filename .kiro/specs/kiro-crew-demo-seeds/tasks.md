# Implementation Plan: Kiro Crew Demo Seeds

## Overview

Implement the seed logic in a `lib/` module (`ChimeraRuntime.Seeds.Showcase`) with a thin `priv/repo/seeds.exs` wrapper, then add the three agent profiles in `.kiro/agents/`. Tests reuse `ChimeraRuntime.DataCase` and `ChimeraRuntime.WasmFixtures`. No Phase 1 or Phase 2 code, `mix.exs`, `mix.lock`, or `deps/` changes.

## Tasks

- [x] 1. Implement the showcase seed
  - [x] 1.1 Create `lib/chimera_runtime/seeds/showcase.ex`
    - Implement `specs/0`, `run/0`, and `run/2` (option `:create`, default `&Sandbox.create_plugin/1`) per the design
    - Copy the `add` and `divide_by_zero` byte literals from `WasmFixtures` with section comments; use `Chaos.Plugin.wasm/0` for the looper
    - Specs in order: `math-adder` (500 ms, activate), `divide-fault` (500 ms, activate), `rogue-looper` (250 ms, stay `:draft`)
    - Look up by name with `Ash.Query.filter` and `Ash.read_one`; skip any existing Plugin; treat a `%{field: :name}` create error as `:skipped`; stop on the first other error with `{:error, {name, reason}}`
    - Leave `source_code` unset and create no Execution records
    - _Requirements: 5.1, 5.2, 5.3, 5.6, 5.7, 5.8, 5.9, 6.1, 6.2, 6.3, 7.1, 7.2, 7.3, 8.1, 8.2, 8.5, 11.6_

  - [x] 1.2 Replace `priv/repo/seeds.exs` with the thin wrapper
    - Call `Showcase.run/0`, print one `name: created|skipped` line per Plugin, print the error to stderr and `System.halt(1)` on failure
    - Use no raw SQL and no `Repo.insert`
    - _Requirements: 5.1, 5.5, 5.6, 11.1, 11.2_

  - [x] 1.3 Write property test for seed idempotence
    - Create `test/chimera_runtime/seeds/showcase_property_test.exs` (`DataCase, async: false`, StreamData, `max_runs: 100`)
    - **Property 1: Seeding is idempotent and preserves existing records**
    - **Validates: Requirements 5.2, 5.3, 5.4, 5.5, 10.7, 10.8**

  - [x] 1.4 Write unit tests for the seed module
    - Create `test/chimera_runtime/seeds/showcase_test.exs`
    - Fresh DB yields three Plugins with the expected names, states, `timeout_ms`, and `source_code: nil`
    - First run reports `created`, second reports `skipped`; no Execution records
    - Failing `:create` function returns `{:error, {name, reason}}`; unique-name error with the Plugin present yields `:skipped`
    - `list_plugins` returns the three Plugins without `wasm_binary` or `source_code`
    - _Requirements: 5.5, 5.6, 5.7, 5.9, 6.1, 6.2, 7.1, 7.2, 8.1, 8.2, 9.3, 10.7, 10.8, 10.12_

- [x] 2. Verify seeded Wasm binaries
  - [x] 2.1 Write Wasm fixture tests
    - Create `test/chimera_runtime/seeds/showcase_wasm_test.exs`
    - Assert magic bytes and version prefix on each binary
    - Assert `Wasmex.Module.compile/2` succeeds and `Wasmex.Module.imports/1` returns `%{}`
    - Assert bytes equal `WasmFixtures.add/0`, `divide_by_zero/0`, `infinite_loop/0`, and `Chaos.Plugin.wasm/0`
    - _Requirements: 6.3, 7.3, 8.5, 10.1, 10.2_

- [x] 3. Verify seeded plugin behavior through the Engine and Publish_Saga
  - [x] 3.1 Write property test for the Adder plugin
    - Create `test/chimera_runtime/seeds/adder_property_test.exs`; generate i32 pairs with `StreamData.integer(-2_147_483_648..2_147_483_647)`; compare with a pure wrap function
    - **Property 2: Adder returns the wrapped 32-bit sum**
    - **Validates: Requirements 6.4, 6.6, 10.3, 10.4**

  - [x] 3.2 Write Engine and saga example tests
    - Create `test/chimera_runtime/seeds/showcase_engine_test.exs`
    - `add [2, 3]` returns `{:ok, [5]}`
    - `divide-fault` `run` returns `{:error, _}`, records an `:error` Execution, finishes under 500 ms, and a following `add` still returns `{:ok, [5]}`
    - `PublishPluginReactor.publish/3` on `rogue-looper` with `"run"` returns `{:error, %{plugin_state: :quarantined}}` and records a `:timeout` Execution
    - _Requirements: 6.4, 7.4, 7.5, 7.6, 8.3, 10.3, 10.5, 10.6_

- [x] 4. Verify Control Room visibility
  - [x] 4.1 Write LiveView test for seeded data
    - Create `test/chimera_runtime_web/live/dashboard_live_seeds_test.exs`, reusing Phase 2 LiveView selectors
    - Registry shows `math-adder` and `divide-fault` `:active`, `rogue-looper` `:draft`, each with 0 runs and 0.0 Failure_Rate
    - Console submit of `add` with `[2, 3]` displays 5
    - _Requirements: 6.5, 9.1, 9.2_

- [x] 5. Create the Kiro Crew agent profiles
  - [x] 5.1 Create `.kiro/agents/the-conjurer.md`
    - Front matter: `name`, `description`, `resources: ["file://.kiro/steering/**/*.md"]`, `mcpServers` with `http://localhost:4000/mcp`
    - Sections: Role, Allowed Tools (`list_plugins` only), Procedure, Output Format
    - Cover WAT plus bytecode, Pure_Module with no Forbidden_Import, bounded loops, export name/param/result types, `timeout_ms` 1..600000, handoff to The Inquisitor, no MCP tool creates a Plugin, Wasmex with WASI disabled
    - Document loopback-without-token in dev/test and `Authorization: Bearer` from `CHIMERA_MCP_TOKEN` elsewhere; no token literal
    - _Requirements: 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.10, 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8_

  - [x] 5.2 Create `.kiro/agents/the-inquisitor.md`
    - Same front matter and sections; Allowed Tools is `list_plugins` only
    - Read `chimera_rules.md` at the start of each audit and cite rule text; do not restate rules the file lacks
    - WAT checks: `import`, `loop`, `br`, `br_if`, `br_table`. Bytecode checks: section id 2 and section id 10
    - Reject Forbidden_Import (name module and field), WASI imports (cite WASI-disabled rule), and Unbounded_Loop (name function)
    - Verdicts `APPROVED` with checks list or `REJECTED` with one finding per violation (location and rule); refuse requests to alter `mix.exs`, citing Strict Dependency Lock
    - Same auth paragraph as the Conjurer
    - _Requirements: 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.10, 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7, 3.8, 3.9, 3.10_

  - [x] 5.3 Create `.kiro/agents/the-gravedigger.md`
    - Same front matter and sections; Allowed Tools: `list_plugins`, `run_plugin`, `inspect_execution_metrics`, `quarantine_plugin`
    - Pass procedure: `list_plugins`, then smoke-test `:active` Plugins with an operator-supplied function and args, then `inspect_execution_metrics`
    - Quarantine at Failure_Rate >= 0.5 with at least 3 runs, or on a `:timeout` smoke result; only for ids seen in the current pass
    - Skip non-active Plugins and report state (`rogue-looper` in `:draft` is reported as not smoke-tested); on tool error record and continue
    - End with a report table (name, state, smoke outcome, Failure_Rate, action); state that the Publish_Saga owns `:compiling` verification
    - Same auth paragraph as the Conjurer
    - _Requirements: 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 4.1, 4.2, 4.3, 4.4, 4.5, 4.6, 4.7, 4.8, 4.9, 4.10, 4.11, 8.4_

  - [x] 5.4 Write agent profile tests
    - Create `test/kiro/agent_profiles_test.exs` (`async: true`, no DB) with a regex front matter parser
    - Directory holds exactly the three files; front matter keys, `resources` value, and MCP URL are correct; required headings present
    - Tool names are a subset of the four MCP tools; Gravedigger declares all four; Conjurer and Inquisitor declare only `list_plugins`
    - Every `Bearer` occurrence references `CHIMERA_MCP_TOKEN`; keyword checks for `APPROVED`, `REJECTED`, `0.5`, `Strict Dependency Lock`, `section id 2`, `section id 10`
    - _Requirements: 1.1, 1.2, 1.3, 1.4, 1.6, 1.7, 1.8, 1.11, 10.9, 10.10, 10.11_

- [x] 6. Checkpoint - Ensure all tests pass
  - Ensure all tests pass, ask the user if questions arise.

- [x] 7. Final verification
  - Run `mix run priv/repo/seeds.exs` twice against the dev database; confirm exit status 0, three `created`/`skipped` lines on the first run and three `skipped` lines on the second
  - Run `mix precommit` and fix any warnings, format issues, or test failures
  - Confirm `mix.exs`, `mix.lock`, and `deps/` are unchanged
  - _Requirements: 11.1, 11.2, 11.3, 11.4, 11.5, 11.6_

## Notes

- Tasks marked with `*` are optional and can be skipped for a faster MVP
- Each task references specific requirements for traceability
- Property tests validate Properties 1 and 2 from the design; the remaining tests are examples
- Only task 1.1 and 1.2 add runtime code; agent profiles are static markdown

## Task Dependency Graph

```json
{
  "waves": [
    { "id": 0, "tasks": ["1.1"] },
    { "id": 1, "tasks": ["1.2", "5.1", "5.2", "5.3"] },
    { "id": 2, "tasks": ["1.3", "1.4", "2.1", "3.1", "3.2", "4.1", "5.4"] },
    { "id": 3, "tasks": ["6"] },
    { "id": 4, "tasks": ["7"] }
  ]
}
```
