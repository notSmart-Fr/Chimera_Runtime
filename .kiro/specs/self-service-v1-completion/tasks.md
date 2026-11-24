# Implementation Plan: Self-Service v1 Completion

## Overview

Implementation language: Elixir (Phoenix, Ash, Wasmex). The plan builds the pure compiler wrapper first, then the `WatSubmission` pipeline, then the three adapters (MCP `publish_plugin`, Run API, Control Room Deploy panel), then the agent profiles. Each step builds on the previous one and ends wired into the router, domain, or LiveView.

Constraints for every task:
- Do not add, remove, or alter any dependency in `mix.exs` or `mix.lock`. Wasmex with WASI disabled stays the only runtime.
- Property tests use `StreamData` through `ExUnitProperties` with `max_runs: 100` or higher, one test per property, tagged `# Feature: self-service-v1-completion, Property N: <title>`. Database-backed tests use `async: false` and the existing `retry/1` helper.
- New test files use distinct names so tasks in the same wave never write the same file.

## Tasks

- [x] 1. Implement the WAT compiler wrapper
  - [x] 1.1 Create `ChimeraRuntime.Sandbox.WatCompiler` in `lib/chimera_runtime/sandbox/wat_compiler.ex`
    - `compile/1` for binaries calls `Wasmex.Wat.to_wasm/1` once inside rescue/catch and returns `{:ok, wasm}` unmodified or `{:error, describe_error(term)}`
    - `compile/1` for non-binaries returns `{:error, "WAT source must be a string"}` without calling the NIF
    - `describe_error/1` is pure and total: trims printable binaries, uses `inspect(term, limit: 20, printable_limit: 500)` for other terms, cuts to 500 characters, and maps blank results to `"WAT compilation failed"`
    - _Requirements: 1.1, 1.2, 1.3, 1.4, 1.5, 1.6_

  - [x] 1.2 Write property test for compilation output
    - File: `test/chimera_runtime/sandbox/wat_compiler_output_property_test.exs`
    - **Property 1: Compilation preserves the Wasmex output and yields a valid header**
    - **Validates: Requirements 1.2, 1.5**

  - [x] 1.3 Write property test for compiler error text
    - File: `test/chimera_runtime/sandbox/wat_compiler_error_property_test.exs`
    - **Property 2: Compiler errors are always non-empty printable text**
    - **Validates: Requirements 1.3**

  - [x] 1.4 Write unit tests for `WatCompiler`
    - File: `test/chimera_runtime/sandbox/wat_compiler_test.exs`
    - Valid module returns a non-empty binary; malformed module returns `{:error, reason}`; empty string returns `{:error, reason}` without raising; non-binary input does not reach the NIF
    - _Requirements: 1.3, 1.4, 8.1_

