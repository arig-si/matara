defmodule ACP2.InitializeResponseTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Capabilities
  alias ACP2.Implementation
  alias ACP2.InitializeResponse
  alias ACP2.SessionCapabilities

  @attrs %{
    "protocol_version" => 2,
    "info" => %{"name" => "my-agent", "version" => "1.0.0"},
    "capabilities" => %{"session" => %{}}
  }

  defp changeset(attrs), do: InitializeResponse.changeset(%InitializeResponse{}, attrs)

  test "reads the agent and its capabilities" do
    assert %InitializeResponse{
             protocol_version: 2,
             info: %Implementation{name: "my-agent"},
             capabilities: %Capabilities{session: %SessionCapabilities{}}
           } = @attrs |> changeset() |> apply_changes()
  end

  test "has no capabilities when none are sent" do
    assert %InitializeResponse{capabilities: %Capabilities{session: nil}} =
             @attrs |> Map.delete("capabilities") |> changeset() |> apply_changes()
  end

  test "needs protocol_version and info" do
    for field <- ["protocol_version", "info"] do
      refute changeset(Map.delete(@attrs, field)).valid?
    end
  end
end
