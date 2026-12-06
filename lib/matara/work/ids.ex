defmodule Matara.Work.Ids do
  @moduledoc false

  def work_order_prefix, do: "wo"
  def work_item_prefix, do: "wi"

  def new_work_order_id, do: TypeID.new(work_order_prefix())
  def new_work_item_id, do: TypeID.new(work_item_prefix())
end
