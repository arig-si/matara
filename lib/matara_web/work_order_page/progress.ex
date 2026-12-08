defmodule MataraWeb.WorkOrderPage.Progress do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.WorkComponents, only: [usd: 1]

  alias MataraWeb.WorkOrderPage.ProgressElements, as: Element

  attr :data, :map, required: true

  def progress(assigns) do
    ~H"""
    <Element.strip
      label="Progress of this Work Order"
      data-has-edge-labels={Enum.any?(@data.steps, & &1.edge)}
      style={"--wop-progress-steps: #{length(@data.steps)}"}
    >
      <Element.step
        :for={step <- @data.steps}
        status={step.status}
        edge_status={step.edge_status}
      >
        <Element.bead status={step.status} />
        <Element.edge :if={step.edge}>{step.edge}</Element.edge>
        <Element.name status_text={status_text(step.status)}>{step.name}</Element.name>
        <.fact key={step.key} fact={step.fact} />
        <Element.waiting :if={step.waiting}>{step.waiting}</Element.waiting>
        <Element.mark :for={mark <- step.marks}>{mark}</Element.mark>
      </Element.step>
    </Element.strip>
    """
  end

  attr :key, :atom, required: true
  attr :fact, :map, default: nil

  defp fact(%{fact: nil} = assigns), do: ~H""

  defp fact(%{key: :submitted} = assigns) do
    ~H"""
    <Element.fact>
      <Element.fact_part><Element.when_ at={@fact.at} /></Element.fact_part>
      <Element.fact_part>{usd(@fact.budget_nano)}</Element.fact_part>
    </Element.fact>
    """
  end

  defp fact(assigns) do
    ~H"""
    <Element.fact><Element.when_ at={@fact.at} /></Element.fact>
    """
  end

  defp status_text(:done), do: "done"
  defp status_text(:current), do: "current"
  defp status_text(:todo), do: "still to come"
  defp status_text(:stopped), do: "stopped here"
  defp status_text(:cancelled), do: "the Work Order was cancelled"
end
