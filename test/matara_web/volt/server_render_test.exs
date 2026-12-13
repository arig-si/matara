defmodule MataraWeb.Volt.ServerRenderTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.SSR

  test "a tooltip's content is left out until the browser can hide it" do
    moment = %{
      datetime: "2026-03-10T12:00:00Z",
      label: "Just now",
      exact: "2026-03-10 12:00:00 UTC"
    }

    floor = %{
      id: "f1",
      href: "/dev/floors/f1",
      name: "Pond",
      defaultRevision: 1,
      revisions: 1,
      stations: 0,
      open: 0,
      needsYou: 0,
      lastSubmitted: moment
    }

    html = SSR.render("Floors", %{floors: [floor], more: false}, %{})["html"]

    assert html =~ "Just now"
    refute html =~ "tooltip-content"
  end

  test "the Floor page reads its Revision and shape before JavaScript loads" do
    station = fn id, label -> %{id: id, label: label, href: "/floors/f1?station=#{id}"} end

    group = %{
      id: "g1",
      name: "build",
      root: station.("s3", "Builder"),
      sends: [],
      loose: []
    }

    revision = %{
      number: 2,
      frozen: true,
      isDefault: true,
      more: false,
      choices:
        for number <- [2, 1] do
          %{
            id: to_string(number),
            number: number,
            frozen: number == 1,
            isDefault: number == 2,
            current: number == 2,
            href: "/dev/floors/f1?revision=#{number}"
          }
        end,
      shape: %{
        id: "g0",
        name: "top",
        root: station.("s1", "Team Lead"),
        sends: [%{id: "s2", station: station.("s2", "research")}, %{id: "g1", group: group}],
        loose: []
      }
    }

    floor = %{
      name: "Pond",
      defaultRevision: 2,
      revisions: 2,
      stations: 3,
      open: 0,
      needsYou: 0,
      editable: false,
      todayHref: "/floors/f1"
    }

    html =
      SSR.render("FloorSummary", %{floor: floor, revision: revision, edit: nil}, %{})["html"]

    page = LazyHTML.from_fragment(html)
    text = fn selector -> page |> LazyHTML.query(selector) |> LazyHTML.text() end

    assert text.("#floor-revision-title") == "Revision 2"
    assert text.("#floor-revision") =~ "Switch Revision"
    assert text.("#floor-revision header") =~ "Frozen"
    assert text.("#floor-revision header") =~ "Default"
    assert LazyHTML.to_tree(LazyHTML.query(page, ~s([role="menuitem"]))) == []
    assert text.(~s(ul[aria-label="Team Lead sends to"] > li)) =~ "research"
    assert text.("#floor-shape-group-g1") =~ "Builder"
    assert text.("#floor-shape-station-s1") =~ "Team Lead"

    assert LazyHTML.attribute(LazyHTML.query(page, "a#floor-shape-station-s2"), "href") ==
             ["/floors/f1?station=s2"]
  end
end
