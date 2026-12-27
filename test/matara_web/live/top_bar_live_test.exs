defmodule MataraWeb.TopBarLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias MataraWeb.TopBarLive

  setup %{conn: conn} do
    owner = AcceptanceFixtures.user(:owner)

    %{conn: log_in_user(conn, owner), viewer: Accounts.scope_for_user(owner)}
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "AppTopBar").props

  defp top_bar(conn, section),
    do: live_isolated(conn, TopBarLive, session: %{"section" => section})

  test "a visitor has no account and no links" do
    {:ok, view, _html} = top_bar(build_conn(), "floors")

    assert props(view) == %{
             "links" => [],
             "faults" => [],
             "email" => nil,
             "homeHref" => "/",
             "accountHref" => "/users/settings",
             "logInHref" => "/users/log-in",
             "logOutAction" => "/users/log-out"
           }
  end

  test "marks the current section among the links beside the account", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "floors")

    assert %{"links" => [orders, floors, settings], "email" => email} = props(view)
    assert %{"label" => "Settings", "href" => "/settings", "current" => false} = settings
    assert %{"label" => "Work Orders", "href" => "/orders", "current" => false} = orders

    assert %{"label" => "Floors", "href" => "/floors", "current" => true} = floors

    assert email == ctx.viewer.user.email
  end

  test "marks no section for a page outside them", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "")

    refute Enum.any?(props(view)["links"], & &1["current"])
  end
end

defmodule MataraWeb.TopBarLiveExtensionsTest do
  use MataraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.ConnectionManager
  alias MataraWeb.TopBarLive

  @unavailable "Extension com.example.clone is unavailable"

  setup %{conn: conn} do
    owner = AcceptanceFixtures.user(:owner)
    Extensions.subscribe_to_faults()
    start_supervised!({Extensions.Supervisor, callers: [self()]})
    await_faults([])

    %{conn: log_in_user(conn, owner), scope: Accounts.scope_for_user(owner)}
  end

  defp top_bar(conn) do
    {:ok, view, _html} = live_isolated(conn, TopBarLive, session: %{"section" => ""})
    view
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "AppTopBar").props

  defp await_faults(faults) do
    assert_receive {:extension_faults, ^faults}, 2_000
    :sys.get_state(ConnectionManager)
  end

  defp register(scope) do
    {:ok, _} =
      Extensions.register(scope, "com.example.clone", %{
        "title" => "Clone",
        "websocket_url" => "ws://127.0.0.1:1"
      })

    await_faults([@unavailable])
  end

  test "reads the faults when it mounts", ctx do
    register(ctx.scope)

    assert props(top_bar(ctx.conn))["faults"] == [@unavailable]
  end

  test "follows the faults as they change", ctx do
    view = top_bar(ctx.conn)
    register(ctx.scope)
    render(view)
    assert props(view)["faults"] == [@unavailable]

    extension = Extensions.get_extension!(ctx.scope, "com.example.clone")
    {:ok, _} = Extensions.delete_extension(ctx.scope, extension)
    await_faults([])
    render(view)
    assert props(view)["faults"] == []
  end

  test "tells a visitor nothing", ctx do
    register(ctx.scope)

    assert props(top_bar(build_conn()))["faults"] == []
  end
end
