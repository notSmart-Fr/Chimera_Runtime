defmodule ChimeraRuntime.Sandbox.WatSubmissionDeterminismPropertyTest do
  # async: false because SQLite is shared across tests and Application env is global.
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 7: Compilation is deterministic across submissions
  # **Validates: Requirements 8.7**

  @env_key ChimeraRuntime.Sandbox.WatSubmission
  @lock_pattern ~r/database is locked|database busy/i

  # Retries `fun` while SQLite reports a lock, whether raised or returned as an error tuple.
  defp retry(fun, attempts \\ 240) do
    case fun.() do
      {:error, reason} = error ->
        if attempts > 0 and inspect(reason) =~ @lock_pattern do
          Process.sleep(250)
          retry(fun, attempts - 1)
        else
          error
        end

      other ->
        other
    end
  rescue
    e ->
      if attempts > 0 and Exception.message(e) =~ @lock_pattern do
        Process.sleep(250)
        retry(fun, attempts - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  setup do
    previous = Application.fetch_env(:chimera_runtime, @env_key)

    # Publisher stub: no saga runs, the Plugin stays in :draft.
    Application.put_env(:chimera_runtime, @env_key,
      publisher: fn _plugin_id, _function_name, _args -> {:ok, %{output: nil}} end
    )

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chimera_runtime, @env_key, value)
        :error -> Application.delete_env(:chimera_runtime, @env_key)
      end
    end)

    :ok
  end

  defp function_name do
    gen all(
          first <- string(?a..?z, length: 1),
          rest <- string([?a..?z, ?0..?9, ?_], max_length: 15)
        ) do
      first <> rest
    end
  end

  defp expression(param_count) do
    const = map(integer(-1000..1000), &"(i32.const #{&1})")

    leaf =
      if param_count > 0 do
        one_of([const, map(integer(0..(param_count - 1)), &"(local.get #{&1})")])
      else
        const
      end

    tree(leaf, fn child ->
      gen all(
            op <- member_of(["i32.add", "i32.sub", "i32.mul"]),
            left <- child,
            right <- child
          ) do
        "(#{op} #{left} #{right})"
      end
    end)
  end

  defp function_def do
    gen all(
          name <- function_name(),
          param_count <- integer(0..3),
          body <- expression(param_count)
        ) do
      params = String.duplicate(" (param i32)", param_count)
      ~s|(func (export "#{name}")#{params} (result i32) #{body})|
    end
  end

  defp valid_wat do
    gen all(
          funcs <-
            uniq_list_of(function_def(),
              min_length: 1,
              max_length: 4,
              uniq_fun: &export_name/1
            )
        ) do
      "(module " <> Enum.join(funcs, " ") <> ")"
    end
  end

  defp export_name(func), do: hd(Regex.run(~r/export "([^"]+)"/, func, capture: :all_but_first))

  defp submit(wat, name) do
    outcome =
      retry(fn ->
        case WatSubmission.run(%{
               name: name,
               wat: wat,
               function_name: "f",
               args: []
             }) do
          %{result: {:error, %{stage: :store}}} = failed -> {:error, failed}
          other -> other
        end
      end)

    outcome
  end

  defp stored_binary(plugin_id) do
    {:ok, plugin} = retry(fn -> Sandbox.get_plugin(plugin_id) end)
    plugin.wasm_binary
  end

  property "submitting the same WAT twice under different names stores identical wasm_binary" do
    check all(wat <- valid_wat(), suffix <- positive_integer(), max_runs: 100) do
      unique = "determinism-#{System.unique_integer([:positive])}-#{suffix}"

      first = submit(wat, unique <> "-a")
      second = submit(wat, unique <> "-b")

      assert %{result: {:ok, _}, plugin_id: id1} = first
      assert %{result: {:ok, _}, plugin_id: id2} = second
      assert is_binary(id1) and is_binary(id2) and id1 != id2

      bin1 = stored_binary(id1)
      bin2 = stored_binary(id2)

      assert is_binary(bin1) and byte_size(bin1) > 0
      assert bin1 == bin2
    end
  end
end
