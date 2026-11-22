# Requirements Document

## Introduction

Phase 3 of ChimeraRuntime, "Kiro Crew Multi-Agent Pipeline & Demo Seeds", builds on Phase 1 (`.kiro/specs/poltergeist-sandbox/`) and Phase 2 (`.kiro/specs/observability-control-room/`). It adds two deliverables and changes no Phase 1 or Phase 2 contract:

1. Three Kiro Crew agent profiles in `.kiro/agents/`, written as markdown and wired to the local MCP_Server at `http://localhost:4000/mcp`: The Conjurer (architect and coder), The Inquisitor (safety auditor), and The Gravedigger_Agent (SRE and chaos verifier).
2. An idempotent seed script, `priv/repo/seeds.exs`, that loads three showcase Plugins (`math-adder`, `divide-fault`, `rogue-looper`) into SQLite so the Control_Room is interactive on first start.

### Grounding in the existing codebase

- The Sandbox_Domain (`lib/chimera_runtime/sandbox.ex`) already exposes exactly four MCP tools: `list_plugins`, `inspect_execution_metrics`, `run_plugin`, `quarantine_plugin`. The `/mcp` route forwards to `AshAi.Mcp.Router` in `lib/chimera_runtime_web/router.ex`. There is no MCP tool for creating or publishing a Plugin, so the agent profiles cannot claim such a tool.
- `McpGuard` admits loopback requests without a token only when `allow_loopback_without_token?` is true. That setting is true in `config/dev.exs` and `config/test.exs`. Otherwise a Bearer token from `CHIMERA_MCP_TOKEN` is required.
- Plugin lifecycle is enforced by AshStateMachine: `:draft` to `:compiling` (`:compile`), `:compiling` to `:active` (`:activate`), and `:quarantine` from any live state. The `create` action accepts only `name`, `source_code`, `wasm_binary`, `timeout_ms`, and always starts in `:draft`. `:activate` requires a non-empty `wasm_binary`. The `name` attribute has a unique identity.
- `ChimeraRuntime.Chaos.Plugin` already holds a hand-assembled infinite-loop module exporting `run() -> ()` and an idempotent `ensure_active/0`. Phase 3 does not modify it.
- `PublishPluginReactor.publish/3` takes a plugin id, a function name, and arguments, runs one Gravedigger verification, and quarantines the Plugin on failure.
- `.kiro/steering/chimera_rules.md` currently contains one rule: the `mix.exs` dependency lock and the Wasmex-with-WASI-disabled runtime. The Inquisitor_Agent must read this file at audit time and may not restate rules that the file does not contain.
- `mix.exs`, `mix.lock`, and `deps/` are not touched by Phase 3. No new dependency is needed.

### Confirmed decisions

- Each Agent_Profile is a `.md` file with YAML front matter followed by a markdown prompt body, stored in `.kiro/agents/` so that the Kiro IDE loads it natively in the agent selector.
- Every Agent_Profile front matter includes `resources: ["file://.kiro/steering/**/*.md"]`, so that the Steering_Rules are loaded into each agent.
- The front matter keys `name`, `description`, `resources`, and `mcpServers` are required on all three profiles. The `mcpServers` entry points to `http://localhost:4000/mcp`. The Gravedigger_Agent requires it for its four MCP_Tools. The Conjurer_Agent and the Inquisitor_Agent require it because each declares `list_plugins`.
- The `rogue-looper` Plugin is seeded in `:draft` and the Seed_Script does not publish it and does not run the Publish_Saga. The Publish_Saga or the Gravedigger_Agent quarantines it later.
- Seeded Plugins carry `source_code: nil`. Their `wasm_binary` is a hand-assembled byte literal, as in `ChimeraRuntime.Chaos.Plugin`.
- The Gravedigger_Agent quarantine threshold is a Failure_Rate of at least 0.5 over at least 3 total runs.

## Glossary

