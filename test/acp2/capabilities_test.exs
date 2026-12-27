defmodule ACP2.CapabilitiesTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Capabilities
  alias ACP2.McpCapabilities
  alias ACP2.SessionCapabilities

  defp read(attrs), do: %Capabilities{} |> Capabilities.changeset(attrs) |> apply_changes()

  test "reads support markers, which are objects" do
    assert %Capabilities{
             session: %SessionCapabilities{mcp: %McpCapabilities{acp: %{}}, system_prompt: %{}}
           } = read(%{"session" => %{"mcp" => %{"acp" => %{}}, "system_prompt" => %{}}})

    refute Capabilities.changeset(%Capabilities{}, %{"session" => %{"mcp" => %{"acp" => true}}}).valid?
  end

  test "reads what is left out as unsupported" do
    assert %Capabilities{session: nil} = read(%{})

    assert %Capabilities{session: %SessionCapabilities{mcp: nil, system_prompt: nil}} =
             read(%{"session" => %{}})

    assert %Capabilities{session: %SessionCapabilities{mcp: %McpCapabilities{acp: nil}}} =
             read(%{"session" => %{"mcp" => %{}}})
  end
end
