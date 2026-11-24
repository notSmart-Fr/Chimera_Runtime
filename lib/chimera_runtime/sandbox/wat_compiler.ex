defmodule ChimeraRuntime.Sandbox.WatCompiler do
  @moduledoc """
  Compiles WebAssembly Text (WAT) into a Wasm binary with `Wasmex.Wat.to_wasm/1`.

  Every failure, including a raise, exit or throw from the NIF, is returned as
  `{:error, text}` where `text` is a non-empty printable string of at most
  500 characters.
  """

  @max_error_chars 500
  @fallback_error "WAT compilation failed"

  @doc """
  Compiles `wat`. Non-binaries are rejected without calling the NIF.
  """
  @spec compile(term()) :: {:ok, binary()} | {:error, String.t()}
  def compile(wat) when is_binary(wat) do
    case Wasmex.Wat.to_wasm(wat) do
      {:ok, wasm} -> {:ok, wasm}
      {:error, reason} -> {:error, describe_error(reason)}
    end
  rescue
    exception -> {:error, describe_error(exception)}
  catch
    kind, reason -> {:error, describe_error({kind, reason})}
  end

  def compile(_other), do: {:error, "WAT source must be a string"}

  @doc """
  Turns any error term into a non-empty printable string of at most 500 characters.
  """
  @spec describe_error(term()) :: String.t()
  def describe_error(term) do
    term
    |> render()
    |> String.slice(0, @max_error_chars)
    |> String.trim()
    |> case do
      "" -> @fallback_error
      text -> text
    end
  end

  defp render(term) when is_binary(term) do
    if String.printable?(term) do
      String.trim(term)
    else
      inspect_term(term)
    end
  end

  defp render(term), do: inspect_term(term)

  defp inspect_term(term) do
    inspect(term, limit: 20, printable_limit: 500)
  rescue
    _ -> @fallback_error
  end
end
