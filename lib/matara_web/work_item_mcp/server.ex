defmodule MataraWeb.WorkItemMcp.Server do
  @moduledoc false

  use Anubis.Server,
    name: "matara",
    version: "0.3.0",
    capabilities: [:tools],
    protocol_versions: ~w(2025-03-26 2025-06-18 2025-11-25)

  alias Anubis.Server.Component.Tool
  alias Anubis.Server.Response
  alias Matara.CrossContext
  alias MataraWeb.Rest.Errors
  alias MataraWeb.WorkItemMcp.Tools

  @impl Anubis.Server
  def server_instructions(%{assigns: %{current_scope: %{subject_id: id}}}) do
    "The work item tools of Matara for Work Item #{id}. You are the Station that supplies it: read it with work_item, review it in its handoff and commit_work_item or push_back, send work to the Stations below you with create_work_item, and reply to their push backs with amend_work_item. Use ask to send a question or a direction. Check inbox for Asks, answers and results, share code through the Work Order's git Repositories (create_repository, repositories), and finish with return_result."
  end

  @impl Anubis.Server
  def server_tools(_tools, _frame) do
    Enum.map(Tools.list(), fn {name, description, schema} ->
      # Receive the raw arguments so Matara can return input errors as tool results.
      %Tool{
        name: name,
        description: description,
        input_schema: schema,
        validate_input: &{:ok, &1}
      }
    end)
  end

  @impl Anubis.Server
  def handle_tool_call(name, args, %{assigns: %{current_scope: scope}} = frame) do
    result =
      with {:ok, scope} <- refresh_scope(scope), do: Tools.call(name, scope, args)

    {:reply, tool_response(result), frame}
  end

  defp refresh_scope(scope) do
    case CrossContext.refresh_scope(scope) do
      {:ok, scope} -> {:ok, scope}
      {:error, _reason} -> {:error, :unauthenticated}
    end
  end

  defp tool_response({:ok, text}), do: Response.text(Response.tool(), text)

  defp tool_response({:error, reason}),
    do: Response.error(Response.tool(), Errors.tool_message(reason))
end
