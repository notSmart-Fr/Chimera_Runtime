# Requirements Document

## Introduction

This feature completes the self-service v1 flow of ChimeraRuntime. A user can submit WebAssembly Text (`.wat`) source, have it compiled to Wasm bytecode, stored as a Plugin, verified by the existing publish saga, and then run, through the Control Room LiveView, the MCP endpoint, and a JSON HTTP endpoint.

Constraints that apply to every requirement:

- `mix.exs` dependencies are not added, removed, or altered. Wasmex with WASI disabled is the only runtime.
- Compilation uses `Wasmex.Wat.to_wasm/1` from the installed wasmex 0.16.0 (`deps/wasmex/lib/wasmex/wat.ex`). It takes one WAT string (binary) and returns `{:ok, wasm_binary}` or `{:error, error}`.
- This spec is self-contained. Section 9 of the external design document is summarized by these requirements, and the external document is not needed to implement them.

Existing behavior reused: `ChimeraRuntime.Sandbox.Plugin` (states `:draft`, `:compiling`, `:active`, `:quarantined`; unique `name`; `source_code` limit 1,048,576 bytes; `wasm_binary` limit 10,485,760 bytes), `ChimeraRuntime.Orchestration.PublishPluginReactor.publish/3`, `ChimeraRuntime.RunGuard.check/0`, `ChimeraRuntime.Runner.Engine`, and the `McpGuard` / `McpLimits` plugs (MCP body cap 65,536 bytes).

## Glossary

- **Sandbox**: The `ChimeraRuntime.Sandbox` Ash domain that stores Plugins and Executions.
- **Plugin**: A stored WebAssembly module record with a lifecycle state.
- **WAT_Compiler**: The Sandbox helper that converts WAT text to Wasm bytes by calling `Wasmex.Wat.to_wasm/1`.
- **WAT_Submission**: The Sandbox action that validates, compiles, stores, and publishes one WAT module.
- **Publish_Reactor**: `ChimeraRuntime.Orchestration.PublishPluginReactor`, whose `publish/3` runs the verification saga.
- **Verification_Call**: The `function_name` and `args` list supplied with a submission, used by the Publish_Reactor to verify the module.
- **Max_WAT_Size**: 1,048,576 bytes (1 MiB).
- **Control_Room**: The LiveView at `/control-room` (`ChimeraRuntimeWeb.DashboardLive`).
- **Deploy_Panel**: The "Deploy New Plugin" panel on the Control_Room.
- **Console**: The Control_Room area that invokes a Plugin function and shows the result.
- **Sample_Template**: The built-in WAT text exporting `multiply(i32, i32) -> i32`.
- **MCP_Endpoint**: The Model Context Protocol server mounted at `/mcp`.
- **Publish_Tool**: The MCP tool `publish_plugin`.
- **Run_API**: The JSON route `POST /api/plugins/:name/run`.
- **Run_Guard**: `ChimeraRuntime.RunGuard`, the concurrent Worker capacity check.
- **Engine**: `ChimeraRuntime.Runner.Engine`, which executes a Plugin function (`Engine.run/4`).
- **Agent_Profiles**: `.kiro/agents/the-conjurer.md` and `.kiro/agents/the-gravedigger.md`.

## Requirements

### Requirement 1: Confirm the Wasmex WAT compilation API

**User Story:** As a developer, I want the exact WAT compilation function of the installed Wasmex confirmed, so that the implementation calls a real API without changing dependencies.

#### Acceptance Criteria

1. THE WAT_Compiler SHALL compile WAT text by calling `Wasmex.Wat.to_wasm/1` as defined in `deps/wasmex/lib/wasmex/wat.ex` of the installed wasmex 0.16.0, passing the WAT text as the only argument.
2. WHEN `Wasmex.Wat.to_wasm/1` returns `{:ok, wasm_binary}`, THE WAT_Compiler SHALL return `{:ok, wasm_binary}` with the binary unmodified.
3. WHEN `Wasmex.Wat.to_wasm/1` returns `{:error, error}`, THE WAT_Compiler SHALL return `{:error, description}`, where `description` is a non-empty printable binary, and SHALL raise no exception.
4. IF the WAT input is not a binary, THEN THE WAT_Compiler SHALL return `{:error, description}` without calling `Wasmex.Wat.to_wasm/1`.
5. WHEN the WAT_Compiler returns `{:ok, wasm_binary}` for a valid module, THE WAT_Compiler SHALL return a `wasm_binary` whose first 4 bytes are `0x00 0x61 0x73 0x6D`.
6. THE implementation SHALL leave the dependency list in `mix.exs` byte-for-byte unchanged and SHALL use Wasmex with WASI disabled as the runtime.

### Requirement 2: Validate and compile submitted WAT

**User Story:** As a user, I want invalid or oversized WAT rejected before anything is stored, so that the Sandbox holds only well-formed modules.

