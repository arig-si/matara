defmodule MataraWeb.Components.Molecules.Timestamp do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Moment

  attr :at, :any, required: true
  attr :now, :any, required: true

  def timestamp(assigns) do
    assigns = assign(assigns, :exact, Moment.exact(assigns.at))

    ~H"""
    <time class="timestamp" tabindex="0" datetime={DateTime.to_iso8601(@at)} aria-label={@exact}>
      {Moment.relative(@at, @now)}<span aria-hidden="true">{@exact}</span>
    </time>
    """
  end
end
