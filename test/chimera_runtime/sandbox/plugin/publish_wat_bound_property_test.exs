# Feature: self-service-v1-completion, Property 13: The MCP wat bound is exactly 1 to 49,152 bytes
defmodule ChimeraRuntime.Sandbox.Plugin.PublishWatBoundPropertyTest do
  # async: false because SQLite is shared across tests.
  use ChimeraRuntime.DataCase, async: false
  use ExUnitProperties

  alias ChimeraRuntime.Sandbox
  alias ChimeraRuntime.Sandbox.Plugin
  alias ChimeraRuntime.Sandbox.Plugin.PublishWat

  @max 49_152

  defp retry(fun, attempts \\ 40) do
    fun.()
  rescue
    e ->
      if attempts > 0 and Exception.message(e) =~ "database is locked" do
        Process.sleep(50)
        retry(fun, attempts - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp plugin_count, do: retry(fn -> Ash.count!(Plugin, domain: Sandbox) end)

  defp run_publish(wat) do
    Plugin
    |> Ash.ActionInput.for_action(:publish_wat, %{
      name: "bound-#{System.unique_integer([:positive])}",
      wat: wat,
      function_name: "add",
      args: []
    })
    |> Ash.run_action(domain: Sandbox)
  end

  defp size_gen do
    StreamData.frequency([
      {2, StreamData.member_of([1, 2, @max - 1, @max])},
      {2, StreamData.integer(1..@max)},
      {2, StreamData.member_of([@max + 1, @max + 2])},
      {2, StreamData.integer((@max + 1)..(@max * 2))},
      {1, StreamData.constant(0)}
    ])
  end

  # Feature: self-service-v1-completion, Property 13: The MCP wat bound is exactly 1 to 49,152 bytes
  property "check_wat/1 returns :ok iff the byte size is in 1..49152, else an error on :wat" do
    check all(
            size <- size_gen(),
            byte <- StreamData.member_of([?a, ?(, ?\s, 0xC3]),
            max_runs: 100
          ) do
      wat = String.duplicate(<<byte>>, size)

      if size in 1..@max do
        assert PublishWat.check_wat(wat) == :ok
      else
        assert {:error, opts} = PublishWat.check_wat(wat)
        assert Keyword.get(opts, :field) == :wat
        assert is_binary(Keyword.get(opts, :message))
      end
    end
  end

  property "non-binary wat values are rejected with an error on :wat" do
    check all(
            value <-
              StreamData.one_of([
                StreamData.integer(),
                StreamData.atom(:alphanumeric),
                StreamData.list_of(StreamData.integer(), max_length: 5),
                StreamData.constant(nil)
              ]),
            max_runs: 100
          ) do
      assert {:error, opts} = PublishWat.check_wat(value)
      assert Keyword.get(opts, :field) == :wat
    end
  end

  # Feature: self-service-v1-completion, Property 13: The MCP wat bound is exactly 1 to 49,152 bytes
  property "an out-of-bound wat via :publish_wat is rejected and creates no Plugin" do
    check all(
            size <-
              StreamData.frequency([
                {1, StreamData.constant(0)},
                {1, StreamData.constant(@max + 1)},
                {3, StreamData.integer((@max + 1)..(@max + 4_096))}
              ]),
            max_runs: 100,
            max_shrinking_steps: 5
          ) do
      before_count = plugin_count()

      assert {:error, error} = run_publish(String.duplicate("a", size))
      assert Exception.message(error) =~ "wat"

      assert plugin_count() == before_count
    end
  end
end
