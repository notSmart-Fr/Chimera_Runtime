defmodule ChimeraRuntimeWeb.DashboardLiveSeedsTest do
  use ChimeraRuntimeWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  require Ash.Query

  alias ChimeraRuntime.Chaos.Gate
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Seeds.Showcase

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

  defp reset_gate,
    do: :sys.replace_state(Gate, fn _ -> %{gate: Gate.new_state(), monitor: nil} end)

  setup do
    reset_gate()
    on_exit(&reset_gate/0)
    assert {:ok, _results} = retry(&Showcase.run/0)
    :ok
  end

  defp open_console(conn) do
    {:ok, lv, _html} = live(conn, "/control-room")
    render_async(lv, 5_000)
    lv
  end

  defp row_html(lv, name) do
    lv |> element("#registry-panel tbody tr", name) |> render()
  end

  describe "registry with seeded plugins" do
    test "shows each showcase plugin with its state, 0 runs and 0.0% failure rate", %{conn: conn} do
      lv = open_console(conn)

      for {name, state} <- [
            {"math-adder", "active"},
            {"divide-fault", "active"},
            {"rogue-looper", "draft"}
          ] do
        row = row_html(lv, name)
        assert row =~ name
        assert row =~ ~r/badge[^>]*>\s*#{state}\s*</
        assert row =~ ~r/>\s*0\s*</
        assert row =~ "0.0%"
      end
    end

    test "never renders wasm_binary or source_code", %{conn: conn} do
      lv = open_console(conn)
      html = render(lv)
      refute html =~ "wasm_binary"
      refute html =~ "source_code"
    end
  end

  describe "console with seeded math-adder" do
    test "submitting add with [2, 3] displays 5", %{conn: conn} do
      plugin =
        retry(fn ->
          ChimeraRuntime.Sandbox.Plugin
          |> Ash.Query.filter(name == "math-adder")
          |> Ash.read_one!(domain: Sandbox)
        end)

      lv = open_console(conn)

      lv
      |> form("#console-form",
        console: %{plugin_id: plugin.id, function_name: "add", args: "[2, 3]"}
      )
      |> render_submit()

      render_async(lv, 5_000)
      assert has_element?(lv, "#console-output", "5")
    end
  end
end
