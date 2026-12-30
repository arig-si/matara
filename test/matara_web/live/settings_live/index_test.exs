defmodule MataraWeb.SettingsLive.IndexTest do
  use MataraWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias MataraWeb.ScriptedExtension

  setup %{conn: conn} do
    Extensions.subscribe_to_faults()
    start_supervised!({MataraWeb.ExtensionAPI.Endpoint, callers: [self()]})
    assert_receive {:extension_faults, []}, 2_000

    %{
      conn: log_in_user(conn, AcceptanceFixtures.user(:viewer)),
      owner: Accounts.scope_for_user(AcceptanceFixtures.user(:owner)),
      url: ScriptedExtension.start!(http: &answer/1)
    }
  end

  defp answer(%{request_path: "/card"} = conn),
    do: fragment(conn, 200, ~s(<button-link href="/connect">Connect</button-link>))

  defp answer(%{request_path: "/forbidden"} = conn), do: fragment(conn, 403, "")
  defp answer(%{request_path: "/missing"} = conn), do: fragment(conn, 404, "")
  defp answer(%{request_path: "/failing"} = conn), do: fragment(conn, 500, "hunter2")
  defp answer(%{request_path: "/unknown"} = conn), do: fragment(conn, 200, "<hunter2/>")
  defp answer(%{request_path: "/html"} = conn), do: Plug.Conn.send_resp(conn, 200, "hunter2")

  defp fragment(conn, status, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/vnd.matara.ui+xml")
    |> Plug.Conn.send_resp(status, body)
  end

  defp register(ctx, identifier, title, attrs \\ %{}) do
    attrs = Map.merge(%{"title" => title, "websocket_url" => ctx.url}, attrs)
    {:ok, _} = Extensions.register(ctx.owner, identifier, attrs)
  end

  defp answer_initialize(said) do
    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    ScriptedExtension.answer_initialize(socket, request, said)
    assert_receive {:extension_faults, []}, 2_000
    socket
  end

  defp open(conn) do
    {:ok, view, _html} = live(conn, ~p"/settings")
    view
  end

  defp props(view) do
    render_async(view, 2_000)
    LiveSvelte.Test.get_svelte(view, name: "Settings").props
  end

  defp rows(view), do: props(view)["extensions"]

  defp assert_state(view, state, tries \\ 200) do
    case rows(view) do
      [%{"state" => ^state} = row] ->
        row

      other when tries == 0 ->
        flunk("expected #{state}, got #{inspect(other)}")

      _other ->
        Process.sleep(10)
        assert_state(view, state, tries - 1)
    end
  end

  test "has a row for each Extension, with the card of one that has it", ctx do
    register(ctx, "com.example.off", "Asana", %{"enabled" => false})
    register(ctx, "com.example.github", "GitHub")
    answer_initialize(%{"title" => "Not read", "ui" => %{"settings" => "/card"}})
    register(ctx, "com.example.quiet", "Quiet")
    answer_initialize(%{})

    assert rows(open(ctx.conn)) == [
             %{
               "identifier" => "com.example.off",
               "title" => "Asana",
               "state" => "off",
               "card" => nil
             },
             %{
               "identifier" => "com.example.github",
               "title" => "GitHub",
               "state" => "on",
               "card" => %{
                 "content" => %{
                   "tag" => "button-link",
                   "props" => %{"href" => "/ext/com.example.github/connect"},
                   "children" => ["Connect"]
                 }
               }
             },
             %{
               "identifier" => "com.example.quiet",
               "title" => "Quiet",
               "state" => "on",
               "card" => nil
             }
           ]
  end

  test "has no card for a user the Extension has none for", ctx do
    for name <- ["forbidden", "missing"] do
      register(ctx, "com.example.#{name}", name)
      answer_initialize(%{"ui" => %{"settings" => "/#{name}"}})
    end

    assert [%{"state" => "on", "card" => nil}, %{"state" => "on", "card" => nil}] =
             rows(open(ctx.conn))
  end

  test "says so in the card when the answer is refused, and logs why", ctx do
    for name <- ["failing", "unknown", "html"] do
      register(ctx, "com.example.#{name}", name)
      answer_initialize(%{"ui" => %{"settings" => "/#{name}"}})
    end

    log =
      capture_log(fn ->
        assert [%{"content" => nil}, %{"content" => nil}, %{"content" => nil}] =
                 Enum.map(rows(open(ctx.conn)), & &1["card"])
      end)

    assert log =~ "Extension com.example.failing could not be shown: status 500"
    assert log =~ "Extension com.example.unknown could not be shown: unknown_tag"
    assert log =~ "Extension com.example.html could not be shown: content_type"
    refute log =~ "hunter2"
  end

  test "an owner turns an Extension on and off, and the row follows its connection", ctx do
    register(ctx, "com.example.github", "GitHub", %{"enabled" => false})
    view = open(log_in_user(build_conn(), ctx.owner.user))
    assert props(view)["editable"]

    switch = &render_hook(view, "set_enabled", %{identifier: "com.example.github", enabled: &1})

    switch.(true)
    assert_state(view, "loading")
    socket = answer_initialize(%{"ui" => %{"settings" => "/card"}})
    assert %{"card" => %{"content" => %{}}} = assert_state(view, "on")

    capture_log(fn ->
      switch.(false)
      assert_state(view, "off")
      assert_receive {:extension_closed, ^socket}, 2_000
    end)
  end

  test "says when an enabled Extension cannot be reached", ctx do
    capture_log(fn ->
      register(%{ctx | url: "ws://127.0.0.1:1"}, "com.example.gone", "Gone")
      assert_state(open(ctx.conn), "not_connected")
    end)
  end

  test "refuses to move a switch for anyone but an owner", ctx do
    register(ctx, "com.example.github", "GitHub", %{"enabled" => false})
    view = open(ctx.conn)
    refute props(view)["editable"]

    Process.flag(:trap_exit, true)

    capture_log(fn ->
      catch_exit(
        render_hook(view, "set_enabled", %{identifier: "com.example.github", enabled: true})
      )
    end)

    refute Extensions.get_extension!(ctx.owner, "com.example.github").enabled
  end

  test "sends a visitor to log in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/settings")
  end
end
