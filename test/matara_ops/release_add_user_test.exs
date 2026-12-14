defmodule MataraOps.ReleaseAddUserTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureIO

  alias Matara.Accounts

  test "bin/add-user creates a confirmed user and prints a password that signs in" do
    assert ["Email: added@pond.example", "Role: member", "Password: " <> password] =
             fn -> MataraOps.Release.add_user(["added@pond.example", "member"]) end
             |> capture_io()
             |> String.split("\n", trim: true)

    assert %{role: :member, confirmed_at: %DateTime{}} =
             Accounts.get_user_by_email_and_password("added@pond.example", password)
  end
end
