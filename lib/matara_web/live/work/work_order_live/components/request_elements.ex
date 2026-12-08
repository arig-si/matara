defmodule MataraWeb.Work.WorkOrderLive.Components.RequestElements do
  @moduledoc false
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section class={["wop-request-section", @class]} aria-labelledby={"#{@id}-label"}>
      <h3 id={"#{@id}-label"} class="theme-label">{@label}</h3>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def history(assigns) do
    ~H"""
    <details
      id={@id}
      class={["wop-request-history", @class]}
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary class="theme-link">{@label}</summary>
      <div class="wop-request-history-body">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  def exchange(assigns) do
    ~H"""
    <section id={@id} class="wop-request-exchange" aria-labelledby={"#{@id}-label"}>
      <h4 id={"#{@id}-label"} class="theme-label">{@label}</h4>
      {render_slot(@inner_block)}
    </section>
    """
  end
end