#### Acceptance Criteria

1. IF the submitted WAT is not a binary, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple with reason `:invalid_wat`, store no Plugin, and leave the Sandbox contents unchanged.
2. IF the submitted WAT is a binary of 0 bytes, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple with reason `:empty_wat`, store no Plugin, and leave the Sandbox contents unchanged.
3. IF the byte size of the submitted WAT is greater than Max_WAT_Size, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple with reason `:wat_too_large` without calling the WAT_Compiler, store no Plugin, and leave the Sandbox contents unchanged.
4. WHEN the byte size of the submitted WAT is from 1 byte up to and including Max_WAT_Size, THE WAT_Submission SHALL pass the WAT to the WAT_Compiler.
5. IF the WAT_Compiler returns an error, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple with reason `:compile_failed`, store no Plugin, and leave the Sandbox contents unchanged.
6. IF the Plugin name is missing, is not a string, is empty, or is longer than 255 characters, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple that identifies the `name` field, store no Plugin, and leave the Sandbox contents unchanged.
7. IF the Verification_Call `function_name` is not a string of 1 to 255 bytes, or `args` is not a list of 0 to 64 elements, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple with reason `:invalid_verification`, store no Plugin, and leave the Sandbox contents unchanged.
8. IF `timeout_ms` is supplied and is not an integer from 1 to 600000, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple that identifies the `timeout_ms` field, store no Plugin, and leave the Sandbox contents unchanged.
9. IF more than one of criteria 1 to 8 fails for the same submission, THEN THE WAT_Submission SHALL return exactly one `{:error, _}` tuple that reports the failure of the lowest-numbered failed criterion.

### Requirement 3: Store the Plugin as a draft

**User Story:** As a user, I want the source and the compiled bytecode stored together, so that the Plugin can be inspected and run later.

#### Acceptance Criteria

1. WHEN compilation succeeds, THE WAT_Submission SHALL create exactly one Plugin in state `:draft` with `source_code` byte-for-byte equal to the submitted WAT and `wasm_binary` equal to the non-empty compiled bytes, and SHALL return `{:ok, plugin}`.
2. WHEN `timeout_ms` is not supplied, THE WAT_Submission SHALL create the Plugin with `timeout_ms` set to 500.
3. WHEN `timeout_ms` is supplied as an integer from 1 to 600000, THE WAT_Submission SHALL create the Plugin with `timeout_ms` set to the supplied value.
4. IF a Plugin with the same name already exists, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple that identifies the `name` field as already taken, create no second Plugin, and leave the existing Plugin unchanged.
5. IF storing the Plugin fails for any reason other than a duplicate name, THEN THE WAT_Submission SHALL return an `{:error, _}` tuple and persist no partial Plugin.
6. THE WAT_Submission SHALL execute no WebAssembly function before the Plugin has been created.

### Requirement 4: Publish through the saga and auto-quarantine

**User Story:** As an operator, I want every submitted module verified by the existing saga, so that only modules that run correctly become active and rogue modules are isolated automatically.

#### Acceptance Criteria

1. WHEN the Plugin has been created in `:draft`, THE WAT_Submission SHALL call `Publish_Reactor.publish/3` exactly once, with the new Plugin id, the Verification_Call `function_name`, and the Verification_Call `args`.
2. WHEN `Publish_Reactor.publish/3` returns `{:ok, result}`, THE WAT_Submission SHALL return `{:ok, result}`, where `result` contains the Plugin in state `:active` and the verification output, and the persisted Plugin state SHALL be `:active`.
3. IF `Publish_Reactor.publish/3` returns `{:error, failure}`, THEN THE WAT_Submission SHALL return `{:error, failure}` unchanged and retain the Plugin, readable by id in the state the saga left it.
4. WHEN a submitted module traps during verification, THE WAT_Submission SHALL leave the Plugin in state `:quarantined` and SHALL return a failure that identifies the cause as a trap.
5. WHEN a submitted module exceeds its `timeout_ms` during verification (for example an infinite loop), THE WAT_Submission SHALL leave the Plugin in state `:quarantined` and SHALL return a failure that identifies the cause as a timeout, with total elapsed time from the `publish/3` call to the result of at most `timeout_ms` + 2000 ms.
6. WHEN a submitted module does not export the verification function named by the Verification_Call, THE WAT_Submission SHALL leave the Plugin in state `:quarantined` and SHALL return a failure that identifies the cause as a missing export.
7. THE WAT_Submission SHALL raise, exit, or throw nothing to its caller, and WHEN `Publish_Reactor.publish/3` raises or exits, THE WAT_Submission SHALL return `{:error, failure}` that identifies an unexpected saga failure and leave the Plugin readable by id.

### Requirement 5: Deploy New Plugin panel