- [x] 2. Implement the WAT submission pipeline
  - [x] 2.1 Create `ChimeraRuntime.Sandbox.WatSubmission` and `Outcome` in `lib/chimera_runtime/sandbox/wat_submission.ex`
    - `submit/1` returns `{:ok, success} | {:error, failure}`; `run/1` returns `%Outcome{result:, plugin_id:}`; neither raises, exits, or throws
    - Check order: WAT type, empty, size (1,048,576 bytes), compile, name (1 to 255 characters), verification (`function_name` 1 to 255 bytes, `args` list of 0 to 64), `timeout_ms` (nil or 1 to 600,000)
    - `create_draft/1` uses the `creator` seam (default `&Sandbox.create_plugin/1`), omits `timeout_ms` when nil so the default of 500 applies, and maps the `unique_name` error to `%{stage: :store, reason: :name_taken, field: :name}` and other errors to `:store_failed`
    - `safe_publish/3` uses the `publisher` seam (default `&PublishPluginReactor.publish/3`) exactly once inside try/rescue/catch; passes `{:ok, _}` and `{:error, failure}` through unchanged; converts raises, exits, throws, and other returns to a `{:unexpected, text}` verify failure with the re-read plugin state
    - Read seams from `Application.get_env(:chimera_runtime, ChimeraRuntime.Sandbox.WatSubmission, [])`
    - _Requirements: 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 4.1, 4.2, 4.3, 4.7_

  - [x] 2.2 Create `ChimeraRuntime.Sandbox.WatSubmission.Failure` in `lib/chimera_runtime/sandbox/wat_submission/failure.ex`
    - `cause/1` maps saga reasons to `:trap`, `:timeout`, `:missing_export`, `:unsatisfied_import`, `:compile_error`, `:unexpected_saga_failure`, `:publish_in_progress`, or `:verification_failed`; submission failures use their `reason`
    - `describe/1` returns `%{stage, field, cause, message}` with a message of at most 300 characters that never contains Wasm bytes or source text
    - _Requirements: 4.4, 4.5, 4.6, 4.7, 6.6, 6.7_

  - [x] 2.3 Write property test for non-binary WAT
    - File: `test/chimera_runtime/sandbox/wat_submission_invalid_wat_property_test.exs`
    - **Property 3: Non-binary WAT is rejected before any work**
    - **Validates: Requirements 1.4, 2.1**

  - [x] 2.4 Write property test for oversize WAT
    - File: `test/chimera_runtime/sandbox/wat_submission_oversize_property_test.exs`
    - **Property 4: Oversize WAT is rejected without compiling**
    - **Validates: Requirements 2.3, 8.5**

  - [x] 2.5 Write property test for check ordering
    - File: `test/chimera_runtime/sandbox/wat_submission_order_property_test.exs`
    - **Property 5: The lowest-numbered failed check is the one reported, and nothing is stored**
    - **Validates: Requirements 2.1, 2.2, 2.5, 2.6, 2.7, 2.8, 2.9**

  - [x] 2.6 Write property test for the stored Plugin
    - File: `test/chimera_runtime/sandbox/wat_submission_stored_plugin_property_test.exs`
    - **Property 6: The stored Plugin matches the submission**
    - **Validates: Requirements 3.1, 3.2, 3.3, 3.6, 4.1**

  - [x] 2.7 Write property test for deterministic compilation
    - File: `test/chimera_runtime/sandbox/wat_submission_determinism_property_test.exs`
    - **Property 7: Compilation is deterministic across submissions**
    - **Validates: Requirements 8.7**

  - [x] 2.8 Write property test for saga failure pass-through
    - File: `test/chimera_runtime/sandbox/wat_submission_passthrough_property_test.exs`
    - **Property 8: Saga failures pass through unchanged**
    - **Validates: Requirements 4.3**

  - [x] 2.9 Write property test for publisher crashes
    - File: `test/chimera_runtime/sandbox/wat_submission_crash_property_test.exs`
    - **Property 9: Publisher crashes never escape**
    - **Validates: Requirements 4.7**

  - [x] 2.10 Write property test for the multiply module
    - File: `test/chimera_runtime/sandbox/wat_submission_multiply_property_test.exs`
    - **Property 10: A submitted multiply module returns the wrapping i32 product**
    - **Validates: Requirements 4.2, 8.6**

  - [x] 2.11 Write unit and integration tests for `WatSubmission` with the real saga
    - File: `test/chimera_runtime/sandbox/wat_submission_test.exs`
    - Success to `:active`; oversize; compile failure; duplicate name with the existing Plugin unchanged; invalid verification arguments; boundaries at 1 byte and exactly 1,048,576 bytes reach the compiler
    - Infinite loop ends `:quarantined` within `timeout_ms` + 2,000 ms; `unreachable` ends `:quarantined` with cause `:trap`; missing export ends `:quarantined` with cause `:missing_export`; store failure through the `creator` seam persists no Plugin
    - _Requirements: 2.4, 3.4, 3.5, 4.4, 4.5, 4.6, 8.2, 8.3, 8.4_

- [x] 3. Checkpoint - Ensure all tests pass
  - Ensure all tests pass, ask the user if questions arise.

