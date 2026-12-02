defmodule MataraWeb.Mcp.CustomerTools do
  @moduledoc false

  alias Matara.{Accounts, Floors, Work}
  alias Matara.Accounts.Scope
  alias Matara.Floors.Configuration
  alias Matara.Work.Input
  alias MataraWeb.Mcp.CustomerSnapshot

  # The snapshot implementation is delivered on a separate branch.
  @compile {:no_warn_undefined, CustomerSnapshot}

  @max_bigint Input.max_bigint()
  @wait_categories ~w(needs_you trouble state_change)
  @root_actions %{
    "amend_work_order" => "amend",
    "add_budget" => "change_budget",
    "accept_work_order" => "accept",
    "reject_work_order" => "reject",
    "cancel_work_order" => "cancel"
  }

  def definitions do
    order_id = uuid("Work Order UUID returned as work_order_id by create_work_order.")
    title = text("Work Order title.", 1_000, 1)
    request = text("Full text of the request.", 100_000, 1)
    acceptance = text("Criteria for accepting the result.", 100_000)

    limit =
      integer("Number of entries per page, from 1 to 100. Defaults to 50.", 1, 100)
      |> Map.put(:default, 50)

    [
      tool(
        "list_floors",
        "Find the Floor for a new Work Order. Choose a row by name and use its id as create_work_order.floor_id. Follow next_after with after until null if needed.",
        [],
        limit: limit,
        after: uuid("Floor UUID from next_after. Returns rows strictly after this UUID.")
      ),
      tool(
        "create_work_order",
        "Submit title, request, floor_id and a positive budget_nano. Omit revision_id for the Floor default. Keep the returned work_order_id for wait_on_work_order, get_work_order and review actions. To delegate, give customer_id or customer_email. Root Questions still go to the submitter. Approvals go to the designated customer.",
        [
          floor_id: uuid("Floor UUID from list_floors.data[].id."),
          title: title,
          request: request,
          budget_nano:
            integer("Positive budget in nanodollars (1 USD is 1 billion).", 1, @max_bigint)
        ],
        revision_id:
          nullable(
            uuid("UUID of a Revision on this Floor. Defaults to the Floor's default Revision.")
          ),
        profile:
          nullable(%{
            type: "string",
            maxLength: 64,
            pattern: "^[a-z][a-z0-9-]*$",
            description:
              "Root Station Profile name. Defaults to the recommended Profile when present."
          }),
        acceptance: nullable(acceptance),
        due_on:
          nullable(%{type: "string", format: "date", description: "Due date in YYYY-MM-DD."}),
        customer_id:
          nullable(uuid("UUID of an existing Person. Give at most one customer selector.")),
        customer_email:
          text("Email of a visible Person. Give at most one customer selector.", 160, 1),
        attachments: attachments()
      )
      |> put_in([:inputSchema, :not], %{
        required: [:customer_id, :customer_email],
        properties: %{customer_id: %{type: "string"}}
      }),
      tool(
        "get_work_order",
        "Inspect a Work Order by work_order_id. Read root.commitment and the full root.result. In needs_you, use questions.data[].question_id with answer, reply to a push_back with amend_work_order, and handle a paused budget with add_budget. For review, inspect the result for the current attempt, then accept_work_order or reject_work_order. ApprovalRequests are decided in Matara's CLI, REST or web UI. trouble identifies affected Work Items. Each page has its own next_after.",
        [work_order_id: order_id],
        limit: limit,
        questions_after:
          uuid("Question UUID from needs_you.questions.next_after. Exclusive cursor."),
        approvals_after:
          uuid(
            "ApprovalRequest UUID from needs_you.approval_requests.next_after. Exclusive cursor."
          ),
        trouble_after: uuid("Work Item UUID from trouble.next_after. Exclusive cursor.")
      ),
      tool(
        "wait_on_work_order",
        "Wait for a customer action, runtime trouble or the root leaving work. Supply work_order_id. Optionally narrow on to needs_you, trouble or state_change, singly or together. timeout_seconds defaults to 300, range 1–3600. Declare the Tasks extension. This call immediately returns a taskId. Poll tasks/get with that ID to collect the completed tool result. Read the payload at tasks/get's result.structuredContent inside the task snapshot. Use signal.question_id and signal.text to answer, or get_work_order for full review text and details. Start another wait after acting. tasks/cancel stops only this wait. The task is retained for 24 hours beyond the deadline.",
        [work_order_id: order_id],
        timeout_seconds:
          integer("Wait duration in seconds, from 1 to 3600. Defaults to 300.", 1, 3600)
          |> Map.put(:default, 300),
        on: %{
          type: "array",
          description:
            "One to three distinct categories. Defaults to all three in the listed priority.",
          minItems: 1,
          maxItems: 3,
          uniqueItems: true,
          items: %{type: "string", enum: @wait_categories},
          default: @wait_categories
        }
      ),
      tool(
        "answer",
        "Answer an open Question addressed to you. Copy question_id from wait_on_work_order or needs_you.questions and pass the answer text. Then wait on the same Work Order again. ApprovalRequests have their own IDs and are decided in the CLI, web UI or REST.",
        question_id:
          uuid("Question UUID from a wait signal or get_work_order.needs_you.questions."),
        answer: text("Full answer to the Question.", 20_000, 1)
      ),
      tool(
        "amend_work_order",
        "Reply to a root push-back or revise work in progress or paused. Give reply and any changed title, request or acceptance. Wait again while the supplier reviews the handoff.",
        [
          work_order_id: order_id,
          reply: text("Reply or explanation of the amendment.", 100_000, 1)
        ],
        title: title,
        request: request,
        acceptance: acceptance
      ),
      tool(
        "add_budget",
        "Change the root budget by delta_nano, a signed nonzero number of nanodollars. To resume a budget pause, raise the budget above current spent_nano. Inspect the returned state.",
        work_order_id: order_id,
        delta_nano:
          integer(
            "Nonzero change in nanodollars. Negative values reduce the budget.",
            -@max_bigint - 1,
            @max_bigint
          )
          |> Map.put(:not, %{const: 0})
      ),
      tool(
        "accept_work_order",
        "After get_work_order shows in_review, inspect the full root.result and accept the current delivery using work_order_id.",
        work_order_id: order_id
      ),
      tool(
        "reject_work_order",
        "After reviewing root.result in_review, give a reason explaining what to change. Wait again for the next attempt.",
        work_order_id: order_id,
        reason: text("Explanation of what should change in the next attempt.", 100_000, 1)
      ),
      tool(
        "cancel_work_order",
        "Cancel this Work Order and its open descendants. Optionally give a reason. Use tasks/cancel to stop a wait while work continues.",
        [work_order_id: order_id],
        reason:
          nullable(
            text(
              "Reason for cancelling the Work Order. Matara trims surrounding whitespace and treats a blank reason as omitted.",
              100_000
            )
          )
      )
    ]
  end

  def call(scope, name, args) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- require_person(scope),
         {:ok, schema} <- input_schema(name),
         :ok <- validate_args(args, schema) do
      dispatch(scope, name, args)
    end
  end

  defdelegate evaluate(scope, spec, deadline_reached?), to: CustomerSnapshot
  defdelegate authorize_result(scope, work_order_id, payload_or_nil), to: CustomerSnapshot

  defp require_person(%Scope{kind: :person}), do: :ok
  defp require_person(%Scope{}), do: {:error, :forbidden}

  defp dispatch(scope, "list_floors", args), do: Floors.list_floors(scope, args)

  defp dispatch(scope, "create_work_order", args) do
    with {:ok, order} <- Work.submit_order(scope, args) do
      {:ok, Map.put(order, :work_order_id, order.id)}
    end
  end

  defp dispatch(scope, "get_work_order", args), do: CustomerSnapshot.get(scope, args)
  defp dispatch(scope, "wait_on_work_order", args), do: CustomerSnapshot.wait(scope, args)

  defp dispatch(scope, "answer", %{"question_id" => id} = args) do
    with {:ok, question} <- Work.answer_question(scope, id, Map.take(args, ["answer"])) do
      {:ok, Map.put(question, :question_id, question.id)}
    end
  end

  defp dispatch(scope, tool, %{"work_order_id" => id} = args)
       when is_map_key(@root_actions, tool) do
    with {:ok, order} <- Work.get_order(scope, id),
         {:ok, item} <-
           Work.act(
             scope,
             order.root_item_id,
             @root_actions[tool],
             Map.delete(args, "work_order_id")
           ) do
      receipt =
        item
        |> Map.take([:state, :attempt, :budget_nano, :spent_nano])
        |> Map.merge(%{work_order_id: item.order_id, root_item_id: item.id})

      {:ok, receipt}
    end
  end

  defp input_schema(name) do
    case Enum.find(definitions(), &(&1.name == name)) do
      %{inputSchema: schema} -> {:ok, schema}
      nil -> Input.invalid(:name, "must name a customer tool")
    end
  end

  defp validate_args(args, schema) when is_map(args) do
    if Map.keys(args) -- Enum.map(Map.keys(schema.properties), &Atom.to_string/1) == [] do
      Enum.reduce_while(Enum.sort(schema.properties), :ok, fn {field, property}, :ok ->
        result =
          case Map.fetch(args, Atom.to_string(field)) do
            {:ok, value} ->
              validate_value(field, value, property)

            :error ->
              if field in schema.required, do: Input.invalid(field, "is required"), else: :ok
          end

        if result == :ok, do: {:cont, :ok}, else: {:halt, result}
      end)
    else
      Input.invalid(:arguments, "contains an unknown property")
    end
  end

  defp validate_args(_args, _schema), do: Input.invalid(:arguments, "must be an object")

  defp validate_value(_field, nil, %{type: ["string", "null"]}), do: :ok

  defp validate_value(field, value, %{type: ["string", "null"]} = property),
    do: validate_value(field, value, %{property | type: "string"})

  defp validate_value(field, value, %{type: "integer", minimum: min, maximum: max} = property) do
    if value === 0 and property[:not] == %{const: 0} do
      Input.invalid(field, "must be nonzero")
    else
      validate_scalar(field, value, min..max)
    end
  end

  defp validate_value(field, value, %{format: "uuid"}), do: validate_scalar(field, value, :id)

  defp validate_value(field, value, %{format: "date"}),
    do: validate_scalar(field, value, :iso_date)

  defp validate_value(:profile, value, _property) do
    if Configuration.key?(value),
      do: :ok,
      else: Input.invalid(:profile, "must be a Profile name")
  end

  defp validate_value(field, value, %{type: "string"} = property) do
    rule = if property[:minLength] == 1, do: :nonempty_string, else: :string
    validate_scalar(field, value, rule)
  end

  defp validate_value(:on, value, %{minItems: min, maxItems: max, items: %{enum: allowed}}) do
    if is_list(value) and length(value) in min..max and value -- allowed == [],
      do: :ok,
      else: Input.invalid(:on, "must contain one to three distinct wait categories")
  end

  # Work.submit_order/2 validates the attachment's closed shape and resolves its target on the Floor.
  defp validate_value(:attachments, value, %{maxItems: max}) do
    if is_list(value) and length(value) <= max,
      do: :ok,
      else: Input.invalid(:attachments, "must be an array of at most #{max} entries")
  end

  defp validate_scalar(field, value, rule) do
    with {:ok, _} <- Input.parse(%{Atom.to_string(field) => value}, [{field, rule}]), do: :ok
  end

  defp tool(name, description, required, optional \\ []) do
    %{
      name: name,
      description: description,
      inputSchema: object(Keyword.keys(required), Map.new(required ++ optional))
    }
  end

  defp object(required, properties) do
    %{type: "object", required: required, properties: properties, additionalProperties: false}
  end

  defp uuid(description), do: %{type: "string", format: "uuid", description: description}
  defp nullable(schema), do: %{schema | type: [schema.type, "null"]}

  defp text(description, max, min \\ 0) do
    # Work measures text in grapheme clusters, while JSON Schema maxLength counts code points.
    %{
      type: "string",
      description: "#{description} Maximum #{max} grapheme clusters.",
      minLength: min
    }
  end

  defp integer(description, min, max) do
    %{type: "integer", description: description, minimum: min, maximum: max}
  end

  defp attachments do
    %{
      type: "array",
      description:
        "Up to 100 attachments in supplied order. Defaults to empty. Transfer Files using CLI or REST.",
      default: [],
      maxItems: 100,
      items:
        object([:label], %{
          label: text("Attachment label.", 200, 1),
          file_sha256: %{
            type: ["string", "null"],
            pattern: "^[0-9a-f]{64}$",
            minLength: 64,
            maxLength: 64,
            description: "Lowercase SHA-256 digest of an attachable File on this Floor."
          },
          url: %{
            type: ["string", "null"],
            pattern: "^[Hh][Tt][Tt][Pp][Ss]?://",
            format: "uri",
            maxLength: 2_048,
            description: "Absolute HTTP or HTTPS URL, up to 2048 characters."
          }
        })
        |> Map.put(:oneOf, [
          %{required: [:file_sha256], properties: %{file_sha256: %{type: "string"}}},
          %{required: [:url], properties: %{url: %{type: "string"}}}
        ])
    }
  end
end
