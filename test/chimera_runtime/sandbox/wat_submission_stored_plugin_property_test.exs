defmodule ChimeraRuntime.Sandbox.WatSubmissionStoredPluginPropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 6: The stored Plugin matches the submission
  # **Validates: Requirements 3.1, 3.2, 3.3, 3.6, 4.1**

  @env_key ChimeraRuntime.Sandbox.WatSubmission

  setup do
    previous = Application.get_env(:chimera_runtime, @env_key)
    test_pid = self()

    # The publisher stub records its arguments and leaves the Plugin in :draft.
    publisher = fn plugin_id, function_name, args ->
      send(test_pid, {:published, plugin_id, function_name, args})
      {:ok, %{plugin: %{id: plugin_id}, verification: %{output: []}}}
    end

    Application.put_env(:chimera_runtime, @env_key, publisher: publisher)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:chimera_runtime, @env_key, previous),
        else: Application.delete_env(:chimera_runtime, @env_key)
    end)

    :ok
  end

  defp retry(fun, attempts \\ 40) do
    fun.()
  rescue
    e ->
      if attempts > 0 and Exception.message(e) =~ "database is locked" do
        Process.sleep(50)
        retry(fun, attempts - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp flush_published do
    receive do
      {:published, _, _, _} -> flush_published()
    after
      0 -> :ok
    end
  end

  defp identifier do
    gen all(
          first <- string(?a..?z, length: 1),
          rest <- string([?a..?z, ?0..?9, ?_], max_length: 15)
        ) do
      first <> rest
    end
  end

  defp valid_wat(function_name) do
    gen all(
          comment <- string([?a..?z, ?\s], max_length: 30),
          lead <- member_of(["", "\n", "  "]),
          trail <- member_of(["", "\n", "\n\n", "  "]),
          constant <- integer(-1000..1000)
        ) do
      lead <>
        ";; #{comment}\n" <>
        ~s|(module (func (export "#{function_name}") (result i32) (i32.const #{constant})))| <>
        trail
    end
  end

  defp submission do
    gen all(
          function_name <- identifier(),
          wat <- valid_wat(function_name),
          args <- list_of(integer(-1000..1000), max_length: 8),
          timeout_ms <- one_of([constant(:absent), integer(1..600_000)])
        ) do
      {function_name, wat, args, timeout_ms}
    end
  end

  property "the stored Plugin matches the submission and the publisher is called once" do
    check all({function_name, wat, args, timeout_ms} <- submission(), max_runs: 100) do
      flush_published()
      name = "stored-#{System.unique_integer([:positive])}"

      params =
        %{name: name, wat: wat, function_name: function_name, args: args}
        |> then(fn p ->
          if timeout_ms == :absent, do: p, else: Map.put(p, :timeout_ms, timeout_ms)
        end)

      outcome = retry(fn -> WatSubmission.run(params) end)
      assert {:ok, _} = outcome.result
      assert is_binary(outcome.plugin_id)

      plugin = retry(fn -> Sandbox.get_plugin!(outcome.plugin_id) end)

      assert plugin.state == :draft
      assert plugin.name == name
      assert plugin.source_code == wat
      assert is_binary(plugin.wasm_binary) and byte_size(plugin.wasm_binary) > 0
      assert plugin.timeout_ms == if(timeout_ms == :absent, do: 500, else: timeout_ms)

      plugin_id = outcome.plugin_id
      assert_received {:published, ^plugin_id, ^function_name, ^args}
      refute_received {:published, _, _, _}
    end
  end
end