- [x] 4. Add the MCP `publish_plugin` tool
  - [x] 4.1 Create the `publish_wat` action implementation `ChimeraRuntime.Sandbox.Plugin.PublishWat` beside `plugin/run.ex`
    - `check_wat/1` is pure: 1 to 49,152 bytes returns `:ok`, otherwise an error with field `:wat`, and it runs before any submission
    - Unwrap `Ash.Union` args with `Plugin.Run.unwrap_args/1`, call `WatSubmission.run/1`, and map the Outcome
    - Success returns a map built from named fields only: `id`, `name`, `state`, `output`
    - Failure returns `Ash.Error.Action.InvalidArgument` with `field:` and a message from `Failure.describe/1`, plus `plugin_id` and `state` when a Plugin was created; wrap in rescue/catch so the action is total
    - _Requirements: 6.2, 6.3, 6.4, 6.5, 6.6, 6.7_

  - [x] 4.2 Register the action, tool, and code interface
    - In `lib/chimera_runtime/sandbox/plugin.ex` add the generic action `:publish_wat` with arguments `name`, `wat` (`trim?: false, allow_empty?: true`), `function_name`, `args` (0 to 64), and optional `timeout_ms` (1 to 600,000)
    - In `lib/chimera_runtime/sandbox.ex` add `tool(:publish_plugin, ...)` and `define :get_plugin_by_name, action: :read, get_by: [:name]`
    - In `lib/chimera_runtime_web/router.ex` add `:publish_plugin` to the `tools:` list of `forward "/mcp"` so exactly five tools are listed
    - _Requirements: 6.1, 6.2, 6.8, 6.9_

  - [x] 4.3 Write property test for the MCP `wat` bound
    - File: `test/chimera_runtime/sandbox/plugin/publish_wat_bound_property_test.exs`
    - **Property 13: The MCP `wat` bound is exactly 1 to 49,152 bytes**
    - **Validates: Requirements 6.2, 6.4, 6.5**

  - [x] 4.4 Write property test for MCP result contents
    - File: `test/chimera_runtime/sandbox/plugin/publish_wat_result_property_test.exs`
    - **Property 14: MCP results never expose bytes or source**
    - **Validates: Requirements 6.6, 6.7**

  - [x] 4.5 Write `publish_plugin` tests through `/mcp`
    - File: `test/chimera_runtime_web/publish_plugin_mcp_test.exs`
    - Five tools listed; success; compile error with no Plugin stored; no `wasm_binary` or `source_code` in results; `wat` of 49,153 bytes returns a tool error naming `wat` with no Plugin stored; `wat` of exactly 49,152 bytes passes argument validation
    - _Requirements: 6.1, 6.3, 6.4, 6.5, 6.6, 6.7, 8.8_

