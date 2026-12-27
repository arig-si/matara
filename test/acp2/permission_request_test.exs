defmodule ACP2.PermissionRequestTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.PermissionOption
  alias ACP2.PermissionRequest

  @attrs %{
    "session_id" => "s",
    "title" => "Approve file edit?",
    "options" => [%{"option_id" => "a", "name" => "Allow", "kind" => "allow_once"}]
  }

  test "reads what the agent asks" do
    assert %{valid?: true} = changeset = PermissionRequest.changeset(%PermissionRequest{}, @attrs)

    assert %PermissionRequest{
             title: "Approve file edit?",
             options: [%PermissionOption{option_id: "a"}]
           } = apply_changes(changeset)
  end

  test "needs session_id, title and options" do
    for field <- ["session_id", "title", "options"] do
      refute PermissionRequest.changeset(%PermissionRequest{}, Map.delete(@attrs, field)).valid?
    end
  end

  test "needs at least one option" do
    refute PermissionRequest.changeset(%PermissionRequest{}, %{@attrs | "options" => []}).valid?
  end
end
