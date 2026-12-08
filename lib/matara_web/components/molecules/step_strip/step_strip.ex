defmodule MataraWeb.Components.Molecules.StepStrip do
  @moduledoc """
  A horizontal strip of steps with done, current, still-to-come and stopped states.

  Each step is a map with `:label` and `:status` (`:done`, `:current`, `:todo` or `:stopped`),
  and optionally `:text` (shown under the label, `\\n` breaks a line), `:mark` (a short
  note on the step, a link when `:mark_href` is given) and `:edge` (a label on the line leading into the step).
  """
  use Phoenix.Component

  alias MataraWeb.Components.Molecules.StepStrip.StepStripElements, as: Element

  attr :label, :string, required: true
  attr :steps, :list, required: true
  attr :class, :any, default: nil

  def step_strip(assigns) do
    assigns = assign(assigns, :noted, noted(assigns.steps))

    ~H"""
    <Element.wrap class={@class}>
      <Element.strip
        label={@label}
        data-has-edges={Enum.any?(@steps, & &1[:edge])}
        style={"--step-strip-steps: #{length(@steps)}"}
      >
        <Element.step :for={step <- @steps} status={step.status}>
          <Element.bead status={step.status} />
          <Element.edge :if={step[:edge]}>{step.edge}</Element.edge>
          <Element.label status_text={status_text(step.status)}>{step.label}</Element.label>
          <Element.text :if={step[:text]}>{step.text}</Element.text>
          <Element.mark :if={step[:mark]} href={step[:mark_href]}>{step.mark}</Element.mark>
        </Element.step>
      </Element.strip>
      <Element.notes :if={@noted != []}>
        <Element.note :for={step <- @noted} current?={step.status == :current}>
          <span :if={step.status != :current} class="step-strip-note-label">{step.label}</span>
          {line(step[:text])}
          <Element.mark :if={step[:mark]} href={step[:mark_href]}>{step.mark}</Element.mark>
        </Element.note>
      </Element.notes>
    </Element.wrap>
    """
  end

  defp noted(steps) do
    with_notes = Enum.filter(steps, &(&1[:text] || &1[:mark]))
    {current, others} = Enum.split_with(with_notes, &(&1.status == :current))
    current ++ others
  end

  defp line(nil), do: nil
  defp line(text), do: String.replace(text, "\n", " · ")

  defp status_text(:done), do: "done"
  defp status_text(:current), do: "current"
  defp status_text(:todo), do: "still to come"
  defp status_text(:stopped), do: "stopped here"
end
