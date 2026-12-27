defmodule ACP2.NewSessionResponseTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.ConfigOption
  alias ACP2.NewSessionResponse

  @brave_mode %{
    "config_id" => "brave_mode",
    "name" => "Brave Mode",
    "type" => "boolean",
    "current_value" => false
  }

  defp changeset(attrs), do: NewSessionResponse.changeset(%NewSessionResponse{}, attrs)

  test "reads the session and its config options, if any" do
    assert %NewSessionResponse{session_id: "s", config_options: [%ConfigOption{}]} =
             %{"session_id" => "s", "config_options" => [@brave_mode]}
             |> changeset()
             |> apply_changes()

    assert %NewSessionResponse{config_options: []} =
             %{"session_id" => "s"} |> changeset() |> apply_changes()
  end

  test "needs a session ID and readable options" do
    refute changeset(%{}).valid?
    refute changeset(%{"session_id" => "s", "config_options" => [@brave_mode, %{}]}).valid?
  end
end
