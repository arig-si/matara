defmodule ACP2.SessionNotificationTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.SessionNotification

  @attrs %{
    "session_id" => "s",
    "update" => %{"session_update" => "state_update"}
  }

  test "reads which session it is about" do
    assert %{valid?: true} =
             changeset = SessionNotification.changeset(%SessionNotification{}, @attrs)

    assert %SessionNotification{session_id: "s", update: %{"session_update" => "state_update"}} =
             apply_changes(changeset)
  end

  test "needs session_id and update" do
    for field <- ["session_id", "update"] do
      refute SessionNotification.changeset(%SessionNotification{}, Map.delete(@attrs, field)).valid?
    end
  end
end
