defmodule ChimeraRuntimeWeb.Api.RunRequestPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ChimeraRuntimeWeb.Api.RunRequest

  defp number, do: one_of([integer(), float()])

  defp name_value do
    one_of([
      # Boundary-heavy binary lengths: 0, 1, 255, 256 and random sizes.
      bind(one_of([member_of([0, 1, 254, 255, 256, 257]), integer(0..400)]), fn size ->
        constant(String.duplicate("a", size))
      end),
      binary(max_length: 300),
      integer(),
      float(),
      boolean(),
      constant(nil),
      list_of(integer(), max_length: 3),
      map_of(string(:alphanumeric), integer(), max_length: 2)
    ])
  end

  defp args_value do
    one_of([
      bind(one_of([member_of([0, 1, 63, 64, 65]), integer(0..80)]), fn size ->
        list_of(number(), length: size)
      end),
      list_of(one_of([number(), string(:alphanumeric), constant(nil), boolean()]),
        max_length: 70
      ),
      string(:alphanumeric),
      integer(),
      constant(nil),
      map_of(string(:alphanumeric), integer(), max_length: 2)
    ])
  end

  defp body_gen do
    gen all(
          name <- one_of([constant(:absent), name_value()]),
          args <- one_of([constant(:absent), args_value()]),
          extra <- map_of(string(:alphanumeric), integer(), max_length: 2)
        ) do
      extra
      |> Map.drop(["function_name", "args"])
      |> put_unless_absent("function_name", name)
      |> put_unless_absent("args", args)
    end
  end

  defp put_unless_absent(map, _key, :absent), do: map
  defp put_unless_absent(map, key, value), do: Map.put(map, key, value)

  defp valid_name?(name), do: is_binary(name) and byte_size(name) in 1..255

  defp valid_args?(args),
    do: is_list(args) and length(args) <= 64 and Enum.all?(args, &is_number/1)

  # Feature: self-service-v1-completion, Property 15: Run request parsing accepts exactly the valid shapes
  # **Validates: Requirements 7.1, 7.6**
  property "parse/1 accepts exactly the valid shapes and names the offending field otherwise" do
    check all(body <- body_gen(), max_runs: 200) do
      name = Map.get(body, "function_name")
      args = Map.get(body, "args", [])

      expected =
        cond do
          not valid_name?(name) -> {:error, "function_name"}
          not valid_args?(args) -> {:error, "args"}
          true -> {:ok, %{function_name: name, args: args}}
        end

      assert RunRequest.parse(body) == expected
    end
  end

  # Feature: self-service-v1-completion, Property 15: Run request parsing accepts exactly the valid shapes
  # **Validates: Requirements 7.1, 7.6**
  property "parse/1 never raises and rejects any non-map body" do
    check all(
            body <-
              one_of([
                integer(),
                binary(),
                list_of(integer(), max_length: 3),
                constant(nil),
                atom(:alphanumeric)
              ]),
            max_runs: 100
          ) do
      assert {:error, field} = RunRequest.parse(body)
      assert is_binary(field)
    end
  end

  test "missing args default to an empty list" do
    assert {:ok, %{function_name: "f", args: []}} = RunRequest.parse(%{"function_name" => "f"})
  end
end
