defmodule ChimeraRuntime.Sandbox.WatSubmissionTest do
  use ChimeraRuntime.DataCase, async: false

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Sandbox.WatSubmission
  alias ChimeraRuntime.Sandbox.WatSubmission.Failure

  @env_key ChimeraRuntime.Sandbox.WatSubmission
  @lock_pattern ~r/database is locked|database busy/i
  @max_bytes 1_048_576

  @add_wat ~s|(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))|
  @loop_wat ~s|(module (func (export "run") (loop $l (br $l))))|
  @trap_wat ~s|(module (func (export "run") unreachable))|

  setup do
    previous = Application.fetch_env(:chimera_runtime, @env_key)
    Application.delete_env(:chimera_runtime, @env_key)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chimera_runtime, @env_key, value)
        :error -> Application.delete_env(:chimera_runtime, @env_key)
      end
    end)

    :ok
  end

  defp retry(fun, attempts \\ 240) do
    fun.()
  rescue
    e ->
      if attempts > 0 and Exception.message(e) =~ @lock_pattern do
        Process.sleep(250)
        retry(fun, attempts - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp unique_name, do: "sub-#{System.unique_integer([:positive])}"

  defp params(overrides \\ %{}) do
    Map.merge(
      %{name: unique_name(), wat: @add_wat, function_name: "add", args: [2, 3]},
      Map.new(overrides)
    )
  end

  defp submit(p), do: retry(fn -> WatSubmission.submit(p) end)
  defp run(p), do: retry(fn -> WatSubmission.run(p) end)
  defp plugin_count, do: retry(fn -> length(Ash.read!(Plugin)) end)
  defp reload(id), do: retry(fn -> Sandbox.get_plugin!(id) end)

  defp padded_wat(total) do
    base = "(module (func (export \"run\") (result i32) (i32.const 1)))\n;;"
    base <> String.duplicate("x", total - byte_size(base))
  end

  describe "success" do
    test "a valid submission ends :active with the verification output" do
      assert %WatSubmission.Outcome{result: {:ok, success}, plugin_id: id} =
               run(params(%{name: "  padded-name  "}))

      assert %{plugin: %{state: :active}, verification: %{output: [5]}} = success
      assert is_binary(id)

      plugin = reload(id)
      assert plugin.state == :active
      assert plugin.name == "padded-name"
      assert plugin.source_code == @add_wat
      assert byte_size(plugin.wasm_binary) > 0
    end

    test "submit/1 returns the bare result" do
      assert {:ok, %{plugin: %{state: :active}}} = submit(params())
    end
  end

  describe "validation failures store nothing" do
    test "oversize WAT is :wat_too_large" do
      before = plugin_count()
      wat = padded_wat(@max_bytes + 1)

      assert {:error, failure} = submit(params(%{wat: wat}))
      assert %{stage: :validate, reason: :wat_too_large, field: :wat} = failure
      assert Failure.cause(failure) == :wat_too_large
      assert plugin_count() == before
    end

    test "compile failure is reported without storing a Plugin" do
      before = plugin_count()

      assert {:error, failure} = submit(params(%{wat: "(module (func"}))
      assert %{stage: :wat_compile, reason: :compile_failed, field: :wat} = failure
      assert plugin_count() == before
    end

    test "empty and non-binary WAT are rejected" do
      assert {:error, %{reason: :empty_wat}} = submit(params(%{wat: ""}))
      assert {:error, %{reason: :invalid_wat}} = submit(params(%{wat: nil}))
    end

    test "invalid verification arguments are rejected before storing" do
      before = plugin_count()

      cases = [
        %{function_name: ""},
        %{function_name: nil},
        %{function_name: String.duplicate("f", 256)},
        %{args: "not a list"},
        %{args: nil},
        %{args: Enum.to_list(1..65)},
        %{args: [1 | 2]}
      ]

      for overrides <- cases do
        assert {:error, %{stage: :validate, reason: :invalid_verification}} =
                 submit(params(overrides))
      end

      assert plugin_count() == before
    end
  end

  describe "size boundaries reach the compiler" do
    test "a 1-byte WAT is not rejected as empty or oversize" do
      assert {:error, failure} = submit(params(%{wat: "x"}))
      assert %{stage: :wat_compile, reason: :compile_failed} = failure
    end

    test "a WAT of exactly 1,048,576 bytes is compiled and published" do
      wat = padded_wat(@max_bytes)
      assert byte_size(wat) == @max_bytes

      result = submit(params(%{wat: wat, function_name: "run", args: []}))
      refute match?({:error, %{reason: :wat_too_large}}, result)
      assert {:ok, %{plugin: %{state: :active}}} = result
    end

    test "1,048,577 bytes is :wat_too_large" do
      assert {:error, %{reason: :wat_too_large}} =
               submit(params(%{wat: padded_wat(@max_bytes + 1)}))
    end
  end

  describe "duplicate name" do
    test "is :name_taken and leaves the existing Plugin unchanged" do
      name = unique_name()
      assert %{result: {:ok, _}, plugin_id: id} = run(params(%{name: name}))
      before = reload(id)
      count = plugin_count()

      other = ~s|(module (func (export "add") (param i32 i32) (result i32) i32.const 9))|

      assert {:error, failure} = submit(params(%{name: name, wat: other}))
      assert %{stage: :store, reason: :name_taken, field: :name} = failure

      after_plugin = reload(id)
      assert after_plugin.state == :active
      assert after_plugin.source_code == before.source_code
      assert after_plugin.wasm_binary == before.wasm_binary
      assert after_plugin.updated_at == before.updated_at
      assert plugin_count() == count
    end
  end

  describe "verification failures quarantine the Plugin" do
    test "infinite loop ends :quarantined within timeout_ms + 2000 ms" do
      timeout_ms = 300

      {elapsed_us, outcome} =
        :timer.tc(fn ->
          run(params(%{wat: @loop_wat, function_name: "run", args: [], timeout_ms: timeout_ms}))
        end)

      assert elapsed_us / 1000 < timeout_ms + 2_000
      assert %{result: {:error, failure}, plugin_id: id} = outcome
      assert failure.plugin_state == :quarantined
      assert Failure.cause(failure) == :timeout
      assert reload(id).state == :quarantined
    end

    test "unreachable ends :quarantined with cause :trap" do
      assert %{result: {:error, failure}, plugin_id: id} =
               run(params(%{wat: @trap_wat, function_name: "run", args: []}))

      assert failure.plugin_state == :quarantined
      assert Failure.cause(failure) == :trap
      assert reload(id).state == :quarantined
    end

    test "missing export ends :quarantined with cause :missing_export" do
      assert %{result: {:error, failure}, plugin_id: id} =
               run(params(%{function_name: "nope", args: []}))

      assert failure.plugin_state == :quarantined
      assert Failure.cause(failure) == :missing_export
      assert reload(id).state == :quarantined
    end
  end

  describe "store failure through the creator seam" do
    test "persists no Plugin and reports :store_failed" do
      Application.put_env(:chimera_runtime, @env_key, creator: fn _attrs -> {:error, :boom} end)

      before = plugin_count()
      name = unique_name()

      assert %{result: {:error, failure}, plugin_id: nil} = run(params(%{name: name}))
      assert %{stage: :store, reason: :store_failed} = failure
      assert plugin_count() == before

      assert [] =
               retry(fn -> Plugin |> Ash.read!() |> Enum.filter(&(&1.name == name)) end)
    end
  end
end
