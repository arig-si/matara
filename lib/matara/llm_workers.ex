defmodule Matara.LlmWorkers do
  @moduledoc "Decides what an LLM Worker is told and when, and keeps what it wrote. It hears from Work and from Execution, and calls both."

  alias Matara.LlmWorkers.InboxMessages
  alias Matara.Work

  def read_inbox(scope, work_item_id) do
    with {:ok, %{entries: entries, actor_names: names}} <- Work.read_inbox(scope, work_item_id),
         do: {:ok, InboxMessages.combine(entries, names)}
  end
end
