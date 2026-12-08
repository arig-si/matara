defmodule MataraWeb.Components.Atoms do
  @moduledoc false
  use Phoenix.Component

  attr :at, DateTime, required: true

  def moment(assigns) do
    ~H"""
    <time datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%b %-d, %H:%M UTC")}</time>
    """
  end
end
