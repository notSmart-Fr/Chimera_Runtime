defmodule ChimeraRuntimeWeb.PluginRunControllerTest do
  use ChimeraRuntimeWeb.ConnCase, async: false

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.WasmFixtures

  # -- helpers ---------------------------------------------------------------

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

  defp put_env(app, key, value) do
    old = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case old do
        {:ok, v} -> Application.put_env(app, key, v)
        :error -> Application.delete_env(app, key)
      end
    end)
  end

  defp create_plugin!(wasm) do
    retry(fn ->
      Sandbox.create_plugin!(%{
        name: "run-api-#{System.unique_integer([:positive])}",
        wasm_binary: wasm,
        timeout_ms: 5_000
      })
    end)
  end

  defp active_plugin!(wasm) do
    plugin = create_plugin!(wasm)
    plugin = retry(fn -> Sandbox.compile_plugin!(plugin) end)
    retry(fn -> Sandbox.activate_plugin!(plugin) end)
  end

  defp execution_count, do: retry(fn -> length(Sandbox.list_executions!()) end)

  defp post_run(conn, name, body, headers \\ []) do
    raw = if is_binary(body), do: body, else: Jason.encode!(body)

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("content-length", Integer.to_string(byte_size(raw)))

    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    post(conn, "/api/plugins/#{name}/run", raw)
  end

  defp assert_json(conn) do
    assert [type | _] = get_resp_header(conn, "content-type")
    assert type =~ "application/json"
    Jason.decode!(conn.resp_body)
  end

  @add %{"function_name" => "add", "args" => [2, 3]}

  # -- tests -----------------------------------------------------------------

  test "200 runs an active plugin and records one Execution", %{conn: conn} do
    plugin = active_plugin!(WasmFixtures.add())
    before = execution_count()

    conn = post_run(conn, plugin.name, @add)

    assert conn.status == 200
    assert %{"output" => [5], "duration_ms" => ms} = assert_json(conn)
    assert is_integer(ms) and ms >= 0
    assert execution_count() == before + 1
  end

  test "404 for an unknown plugin and no Execution", %{conn: conn} do
    before = execution_count()

    conn = post_run(conn, "no-such-plugin", @add)

    assert conn.status == 404
    assert %{"error" => _} = assert_json(conn)
    assert execution_count() == before
  end

  test "409 for a plugin that is not active and no Execution", %{conn: conn} do
    plugin = create_plugin!(WasmFixtures.add())
    before = execution_count()

    conn = post_run(conn, plugin.name, @add)

    assert conn.status == 409
    assert %{"error" => _, "state" => state} = assert_json(conn)
    assert is_binary(state)
    assert execution_count() == before
  end

  describe "422" do
    test "invalid request shape and no Execution", %{conn: conn} do
      plugin = active_plugin!(WasmFixtures.add())
      before = execution_count()

      conn = post_run(conn, plugin.name, %{"args" => [1, 2]})

      assert conn.status == 422
      assert %{"error" => _, "field" => "function_name"} = assert_json(conn)
      assert execution_count() == before
    end

    test "malformed JSON and no Execution", %{conn: conn} do
      plugin = active_plugin!(WasmFixtures.add())
      before = execution_count()

      conn = post_run(conn, plugin.name, "{not json")

      assert conn.status == 422
      assert %{"error" => _} = assert_json(conn)
      assert execution_count() == before
    end
  end

  test "503 when run capacity is exhausted and no Execution", %{conn: conn} do
    plugin = active_plugin!(WasmFixtures.add())
    put_env(:chimera_runtime, ChimeraRuntime.RunGuard, max_workers: 0)
    before = execution_count()

    conn = post_run(conn, plugin.name, @add)

    assert conn.status == 503
    assert %{"error" => _} = assert_json(conn)
    assert execution_count() == before
  end

  test "Engine error (trap) returns a non-2xx JSON error and records one Execution", %{
    conn: conn
  } do
    plugin = active_plugin!(WasmFixtures.trap_unreachable())
    before = execution_count()

    conn = post_run(conn, plugin.name, %{"function_name" => "run", "args" => []})

    assert conn.status == 500
    body = assert_json(conn)
    assert %{"error" => _, "kind" => kind} = body
    assert is_binary(kind)
    refute conn.resp_body =~ "wasm_binary"
    assert execution_count() == before + 1
  end

  describe "guard rejection" do
    test "disallowed Origin matches /mcp status and body", %{conn: conn} do
      plugin = active_plugin!(WasmFixtures.add())
      headers = [{"origin", "http://evil.example"}]
      before = execution_count()

      run_conn = post_run(conn, plugin.name, @add, headers)
      mcp_conn = post_run_mcp(build_conn(), headers)

      assert run_conn.status == 403
      assert run_conn.status == mcp_conn.status
      assert run_conn.resp_body == mcp_conn.resp_body
      assert_json(run_conn)
      assert execution_count() == before
    end

    test "missing content-length matches /mcp status and body", %{conn: conn} do
      plugin = active_plugin!(WasmFixtures.add())

      run_conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/plugins/#{plugin.name}/run", Jason.encode!(@add))

      mcp_conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("accept", "application/json, text/event-stream")
        |> post("/mcp", "{}")

      assert run_conn.status == 413
      assert run_conn.status == mcp_conn.status
      assert run_conn.resp_body == mcp_conn.resp_body
      assert_json(run_conn)
    end
  end

  defp post_run_mcp(conn, headers) do
    body = Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list", params: %{}})

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> put_req_header("content-length", Integer.to_string(byte_size(body)))

    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    post(conn, "/mcp", body)
  end
end
