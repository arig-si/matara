defmodule Matara.Execution.SetupDrops do
  @moduledoc "The count of Extension drops of each Work Item's Setup, kept in memory for as long as its Execution tree runs."

  def new(table), do: :ets.new(table, [:named_table, :public, :set])

  def add(table, work_item_id),
    do: :ets.update_counter(table, to_string(work_item_id), 1, {to_string(work_item_id), 0})

  def clear(table, work_item_id) do
    :ets.delete(table, to_string(work_item_id))
    :ok
  end
end
