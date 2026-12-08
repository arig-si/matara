defmodule MataraWeb.Rest.Operations do
  alias Matara.Work.Evented
  alias OpenApiSpex.{Header, Operation, Response, Schema}

  import MataraWeb.Rest.Schemas

  @json "application/json"

  def operation(:list_people),
    do: %{page(:list_people, "Person", []) | description: "Owner only. Ordered by ID."}

  def operation(:create_person) do
    write(
      :create_person,
      "Person",
      [],
      object(%{email: text(160), role: %{person_role() | default: "viewer"}}, [:email]),
      status: 201,
      description: "Owner only. Creates a person with the Viewer role by default."
    )
  end

  def operation(:get_person),
    do: %{
      read(:get_person, "Person", [:id])
      | description: "Visible to Owners, Admins and the person."
    }

  def operation(:issue_token) do
    write(
      :issue_token,
      "IssuedToken",
      [],
      object(%{kind: enum(["person"]), subject_id: id()}),
      status: 201,
      description:
        "Owner only. Issues a new bearer and revokes all previous bearers for the person."
    )
  end

  def operation(:revoke_token), do: write(:revoke_token, "Token", [:id], nil)

  def operation(:mint_runner_token) do
    write(:mint_runner_token, "IssuedToken", [:id], object(%{run: integer(1)}, [:run]),
      status: 201,
      description:
        "Runtime only. Send the launch generation assigned as MATARA_RUN. " <>
          "The token is bound to the Work Item and its Extension caller generation. " <>
          "Finished items return 409."
    )
  end

  def operation(:list_floors), do: page(:list_floors, "Floor", [])

  def operation(:list_extensions) do
    params = pagination_parameters(ref("ExtensionIdentifier"))

    %{
      build(:list_extensions, params, ref("ExtensionPage"), 200, nil)
      | description: "Owner only. Ordered by ascending ASCII identifier."
    }
  end

  def operation(:register_extension) do
    response =
      Operation.response(
        "Registered or replaced",
        @json,
        data_schema(ref("ExtensionRegistration")),
        headers: %{"Cache-Control" => %Header{required: true, schema: enum(["no-store"])}}
      )

    operation =
      build_operation(
        :register_extension,
        [extension_parameter()],
        200,
        response,
        request_body(ref("RegisterExtension"))
      )

    %{
      operation
      | description:
          "Owner only. Every successful write replaces the prior key. Save the new key from this response."
    }
  end

  def operation(:delete_extension) do
    operation =
      build(:delete_extension, [extension_parameter()], data_schema(ref("Extension")), 200, nil)

    %{operation | description: "Owner only. Returns metadata for the registration removed."}
  end

  def operation(:list_extension_references) do
    params = path_parameters([:id]) ++ pagination_parameters(ref("ExtensionIdentifier"))

    %{
      build(:list_extension_references, params, ref("ExtensionReferencePage"), 200, nil)
      | description:
          "For people with access to the Revision. Lists distinct references in ascending ASCII identifier order with live registration status."
    }
  end

  def operation(:list_secrets), do: secret_page(:list_secrets, "FloorSecret")

  def operation(:list_secret_references),
    do: secret_page(:list_secret_references, "SecretReferenceStatus")

  def operation(:set_secret),
    do: secret_mutation(:set_secret, request_body(ref("SetFloorSecret")))

  def operation(:delete_secret), do: secret_mutation(:delete_secret, nil)

  def operation(:list_runs),
    do:
      page(:list_runs, "Run", [:id])
      |> Map.put(
        :description,
        "Runtime only. Includes items until Wanted and Actual are both stopped."
      )

  def operation(:create_floor) do
    schema = object(%{name: required_text(200), top_group_name: key()}, [:name])

    write(:create_floor, "Floor", [], schema,
      status: 201,
      description: "Creates an empty Revision 1 and makes it the Default Revision."
    )
  end

  def operation(:rename_floor) do
    schema = object(%{name: required_text(200), default_revision_id: id()}, [])

    write(:rename_floor, "Floor", [:id], schema,
      summary: "Update Floor name or Default Revision",
      description: "The Default Revision must belong to the Floor and be complete."
    )
  end

  def operation(:delete_floor), do: write(:delete_floor, "Floor", [:id], nil)

  def operation(:report_heartbeat) do
    runner =
      object(%{work_item_id: id(), run: %{counter(0) | maximum: 2_147_483_647}}, [:work_item_id])

    runners = %{
      array(runner)
      | maxItems: 10_000,
        description: "Runner heartbeats reported by the runtime."
    }

    body = request_body(object(%{runners: runners}))
    build(:report_heartbeat, path_parameters([:id]), data_schema(object(%{})), 200, body)
  end

  def operation(:list_revisions), do: page(:list_revisions, "Revision", [:id])

  def operation(:update_revision) do
    write(:update_revision, "Revision", [:id], object(revision_fields(), []),
      description: "Updates settings on an editable Revision. Runtime is replaced whole."
    )
  end

  def operation(:fork_revision) do
    write(:fork_revision, "Revision", [:id], nil,
      status: 201,
      description: "Copies configuration into the next editable Revision of the Floor."
    )
  end

  def operation(:list_groups), do: page(:list_groups, "Group", [:id])

  def operation(:create_group) do
    fields = group_fields() |> Map.delete(:root_station_id) |> Map.put(:parent_group_id, id())
    write(:create_group, "Group", [:id], object(fields, [:name, :parent_group_id]), status: 201)
  end

  def operation(:update_group) do
    write(:update_group, "Group", [:id], object(Map.delete(group_fields(), :name), []),
      description: "If provided, the Root Station must belong directly to this group."
    )
  end

  def operation(:delete_group) do
    write(:delete_group, "Group", [:id], nil,
      description: "Deletes an empty group below the top group of an editable Revision."
    )
  end

  def operation(:list_stations) do
    station = %Schema{oneOf: [ref("Station"), ref("RunnerStationTopology")]}
    parameters = path_parameters([:id]) ++ pagination_parameters(id())
    build(:list_stations, parameters, page_schema(station, id()), 200, nil)
  end

  def operation(:create_station) do
    schema = object(station_fields(), [:group_id, :name])
    write(:create_station, "Station", [:id], schema, status: 201)
  end

  def operation(:update_station),
    do: write(:update_station, "Station", [:id], object(station_fields(), []))

  def operation(:delete_station) do
    write(:delete_station, "Station", [:id], nil,
      description:
        "Deletes a Station in an editable Revision subject to Root Station restrictions."
    )
  end

  def operation(:list_orders) do
    operation = page(:list_orders, "Order", [])
    floor = Operation.parameter(:floor_id, :query, id(), "Only the Work Orders of this Floor")
    order = Operation.parameter(:order, :query, enum(~w(asc desc)), "Work Order id order")
    %{operation | parameters: operation.parameters ++ [floor, order]}
  end

  def operation(:get_order), do: read(:get_order, "OrderDetail", [:id])
  def operation(:list_items), do: page(:list_items, "ItemListEntry", [:id])
  def operation(:station_setup), do: read(:station_setup, "StationSetup", [:id])
  def operation(:agent_view), do: read(:agent_view, "AgentView", [:id])

  def operation(:read_inbox) do
    write(:read_inbox, "Inbox", [:id], nil,
      description: "Reads and marks up to 100 entries for the runner's Work Item, oldest first."
    )
  end

  def operation(:runner_heartbeat),
    do: write(:runner_heartbeat, "Runner", [:id], object(%{run: counter(0)}))

  def operation(:park_runner) do
    response = %Response{description: "No Content"}
    build_operation(:park_runner, path_parameters([:id]), 204, response)
  end

  def operation(:get_item), do: read(:get_item, "ItemDetail", [:id])

  def operation(:append_transcript) do
    fields = %{
      turn: %{counter(0) | maximum: 2_147_483_647},
      attempt: %Schema{
        type: :integer,
        description: "Defaults to the current attempt when out of range"
      },
      jsonl: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 1_048_576,
        description: "Transcript bytes as a string, at most 1,048,576 bytes"
      },
      file: %Schema{type: :string, format: :uuid, description: "Dedupe file ID, paired with from"},
      from: integer(0)
    }

    receipt =
      object(%{
        id: nullable(id()),
        seq: integer(0),
        work_item_id: id(),
        attempt: counter(1),
        turn: counter(0),
        size: counter(0),
        created_at: timestamp()
      })

    body = request_body(object(fields, [:turn, :jsonl]), "Transcript part")
    build(:append_transcript, path_parameters([:id]), data_schema(receipt), 200, body)
  end

  def operation(:read_transcript) do
    attempt =
      Operation.parameter(
        :attempt,
        :query,
        %{counter(1) | maximum: 2_147_483_647},
        "Return only this attempt without marker lines"
      )

    response =
      Operation.response("Transcript bytes in attempt and sequence order", "text/plain", text())

    operation =
      build_operation(:read_transcript, path_parameters([:id]) ++ [attempt], 200, response)

    %{operation | responses: Map.delete(operation.responses, 406)}
  end

  def operation(:browser_transcript), do: nil

  def operation(:list_asks) do
    state = Operation.parameter(:state, :query, ask_state(), "Ask state")
    addressed_to = Operation.parameter(:addressed_to, :query, enum(["me"]), "Asks for you")
    page(:list_asks, "Ask", [:id], [state, addressed_to])
  end

  def operation(:list_events) do
    parameters =
      path_parameters([:id]) ++
        pagination_parameters(%{integer(0) | default: 0}) ++
        [
          Operation.parameter(:before, :query, integer(1), "Exclusive upper sequence bound"),
          Operation.parameter(
            :order,
            :query,
            %{enum(~w(asc desc)) | default: "asc"},
            "Sequence order"
          ),
          Operation.parameter(
            :kind,
            :query,
            array(enum(Evented.history_kinds())),
            "History kinds",
            style: :form,
            explode: false
          )
        ]

    fields = %{
      data: array(ref("Event")),
      next_after: nullable(integer(1)),
      next_before: nullable(integer(1))
    }

    build(:list_events, parameters, object(fields, [:data, :next_after]), 200, nil)
  end

  def operation(:submit_order) do
    fields =
      work_item_input()
      |> Map.merge(order_owner_fields())
      |> Map.merge(%{
        floor_id: id(),
        revision_id: nullable(id()),
        customer_email: required_text(160)
      })

    schema = object(fields, [:floor_id, :title, :request, :budget_nano])

    operation =
      write(:submit_order, "Order", [], schema,
        status: 201,
        description:
          "Every Extension declared by a Station on the selected Revision must be registered."
      )

    put_in(
      operation.responses[409].description,
      "Operation conflicts with current state. A missing Extension is reported with its Station and identifier."
    )
  end

  def operation(:list_children), do: page(:list_children, "ChildAllocation", [:id])

  def operation(:create_child) do
    fields =
      Map.merge(work_item_input(), %{supplying_station_id: id(), supplier: required_text(64)})

    required = [:title, :request, :budget_nano]
    schema = object(fields, required)

    schema = %{
      schema
      | oneOf: [
          %Schema{required: [:supplying_station_id]},
          %Schema{required: [:supplier]}
        ]
    }

    write(:create_child, "Item", [:id], schema, status: 201)
  end

  def operation(:act) do
    action =
      Operation.parameter(:action, :path, enum(actions()), "Work Item action", required: true)

    description = """
    Commit takes understanding. Push back takes reasons.
    Return takes result and optional attachments.
    Amend takes reply and can change title, request, and acceptance.
    Reject takes reason. Cancel and retry take an optional reason.
    Change budget takes a signed delta_nano. Change profile takes profile.
    Accept takes an empty object. Note takes text.
    """

    schema = %Schema{type: :object, anyOf: actions() |> Enum.map(&action_body/1) |> Enum.uniq()}
    body = request_body(schema, description)
    response = data_schema(%Schema{oneOf: [ref("Item"), ref("PushBackItem")]})
    build(:act, path_parameters([:id]) ++ [action], response, 200, body)
  end

  def operation(:report_actual) do
    fields = %{reason: nullable(text(2_000)), crashes: counter(0), run: counter(0)}

    waiting =
      Map.merge(fields, %{value: enum(["waiting"]), waiting_for: required_text(200)})

    other = Map.put(fields, :value, enum(actual_value().enum -- ~w(waiting image_incompatible)))

    image_incompatible =
      object(%{
        value: enum(["image_incompatible"]),
        run: counter(1),
        reason: %{
          required_text(2_000)
          | pattern: "\\S",
            description:
              "Nonblank human-readable rejection reason. Matara trims leading and trailing whitespace."
        }
      })

    schema = %Schema{
      type: :object,
      oneOf: [
        object(waiting, [:value, :waiting_for]),
        object(other, [:value]),
        image_incompatible
      ]
    }

    write(:report_actual, "Runner", [:id], schema,
      description:
        "Runtime only. An image rejection below the stored Actual or Wanted generation conflicts. " <>
          "A new rejection requires Wanted running and immediately holds the Work Item."
    )
  end

  def operation(:report_session) do
    reason = nullable(text(2_000))
    retry = counter(1)
    retries = %{counter(1) | description: "Must be at least retry."}

    schema = %Schema{
      type: :object,
      oneOf: [
        session_body("working", %{turn: counter(1)}),
        session_body("idle", %{reason: reason}),
        session_body(
          "waiting",
          %{
            waiting_for: %{required_text(200) | not: enum(["approval"])},
            until: timestamp(),
            reason: reason,
            turn: counter(1)
          },
          [:waiting_for]
        ),
        session_body(
          "waiting",
          %{waiting_for: enum(["approval"]), turn: counter(1), runner_session_id: id()},
          [:waiting_for, :turn, :runner_session_id]
        ),
        session_body(
          "retrying",
          %{until: timestamp(), retry: retry, retries: retries, reason: reason, turn: counter(1)},
          [:until, :retry, :retries]
        ),
        session_body(
          "gave_up",
          %{
            reason: required_text(2_000),
            turn: counter(1),
            setup_output: %{
              text(2_000)
              | description: "Private output tail for Work Order viewers."
            }
          },
          [:reason]
        )
      ]
    }

    write(:report_session, "Runner", [:id], schema)
  end

  def operation(:list_approval_requests) do
    filter = Operation.parameter(:work_order_id, :query, id(), "Filter by Work Order")

    %{
      page(:list_approval_requests, "ApprovalRequest", [], [filter])
      | description:
          "Person bearer. Lists waiting requests in ascending ID order. " <>
            "An order outside your approval scope has an empty list."
    }
  end

  def operation(:get_approval_request) do
    %{
      read(:get_approval_request, "ApprovalRequest", [:id])
      | description: "Person bearer. Available in any state to the order's approval authority."
    }
  end

  def operation(:answer_approval_request) do
    write(
      :answer_approval_request,
      "ApprovalRequest",
      [:id],
      object(%{action: approval_action()}),
      description:
        "Person bearer. Choose one of the offered actions. Repeated or stale answers conflict."
    )
  end

  def operation(:get_approval_session) do
    params = path_parameters([:item_id]) ++ approval_query([:run])

    response =
      approval_owner()
      |> Map.new(fn {field, schema} -> {field, nullable(schema)} end)
      |> Map.put(:epoch, counter(0))
      |> object()
      |> data_schema()

    %{
      build(:get_approval_session, params, response, 200, nil)
      | description: "Assigned item bearer. Reads the fence for this run."
    }
  end

  def operation(:claim_approval_session) do
    body = approval_owner() |> Map.put(:expected_epoch, counter(0)) |> object() |> request_body()
    response = approval_owner() |> Map.put(:epoch, counter(0)) |> object() |> data_schema()

    %{
      build(:claim_approval_session, path_parameters([:item_id]), response, 200, body)
      | description:
          "Assigned item bearer. Claims ownership at the expected epoch. " <>
            "Retry a lost response with the same body."
    }
  end

  def operation(:release_approval_session) do
    params = path_parameters([:item_id]) ++ approval_query([:run, :runner_session_id])

    %{
      build_operation(:release_approval_session, params, 204, %Response{
        description: "Session released"
      })
      | description: "Owning item bearer. Releases the session and closes its waiting requests."
    }
  end

  def operation(:record_approval_diagnostic) do
    params = path_parameters([:item_id, :request_id])

    body =
      approval_owner()
      |> Map.put(:tool_name, approval_payload().tool_name)
      |> object()
      |> request_body()

    %{
      build_operation(
        :record_approval_diagnostic,
        params,
        204,
        %Response{description: "Diagnostic recorded or identical retry"},
        body,
        %{409 => "The approval session is no longer eligible or the tool name changed on retry"}
      )
      | description:
          "Owning item bearer. Record an untranslatable permission in Work Item history. " <>
            "Use a stable request UUID per callback."
    }
  end

  def operation(:raise_approval_request) do
    actions = %{
      approval_actions()
      | minItems: 2,
        not: array(enum(~w(allow_once allow_for_work_item))),
        description: "Must contain reject and at least one supported allow."
    }

    schema =
      approval_payload()
      |> Map.merge(approval_owner())
      |> Map.put(:request_id, id())
      |> Map.put(:offered_actions, actions)
      |> object()

    operation =
      write(:raise_approval_request, "ApprovalRequest", [:item_id], schema,
        status: 201,
        description:
          "Owning item bearer. Use a stable request ID per callback. " <>
            "An identical retry returns the original record."
      )

    receipt = json_response("Identical retry", data_schema(ref("ApprovalRequest")))
    %{operation | responses: Map.put(operation.responses, 200, receipt)}
  end

  def operation(:get_runner_approval_request) do
    params = path_parameters([:item_id, :id]) ++ approval_query([:run, :runner_session_id])
    response = data_schema(ref("ApprovalRequest"))

    %{
      build(:get_runner_approval_request, params, response, 200, nil)
      | description:
          "Owning item bearer. Authoritative read before delivering a callback decision."
    }
  end

  def operation(:close_approval_request) do
    write(:close_approval_request, "ApprovalRequest", [:item_id, :id], object(approval_owner()),
      description:
        "Owning item bearer. Withdraws a lost callback and preserves any recorded answer."
    )
  end

  def operation(:report_spend) do
    count = %{
      nullable(%Schema{type: :integer})
      | description:
          "Nonnegative counts above the signed 64-bit maximum are clamped. Other invalid counts become null."
    }

    model = %{
      nullable(text())
      | description:
          "Empty values and values containing U+0000 are stored as null. Truncated to 200 characters."
    }

    fields = %{
      amount_nano: integer(0),
      input_tokens: count,
      output_tokens: count,
      cache_read_tokens: count,
      cache_write_tokens: count,
      model: model,
      estimate: nullable(boolean())
    }

    write(:report_spend, "SpendReceipt", [:id], object(fields, [:amount_nano]))
  end

  def operation(:answer_ask),
    do: write(:answer_ask, "Ask", [:id], object(%{answer: required_text(20_000)}))

  # OpenAPI cannot select a body schema based on a separate path parameter.
  def action_body("commit"), do: object(%{understanding: required_text(100_000)})
  def action_body("push_back"), do: object(%{reasons: required_text(100_000)})

  def action_body("return") do
    object(
      %{
        result: required_text(100_000),
        attachments: attachments()
      },
      [:result]
    )
  end

  def action_body("amend") do
    object(
      %{
        reply: required_text(100_000),
        title: required_text(1_000),
        request: required_text(100_000),
        acceptance: text(100_000)
      },
      [:reply]
    )
  end

  def action_body("reject"), do: object(%{reason: required_text(100_000)})

  def action_body(action) when action in ["cancel", "retry"],
    do: object(%{reason: nullable(text(100_000))}, [])

  def action_body("change_budget"), do: object(%{delta_nano: signed_integer()})
  def action_body("change_profile"), do: object(%{profile: key()})
  def action_body("accept"), do: object(%{})

  defp session_body(status, fields, required \\ []) do
    fields = Map.merge(fields, %{status: enum([status]), run: counter(0)})
    object(fields, [:status, :run | required])
  end

  defp approval_owner, do: %{run: counter(0), runner_session_id: id()}

  defp approval_query(fields) do
    Enum.map(fields, fn field ->
      Operation.parameter(
        field,
        :query,
        Map.fetch!(approval_owner(), field),
        Phoenix.Naming.humanize(field),
        required: true
      )
    end)
  end

  defp read(name, resource, path) do
    build(name, path_parameters(path), data_schema(ref(resource)), 200, nil)
  end

  defp page(name, resource, path, filters \\ []) do
    cursor = id()
    response = page_schema(ref(resource), cursor)
    parameters = path_parameters(path) ++ pagination_parameters(cursor) ++ filters
    build(name, parameters, response, 200, nil)
  end

  def page_schema(resource, cursor),
    do: object(%{data: array(resource), next_after: nullable(cursor)})

  def pagination_parameters(cursor) do
    [
      Operation.parameter(:after, :query, cursor, "Exclusive cursor"),
      Operation.parameter(
        :limit,
        :query,
        %Schema{type: :integer, minimum: 1, maximum: 100, default: 50},
        "Page size"
      )
    ]
  end

  defp write(name, resource, path, schema, opts \\ []) do
    body = schema && request_body(schema)
    status = Keyword.get(opts, :status, 200)
    operation = build(name, path_parameters(path), data_schema(ref(resource)), status, body)

    %{
      operation
      | summary: Keyword.get(opts, :summary, operation.summary),
        description: opts[:description]
    }
  end

  def request_body(schema, description \\ "Request attributes", media_type \\ @json),
    do: Operation.request_body(description, media_type, schema, required: true)

  def json_response(description, schema), do: Operation.response(description, @json, schema)

  defp extension_parameter,
    do: path_parameter(:identifier, ref("ExtensionIdentifier"), "Extension identifier")

  defp secret_page(name, resource) do
    parameters = path_parameters([:id]) ++ pagination_parameters(key())
    build(name, parameters, page_schema(ref(resource), key()), 200, nil)
  end

  defp secret_mutation(name, body) do
    parameters = path_parameters([:id]) ++ [path_parameter(:name, key(), "Secret name")]
    build(name, parameters, data_schema(ref("FloorSecret")), 200, body)
  end

  defp path_parameters(path),
    do: Enum.map(path, &path_parameter(&1, resource_id(), "Resource identifier"))

  defp resource_id,
    do: %Schema{
      anyOf: [id(), work_id("wo"), work_id("wi"), work_id("ask")],
      description: "A UUID, or the prefixed id of a Work Order, Work Item or Ask."
    }

  def path_parameter(name, schema, description),
    do: Operation.parameter(name, :path, schema, description, required: true)

  defp build(name, parameters, schema, status, body) do
    description = if status == 201, do: "Created", else: "OK"
    response = json_response(description, schema)
    build_operation(name, parameters, status, response, body)
  end

  def build_operation(name, parameters, status, response, body \\ nil, descriptions \\ %{}) do
    responses = %{
      status => response,
      400 => error("Malformed request"),
      401 =>
        Operation.response(
          Map.get(descriptions, 401, "Missing or invalid bearer credential"),
          @json,
          ref("Error"),
          headers: %{"WWW-Authenticate" => %Header{schema: enum(["Bearer"])}}
        ),
      403 => error(Map.get(descriptions, 403, "Operation forbidden for this principal")),
      404 =>
        error(Map.get(descriptions, 404, "Resource absent or outside this principal's scope")),
      406 => error("Only application/json is available"),
      409 => error(Map.get(descriptions, 409, "Operation conflicts with current state")),
      413 => error("Request body too large"),
      422 => json_response("Invalid request fields", ref("ValidationError"))
    }

    %Operation{
      operationId: Atom.to_string(name),
      summary: Phoenix.Naming.humanize(name),
      parameters: parameters,
      requestBody: body,
      responses: responses
    }
  end

  defp error(description), do: json_response(description, ref("Error"))
end
