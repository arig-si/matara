defmodule Matara.Work.Ids do
  @moduledoc "Ids of Work Orders and Work Items: TypeIDs with a UUID v7."

  def work_order_prefix, do: "wo"
  def work_item_prefix, do: "wi"

  def new_work_order_id, do: TypeID.new(work_order_prefix())
  def new_work_item_id, do: TypeID.new(work_item_prefix())
end
