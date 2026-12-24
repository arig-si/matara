defmodule MataraWeb.Extensions.SettingsLive.Index do
  @moduledoc """
  The settings of the Matara instance.
  """

  use MataraWeb, :live_view

  alias Matara.Extensions
  alias MataraWeb.ExtensionRequest

  require Logger

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(page_title: "Settings")
     |> assign_async(:cards, fn -> {:ok, %{cards: cards(scope)}} end)}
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

  defp cards(scope) do
    Extensions.connected()
    |> Enum.filter(& &1.ui.settings)
    |> Task.async_stream(&card(scope, &1), timeout: :infinity)
    |> Enum.flat_map(fn {:ok, cards} -> cards end)
  end

  defp card(scope, %{identifier: identifier} = extension) do
    card = %{identifier: identifier, title: extension.title, content: nil}

    case content(
           ExtensionRequest.send_for_user(scope, identifier, extension.ui.settings),
           identifier
         ) do
      {:ok, tree} ->
        [%{card | content: element(tree)}]

      :none ->
        []

      {:error, reason} ->
        Logger.warning("The settings of Extension #{identifier} could not be shown: #{reason}")
        [card]
    end
  end

  defp content({:ok, %{status: status}}, _identifier) when status in [403, 404], do: :none

  defp content({:ok, %{status: 200, body: body} = response}, identifier) do
    with [content_type] <- Req.Response.get_header(response, "content-type"),
         {:ok, "application", "vnd.matara.ui+xml", _parameters} <-
           Plug.Conn.Utils.content_type(content_type) do
      Extensions.parse_ui_fragment(body, identifier)
    else
      _other -> {:error, :content_type}
    end
  end

  defp content({:ok, %{status: status}}, _identifier), do: {:error, "status #{status}"}
  defp content({:error, reason}, _identifier), do: {:error, reason}

  defp element({tag, props, children}),
    do: %{tag: tag, props: props, children: Enum.map(children, &element/1)}

  defp element(text) when is_binary(text), do: text
end
