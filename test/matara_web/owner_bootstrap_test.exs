defmodule MataraWeb.OwnerBootstrapTest do
  use MataraWeb.ConnCase, async: false

  import ExUnit.CaptureIO

  alias Matara.{Accounts, CrossContext}
  alias Matara.Access.Scope
  alias Mix.Tasks.Matara.Bootstrap

  test "the bootstrap command gives the first owner a password and bearer token", %{conn: conn} do
    email = "operator@example.com"
    email_line = "Email: #{email}"

    assert [^email_line, "Password: " <> password, "Token: " <> token] =
             capture_io(fn -> Bootstrap.run([email]) end)
             |> String.split("\n", trim: true)

    conn = post(conn, ~p"/users/log-in", %{"user" => %{"email" => email, "password" => password}})
    assert redirected_to(conn) == ~p"/"

    assert {%{id: owner_id, email: ^email, role: :owner, confirmed_at: %DateTime{}}, _} =
             Accounts.get_user_by_session_token(get_session(conn, :user_token))

    assert {:ok, %Scope{kind: :person, role: :owner, subject_id: ^owner_id}} =
             CrossContext.authenticate_token(token)

    assert_raise Mix.Error, ~r/already has an owner or admin/, fn ->
      Bootstrap.run(["another@example.com"])
    end
  end
end
