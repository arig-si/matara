defmodule ACP2.SetConfigOptionResponseTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.ConfigOption
  alias ACP2.SetConfigOptionResponse

  @brave_mode %{
    "config_id" => "brave_mode",
    "name" => "Brave Mode",
    "type" => "boolean",
    "current_value" => false
  }

  test "reads the whole list, which may be empty" do
    assert %SetConfigOptionResponse{config_options: [%ConfigOption{config_id: "brave_mode"}]} =
             %SetConfigOptionResponse{}
             |> SetConfigOptionResponse.changeset(%{"config_options" => [@brave_mode]})
             |> apply_changes()

    assert SetConfigOptionResponse.changeset(%SetConfigOptionResponse{}, %{"config_options" => []}).valid?
  end

  test "needs a list of readable options" do
    for attrs <- [%{}, %{"config_options" => "none"}, %{"config_options" => [%{}]}] do
      refute SetConfigOptionResponse.changeset(%SetConfigOptionResponse{}, attrs).valid?
    end
  end
end
