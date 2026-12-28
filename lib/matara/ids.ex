defmodule Matara.Ids do
  @moduledoc false

  def floor_prefix, do: "flr"
  def revision_prefix, do: "rev"
  def work_order_prefix, do: "wo"
  def work_item_prefix, do: "wi"
  def ask_prefix, do: "ask"
  def blocker_prefix, do: "blk"
  def workbench_provider_prefix, do: "wprv"
  def workbench_prefix, do: "wb"
  def harness_prefix, do: "hrn"
  def timer_prefix, do: "tmr"
  def extension_storage_entry_prefix, do: "extkv"

  def new_floor_id, do: TypeID.new(floor_prefix())
  def new_revision_id, do: TypeID.new(revision_prefix())
  def new_timer_id, do: TypeID.new(timer_prefix())
  def new_work_order_id, do: TypeID.new(work_order_prefix())
  def new_work_item_id, do: TypeID.new(work_item_prefix())
  def new_ask_id, do: TypeID.new(ask_prefix())
  def new_blocker_id, do: TypeID.new(blocker_prefix())
  def new_workbench_provider_id, do: TypeID.new(workbench_provider_prefix())
  def new_workbench_id, do: TypeID.new(workbench_prefix())
  def new_harness_id, do: TypeID.new(harness_prefix())

  def blocker_id_of_harness(%TypeID{} = harness_id),
    do: TypeID.from_uuid!(blocker_prefix(), TypeID.uuid(harness_id))

  def parse_floor_id(value), do: parse(value, floor_prefix())
  def parse_revision_id(value), do: parse(value, revision_prefix())
  def parse_work_order_id(value), do: parse(value, work_order_prefix())
  def parse_work_item_id(value), do: parse(value, work_item_prefix())
  def parse_ask_id(value), do: parse(value, ask_prefix())
  def parse_blocker_id(value), do: parse(value, blocker_prefix())
  def parse_workbench_provider_id(value), do: parse(value, workbench_provider_prefix())
  def parse_timer_id(value), do: parse(value, timer_prefix())
  def parse_workbench_id(value), do: parse(value, workbench_prefix())

  def floor_id_format, do: ~r/\Aflr_[0-7][0-9a-hjkmnp-tv-z]{25}\z/
  def revision_id_format, do: ~r/\Arev_[0-7][0-9a-hjkmnp-tv-z]{25}\z/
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

defimpl JSON.Encoder, for: TypeID do
  def encode(id, encoder), do: encoder.(to_string(id), encoder)
end