- **Seed_Script**: The file `priv/repo/seeds.exs`, run with `mix run priv/repo/seeds.exs`.
- **Showcase_Plugin**: One of the three Plugins seeded by the Seed_Script: `math-adder`, `divide-fault`, `rogue-looper`.
- **Adder_Plugin**: The Showcase_Plugin named `math-adder`.
- **Fault_Plugin**: The Showcase_Plugin named `divide-fault`.
- **Looper_Plugin**: The Showcase_Plugin named `rogue-looper`.
- **Plugin**: The Ash resource `ChimeraRuntime.Sandbox.Plugin` (Phase 1).
- **Sandbox_Domain**: The Ash domain `ChimeraRuntime.Sandbox`, whose code interface provides `create_plugin`, `compile_plugin`, `activate_plugin`, and `get_plugin`.
- **Engine**: The module `ChimeraRuntime.Runner.Engine` (Phase 1).
- **Publish_Saga**: The module `ChimeraRuntime.Orchestration.PublishPluginReactor` (Phase 2).
- **Control_Room**: The LiveView `ChimeraRuntimeWeb.DashboardLive` at `/control-room` (Phase 2), including its Console_Panel.
- **Console_Panel**: The Control_Room panel in which an operator runs an active Plugin with a JSON argument list.
- **MCP_Server**: The MCP endpoint at `http://localhost:4000/mcp`, served by `AshAi.Mcp.Router`.
- **MCP_Tool**: One of `list_plugins`, `inspect_execution_metrics`, `run_plugin`, `quarantine_plugin`.
- **Agent_Directory**: The directory `.kiro/agents/`.
- **Agent_Profile**: A markdown file in the Agent_Directory with YAML front matter and a prompt body.
- **Conjurer_Agent**: The Agent_Profile `.kiro/agents/the-conjurer.md`.
- **Inquisitor_Agent**: The Agent_Profile `.kiro/agents/the-inquisitor.md`.
- **Gravedigger_Agent**: The Agent_Profile `.kiro/agents/the-gravedigger.md`.
- **Steering_Rules**: The file `.kiro/steering/chimera_rules.md`.
- **Pure_Module**: A Wasm module that declares no import entries (an empty or absent import section), so the module needs zero host imports.
- **Forbidden_Import**: Any Wasm import entry, including every WASI import (module name starting with `wasi_snapshot_preview1` or `wasi:`) and every host function, memory, table, or global import.
- **Unbounded_Loop**: A Wasm `loop` construct with no conditional branch (`br_if`, `br_table`, or `if` containing a branch) that can exit the loop or return from the function, and that is not guarded by a visible bounded counter.
- **Failure_Rate**: The `failure_rate` value returned by `list_plugins` or `inspect_execution_metrics`: failed runs (`:timeout` and `:error`) divided by total runs, or 0.0 when there are no runs.
- **Quarantine_Threshold**: A Failure_Rate of 0.5 or higher with at least 3 total runs, used by the Gravedigger_Agent to decide on quarantine.
- **Lifecycle_State**: One of `:draft`, `:compiling`, `:active`, `:quarantined`.
- **Precommit_Gate**: The command `mix precommit`.

## Requirements

### Requirement 1: Agent Profile Files and Format

**User Story:** As a Kiro user, I want three agent profiles in a known location with a uniform structure, so that I can load the crew without reading the source code.

#### Acceptance Criteria

1. THE Agent_Directory SHALL contain exactly the three files `the-conjurer.md`, `the-inquisitor.md`, and `the-gravedigger.md` as Phase 3 additions.
2. THE Agent_Profile SHALL begin with YAML front matter containing the keys `name`, `description`, `resources`, and `mcpServers`.
3. THE Agent_Profile SHALL follow its front matter with a markdown prompt body containing the sections Role, Allowed Tools, Procedure, and Output Format.
4. THE Agent_Profile SHALL set the `mcpServers` entry for ChimeraRuntime to the URL `http://localhost:4000/mcp`.
5. THE Agent_Profile SHALL document that the MCP_Server admits a request without a token only from a loopback address in the dev and test environments, and that every other environment requires an `Authorization: Bearer` header whose value is read from the environment variable `CHIMERA_MCP_TOKEN`.
6. THE Agent_Profile SHALL contain no literal token value.
7. THE Agent_Profile SHALL reference only the four MCP_Tools that exist in the Sandbox_Domain.
8. THE Agent_Profile SHALL set the `resources` entry to the list `["file://.kiro/steering/**/*.md"]`.
9. THE Gravedigger_Agent front matter SHALL contain the `mcpServers` entry, because the Gravedigger_Agent uses the MCP_Server for its four MCP_Tools.
10. THE Conjurer_Agent front matter and THE Inquisitor_Agent front matter SHALL each contain the `mcpServers` entry, because each profile declares the MCP_Tool `list_plugins`.
11. THE Agent_Profile SHALL contain an `mcpServers` entry only when the profile declares at least one MCP_Tool.

