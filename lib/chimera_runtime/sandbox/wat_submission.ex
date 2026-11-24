defmodule ChimeraRuntime.Sandbox.WatSubmission do
  @moduledoc """
  Validates, compiles, stores and publishes one WAT module.

  `run/1` and `submit/1` are total: no raise, exit or throw reaches the caller.

  Checks run in this order, and the first failure is the only one reported:
  WAT type, empty, size, compile, name, verification, `timeout_ms`. Nothing is
  stored until every check has passed.

  Test seams are read from
  `Application.get_env(:chimera_runtime, ChimeraRuntime.Sandbox.WatSubmission, [])`:

    * `:creator` - `(attrs -> {:ok, plugin} | {:error, term})`, default `&Sandbox.create_plugin/1`
    * `:publisher` - `(plugin_id, function_name, args -> result)`, default
      `&PublishPluginReactor.publish/3`
  """

  alias ChimeraRuntime.Orchestration.PublishPluginReactor
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.WatCompiler

  @max_wat_bytes 1_048_576
  @max_name_chars 255
  @max_function_name_bytes 255
  @max_args 64
  @max_timeout_ms 600_000

  defmodule Outcome do
    @moduledoc """
    Result of `WatSubmission.run/1`. `plugin_id` is set once a Plugin was created.
    """
    defstruct [:result, :plugin_id]

    @type t :: %__MODULE__{
            result: {:ok, map()} | {:error, map()},
            plugin_id: String.t() | nil
          }
  end

  @type success :: %{plugin: struct(), verification: %{output: term()}}
  @type failure :: map()

  @doc "Runs the pipeline and returns only the result tuple."
  @spec submit(term()) :: {:ok, success()} | {:error, failure()}
  def submit(params), do: params |> run() |> Map.fetch!(:result)

  @doc "Runs the pipeline and returns the result together with the created Plugin id."
  @spec run(term()) :: Outcome.t()
  def run(params) do
    do_run(params)
  rescue
    e -> unexpected_outcome({:raised, Exception.message(e)})
  catch
    kind, value -> unexpected_outcome({kind, inspect(value, limit: 20)})
  end

  defp do_run(params) do
    params = if is_map(params), do: params, else: %{}

    with :ok <- check_wat(Map.get(params, :wat)),
         {:ok, wasm} <- compile(Map.get(params, :wat)),
         {:ok, name} <- check_name(Map.get(params, :name)),
         {:ok, function_name, args} <- check_verification(params),
         {:ok, timeout_ms} <- check_timeout(Map.get(params, :timeout_ms)),
         {:ok, plugin} <-
           create_draft(%{
             name: name,
             wat: params.wat,
             wasm: wasm,
             timeout_ms: timeout_ms
           }) do
      id = plugin_id(plugin)
      %Outcome{result: safe_publish(id, function_name, args), plugin_id: id}
    else
      {:error, failure} -> %Outcome{result: {:error, failure}, plugin_id: nil}
    end
  end

  # -- checks -------------------------------------------------------------

  defp check_wat(wat) when not is_binary(wat), do: invalid(:invalid_wat, :wat)
  defp check_wat(<<>>), do: invalid(:empty_wat, :wat)

  defp check_wat(wat) when byte_size(wat) > @max_wat_bytes, do: invalid(:wat_too_large, :wat)

  defp check_wat(_wat), do: :ok

  defp compile(wat) do
    case WatCompiler.compile(wat) do
      {:ok, wasm} when is_binary(wasm) and byte_size(wasm) > 0 ->
        {:ok, wasm}

      {:ok, _other} ->
        compile_failure("WAT compilation produced no output")

      {:error, detail} ->
        compile_failure(detail)
    end
  end

  defp compile_failure(detail) do
    {:error, %{stage: :wat_compile, reason: :compile_failed, field: :wat, detail: detail}}
  end

  defp check_name(name) when is_binary(name) do
    trimmed = String.trim(name)

    if String.length(trimmed) in 1..@max_name_chars//1 do
      {:ok, trimmed}
    else
      invalid(:invalid_name, :name)
    end
  end

  defp check_name(_name), do: invalid(:invalid_name, :name)

  defp check_verification(params) do
    function_name = Map.get(params, :function_name)
    args = Map.get(params, :args)

    cond do
      not (is_binary(function_name) and byte_size(function_name) in 1..@max_function_name_bytes//1) ->
        invalid(:invalid_verification, :function_name)

      not valid_args?(args) ->
        invalid(:invalid_verification, :args)

      true ->
        {:ok, function_name, args}
    end
  end

  defp valid_args?(args), do: proper_list_within?(args, @max_args)

  defp proper_list_within?([], _left), do: true
  defp proper_list_within?([_ | _], 0), do: false
  defp proper_list_within?([_ | rest], left), do: proper_list_within?(rest, left - 1)
  defp proper_list_within?(_other, _left), do: false

  defp check_timeout(nil), do: {:ok, nil}

  defp check_timeout(timeout) when is_integer(timeout) and timeout in 1..@max_timeout_ms//1,
    do: {:ok, timeout}

  defp check_timeout(_timeout), do: invalid(:invalid_timeout, :timeout_ms)

  defp invalid(reason, field) do
    {:error, %{stage: :validate, reason: reason, field: field, detail: nil}}
  end

  # -- store --------------------------------------------------------------

  defp create_draft(%{name: name, wat: wat, wasm: wasm, timeout_ms: timeout_ms}) do
    attrs =
      %{name: name, source_code: wat, wasm_binary: wasm}
      |> put_timeout(timeout_ms)

    case call_creator(attrs) do
      {:ok, plugin} -> {:ok, plugin}
      {:error, error} -> {:error, map_store_error(error)}
      other -> {:error, map_store_error(other)}
    end
  end

  defp put_timeout(attrs, nil), do: attrs
  defp put_timeout(attrs, timeout_ms), do: Map.put(attrs, :timeout_ms, timeout_ms)

  defp call_creator(attrs) do
    creator = config(:creator, &Sandbox.create_plugin/1)
    creator.(attrs)
  rescue
    e -> {:error, e}
  catch
    kind, value -> {:error, {kind, value}}
  end

  @doc false
  @spec map_store_error(term()) :: failure()
  def map_store_error(error) do
    if name_taken?(error) do
      %{stage: :store, reason: :name_taken, field: :name, detail: nil}
    else
      %{stage: :store, reason: :store_failed, field: nil, detail: nil}
    end
  end

  defp name_taken?(%{errors: errors}) when is_list(errors), do: Enum.any?(errors, &name_taken?/1)

  defp name_taken?(%{field: :name, message: message}) when is_binary(message),
    do: String.contains?(message, "has already been taken")

  defp name_taken?(_other), do: false

  # -- publish ------------------------------------------------------------

  defp safe_publish(plugin_id, function_name, args) do
    publisher = config(:publisher, &PublishPluginReactor.publish/3)

    case publisher.(plugin_id, function_name, args) do
      {:ok, _result} = ok -> ok
      {:error, _failure} = error -> error
      other -> unexpected_failure(plugin_id, {:unexpected_return, inspect(other, limit: 20)})
    end
  rescue
    e -> unexpected_failure(plugin_id, {:raised, Exception.message(e)})
  catch
    kind, value -> unexpected_failure(plugin_id, {kind, inspect(value, limit: 20)})
  end

  defp unexpected_failure(plugin_id, detail) do
    {:error,
     %{
       stage: :verify,
       reason: {:unexpected, detail},
       plugin_state: plugin_state(plugin_id),
       compensation: :not_needed
     }}
  end

  defp unexpected_outcome(detail) do
    %Outcome{
      result:
        {:error,
         %{
           stage: :store,
           reason: :store_failed,
           field: nil,
           detail: inspect(detail, limit: 20, printable_limit: 200)
         }},
      plugin_id: nil
    }
  end

  defp plugin_id(%{id: id}), do: id
  defp plugin_id(_other), do: nil

  defp plugin_state(plugin_id) do
    case Sandbox.get_plugin(plugin_id, not_found_error?: false) do
      {:ok, %{state: state}} when state in [:draft, :compiling, :active, :quarantined] -> state
      _ -> :unknown
    end
  rescue
    _ -> :unknown
  catch
    _, _ -> :unknown
  end

  defp config(key, default) do
    :chimera_runtime
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end
end