- [x] 5. Add the JSON run endpoint
  - [x] 5.1 Create the pure helpers `ChimeraRuntimeWeb.Api.RunRequest`, `ChimeraRuntimeWeb.Api.RunFailure`, and `ChimeraRuntimeWeb.Api.RunOutput`
    - Files under `lib/chimera_runtime_web/api/`
    - `RunRequest.parse/1` returns `{:ok, %{function_name, args}}` (args default `[]`, at most 64 numbers, `function_name` 1 to 255 bytes) or `{:error, field}`
    - `RunFailure.classify/1` reuses `Plugin.Run.category/1`: timeout gives 504, trap gives 500, not-active gives 409, everything else gives 500 with kind `"error"`
    - `RunOutput.output_json/1` replaces NaN and infinities with their `inspect/1` string
    - _Requirements: 7.1, 7.2, 7.6, 7.7_

  - [x] 5.2 Create `ChimeraRuntimeWeb.Plugs.ApiJsonBody` plug and place it before `Plug.Parsers`
    - Files: `lib/chimera_runtime_web/plugs/api_json_body.ex` and `lib/chimera_runtime_web/endpoint.ex`
    - Active only for `POST /api/plugins/:name/run`; reads at most 65,536 bytes; sets `body_params` to the decoded map, or `%{}` plus `conn.private[:api_body_error] = :invalid_json` for invalid JSON, non-object JSON, or a failed read; never raises and never responds
    - _Requirements: 7.6, 7.8_

  - [x] 5.3 Create `ChimeraRuntimeWeb.PluginRunController` and the router entry
    - Files: `lib/chimera_runtime_web/controllers/plugin_run_controller.ex` and `lib/chimera_runtime_web/router.ex`
    - Add pipeline `:plugin_run_api` with `McpGuard` only, and `post "/plugins/:name/run"` in scope `/api`
    - Flow: body check (422), `RunRequest.parse/1` (422), `get_plugin_by_name` (404), state check (409 with `state`), `RunGuard.check/0` (503), then `Engine.run(plugin, function_name, args, run_mode: :standard)` timed with `System.monotonic_time/0`
    - Success responds 200 `{output, duration_ms}` with `duration_ms >= 0`; Engine failures respond with `RunFailure.classify/1` status and `kind`; every response, including guard rejections, has `content-type: application/json`; no Wasm bytes, source, or Engine error text is echoed; the controller records no Execution itself
    - _Requirements: 7.1, 7.2, 7.3, 7.4, 7.5, 7.6, 7.7, 7.8, 7.9, 7.10_

  - [x] 5.4 Write property test for run request parsing
    - File: `test/chimera_runtime_web/api/run_request_property_test.exs`
    - **Property 15: Run request parsing accepts exactly the valid shapes**
    - **Validates: Requirements 7.1, 7.6**

  - [x] 5.5 Write property test for failure classification
    - File: `test/chimera_runtime_web/api/run_failure_property_test.exs`
    - **Property 16: Engine failures classify to a non-2xx status and a known kind**
    - **Validates: Requirements 7.7**

  - [x] 5.6 Write property test for output encoding
    - File: `test/chimera_runtime_web/api/run_output_property_test.exs`
    - **Property 17: Run output always encodes as JSON**
    - **Validates: Requirements 7.2**

  - [x] 5.7 Write Run API tests with `ConnCase`
    - File: `test/chimera_runtime_web/controllers/plugin_run_controller_test.exs`
    - One test each for 200, 404, 409, 422 (including malformed JSON), 503, and an Engine error; a guard rejection on the new route matches the `/mcp` status and body; `content-type` is JSON in every case; the Execution count changes by exactly one for success and for an Engine error and by zero for 404, 409, 422, and 503
    - _Requirements: 7.2, 7.3, 7.4, 7.5, 7.6, 7.7, 7.8, 7.9, 7.10, 8.9_

- [x] 6. Add the Control Room Deploy panel
  - [x] 6.1 Create `ChimeraRuntimeWeb.ControlRoom.DeployForm` in `lib/chimera_runtime_web/control_room/deploy_form.ex`
    - `defaults/0` (timeout `"500"`), `sample/0`, `apply_sample/1` (replaces only `wat`, `function_name`, `args`), `validate/1`, and `failure_message/1`
    - Sample template exports `multiply (i32, i32) -> i32` with zero imports; `validate/1` uses `ArgsCodec.parse/1` and reports one error per invalid field without raising
    - _Requirements: 5.4, 5.5, 5.7, 5.8_

  - [x] 6.2 Add the `deploy_panel/1` component and the `DashboardLive` wiring
    - Files: `lib/chimera_runtime_web/live/control_room_components.ex` (or the existing components module) and `lib/chimera_runtime_web/live/dashboard_live.ex`
    - Assigns `deploy_open?`, `deploy_form`, `deploy`; events `deploy_toggle`, `deploy_sample`, `deploy_validate`, `deploy_submit`; `start_async(:deploy, ...)` calls `WatSubmission.run/1` once and ignores submits while running
    - `handle_async/3` clauses for success (message with name and output, clear errors, reload active plugins, schedule refresh), error (message naming stage or field, keep values), and exit
    - Panel starts closed, retains values while closed, renders every field with `<.input>`, uses the existing card style, disables submit with a busy indicator, and uses ids `deploy-panel`, `deploy-toggle`, `deploy-form`, `deploy-sample`, `deploy-submit`, `deploy-running`, `deploy-result`
    - Update the `DashboardLive` moduledoc to mention the Deploy button
    - _Requirements: 5.1, 5.2, 5.3, 5.4, 5.6, 5.7, 5.8, 5.9, 5.10, 5.11, 5.12, 5.13_

  - [x] 6.3 Write property test for form validation
    - File: `test/chimera_runtime_web/control_room/deploy_form_validate_property_test.exs`
    - **Property 11: Deploy form validation reports exactly the invalid fields**
    - **Validates: Requirements 5.7, 5.8**

  - [x] 6.4 Write property test for the sample control
    - File: `test/chimera_runtime_web/control_room/deploy_form_sample_property_test.exs`
    - **Property 12: The sample control replaces only the template fields**
    - **Validates: Requirements 5.4**

  - [x] 6.5 Write LiveView tests for the Deploy panel
    - File: `test/chimera_runtime_web/live/dashboard_live_deploy_test.exs`
    - Sample control fills the fields and keeps name and `timeout_ms`; successful deploy with the Plugin stored, listed as `:active`, and selectable in the Console; compile error with no Plugin stored; invalid args with no Plugin stored; toggle and closed-state value retention; busy state; sample template compiles with no imports and the `multiply` export
    - Use `render_async/1` and send `:flush_refresh` to avoid the refresh timer
    - _Requirements: 5.2, 5.3, 5.4, 5.5, 5.7, 5.9, 5.10, 5.11, 5.12, 8.10_

