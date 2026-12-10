defmodule MataraWeb.Work.WorkOrderLive.Data.Summary do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.ItemCounts
  alias MataraWeb.Work.WorkOrderLive.Data.Pause
  alias MataraWeb.Work.WorkOrderLive.Data.Phase
  alias MataraWeb.Work.WorkOrderLive.Data.Stage
  alias MataraWeb.Work.WorkOrderLive.Format

  def build(source) do
    %{order: order, floor: floor, events: events, stretches: stretches} = source
    submitted = hd(events)

    %{
      root_item_id: order.root_item_id,
      actionable?: source.actionable?,
      title: order.title,
      stage: Stage.of(source),
      phase: Phase.build(source, DateTime.utc_now()),
      first_sentence: first_sentence(source.root && source.root.request),
      revision: floor.revision,
      submitted_by: submitted.actor["name"],
      submitted_at: Format.stamp(submitted.at),
      ended_at: Map.fetch!(stretches, order.root_item_id).ended_at,
      paused_at: Pause.paused_at(source, order.root_item_id),
      items: ItemCounts.build(source),
      spent_nano: order.spent_nano,
      budget_nano: order.budget_nano,
      floor_id: floor.id,
      floor_name: floor.name
    }
  end

  defp first_sentence(nil), do: nil

  defp first_sentence(text) do
    line = text |> String.trim() |> String.split("\n", parts: 2) |> hd()

    case Regex.run(~r/\A.*?[.!?](?=\s|\z)/u, line) do
      [sentence] -> sentence
      nil -> line
    end
  end
end