**User Story:** As a user, I want a form on the Control Room to deploy a `.wat` plugin, so that I can publish and run it without leaving the browser.

#### Acceptance Criteria

1. THE Control_Room SHALL display a Deploy_Panel that contains fields for Plugin name, WAT source, verification function name, verification args as JSON, and `timeout_ms`.
2. THE Deploy_Panel SHALL start in the closed state and SHALL toggle between open and closed with one control.
3. WHILE the Deploy_Panel is closed, THE Deploy_Panel SHALL hide its fields and retain the values already entered.
4. WHEN the user activates the sample control, THE Deploy_Panel SHALL replace the WAT source with the Sample_Template, the function name with `multiply`, and the args with `[6, 7]`, and SHALL leave the name and `timeout_ms` values unchanged.
5. THE Sample_Template SHALL declare zero `import` entries and export `multiply` with parameters `(i32, i32)` and result `(i32)`.
6. WHEN the user submits the Deploy_Panel form with valid values, THE Control_Room SHALL call the WAT_Submission exactly once with the form values and the parsed args.
7. IF the args field is not valid JSON, or is valid JSON that is not an array, THEN THE Deploy_Panel SHALL show an error beside the args field, make zero WAT_Submission calls, and keep the entered values.
8. IF the name, the WAT source, or the function name is empty after trimming whitespace, or `timeout_ms` is not an integer from 1 to 600000, THEN THE Deploy_Panel SHALL show an error beside each invalid field, make zero WAT_Submission calls, and keep the entered values.
9. WHEN the WAT_Submission returns `{:ok, _}`, THE Control_Room SHALL show a success message that includes the Plugin name and the verification output, list the Plugin in state `:active` without a page reload, and clear all field errors.
10. WHEN the WAT_Submission returns `{:error, _}`, THE Control_Room SHALL show an error message that names the failing stage or field, keep the entered values, and list no new `:active` Plugin.
11. WHEN a Plugin becomes `:active` through the Deploy_Panel, THE Console SHALL offer that Plugin for selection and invoke it with the existing Console controls.
12. WHILE a WAT_Submission is in progress, THE Deploy_Panel SHALL disable the submit control, show a busy indicator, and ignore further submit events.
13. THE Deploy_Panel SHALL render every field with the `<.input>` component and the existing Control_Room visual style.

### Requirement 6: MCP `publish_plugin` tool

**User Story:** As an AI agent operator, I want a `publish_plugin` MCP tool, so that agents can submit WAT modules over MCP.

#### Acceptance Criteria

1. THE MCP_Endpoint SHALL list exactly five tools: `list_plugins`, `inspect_execution_metrics`, `run_plugin`, `quarantine_plugin`, and `publish_plugin`.
2. THE Publish_Tool SHALL accept the arguments `name` (string of 1 to 255 characters), `wat` (string of 1 to 49,152 bytes (48 KiB), so that the request fits inside the 65,536-byte McpGuard body limit), `function_name` (string of 1 to 255 bytes), `args` (list of 0 to 64 elements), and optional `timeout_ms` (integer from 1 to 600000).
3. WHEN the Publish_Tool is called with valid arguments, THE Publish_Tool SHALL run the WAT_Submission and return the Plugin id, name, final state, and verification output.
4. IF an argument is missing or outside the bounds in criterion 2, THEN THE Publish_Tool SHALL return an MCP tool error that names the field, run no WAT_Submission, and create no Plugin.
5. IF the `wat` argument of the Publish_Tool is larger than 49,152 bytes, THEN THE Publish_Tool SHALL return an MCP tool error that names the `wat` field, run no WAT_Submission, and create no Plugin. Direct UI or Elixir submission keeps the Max_WAT_Size limit of 1,048,576 bytes.
6. IF the WAT_Submission returns an error, THEN THE Publish_Tool SHALL return an MCP tool error that contains the stage or field and a message, and contains no Wasm bytes.
7. THE Publish_Tool SHALL return no `wasm_binary` and no `source_code` in any success or error result.
8. THE MCP_Endpoint SHALL pass every request through the `McpGuard` and `McpLimits` plugs before the tool runs.
9. IF an MCP request body exceeds 65,536 bytes, THEN THE MCP_Endpoint SHALL reject the request with HTTP 413 and invoke no tool.
10. WHEN the Publish_Tool is added, THE Agent_Profiles SHALL list `publish_plugin` under Allowed Tools for the agent roles that may call it, and SHALL remove the statement that no MCP tool creates or publishes a Plugin.
11. THE `the-conjurer.md` profile SHALL state that The Conjurer may publish a Plugin only after The Inquisitor returns `APPROVED`.
12. THE `the-gravedigger.md` profile SHALL grant The Gravedigger `publish_plugin` for verification runs.

### Requirement 7: JSON run endpoint

