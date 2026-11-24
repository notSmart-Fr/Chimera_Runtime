defmodule ChimeraRuntime.Sandbox.Plugin.PublishWat do
  @moduledoc """
  Implementation of the generic Plugin action `:publish_wat` (MCP tool `publish_plugin`).

  `check_wat/1` runs first and is pure, so an oversize `wat` creates no Plugin.
  The result is built from named fields only (`id`, `name`, `state`, `output`),
  so `wasm_binary` and `source_code` never appear. Failure messages come from
  `WatSubmission.Failure.describe/1` and are at most 300 characters. Total: no
  raise, exit or throw escapes.
  """
  use Ash.Resource.Actions.Implementation

  alias ChimeraRuntime.Sandbox.Plugin.Run
  alias ChimeraRuntime.Sandbox.WatSubmission
  alias ChimeraRuntime.Sandbox.WatSubmission.Failure

  @max_mcp_wat_bytes 49_152
  @max_message 300

  @impl true
  def run(input, _opts, _context) do
    do_run(input)
  rescue
    _ ->
      {:error, to_error(nil, "Submission failed at stage unknown: an unexpected error occurred.")}
  catch
    _, _ ->
      {:error, to_error(nil, "Submission failed at stage unknown: an unexpected error occurred.")}
  end

  @doc """
  Pure bound check for the MCP `wat` argument: 1 to 49,152 bytes returns `:ok`,
  anything else returns `{:error, field: :wat, message: message}`.
  """
  @spec check_wat(term()) :: :ok | {:error, [field: :wat, message: String.t()]}
  def check_wat(wat) when is_binary(wat) and byte_size(wat) in 1..@max_mcp_wat_bytes//1, do: :ok

  def check_wat(wat) when is_binary(wat) and byte_size(wat) == 0,
    do: {:error, field: :wat, message: "wat must not be empty"}

  def check_wat(wat) when is_binary(wat),
    do: {:error, field: :wat, message: "wat must be at most #{@max_mcp_wat_bytes} bytes"}

  def check_wat(_other), do: {:error, field: :wat, message: "wat must be a string"}

  defp do_run(input) do
    wat = Ash.ActionInput.get_argument(input, :wat)

    case check_wat(wat) do
      :ok ->
        params = %{
          name: Ash.ActionInput.get_argument(input, :name),
          wat: wat,
          function_name: Ash.ActionInput.get_argument(input, :function_name),
          args: input |> Ash.ActionInput.get_argument(:args) |> Run.unwrap_args(),
          timeout_ms: Ash.ActionInput.get_argument(input, :timeout_ms)
        }

        params |> WatSubmission.run() |> map_outcome()

      {:error, field: field, message: message} ->
        {:error, to_error(field, message)}
    end
  end

  defp map_outcome(%WatSubmission.Outcome{result: {:ok, %{plugin: plugin} = success}}) do
    output = success |> Map.get(:verification, %{}) |> Map.get(:output)

    {:ok,
     %{
       "id" => Map.get(plugin, :id),
       "name" => Map.get(plugin, :name),
       "state" => "active",
       "output" => output
     }}
  end

  defp map_outcome(%WatSubmission.Outcome{result: {:error, failure}, plugin_id: plugin_id}) do
    %{field: field, message: message} = Failure.describe(failure)
    {:error, to_error(field, with_plugin(message, plugin_id, failure))}
  end

  defp map_outcome(_other),
    do:
      {:error, to_error(nil, "Submission failed at stage unknown: an unexpected error occurred.")}

  defp with_plugin(message, nil, _failure), do: message

  defp with_plugin(message, plugin_id, failure) do
    state =
      case failure do
        %{plugin_state: state} when is_atom(state) and not is_nil(state) -> state
        _ -> :unknown
      end

    String.slice("#{message} plugin_id=#{plugin_id} state=#{state}", 0, @max_message)
  end

  defp to_error(nil, message), do: Ash.Error.Action.InvalidArgument.exception(message: message)

  defp to_error(field, message),
    do: Ash.Error.Action.InvalidArgument.exception(field: field, message: message)
end