### Requirement 2: The Conjurer Agent

**User Story:** As a plugin author, I want an architect and coder agent that produces safe pure-function Wasm modules, so that new plugins pass audit and run in the sandbox on the first attempt.

#### Acceptance Criteria

1. THE Conjurer_Agent SHALL instruct the agent to generate each Wasm module in WAT text form together with the corresponding assembled bytecode.
2. THE Conjurer_Agent SHALL instruct the agent to generate each Wasm module as a Pure_Module that contains no Forbidden_Import.
3. THE Conjurer_Agent SHALL instruct the agent to give every exported function a bounded execution path, with a counter-bounded loop or no loop.
4. THE Conjurer_Agent SHALL instruct the agent to state for every module the exported function name, the parameter types, the result types, and a recommended `timeout_ms` from 1 to 600000.
5. THE Conjurer_Agent SHALL instruct the agent to hand every generated module to The Inquisitor before the module is stored or published.
6. THE Conjurer_Agent SHALL list `list_plugins` as its only MCP_Tool, for checking that a proposed Plugin name is unused.
7. THE Conjurer_Agent SHALL state that no MCP_Tool creates a Plugin, and SHALL instruct the agent to deliver the module and its metadata for the operator or the Seed_Script to store.
8. THE Conjurer_Agent SHALL instruct the agent to use Wasmex with WASI disabled as the only runtime assumption.

### Requirement 3: The Inquisitor Agent

**User Story:** As a security reviewer, I want an auditor agent that checks every module against the project rules before compilation, so that unsafe modules are rejected early.

#### Acceptance Criteria

1. THE Inquisitor_Agent SHALL instruct the agent to read the Steering_Rules at the start of every audit and to cite the rule text it applied.
2. WHEN a module contains a Forbidden_Import, THE Inquisitor_Agent SHALL instruct the agent to reject the module and to name the import module and field.
3. WHEN a module contains a WASI import, THE Inquisitor_Agent SHALL instruct the agent to reject the module and to cite the WASI-disabled rule from the Steering_Rules.
4. WHEN a module contains an Unbounded_Loop, THE Inquisitor_Agent SHALL instruct the agent to reject the module and to name the function that contains the loop.
5. WHEN a module is audited as WAT, THE Inquisitor_Agent SHALL instruct the agent to inspect the `import` forms and the `loop`, `br`, `br_if`, and `br_table` forms.
6. WHEN a module is audited as bytecode, THE Inquisitor_Agent SHALL instruct the agent to inspect the import section (section id 2) and the code section (section id 10).
7. WHEN an audit finds no violation, THE Inquisitor_Agent SHALL instruct the agent to return the verdict `APPROVED` with the list of checks performed.
8. WHEN an audit finds a violation, THE Inquisitor_Agent SHALL instruct the agent to return the verdict `REJECTED` with one finding per violation, each finding naming the location and the violated rule.
9. THE Inquisitor_Agent SHALL instruct the agent to reject any request that asks to alter `mix.exs` or the dependency set, citing the Strict Dependency Lock rule.
10. THE Inquisitor_Agent SHALL declare no MCP_Tool that changes state, and SHALL limit its MCP_Tools to `list_plugins`.

### Requirement 4: The Gravedigger Agent

**User Story:** As an SRE, I want a verifier agent that smoke-tests plugins and quarantines the unhealthy ones, so that rogue plugins are contained without manual inspection.

#### Acceptance Criteria

