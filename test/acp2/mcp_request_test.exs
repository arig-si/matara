defmodule ACP2.McpRequestTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.McpRequest

  @attrs %{
    "server_id" => "tools",
    "request_id" => "mcp-request:a11f",
    "method" => "tools/call",
    "params" => %{"name" => "echo"}
  }

  test "reads a request to an MCP server" do
    assert %{valid?: true} = changeset = McpRequest.changeset(%McpRequest{}, @attrs)

    assert %McpRequest{server_id: "tools", method: "tools/call", params: %{"name" => "echo"}} =
             apply_changes(changeset)
  end

  test "needs server_id, request_id and method" do
    for field <- ["server_id", "request_id", "method"] do
      refute McpRequest.changeset(%McpRequest{}, Map.delete(@attrs, field)).valid?
    end
  end

  test "has empty params when none are sent, and refuses a list" do
    changeset = McpRequest.changeset(%McpRequest{}, Map.delete(@attrs, "params"))

    assert %McpRequest{params: params} = apply_changes(changeset)
    assert params == %{}
    refute McpRequest.changeset(%McpRequest{}, %{@attrs | "params" => []}).valid?
  end
end
