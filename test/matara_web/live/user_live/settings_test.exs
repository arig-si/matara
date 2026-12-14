defmodule MataraWeb.UserLive.SettingsTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias Matara.Accounts

  @password "a long enough pond password"

  setup %{conn: conn} do
    user = user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  test "shows the current email, and never the password hash", ctx do
    view = open(ctx)

    assert %{"currentEmail" => email, "emailEnabled" => true, "submitPassword" => false} =
             props(view)

    assert email == ctx.user.email
    assert props(view)["email"]["values"] == %{"email" => ctx.user.email}
    assert props(view)["password"]["values"] == %{"password" => "", "password_confirmation" => ""}
    refute inspect(props(view), limit: :infinity, printable_limit: :infinity) =~ "hashed_password"
  end

  test "says what is wrong with a new email beside its field", ctx do
    view = open(ctx)

    render_hook(view, "validate_email", %{"user" => %{"email" => "with spaces"}})

    assert [_ | _] = errors(view, "email", "email")
  end

  test "refuses the same email and sends nothing", ctx do
    view = open(ctx)

    render_hook(view, "update_email", %{"user" => %{"email" => ctx.user.email}})

    assert errors(view, "email", "email") == ["did not change"]
    assert_no_email_sent()
  end

  test "sends a confirmation link to the new address, on this page", ctx do
    view = open(ctx)
    new_email = unique_user_email()

    render_hook(view, "update_email", %{"user" => %{"email" => new_email}})

    assert flash(view)["info"] =~ "A link to confirm your email change"

    assert_email_sent(fn email ->
      assert email.to == [{"", new_email}]
      assert email.text_body =~ "/users/settings/confirm-email/"
    end)

    assert Accounts.get_user_by_email(ctx.user.email)
  end

  test "changes the email from the link, once", ctx do
    new_email = unique_user_email()

    Accounts.deliver_user_update_email_instructions(
      %{ctx.user | email: new_email},
      ctx.user.email,
      fn token ->
        send(self(), {:token, token})
        token
      end
    )

    assert_received {:token, token}

    assert {:error, {:live_redirect, %{to: "/users/settings", flash: flash}}} =
             live(ctx.conn, ~p"/users/settings/confirm-email/#{token}")

    assert %{"info" => "Email changed successfully."} = flash
    assert Accounts.get_user_by_email(new_email)

    assert {:error, {:live_redirect, %{flash: flash}}} =
             live(ctx.conn, ~p"/users/settings/confirm-email/#{token}")

    assert %{"error" => "Email change link is invalid or it has expired."} = flash
  end

  test "gives the view the server's password rules", ctx do
    assert %{
             "min" => 12,
             "max" => 72,
             "tooShort" => "should be at least 12 character(s)",
             "tooLong" => "should be at most 72 character(s)",
             "mismatch" => "does not match password"
           } = props(open(ctx))["passwordRules"]
  end

  test "checks the submitted password, and posts it only when it is valid", ctx do
    view = open(ctx)

    render_hook(view, "update_password", %{
      "user" => %{"password" => "short", "password_confirmation" => "other"}
    })

    assert [_ | _] = errors(view, "password", "password")
    assert [_ | _] = errors(view, "password", "password_confirmation")
    refute props(view)["submitPassword"]

    render_hook(view, "update_password", %{
      "user" => %{"password" => @password, "password_confirmation" => @password}
    })

    assert props(view)["submitPassword"]
    refute inspect(props(view), limit: :infinity) =~ @password
  end

  test "leaves the byte limit to the server, which says so beside the field", ctx do
    view = open(ctx)
    ducks = String.duplicate("🦆", 20)

    render_hook(view, "update_password", %{
      "user" => %{"password" => ducks, "password_confirmation" => ducks}
    })

    assert errors(view, "password", "password") == ["should be at most 72 byte(s)"]
    refute props(view)["submitPassword"]
  end

  test "keeps no submitted password in the LiveView", ctx do
    view = open(ctx)

    for confirmation <- ["does not match", @password] do
      render_hook(view, "update_password", %{
        "user" => %{"password" => @password, "password_confirmation" => confirmation}
      })

      assigns = :sys.get_state(view.pid).socket.assigns

      assert assigns.password_form.source.changes == %{}
      refute inspect(assigns, limit: :infinity, printable_limit: :infinity) =~ @password
    end
  end

  test "refuses both submits once sudo mode has run out on an open page", ctx do
    Process.flag(:trap_exit, true)
    new_email = unique_user_email()

    for {event, params} <- [
          {"update_email", %{"email" => new_email}},
          {"update_password", %{"password" => @password, "password_confirmation" => @password}}
        ] do
      view = open(ctx)
      sign_in_long_ago(view)

      assert {{{:badmatch, false}, _}, _} =
               catch_exit(render_hook(view, event, %{"user" => params}))
    end

    assert_no_email_sent()
    refute Accounts.get_user_by_email_and_password(ctx.user.email, @password)
  end

  test "asks to re-authenticate when the sign-in is old", ctx do
    conn =
      log_in_user(build_conn(), ctx.user,
        token_authenticated_at: DateTime.shift(DateTime.utc_now(:second), minute: -11)
      )

    assert {:error, {:redirect, %{to: "/users/log-in", flash: flash}}} =
             live(conn, ~p"/users/settings")

    assert flash["error"] == "You must re-authenticate to access this page."
  end

  test "a visitor is sent to log in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/users/settings")
  end

  test "a visitor opening an email change link is sent to log in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/users/settings/confirm-email/some-token")
  end

  defp open(ctx) do
    {:ok, view, _html} = live(ctx.conn, ~p"/users/settings")
    view
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "AccountSettings").props

  defp sign_in_long_ago(view) do
    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns.current_scope.user, fn user ->
        %{user | authenticated_at: DateTime.shift(DateTime.utc_now(:second), minute: -30)}
      end)
    end)
  end

  defp errors(view, form, field), do: props(view)[form]["errors"][field]

  defp flash(view), do: LiveSvelte.Test.get_svelte(view, name: "PageNotices").props["flash"]
end

defmodule MataraWeb.UserLive.SettingsEmailOffTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias Matara.Accounts.UserToken
  alias Matara.Repo

  setup :turn_email_off

  setup %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in_user(conn, user), ~p"/users/settings")
    %{view: view, user: user}
  end

  test "tells the view email is off", %{view: view} do
    assert %{"emailEnabled" => false} =
             LiveSvelte.Test.get_svelte(view, name: "AccountSettings").props
  end

  test "refuses an email change and makes no link", %{view: view, user: user} do
    render_hook(view, "update_email", %{"user" => %{"email" => unique_user_email()}})

    assert LiveSvelte.Test.get_svelte(view, name: "PageNotices").props["flash"]["error"] ==
             "Email sending is off on this installation."

    assert_no_email_sent()
    refute Repo.get_by(UserToken, user_id: user.id, context: "change:#{user.email}")
  end
end
