defmodule ChimeraRuntimeWeb.ControlRoom.DeployFormSamplePropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ChimeraRuntimeWeb.ControlRoom.DeployForm

  # Feature: self-service-v1-completion, Property 12: The sample control replaces only the template fields
  # **Validates: Requirements 5.4**
  property "apply_sample/1 replaces only wat, function_name and args" do
    check all(
            name <- string(:printable),
            timeout_ms <- one_of([string(:printable), integer()]),
            wat <- string(:printable),
            function_name <- string(:printable),
            args <- string(:printable),
            extra <-
              map_of(string(:alphanumeric, min_length: 1), string(:printable), max_length: 3),
            max_runs: 100
          ) do
      input =
        Map.merge(extra, %{
          "name" => name,
          "timeout_ms" => timeout_ms,
          "wat" => wat,
          "function_name" => function_name,
          "args" => args
        })

      sample = DeployForm.sample()
      result = DeployForm.apply_sample(input)

      assert result["wat"] == sample["wat"]
      assert result["function_name"] == "multiply"
      assert result["args"] == "[6, 7]"
      assert result["name"] == name
      assert result["timeout_ms"] == timeout_ms
    end
  end
end
