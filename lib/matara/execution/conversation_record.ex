defmodule Matara.Execution.ConversationRecord do
  @moduledoc "What Matara keeps of the ACP conversation with one Workbench's agent, to rejoin it."
  use Ecto.Schema

  alias Matara.Ids

  @primary_key {:workbench_id, TypeID, prefix: Ids.workbench_prefix(), type: :uuid,
                autogenerate: false}
  schema "execution_conversations" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :phase, :string, default: "start"
    field :intro, :string
    field :session_id, :string
    field :received, :integer, default: 0
    field :sent, :integer, default: 0
    field :turns, :integer, default: 0
    field :next_request, :integer, default: 1
    field :in_flight, :map
    field :pending_tools, :map, default: %{}
    field :reported_nano, :integer, default: 0
    field :stops, {:array, :integer}, default: []
    field :caps, :map, default: %{}
    field :generation, :integer, default: 0

    timestamps(type: :utc_datetime_usec)
  end

  @columns ~w(phase intro session_id received sent turns next_request in_flight pending_tools reported_nano stops caps generation)a

  def columns, do: @columns
end
