defmodule Matara.LlmWorkers.LlmWorker do
  @moduledoc "The Worker of one Work Item that does its work in a session with a Harness."
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.LlmWorkers.Turn

  schema "llm_workers" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :session_id, TypeID, prefix: Ids.session_prefix(), type: :uuid
    field :session_version, :integer, default: 0

    field :state, Ecto.Enum,
      values: [:preparing, :stopped, :in_turn, :closing, :blocked, :ended],
      default: :preparing

    field :opening, Ecto.Enum, values: [:first, :restarted]
    field :failed_turns, :integer, default: 0
    field :failure_reason, :string
    field :failure_detail, :string
    field :ended_at, :utc_datetime_usec
    has_many :turns, Turn, preload_order: [asc: :started_at, asc: :id]

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(llm_worker, changes) do
    llm_worker
    |> change(changes)
    |> unique_constraint(:work_item_id)
  end
end
