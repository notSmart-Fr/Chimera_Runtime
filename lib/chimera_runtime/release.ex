defmodule ChimeraRuntime.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :chimera_runtime

  @doc """
  Runs Ecto migrations, then seeds the Showcase plugins (`math-adder`,
  `divide-fault`, `rogue-looper`). Both steps are idempotent, so this is safe to
  run on every container start.
  """
  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end

    seed()
  end

  @doc """
  Seeds the Showcase plugins. Starts the full application (the endpoint does not
  listen unless `PHX_SERVER` is set) because compiling plugins needs the runtime.
  Raises if seeding fails so a broken boot is visible.
  """
  def seed do
    load_app()
    {:ok, _} = Application.ensure_all_started(@app)

    case ChimeraRuntime.Seeds.Showcase.run() do
      {:ok, results} ->
        Enum.each(results, fn {name, outcome} -> IO.puts("seed #{name}: #{outcome}") end)

      {:error, {name, reason}} ->
        raise "Showcase seed failed for #{name}: #{inspect(reason)}"
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
