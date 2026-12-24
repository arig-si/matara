defmodule MataraWeb.Extensions.SettingsLive.Index do
  @moduledoc """
  The settings of the Matara instance.
  """

  use MataraWeb, :live_view

  alias Matara.Extensions

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(page_title: "Settings")
     |> assign_async(:cards, fn -> load(scope) end)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket} section={:settings}>
      <LiveSvelte.svelte
        name="Settings"
        id="settings"
        props={%{cards: @cards.ok? && @cards.result, failed: @cards.failed != nil}}
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp load(scope) do
    with {:ok, cards} <- Extensions.settings_cards(scope) do
      {:ok, %{cards: Enum.map(cards, &card/1)}}
    end
  end

  defp card(%{body: {:ok, tree}} = card),
    do: %{identifier: card.identifier, title: card.title, content: element(tree)}

  defp card(%{body: :error} = card),
    do: %{identifier: card.identifier, title: card.title, content: nil}

  defp element({tag, props, children}),
    do: %{tag: tag, props: props, children: Enum.map(children, &element/1)}

  defp element(text) when is_binary(text), do: text
end
