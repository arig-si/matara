defmodule Matara.LlmWorkers do
  @moduledoc "Decides what an LLM Worker is told, when, and when it is done. It listens to Work and to Execution, and calls both."

  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.LlmWorkers.InboxMessages
  alias Matara.LlmWorkers.WorkerScope
  alias Matara.Work

  def authenticate_token(%AccessToken{
        id: token_id,
        principal: %Principal{kind: "worker", id: work_item_id}
      }), do: {:ok, %{WorkerScope.scope(work_item_id) | token_id: token_id}}

  def read_inbox(scope, work_item_id) do
    with {:ok, %{entries: entries, actor_names: names}} <-
           Work.read_inbox(scope, work_item_id),
         do: {:ok, InboxMessages.combine(entries, names)}
  end
end
