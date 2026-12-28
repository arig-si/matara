defmodule Matara.LlmWorkers.RetryTurn do
  @moduledoc false
  use Oban.Worker, queue: :default, unique: [keys: [:turn_id], states: :incomplete]

  alias Matara.LlmWorkers.Steps
  alias Matara.LlmWorkers.Turn
  alias Matara.Repo

  @retry_after_s 2

  def schedule(%Turn{} = turn, failed_turns) do
    %{turn_id: turn.id}
    |> new(schedule_in: @retry_after_s * failed_turns)
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"turn_id" => id}}) do
    with {:error, :stale} <- Turn |> Repo.get!(id) |> Repo.preload(:llm_worker) |> Steps.retry(),
         do: {:snooze, 1}
  end
end
