defmodule MataraWeb.Work.WorkOrderLive.Data.Hold do
  @moduledoc false

  def stretches(source, item_id), do: Map.get(source.holds, item_id, [])

  def held?(%{state: state, held_kind: kind}),
    do: state in ["in_handoff", "in_work"] and is_binary(kind)

  def held_items(source), do: Enum.filter(source.items, &held?/1)

  def held_at(source, item) do
    if held?(item) do
      source
      |> stretches(item.id)
      |> Enum.find_value(fn
        %{to: nil, from: from} -> from
        _stretch -> nil
      end)
    end
  end

  def kind_text("gave_up"), do: "gave up"
  def kind_text("crashes"), do: "crashed three times"
  def kind_text("not_responding"), do: "went silent"
  def kind_text("image_incompatible"), do: "image rejected"
  def kind_text(kind), do: String.replace(kind, "_", " ")
end
