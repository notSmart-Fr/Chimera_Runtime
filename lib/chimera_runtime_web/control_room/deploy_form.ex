defmodule ChimeraRuntimeWeb.ControlRoom.DeployForm do
  @moduledoc """
  Pure, total validation for the Control Room Deploy panel. Form params use string
  keys; a validated result uses the atom keys expected by
  `ChimeraRuntime.Sandbox.WatSubmission`.
  """

  alias ChimeraRuntime.Sandbox.WatSubmission.Failure
  alias ChimeraRuntimeWeb.ControlRoom.ArgsCodec

  @max_timeout_ms 600_000

  @sample_wat """
  (module
    (func (export "multiply") (param i32 i32) (result i32)
      local.get 0
      local.get 1
      i32.mul))
  """

  @doc "Initial form values."
  @spec defaults() :: %{String.t() => String.t()}
  def defaults do
    %{"name" => "", "wat" => "", "function_name" => "", "args" => "", "timeout_ms" => "500"}
  end

  @doc "Sample WAT, function name and arguments (`multiply (i32, i32) -> i32`, no imports)."
  @spec sample() :: %{String.t() => String.t()}
  def sample do
    %{"wat" => @sample_wat, "function_name" => "multiply", "args" => "[6, 7]"}
  end

  @doc "Replaces only `wat`, `function_name` and `args`; keeps `name` and `timeout_ms`."
  @spec apply_sample(term()) :: map()
  def apply_sample(params) when is_map(params), do: Map.merge(params, sample())
  def apply_sample(_other), do: Map.merge(defaults(), sample())

  @doc """
  Validates form params. Returns `{:ok, params}` or `{:error, errors}` with one
  message per invalid field. Never raises.
  """
  @spec validate(term()) :: {:ok, map()} | {:error, [{atom(), String.t()}]}
  def validate(params) do
    params = if is_map(params), do: params, else: %{}

    name = params |> text("name") |> String.trim()
    wat = text(params, "wat")
    function_name = params |> text("function_name") |> String.trim()
    timeout = params |> text("timeout_ms") |> String.trim()

    checks = [
      {:name, require_present(name, "Name is required")},
      {:wat, require_present(String.trim(wat), "WAT source is required")},
      {:function_name, require_present(function_name, "Function name is required")},
      {:args, parse_args(text(params, "args"))},
      {:timeout_ms, parse_timeout(timeout)}
    ]

    case for({field, {:error, msg}} <- checks, do: {field, msg}) do
      [] ->
        {:ok,
         %{
           name: name,
           wat: wat,
           function_name: function_name,
           args: checks[:args] |> elem(1),
           timeout_ms: checks[:timeout_ms] |> elem(1)
         }}

      errors ->
        {:error, errors}
    end
  rescue
    _ -> {:error, [wat: "Form could not be validated"]}
  end

  @doc "Human-readable message for any submission or saga failure. Never raises."
  @spec failure_message(term()) :: String.t()
  def failure_message(failure), do: Failure.describe(failure).message

  defp text(params, key) do
    case Map.get(params, key) do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp require_present("", message), do: {:error, message}
  defp require_present(value, _message), do: {:ok, value}

  defp parse_timeout(text) do
    case Integer.parse(text) do
      {n, ""} when n >= 1 and n <= @max_timeout_ms -> {:ok, n}
      _ -> {:error, "Timeout must be a whole number from 1 to #{@max_timeout_ms} ms"}
    end
  end

  defp parse_args(text) do
    case ArgsCodec.parse(text) do
      {:ok, args} -> {:ok, args}
      {:error, reason} -> {:error, args_message(reason)}
    end
  end

  defp args_message(:too_large), do: "Arguments are larger than 4096 bytes"
  defp args_message(:invalid_json), do: "Arguments are not valid JSON"
  defp args_message({:not_array, kind}), do: "Arguments must be a JSON array, got #{kind}"
  defp args_message({:too_many, n}), do: "At most 64 arguments are allowed, got #{n}"

  defp args_message({:bad_element, index, kind}),
    do: "Argument #{index} must be a number, got #{kind}"
end
