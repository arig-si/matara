defmodule MataraWeb.Dev.OrderTimelineHTML do
  use MataraWeb, :html

  alias MataraWeb.Components.{Card, OrderTimeline, Prose}

  embed_templates "order_timeline_html/*"

  def root_title(%{timeline: %{rows: [root | _]}}), do: root.title
end