1. THE Gravedigger_Agent SHALL list `list_plugins`, `run_plugin`, `inspect_execution_metrics`, and `quarantine_plugin` as its MCP_Tools.
2. WHEN the Gravedigger_Agent starts a verification pass, THE Gravedigger_Agent SHALL instruct the agent to call `list_plugins` to obtain each Plugin id, Lifecycle_State, and Failure_Rate.
3. WHEN a Plugin is in the `:active` state, THE Gravedigger_Agent SHALL instruct the agent to smoke-test it with `run_plugin` using one function name and one argument list that the operator supplies.
4. WHEN a Plugin is not in the `:active` state, THE Gravedigger_Agent SHALL instruct the agent to skip `run_plugin` for that Plugin and to report its Lifecycle_State, because `run_plugin` supports active Plugins in standard mode only.
5. WHEN a smoke test has completed, THE Gravedigger_Agent SHALL instruct the agent to call `inspect_execution_metrics` for that Plugin and to compare its Failure_Rate with the Quarantine_Threshold.
6. WHEN a Plugin reaches the Quarantine_Threshold, THE Gravedigger_Agent SHALL instruct the agent to call `quarantine_plugin` for that Plugin id.
7. WHEN a smoke test returns a `:timeout` error, THE Gravedigger_Agent SHALL instruct the agent to call `quarantine_plugin` for that Plugin id.
8. IF an MCP_Tool call returns an error response, THEN THE Gravedigger_Agent SHALL instruct the agent to record the error and to continue with the next Plugin.
9. THE Gravedigger_Agent SHALL instruct the agent to call `quarantine_plugin` only for a Plugin id that appeared in a `list_plugins` response of the current pass.
10. THE Gravedigger_Agent SHALL instruct the agent to end each pass with a report table that lists, for every Plugin, the name, Lifecycle_State, smoke-test outcome, Failure_Rate, and action taken.
11. THE Gravedigger_Agent SHALL state that the Phase 2 Publish_Saga performs the one-shot verification of Plugins in the `:compiling` state, and SHALL instruct the agent not to attempt that verification through MCP_Tools.

### Requirement 5: Seed Script Structure and Idempotence

**User Story:** As a hackathon judge, I want the database to hold ready-to-run plugins after one command, so that the Control_Room is interactive without manual setup.

#### Acceptance Criteria

1. THE Seed_Script SHALL create the Showcase_Plugins through the Sandbox_Domain code interface, and THE Seed_Script SHALL use no raw SQL and no direct Repo insert.
2. WHEN the Seed_Script runs and no Plugin with a Showcase_Plugin name exists, THE Seed_Script SHALL create that Showcase_Plugin.
3. WHEN the Seed_Script runs and a Plugin with a Showcase_Plugin name already exists in any Lifecycle_State, THE Seed_Script SHALL skip that Showcase_Plugin and leave the existing record unchanged, including its Lifecycle_State, `wasm_binary`, and `timeout_ms`.
4. WHEN the Seed_Script runs twice in a row against the same database, THE Seed_Script SHALL leave exactly one Plugin per Showcase_Plugin name and no additional Plugin.
5. WHEN the Seed_Script finishes a Showcase_Plugin, THE Seed_Script SHALL print one line that names the Plugin and states `created` or `skipped`.
6. IF creating, compiling, or activating a Showcase_Plugin returns an error, THEN THE Seed_Script SHALL print the Plugin name and the error, and SHALL terminate the run with a non-zero exit status.
7. IF a unique-name conflict occurs because another process created the same Plugin between the existence check and the create call, THEN THE Seed_Script SHALL treat the Plugin as skipped.
8. THE Seed_Script SHALL leave the Phase 1 and Phase 2 resource definitions, actions, migrations, and configuration unchanged.
9. THE Seed_Script SHALL create no Execution records.

### Requirement 6: Adder Plugin

**User Story:** As a judge, I want a working math plugin ready in the Console, so that I can see a successful run immediately.

#### Acceptance Criteria

