defmodule Matara.Work.Worker do
  @moduledoc false

  import Ecto.Query

  alias Matara.Work.Policy
  alias Matara.Work.Views.WorkItem

  defdelegate principal(scope), to: Policy

  def work_items(scope) do
    case principal(scope) do
      nil -> from(item in WorkItem, where: false)
      worker -> from(item in WorkItem, where: item.worker == ^worker)
    end
  end

  def work_item_ids(scope), do: select(work_items(scope), [item], item.id)
end
