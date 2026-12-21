defmodule MataraWeb.WorkItemMcp.Tools.Inbox do
  @moduledoc "Read unread entries, oldest first, and mark them read. Returns text."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Work

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      with {:ok, %{text: text}} <- Work.read_inbox(scope, scope.subject_id), do: {:ok, text}
    end)
  end
end
