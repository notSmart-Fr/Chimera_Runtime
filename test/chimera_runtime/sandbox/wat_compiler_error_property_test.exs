defmodule ChimeraRuntime.Sandbox.WatCompilerErrorPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox.WatCompiler

  # Feature: self-service-v1-completion, Property 2: Compiler errors are always non-empty printable text
  # Validates: Requirements 1.3

  defp error_term do
    one_of([
      term(),
      binary(),
      string(:printable),
      string([?\s, ?\t, ?\n, ?\r]),
      constant(""),
      tuple({atom(:alphanumeric), term()}),
      map_of(atom(:alphanumeric), term()),
      member_of([
        %ArgumentError{message: "bad"},
        %RuntimeError{message: ""},
        %{__struct__: URI, host: "example.com"},
        self(),
        make_ref(),
        &is_binary/1,
        nil,
        :error,
        <<255, 254, 253>>,
        <<0>>,
        String.duplicate("x", 5_000),
        List.duplicate(List.duplicate(:deep, 50), 50)
      ])
    ])
  end

  property "describe_error/1 returns a non-empty printable binary for any term" do
    check all(reason <- error_term(), max_runs: 200) do
      text = WatCompiler.describe_error(reason)

      assert is_binary(text)
      assert text != ""
      assert String.trim(text) != ""
      assert String.printable?(text)
      assert String.length(text) <= 500
    end
  end

  property "compile/1 never raises and returns non-empty printable text on error" do
    check all(input <- one_of([error_term(), binary(), string(:printable)]), max_runs: 100) do
      case WatCompiler.compile(input) do
        {:ok, wasm} ->
          assert is_binary(wasm)

        {:error, text} ->
          assert is_binary(text)
          assert text != ""
          assert String.printable?(text)
      end
    end
  end
end
