defmodule ACP2.ConfigOptionTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.ConfigOption

  @mode %{
    "config_id" => "mode",
    "name" => "Session Mode",
    "category" => "mode",
    "type" => "select",
    "current_value" => "ask",
    "options" => [
      %{"value" => "ask", "name" => "Ask"},
      %{"value" => "code", "name" => "Code"}
    ]
  }

  @grouped_model %{
    "config_id" => "model",
    "name" => "Model",
    "type" => "select",
    "current_value" => "model-1",
    "options" => [
      %{
        "group_id" => "recommended",
        "name" => "Recommended",
        "options" => [%{"value" => "model-1", "name" => "Model 1"}]
      },
      %{
        "group_id" => "other",
        "name" => "Other",
        "options" => [%{"value" => "model-2", "name" => "Model 2"}]
      }
    ]
  }

  @brave_mode %{
    "config_id" => "brave_mode",
    "name" => "Brave Mode",
    "type" => "boolean",
    "current_value" => false
  }

  defp changeset(attrs), do: ConfigOption.changeset(%ConfigOption{}, attrs)
  defp read(attrs), do: attrs |> changeset() |> apply_changes()

  test "reads a select option, grouped or not, and what it offers" do
    assert %ConfigOption{config_id: "mode", type: :select, current_value: "ask"} =
             mode = read(@mode)

    assert ConfigOption.values(mode) == ["ask", "code"]
    assert ConfigOption.values(read(@grouped_model)) == ["model-1", "model-2"]
  end

  test "reads a boolean option" do
    assert %ConfigOption{type: :boolean, current_value: false} = option = read(@brave_mode)
    assert ConfigOption.values(option) == [true, false]
  end

  test "keeps a type the client doesn't know, which offers nothing to set" do
    option = read(%{@brave_mode | "type" => "_number", "current_value" => 3})

    assert %ConfigOption{type: "_number", current_value: 3} = option
    assert ConfigOption.values(option) == []
  end

  test "refuses a value of the wrong type and a select option without values" do
    for attrs <- [
          %{},
          %{@brave_mode | "current_value" => "on"},
          %{@mode | "current_value" => true},
          %{@mode | "options" => []}
        ] do
      refute changeset(attrs).valid?
    end
  end
end
