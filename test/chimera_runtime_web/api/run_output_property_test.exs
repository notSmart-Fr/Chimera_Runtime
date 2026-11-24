# Feature: self-service-v1-completion, Property 17: Run output always encodes as JSON
defmodule ChimeraRuntimeWeb.Api.RunOutputPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ChimeraRuntimeWeb.Api.RunOutput

  @non_finite [
    :nan,
    :NaN,
    :inf,
    :infinity,
    :neg_infinity,
    :"-inf",
    :"-infinity",
    :negative_infinity
  ]

  defp value_gen do
    one_of([
      integer(),
      float(),
      member_of(@non_finite)
    ])
  end

  # **Validates: Requirements 7.2**
  property "output_json/1 result is always accepted by Jason.encode/1" do
    check all(values <- list_of(value_gen(), max_length: 20), max_runs: 100) do
      assert {:ok, json} = Jason.encode(RunOutput.output_json(values))
      assert is_binary(json)
    end
  end

  property "output_json/1 preserves length and numeric values, stringifying non-finite markers" do
    check all(values <- list_of(value_gen(), max_length: 20), max_runs: 100) do
      result = RunOutput.output_json(values)
      assert length(result) == length(values)

      for {orig, out} <- Enum.zip(values, result) do
        if is_atom(orig), do: assert(is_binary(out)), else: assert(out == orig)
      end
    end
  end
end
