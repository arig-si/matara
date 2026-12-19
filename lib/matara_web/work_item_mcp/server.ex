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
  alias Matara.Input
  alias Matara.Work
  alias MataraWeb.Rest.Errors
  alias MataraWeb.WorkItemMcp.Allocation
  alias MataraWeb.WorkItemMcp.Lifecycle
  alias MataraWeb.WorkItemMcp.Reads
  alias MataraWeb.WorkItemMcp.Repositories

  @money %{"type" => ["number", "string"]}
  @attachments %{
    "type" => ["array", "null"],
    "description" => "Each attachment needs a label and either a File SHA-256 digest or a URL.",
    "items" => %{
      "type" => "object",
      "oneOf" =>
        for {target, other} <- [{"file_sha256", "url"}, {"url", "file_sha256"}] do
          %{
            "type" => "object",
            "properties" => %{
              "label" => %{"type" => "string"},
              target => %{"type" => "string"},
              other => %{"type" => "null"}
            },
            "required" => ["label", target],
            "additionalProperties" => false
          }
        end
    }
  }

  @tools [
    {"work_item", Reads, "Read your Work Item, including its request, handoff and inputs.", [],
     []},
    {"work_order", Reads, "Read the Work Order your item belongs to.", [], []},
    {"stations", Reads, "List the Stations you send to and their load and profiles.", [], []},
    {"create_work_item", Allocation,
     "Create a child for a Station you send to, using your budget. Without a profile, use the supplier's recommended one. Returns the new Work Item id.",
     [:supplier, :title, :request, :acceptance, budget: @money],
     [:profile, attachments: @attachments]},
    {"commit_work_item", Lifecycle,
     "Commit to your item at the end of handoff, stating your understanding. It is in work at once.",
     [:understanding], []},
    {"push_back", Lifecycle, "Push back on your item during handoff, giving your reasons.",
     [:reasons], []},
    {"amend_work_item", Lifecycle,
     "Amend an item you created or reply to its supplier's push back.", [:item_id, :reply],
     [:title, :request, :acceptance]},
    {"create_repository", Repositories,
     "Create an empty git Repository with main as its default branch and return its clone URL.",
     [:name], [deliverable: %{"type" => "boolean", "default" => false}]},
    {"repositories", Repositories,
     "List the git Repositories of your Work Order, with clone URLs and deliverable marks.", [],
     []},
    {"return_result", Lifecycle, "Return your item's result to its customer.", [:result], []},
    {"accept", Lifecycle, "Accept the result of an item you created.", [:item_id], []},
    {"reject", Lifecycle, "Reject the result of an item you created, giving a reason.",
     [:item_id, :reason], []},
    {"cancel", Lifecycle, "Cancel an item you created and its open descendants.", [:item_id],
     [:reason]},
    {"retry", Lifecycle, "Ask for an item you created to be started again as it is.", [:item_id],
     [:reason]},
    {"budget", Allocation, "See your budget, spend, unallocated budget and items you created.",
     [], []},
    {"add_budget", Allocation, "Move budget from your item to an item you created.",
     [:item_id, amount: @money], []},
    {"ask", Lifecycle,
     "Send a question or a direction to your customer. Use item_id to send it to the supplier of a Work Item you created. The Ask stays open until answered or until its Work Item is accepted or cancelled. To ask your customer about an earlier Ask addressed to you, set regarding to the ID of that Ask.",
     [:text], [:item_id, :regarding, wait: %{"type" => ["boolean", "null"], "default" => false}]},
    {"answer", Lifecycle,
     "Use the Ask ID to respond to an open question or direction addressed to you about your Work Item or one you created. This marks the Ask as answered.",
     [:ask_id, :answer], []},
    {"inbox", Reads, "Read unread entries, oldest first, and mark them read.", [], []}
  ]

  field = fn
    {key, schema}, _type -> {Atom.to_string(key), schema}
    key, type -> {Atom.to_string(key), %{"type" => type}}
  end

  {schemas, dispatch} =
    Enum.map_reduce(@tools, %{}, fn {name, module, description, required, optional}, dispatch ->
      required_fields = Enum.map(required, &field.(&1, "string"))
      optional_fields = Enum.map(optional, &field.(&1, ["string", "null"]))
      properties = Map.new(required_fields ++ optional_fields)
      required = Enum.map(required_fields, &elem(&1, 0))
      schema = %{"type" => "object", "properties" => properties, "required" => required}

      {{name, description, schema},
       Map.put(dispatch, name, {module, required, Map.keys(properties)})}
    end)

  @schemas schemas
  @dispatch dispatch
  @reads ~w(work_item work_order stations repositories budget inbox)
  @id_fields [
    {"item_id", "Work Item", &Work.parse_work_item_id/1},
    {"ask_id", "Ask", &Work.parse_ask_id/1},
    {"regarding", "Ask", &Work.parse_ask_id/1}
  ]

  @impl Anubis.Server
  def server_instructions(%{assigns: %{current_scope: %{subject_id: id}}}) do
    "The work item tools of Matara for Work Item #{id}. You are the Station that supplies it: read it with work_item, review it in its handoff and commit_work_item or push_back, send work to the Stations below you with create_work_item, and reply to their push backs with amend_work_item. Use ask to send a question or a direction. Check inbox for Asks, answers and results, share code through the Work Order's git Repositories (create_repository, repositories), and finish with return_result."
  end

  @impl Anubis.Server
  def server_tools(_tools, _frame) do
    Enum.map(@schemas, fn {name, description, schema} ->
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
    {module, required, fields} = Map.fetch!(@dispatch, name)
    args = Map.take(args, fields)

    result =
      try do
        with {:ok, scope} <- refresh_scope(scope),
             :ok <- allow_tool(name, scope),
             :ok <- require_fields(args, required),
             :ok <- validate_ids(args) do
          module.call(name, scope, exact_money(name, args))
        end
      rescue
        Ecto.NoResultsError -> {:error, :not_found}
        Ecto.Query.CastError -> Input.invalid_input(:id, "is invalid")
      end

    {:reply, tool_response(result), frame}
  end

  defp refresh_scope(scope) do
    case CrossContext.refresh_scope(scope) do
      {:ok, scope} -> {:ok, scope}
      {:error, _reason} -> {:error, :unauthenticated}
    end
  end

  defp allow_tool(name, _scope) when name in @reads, do: :ok
  defp allow_tool(_name, scope), do: Work.worker_command_allowed(scope)

  # Work validates field values. Keep the tool's required fields and check IDs
  # before Work uses them to look up an item or Ask.
  defp require_fields(args, required) do
    case Enum.find(required, &is_nil(args[&1])) do
      nil -> :ok
      field -> {:error, "#{field} is required."}
    end
  end

  defp validate_ids(args) do
    Enum.find_value(@id_fields, :ok, fn {field, type, parse} ->
      value = args[field]

      if not is_nil(value) and parse.(value) == :error do
        {:error, "#{field} must be a #{type} id."}
      end
    end)
  end

  defp exact_money("create_work_item", %{"budget" => {:json_decimal, value}} = args),
    do: %{args | "budget" => value}

  defp exact_money("add_budget", %{"amount" => {:json_decimal, value}} = args),
    do: %{args | "amount" => value}

  defp exact_money(_name, args), do: args

  defp tool_response({:ok, text}), do: Response.text(Response.tool(), text)

  defp tool_response({:error, reason}),
    do: Response.error(Response.tool(), Errors.tool_message(reason))
end
