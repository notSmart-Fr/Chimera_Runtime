defmodule ChimeraRuntimeWeb.Api.RunFailure do
  @moduledoc """
  Maps an Engine error reason to an HTTP status and failure kind, reusing
  `Plugin.Run.category/1` so the Run API and MCP `run_plugin` agree.
  Total: never raises.
  """

  alias ChimeraRuntime.Sandbox.Plugin.Run

  @spec classify(term()) :: %{status: 504 | 500 | 409, kind: String.t() | nil}
  def classify(reason) do
    reason |> safe_category() |> to_result()
  end

  defp safe_category(reason) do
    Run.category(reason)
  rescue
    _ -> "error"
  catch
    _, _ -> "error"
  end

  defp to_result("timeout"), do: %{status: 504, kind: "timeout"}
  defp to_result("trap"), do: %{status: 500, kind: "trap"}
  defp to_result("not_active"), do: %{status: 409, kind: nil}
  defp to_result(_), do: %{status: 500, kind: "error"}
end
