defmodule Matara.LlmWorkers.Turn do
  @moduledoc false
  use Matara.Schema

  alias Matara.LlmWorkers.LlmWorker

  schema "llm_worker_turns" do
    field :prompted, :boolean
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :outcome, Ecto.Enum, values: [:done, :failed, :interrupted]
    field :error, :string
    field :commentary, {:array, :string}, default: []
    field :closing_message, :string
    belongs_to :llm_worker, LlmWorker

    timestamps(type: :utc_datetime_usec)
  end
end
