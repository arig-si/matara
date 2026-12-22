defmodule Matara.Ids do
  @moduledoc false

  def work_order_prefix, do: "wo"
  def work_item_prefix, do: "wi"
  def ask_prefix, do: "ask"
  def blocker_prefix, do: "blk"
  def workbench_provider_prefix, do: "wprv"
  def workbench_prefix, do: "wb"

  def new_work_order_id, do: TypeID.new(work_order_prefix())
  def new_work_item_id, do: TypeID.new(work_item_prefix())
  def new_ask_id, do: TypeID.new(ask_prefix())
  def new_blocker_id, do: TypeID.new(blocker_prefix())
  def new_workbench_provider_id, do: TypeID.new(workbench_provider_prefix())
  def new_workbench_id, do: TypeID.new(workbench_prefix())

  def parse_work_order_id(value), do: parse(value, work_order_prefix())
  def parse_work_item_id(value), do: parse(value, work_item_prefix())
  def parse_ask_id(value), do: parse(value, ask_prefix())
  def parse_blocker_id(value), do: parse(value, blocker_prefix())
  def parse_workbench_provider_id(value), do: parse(value, workbench_provider_prefix())
  def parse_workbench_id(value), do: parse(value, workbench_prefix())

  def work_order_id_format, do: ~r/\Awo_[0-7][0-9a-hjkmnp-tv-z]{25}\z/
  def work_item_id_format, do: ~r/\Awi_[0-7][0-9a-hjkmnp-tv-z]{25}\z/
  def ask_id_format, do: ~r/\Aask_[0-7][0-9a-hjkmnp-tv-z]{25}\z/

  defp parse(%TypeID{prefix: prefix} = id, prefix), do: {:ok, id}

  defp parse(value, prefix) when is_binary(value) do
    case TypeID.from_string(value) do
      {:ok, %TypeID{prefix: ^prefix} = id} -> {:ok, id}
      _ -> :error
    end
  end

  defp parse(_value, _prefix), do: :error
end

defimpl ExOpenApiUtils.Mapper, for: TypeID do
  def to_map(id), do: to_string(id)
end
