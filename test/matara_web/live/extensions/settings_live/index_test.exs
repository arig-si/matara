defmodule MataraWeb.Extensions.SettingsLive.IndexTest do
  use MataraWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Extensions.SettingsSource

  defmodule Source do
    @moduledoc false
    @behaviour SettingsSource

    @impl true
    def extensions, do: Application.fetch_env!(:matara, __MODULE__).extensions

    @impl true
    def fetch(extension, user) do
      %{test: test, answers: answers} = Application.fetch_env!(:matara, __MODULE__)
      send(test, {:fetched, extension.identifier, user.email})
      Map.fetch!(answers, extension.identifier)
    end
  end

  setup %{conn: conn} do
    user = AcceptanceFixtures.user(:member)
    %{conn: log_in_user(conn, user), user: user}
  end

  defp cards(answers) do
    extensions =
      for {identifier, title, _answer} <- answers,
          do: %{identifier: identifier, title: title, path: "/settings"}

    Application.put_env(:matara, Source, %{
      test: self(),
      extensions: extensions,
      answers: Map.new(answers, fn {identifier, _title, answer} -> {identifier, answer} end)
    })

    Application.put_env(:matara, :extension_settings_source, Source)

    on_exit(fn ->
      Application.delete_env(:matara, :extension_settings_source)
      Application.delete_env(:matara, Source)
    end)
  end

  defp answer(body, extra \\ %{}) do
    {:ok,
     Map.merge(%{status: 200, content_type: "application/vnd.matara.ui+xml", body: body}, extra)}
  end

  defp page(conn) do
    {:ok, view, _html} = live(conn, ~p"/settings")
    render_async(view)
    LiveSvelte.Test.get_svelte(view, name: "Settings").props
  end

  test "has no cards without Extensions", %{conn: conn} do
    assert page(conn) == %{"cards" => [], "failed" => false}
  end

  test "shows each Extension's card for the user", %{conn: conn, user: user} do
    cards([
      {"com.example.github", "GitHub", answer(~s(<badge tone="success">Connected</badge>))},
      {"com.example.untitled", nil,
       answer("<text>Hi</text>", %{content_type: "Application/VND.matara.ui+xml; charset=utf-8"})}
    ])

    assert %{"cards" => [github, untitled]} = page(conn)

    assert github == %{
             "identifier" => "com.example.github",
             "title" => "GitHub",
             "content" => %{
               "tag" => "badge",
               "props" => %{"tone" => "success"},
               "children" => ["Connected"]
             }
           }

    assert %{"title" => "com.example.untitled", "content" => %{"tag" => "text"}} = untitled
    assert_received {:fetched, "com.example.github", email}
    assert email == user.email
  end

  test "shows no card to a user the Extension has none for", %{conn: conn} do
    cards([
      {"com.example.forbidden", nil, {:ok, %{status: 403, content_type: nil, body: ""}}},
      {"com.example.missing", nil, {:ok, %{status: 404, content_type: nil, body: ""}}}
    ])

    assert %{"cards" => []} = page(conn)
  end

  test "says so in the card when the answer is refused, and logs why", %{conn: conn} do
    cards([
      {"com.example.fragment", nil, answer("<secret>hunter2</secret>")},
      {"com.example.type", nil, answer("<text>hunter2</text>", %{content_type: "text/html"})},
      {"com.example.status", nil, answer("hunter2", %{status: 500})},
      {"com.example.down", nil, {:error, :closed}}
    ])

    log =
      capture_log(fn ->
        assert %{"cards" => cards} = page(conn)
        assert Enum.map(cards, & &1["content"]) == [nil, nil, nil, nil]
      end)

    assert log =~ "Extension com.example.fragment could not be shown: unknown_tag"
    assert log =~ "Extension com.example.type could not be shown: content_type"
    assert log =~ "Extension com.example.status could not be shown: status 500"
    assert log =~ "Extension com.example.down could not be shown: it could not be fetched"
    refute log =~ "hunter2"
  end

  test "a viewer sees the cards too" do
    cards([{"com.example.github", "GitHub", answer("<text>Hi</text>")}])
    viewer = AcceptanceFixtures.user(:viewer)

    assert %{"cards" => [%{"title" => "GitHub"}], "failed" => false} =
             page(log_in_user(build_conn(), viewer))
  end

  test "sends a visitor to log in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/settings")
  end
end
