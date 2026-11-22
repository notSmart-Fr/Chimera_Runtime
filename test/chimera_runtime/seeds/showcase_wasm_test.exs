defmodule ChimeraRuntime.Seeds.ShowcaseWasmTest do
  use ExUnit.Case, async: true

  alias ChimeraRuntime.Chaos
  alias ChimeraRuntime.Seeds.Showcase
  alias ChimeraRuntime.WasmFixtures
  alias Wasmex.{Module, Store}

  @magic_and_version <<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00>>

  defp wasm_for(name), do: Enum.find(Showcase.specs(), &(&1.name == name)).wasm

  test "specs/0 lists the three showcase plugins" do
    assert Enum.map(Showcase.specs(), & &1.name) == ["math-adder", "divide-fault", "rogue-looper"]
  end

  for spec <- Showcase.specs() do
    @spec_name spec.name

    test "#{spec.name} has wasm magic bytes and version 1" do
      assert <<@magic_and_version, _rest::binary>> = wasm_for(@spec_name)
    end

    test "#{spec.name} compiles and declares no imports" do
      assert {:ok, store} = Store.new()
      assert {:ok, module} = Module.compile(store, wasm_for(@spec_name))
      assert Module.imports(module) == %{}
    end
  end

  test "math-adder bytes equal WasmFixtures.add/0" do
    assert wasm_for("math-adder") == WasmFixtures.add()
  end

  test "divide-fault bytes equal WasmFixtures.divide_by_zero/0" do
    assert wasm_for("divide-fault") == WasmFixtures.divide_by_zero()
  end

  test "rogue-looper bytes equal WasmFixtures.infinite_loop/0 and Chaos.Plugin.wasm/0" do
    assert wasm_for("rogue-looper") == WasmFixtures.infinite_loop()
    assert wasm_for("rogue-looper") == Chaos.Plugin.wasm()
  end
end
