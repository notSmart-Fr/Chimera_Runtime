defmodule ChimeraRuntime.Seeds.ShowcaseTest do
  use ChimeraRuntime.DataCase, async: false

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Seeds.Showcase

  @names ["math-adder", "divide-fault", "rogue-looper"]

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

  defp seed!(specs \\ nil, opts \\ []) do
    retry(fn ->
      case specs do
        nil -> Showcase.run()
        specs -> Showcase.run(specs, opts)
      end
    end)
  end

  defp plugins_by_name do
    retry(fn -> Ash.read!(Plugin, domain: Sandbox) end)
    |> Map.new(&{&1.name, &1})
  end

  defp executions, do: retry(fn -> Sandbox.list_executions!() end)

  describe "fresh database" do
    test "creates three plugins with expected names, states, timeouts and no source_code" do
      assert {:ok, _} = seed!()

      plugins = plugins_by_name()
      assert plugins |> Map.keys() |> Enum.sort() == Enum.sort(@names)

      assert %{state: :active, timeout_ms: 500, source_code: nil} = plugins["math-adder"]
      assert %{state: :active, timeout_ms: 500, source_code: nil} = plugins["divide-fault"]
      assert %{state: :draft, timeout_ms: 250, source_code: nil} = plugins["rogue-looper"]
    end

    test "first run reports created, second reports skipped, and no executions exist" do
      assert {:ok, first} = seed!()
      assert first == Enum.map(@names, &{&1, :created})

      assert {:ok, second} = seed!()
      assert second == Enum.map(@names, &{&1, :skipped})

      assert map_size(plugins_by_name()) == 3
      assert executions() == []
    end
  end

  describe "error handling" do
    test "a failing create function returns {:error, {name, reason}}" do
      [first | _] = Showcase.specs()
      failing = fn _attrs -> {:error, :boom} end

      assert {:error, {"math-adder", :boom}} = seed!([first], create: failing)
      assert plugins_by_name() == %{}
    end

    test "stops at the first non-name error" do
      failing = fn _attrs -> {:error, :boom} end

      assert {:error, {"math-adder", :boom}} = seed!(Showcase.specs(), create: failing)
      assert plugins_by_name() == %{}
    end

    test "a unique-name error with the plugin present yields :skipped" do
      [first | _] = Showcase.specs()

      racing = fn attrs ->
        retry(fn -> Sandbox.create_plugin!(attrs) end)
        Sandbox.create_plugin(attrs)
      end

      assert {:ok, [{"math-adder", :skipped}]} = seed!([first], create: racing)
      assert Map.keys(plugins_by_name()) == ["math-adder"]
    end
  end

  describe "list_plugins" do
    test "returns the three plugins without wasm_binary or source_code" do
      assert {:ok, _} = seed!()

      plugins =
        retry(fn ->
          Plugin
          |> Ash.Query.select([:id, :name, :state, :timeout_ms, :inserted_at, :updated_at])
          |> Ash.Query.load([:total_runs, :failure_rate, :avg_duration_ms])
          |> Ash.read!(domain: Sandbox)
        end)

      assert plugins |> Enum.map(& &1.name) |> Enum.sort() == Enum.sort(@names)

      for plugin <- plugins do
        assert %Ash.NotLoaded{} = plugin.wasm_binary
        assert %Ash.NotLoaded{} = plugin.source_code
        assert plugin.total_runs == 0
      end
    end
  end
end
