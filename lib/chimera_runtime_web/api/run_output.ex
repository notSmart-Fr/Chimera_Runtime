defmodule ChimeraRuntimeWeb.Api.RunOutput do
  @moduledoc """
  Makes Engine output values encodable by Jason by replacing non-finite
  numbers (NaN, infinities, as atoms or their `inspect/1` form) with strings.
  Total: never raises.
  """

  @non_finite [
    :nan,
    :NaN,
    :inf,
    :infinity,
    :neg_infinity,
    :"-inf",
    :"-infinity",
    :negative_infinity
  ]

  @spec output_json(term()) :: term()
  def output_json(values) when is_list(values), do: Enum.map(values, &convert/1)
  def output_json(value), do: convert(value)

  defp convert(value) when is_atom(value) and value in @non_finite, do: inspect(value)
  defp convert(value) when is_float(value), do: value
  defp convert(value) when is_list(value), do: map_list(value)
  defp convert(value), do: value

  defp map_list([]), do: []
  defp map_list([head | tail]), do: [convert(head) | map_list(tail)]
  defp map_list(improper), do: convert(improper)
end
