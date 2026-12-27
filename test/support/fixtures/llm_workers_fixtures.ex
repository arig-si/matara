defmodule Matara.LlmWorkersFixtures do
  @moduledoc false

  alias Matara.EventStore
  alias Matara.Execution.Sessions
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.SessionListener
  alias Matara.LlmWorkers.WorkListener
  alias Matara.Repo
  alias Matara.WorkSubscribers

  def hear_work do
    WorkSubscribers.run(WorkSubscribers.all())
    :ok = EventStore.run_in_sandbox(WorkListener.handler())
  end

  def hear_session, do: :ok = EventStore.run_in_sandbox(SessionListener.handler())

  def happened(work_item_id, events) do
    %{session_id: session_id} = llm_worker(work_item_id)
    now = DateTime.utc_now()

    :ok =
      Sessions.record(session_id, Enum.map(events, &%{&1 | session_id: session_id, at: now}),
        prompt: nil
      )

    hear_session()
  end

  def closed(work_item_id, failure \\ nil) do
    Sessions.finish(
      llm_worker(work_item_id).session_id,
      failure,
      Matara.Extensions.ConnectionManager
    )

    hear_session()
  end

  def llm_worker(work_item_id) do
    LlmWorker |> Repo.get_by!(work_item_id: work_item_id) |> Repo.preload(:turns)
  end
end