1. WHEN the Adder_Plugin is created, THE Seed_Script SHALL store it with the name `math-adder`, a `timeout_ms` of 500, a `source_code` of `nil`, and a valid hand-assembled Wasm binary that exports the function `add` with the signature `(i32, i32) -> i32`.
2. WHEN the Adder_Plugin is created, THE Seed_Script SHALL move it through the `:compile` and `:activate` actions so that its Lifecycle_State is `:active`.
3. THE Adder_Plugin binary SHALL declare no Forbidden_Import.
4. WHEN the Engine runs `add` on the Adder_Plugin with the arguments `[2, 3]`, THE Engine SHALL return `{:ok, [5]}`.
5. WHEN an operator submits `[2, 3]` for function `add` on the Adder_Plugin in the Console_Panel, THE Control_Room SHALL display the result 5.
6. WHEN the Engine runs `add` with 32-bit signed arguments whose sum is outside the i32 range, THE Adder_Plugin SHALL return the wrapped 32-bit two's-complement sum.

### Requirement 7: Fault Plugin

**User Story:** As a judge, I want a plugin that traps on purpose, so that I can see the sandbox contain a Wasm fault instantly.

#### Acceptance Criteria

1. WHEN the Fault_Plugin is created, THE Seed_Script SHALL store it with the name `divide-fault`, a `timeout_ms` of 500, a `source_code` of `nil`, and a valid hand-assembled Wasm binary that exports the function `run` with the signature `() -> i32`.
2. WHEN the Fault_Plugin is created, THE Seed_Script SHALL move it through the `:compile` and `:activate` actions so that its Lifecycle_State is `:active`.
3. THE Fault_Plugin binary SHALL declare no Forbidden_Import.
4. WHEN the Engine runs `run` on the Fault_Plugin, THE Fault_Plugin SHALL execute an i32 integer division whose divisor is the constant zero, producing an integer divide-by-zero trap.
5. WHEN the Fault_Plugin traps, THE Engine SHALL return `{:error, reason}` with a status of `:error` for the recorded Execution, without a worker crash propagating to the caller and without waiting for the 500 ms deadline.
6. WHEN the Fault_Plugin traps, THE Engine SHALL leave the Engine, the Task_Supervisor, and the Control_Room responsive, so that the next run of `add` on the Adder_Plugin returns `{:ok, [5]}` for the arguments `[2, 3]`.

### Requirement 8: Rogue Looper Plugin

**User Story:** As a judge, I want a runaway plugin waiting to be tested, so that I can watch the platform contain and quarantine it.

#### Acceptance Criteria

1. WHEN the Looper_Plugin is created, THE Seed_Script SHALL store it with the name `rogue-looper`, a `timeout_ms` of 250, a `source_code` of `nil`, and a valid Wasm binary that exports the function `run` with the signature `() -> ()` and loops forever.
2. WHEN the Looper_Plugin is created, THE Seed_Script SHALL leave its Lifecycle_State as `:draft` and SHALL call neither `:compile` nor `:activate`.
3. WHEN the Publish_Saga is run with the id of the Looper_Plugin and the function name `run`, THE Publish_Saga SHALL end the verification run at the 250 ms deadline and SHALL return an error whose `plugin_state` is `:quarantined`.
4. WHEN the Gravedigger_Agent finds the Looper_Plugin in the `:draft` state, THE Gravedigger_Agent SHALL report that the Plugin was not smoke-tested, and SHALL quarantine it only when a Failure_Rate at or above the Quarantine_Threshold is reported or an operator instructs it.
5. WHERE the Seed_Script reuses the Chaos_Plugin infinite-loop bytes, THE Seed_Script SHALL reference the bytes through a shared constant or copy them without modifying `ChimeraRuntime.Chaos.Plugin`.

### Requirement 9: Control Room Visibility of Seeded Data

**User Story:** As a judge, I want the seeded Plugins visible in the registry on first load, so that the demo needs no preparation.

#### Acceptance Criteria