- [x] 7. Update agent profiles and their test
  - [x] 7.1 Edit `.kiro/agents/the-conjurer.md` and `.kiro/agents/the-gravedigger.md`
    - Conjurer: add `publish_plugin` under Allowed Tools, remove the statement that no MCP tool creates or publishes a Plugin, state that The Conjurer may publish only after The Inquisitor returns `APPROVED`, and add the `publish_plugin` result to the handoff output
    - Gravedigger: list five MCP tools including `publish_plugin` for verification runs, and reword the paragraph about `:compiling` plugins so the publish saga is the allowed path
    - Leave `the-inquisitor.md` unchanged
    - _Requirements: 6.10, 6.11, 6.12_

  - [x] 7.2 Update `test/kiro/agent_profiles_test.exs`
    - `@mcp_tools` gains `publish_plugin`; Conjurer declares `["list_plugins", "publish_plugin"]`, Inquisitor `["list_plugins"]`, Gravedigger all five; assert the Conjurer profile mentions `APPROVED` next to `publish_plugin` and the Gravedigger profile mentions `publish_plugin`
    - _Requirements: 6.10, 6.11, 6.12_

- [x] 8. Checkpoint - Ensure all tests pass
  - Ensure all tests pass, ask the user if questions arise.

- [x] 9. Final task: run `mix precommit`
  - Run `mix precommit` and fix every compiler warning, format issue, and test failure until it exits with code 0, zero warnings, and zero test failures
  - Run `git diff --stat mix.exs mix.lock` and confirm there are no changes
  - _Requirements: 1.6, 8.11, 8.12_

## Notes

- Tasks marked with `*` are optional and can be skipped for faster MVP
- Each task references specific requirements for traceability
- Checkpoints ensure incremental validation
- Property tests validate universal correctness properties; unit and LiveView tests validate examples and edge cases
- Requirement 5.13 (`<.input>` and styling) is verified in review; the `mix.exs` constraints (1.6, 8.12) are verified by the diff check in task 9

## Task Dependency Graph

```json
{
  "waves": [
    { "id": 0, "tasks": ["1.1"] },
    { "id": 1, "tasks": ["1.2", "1.3", "1.4", "2.1", "2.2"] },
    { "id": 2, "tasks": ["2.3", "2.4", "2.5", "2.6", "2.7", "2.8", "2.9", "2.10", "2.11"] },
    { "id": 3, "tasks": ["3"] },
    { "id": 4, "tasks": ["4.1", "5.1", "5.2", "6.1", "7.1"] },
    { "id": 5, "tasks": ["4.2", "5.4", "5.5", "5.6", "6.2", "7.2"] },
    { "id": 6, "tasks": ["4.3", "4.4", "4.5", "5.3", "6.3", "6.4", "6.5"] },
    { "id": 7, "tasks": ["5.7"] },
    { "id": 8, "tasks": ["8"] },
    { "id": 9, "tasks": ["9"] }
  ]
}
```
