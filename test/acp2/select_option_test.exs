defmodule ACP2.SelectOptionTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.SelectOption

  @attrs %{
    "value" => "code",
    "name" => "Code"
  }

  test "reads a value on offer" do
    assert %{valid?: true} = changeset = SelectOption.changeset(%SelectOption{}, @attrs)
    assert %SelectOption{value: "code", name: "Code"} = apply_changes(changeset)
  end

  test "needs value and name" do
    for field <- ["value", "name"] do
      refute SelectOption.changeset(%SelectOption{}, Map.delete(@attrs, field)).valid?
    end
  end
end
