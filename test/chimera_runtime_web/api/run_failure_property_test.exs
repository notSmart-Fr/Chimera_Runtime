defmodule ChimeraRuntimeWeb.Api.RunFailurePropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ChimeraRuntimeWeb.Api.RunFailure

  @known_kinds ["trap", "timeout", "error"]
  @not_active_reasons [:plugin_not_active, :missing_binary]

  defp engine_reason do
    one_of([
      constant(:timeout),
      map(term(), &{:fuel_exhausted, &1}),
      map(term(), &{:trap, &1}),
      constant(:trap),
      map(term(), &{:invalid_input, &1}),
      constant(:invalid_timeout),
      map(term(), &{:compile_error, &1}),
      constant(:compile_error),
      term()
    ])
  end

  # Feature: self-service-v1-completion, Property 16: Engine failures classify to a non-2xx status and a known kind
  # **Validates: Requirements 7.7**
  property "Engine failures classify to a non-2xx status and a known kind" do
    check all(reason <- engine_reason(), max_runs: 200) do
      %{status: status, kind: kind} = RunFailure.classify(reason)

      assert status in 400..599

      if reason in @not_active_reasons do
        assert status == 409
      else
        assert kind in @known_kinds
      end
    end
  end

  test "not_active reasons classify to 409" do
    for reason <- @not_active_reasons do
      assert %{status: 409} = RunFailure.classify(reason)
    end
  end
end
