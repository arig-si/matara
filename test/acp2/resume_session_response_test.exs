defmodule ACP2.ResumeSessionResponseTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.ConfigOption
  alias ACP2.ResumeSessionResponse

  @brave_mode %{
    "config_id" => "brave_mode",
    "name" => "Brave Mode",
    "type" => "boolean",
    "current_value" => false
  }

  defp changeset(attrs), do: ResumeSessionResponse.changeset(%ResumeSessionResponse{}, attrs)

  test "reads the config options, if any" do
    assert %ResumeSessionResponse{config_options: [%ConfigOption{}]} =
             %{"config_options" => [@brave_mode]} |> changeset() |> apply_changes()

    assert %ResumeSessionResponse{config_options: []} = %{} |> changeset() |> apply_changes()
    refute changeset(%{"config_options" => [%{}]}).valid?
  end
end
