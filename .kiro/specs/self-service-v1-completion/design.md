# Design Document

## Overview

This feature closes the self-service v1 loop. A user submits WebAssembly Text (WAT). The system compiles it with `Wasmex.Wat.to_wasm/1`, stores a `:draft` Plugin, runs the existing `PublishPluginReactor.publish/3` saga to verify it, and exposes the result through three entry points: the Control Room Deploy panel, the MCP tool `publish_plugin`, and a JSON route `POST /api/plugins/:name/run` for running active plugins.

The design adds one core module that owns the submission pipeline (`WatSubmission`) and thin adapters around it. It reuses, without changes: the Plugin state machine, `PublishPluginReactor`, `Runner.Engine`, `RunGuard`, `McpGuard`, and the Cinder/PubSub refresh in `DashboardLive`.

No `mix.exs` change is needed. `stream_data` (property tests) and `wasmex` (WAT compiler) are already listed. Wasmex with WASI disabled stays the only runtime.

### Research findings that shape the design

| Finding | Source | Design consequence |
|---|---|---|
| `Wasmex.Wat.to_wasm/1` returns `{:ok, wasm}` or `{:error, error}`; the error term is whatever the NIF returned, not guaranteed to be a binary. | `deps/wasmex/lib/wasmex/wat.ex` | `WatCompiler` normalizes any error term into a non-empty printable binary and rescues NIF raises. |
| `publish/3` never raises, but the saga failure map has no plugin id (`%{stage, reason, plugin_state, compensation}`). | `orchestration/publish_plugin_reactor.ex` | Requirement 4.3 says the failure is returned unchanged, so the plugin id travels beside the result, not inside it (see `Outcome`). |
| Verify-stage failures carry the Worker reason: `{:trap, _}`, `:timeout`, `{:fuel_exhausted, _}`, `{:missing_export, name}`, `{:unsatisfied_import, _}`. Compensation quarantines the plugin. | `runner/worker.ex`, `orchestration/result.ex`, `steps/begin_compile.ex` | Auto-quarantine (4.4 to 4.6) needs no new code. A pure classifier maps reasons to `:trap`, `:timeout`, `:missing_export`. |
| `Plug.Parsers` runs in the endpoint before the router. Invalid JSON raises `Plug.Parsers.ParseError` (HTTP 400) before any controller or `McpGuard` runs. A request whose `body_params` is already a map skips parsing (second `call/2` clause). | `lib/chimera_runtime_web/endpoint.ex`, `deps/plug/lib/plug/parsers.ex` | Requirement 7.6 needs HTTP 422 for malformed JSON, so a small plug before `Plug.Parsers` pre-parses `/api/plugins/:name/run` bodies without raising. |
| AshAi renders a generic-action error as `"<field>: <message>"` when the Ash error has a `field`, and replaces unknown error structs with a generic "unexpected error" text. | `deps/ash_ai/lib/ash_ai/tool/errors.ex` | The MCP wrapper returns `Ash.Error.Action.InvalidArgument` with `field:` and a bounded message, as `Plugin.Run` already does. |
| Ash `:string` arguments trim and drop empty strings by default. | Ash string type | The `wat` argument sets `trim?: false, allow_empty?: true` so the byte-exact source reaches the pipeline, and bounds are checked by the implementation (bytes, not graphemes). |
| `Plugin.Run.category/1` is public (`@doc false`) and maps Engine reasons to `"timeout"`, `"trap"`, `"not_active"`, `"error"`. | `sandbox/plugin/run.ex` | `RunFailure` reuses it so MCP `run_plugin` and the Run API classify failures identically. |
| `DashboardLive` already subscribes to `sandbox:plugins` and reloads the active selector and the Cinder registry on `plugin_changed`. `Plugin` publishes on `:create`, `:compile`, `:activate`, `:quarantine`. | `live/dashboard_live.ex`, `sandbox/plugin.ex` | A deployed plugin shows up without a page reload through the existing path. The Deploy handler also forces a reload on completion so the UI does not rely on event timing. |

## Architecture

```mermaid
flowchart LR
  subgraph Web
    UI[DashboardLive<br/>Deploy panel] --> DF[DeployForm<br/>pure validation]
    MCP[/mcp router<br/>McpGuard, McpLimits/] --> PW[Plugin.PublishWat<br/>generic action]
    API[/api/plugins/:name/run<br/>McpGuard/] --> RC[PluginRunController]
    JB[ApiJsonBody plug<br/>before Plug.Parsers] -.-> API
  end
  DF --> WS
  PW --> WS
  subgraph Sandbox
    WS[WatSubmission.run/1] --> WC[WatCompiler]
    WC --> W[Wasmex.Wat.to_wasm/1]
    WS --> PL[(Plugin :create<br/>state :draft)]
    WS --> PR[PublishPluginReactor.publish/3]
  end
  PR --> E[Runner.Engine<br/>run_mode: :verification]
  RC --> RG[RunGuard.check/0] --> E2[Runner.Engine.run/4<br/>:standard]
  E --> X[(Execution)]
  E2 --> X
```

### Submission sequence

