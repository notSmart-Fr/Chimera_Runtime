defmodule ChimeraRuntimeWeb.PublishPluginMcpTest do
  # async: false because SQLite is shared across tests.
  use ChimeraRuntimeWeb.ConnCase, async: false

  alias ChimeraRuntime.Sandbox

  # Requirements 6.1, 6.3, 6.4, 6.5, 6.6, 6.7, 8.8

  @max_wat 49_152

  @add_wat ~s|(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))|

  # -- helpers ---------------------------------------------------------------

  defp retry(fun, attempts \\ 20) do
    fun.()
  rescue
    e ->
      if attempts > 0 and Exception.message(e) =~ ~r/database is locked|database busy/i do
        Process.sleep(50)
        retry(fun, attempts - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp rpc(conn, method, params) do
    body = Jason.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params})

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> put_req_header("content-length", Integer.to_string(byte_size(body)))
      |> post("/mcp", body)

    assert conn.status == 200
    json_response(conn, 200)
  end

  defp publish(conn, arguments) do
    conn
    |> rpc("tools/call", %{"name" => "publish_plugin", "arguments" => %{"input" => arguments}})
  end

  defp tool_result(%{"result" => result}) do
    text =
      result
      |> Map.get("content", [])
      |> Enum.map_join("", &Map.get(&1, "text", ""))

    decoded =
      case Jason.decode(text) do
        {:ok, v} -> v
        _ -> text
      end

    {Map.get(result, "isError", false) == true, decoded, text}
  end

  defp unique_name, do: "publish-mcp-#{System.unique_integer([:positive])}"

  defp stored?(name) do
    case retry(fn -> Sandbox.get_plugin_by_name(name) end) do
      {:ok, nil} -> false
      {:ok, _plugin} -> true
      {:error, _} -> false
    end
  end

  defp args(name, wat, overrides \\ %{}) do
    Map.merge(
      %{"name" => name, "wat" => wat, "function_name" => "add", "args" => [2, 3]},
      overrides
    )
  end

  # A valid module padded with a trailing line comment to exactly `total` bytes.
  defp padded_wat(total) do
    base = @add_wat <> "\n;;"
    base <> String.duplicate("x", total - byte_size(base))
  end

  # -- tests -----------------------------------------------------------------

  describe "publish_plugin through /mcp" do
    test "tools/list returns exactly five tools including publish_plugin", %{conn: conn} do
      %{"result" => %{"tools" => tools}} = rpc(conn, "tools/list", %{})

      assert tools |> Enum.map(& &1["name"]) |> Enum.sort() ==
               [
                 "inspect_execution_metrics",
                 "list_plugins",
                 "publish_plugin",
                 "quarantine_plugin",
                 "run_plugin"
               ]
    end

    test "valid WAT is published and returns id, name, state and output", %{conn: conn} do
      name = unique_name()

      {error?, data, text} =
        conn |> publish(args(name, @add_wat)) |> tool_result()

      refute error?
      assert %{"id" => id, "name" => ^name, "state" => "active", "output" => [5]} = data
      assert is_binary(id)
      assert stored?(name)

      refute text =~ "wasm_binary"
      refute text =~ "source_code"
    end

    test "compile error returns a tool error and stores no Plugin", %{conn: conn} do
      name = unique_name()

      {error?, _data, text} =
        conn |> publish(args(name, "(module (func")) |> tool_result()

      assert error?
      assert text =~ "wat_compile" or text =~ "compile"
      refute stored?(name)

      refute text =~ "wasm_binary"
      refute text =~ "source_code"
    end

    test "wat of 49,153 bytes returns a tool error naming wat and stores no Plugin", %{
      conn: conn
    } do
      name = unique_name()
      wat = padded_wat(@max_wat + 1)
      assert byte_size(wat) == 49_153

      {error?, _data, text} = conn |> publish(args(name, wat)) |> tool_result()

      assert error?
      assert text =~ "wat"
      refute stored?(name)
    end

    test "wat of exactly 49,152 bytes passes argument validation", %{conn: conn} do
      name = unique_name()
      wat = padded_wat(@max_wat)
      assert byte_size(wat) == 49_152

      {error?, data, text} = conn |> publish(args(name, wat)) |> tool_result()

      refute error?, "expected success, got: #{inspect(text)}"
      assert %{"name" => ^name, "state" => "active", "output" => [5]} = data
      assert stored?(name)
    end
  end
end
