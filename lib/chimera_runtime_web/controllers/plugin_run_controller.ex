defmodule ChimeraRuntimeWeb.PluginRunController do
  @moduledoc """
  `POST /api/plugins/:name/run`. Runs an active Plugin through the Engine in
  `:standard` mode. The Engine records the Execution; this controller does not.

  Responses are always JSON. They never contain Wasm bytes, source code or
  Engine error text.
  """

  use ChimeraRuntimeWeb, :controller

  alias ChimeraRuntime.Runner.Engine
  alias ChimeraRuntime.RunGuard
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntimeWeb.Api.{RunFailure, RunOutput, RunRequest}

  def run(conn, %{"name" => name}) do
    with :ok <- body_ok(conn),
         {:ok, req} <- parse(conn.body_params),
         {:ok, plugin} <- fetch(name),
         :ok <- active(plugin),
         :ok <- capacity() do
      execute(conn, plugin, req)
    else
      {:error, status, body} -> respond(conn, status, body)
    end
  end

  defp body_ok(%{private: %{api_body_error: _}}), do: {:error, 422, invalid("body")}
  defp body_ok(_conn), do: :ok

  defp parse(body) do
    case RunRequest.parse(body) do
      {:ok, req} -> {:ok, req}
      {:error, field} -> {:error, 422, invalid(field)}
    end
  end

  defp invalid(field), do: %{"error" => "invalid request", "field" => field}

  defp fetch(name) do
    case Sandbox.get_plugin_by_name(name, not_found_error?: false) do
      {:ok, %{} = plugin} -> {:ok, plugin}
      _ -> {:error, 404, %{"error" => "plugin not found"}}
    end
  end

  defp active(%{state: :active}), do: :ok

  defp active(%{state: state}),
    do: {:error, 409, %{"error" => "plugin is not active", "state" => to_string(state)}}

  defp capacity do
    case RunGuard.check() do
      :ok -> :ok
      {:error, :busy} -> {:error, 503, %{"error" => "runtime busy"}}
    end
  end

  defp execute(conn, plugin, %{function_name: fname, args: args}) do
    started = System.monotonic_time()
    result = Engine.run(plugin, fname, args, run_mode: :standard)
    elapsed = System.monotonic_time() - started
    duration_ms = max(0, System.convert_time_unit(elapsed, :native, :millisecond))

    case result do
      {:ok, values} ->
        respond(conn, 200, %{
          "output" => RunOutput.output_json(values),
          "duration_ms" => duration_ms
        })

      {:error, reason} ->
        failure(conn, RunFailure.classify(reason))
    end
  end

  defp failure(conn, %{status: 409}), do: respond(conn, 409, %{"error" => "plugin is not active"})

  defp failure(conn, %{status: status, kind: kind}),
    do: respond(conn, status, %{"error" => "plugin run failed", "kind" => kind})

  defp respond(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
  end
end
