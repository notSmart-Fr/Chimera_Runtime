defmodule ChimeraRuntime.Seeds.Showcase do
  @moduledoc """
  Idempotent seed for the three Showcase_Plugins: `math-adder`, `divide-fault` and
  `rogue-looper`.

  Plugins are created through the Sandbox code interface. An existing Plugin with the same
  name, in any state, is skipped and never modified. No Execution records are created.
  """

  require Ash.Query

  alias ChimeraRuntime.Chaos
  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin

  @type outcome :: :created | :skipped
  @type result :: {String.t(), outcome()}

  @header <<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00>>

  # Same bytes as ChimeraRuntime.WasmFixtures.add/0. Exports `add(i32, i32) -> i32`.
  @add @header <>
         <<
           # type section: (i32, i32) -> i32
           0x01,
           0x07,
           0x01,
           0x60,
           0x02,
           0x7F,
           0x7F,
           0x01,
           0x7F,
           # function section: one function of type 0
           0x03,
           0x02,
           0x01,
           0x00,
           # export section: "add" = func 0
           0x07,
           0x07,
           0x01,
           0x03,
           "add",
           0x00,
           0x00,
           # code section: local.get 0; local.get 1; i32.add; end
           0x0A,
           0x09,
           0x01,
           0x07,
           0x00,
           0x20,
           0x00,
           0x20,
           0x01,
           0x6A,
           0x0B
         >>

  # Same bytes as ChimeraRuntime.WasmFixtures.divide_by_zero/0. Exports `run() -> i32`.
  @divide_by_zero @header <>
                    <<
                      # type section: () -> i32
                      0x01,
                      0x05,
                      0x01,
                      0x60,
                      0x00,
                      0x01,
                      0x7F,
                      # function section: one function of type 0
                      0x03,
                      0x02,
                      0x01,
                      0x00,
                      # export section: "run" = func 0
                      0x07,
                      0x07,
                      0x01,
                      0x03,
                      "run",
                      0x00,
                      0x00,
                      # code section: i32.const 1; i32.const 0; i32.div_s; end
                      0x0A,
                      0x09,
                      0x01,
                      0x07,
                      0x00,
                      0x41,
                      0x01,
                      0x41,
                      0x00,
                      0x6D,
                      0x0B
                    >>

  @doc "The three Showcase_Plugin specs, in seed order."
  @spec specs() :: [map()]
  def specs do
    [
      %{name: "math-adder", wasm: @add, timeout_ms: 500, activate?: true},
      %{name: "divide-fault", wasm: @divide_by_zero, timeout_ms: 500, activate?: true},
      %{name: "rogue-looper", wasm: Chaos.Plugin.wasm(), timeout_ms: 250, activate?: false}
    ]
  end

  @doc "Seeds all Showcase_Plugins."
  @spec run() :: {:ok, [result()]} | {:error, {String.t(), term()}}
  def run, do: run(specs(), [])

  @doc """
  Seeds the given specs in order, stopping at the first error.

  Options: `:create`, a one-arity function (default `&Sandbox.create_plugin/1`).
  """
  @spec run([map()], keyword()) :: {:ok, [result()]} | {:error, {String.t(), term()}}
  def run(specs, opts) do
    create = Keyword.get(opts, :create, &Sandbox.create_plugin/1)

    specs
    |> Enum.reduce_while({:ok, []}, fn spec, {:ok, acc} ->
      case seed_one(spec, create) do
        {:ok, outcome} -> {:cont, {:ok, [{spec.name, outcome} | acc]}}
        {:error, reason} -> {:halt, {:error, {spec.name, reason}}}
      end
    end)
    |> case do
      {:ok, results} -> {:ok, Enum.reverse(results)}
      {:error, _} = error -> error
    end
  end

  defp seed_one(spec, create) do
    case find(spec.name) do
      {:ok, nil} -> create(spec, create)
      {:ok, _plugin} -> {:ok, :skipped}
      {:error, _} = error -> error
    end
  end

  defp find(name) do
    Plugin
    |> Ash.Query.filter(name == ^name)
    |> Ash.read_one(domain: Sandbox)
  end

  defp create(spec, create) do
    attrs = %{name: spec.name, wasm_binary: spec.wasm, timeout_ms: spec.timeout_ms}

    case create.(attrs) do
      {:ok, plugin} -> finish(plugin, spec.activate?)
      {:error, error} -> if unique_name_error?(error), do: {:ok, :skipped}, else: {:error, error}
    end
  end

  defp finish(_plugin, false), do: {:ok, :created}

  defp finish(plugin, true) do
    with {:ok, plugin} <- Sandbox.compile_plugin(plugin),
         {:ok, _plugin} <- Sandbox.activate_plugin(plugin) do
      {:ok, :created}
    end
  end

  defp unique_name_error?(%{errors: errors}) when is_list(errors) do
    Enum.any?(errors, fn
      %{field: :name} -> true
      _ -> false
    end)
  end

  defp unique_name_error?(_), do: false
end
