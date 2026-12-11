defmodule MataraWeb.Work.WorkOrderLive.Data.Blocked do
  @moduledoc false

  def stretches(source, item_id), do: Map.get(source.blocks, item_id, [])

  def blocked?(%{state: state, blocked: blocked}),
    do: state in ["in_handoff", "in_work"] and blocked

  def blocked_items(source), do: Enum.filter(source.items, &blocked?/1)

  def blocked_at(source, item) do
    if blocked?(item) do
      source
      |> stretches(item.id)
      |> Enum.find_value(fn
        %{to: nil, from: from} -> from
        _stretch -> nil
      end)
    end
  end

  def reason_text("gave_up"), do: "gave up"
  def reason_text("crashes"), do: "crashed three times"
  def reason_text("not_responding"), do: "went silent"
  def reason_text("image_incompatible"), do: "image rejected"
  def reason_text(kind), do: String.replace(kind, "_", " ")
end
