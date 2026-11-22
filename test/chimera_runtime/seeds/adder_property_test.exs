defmodule ChimeraRuntime.Seeds.AdderPropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  require Ash.Query

  alias ChimeraRuntime.Runner.Engine
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Seeds.Showcase

  # Feature: kiro-crew-demo-seeds, Property 2: Adder returns the wrapped 32-bit sum
  # **Validates: Requirements 6.4, 6.6, 10.3, 10.4**

  @min -2_147_483_648
  @max 2_147_483_647

  @lock_pattern ~r/database is locked|database busy/i

  # Retries `fun` while SQLite reports a lock, whether raised or returned as an error tuple.
  # Up to ~60s total: parallel test files can hold the SQLite write lock for a whole test.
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

  # Wraps an integer into the signed 32-bit two's-complement range.
  defp wrap_i32(n) do
    rem_value = Integer.mod(n + 2_147_483_648, 4_294_967_296)
    rem_value - 2_147_483_648
  end

  setup do
    {:ok, _results} = retry(fn -> Showcase.run() end)

    adder =
      retry(fn ->
        Plugin
        |> Ash.Query.filter(name == "math-adder")
        |> Ash.read_one!(domain: Sandbox)
      end)

    # Warm-up: absorbs one-time Wasm runtime load cost so it does not count
    # against the 500ms deadline of the first generated case.
    _ = retry(fn -> Engine.run(adder, "add", [0, 0], []) end)

    %{adder: adder}
  end

  property "Adder returns the wrapped 32-bit sum", %{adder: adder} do
    check all(
            a <- integer(@min..@max),
            b <- integer(@min..@max),
            max_runs: 100
          ) do
      assert {:ok, [sum]} = retry(fn -> Engine.run(adder, "add", [a, b], []) end)
      assert sum == wrap_i32(a + b)
    end
  end
end
