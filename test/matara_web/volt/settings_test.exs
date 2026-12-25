defmodule MataraWeb.Volt.SettingsTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.SSR

  defp text(state, card) do
    row = %{identifier: "com.example.github", title: "GitHub", state: state, card: card}

    SSR.render("Settings", %{extensions: [row], editable: true}, %{})["html"]
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
  end

  test "heads each row with its title and says what is wrong" do
    assert text("off", nil) =~ "GitHub"
    refute text("off", nil) =~ "Not connected"
    assert text("not_connected", nil) =~ "Not connected"
    assert text("on", %{content: nil}) =~ "This Extension's settings could not be shown"
  end
end
