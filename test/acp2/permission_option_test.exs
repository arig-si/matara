defmodule ACP2.PermissionOptionTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.PermissionOption

  @attrs %{
    "option_id" => "allow-once",
    "name" => "Allow once",
    "kind" => "allow_once"
  }

  test "reads an option" do
    assert %{valid?: true} = changeset = PermissionOption.changeset(%PermissionOption{}, @attrs)

    assert %PermissionOption{option_id: "allow-once", kind: :allow_once} =
             apply_changes(changeset)
  end

  test "needs option_id, name and kind" do
    for field <- ["option_id", "name", "kind"] do
      refute PermissionOption.changeset(%PermissionOption{}, Map.delete(@attrs, field)).valid?
    end
  end

  test "keeps a kind the client doesn't know" do
    changeset = PermissionOption.changeset(%PermissionOption{}, %{@attrs | "kind" => "_later"})

    assert %PermissionOption{kind: "_later"} = apply_changes(changeset)
  end
end
