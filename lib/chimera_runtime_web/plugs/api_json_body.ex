defmodule ChimeraRuntimeWeb.Plugs.ApiJsonBody do
  @moduledoc """
  Pre-parses the JSON body of `POST /api/plugins/:name/run`.

  Runs before `Plug.Parsers`. It never raises and never responds. On any parse
  problem (invalid JSON, non-object JSON, failed or partial read) it sets
  `body_params` to `%{}` and `conn.private[:api_body_error]` to `:invalid_json`,
  leaving the controller to answer 422. All other requests pass untouched.
  """

  @behaviour Plug

  @max_bytes 65_536

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "POST", path_info: ["api", "plugins", _name, "run"]} = conn, _opts) do
    case Plug.Conn.read_body(conn, length: @max_bytes, read_length: @max_bytes) do
      {:ok, body, conn} -> decode(conn, body)
      {:more, _partial, conn} -> invalid(conn)
      {:error, _reason} -> invalid(conn)
    end
  end

  def call(conn, _opts), do: conn

  defp decode(conn, body) do
    if String.trim(body) == "" do
      %{conn | body_params: %{}}
    else
      case Jason.decode(body) do
        {:ok, %{} = map} -> %{conn | body_params: map}
        _ -> invalid(conn)
      end
    end
  end

  defp invalid(conn) do
    conn = %{conn | body_params: %{}}
    Plug.Conn.put_private(conn, :api_body_error, :invalid_json)
  end
end
