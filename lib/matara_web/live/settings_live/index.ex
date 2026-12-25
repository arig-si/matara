defmodule MataraWeb.SettingsLive.Index do
  @moduledoc """
  The settings of the Matara instance.
  """

  use MataraWeb, :live_view

  alias Matara.Extensions
  alias MataraWeb.ExtensionRequest

  require Logger

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Extensions.subscribe_to_registrations()
      Extensions.subscribe_to_statuses()
    end

    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       page_title: "Settings",
       editable: Bodyguard.permit?(Extensions, :set_enabled, scope),
       extensions: Extensions.list_titles(scope),
       cards: %{}
     )
     |> assign_statuses(Extensions.statuses())}
  end

  @impl true
  def handle_event("set_enabled", %{"identifier" => identifier, "enabled" => enabled}, socket) do
    scope = socket.assigns.current_scope
    extension = Extensions.get_extension!(scope, identifier)
    {:ok, _extension} = Extensions.set_enabled(scope, extension, %{"enabled" => enabled})
    {:noreply, socket}
  end

  @impl true
  def handle_info(:extension_registrations, socket),
    do:
      {:noreply, assign(socket, extensions: Extensions.list_titles(socket.assigns.current_scope))}

  def handle_info({:extension_statuses, statuses}, socket),
    do: {:noreply, assign_statuses(socket, statuses)}

  @impl true
  def handle_async({:card, identifier}, {:ok, card}, socket),
    do: {:noreply, update(socket, :cards, &Map.replace(&1, identifier, card))}

  def handle_async({:card, identifier}, {:exit, _reason}, socket),
    do: {:noreply, update(socket, :cards, &Map.replace(&1, identifier, :refused))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket} section={:settings}>
      <LiveSvelte.svelte
        name="Settings"
        id="settings"
        props={%{extensions: Enum.map(@extensions, &row(&1, @statuses, @cards)), editable: @editable}}
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp assign_statuses(socket, statuses) do
    paths =
      for {identifier, {:up, %{ui: %{settings: path}}}} when is_binary(path) <- statuses,
          into: %{},
          do: {identifier, path}

    socket =
      assign(socket, statuses: statuses, cards: Map.take(socket.assigns.cards, Map.keys(paths)))

    for {identifier, path} <- paths,
        not is_map_key(socket.assigns.cards, identifier),
        reduce: socket do
      socket -> fetch_card(socket, identifier, path)
    end
  end

  defp fetch_card(socket, identifier, path) do
    scope = socket.assigns.current_scope

    socket
    |> update(:cards, &Map.put(&1, identifier, :loading))
    |> start_async({:card, identifier}, fn -> card(scope, identifier, path) end)
  end

  defp row(extension, statuses, cards) do
    %{
      identifier: extension.identifier,
      title: extension.title,
      state: state(extension, statuses, cards),
      card: card_props(cards[extension.identifier])
    }
  end

  defp state(%{enabled: false}, _statuses, _cards), do: :off

  defp state(%{identifier: identifier}, statuses, cards) do
    case Map.get(statuses, identifier, :connecting) do
      :connecting -> :loading
      :down -> :not_connected
      {:up, _announcement} -> if cards[identifier] == :loading, do: :loading, else: :on
    end
  end

  defp card_props({:ok, tree}), do: %{content: element(tree)}
  defp card_props(:refused), do: %{content: nil}
  defp card_props(_none), do: nil

  defp card(scope, identifier, path) do
    with {:error, reason} <-
           content(ExtensionRequest.send_for_user(scope, identifier, path), identifier) do
      Logger.warning("The settings of Extension #{identifier} could not be shown: #{reason}")
      :refused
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
