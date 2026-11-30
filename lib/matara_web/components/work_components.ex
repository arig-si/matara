defmodule MataraWeb.WorkComponents do
  @moduledoc false
  use MataraWeb, :html

  alias MataraWeb.Components.Button

  attr :label, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global

  def load_more(assigns) do
    ~H"""
    <Button.button type="button" size="small" class={@class} phx-click="more" {@rest}>
      {@label}
    </Button.button>
    """
  end

  attr :state, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global

  def state_badge(assigns) do
    ~H"""
    <span class={["work-status", @class]} data-work-state={@state} {@rest}>
      <.state_bead state={@state} />
      {label(@state)}
    </span>
    """
  end

  attr :state, :string, required: true
  attr :shape, :string, values: ["bead", "dot"], default: "bead"
  attr :class, :any, default: nil

  def state_bead(assigns) do
    ~H"""
    <span
      :if={@state != "cancelled" || @shape == "dot"}
      class={["work-bead", @shape == "dot" && "work-dot", @class]}
      data-work-state={@state}
      aria-hidden="true"
    />
    """
  end

  def station_name(names, id), do: Map.get(names, id, "Station ##{id}")

  def visible_hold?(%{state: state} = item),
    do: state in ["in_handoff", "in_work"] and is_binary(item[:held_kind])

  defp label(value) do
    case value |> String.replace("_", " ") |> String.next_grapheme() do
      {first, rest} -> String.upcase(first) <> rest
      nil -> ""
    end
  end

  defdelegate usd(nano), to: Matara.Money, as: :format
end
