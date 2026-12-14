defmodule MataraWeb.UserLive.SettingsTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Matara.Accounts

  @password "a long enough pond password"

  setup %{conn: conn} do
    user = user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  test "changes the email", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/users/settings")

    html =
      view
      |> form("#email_form", %{"user" => %{"email" => unique_user_email()}})
      |> render_submit()

    assert html =~ "A link to confirm your email change has been sent"
  end

  test "saves a new password", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/users/settings")

    form =
      form(view, "#password_form", %{
        "user" => %{
          "email" => ctx.user.email,
          "password" => @password,
          "password_confirmation" => @password
        }
      })

    render_submit(form)
    conn = follow_trigger_action(form, ctx.conn)

    assert redirected_to(conn) == ~p"/users/settings"
    assert Accounts.get_user_by_email_and_password(ctx.user.email, @password)
  end
end
