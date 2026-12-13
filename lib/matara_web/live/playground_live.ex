defmodule MataraWeb.PlaygroundLive do
  @moduledoc """
  Development page for the design system and the views of the new UI. The data is made up.
  """

  use MataraWeb, :live_view

  alias MataraWeb.PlaygroundLive.Fixtures

  @tabs ["brand", "components", "views"]
  @pages ["orders", "floors"]

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Playground", now: DateTime.utc_now())}

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      assign(socket,
        tab: one_of(params["tab"], @tabs),
        page: one_of(params["page"], @pages),
        empty?: params["state"] == "empty",
        opened: params["opened"],
        limit: Fixtures.page_size(),
        reversed?: false
      )

    {:noreply, socket}
  end

  @impl true
  def handle_event("more", _params, socket),
    do: {:noreply, update(socket, :limit, &(&1 + Fixtures.page_size()))}

  def handle_event("reorder", _params, socket),
    do: {:noreply, update(socket, :reversed?, &(not &1))}

  def handle_event("flash", %{"kind" => "error"}, socket),
    do: {:noreply, put_flash(socket, :error, "The pond is closed.")}

  def handle_event("flash", _params, socket),
    do: {:noreply, put_flash(socket, :info, "Quack received.")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket}>
      <LiveSvelte.svelte
        name="Playground"
        id="playground"
        props={
          Map.merge(rows(assigns), %{
            tab: @tab,
            page: @page,
            empty: @empty?,
            opened: @opened
          })
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp rows(%{empty?: true}), do: %{orders: [], floors: [], more: false}

  defp rows(%{page: page, now: now, limit: limit, reversed?: reversed?}) do
    all = all(page, now)
    all = if reversed?, do: Enum.reverse(all), else: all
    shown = Enum.take(all, limit)

    Map.put(
      %{orders: [], floors: [], more: length(all) > limit},
      String.to_existing_atom(page),
      shown
    )
  end

  defp all("orders", now), do: Fixtures.orders(&opened("orders", &1), now)
  defp all("floors", now), do: Fixtures.floors(&opened("floors", &1), now)

  defp opened(page, id),
    do: "/dev/playground?" <> URI.encode_query(opened: id, page: page, tab: "views")

  defp one_of(value, [default | _] = allowed), do: if(value in allowed, do: value, else: default)
end
