# Feature: self-service-v1-completion, Property 11: Deploy form validation reports exactly the invalid fields
defmodule ChimeraRuntimeWeb.ControlRoom.DeployFormValidatePropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ChimeraRuntimeWeb.ControlRoom.DeployForm

  @fields [:name, :wat, :function_name, :args, :timeout_ms]

  # Each generator yields `{valid?, value}`, where `value` is a raw param value or
  # `:missing` (the key is then omitted from the params map).
  defp text_field do
    word = string(?a..?z, min_length: 1, max_length: 12)

    one_of([
      map({word, string([?\s, ?\t], max_length: 3)}, fn {w, pad} -> {true, pad <> w <> pad} end),
      map(string([?\s, ?\t, ?\n], max_length: 4), &{false, &1}),
      constant({false, :missing}),
      constant({false, nil}),
      map(integer(), &{false, &1})
    ])
  end

  defp args_field do
    valid_list =
      list_of(one_of([integer(-1000..1000), float(min: -1.0e6, max: 1.0e6)]), max_length: 64)

    one_of([
      map(valid_list, &{true, Jason.encode!(&1)}),
      map(string([?\s, ?\n], max_length: 3), &{true, &1}),
      constant({true, :missing}),
      member_of([
        "{}",
        "\"x\"",
        "null",
        "true",
        "[1,",
        "not json",
        "[\"a\"]",
        "[1, null]",
        "[[1]]"
      ])
      |> map(&{false, &1}),
      map(integer(65..80), fn n -> {false, Jason.encode!(List.duplicate(1, n))} end),
      constant({false, String.duplicate("1", 5000)})
    ])
  end

  defp timeout_field do
    one_of([
      map(integer(1..600_000), &{true, Integer.to_string(&1)}),
      map(integer(1..600_000), &{true, " " <> Integer.to_string(&1) <> " "}),
      member_of(["0", "-1", "600001", "abc", "", "  ", "1.5", "5x", "1e3", "999999999"])
      |> map(&{false, &1}),
      constant({false, :missing}),
      constant({false, 500})
    ])
  end

  defp form do
    gen all(
          {n_ok, n} <- text_field(),
          {w_ok, w} <- text_field(),
          {f_ok, f} <- text_field(),
          {a_ok, a} <- args_field(),
          {t_ok, t} <- timeout_field()
        ) do
      entries = [name: n, wat: w, function_name: f, args: a, timeout_ms: t]

      params =
        for {key, value} <- entries, value != :missing, into: %{} do
          {Atom.to_string(key), value}
        end

      # A missing `args` key is treated as blank, which is valid.
      invalid =
        [name: n_ok, wat: w_ok, function_name: f_ok, args: a_ok, timeout_ms: t_ok]
        |> Enum.reject(fn {_field, ok?} -> ok? end)
        |> Enum.map(&elem(&1, 0))
        |> MapSet.new()

      {params, invalid}
    end
  end

  property "validate/1 reports exactly the invalid fields and never raises" do
    check all({params, invalid} <- form(), max_runs: 200) do
      case DeployForm.validate(params) do
        {:ok, validated} ->
          assert MapSet.size(invalid) == 0
          assert Map.keys(validated) |> Enum.sort() == Enum.sort(@fields)

        {:error, errors} ->
          keys = Enum.map(errors, &elem(&1, 0))
          assert Enum.uniq(keys) == keys
          assert MapSet.new(keys) == invalid
          assert Enum.all?(errors, fn {_k, msg} -> is_binary(msg) and msg != "" end)
      end
    end
  end

  property "validate/1 never raises on arbitrary input" do
    junk =
      one_of([
        term(),
        map_of(string(:printable, max_length: 15), term(), max_length: 6),
        map(
          list_of({member_of(Enum.map(@fields, &Atom.to_string/1)), term()}, max_length: 5),
          &Map.new/1
        )
      ])

    check all(input <- junk, max_runs: 100) do
      case DeployForm.validate(input) do
        {:ok, _} -> :ok
        {:error, errors} -> assert Enum.all?(errors, fn {k, _} -> k in @fields end)
      end
    end
  end
end
