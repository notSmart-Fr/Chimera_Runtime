defmodule Kiro.AgentProfilesTest do
  use ExUnit.Case, async: true

  @agents_dir Path.expand("../../.kiro/agents", __DIR__)
  @expected_files ["the-conjurer.md", "the-gravedigger.md", "the-inquisitor.md"]
  @mcp_tools ~w(list_plugins run_plugin inspect_execution_metrics quarantine_plugin publish_plugin)
  @required_keys ~w(name description resources mcpServers)
  @required_headings ["Role", "Allowed Tools", "Procedure", "Output Format"]
  @mcp_url "http://localhost:4000/mcp"

  defp read!(file), do: File.read!(Path.join(@agents_dir, file))

  defp parse(text) do
    [_, front, body] = Regex.run(~r/\A---\r?\n(.*?)\r?\n---\r?\n(.*)\z/s, text)

    front =
      front
      |> String.split(~r/\r?\n/, trim: true)
      |> Map.new(fn line ->
        [key, value] = String.split(line, ": ", parts: 2)
        {key, value}
      end)

    {front, body}
  end

  defp section(body, heading) do
    case Regex.run(~r/^## #{Regex.escape(heading)}\s*\n(.*?)(?=^## |\z)/ms, body) do
      [_, content] -> content
      nil -> nil
    end
  end

  defp declared_tools(body) do
    body
    |> section("Allowed Tools")
    |> then(&Regex.scan(~r/^- `([a-z_]+)`/m, &1))
    |> Enum.map(fn [_, name] -> name end)
    |> Enum.sort()
  end

  defp tool_like_mentions(text) do
    ~r/\b[a-z]+(?:_[a-z]+)*_(?:plugins?|metrics)\b/
    |> Regex.scan(text)
    |> List.flatten()
    |> Enum.uniq()
  end

  test "agent directory holds exactly the three expected profiles" do
    assert @agents_dir |> File.ls!() |> Enum.sort() == @expected_files
  end

  for file <- @expected_files do
    describe file do
      setup do
        text = read!(unquote(file))
        {front, body} = parse(text)
        %{text: text, front: front, body: body}
      end

      test "front matter has the required keys", %{front: front} do
        for key <- @required_keys, do: assert(Map.has_key?(front, key), "missing #{key}")
        assert front["name"] == unquote(Path.rootname(file))
        assert front["description"] != ""
      end

      test "resources and MCP URL are correct", %{front: front} do
        assert Jason.decode!(front["resources"]) == ["file://.kiro/steering/**/*.md"]
        assert %{"chimera" => %{"url" => @mcp_url}} = Jason.decode!(front["mcpServers"])
      end

      test "body has the required headings", %{body: body} do
        for heading <- @required_headings do
          assert section(body, heading), "missing heading #{heading}"
        end
      end

      test "only the five known MCP tools are mentioned", %{text: text} do
        assert tool_like_mentions(text) -- @mcp_tools == []
      end

      test "declares at least one tool when mcpServers is set", %{front: front, body: body} do
        if Map.has_key?(front, "mcpServers"), do: assert(declared_tools(body) != [])
      end

      test "every Bearer occurrence references CHIMERA_MCP_TOKEN and no literal token", %{
        text: text
      } do
        lines = text |> String.split(~r/\r?\n/) |> Enum.filter(&String.contains?(&1, "Bearer"))
        assert lines != []

        for line <- lines do
          assert line =~ "CHIMERA_MCP_TOKEN"
          refute line =~ ~r/Bearer\s+(?!\$CHIMERA_MCP_TOKEN)[A-Za-z0-9._\-]{20,}/
        end
      end
    end
  end

  test "gravedigger declares all five MCP tools" do
    {_, body} = parse(read!("the-gravedigger.md"))
    assert declared_tools(body) == Enum.sort(@mcp_tools)
  end

  test "conjurer declares list_plugins and publish_plugin" do
    {_, body} = parse(read!("the-conjurer.md"))
    assert declared_tools(body) == ["list_plugins", "publish_plugin"]
  end

  test "inquisitor declares only list_plugins" do
    {_, body} = parse(read!("the-inquisitor.md"))
    assert declared_tools(body) == ["list_plugins"]
  end

  test "conjurer may publish only after APPROVED" do
    conjurer = read!("the-conjurer.md")
    assert conjurer =~ ~r/publish_plugin[^\n]*APPROVED|APPROVED[^\n]*publish_plugin/
  end

  test "gravedigger profile mentions publish_plugin" do
    assert read!("the-gravedigger.md") =~ "publish_plugin"
  end

  test "prompt keyword checks" do
    inquisitor = read!("the-inquisitor.md")
    gravedigger = read!("the-gravedigger.md")

    for keyword <- [
          "APPROVED",
          "REJECTED",
          "Strict Dependency Lock",
          "section id 2",
          "section id 10"
        ] do
      assert inquisitor =~ keyword, "inquisitor missing #{keyword}"
    end

    assert gravedigger =~ "0.5"
    assert gravedigger =~ ~r/\b3 runs\b/
  end
end
