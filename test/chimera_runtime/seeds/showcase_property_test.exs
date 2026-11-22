defmodule ChimeraRuntime.Seeds.ShowcasePropertyTest do
  # async: false because SQLite is shared across tests.
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Repo
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Seeds.Showcase
  alias ChimeraRuntime.WasmFixtures

  @names ["math-adder", "divide-fault", "rogue-looper"]
  @states [:draft, :compiling, :active, :quarantined]

  # Feature: kiro-crew-demo-seeds, Property 1: Seeding is idempotent and preserves existing records
  # **Validates: Requirements 5.2, 5.3, 5.4, 5.5, 10.7, 10.8**

  defp existing_spec do
    one_of([
      constant(nil),
      tuple({member_of(@states), integer(1..600_000)})
    ])
  end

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

  defp clean_plugins, do: Repo.delete_all(Plugin)

  defp build_existing(name, {state, timeout_ms}) do
    plugin =
      Sandbox.create_plugin!(%{
        name: name,
        wasm_binary: WasmFixtures.add(),
        timeout_ms: timeout_ms
      })

    case state do
      :draft -> plugin
      :compiling -> Sandbox.compile_plugin!(plugin)
      :active -> plugin |> Sandbox.compile_plugin!() |> Sandbox.activate_plugin!()
      :quarantined -> Sandbox.quarantine_plugin!(plugin)
    end
  end

  defp snapshot do
    Plugin
    |> Ash.read!(domain: Sandbox)
    |> Map.new(&{&1.name, {&1.id, &1.state, &1.wasm_binary, &1.timeout_ms}})
  end

  property "seeding is idempotent and preserves existing records" do
    check all(
            specs <- StreamData.list_of(existing_spec(), length: 3),
            max_runs: 100,
            max_shrinking_steps: 5
          ) do
      retry(fn ->
        clean_plugins()

        existing =
          for {name, spec} <- Enum.zip(@names, specs), spec != nil do
            build_existing(name, spec)
            name
          end

        before = snapshot()

        assert {:ok, first} = Showcase.run()
        after_first = snapshot()
        assert {:ok, second} = Showcase.run()
        after_second = snapshot()

        # Exactly one Plugin per showcase name, and nothing else.
        assert Map.keys(after_second) |> Enum.sort() == Enum.sort(@names)
        assert length(Ash.read!(Plugin, domain: Sandbox)) == 3

        # Pre-existing records are untouched.
        for name <- existing do
          assert after_first[name] == before[name]
          assert after_second[name] == before[name]
        end

        # Reports.
        assert Enum.map(first, &elem(&1, 0)) == @names

        for {name, outcome} <- first do
          assert outcome == if(name in existing, do: :skipped, else: :created)
        end

        assert Enum.all?(second, fn {_name, outcome} -> outcome == :skipped end)
        assert Enum.map(second, &elem(&1, 0)) == @names

        # Second run changes nothing.
        assert after_second == after_first
      end)
    end

    retry(&clean_plugins/0)
  end
end
