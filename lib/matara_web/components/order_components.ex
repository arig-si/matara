defmodule MataraWeb.OrderComponents do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.WorkComponents, only: [visible_blocker?: 1]

  def state_label("in_review"), do: "returned, being reviewed"
  def state_label(state), do: String.replace(state, "_", " ")

  def display_state(item), do: if(visible_blocker?(item), do: "blocked", else: item.state)

  attr :floor, :map, required: true

  def floor_link(assigns) do
    ~H"""
    <.link navigate={~p"/floors" <> "#floor-#{@floor.id}"} class="theme-link">{@floor.name}</.link>
    """
  end
end
