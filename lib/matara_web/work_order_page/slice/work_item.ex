defmodule MataraWeb.WorkOrderPage.Slice.WorkItem do
  @moduledoc false

  @fields ~w(id parent_id title state request acceptance commitment result profile attempt
             push_back_count budget_nano spent_nano own_spend_nano held_kind held_detail
             attachments returned_attachments)a

  def build(%{selected: nil}), do: nil

  def build(%{selected: item, station_names: names}) do
    item
    |> Map.take(@fields)
    |> Map.put(:station, Map.get(names, item.station_id))
  end
end