**User Story:** As an API client, I want to run an active plugin by name over HTTP, so that I can call plugins without MCP or the browser.

#### Acceptance Criteria

1. THE Run_API SHALL accept `POST /api/plugins/:name/run` with a JSON body containing `function_name` and optional `args` (default `[]`).
2. WHEN the named Plugin exists, is in state `:active`, and Run_Guard returns `:ok`, THE Run_API SHALL call `Engine.run/4` and respond with HTTP 200 and a JSON body containing `output` and `duration_ms`, where `duration_ms` is a non-negative integer.
3. IF no Plugin has the given name, THEN THE Run_API SHALL respond with HTTP 404 and a JSON error body stating that the plugin was not found, and SHALL NOT call the Engine.
4. IF the named Plugin is not in state `:active`, THEN THE Run_API SHALL respond with HTTP 409 and a JSON error body that contains the current state, and SHALL NOT call the Engine.
5. IF Run_Guard returns `{:error, :busy}`, THEN THE Run_API SHALL respond with HTTP 503 and a JSON error body stating that the runtime is busy, and SHALL NOT call the Engine.
6. IF `function_name` is missing or invalid, or `args` is present but is not a list of 0 to 64 numbers, or the body is not valid JSON, THEN THE Run_API SHALL respond with HTTP 422 and a JSON error body that identifies the field, SHALL NOT call the Engine, and SHALL record no Execution.
7. IF the Engine reports a trap, a timeout, or an error, THEN THE Run_API SHALL respond with a non-2xx JSON error body that contains a failure kind field with the value `trap`, `timeout`, or `error`, and SHALL NOT include Wasm bytes.
8. THE Run_API SHALL apply the `McpGuard` rules: loopback requests are allowed in dev and test, and a bearer token is required in prod. THE Run_API SHALL also apply the 64 KiB (65,536-byte) request body limit. IF a `McpGuard` check or the body limit fails, THEN THE Run_API SHALL respond with the same HTTP status and JSON body that the MCP_Endpoint returns for that check, and SHALL NOT call the Engine.
9. THE Run_API SHALL respond with `content-type: application/json` in every case, including 404, 409, 422, 503, guard rejections, and Engine failures.
10. WHEN the Run_API calls the Engine, THE Run_API SHALL record exactly one Execution, including for a trap, a timeout, or an error, using the same fields and code path as the existing `run_plugin` action.

### Requirement 8: Tests and precommit

**User Story:** As a maintainer, I want automated tests and a clean precommit, so that the feature is verified and regressions are caught.

#### Acceptance Criteria

1. THE test suite SHALL include WAT_Compiler unit tests for a valid module (returns a non-empty binary), a malformed module (returns `{:error, reason}`), and an empty string (returns `{:error, reason}` without raising).
2. THE test suite SHALL include one WAT_Submission unit test for each of: success to `:active`; oversize WAT returning `:wat_too_large` with no Plugin; compile failure with no Plugin; duplicate name with the existing Plugin unchanged; invalid verification arguments with no Plugin.
3. THE test suite SHALL include a test that submits a module with an infinite loop and asserts the Plugin ends in `:quarantined` within the engine timeout.
4. THE test suite SHALL include a test that submits a module that traps with `unreachable` and asserts the Plugin ends in `:quarantined`.
5. THE test suite SHALL include a property test, run for at least 100 iterations: FOR ALL generated WAT byte sizes above Max_WAT_Size, THE WAT_Submission SHALL return `:wat_too_large` and store no Plugin.
6. THE test suite SHALL include a property test, run for at least 100 iterations: FOR ALL i32 pairs `(a, b)` over the full range -2147483648 to 2147483647, a submitted `multiply` module SHALL return the i32 wrapping product of `a` and `b`.
7. THE test suite SHALL include a property test, run for at least 100 iterations: FOR ALL valid WAT modules from a generator, submitting the same source twice under different names SHALL produce byte-identical `wasm_binary` values.
8. THE test suite SHALL include one Publish_Tool test through `/mcp` for each of: success; compile error with no Plugin stored; absence of `wasm_binary` and `source_code` in the result; a `wat` argument of 49,153 bytes returning a tool error that names the `wat` field with no Plugin stored; a `wat` argument of exactly 49,152 bytes passing argument validation.
9. THE test suite SHALL include one Run_API test for each of the 200, 404, 409, 422, and 503 responses, and one test for an Engine error.
10. THE test suite SHALL include one LiveView test of the Deploy_Panel for each of: the sample control; a successful deploy with the Plugin stored; a compile error with no Plugin stored; an invalid args field with no Plugin stored.
11. WHEN all changes are complete, THE implementation SHALL pass `mix precommit` with exit code 0, zero compiler warnings, and zero test failures.
12. THE implementation SHALL add, remove, or modify no dependency entry in `mix.exs`.
