defmodule MataraWeb.Work.WorkOrderLive.Data.ItemCounts do
  @moduledoc false

  alias Matara.Work

  def build(%{items: items} = source) do
    %{
      total: length(items),
      done: Enum.count(items, &Work.work_item_ended?/1),
      now: now(source)
    }
  end

  defp now(%{stretches: stretches, order: order} = source) do
    if Map.fetch!(stretches, order.root_item_id).ended_at do
      []
    else
      working = Enum.filter(source.items, &working?(&1, source))

      case_result =
        case Enum.reject(working, &(&1.id == order.root_item_id)) do
          [] -> working
          children -> children
        end

      Enum.map(case_result, & &1.title)
    end
  end

  defp working?(item, source) do
    not Work.work_item_ended?(item) and
      Enum.any?(Map.get(source.lines, item.id, []), &(&1.kind == :turn and is_nil(&1.ended_at)))
  end
end
