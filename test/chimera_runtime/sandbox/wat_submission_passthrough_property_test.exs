defmodule ChimeraRuntime.Sandbox.WatSubmissionPassthroughPropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 8: Saga failures pass through unchanged
  # **Validates: Requirements 4.3**

  @env_key ChimeraRuntime.Sandbox.WatSubmission
  @lock_pattern ~r/database is locked|database busy/i
  @valid_wat ~s|(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))|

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
    case fun.() do
      {:error, reason} = error ->
        if attempts > 0 and inspect(reason) =~ @lock_pattern do
          Process.sleep(250)
          retry(fun, attempts - 1)
        else
          error
        end

      other ->
        other
    end
  rescue
    e ->
      if attempts > 0 and Exception.message(e) =~ @lock_pattern do
        Process.sleep(250)
        retry(fun, attempts - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp term_gen do
    tree(
      one_of([
        atom(:alphanumeric),
        integer(),
        string(:printable, max_length: 40),
        constant(nil)
      ]),
      fn child ->
        one_of([
          map({child, child}, fn {a, b} -> {a, b} end),
          list_of(child, max_length: 3),
          map(list_of({atom(:alphanumeric), child}, max_length: 3), &Map.new/1)
        ])
      end
    )
  end

  defp reason_gen do
    one_of([
      term_gen(),
      map(integer(1..4096), &:binary.copy("x", 65_536 + &1))
    ])
  end

  defp failure_gen do
    gen all(
          stage <- member_of([:wat_compile, :compile, :activate, :verify, :store, :publish]),
          reason <- reason_gen(),
          plugin_state <- member_of([:draft, :compiling, :active, :quarantined, :unknown]),
          compensation <-
            one_of([
              member_of([:not_needed, :done, :failed]),
              map(term_gen(), &{:failed, &1})
            ])
        ) do
      %{stage: stage, reason: reason, plugin_state: plugin_state, compensation: compensation}
    end
  end

  property "saga failures from the publisher are returned unchanged and the Plugin stays readable" do
    check all(failure <- failure_gen(), max_runs: 100) do
      Application.put_env(:chimera_runtime, @env_key,
        publisher: fn _id, _function_name, _args -> {:error, failure} end
      )

      name = "passthrough-#{System.unique_integer([:positive])}"

      outcome =
        WatSubmission.run(%{
          wat: @valid_wat,
          name: name,
          function_name: "add",
          args: [1, 2]
        })

      assert outcome.result == {:error, failure}
      assert is_binary(outcome.plugin_id)

      assert {:ok, plugin} = retry(fn -> Sandbox.get_plugin(outcome.plugin_id) end)
      assert plugin.id == outcome.plugin_id

      # submit/1 returns the same term for the same publisher result.
      submit_name = "passthrough-#{System.unique_integer([:positive])}"

      assert {:error, ^failure} =
               WatSubmission.submit(%{
                 wat: @valid_wat,
                 name: submit_name,
                 function_name: "add",
                 args: [1, 2]
               })
    end
  end
end
