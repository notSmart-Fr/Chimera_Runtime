defmodule ChimeraRuntimeWeb.PageControllerTest do
  use ChimeraRuntimeWeb.ConnCase

  test "GET / redirects to the control room", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert redirected_to(conn) == ~p"/control-room"
  end
end
