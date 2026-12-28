defmodule Matara.LlmWorkers.InTurnMessage do
  @moduledoc "What an LLM Worker writes while it works in a Turn."
  use Matara.Schema

  alias Matara.LlmWorkers.Turn

  schema "llm_worker_in_turn_messages" do
    field :text, :string
    field :written_at, :utc_datetime_usec
    belongs_to :turn, Turn

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
