defmodule ChimeraRuntimeWeb.PageController do
  use ChimeraRuntimeWeb, :controller

  def home(conn, _params) do
    redirect(conn, to: ~p"/control-room")
  end
end
