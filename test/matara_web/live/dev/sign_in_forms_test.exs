defmodule MataraWeb.Dev.SignInFormsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Matara.Accounts
  alias Matara.Accounts.UserToken
  alias Matara.Repo
  alias MataraWeb.Volt.SSR

  @password "a long test password"
  @remember_me_cookie "_matara_web_user_remember_me"

  test "the page carries the CSRF token the forms send", %{conn: conn} do
    html = conn |> get(~p"/dev/users/log-in") |> html_response(200)

    assert html =~ ~s(<meta name="csrf-token" content=")
  end

  test "nothing can be typed or sent before the page's script runs", %{conn: conn} do
    for {path, view_name} <- [
          {~p"/dev/users/log-in", "LogIn"},
          {~p"/dev/users/log-in/#{link_token(user_fixture())}", "LogInConfirmation"}
        ] do
      document = rendered(conn, path, view_name)

      controls = "input:not([type=hidden]), button[type=submit]"
      inside = LazyHTML.query(document, "fieldset[disabled] :is(#{controls})")
      all = LazyHTML.query(document, "form :is(#{controls})")

      assert Enum.count(all) > 0
      assert Enum.count(inside) == Enum.count(all)
    end
  end

  describe "the password form" do
    test "posts the fields today's controller reads", %{conn: conn} do
      form = log_in_form(conn)

      assert form.action == "/users/log-in"
      assert form.method == "post"
      assert Enum.map(form.inputs, & &1.name) == ["_csrf_token", "user[email]", "user[password]"]

      assert [%{name: "user[remember_me]", value: "true"}, %{name: nil, value: nil}] =
               form.buttons
    end

    test "signs in and stays logged in with the first button", %{conn: conn} do
      user = user_with_password()
      form = log_in_form(conn)

      conn = submit(conn, form, hd(form.buttons), email: user.email, password: @password)

      assert signed_in_user(conn).id == user.id
      assert conn.resp_cookies[@remember_me_cookie]
    end

    test "signs in only this time with the second button", %{conn: conn} do
      user = user_with_password()
      form = log_in_form(conn)

      conn = submit(conn, form, List.last(form.buttons), email: user.email, password: @password)

      assert signed_in_user(conn).id == user.id
      refute conn.resp_cookies[@remember_me_cookie]
    end

    test "keeps a signed-in user to their own email", %{conn: conn} do
      user = user_fixture()

      form = log_in_form(log_in_user(conn, user))

      assert %{value: email, readonly: true} = Enum.find(form.inputs, &(&1.name == "user[email]"))
      assert email == user.email
    end
  end

  describe "the confirmation form" do
    test "confirms a new user and signs them in", %{conn: conn} do
      {:ok, user} = Repo.update(Ecto.Changeset.change(user_fixture(), confirmed_at: nil))
      token = link_token(user)
      form = confirmation_form(conn, token)

      assert form.action == "/users/log-in?_action=confirmed"
      assert form.method == "post"
      assert Enum.map(form.inputs, & &1.name) == ["_csrf_token", "user[token]"]
      assert [%{name: "user[remember_me]", value: "true"}, %{name: nil}] = form.buttons

      conn = submit(conn, form, hd(form.buttons), [])

      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "User confirmed successfully."
      assert signed_in_user(conn).id == user.id
      assert conn.resp_cookies[@remember_me_cookie]
    end

    test "signs a confirmed user in only this time", %{conn: conn} do
      user = user_fixture()
      form = confirmation_form(conn, link_token(user))

      assert form.action == "/users/log-in"

      conn = submit(conn, form, List.last(form.buttons), [])

      assert signed_in_user(conn).id == user.id
      refute conn.resp_cookies[@remember_me_cookie]
    end

    test "offers a signed-in user one button that keeps their choice", %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)
      form = confirmation_form(conn, link_token(user))

      assert [%{name: nil, value: nil, label: "Log in"}] = form.buttons

      assert signed_in_user(submit(conn, form, hd(form.buttons), [])).id == user.id
    end

    test "does not keep the link's token in the page's state", %{conn: conn} do
      token = link_token(user_fixture())

      assert {:ok, view, _html} = live(conn, ~p"/dev/users/log-in/#{token}")

      assert :sys.get_state(view.pid).socket.assigns.token == nil
    end
  end

  defp log_in_form(conn), do: form(conn, ~p"/dev/users/log-in", "LogIn", "#login_form_password")

  defp confirmation_form(conn, token),
    do: form(conn, ~p"/dev/users/log-in/#{token}", "LogInConfirmation", "form")

  defp form(conn, path, view_name, selector) do
    form = conn |> rendered(path, view_name) |> LazyHTML.query(selector)

    %{
      action: attribute(form, "action"),
      method: attribute(form, "method"),
      inputs:
        for input <- LazyHTML.query(form, "input[name]") do
          %{
            name: attribute(input, "name"),
            value: attribute(input, "value") || "",
            readonly: attribute(input, "readonly") != nil
          }
        end,
      buttons:
        for button <- LazyHTML.query(form, "button[type=submit]") do
          %{
            name: attribute(button, "name"),
            value: attribute(button, "value"),
            label: button |> LazyHTML.text() |> String.trim()
          }
        end
    }
  end

  defp rendered(conn, path, view_name) do
    {:ok, view, _html} = live(conn, path)
    props = LiveSvelte.Test.get_svelte(view, name: view_name).props

    view_name |> SSR.render(props, %{}) |> Map.fetch!("html") |> LazyHTML.from_fragment()
  end

  defp attribute(element, name), do: element |> LazyHTML.attribute(name) |> List.first()

  defp submit(conn, form, button, typed) do
    fields = Enum.map(form.inputs, &{&1.name, typed_value(&1, typed)})
    pressed = if button.name, do: [{button.name, button.value}], else: []

    post(conn, form.action, Plug.Conn.Query.decode(URI.encode_query(fields ++ pressed)))
  end

  defp typed_value(%{name: "user[email]"}, typed), do: typed[:email]
  defp typed_value(%{name: "user[password]"}, typed), do: typed[:password]
  defp typed_value(%{value: value}, _typed), do: value

  defp signed_in_user(conn) do
    {user, _inserted_at} =
      Accounts.get_user_by_session_token(get_session(conn, :user_token))

    user
  end

  defp user_with_password do
    {:ok, {user, _tokens}} =
      Accounts.update_user_password(user_fixture(), %{password: @password})

    user
  end

  defp link_token(user) do
    {encoded, token} = UserToken.build_email_token(user, "login")
    Repo.insert!(token)
    encoded
  end
end
