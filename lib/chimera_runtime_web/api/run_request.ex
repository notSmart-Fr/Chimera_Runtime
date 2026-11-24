defmodule ChimeraRuntimeWeb.Api.RunRequest do
  @moduledoc """
  Pure validation of a decoded Run API request body. Total: never raises.
  """

  @max_name_bytes 255
  @max_args 64

  @spec parse(term()) ::
          {:ok, %{function_name: String.t(), args: [number()]}}
          | {:error, String.t()}
  def parse(%{} = body) when not is_struct(body) do
    with {:ok, name} <- fetch_name(body),
         {:ok, args} <- fetch_args(body) do
      {:ok, %{function_name: name, args: args}}
    end
  end

  def parse(_), do: {:error, "body"}

  defp fetch_name(%{"function_name" => name})
       when is_binary(name) and byte_size(name) >= 1 and byte_size(name) <= @max_name_bytes,
       do: {:ok, name}

  defp fetch_name(_), do: {:error, "function_name"}

  defp fetch_args(%{"args" => args}) when is_list(args) do
    if valid_args?(args), do: {:ok, args}, else: {:error, "args"}
  end

  defp fetch_args(%{"args" => _}), do: {:error, "args"}
  defp fetch_args(_), do: {:ok, []}

  # Proper list of at most @max_args numbers; improper lists are rejected.
  defp valid_args?(args), do: valid_args?(args, 0)

  defp valid_args?([], _count), do: true

  defp valid_args?([head | tail], count) when is_number(head) and count < @max_args,
    do: valid_args?(tail, count + 1)

  defp valid_args?(_, _), do: false
end
