defmodule MataraWeb.Components.Molecules.StateLine do
  @moduledoc """
  One line that says what state a Work Order is in and what comes next.

  `state` colors the line, `label` names the current step, `note` adds what is special about it,
  `duration` says how long it has lasted, `at` is when an ended Work Order ended, and `next`
  names the step after it. An ended Work Order has no `next`.
  """
  use Phoenix.Component

  import MataraWeb.WorkComponents, only: [state_bead: 1]

  attr :state, :string, required: true
  attr :label, :string, required: true
  attr :note, :string, default: nil
  attr :duration, :string, default: nil
  attr :at, :string, default: nil
  attr :next, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global

  def state_line(assigns) do
    ~H"""
    <p class={["state-line", @class]} data-work-state={@state} {@rest} phx-no-format>
      <.state_bead state={@state} /><strong class="state-line-current">{@label}</strong><span :if={@duration}> for {@duration}</span><span :if={@note}>, {@note}</span><span :if={@at}> · {@at}</span><span :if={@next} class="state-line-next">→ next: {@next}</span>
    </p>
    """
  end
end
