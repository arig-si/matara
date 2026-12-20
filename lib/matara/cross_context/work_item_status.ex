defmodule Matara.CrossContext.WorkItemStatus do
  @moduledoc """
  A Work Item with its current Run and whether an Approval Request is waiting on it.
  """

  alias Matara.Runtime
  alias Matara.Work

  defstruct [:item, :run, :approval_waiting]

  def get!(scope, id) do
    [status] = build([Work.get_work_item!(scope, id)])
    status
  end

  def list(scope, order_id, page) do
    with {:ok, page} <- Work.list_work_items(scope, order_id, page),
         do: {:ok, %{page | data: build(page.data)}}
  end

  defp build(items) do
    ids = Enum.map(items, & &1.id)
    runs = Runtime.current_runs(ids)
    waiting = Runtime.approval_waiting_work_item_ids(ids)

    for item <- items,
        do: %__MODULE__{
          item: item,
          run: runs[item.id],
          approval_waiting: MapSet.member?(waiting, item.id)
        }
  end
end
