defmodule MataraWeb.WorkItemMcp.Tools.ReturnResultFileArgsTest do
  use ExUnit.Case, async: true

  alias MataraWeb.WorkItemMcp.Tools.ReturnResult

  test "only digest attachment entries are admitted without dropping invalid fields" do
    file = %{"label" => "report.md", "file_sha256" => String.duplicate("a", 64)}
    assert {:ok, _} = ReturnResult.mcp_schema(%{"result" => "Done", "attachments" => [file]})
    assert {:ok, _} = ReturnResult.mcp_schema(%{"result" => "Done"})

    for invalid <- [
          nil,
          [Map.put(file, "url", "https://example.test")],
          List.duplicate(file, 101)
        ] do
      assert {:error, _} =
               ReturnResult.mcp_schema(%{"result" => "Done", "attachments" => invalid})
    end
  end
end
