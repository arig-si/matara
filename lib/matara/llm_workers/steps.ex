defmodule Matara.LlmWorkers.Steps do
  @moduledoc "Executes the next step for an LLM Worker: sends a prompt, schedules a retry or raises a Blocker."

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Ids
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.NextStep
  alias Matara.LlmWorkers.Prompts
  alias Matara.LlmWorkers.RetryTurn
  alias Matara.LlmWorkers.Turn
  alias Matara.Repo
  alias Matara.Work

  @max_detail 2_000

  def take(%LlmWorker{ended_at: nil} = llm_worker) do
    with {:ok, next} <- next(llm_worker), do: take(next, llm_worker)
  end

  def take(%LlmWorker{}), do: :ok

  def retry(%Turn{llm_worker: %{ended_at: nil} = llm_worker} = turn) do
    case next(llm_worker) do
      {:ok, {:retry, %{id: id}, _failed}} when id == turn.id ->
        tell(llm_worker, Prompts.continue_after(turn.error))

      {:ok, _moved_on} ->
        :ok

      error ->
        error
    end
  end

  def retry(%Turn{}), do: :ok

  defp next(%LlmWorker{work_item_id: work_item_id} = llm_worker) do
    with {:ok, wake} <- Work.fetch_worker_wake(Scope.worker(work_item_id), work_item_id) do
      wake = Map.put(wake, :blocked, Work.work_item_blocked?(work_item_id))
      {:ok, llm_worker |> latest_turns() |> NextStep.next(wake)}
    end
  end

  defp latest_turns(llm_worker) do
    Repo.all(
      from turn in Turn,
        where: turn.llm_worker_id == ^llm_worker.id,
        order_by: [desc: turn.number],
        limit: ^NextStep.max_failed_turns()
    )
  end

  defp take(:wait, _llm_worker), do: :ok

  defp take({:prompt, what}, llm_worker) do
    with {:ok, text} <- text(what, llm_worker),
         {:error, :stale} <- tell(llm_worker, text),
         do: :ok
  end

  defp take({:retry, turn, failed}, _llm_worker) do
    with {:ok, _job} <- RetryTurn.schedule(turn, failed), do: :ok
  end

  defp take({:give_up, turn}, llm_worker) do
    raise_blocker(
      llm_worker,
      "gave_up",
      "The LLM Worker failed #{NextStep.max_failed_turns()} Turns in a row: #{turn.error}"
    )
  end

  defp text(:resumed, _llm_worker), do: {:ok, Prompts.resumed()}
  defp text({:unread, unread}, _llm_worker), do: {:ok, Prompts.wake(unread)}

  defp text(:opening, %{work_item_id: work_item_id} = llm_worker) do
    with {:ok, view} <- Work.fetch_worker_view(Scope.worker(work_item_id), work_item_id),
         do: {:ok, Prompts.opening(view, takes_over?: takes_over?(llm_worker))}
  end

  defp takes_over?(%{id: id, work_item_id: work_item_id}) do
    Repo.exists?(
      from earlier in LlmWorker,
        where: earlier.work_item_id == ^work_item_id and earlier.id != ^id
    )
  end

  defp tell(%{session_id: session_id, heard: heard} = llm_worker, text) do
    with {:error, :too_large} <- Execution.prompt(Scope.system(), session_id, heard, text),
         do: raise_blocker(llm_worker, "prompt_too_large", "A prompt was too large to send.")
  end

  defp raise_blocker(%{work_item_id: work_item_id} = llm_worker, reason, detail) do
    scope = %{Scope.system() | principal: Scope.worker(work_item_id).principal}

    attrs = %{
      id: to_string(Ids.blocker_id_of_session(llm_worker.session_id)),
      reason: reason,
      detail: String.slice(detail, 0, @max_detail)
    }

    case Work.raise_blocker(scope, work_item_id, attrs) do
      {:ok, _work_order, _version} -> :ok
      {:error, {:rule, _it_ended}} -> :ok
      error -> error
    end
  end
end
