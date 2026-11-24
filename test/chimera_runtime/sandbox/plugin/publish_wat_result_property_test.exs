defmodule ChimeraRuntime.Sandbox.Plugin.PublishWatResultPropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin

  # Feature: self-service-v1-completion, Property 14: MCP results never expose bytes or source
  # **Validates: Requirements 6.6, 6.7**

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

  defp publish(params) do
    retry(fn ->
      Plugin
      |> Ash.ActionInput.for_action(:publish_wat, params)
      |> Ash.run_action()
    end)
  end

  defp identifier do
    gen all(
          first <- string(?a..?z, length: 1),
          rest <- string([?a..?z, ?0..?9, ?_], max_length: 15)
        ) do
      first <> rest
    end
  end

  defp marker do
    gen all(tail <- string(?a..?z, min_length: 12, max_length: 20)) do
      "srcmarker" <> tail
    end
  end

  # {wat, function_name, kind}
  defp valid_submission do
    gen all(
          function_name <- identifier(),
          marker <- marker(),
          constant <- integer(-1000..1000)
        ) do
      wat =
        ";; #{marker}\n" <>
          ~s|(module (func (export "#{function_name}") (result i32) (i32.const #{constant})))|

      {wat, function_name, marker}
    end
  end

  defp malformed_submission do
    gen all(
          function_name <- identifier(),
          marker <- marker(),
          body <- member_of(["(bogus", "(module (func (i32.nope)))", "(module", "))))", "module"])
        ) do
      {";; #{marker}\n" <> body, function_name, marker}
    end
  end

  # Compiles, but the requested export does not exist, so verification fails.
  defp missing_export_submission do
    gen all(
          function_name <- identifier(),
          marker <- marker()
        ) do
      wat =
        ";; #{marker}\n" <>
          ~s|(module (func (export "other_#{function_name}") (result i32) (i32.const 1)))|

      {wat, function_name, marker}
    end
  end

  defp assert_no_leak(text, wat, marker, binary) do
    refute String.contains?(text, wat)
    refute String.contains?(text, marker)

    if is_binary(binary) and byte_size(binary) > 0 do
      refute String.contains?(text, binary)
    end
  end

  defp stored_binary(name) do
    case retry(fn -> Sandbox.get_plugin_by_name(name) end) do
      {:ok, %{wasm_binary: binary}} -> binary
      _ -> nil
    end
  end

  property "success results contain only id, name, state and output" do
    check all({wat, function_name, marker} <- valid_submission(), max_runs: 100) do
      name = "result-ok-#{System.unique_integer([:positive])}"

      assert {:ok, result} =
               publish(%{name: name, wat: wat, function_name: function_name, args: []})

      assert is_map(result)
      assert result |> Map.keys() |> Enum.sort() == ["id", "name", "output", "state"]
      assert result["name"] == name
      assert result["state"] == "active"

      for key <- ["wasm_binary", "source_code", :wasm_binary, :source_code] do
        refute Map.has_key?(result, key)
      end

      binary = stored_binary(name)
      flat = inspect(result, limit: :infinity, printable_limit: :infinity)
      assert_no_leak(flat, wat, marker, binary)
    end
  end

  property "failure messages never contain Wasm bytes or the submitted source" do
    check all(
            {wat, function_name, marker} <-
              one_of([malformed_submission(), missing_export_submission()]),
            max_runs: 100
          ) do
      name = "result-err-#{System.unique_integer([:positive])}"

      assert {:error, error} =
               publish(%{name: name, wat: wat, function_name: function_name, args: []})

      errors = Map.get(error, :errors, [error])
      assert errors != []

      binary = stored_binary(name)

      for e <- errors do
        message = Exception.message(e)
        assert is_binary(message)
        assert String.length(message) <= 300
        assert_no_leak(message, wat, marker, binary)
      end

      assert_no_leak(Exception.message(error), wat, marker, binary)
    end
  end
end
