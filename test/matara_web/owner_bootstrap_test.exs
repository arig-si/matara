defmodule MataraWeb.OwnerBootstrapTest do
  use MataraWeb.ConnCase, async: false

  import ExUnit.CaptureIO

  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Mix.Tasks.Matara.Bootstrap

  test "the bootstrap command gives the first owner a password and bearer token", %{conn: conn} do
    email = "operator@example.com"
    email_line = "Email: #{email}"

    assert [^email_line, "Password: " <> password, "Token: " <> token] =
             fn -> Bootstrap.run([email]) end
             |> capture_io()
             |> String.split("\n", trim: true)

    conn = post(conn, ~p"/users/log-in", %{"user" => %{"email" => email, "password" => password}})
    assert redirected_to(conn) == ~p"/"

    assert {%{id: owner_id, email: ^email, role: :owner, confirmed_at: %DateTime{}}, _} =
             Accounts.get_user_by_session_token(get_session(conn, :user_token))

    assert {:ok, %Scope{kind: :user, role: :owner, subject_id: ^owner_id}} =
             CrossContext.authenticate_token(token)

    assert_raise Mix.Error, ~r/already has an owner or admin/, fn ->
      Bootstrap.run(["another@example.com"])
    end
  end
end
