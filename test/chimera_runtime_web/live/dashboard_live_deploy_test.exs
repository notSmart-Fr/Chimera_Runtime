defmodule ChimeraRuntimeWeb.DashboardLiveDeployTest do
  use ChimeraRuntimeWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias ChimeraRuntime.Chaos.Gate
  alias ChimeraRuntime.Orchestration.PublishPluginReactor
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntimeWeb.ControlRoom.DeployForm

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

  defp reset_gate,
    do: :sys.replace_state(Gate, fn _ -> %{gate: Gate.new_state(), monitor: nil} end)

  setup do
    reset_gate()
    on_exit(&reset_gate/0)
    :ok
  end

  defp plugin_count, do: retry(fn -> Ash.count!(Plugin) end)

  defp find_plugin(name),
    do: retry(fn -> Sandbox.get_plugin_by_name!(name, not_found_error?: false) end)

  defp unique_name, do: "deploy-live-#{System.unique_integer([:positive])}"

  defp open_deploy(conn) do
    {:ok, lv, _html} = live(conn, "/control-room")
    render_async(lv, 5_000)
    lv |> element("#deploy-toggle") |> render_click()
    lv
  end

  defp fill_sample(lv, name, timeout \\ "5000") do
    lv |> element("#deploy-sample") |> render_click()

    lv
    |> form("#deploy-form", deploy: %{name: name, timeout_ms: timeout})
    |> render_change()
  end

  defp submit(lv, fields) do
    lv |> form("#deploy-form", deploy: fields) |> render_submit()
  end

  defp settle(lv) do
    render_async(lv, 15_000)
    # the success handler starts a second async (active plugin reload)
    render_async(lv, 15_000)
    send(lv.pid, :flush_refresh)
    render(lv)
  end

  defp has_value?(lv, id, value),
    do: has_element?(lv, "##{id}[value=\"#{value}\"]")

  describe "toggle and retention" do
    test "panel starts closed, toggles, and retains values while closed", %{conn: conn} do
      {:ok, lv, _} = live(conn, "/control-room")
      render_async(lv, 5_000)

      assert has_element?(lv, "#deploy-panel")
      refute has_element?(lv, "#deploy-form")

      lv |> element("#deploy-toggle") |> render_click()
      assert has_element?(lv, "#deploy-form")

      lv
      |> form("#deploy-form", deploy: %{name: "keep-me", function_name: "f", timeout_ms: "42"})
      |> render_change()

      lv |> element("#deploy-toggle") |> render_click()
      refute has_element?(lv, "#deploy-form")

      lv |> element("#deploy-toggle") |> render_click()
      assert has_element?(lv, "#deploy-form")
      assert has_value?(lv, "deploy_name", "keep-me")
      assert has_value?(lv, "deploy_function_name", "f")
      assert has_value?(lv, "deploy_timeout_ms", "42")
    end
  end

  describe "sample control" do
    test "fills the template fields and keeps name and timeout_ms", %{conn: conn} do
      lv = open_deploy(conn)

      lv
      |> form("#deploy-form", deploy: %{name: "my-plugin", timeout_ms: "1234"})
      |> render_change()

      html = lv |> element("#deploy-sample") |> render_click()
      sample = DeployForm.sample()

      assert has_value?(lv, "deploy_name", "my-plugin")
      assert has_value?(lv, "deploy_timeout_ms", "1234")
      assert has_value?(lv, "deploy_function_name", sample["function_name"])
      assert html =~ "multiply"
      assert html =~ "i32.mul"
      assert html =~ "[6, 7]"
    end

    test "sample template compiles with no imports and the multiply export" do
      wat = DeployForm.sample()["wat"]
      assert {:ok, wasm} = Wasmex.Wat.to_wasm(wat)
      assert binary_part(wasm, 0, 4) == <<0x00, 0x61, 0x73, 0x6D>>

      {:ok, store} = Wasmex.Store.new()
      {:ok, module} = Wasmex.Module.compile(store, wasm)

      assert Wasmex.Module.imports(module) == %{}
      assert %{"multiply" => {:fn, [:i32, :i32], [:i32]}} = Wasmex.Module.exports(module)
    end
  end

  describe "successful deploy" do
    test "stores an active Plugin and offers it in the Console", %{conn: conn} do
      lv = open_deploy(conn)
      name = unique_name()
      fill_sample(lv, name)

      submit(lv, %{name: name})
      html = settle(lv)

      assert has_element?(lv, "#deploy-result", name)
      assert has_element?(lv, "#deploy-result", "42")
      refute html =~ "wasm_binary"

      plugin = find_plugin(name)
      assert plugin.state == :active
      assert plugin.timeout_ms == 5_000

      assert has_element?(lv, "#registry-panel", name)
      assert has_element?(lv, "#console_plugin_id option[value='#{plugin.id}']")

      lv
      |> form("#console-form",
        console: %{plugin_id: plugin.id, function_name: "multiply", args: "[3, 5]"}
      )
      |> render_submit()

      render_async(lv, 5_000)
      assert has_element?(lv, "#console-output", "15")
    end
  end

  describe "failures" do
    test "compile error stores no Plugin and keeps the values", %{conn: conn} do
      lv = open_deploy(conn)
      name = unique_name()
      fill_sample(lv, name)
      before = plugin_count()

      submit(lv, %{name: name, wat: "(module (func"})
      html = settle(lv)

      assert has_element?(lv, "#deploy-result")
      assert html =~ "alert-error"
      assert html =~ "(module (func"
      assert has_value?(lv, "deploy_name", name)
      assert find_plugin(name) == nil
      assert plugin_count() == before
    end

    test "invalid args show an error and store no Plugin", %{conn: conn} do
      lv = open_deploy(conn)
      name = unique_name()
      fill_sample(lv, name)
      before = plugin_count()

      html = submit(lv, %{name: name, args: "[1, "})

      assert html =~ "not valid JSON"
      refute has_element?(lv, "#deploy-running")
      refute has_element?(lv, "#deploy-result")
      assert has_value?(lv, "deploy_name", name)
      assert find_plugin(name) == nil
      assert plugin_count() == before
    end

    test "non-array args are rejected", %{conn: conn} do
      lv = open_deploy(conn)
      name = unique_name()
      fill_sample(lv, name)

      html = submit(lv, %{name: name, args: "{\"a\": 1}"})

      assert html =~ "must be a JSON array"
      assert find_plugin(name) == nil
    end
  end

  describe "busy state" do
    test "disables submit, shows the indicator and ignores further submits", %{conn: conn} do
      test_pid = self()
      counter = :counters.new(1, [])

      put_env(:chimera_runtime, ChimeraRuntime.Sandbox.WatSubmission,
        publisher: fn id, fname, args ->
          :counters.add(counter, 1, 1)
          send(test_pid, {:publishing, self()})

          receive do
            :go -> PublishPluginReactor.publish(id, fname, args)
          after
            15_000 -> {:error, %{stage: :verify, reason: :timeout, plugin_state: :unknown}}
          end
        end
      )

      lv = open_deploy(conn)
      name = unique_name()
      fill_sample(lv, name)

      submit(lv, %{name: name})
      assert_receive {:publishing, publisher_pid}, 10_000

      assert has_element?(lv, "#deploy-running")
      assert has_element?(lv, "#deploy-submit[disabled]")

      # a second submit while running is ignored
      render_hook(lv, "deploy_submit", %{"deploy" => DeployForm.defaults()})
      refute_receive {:publishing, _}, 200
      assert :counters.get(counter, 1) == 1

      send(publisher_pid, :go)
      settle(lv)

      refute has_element?(lv, "#deploy-running")
      refute has_element?(lv, "#deploy-submit[disabled]")
      assert has_element?(lv, "#deploy-result", name)
      assert find_plugin(name).state == :active
    end
  end
end
