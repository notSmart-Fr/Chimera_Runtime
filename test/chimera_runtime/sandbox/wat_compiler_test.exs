defmodule ChimeraRuntime.Sandbox.WatCompilerTest do
  use ExUnit.Case, async: true

  alias ChimeraRuntime.Sandbox.WatCompiler

  @valid_wat """
  (module
    (func (export "add") (param i32 i32) (result i32)
      local.get 0
      local.get 1
      i32.add))
  """

  describe "compile/1" do
    test "valid module returns a non-empty binary with the Wasm header" do
      assert {:ok, wasm} = WatCompiler.compile(@valid_wat)
      assert is_binary(wasm)
      assert byte_size(wasm) > 0
      assert <<0x00, 0x61, 0x73, 0x6D, _::binary>> = wasm
    end

    test "malformed module returns {:error, reason} with printable text" do
      assert {:error, reason} = WatCompiler.compile("(module (func (export \"x\") i32.bogus))")
      assert is_binary(reason)
      assert reason != ""
      assert String.printable?(reason)
    end

    test "empty string returns {:error, reason} without raising" do
      assert {:error, reason} = WatCompiler.compile("")
      assert is_binary(reason)
      assert reason != ""
    end

    test "non-binary input is rejected before the NIF" do
      for input <- [nil, 123, :atom, [], ~c"(module)", %{}, {:wat, "(module)"}] do
        assert {:error, "WAT source must be a string"} = WatCompiler.compile(input)
      end
    end
  end
end