```mermaid
sequenceDiagram
  participant C as Caller (UI / MCP)
  participant S as WatSubmission
  participant K as WatCompiler
  participant P as Plugin (Ash)
  participant R as PublishPluginReactor
  C->>S: run(params)
  S->>S: check wat (criteria 1-3)
  S->>K: compile(wat)  (criterion 5)
  K-->>S: {:ok, wasm} | {:error, text}
  S->>S: check name, verification, timeout (6-8)
  S->>P: create(name, source_code, wasm_binary, timeout_ms)
  P-->>S: {:ok, draft} | {:error, e}
  S->>R: publish(plugin.id, function_name, args)
  R-->>S: {:ok, %{plugin, verification}} | {:error, failure}
  S-->>C: Outcome{result, plugin_id}
```

### Design decisions

1. **One pipeline, three adapters.** `WatSubmission` holds all rules. The UI, the MCP action, and tests call it. Each adapter only adds its own bounds (the MCP 48 KiB `wat` cap, the form's string parsing).
2. **Check order follows the requirement numbering.** Requirement 2.9 says the lowest-numbered failed criterion wins, and criterion 5 (compile) comes before 6 to 8 (name, verification, timeout). So the pipeline runs checks 1 to 3, compiles, then checks 6 to 8. Compiling is pure and stores nothing, so an invalid name with an invalid WAT reports `:compile_failed`.
3. **`submit/1` returns the saga failure unchanged; `run/1` adds the plugin id.** `submit/1` is the spec's `{:ok, result} | {:error, failure}`. `run/1` returns `%Outcome{result, plugin_id}` for callers that must tell the user which plugin to inspect after a quarantine.
4. **Test seams follow the existing convention.** `Steps.Verify` reads `verification_runner` and `BeginCompile` reads `quarantine_fun` from `Application.get_env(:chimera_runtime, ChimeraRuntime.Orchestration, [])`. `WatSubmission` reads `publisher` and `creator` from `Application.get_env(:chimera_runtime, ChimeraRuntime.Sandbox.WatSubmission, [])`, defaulting to `&PublishPluginReactor.publish/3` and `&Sandbox.create_plugin/1`.
5. **Run API pre-parses its own body.** An `ApiJsonBody` plug before `Plug.Parsers` handles only `POST /api/plugins/*/run`. It never raises and never responds. It records a parse problem in `conn.private`, and the controller answers 422 after `McpGuard` has passed.
6. **Run API uses a dedicated pipeline** with `McpGuard` only (no `accepts`, no `McpLimits`). `:api` is not used because `plug :accepts, ["json"]` raises a non-JSON 406 for clients that send another `Accept` header, which would break requirement 7.9.
7. **Check order of the Run API:** body and argument validation (422), plugin lookup (404), state (409), `RunGuard` (503), Engine. Cheap pure checks run first and nothing touches the Engine until all pass.

### Risks and open points

- **Capacity.** The publish saga calls `Engine.run/4` directly and does not consult `RunGuard`, and the Control Room is unauthenticated (documented demo posture). With `timeout_ms` up to 600,000, a burst of deploys with infinite loops can hold Workers for minutes. Requirements do not ask for a guard on publish, so the design does not add one. It is listed here for the maintainer. If wanted, one `RunGuard.check/0` call before `create` in `WatSubmission` returns a `:busy` failure at stage `:validate` without changing any other behavior.
- **MCP request time.** `publish_plugin` blocks its HTTP request for the verification duration, up to `timeout_ms` + 2,000 ms. `run_plugin` caps timeouts at `mcp_max_timeout_ms` (30,000 default). The requirements allow 600,000 for `publish_plugin`, so the design follows the requirements and does not apply that cap.
- **Argument elements.** Requirement 2.7 bounds only the length of `args`. Elements that are not numbers pass submission and fail inside the Engine's verification (the plugin is then quarantined). The UI and the Run API restrict elements to numbers.
- **Component-model WAT.** `Wasmex.Wat.to_wasm/1` can also assemble component WAT. `Module.compile/2` in the Worker rejects it, so the plugin ends `:quarantined` with a `compile_error` cause. No special handling.
- **Race in the Run API.** If a plugin is quarantined between the state check and `Engine.run/4`, the Engine's gate returns `:plugin_not_active` and records no Execution. The API answers 409. Requirement 7.10 holds whenever the Engine reaches the Worker.

## Components and Interfaces

### 1. `ChimeraRuntime.Sandbox.WatCompiler` (new, `lib/chimera_runtime/sandbox/wat_compiler.ex`)

```elixir
@spec compile(term()) :: {:ok, binary()} | {:error, String.t()}
def compile(wat) when is_binary(wat)   # calls Wasmex.Wat.to_wasm(wat) once, rescue/catch around it
def compile(_other)                    # {:error, "WAT source must be a string"} without calling the NIF

@spec describe_error(term()) :: String.t()   # pure, total
```

- `{:ok, wasm}` from Wasmex is returned unmodified.
- `describe_error/1`: a printable binary is trimmed; any other term goes through `inspect(term, limit: 20, printable_limit: 500)`; the result is cut to 500 characters; an empty or blank result becomes `"WAT compilation failed"`.
- A raise or exit from the NIF (for example invalid UTF-8) becomes `{:error, describe_error(...)}`.

### 2. `ChimeraRuntime.Sandbox.WatSubmission` (new, `lib/chimera_runtime/sandbox/wat_submission.ex`)

```elixir
@max_wat_bytes 1_048_576
@default_timeout_ms 500

@type params :: %{optional(:name | :wat | :function_name | :args | :timeout_ms) => term()}
@type success :: %{plugin: Plugin.t(), verification: %{output: term()}}
@type failure :: map()   # validation / store failure (below) or the saga failure, unchanged
defmodule Outcome, do: defstruct [:result, :plugin_id]   # result :: {:ok, success} | {:error, failure}

@spec submit(term()) :: {:ok, success()} | {:error, failure()}
@spec run(term()) :: %Outcome{}
```

Pipeline in `run/1` (total; no raise, exit, or throw escapes):

1. `check_wat/1`: not a binary gives `:invalid_wat`; 0 bytes gives `:empty_wat`; more than `@max_wat_bytes` gives `:wat_too_large`. These never call the compiler.
2. `WatCompiler.compile/1`: error gives `:compile_failed` (stage `:wat_compile`, `detail` is the description).
3. `check_name/1`: binary, trimmed length 1 to 255 characters, otherwise `:invalid_name` with `field: :name`.
4. `check_verification/1`: `function_name` is a binary of 1 to 255 bytes and `args` is a proper list of 0 to 64 elements, otherwise `:invalid_verification` with `field: :function_name` or `:args`.
5. `check_timeout/1`: `nil` (or key absent) is accepted. Otherwise an integer from 1 to 600,000, else `:invalid_timeout` with `field: :timeout_ms`.
6. `create_draft/1`: calls the `creator` seam with `%{name, source_code: wat, wasm_binary, timeout_ms}`. `timeout_ms` is left out of the attributes when it is `nil`, so the attribute default of 500 applies. The Ash error is mapped by `map_store_error/1`: the `unique_name` identity error on `:name` gives `%{stage: :store, reason: :name_taken, field: :name}`; anything else gives `%{stage: :store, reason: :store_failed, field: field_or_nil}`. A single `create` is one SQLite statement, so a failed store leaves no partial record.
7. `safe_publish/3`: calls the `publisher` seam once with `(plugin.id, function_name, args)` inside `try/rescue/catch`. `{:ok, %{plugin:, verification:}}` and `{:error, failure}` pass through unchanged. A raise, exit, throw, or any other return becomes `{:error, %{stage: :verify, reason: {:unexpected, text}, plugin_state: state, compensation: :not_needed}}`, where `state` is re-read by id (`:unknown` if the read fails). This is the same shape the saga itself uses for its own unexpected failures.

Validation failure shape: `%{stage: :validate | :wat_compile | :store, reason: atom, field: atom | nil, detail: String.t() | nil}`. The saga failure keeps its own shape `%{stage: :lock | :preflight | :compile | :verify | :promote, reason:, plugin_state:, compensation:}`. The two stage sets do not overlap (`:wat_compile` is the submission's compile stage, `:compile` is the saga's `:draft -> :compiling` step).

### 3. `ChimeraRuntime.Sandbox.WatSubmission.Failure` (new, same file group)

Pure, total helpers over any failure map. Used by the UI, the MCP action, and the Run API tests.

```elixir
@spec cause(map()) :: atom()
@spec describe(map()) :: %{stage: atom(), field: atom() | nil, cause: atom(), message: String.t()}
```

`cause/1` for saga failures (by `reason`): `{:trap, _}` gives `:trap`; `:timeout` and `{:fuel_exhausted, _}` give `:timeout`; `{:missing_export, _}` gives `:missing_export`; `{:unsatisfied_import, _}` gives `:unsatisfied_import`; `{:compile_error, _}` gives `:compile_error`; `{:unexpected, _}` gives `:unexpected_saga_failure`; `:publish_in_progress` gives `:publish_in_progress`; anything else gives `:verification_failed`. For submission failures the cause is the `reason` atom. `message` names the stage or field, is at most 300 characters, and never contains Wasm bytes or source text.

### 4. Sandbox domain and Plugin resource (edits)

`ChimeraRuntime.Sandbox.Plugin` gains a generic action:

```elixir
action :publish_wat, :map do
  description "Compile WAT source, store it as a Plugin, verify it, and activate it."
  argument :name, :string, allow_nil?: false, constraints: [min_length: 1, max_length: 255, allow_empty?: false]
  argument :wat, :string, allow_nil?: false, constraints: [trim?: false, allow_empty?: true]
  argument :function_name, :string, allow_nil?: false, constraints: [min_length: 1, max_length: 255, allow_empty?: false]
  argument :args, {:array, ChimeraRuntime.Sandbox.Types.WasmNumber}, allow_nil?: false, default: [], constraints: [min_length: 0, max_length: 64]
  argument :timeout_ms, :integer, allow_nil?: true, constraints: [min: 1, max: 600_000]
  run ChimeraRuntime.Sandbox.Plugin.PublishWat
end
```

`ChimeraRuntime.Sandbox.Plugin.PublishWat` (new, beside `plugin/run.ex`) follows `Plugin.Run`:

- `@max_mcp_wat_bytes 49_152`. `check_wat/1` is pure: 1 to 49,152 bytes gives `:ok`, else `{:error, field: :wat, message}`. It runs before any submission, so an oversize `wat` creates no Plugin and runs no pipeline step.
- It unwraps `Ash.Union` args with `Plugin.Run.unwrap_args/1`, calls `WatSubmission.run/1`, and maps the Outcome.
- Success maps to `{:ok, %{"id" => id, "name" => name, "state" => "active", "output" => output}}`. The map is built from named fields only, so `wasm_binary` and `source_code` can never leak.
- Failure maps to `Ash.Error.Action.InvalidArgument.exception(field:, message:)` where `message` comes from `Failure.describe/1` plus, when a plugin was created, `"plugin_id=<id> state=<state>"`. A rescue/catch wrapper makes the action total.

`ChimeraRuntime.Sandbox` (domain) edits:

- New tool: `tool(:publish_plugin, ChimeraRuntime.Sandbox.Plugin, :publish_wat, description: "...", annotations: [read_only_hint: false, open_world_hint: false])`.
- New code interface for the Run API: `define :get_plugin_by_name, action: :read, get_by: [:name]` (the `unique_name` identity guarantees at most one row).

`ChimeraRuntimeWeb.Router` edit: add `:publish_plugin` to the `tools:` list of `forward "/mcp"`. The `:mcp` pipeline already runs `McpGuard` then `McpLimits` before every tool, so requirements 6.8 and 6.9 need no new code.

### 5. Control Room Deploy panel

New pure module `ChimeraRuntimeWeb.ControlRoom.DeployForm` (`lib/chimera_runtime_web/control_room/deploy_form.ex`):

```elixir
@spec defaults() :: %{String.t() => String.t()}   # name "", wat "", function_name "", args "", timeout_ms "500"
@spec sample() :: %{String.t() => String.t()}     # wat: @sample_template, function_name: "multiply", args: "[6, 7]"
@spec apply_sample(map()) :: map()                # merges sample/0; keeps "name" and "timeout_ms"
@spec validate(map()) :: {:ok, WatSubmission.params()} | {:error, keyword({String.t() | atom, String.t()})}
@spec failure_message(map()) :: String.t()
```

- `@sample_template` is:

  ```wat
  (module
    (func (export "multiply") (param i32 i32) (result i32)
      local.get 0
      local.get 1
      i32.mul))
  ```

  It has no `import` entries and exports `multiply (i32, i32) -> i32`. `i32.mul` wraps on overflow.
- `validate/1` trims `name`, `function_name`, and `timeout_ms`, and requires non-empty `name`, `wat`, `function_name` (the WAT is checked with `String.trim/1` only for emptiness; the value passed on is the original text). `timeout_ms` must parse with `Integer.parse/1` (no trailing text) into 1 to 600,000. `args` goes through the existing `ArgsCodec.parse/1`, so the 4,096-byte cap, the 64-element cap, number-only elements, and the blank-means-`[]` rule match the Console. The result has one error per invalid field, keyed by form field, so each shows beside its input.

`DashboardLive` additions (assigns `deploy_open?`, `deploy_form`, `deploy`):

| Assign | Values | Notes |
|---|---|---|
| `deploy_open?` | `false` initially | Toggled by `deploy_toggle`. |
| `deploy_form` | `to_form(params, as: :deploy, errors: ...)` | Values kept while closed (stored in assigns, not in the DOM). |
| `deploy` | `:idle`, `:running`, `{:ok, %{name, output}}`, `{:error, message}` | Drives the message area and the busy state. |

Events:

- `deploy_toggle`: flips `deploy_open?`, no other change.
- `deploy_sample`: `DeployForm.apply_sample/1` on the current params.
- `deploy_validate` (`phx-change`): stores the typed params and, when the args field is non-blank, shows the args error immediately (same pattern as `console_validate`).
- `deploy_submit`: ignored when `deploy == :running`. Otherwise `DeployForm.validate/1`. On `{:error, errors}` it keeps the values, shows the errors, and starts no task. On `{:ok, params}` it sets `deploy: :running` and calls `start_async(:deploy, fn -> WatSubmission.run(params) end)`, so `WatSubmission` is called exactly once and the LiveView process never blocks.
- `handle_async(:deploy, {:ok, %Outcome{result: {:ok, %{plugin: plugin, verification: %{output: out}}}}})`: sets `deploy: {:ok, ...}` with the plugin name and `format_output(out)`, clears field errors, and calls `load_active_plugins/1` plus `schedule_refresh/1`, so the registry lists the plugin and the Console selector offers it (requirements 5.9, 5.11).
- `handle_async(:deploy, {:ok, %Outcome{result: {:error, failure}}})`: sets `deploy: {:error, DeployForm.failure_message(failure)}`, keeps the values, and sets a field error when the failure has a `field` that is a form field.
- `handle_async(:deploy, {:exit, reason})`: `deploy: {:error, exit_message(reason)}`.

Component `deploy_panel/1` is added to `ControlRoomComponents` (the file already holds `console_panel/1` and friends) and rendered in `render/1` above the two-column grid. It uses the existing card classes (`card bg-base-100 border border-base-300 shadow-sm`, `card-body`, `card-title` with a hero icon). Every field is an `<.input>` (`type="text"` for name, function name, and `timeout_ms`; `type="textarea"` for WAT and args). Ids: `deploy-panel`, `deploy-toggle`, `deploy-form`, `deploy-sample`, `deploy-submit`, `deploy-running`, `deploy-result`. The submit button gets `disabled={@running?}` and a `loading loading-spinner` span, like the Console. The closed panel renders only the header and the toggle.

The `DashboardLive` moduledoc says the page "never shows `wasm_binary` or `source_code`". The Deploy panel shows only what the user typed in the current session and never reads stored source, so the statement stays true. The sentence about "no button that edits, destroys or quarantines" is extended to mention the Deploy button.

### 6. Run API

New plug `ChimeraRuntimeWeb.Plugs.ApiJsonBody` (`plugs/api_json_body.ex`), placed in the endpoint immediately before `Plug.Parsers`:

- Active only when `conn.method == "POST"` and `conn.path_info` matches `["api", "plugins", _, "run"]`; every other request passes through untouched.
- Reads the body with `Plug.Conn.read_body(conn, length: 65_536, read_length: 65_536)`. A `{:more, _, conn}` result or a read error leaves `body_params` untouched and records `conn.private[:api_body_error] = :invalid_json`. The `McpGuard` check on `content-length` already answers 413 for oversize requests before the controller runs.
- A body that decodes (via `Jason.decode/1`) to a map sets `body_params` to that map. An empty body sets `%{}`. Any other outcome (invalid JSON, or valid JSON that is not an object) sets `body_params` to `%{}` and records `:invalid_json`. Because `body_params` is no longer `%Plug.Conn.Unfetched{}`, `Plug.Parsers` takes its second clause and does not parse again, and `Plug.Parsers.ParseError` cannot occur for this route.

Router additions:

```elixir
pipeline :plugin_run_api do
  plug ChimeraRuntimeWeb.Plugs.McpGuard
end

scope "/api", ChimeraRuntimeWeb do
  pipe_through :plugin_run_api
  post "/plugins/:name/run", PluginRunController, :run
end
```

`ChimeraRuntimeWeb.PluginRunController` (`controllers/plugin_run_controller.ex`) uses `use ChimeraRuntimeWeb, :controller` and always answers with `put_resp_content_type("application/json")` and `send_resp`/`json`. Pure helpers live in two small modules so they can be property-tested without HTTP:

- `ChimeraRuntimeWeb.Api.RunRequest.parse/1`: takes the decoded body map and returns `{:ok, %{function_name, args}}` or `{:error, field}` (`"function_name"`, `"args"`, or `"body"`). `args` defaults to `[]`; each element must satisfy `is_number/1`; at most 64 elements.
- `ChimeraRuntimeWeb.Api.RunFailure.classify/1`: takes an Engine error reason and returns `%{status: 504 | 500 | 409, kind: "timeout" | "trap" | "error"}`. It reuses `Plugin.Run.category/1`: `"timeout"` gives 504 and kind `timeout`; `"trap"` gives 500 and kind `trap`; `"not_active"` gives 409; every other category gives 500 and kind `error`.

Controller flow:

```elixir
def run(conn, %{"name" => name}) do
  with :ok <- body_ok(conn),                                  # 422 {error, field: "body"}
       {:ok, req} <- RunRequest.parse(conn.body_params),      # 422 {error, field}
       {:ok, plugin} <- fetch(name),                          # 404 "plugin not found"
       :ok <- active(plugin),                                 # 409 {error, state}
       :ok <- RunGuard.check() do                             # 503 "runtime busy"
    execute(conn, plugin, req)                                # 200 | classify(reason)
  end
end
```

`execute/3` times `Engine.run(plugin, fname, args, run_mode: :standard)` with `System.monotonic_time/0` and converts to `duration_ms = max(0, ms)`. Because the Engine records the Execution inside `execute/5` (`record_execution/2`), the controller adds no recording of its own, which gives requirement 7.10 the same code path as `run_plugin`. Success responds `200 %{"output" => output_json(values), "duration_ms" => ms}`. `output_json/1` replaces non-finite floats (NaN, infinity) with their `inspect/1` string, because `Jason` cannot encode them.

Response bodies mirror `McpGuard`'s `%{"error" => message}` convention:

| Case | Status | Body |
|---|---|---|
| Success | 200 | `{"output": [...], "duration_ms": 3}` |
| Malformed body or bad field | 422 | `{"error": "invalid request", "field": "function_name"}` |
| Unknown plugin | 404 | `{"error": "plugin not found"}` |
| Not active | 409 | `{"error": "plugin is not active", "state": "quarantined"}` |
| `RunGuard` busy | 503 | `{"error": "runtime busy"}` |
| Engine failure | 504 / 500 | `{"error": "plugin run failed", "kind": "timeout" \| "trap" \| "error"}` |
| Guard rejection | 401, 403, 413, 503 | Produced by `McpGuard.deny/2`, identical to `/mcp` |

No response contains `wasm_binary` or `source_code`; the Engine error text is not echoed, only the failure `kind`.

### 7. Agent profiles and the existing profile test

- `.kiro/agents/the-conjurer.md`: under **Allowed Tools** add `publish_plugin`. Replace the sentence "No MCP tool creates or publishes a Plugin. You cannot store a module yourself. ..." with a statement that The Conjurer may call `publish_plugin` only after The Inquisitor returns `APPROVED`, never before, and never for a `REJECTED` module. Update the procedure steps that say not to tell the operator to store or publish until `APPROVED` so they end with the `publish_plugin` call, and add the `publish_plugin` result to the output format handoff.
- `.kiro/agents/the-gravedigger.md`: change "these four MCP tools" to five and add `publish_plugin` with the note that it is granted for verification runs. Reword the paragraph that says not to verify `:compiling` plugins through MCP: `publish_plugin` runs the Publish_Saga, which is the one allowed path, and The Gravedigger still never touches a plugin that is already `:compiling`.
- `.kiro/agents/the-inquisitor.md`: unchanged (it keeps `list_plugins` only).
- `test/kiro/agent_profiles_test.exs`: `@mcp_tools` gains `publish_plugin`. "conjurer and inquisitor declare only list_plugins" splits: Conjurer declares `["list_plugins", "publish_plugin"]`, Inquisitor `["list_plugins"]`, Gravedigger all five. Two keyword checks are added: the Conjurer profile mentions `APPROVED` next to `publish_plugin`, and the Gravedigger profile mentions `publish_plugin`.

## Data Models

No schema change and no migration. The `plugins` table already holds `name`, `source_code`, `wasm_binary`, `timeout_ms`, and `state`.

### Submission params (atom keys)

| Key | Type | Rule |
|---|---|---|
| `name` | string | 1 to 255 characters after trimming |
| `wat` | binary | 1 to 1,048,576 bytes (48 KiB cap applies only to the MCP action) |
| `function_name` | binary | 1 to 255 bytes |
| `args` | list | 0 to 64 elements |
| `timeout_ms` | integer or `nil` | 1 to 600,000, default 500 when `nil` |

### Failure and outcome shapes

```elixir
# Validation / store failures
%{stage: :validate, reason: :invalid_wat | :empty_wat | :wat_too_large | :invalid_name | :invalid_verification | :invalid_timeout,
  field: :wat | :name | :function_name | :args | :timeout_ms, detail: nil}
%{stage: :wat_compile, reason: :compile_failed, field: :wat, detail: "non-empty printable text"}
%{stage: :store, reason: :name_taken | :store_failed, field: :name | nil, detail: nil}

# Saga failure (unchanged from PublishPluginReactor)
%{stage: :lock | :preflight | :compile | :verify | :promote, reason: term(), plugin_state: atom(), compensation: term()}

%WatSubmission.Outcome{result: {:ok, %{plugin: plugin, verification: %{output: term()}}} | {:error, failure}, plugin_id: String.t() | nil}
```

### MCP `publish_plugin` result

```json
{"id": "uuid", "name": "adder", "state": "active", "output": [42]}
```

Errors are MCP tool errors (`isError: true`) whose text starts with the field or stage, for example `wat: must be at most 49152 bytes` or `verify: trap (plugin_id=... state=quarantined)`.

### Run API bodies

Request: `{"function_name": "multiply", "args": [6, 7]}` (`args` optional). Responses are listed in the Run API table above.

### Seam configuration (test only)

```elixir
config :chimera_runtime, ChimeraRuntime.Sandbox.WatSubmission,
  publisher: (plugin_id, function_name, args -> publish_result),
  creator: (attrs -> {:ok, plugin} | {:error, term})
```

## Correctness Properties

*A property is a characteristic or behavior that should hold true across all valid executions of a system-essentially, a formal statement about what the system should do. Properties serve as the bridge between human-readable specifications and machine-verifiable correctness guarantees.*

### Property 1: Compilation preserves the Wasmex output and yields a valid header

*For any* valid WAT module from the generator, `WatCompiler.compile/1` returns `{:ok, binary}` where `binary` equals the output of `Wasmex.Wat.to_wasm/1` for the same text and its first 4 bytes are `0x00 0x61 0x73 0x6D`.

**Validates: Requirements 1.2, 1.5**

### Property 2: Compiler errors are always non-empty printable text

*For any* term returned as an error by the Wasmex call (binary, blank binary, tuple, struct, or any other term), `WatCompiler.describe_error/1` returns a non-empty binary that satisfies `String.printable?/1`, and `WatCompiler.compile/1` never raises.

**Validates: Requirements 1.3**

### Property 3: Non-binary WAT is rejected before any work

*For any* term that is not a binary, `WatCompiler.compile/1` returns `{:error, text}` and `WatSubmission.submit/1` returns an error with reason `:invalid_wat`, calls neither the compiler nor the publisher, and leaves the Plugin count unchanged.

**Validates: Requirements 1.4, 2.1**

### Property 4: Oversize WAT is rejected without compiling

*For any* WAT binary whose byte size is greater than 1,048,576, `WatSubmission.submit/1` returns an error with reason `:wat_too_large`, does not call the compiler, and leaves the Plugin count unchanged.

**Validates: Requirements 2.3, 8.5**

### Property 5: The lowest-numbered failed check is the one reported, and nothing is stored

*For any* submission built from a generated combination of valid and invalid values for `wat`, `name`, `function_name`, `args`, and `timeout_ms`, if at least one value is invalid then `WatSubmission.submit/1` returns exactly one error whose reason belongs to the first failing check in the order `wat` type, empty, size, compile, name, verification, timeout, and the Plugin count is unchanged.

**Validates: Requirements 2.1, 2.2, 2.5, 2.6, 2.7, 2.8, 2.9**

### Property 6: The stored Plugin matches the submission

*For any* valid submission with `timeout_ms` either absent or an integer from 1 to 600,000 (publisher replaced by a stub that records the Plugin it receives), the Plugin read at publish time is in state `:draft`, has `source_code` equal to the submitted WAT byte for byte, has a non-empty `wasm_binary`, has `timeout_ms` equal to the supplied value or 500 when absent, and the stub is called exactly once with the Plugin id, the `function_name`, and the `args`.

**Validates: Requirements 3.1, 3.2, 3.3, 3.6, 4.1**

### Property 7: Compilation is deterministic across submissions

*For any* valid WAT module from the generator, submitting the same source twice under two different names produces two Plugins whose `wasm_binary` values are byte-identical.

**Validates: Requirements 8.7**

### Property 8: Saga failures pass through unchanged

*For any* failure term returned by the publisher as `{:error, failure}`, `WatSubmission.submit/1` returns `{:error, failure}` with the identical term, and the Plugin stays readable by the id reported in the `Outcome`.

**Validates: Requirements 4.3**

### Property 9: Publisher crashes never escape

*For any* publisher behavior (raises an exception, exits with any reason, throws any value, or returns a value that is neither `{:ok, _}` nor `{:error, _}`), `WatSubmission.submit/1` returns `{:error, failure}` whose reason is `{:unexpected, _}`, raises nothing, exits nothing, throws nothing, and the Plugin remains readable by id.

**Validates: Requirements 4.7**

### Property 10: A submitted multiply module returns the wrapping i32 product

*For any* pair of integers `(a, b)` in the range -2,147,483,648 to 2,147,483,647, running the published `multiply` Plugin returns the signed 32-bit wrapping product of `a` and `b`.

**Validates: Requirements 4.2, 8.6**

### Property 11: Deploy form validation reports exactly the invalid fields

*For any* form params map, `DeployForm.validate/1` returns `{:ok, params}` if and only if `name`, `wat`, and `function_name` are non-empty after trimming, `timeout_ms` parses to an integer from 1 to 600,000, and `args` parses to a JSON array of at most 64 numbers. Otherwise it returns `{:error, errors}` whose keys are exactly the invalid fields, and it never raises.

**Validates: Requirements 5.7, 5.8**

### Property 12: The sample control replaces only the template fields

*For any* form params map, `DeployForm.apply_sample/1` returns a map whose `wat`, `function_name`, and `args` equal the Sample_Template, `"multiply"`, and `"[6, 7]"`, and whose `name` and `timeout_ms` are equal to the input values.

**Validates: Requirements 5.4**

### Property 13: The MCP `wat` bound is exactly 1 to 49,152 bytes

*For any* binary, `PublishWat.check_wat/1` returns `:ok` if and only if its byte size is from 1 to 49,152, and otherwise returns an error whose field is `:wat`.

**Validates: Requirements 6.2, 6.4, 6.5**

### Property 14: MCP results never expose bytes or source

*For any* submission outcome (a success, or any validation, store, or saga failure map), the value returned by `PublishWat` for the tool contains no `wasm_binary` or `source_code` key, no value equal to the stored binary or the submitted WAT, and, for failures, a message that names a stage or a field and is at most 300 characters.

**Validates: Requirements 6.6, 6.7**

### Property 15: Run request parsing accepts exactly the valid shapes

*For any* decoded JSON body (map with arbitrary `function_name` and `args` values, missing keys, or a parse-failure marker), `RunRequest.parse/1` returns `{:ok, %{function_name, args}}` if and only if `function_name` is a binary of 1 to 255 bytes and `args` is absent (becoming `[]`) or a list of 0 to 64 numbers. Otherwise it returns `{:error, field}` naming the offending field.

**Validates: Requirements 7.1, 7.6**

### Property 16: Engine failures classify to a non-2xx status and a known kind

*For any* Engine error reason, `RunFailure.classify/1` returns a status outside 200 to 299, and a `kind` in `"trap"`, `"timeout"`, or `"error"` (the `:plugin_not_active` reason is the only one that maps to 409 with no kind), and the resulting body contains no binary Wasm data.

**Validates: Requirements 7.7**

### Property 17: Run output always encodes as JSON

*For any* list of Wasm result values (integers, finite floats, NaN, positive and negative infinity), `output_json/1` yields a term that `Jason.encode/1` accepts, and `duration_ms` is a non-negative integer.

**Validates: Requirements 7.2**

## Error Handling

| Situation | Behavior |
|---|---|
| WAT not a binary, empty, or over 1 MiB | `{:error, %{stage: :validate, reason: ...}}`; no compile, no Plugin |
| `Wasmex.Wat.to_wasm/1` error, raise, or exit | `{:error, %{stage: :wat_compile, reason: :compile_failed, detail: text}}`; no Plugin |
| Invalid name, verification call, or timeout | `:validate` failure naming the field; no Plugin |
| Duplicate name | `%{stage: :store, reason: :name_taken, field: :name}`; the existing Plugin is untouched |
| Other store error (`MaxBytes` on a 10 MiB binary, database failure) | `%{stage: :store, reason: :store_failed}`; a single insert leaves no partial row |
| Saga failure (trap, timeout, missing export, import) | Returned unchanged. Compensation has quarantined the Plugin. `Failure.cause/1` names the cause |
| Saga raises, exits, or throws | `{:error, %{stage: :verify, reason: {:unexpected, text}, ...}}`; Plugin readable by id |
| Any unexpected failure inside the MCP action | `InvalidArgument` with a category message, as in `Plugin.Run` |
| Deploy task exits | Panel shows `run failed: ...`; values kept; submit enabled again |
| Run API: bad JSON, bad fields | 422 `{"error", "field"}` |
| Run API: unknown, inactive, busy | 404, 409 with `state`, 503 |
| Run API: Engine trap, timeout, error | 500, 504, 500 with `kind`; no Engine text echoed |
| Run API: guard failure | 401, 403, 413, 503 from `McpGuard`, same body as `/mcp` |
| NaN or infinity in output | Replaced by a string before JSON encoding |

All failure messages are bounded (at most 300 characters) and never contain `wasm_binary` or `source_code`.

## Testing Strategy

Property-based testing applies to the pure and near-pure parts: the compiler wrapper, the submission pipeline (with `publisher` and `creator` stubs), form validation, request parsing, failure classification, and output encoding. It does not apply to the LiveView rendering, the router wiring, and the agent profile text. Those use example tests.

**Library and configuration:** `StreamData` through `ExUnitProperties` (`stream_data ~> 1.4` is already a dependency). Every property test uses `check all ..., max_runs: 100` or higher, and implements exactly one property above with a single test. Each test carries the tag comment `# Feature: self-service-v1-completion, Property N: <title>`. Property files follow the existing `*_property_test.exs` naming. Database-backed tests use `async: false` and the existing `retry/1` helper for "database is locked", as `mcp_test.exs` does.

**Generators:**

- Valid WAT: modules built from a list of exported `i32` functions with generated names (`[a-z][a-z0-9_]{0,15}`), parameter counts 0 to 3, and bodies from `i32.const`, `i32.add`, `i32.mul`, and `local.get`. The same text is a valid module for Properties 1, 7, and 6.
- Invalid WAT: strings from valid modules with a deleted closing parenthesis, random printable text, and binaries that are not valid UTF-8.
- Oversize WAT: `:binary.copy("a", n)` with `n` from 1,048,577 up to 1,048,577 + 4,096.
- Invalid names, function names, args, and timeouts: each drawn from the per-field invalid classes listed in Requirements 2.6 to 2.8, with `one_of` over valid and invalid generators for Property 5.
- Failure terms for Properties 8 and 14: generated maps with random `stage`, `reason` (including nested tuples and large binaries), `plugin_state`, and `compensation`.

**Unit and integration tests (example-based):**

- `WatCompiler`: valid module returns a non-empty binary; malformed module returns `{:error, reason}`; empty string returns `{:error, reason}` and does not raise (8.1).
- `WatSubmission`, real saga: success to `:active`; oversize; compile failure; duplicate name with the existing Plugin unchanged; invalid verification arguments (8.2). Infinite loop ends `:quarantined` within `timeout_ms` + 2,000 ms (4.5, 8.3). `unreachable` ends `:quarantined` with cause `:trap` (4.4, 8.4). Missing export ends `:quarantined` with cause `:missing_export` (4.6). Store failure through the `creator` seam (3.5). The boundaries 1 byte and exactly 1,048,576 bytes reach the compiler (2.4).
- Sample template: compile it, assert no imports and the export `multiply (i32, i32) -> i32` (5.5).
- MCP through `/mcp`: five tools listed (6.1); success; compile error with no Plugin stored; no `wasm_binary` or `source_code` in results; `wat` of 49,153 bytes returns a tool error naming `wat` with no Plugin; `wat` of exactly 49,152 bytes passes argument validation (8.8). The body-size cap is covered by the existing `mcp_body_size_property_test.exs`.
- Run API through `ConnCase`: 200, 404, 409, 422, 503, one Engine error (8.9), a guard rejection on the new route (7.8), the `content-type` header on every response (7.9), and the Execution count before and after for success and for an Engine error (7.10).
- LiveView (`dashboard_live_deploy_test.exs`): sample control; successful deploy with the Plugin stored and listed; compile error with no Plugin stored; invalid args with no Plugin stored (8.10). Also the toggle and closed-state retention, and the busy state. After `render_submit`, tests call `render_async/1` and send `:flush_refresh` to the LiveView to avoid waiting for the 250 ms refresh timer.
- Agent profiles: `test/kiro/agent_profiles_test.exs` is updated as described in the Components section (6.10 to 6.12).

**Not covered by automated tests:** the `<.input>` and styling requirement (5.13) is checked in review, and the `mix.exs` constraints (1.6, 8.12) are checked with `git diff --stat mix.exs mix.lock` at the end. Finish with `mix precommit` (exit code 0, zero warnings, zero test failures) per requirement 8.11.
