defmodule MataraWeb.Volt.SettingsTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.SSR

  defp text(cards) do
    SSR.render("Settings", %{cards: cards, failed: false}, %{})["html"]
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
  end

  test "heads each card with its title and says so when its content could not be shown" do
    card = %{identifier: "com.example.github", title: "GitHub", content: nil}

    assert text([card]) =~ "GitHub"
    assert text([card]) =~ "This Extension's settings could not be shown"
  end
end
