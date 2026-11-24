defmodule ChimeraRuntime.Sandbox.WatCompilerOutputPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox.WatCompiler

  # Feature: self-service-v1-completion, Property 1: Compilation preserves the Wasmex output and yields a valid header

  defp function_name do
    gen all(
          first <- string(?a..?z, length: 1),
          rest <- string([?a..?z, ?0..?9, ?_], max_length: 15)
        ) do
      first <> rest
    end
  end

  defp expression(param_count) do
    leaf =
      if param_count > 0 do
        one_of([
          map(integer(-1000..1000), &"(i32.const #{&1})"),
          map(integer(0..(param_count - 1)), &"(local.get #{&1})")
        ])
      else
        map(integer(-1000..1000), &"(i32.const #{&1})")
      end

    tree(leaf, fn child ->
      gen all(
            op <- member_of(["i32.add", "i32.mul"]),
            left <- child,
            right <- child
          ) do
        "(#{op} #{left} #{right})"
      end
    end)
  end

  defp function_def do
    gen all(
          name <- function_name(),
          param_count <- integer(0..3),
          body <- expression(param_count)
        ) do
      params = String.duplicate(" (param i32)", param_count)
      ~s|(func (export "#{name}")#{params} (result i32) #{body})|
    end
  end

  defp valid_wat do
    gen all(
          funcs <-
            uniq_list_of(function_def(), min_length: 1, max_length: 4, uniq_fun: &export_name/1)
        ) do
      "(module " <> Enum.join(funcs, " ") <> ")"
    end
  end

  defp export_name(func), do: hd(Regex.run(~r/export "([^"]+)"/, func, capture: :all_but_first))

  property "compile/1 returns the Wasmex output with a valid Wasm header" do
    check all(wat <- valid_wat(), max_runs: 100) do
      assert {:ok, expected} = Wasmex.Wat.to_wasm(wat)
      assert {:ok, binary} = WatCompiler.compile(wat)
      assert binary == expected
      assert <<0x00, 0x61, 0x73, 0x6D, _rest::binary>> = binary
    end
  end
end
