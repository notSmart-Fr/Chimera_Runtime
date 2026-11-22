# Seeds the Showcase plugins. Idempotent. Run as:
#
#     mix run priv/repo/seeds.exs

case ChimeraRuntime.Seeds.Showcase.run() do
  {:ok, results} ->
    Enum.each(results, fn {name, outcome} -> IO.puts("#{name}: #{outcome}") end)

  {:error, {name, reason}} ->
    IO.puts(:stderr, "Seeding failed for #{name}: #{inspect(reason)}")
    System.halt(1)
end
