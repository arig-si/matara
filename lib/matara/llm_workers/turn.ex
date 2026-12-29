defmodule Matara.LlmWorkers.Turn do
  @moduledoc "One stretch of work of an LLM Worker, from when it starts working until it stops. Its outcome is unknown when the next Turn had started before the end of this one was read."
  use Matara.Schema

  alias Matara.LlmWorkers.InTurnMessage
  alias Matara.LlmWorkers.LlmWorker

  schema "llm_worker_turns" do
    field :number, :integer
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :outcome, Ecto.Enum, values: [:done, :failed, :interrupted]
    field :error, :string
    field :closing_message, :string
    belongs_to :llm_worker, LlmWorker
    has_many :in_turn_messages, InTurnMessage

    timestamps(type: :utc_datetime_usec)
  end
end
