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
end
