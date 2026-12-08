defmodule MataraWeb.CustomerMcp.Tools do
  @moduledoc false

  alias Matara.CrossContext
  alias Matara.Work.Evented
  alias MataraWeb.WorkJson
  alias Matara.Access.Scope
  alias Matara.Configuration
  alias Matara.Input
  import Matara.Input, only: [invalid_input: 2]
  alias MataraWeb.CustomerMcp.Snapshot

  @max_bigint Input.max_bigint()
  @root_actions %{
    "amend_work_order" => "amend",
    "add_budget" => "change_budget",
    "accept_work_order" => "accept",
    "reject_work_order" => "reject",
    "cancel_work_order" => "cancel"
  }

  def definitions do
    Enum.map(tool_specs(), fn tool ->
      update_in(tool.inputSchema.properties, fn properties ->
        Map.new(properties, fn {field, schema} ->
          {field, Map.drop(schema, [:grapheme_limit, :nonblank, :work_id])}
        end)
      end)
    end)
  end

  defp tool_specs do
    order_id = work_id("wo", "Work Order id returned as work_order_id by create_work_order.")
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
        after:
          nullable(uuid("Floor UUID from next_after. Returns rows strictly after this UUID."))
      ),
      tool(
        "create_work_order",
        "Submit title, request, floor_id and a positive budget_nano. Omit revision_id for the Floor default. Keep the returned work_order_id for get_work_order and review actions. To delegate, give customer_id or customer_email. Root Asks still go to the submitter. Approvals go to the designated customer.",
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
            pattern: "^[a-z][a-z0-9-]{0,63}$",
            description:
              "Root Station Profile name. Defaults to the recommended Profile when present."
          }),
        acceptance: nullable(acceptance),
        due_on:
          nullable(%{type: "string", format: "date", description: "Due date in YYYY-MM-DD."}),
        customer_id:
          nullable(uuid("UUID of an existing Person. Give at most one customer selector.")),
        customer_email:
          nullable(text("Email of a visible Person. Give at most one customer selector.", 160, 1)),
        attachments: nullable(attachments())
      )
      |> put_in([:inputSchema, :not], %{
        required: [:customer_id, :customer_email],
        properties: %{customer_id: %{type: "string"}, customer_email: %{type: "string"}}
      }),
      tool(
        "get_work_order",
        "Inspect a Work Order by work_order_id. Read root.commitment and the full root.result. In needs_you, use asks.data[].ask_id with answer to respond to a question or direction, reply to a push_back with amend_work_order, and handle a paused budget with add_budget. For review, inspect the result for the current attempt, then accept_work_order or reject_work_order. ApprovalRequests are decided in Matara's CLI, REST or web UI. trouble identifies affected Work Items. Each page has its own next_after.",
        [work_order_id: order_id],
        limit: limit,
        asks_after:
          nullable(work_id("ask", "Ask id from needs_you.asks.next_after. Exclusive cursor.")),
        approvals_after:
          nullable(
            uuid(
              "ApprovalRequest UUID from needs_you.approval_requests.next_after. Exclusive cursor."
            )
          ),
        trouble_after:
          nullable(work_id("wi", "Work Item id from trouble.next_after. Exclusive cursor."))
      ),
      tool(
        "answer",
        "Answer an open Ask (a question or direction). Copy ask_id from needs_you.asks.data and pass the answer text. An Owner can answer any Person-addressed Ask. Other People can answer Asks addressed to them. ApprovalRequests have their own IDs and are decided in the CLI, web UI or REST.",
        ask_id: work_id("ask", "Ask id from get_work_order.needs_you.asks.data[].ask_id."),
        answer: text("Full answer to the Ask.", 20_000, 1)
      ),
      tool(
        "amend_work_order",
        "Reply to a root push-back or revise work in progress or paused. Give reply and any changed title, request or acceptance. Check the new handoff with get_work_order.",
        [
          work_order_id: order_id,
          reply: nonblank_text("Reply or explanation of the amendment.", 100_000)
        ],
        title: nullable(title),
        request: nullable(request),
        acceptance: nullable(acceptance)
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
        "After reviewing root.result in_review, give a reason explaining what to change. Inspect the next attempt with get_work_order.",
        work_order_id: order_id,
        reason: nonblank_text("Explanation of what should change in the next attempt.", 100_000)
      ),
      tool(
        "cancel_work_order",
        "Cancel this Work Order and its open descendants. Optionally give a reason.",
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
    with {:ok, scope} <- refresh_scope(scope),
         :ok <- require_person(scope),
         {:ok, schema} <- input_schema(name),
         {:ok, args} <- validate_args(args, schema) do
      dispatch(scope, name, args)
    end
  end

  defp refresh_scope(scope) do
    case CrossContext.refresh_scope(scope) do
      {:ok, scope} -> {:ok, scope}
      {:error, :not_found} -> {:error, :unauthenticated}
    end
  end

  defp require_person(%Scope{kind: :person}), do: :ok
  defp require_person(%Scope{}), do: {:error, :forbidden}

  defp dispatch(scope, "list_floors", args), do: CrossContext.list_floors(scope, args)

  defp dispatch(scope, "create_work_order", args) do
    with {:ok, submitted} <- Evented.submit_work_order(scope, args),
         {:ok, work_order} <- Evented.get_work_order(scope, submitted.id) do
      root = work_order.root_work_item
      {:ok, order_receipt(work_order.id, work_order.root_work_item_id, root, root.attempt)}
    end
  end

  defp dispatch(scope, "get_work_order", args), do: Snapshot.get(scope, args)

  defp dispatch(scope, "answer", %{"ask_id" => id} = args) do
    with {:ok, ask} <- Evented.post_answer(scope, id, Map.take(args, ["answer"])) do
      ask = WorkJson.ask(ask)

      {:ok,
       %{
         ask_id: ask.id,
         state: ask.state,
         answer: ask.answer,
         answered_by: ask.answered_by,
         answered_at: ask.answered_at && DateTime.to_iso8601(ask.answered_at)
       }}
    end
  end

  defp dispatch(scope, tool, %{"work_order_id" => id} = args)
       when is_map_key(@root_actions, tool) do
    with {:ok, work_order} <- Evented.get_work_order(scope, id),
         {:ok, item} <-
           Evented.act(
             scope,
             to_string(work_order.root_work_item_id),
             @root_actions[tool],
             Map.delete(args, "work_order_id")
           ) do
      {:ok, order_receipt(item.work_order_id, item.id, item, item.attempt)}
    end
  end

  defp order_receipt(order_id, root_id, value, attempt) do
    %{
      work_order_id: to_string(order_id),
      root_item_id: to_string(root_id),
      state: value.state,
      attempt: attempt,
      budget_nano: value.budget_nano,
      spent_nano: value.spent_nano
    }
  end

  defp input_schema(name) do
    case Enum.find(tool_specs(), &(&1.name == name)) do
      %{inputSchema: schema} -> {:ok, schema}
      nil -> invalid_input(:name, "must name a customer tool")
    end
  end

  defp validate_args(args, schema) when is_map(args) do
    allowed = Enum.map(Map.keys(schema.properties), &Atom.to_string/1)

    with :ok <- validate_keys(args, allowed),
         :ok <- validate_fields(args, schema),
         :ok <- validate_customer(args) do
      {:ok, Map.reject(args, fn {_key, value} -> is_nil(value) end)}
    end
  end

  defp validate_args(_args, _schema), do: invalid_input(:arguments, "must be an object")

  defp validate_keys(args, allowed) do
    if Map.keys(args) -- allowed == [],
      do: :ok,
      else: invalid_input(:arguments, "contains an unknown property")
  end

  defp validate_fields(args, schema) do
    Enum.reduce_while(Enum.sort(schema.properties), :ok, fn {field, property}, :ok ->
      result =
        case Map.fetch(args, Atom.to_string(field)) do
          {:ok, value} ->
            validate_value(field, value, property)

          :error ->
            if field in schema.required, do: invalid_input(field, "is required"), else: :ok
        end

      if result == :ok, do: {:cont, :ok}, else: {:halt, result}
    end)
  end

  defp validate_customer(%{"customer_id" => id, "customer_email" => email})
       when not is_nil(id) and not is_nil(email),
       do: invalid_input(:customer_email, "give either customer_email or customer_id")

  defp validate_customer(_args), do: :ok

  defp validate_value(_field, nil, %{type: [_, "null"]}), do: :ok

  defp validate_value(field, value, %{type: [type, "null"]} = property),
    do: validate_value(field, value, %{property | type: type})

  defp validate_value(field, nil, _property), do: invalid_input(field, "must not be null")

  defp validate_value(field, value, %{type: "integer", minimum: min, maximum: max} = property) do
    if value === 0 and property[:not] == %{const: 0} do
      invalid_input(field, "must be nonzero")
    else
      validate_scalar(field, value, min..max)
    end
  end

  defp validate_value(field, value, %{format: "uuid"}),
    do: validate_scalar(field, value, :id)

  defp validate_value(field, value, %{work_id: true, pattern: pattern}) do
    if is_binary(value) and Regex.match?(Regex.compile!(pattern), value),
      do: :ok,
      else: invalid_input(field, "is invalid")
  end

  defp validate_value(field, value, %{format: "date"}),
    do: validate_scalar(field, value, :iso_date)

  defp validate_value(:profile, value, _property) do
    if Configuration.key?(value),
      do: :ok,
      else: invalid_input(:profile, "must be a Profile name")
  end

  defp validate_value(field, value, %{type: "string", grapheme_limit: max} = property) do
    # Presence was checked above. Matara.Input applies the selected text rule to the raw text.
    with {:ok, _} <-
           Input.parse_input(
             %{Atom.to_string(field) => value},
             [{field, {text_rule(property), max}}],
             [
               field
             ]
           ),
         do: :ok
  end

  defp validate_value(:attachments, value, %{type: "array"}),
    do: Evented.validate_attachment_input(value)

  defp text_rule(%{nonblank: true}), do: :nonblank_string
  defp text_rule(%{minLength: 1}), do: :nonempty_string
  defp text_rule(_property), do: :string

  defp validate_scalar(field, value, rule) do
    with {:ok, _} <- Input.parse_input(%{Atom.to_string(field) => value}, [{field, rule}]),
         do: :ok
  end

  defp tool(name, description, required, optional \\ []) do
    %{
      name: name,
      description: description,
      inputSchema: object(Keyword.keys(required), Map.new(required ++ optional)),
      execution: %{taskSupport: "forbidden"}
    }
  end

  defp object(required, properties) do
    %{type: "object", required: required, properties: properties, additionalProperties: false}
  end

  defp uuid(description), do: %{type: "string", format: "uuid", description: description}

  defp work_id(prefix, description),
    do: %{
      type: "string",
      pattern: "^#{prefix}_[0-7][0-9a-hjkmnp-tv-z]{25}$",
      description: description,
      work_id: true
    }

  defp nullable(schema), do: %{schema | type: [schema.type, "null"]}

  defp text(description, max, min \\ 0) do
    %{
      type: "string",
      description: "#{description} Maximum #{max} grapheme clusters.",
      minLength: min,
      grapheme_limit: max
    }
  end

  defp nonblank_text(description, max) do
    text("#{description} Must contain a non-whitespace character.", max, 1)
    |> Map.put(:nonblank, true)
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
          label: text("Attachment label.", 200, 1) |> Map.delete(:grapheme_limit),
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
            description: "Absolute HTTP or HTTPS URL, up to 2048 grapheme clusters."
          }
        })
        |> Map.put(:oneOf, [
          %{required: [:file_sha256], properties: %{file_sha256: %{type: "string"}}},
          %{required: [:url], properties: %{url: %{type: "string"}}}
        ])
    }
  end
end
