defmodule ChimeraRuntime.Sandbox.WatSubmissionOversizePropertyTest do
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Sandbox.WatCompiler
  alias ChimeraRuntime.Sandbox.WatSubmission

  # Feature: self-service-v1-completion, Property 4: Oversize WAT is rejected without compiling
  # **Validates: Requirements 2.3, 8.5**

  @max_bytes 1_048_576
  @lock_pattern ~r/database is locked|database busy/i

  defp retry(fun, attempts \\ 40) do
    fun.()
  rescue
    e ->
      if attempts > 0 and Exception.message(e) =~ @lock_pattern do
        Process.sleep(250)
        retry(fun, attempts - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp plugin_count, do: retry(fn -> Ash.count!(Plugin) end)

  # Builds a binary of `@max_bytes + offset` bytes from a filler chunk.
  defp oversize_wat(offset, filler) do
    :binary.copy(filler, div(@max_bytes + offset, byte_size(filler)) + 1)
    |> binary_part(0, @max_bytes + offset)
  end

  defp filler do
    member_of([
      " ",
      "(",
      "x",
      <<0>>,
      <<255>>,
      "(module)",
      "(module (func (export \"f\")))\n"
    ])
  end

  property "oversize WAT is rejected with :wat_too_large without compiling or storing" do
    check all(
            offset <- one_of([member_of([1, 2]), integer(1..4_096)]),
            filler <- filler(),
            params_name <- string(:alphanumeric, min_length: 1, max_length: 20),
            max_runs: 100
          ) do
      wat = oversize_wat(offset, filler)
      assert byte_size(wat) == @max_bytes + offset

      before_count = plugin_count()

      :erlang.trace_pattern({WatCompiler, :compile, 1}, true, [:local])
      :erlang.trace(self(), true, [:call])

      result =
        try do
          WatSubmission.submit(%{
            name: params_name,
            wat: wat,
            function_name: "f",
            args: []
          })
        after
          :erlang.trace(self(), false, [:call])
        end

      assert {:error, failure} = result
      assert failure.reason == :wat_too_large
      assert failure.field == :wat

      refute_received {:trace, _, :call, {WatCompiler, :compile, _}}
      assert plugin_count() == before_count
    end
  end
end
