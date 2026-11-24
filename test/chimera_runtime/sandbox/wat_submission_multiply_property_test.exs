defmodule ChimeraRuntime.Sandbox.WatSubmissionMultiplyPropertyTest do
  # async: false because SQLite is shared across tests.
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 10: A submitted multiply module returns the wrapping i32 product
  # **Validates: Requirements 4.2, 8.6**

  @lock_pattern ~r/database is locked|database busy/i

  @wat ~s|(module (func (export "multiply") (param i32 i32) (result i32) (i32.mul (local.get 0) (local.get 1))))|

  @min_i32 -2_147_483_648
  @max_i32 2_147_483_647

  # Retries `fun` while SQLite reports a lock, whether raised or returned as an error.
  defp retry(fun, attempts \\ 240) do
    result = fun.()

    if attempts > 0 and inspect(result) =~ @lock_pattern and match?({:error, _}, result) do
      Process.sleep(250)
      retry(fun, attempts - 1)
    else
      result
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

  defp wrap_i32(value) do
    <<signed::signed-32>> = <<value::signed-64>> |> binary_part(4, 4)
    signed
  end

  defp normalize_output(n) when is_integer(n), do: n
  defp normalize_output([n]) when is_integer(n), do: n
  defp normalize_output(other), do: other

  defp i32 do
    one_of([
      integer(@min_i32..@max_i32),
      member_of([@min_i32, @max_i32, 0, 1, -1, 65_536, 46_341, -46_341])
    ])
  end

  property "a submitted multiply module returns the wrapping i32 product and ends active" do
    check all(a <- i32(), b <- i32(), max_runs: 100) do
      name = "multiply-#{System.unique_integer([:positive])}"

      outcome =
        retry(fn ->
          case WatSubmission.run(%{
                 name: name,
                 wat: @wat,
                 function_name: "multiply",
                 args: [a, b]
               }) do
            %{result: {:error, %{stage: :store}}} = failed -> {:error, failed}
            other -> other
          end
        end)

      assert %{result: {:ok, %{verification: %{output: output}}}, plugin_id: id} = outcome
      assert is_binary(id)
      assert normalize_output(output) == wrap_i32(a * b)

      {:ok, plugin} = retry(fn -> Sandbox.get_plugin(id) end)
      assert plugin.state == :active
    end
  end
end
