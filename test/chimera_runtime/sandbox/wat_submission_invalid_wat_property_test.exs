defmodule ChimeraRuntime.Sandbox.WatSubmissionInvalidWatPropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Sandbox.WatCompiler
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 3: Non-binary WAT is rejected before any work
  # **Validates: Requirements 1.4, 2.1**

  @env_key ChimeraRuntime.Sandbox.WatSubmission
  @lock_pattern ~r/database is locked|database busy/i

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

  defp plugin_count, do: retry(fn -> Ash.count!(Plugin, domain: Sandbox) end)

  setup do
    previous = Application.fetch_env(:chimera_runtime, @env_key)
    test_pid = self()

    Application.put_env(:chimera_runtime, @env_key,
      publisher: fn id, fun, args ->
        send(test_pid, {:publisher_called, id, fun, args})
        {:ok, %{}}
      end,
      creator: fn attrs ->
        send(test_pid, {:creator_called, attrs})
        {:error, :should_not_be_called}
      end
    )

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chimera_runtime, @env_key, value)
        :error -> Application.delete_env(:chimera_runtime, @env_key)
      end
    end)

    :ok
  end

  defp non_binary do
    term() |> filter(&(not is_binary(&1)))
  end

  property "Non-binary WAT is rejected before any work" do
    before_count = plugin_count()

    check all(
            wat <- non_binary(),
            name <- one_of([constant(nil), string(:printable, min_length: 1, max_length: 20)]),
            max_runs: 100
          ) do
      assert {:error, text} = WatCompiler.compile(wat)
      assert is_binary(text) and text != ""

      params = %{wat: wat, name: name, function_name: "add", args: [1, 2]}

      assert {:error, failure} = WatSubmission.submit(params)
      assert failure.reason == :invalid_wat
      # Stage :validate means the compiler was never reached (compile failures use :wat_compile).
      assert failure.stage == :validate

      refute_received {:publisher_called, _, _, _}
      refute_received {:creator_called, _}
    end

    assert plugin_count() == before_count
  end

  property "Non-binary submit params are rejected as invalid_wat" do
    check all(params <- non_binary(), max_runs: 100) do
      assert {:error, %{reason: :invalid_wat}} = WatSubmission.submit(params)
      refute_received {:publisher_called, _, _, _}
      refute_received {:creator_called, _}
    end
  end
end
