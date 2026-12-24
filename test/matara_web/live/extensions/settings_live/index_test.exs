defmodule MataraWeb.Extensions.SettingsLive.IndexTest do
  use MataraWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias MataraWeb.ScriptedExtension

  setup %{conn: conn} do
    start_supervised!({Matara.Extensions.Supervisor, callers: [self()]})
    Extensions.subscribe_to_faults()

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

  defp extension(ctx, identifier, said) do
    {:ok, _} = Extensions.register(ctx.owner, identifier, %{"websocket_url" => ctx.url})

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    ScriptedExtension.answer_initialize(socket, request, said)
    assert_receive {:extension_faults, []}, 2_000
  end

  defp page(conn) do
    {:ok, view, _html} = live(conn, ~p"/settings")
    render_async(view, 2_000)
    LiveSvelte.Test.get_svelte(view, name: "Settings").props
  end

  test "shows the card of an Extension that declares settings", ctx do
    extension(ctx, "com.example.github", %{"title" => "GitHub", "ui" => %{"settings" => "/card"}})
    extension(ctx, "com.example.quiet", %{})

    assert page(ctx.conn) == %{
             "failed" => false,
             "cards" => [
               %{
                 "identifier" => "com.example.github",
                 "title" => "GitHub",
                 "content" => %{
                   "tag" => "button-link",
                   "props" => %{"href" => "/ext/com.example.github/connect"},
                   "children" => ["Connect"]
                 }
               }
             ]
           }
  end

  test "shows no card to a user the Extension has none for", ctx do
    extension(ctx, "com.example.forbidden", %{"ui" => %{"settings" => "/forbidden"}})
    extension(ctx, "com.example.missing", %{"ui" => %{"settings" => "/missing"}})

    assert %{"cards" => []} = page(ctx.conn)
  end

  test "says so in the card when the answer is refused, and logs why", ctx do
    for name <- ["failing", "unknown", "html"],
        do: extension(ctx, "com.example.#{name}", %{"ui" => %{"settings" => "/#{name}"}})

    log =
      capture_log(fn ->
        assert %{"cards" => cards} = page(ctx.conn)
        assert Enum.map(cards, & &1["content"]) == [nil, nil, nil]
      end)

    assert log =~ "Extension com.example.failing could not be shown: status 500"
    assert log =~ "Extension com.example.unknown could not be shown: unknown_tag"
    assert log =~ "Extension com.example.html could not be shown: content_type"
    refute log =~ "hunter2"
  end

  test "sends a visitor to log in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/settings")
  end
end
