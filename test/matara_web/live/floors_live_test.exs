defmodule MataraWeb.FloorsLiveTest do
  use MataraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Extensions, Revisions}

  test "the Floors screen reloads when an Extension is registered or deleted", %{conn: conn} do
    owner = AcceptanceFixtures.person(:owner)
    scope = Accounts.scope_for_user(owner)
    identifier = "com.example.tickets"
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Tickets Floor"})
    {:ok, %{data: [group]}} = Revisions.list_groups(scope, floor.default_revision_id, %{})

    {:ok, _station} =
      Revisions.create_station(scope, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "clerk",
        "extensions" => %{identifier => %{}}
      })

    {:ok, view, _html} = live(log_in_user(conn, owner), ~p"/floors")
    selector = "#revision-#{floor.default_revision_id}-extension-com\\.example\\.tickets"
    assert has_element?(view, selector, "missing")

    {:ok, _} = Extensions.register(scope, identifier, %{"address" => "https://tickets.example"})
    assert has_element?(view, selector, "registered")

    {:ok, _} = Extensions.delete(scope, identifier)
    assert has_element?(view, selector, "missing")
  end
end
