defmodule MataraWeb.Components.Molecules.StepLine do
  @moduledoc """
  One line that shows where a process is: the current step, the next step muted, and "step N of M".

  `state` colors the current step. A final step has no `next`, and no `number` when its place
  in the process is not known.

  Mishka's stepper draws every step of a process, and this line only knows the current and the
  next one, so it stays a custom component.
  """
  use Phoenix.Component

  import MataraWeb.Components.MishkaTypography,
    only: [mishka_p: 1, mishka_small: 1, mishka_strong: 1]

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
    <.mishka_p
      size="text-base"
      class={["flex flex-wrap items-baseline gap-x-4 gap-y-0.5", @class]}
      aria-label={@label}
      data-work-state={@state}
      {@rest}
    >
      <span class="inline-flex flex-wrap items-baseline gap-x-2.5">
        <.state_bead state={@state} class="self-center me-1.5" />
        <.mishka_strong size="text-[17px]" font_weight="font-bold" class="text-(--state-color)">
          {@current}
        </.mishka_strong>
        <span :if={@next} class="text-sm font-semibold text-(--faint)">
          <span aria-hidden="true">→</span> {@next}
        </span>
      </span>
      <.mishka_small :if={@number} class="whitespace-nowrap text-(--muted)">
        step {@number} of {@total}
      </.mishka_small>
    </.mishka_p>
    """
  end
end
