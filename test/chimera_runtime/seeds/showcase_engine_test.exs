defmodule ChimeraRuntime.Seeds.ShowcaseEngineTest do
  use ChimeraRuntime.DataCase, async: false

  require Ash.Query

  alias ChimeraRuntime.Orchestration.PublishPluginReactor
  alias ChimeraRuntime.Runner.Engine
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Execution
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Seeds.Showcase

  defp retry(fun, attempts \\ 20) do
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

  defp plugin_named(name) do
    retry(fn ->
      Plugin |> Ash.Query.filter(name == ^name) |> Ash.read_one!(domain: Sandbox)
    end)
  end

  defp executions(plugin) do
    retry(fn -> Execution |> Ash.Query.filter(plugin_id == ^plugin.id) |> Ash.read!() end)
  end

  setup do
    assert {:ok, _results} = retry(fn -> Showcase.run() end)
    :ok
  end

  test "math-adder add [2, 3] returns {:ok, [5]}" do
    assert {:ok, [5]} = Engine.run(plugin_named("math-adder"), "add", [2, 3])
  end

  test "divide-fault fails fast, records an :error Execution, and does not affect add" do
    fault = plugin_named("divide-fault")

    t0 = System.monotonic_time(:millisecond)
    assert {:error, _reason} = Engine.run(fault, "run", [])
    assert System.monotonic_time(:millisecond) - t0 < 500

    assert [%{status: :error}] = executions(fault)

    assert {:ok, [5]} = Engine.run(plugin_named("math-adder"), "add", [2, 3])
  end

  test "rogue-looper published with run is quarantined with a :timeout Execution" do
    looper = plugin_named("rogue-looper")
    assert looper.state == :draft

    assert {:error, %{plugin_state: :quarantined}} =
             PublishPluginReactor.publish(looper.id, "run", [])

    assert [%{status: :timeout}] = executions(looper)
  end
end
