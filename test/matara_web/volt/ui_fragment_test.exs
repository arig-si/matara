defmodule MataraWeb.Volt.UiFragmentTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.SSR

  defp render(fragment) do
    LazyHTML.from_fragment(SSR.render("UiFragment", %{fragment: fragment}, %{})["html"])
  end

  defp element(tag, props, children), do: %{tag: tag, props: props, children: children}

  test "draws every tag with the design system" do
    page =
      render(
        element("stack", %{}, [
          element("text", %{}, ["Plain words"]),
          element("text", %{tone: "muted"}, ["Quiet words"]),
          element("badge", %{tone: "danger"}, ["Broken"]),
          element("facts", %{}, [element("fact", %{label: "GitHub App"}, ["matara2"])]),
          element("button-link", %{href: "/ext/com.example.github/connect"}, ["Connect"])
        ])
      )

    text = fn selector -> page |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim() end

    assert text.(~s([data-slot="block-stack"] p)) =~ "Plain words"
    assert text.(~s([data-slot="secondary-text"])) == "Quiet words"
    assert text.(~s([data-slot="badge"].bg-destructive-soft)) == "Broken"
    assert text.(~s([data-slot="facts"] dt)) == "GitHub App"
    assert text.(~s([data-slot="facts"] dd)) == "matara2"
    assert text.(~s(a[href="/ext/com.example.github/connect"])) == "Connect"
  end

  test "shows markup in text as text" do
    page = render(element("text", %{}, ["<img src=x onerror=alert(1)>"]))

    assert LazyHTML.to_tree(LazyHTML.query(page, "img")) == []
    assert LazyHTML.text(page) =~ "<img src=x onerror=alert(1)>"
  end
end