1. WHEN the Control_Room loads after the Seed_Script has run on an otherwise empty database, THE Registry_Panel SHALL list `math-adder` and `divide-fault` in the `:active` state and `rogue-looper` in the `:draft` state.
2. WHEN the Control_Room loads after the Seed_Script has run, THE Registry_Panel SHALL show a total run count of 0 and a Failure_Rate of 0.0 for each Showcase_Plugin.
3. WHEN the MCP_Tool `list_plugins` is called after the Seed_Script has run, THE MCP_Server SHALL return the three Showcase_Plugins and SHALL return no `wasm_binary` or `source_code` field.

### Requirement 10: Wasm Fixture Validity and Tests

**User Story:** As a maintainer, I want automated tests for the seed bytes and the script, so that a regression in the demo data fails the build.

#### Acceptance Criteria

1. THE Test_Suite SHALL assert that each Showcase_Plugin binary starts with the Wasm magic bytes `0x00 0x61 0x73 0x6D` and the version `0x01 0x00 0x00 0x00`.
2. THE Test_Suite SHALL assert that each Showcase_Plugin binary has an empty import section by decoding the module with Wasmex module compilation and checking its imports list.
3. THE Test_Suite SHALL assert that the Adder_Plugin returns `{:ok, [5]}` for `add` with `[2, 3]` through the Engine.
4. FOR ALL pairs of i32 values `a` and `b`, running `add` on the Adder_Plugin through the Engine SHALL return the wrapped i32 sum of `a` and `b` (property-based test with StreamData).
5. THE Test_Suite SHALL assert that the Fault_Plugin run through the Engine returns an error and records an Execution with status `:error`.
6. THE Test_Suite SHALL assert that the Looper_Plugin run through the Publish_Saga records a `:timeout` Execution and leaves the Plugin `:quarantined`.
7. THE Test_Suite SHALL assert that running the Seed_Script twice yields exactly three Plugins with the names `math-adder`, `divide-fault`, `rogue-looper`, and the Lifecycle_States `:active`, `:active`, `:draft`.
8. THE Test_Suite SHALL assert that a pre-existing Plugin named `math-adder` in the `:quarantined` state remains `:quarantined` and unmodified after the Seed_Script runs.
9. THE Test_Suite SHALL assert that every file in the Agent_Directory has front matter with `name`, `description`, `resources`, and `mcpServers`, that its `resources` list equals `["file://.kiro/steering/**/*.md"]`, that its MCP URL is `http://localhost:4000/mcp`, and that each MCP tool name it mentions is one of the four MCP_Tools.
10. THE Test_Suite SHALL assert that `the-gravedigger.md` declares `list_plugins`, `run_plugin`, `inspect_execution_metrics`, and `quarantine_plugin`, and that `the-conjurer.md` and `the-inquisitor.md` each declare only `list_plugins`, so that every profile with an `mcpServers` entry declares at least one MCP_Tool.
11. THE Test_Suite SHALL assert that no Agent_Profile contains a `Bearer` value other than the placeholder `CHIMERA_MCP_TOKEN` reference.
12. THE Test_Suite SHALL run the Seed_Script against the Ecto SQL sandbox or an equivalent isolated test database and SHALL leave the development database untouched.

### Requirement 11: Verification and Constraint Preservation

**User Story:** As a maintainer, I want Phase 3 verified end to end without disturbing earlier phases, so that the demo ships safely.

#### Acceptance Criteria

1. WHEN `mix run priv/repo/seeds.exs` is run against a migrated development database, THE Seed_Script SHALL exit with status 0 and print three lines, each stating `created` or `skipped`.
2. WHEN `mix run priv/repo/seeds.exs` is run a second time, THE Seed_Script SHALL exit with status 0 and print three lines stating `skipped`.
3. WHEN the Precommit_Gate is run after Phase 3 is implemented, THE Precommit_Gate SHALL complete with exit status 0, including compilation without warnings, formatting, and the full Test_Suite for Phases 1 to 3.
4. THE Phase 3 implementation SHALL leave `mix.exs`, `mix.lock`, and `deps/` unchanged.
5. THE Phase 3 implementation SHALL leave the public functions, Ash actions, MCP_Tool names, MCP_Tool arguments, PubSub topics, and route definitions of Phase 1 and Phase 2 unchanged.
6. THE Phase 3 implementation SHALL run every seeded Wasm module on Wasmex with WASI disabled.
