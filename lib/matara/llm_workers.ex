defmodule Matara.LlmWorkers do
  @moduledoc "Prompts the LLM Worker of each Work Item and stores its Turns and messages. Subscribes to the events of Work and to the Session changes of Execution."

  alias Matara.LlmWorkers.InboxMessages
  alias Matara.Work

  def read_inbox(scope, work_item_id) do
    with {:ok, %{entries: entries, actor_names: names}} <- Work.read_inbox(scope, work_item_id),
         do: {:ok, InboxMessages.combine(entries, names)}
  end
end
