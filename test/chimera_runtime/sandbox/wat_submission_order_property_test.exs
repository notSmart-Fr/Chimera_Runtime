defmodule ChimeraRuntime.Sandbox.WatSubmissionOrderPropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 5: The lowest-numbered failed check is the one reported, and nothing is stored
  # **Validates: Requirements 2.1, 2.2, 2.5, 2.6, 2.7, 2.8, 2.9**

  @lock_pattern ~r/database is locked|database busy/i
  @valid_wat ~s|(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))|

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

  defp plugin_count, do: retry(fn -> Ash.count!(Plugin, domain: Sandbox) end)

  # -- generators: each yields {class, value}; class :valid or the failure reason ----------

  defp wat_gen do
    one_of([
      constant({:valid, @valid_wat}),
      map(
        one_of([
          integer(),
          constant(nil),
          atom(:alphanumeric),
          list_of(integer(), max_length: 3)
        ]),
        &{:invalid_wat, &1}
      ),
      constant({:empty_wat, ""}),
      map(integer(1..4096), &{:wat_too_large, :binary.copy("a", 1_048_576 + &1)}),
      map(
        member_of(["@@ not wat", "(module (func", "garbage text", @valid_wat <> ")"]),
        &{:compile_failed, &1}
      ),
      constant({:compile_failed, String.replace(@valid_wat, ~r/\)\z/, "")})
    ])
  end

  defp name_gen do
    one_of([
      map(string(?a..?z, min_length: 1, max_length: 20), &{:valid, &1}),
      map(member_of(["", "   ", "\t\n"]), &{:invalid_name, &1}),
      map(one_of([integer(), constant(nil), atom(:alphanumeric)]), &{:invalid_name, &1}),
      map(integer(256..300), &{:invalid_name, String.duplicate("n", &1)})
    ])
  end

  defp function_name_gen do
    one_of([
      map(string(?a..?z, min_length: 1, max_length: 20), &{:valid, &1}),
      constant({:invalid_verification, ""}),
      map(one_of([integer(), constant(nil), atom(:alphanumeric)]), &{:invalid_verification, &1}),
      map(integer(256..300), &{:invalid_verification, String.duplicate("f", &1)})
    ])
  end

  defp args_gen do
    one_of([
      map(list_of(integer(-1000..1000), max_length: 64), &{:valid, &1}),
      map(
        one_of([constant(nil), constant("1,2"), constant(%{}), integer()]),
        &{:invalid_verification, &1}
      ),
      map(integer(65..80), &{:invalid_verification, List.duplicate(1, &1)})
    ])
  end

  defp timeout_gen do
    one_of([
      constant({:valid, nil}),
      map(integer(1..600_000), &{:valid, &1}),
      map(one_of([integer(-1000..0), integer(600_001..700_000)]), &{:invalid_timeout, &1}),
      map(
        one_of([constant("500"), constant(1.5), constant(:ten), constant([])]),
        &{:invalid_timeout, &1}
      )
    ])
  end

  property "the first failing check in order is the one reported and nothing is stored" do
    check all(
            {wat_class, wat} <- wat_gen(),
            {name_class, name} <- name_gen(),
            {fun_class, function_name} <- function_name_gen(),
            {args_class, args} <- args_gen(),
            {timeout_class, timeout_ms} <- timeout_gen(),
            Enum.any?(
              [wat_class, name_class, fun_class, args_class, timeout_class],
              &(&1 != :valid)
            ),
            max_runs: 100
          ) do
      # Order: wat type, empty, size, compile, name, verification, timeout.
      expected =
        [wat_class, name_class, fun_class, args_class, timeout_class]
        |> Enum.find(&(&1 != :valid))

      before_count = plugin_count()

      result =
        WatSubmission.submit(%{
          wat: wat,
          name: name,
          function_name: function_name,
          args: args,
          timeout_ms: timeout_ms
        })

      assert {:error, failure} = result
      assert failure.reason == expected
      assert plugin_count() == before_count
    end
  end
end
