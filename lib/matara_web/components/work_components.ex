defmodule MataraWeb.WorkComponents do
  @moduledoc false
  use MataraWeb, :html

  alias MataraWeb.Components.MishkaBadge
  alias MataraWeb.Components.MishkaButton

  attr :label, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global

  def load_more(assigns) do
    ~H"""
    <MishkaButton.mishka_button
      rounded="rounded-control"
      type="button"
      size="small"
      class={@class}
      phx-click="more"
      {@rest}
    >
      {@label}
    </MishkaButton.mishka_button>
    """
  end

  attr :state, :string, required: true
  attr :label, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global

  def state_badge(assigns) do
    ~H"""
    <MishkaBadge.mishka_badge
      variant="bg-transparent text-(--state-color)"
      border="none"
      size="small"
      font_weight="font-bold"
      class={@class}
      data-work-state={@state}
      {@rest}
    >
      <.state_bead state={@state} />
      {@label || label(@state)}
    </MishkaBadge.mishka_badge>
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
