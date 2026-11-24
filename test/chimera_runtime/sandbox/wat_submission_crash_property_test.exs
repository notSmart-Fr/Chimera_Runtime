defmodule ChimeraRuntime.Sandbox.WatSubmissionCrashPropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 9: Publisher crashes never escape
  # **Validates: Requirements 4.7**

  @env_key ChimeraRuntime.Sandbox.WatSubmission
  @lock_pattern ~r/database is locked|database busy/i

  @wat ~s|(module (func (export "answer") (result i32) (i32.const 7)))|

  setup do
    previous = Application.fetch_env(:chimera_runtime, @env_key)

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

  defp not_publish_result?({:ok, _}), do: false
  defp not_publish_result?({:error, _}), do: false
  defp not_publish_result?(_other), do: true

  defp exception_gen do
    gen all(
          message <- string(:printable, max_length: 40),
          module <- member_of([RuntimeError, ArgumentError, KeyError, MatchError])
        ) do
      case module do
        RuntimeError -> %RuntimeError{message: message}
        ArgumentError -> %ArgumentError{message: message}
        KeyError -> %KeyError{key: message, term: %{}}
        MatchError -> %MatchError{term: message}
      end
    end
  end

  defp behavior do
    one_of([
      map(exception_gen(), &{:raise, &1}),
      map(term(), &{:exit, &1}),
      map(term(), &{:throw, &1}),
      map(filter(term(), &not_publish_result?/1), &{:return, &1})
    ])
  end

  defp stub(behavior) do
    fn _plugin_id, _function_name, _args ->
      case behavior do
        {:raise, exception} -> raise exception
        {:exit, reason} -> exit(reason)
        {:throw, value} -> throw(value)
        {:return, value} -> value
      end
    end
  end

  defp params do
    %{
      name: "crash-#{System.unique_integer([:positive])}",
      wat: @wat,
      function_name: "answer",
      args: []
    }
  end

  defp assert_unexpected_verify_failure(result) do
    assert {:error, failure} = result
    assert failure.stage == :verify
    assert {:unexpected, _text} = failure.reason
  end

  property "publisher crashes never escape submit/1 and run/1" do
    check all(behavior <- behavior(), max_runs: 100) do
      Application.put_env(:chimera_runtime, @env_key, publisher: stub(behavior))

      submit_result = retry(fn -> WatSubmission.submit(params()) end)
      assert_unexpected_verify_failure(submit_result)

      outcome = retry(fn -> WatSubmission.run(params()) end)
      assert %WatSubmission.Outcome{} = outcome
      assert_unexpected_verify_failure(outcome.result)
      assert is_binary(outcome.plugin_id)

      plugin = retry(fn -> Sandbox.get_plugin!(outcome.plugin_id) end)
      assert plugin.id == outcome.plugin_id
    end
  end
end
