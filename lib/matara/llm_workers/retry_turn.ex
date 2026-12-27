defmodule Matara.LlmWorkers.RetryTurn do
  @moduledoc false
  use Oban.Worker, queue: :default

  import Ecto.Query

  alias Matara.Execution
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.Prompts
  alias Matara.LlmWorkers.Turn
  alias Matara.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"llm_worker_id" => id, "failed_turns" => failed_turns}}) do
    case Repo.get!(LlmWorker, id) do
      %{state: :stopped, failed_turns: ^failed_turns, failure_reason: nil} = llm_worker ->
        retry(llm_worker)

      %{state: :in_turn, failed_turns: ^failed_turns} ->
        {:snooze, 1}

      _moved_on ->
        :ok
    end
  end

  defp retry(llm_worker) do
    text = llm_worker |> last_error() |> Prompts.continue_after()

    case Execution.prompt_session(llm_worker.session_id, llm_worker.session_version, text) do
      :ok -> :ok
      {:error, :stale} -> {:snooze, 1}
    end
  end

  defp last_error(llm_worker) do
    Repo.one!(
      from turn in Turn,
        where: turn.llm_worker_id == ^llm_worker.id and turn.outcome == :failed,
        order_by: [desc: turn.started_at],
        limit: 1,
        select: turn.error
    )
  end
end
