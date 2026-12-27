defmodule MataraWeb.WorkItemMcp.Tools.Inbox do
  @moduledoc "Read unread entries, oldest first, and mark them read. Returns text."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.LlmWorkers

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, &LlmWorkers.read_inbox(&1, &1.subject_id))
  end
end
