defmodule MataraWeb.Components.Molecules.StepLine do
  @moduledoc """
  One line that shows where a process is: the current step, the next step muted, and "step N of M".

  `state` colors the current step. A final step has no `next`, and no `number` when its place
  in the process is not known.
  """
  use Phoenix.Component

  import MataraWeb.WorkComponents, only: [state_bead: 1]

  attr :label, :string, required: true
  attr :state, :string, required: true
  attr :current, :string, required: true
  attr :next, :string, default: nil
  attr :number, :integer, default: nil
  attr :total, :integer, default: nil
  attr :class, :any, default: nil
  attr :rest, :global

  def step_line(assigns) do
    ~H"""
    <p class={["step-line", @class]} aria-label={@label} data-work-state={@state} {@rest}>
      <span class="step-line-steps">
        <.state_bead state={@state} /><strong class="step-line-current">{@current}</strong>
        <span :if={@next} class="step-line-next"><span aria-hidden="true">→</span> {@next}</span>
      </span>
      <span :if={@number} class="step-line-count">step {@number} of {@total}</span>
    </p>
    """
  end
end
