defmodule MataraWeb.Rest.Schemas do
  @moduledoc false
  alias Matara.CrossContext
  alias Matara.Extensions
  alias Matara.OpenApiSchema.FloorResponse
  alias Matara.OpenApiSchema.StationGroupResponse
  alias OpenApiSpex.Reference
  alias OpenApiSpex.Schema

  @actions ~w(amend accept reject cancel change_budget retry)

  def components do
    item = item_fields()
    run = run_fields()

    %{
      "ExtensionIdentifier" => extension_identifier(),
      "ExtensionAddress" => %Schema{
        type: :string,
        format: :uri,
        description:
          "Absolute HTTP(S) URL without credentials, a query or a fragment. " <>
            "An explicit port must be 1–65535. Encode the optional base path and use complete percent escapes."
      },
      "RegisterExtension" => object(%{address: ref("ExtensionAddress")}),
      "Extension" => object(extension_fields()),
      "ExtensionRegistration" =>
        object(
          Map.put(extension_fields(), :key, %Schema{
            type: :string,
            minLength: 43,
            maxLength: 43,
            pattern: "^[A-Za-z0-9_-]{43}$",
            description: "Credential disclosed only in the successful registration response."
          })
        ),
      "ExtensionReferenceStatus" =>
        object(%{identifier: ref("ExtensionIdentifier"), registered: boolean()}),
      "ExtensionPage" => extension_page("Extension"),
      "ExtensionReferencePage" => extension_page("ExtensionReferenceStatus"),
      "FloorSecret" => object(%{name: key(), last_set_at: timestamp()}),
      "SecretReferenceStatus" => object(%{name: key(), set: boolean()}),
      "SetFloorSecret" =>
        object(%{
          value: %{
            text(8192)
            | minLength: 1,
              writeOnly: true,
              description: "Complete ASCII HTTP header value, at most 8192 bytes."
          }
        }),
      "User" => object(%{id: id(), email: text(160), role: user_role()}),
      "CreatedUser" => object(%{id: id(), email: text(160), role: user_role(), password: text()}),
      "Token" =>
        object(
          %{
            id: id(),
            kind: token_kind(),
            subject_id: %{
              nullable(text())
              | description: "User, Work Item or Workbench Provider identifier. Null for Runtime."
            }
          },
          [:id, :kind, :subject_id]
        ),
      "IssuedToken" =>
        object(%{
          id: id(),
          token: %Schema{type: :string, description: "Bearer credential returned only on issue."}
        }),
      "Floor" => %{FloorResponse.schema() | additionalProperties: false},
      "WorkbenchProvider" => object(Map.put(workbench_provider_fields(), :id, id())),
      "WorkbenchProviderToken" => object(workbench_provider_token_fields()),
      "IssuedWorkbenchProviderToken" =>
        object(
          Map.put(workbench_provider_token_fields(), :token, %Schema{
            type: :string,
            description: "Bearer credential returned only on issue."
          })
        ),
      "Run" => run_entry(),
      "Runner" =>
        object(%{
          work_item_id: work_item_id(),
          run: counter(0),
          heard: run.heard,
          parked_since: run.parked_since,
          state: run.state,
          session: run.session,
          blocker:
            nullable_object(%{
              id: work_id("blk"),
              reason: runtime_blocker_reason(),
              detail: nullable(text(2_000)),
              run: counter(0),
              since: timestamp()
            }),
          silences: run.silences
        }),
      "Blocker" => blocker(),
      "Revision" =>
        object(
          Map.merge(revision_fields(), %{
            id: id(),
            floor_id: id(),
            number: integer(1),
            frozen: boolean()
          })
        ),
      "StationGroup" => %{StationGroupResponse.schema() | additionalProperties: false},
      "Station" => station_response(),
      "Profile" => object(profile_fields(), Map.keys(profile_fields()) -- [:harness_settings]),
      "StationSetup" =>
        object(%{
          station_id: id(),
          floor_revision_id: id(),
          load_on_start: array(key()),
          skills: array(object(%{name: key(), sha256: text(64), size: integer(0)}))
        }),
      "RunnerWorkItem" => runner_work_item(item),
      "SpendReceipt" =>
        object(
          Map.merge(item, %{
            filed: boolean(),
            amount_nano: integer(0),
            spend_report_id: nullable(id())
          })
        ),
      "Order" => object(order_fields()),
      "OrderDetail" =>
        order_fields()
        |> Map.merge(Map.take(work_item_input(), [:request, :acceptance]))
        |> Map.put(:approval_waiting, boolean())
        |> object(),
      "Item" => object(item),
      "ItemListEntry" =>
        object(
          Map.merge(item, %{
            created_at: timestamp(),
            state_changed_at: nullable(timestamp()),
            approval_waiting: boolean(),
            setup_output: setup_output()
          }),
          Map.keys(item) ++ [:created_at, :state_changed_at, :approval_waiting]
        ),
      "ChildAllocation" =>
        item
        |> Map.take([:id, :parent_id, :station_id, :title, :state, :budget_nano, :spent_nano])
        |> object(),
      "ItemDetail" => item_detail(item),
      "ApprovalRequest" => approval_request(),
      "Ask" =>
        object(%{
          id: work_id("ask"),
          item_id: work_item_id(),
          asking_station_id: id(),
          asked_to: ask_recipient(),
          text: required_text(20_000),
          wait: boolean(),
          regarding_id: nullable(work_id("ask")),
          state: ask_state(),
          answer: nullable(required_text(20_000)),
          answered_by: nullable(ask_party()),
          answered_at: nullable(timestamp())
        }),
      "Event" =>
        object(%{
          id: integer(1),
          seq: integer(1),
          at: timestamp(),
          kind: enum(CrossContext.history_kinds()),
          actor:
            object(%{
              kind: enum(~w(user station system)),
              id: nullable(id()),
              name: text()
            }),
          work_order_id: work_order_id(),
          work_item_id: work_item_id(),
          target_station_id: nullable(id()),
          from_state: nullable(item_state()),
          to_state: nullable(item_state()),
          attempt: integer(1),
          ask_text: nullable(text(20_000)),
          answer: nullable(text(20_000)),
          reason: nullable(text(20_000)),
          reasons: nullable(text(20_000)),
          reply: nullable(text(20_000)),
          request: nullable(text(20_000)),
          acceptance: nullable(text(20_000)),
          result: nullable(text(20_000)),
          understanding: nullable(text(20_000)),
          detail: %Schema{type: :object, additionalProperties: true}
        }),
      "Error" => object(%{errors: object(%{detail: text()})}),
      "ValidationError" =>
        object(%{
          errors: %Schema{type: :object, additionalProperties: array(text()), minProperties: 1}
        })
    }
  end

  def ref(name), do: %Reference{"$ref": "#/components/schemas/" <> name}

  def object(properties), do: object(properties, Map.keys(properties))

  def object(properties, required) do
    %Schema{
      type: :object,
      properties: properties,
      required: if(required == [], do: nil, else: Enum.sort(required)),
      additionalProperties: false
    }
  end

  def data_schema(resource), do: object(%{data: resource})

  def array(items), do: %Schema{type: :array, items: items}
  def boolean, do: %Schema{type: :boolean}
  def text, do: %Schema{type: :string}
  def text(max), do: %{text() | maxLength: max}
  def id, do: %Schema{type: :string, format: :uuid}

  def work_id(prefix),
    do: %Schema{type: :string, pattern: "^#{prefix}_[0-7][0-9a-hjkmnp-tv-z]{25}$"}

  def work_order_id, do: work_id("wo")
  def work_item_id, do: work_id("wi")

  def integer(minimum),
    do: %Schema{
      type: :integer,
      minimum: minimum,
      format: :int64,
      maximum: 9_223_372_036_854_775_807
    }

  def counter(minimum), do: %Schema{type: :integer, minimum: minimum}

  def nullable(schema), do: %{schema | nullable: true}
  defp nullable_object(properties), do: properties |> object() |> nullable()
  def enum(values), do: %Schema{type: :string, enum: values}

  def actions, do: @actions
  def run_state_value, do: enum(~w(running waiting suspended stopped crashed image_incompatible))
  def timestamp, do: %Schema{type: :string, format: :"date-time"}

  defp desired_state_value, do: enum(~w(running idle stopped))
  defp runtime_blocker_reason, do: enum(~w(gave_up crashes not_responding image_incompatible))

  defp desired_state_reason,
    do:
      enum(
        ~w(customer budget held_gave_up held_crashes held_not_responding held_image_incompatible)
      )

  def blocker do
    object(%{
      id: work_id("blk"),
      item_id: work_item_id(),
      reason: required_text(100),
      detail: nullable(text(20_000)),
      raised_by: text(),
      raised_at: timestamp(),
      cleared_at: nullable(timestamp())
    })
  end

  def ask_state, do: enum(~w(open answered closed))

  def approval_action, do: enum(~w(allow_once reject allow_for_work_item))

  def approval_actions do
    %{array(approval_action()) | minItems: 1, maxItems: 3, uniqueItems: true}
  end

  def approval_payload do
    %{
      tool_name: %{text() | minLength: 1},
      title: %{text() | minLength: 1},
      arguments: %Schema{
        nullable: true,
        description: "Any JSON value. Null indicates unavailable tool input."
      },
      reason: nullable(text()),
      offered_actions: approval_actions()
    }
  end

  defp approval_request do
    object(
      Map.merge(approval_payload(), %{
        id: id(),
        request_id: id(),
        work_item_id: work_item_id(),
        work_order_id: work_order_id(),
        station_id: id(),
        station_name: key(),
        attempt: integer(1),
        run: counter(0),
        state: enum(~w(waiting answered closed)),
        raised_at: timestamp(),
        action: %{nullable(approval_action()) | enum: [nil | approval_action().enum]},
        answered_by_user_id: nullable(id()),
        answered_at: nullable(timestamp()),
        closed_at: nullable(timestamp()),
        close_reason:
          nullable(enum([nil | ~w(order_ended item_ended run_ended session_lost callback_lost)]))
      })
    )
  end

  defp ask_party, do: object(%{kind: enum(~w(station user)), id: id()})

  defp ask_recipient do
    object(Map.put(ask_party().properties, :name, key()), [:kind, :id])
  end

  def required_text(max), do: %{text(max) | minLength: 1}
  def signed_integer, do: integer(-9_223_372_036_854_775_808)

  defp item_state,
    do: enum(~w(in_handoff pushed_back in_work in_review paused accepted cancelled))

  def order_owner_fields do
    %{customer_id: nullable(id()), due_on: nullable(%Schema{type: :string, format: :date})}
  end

  defp order_fields do
    Map.merge(order_owner_fields(), %{
      id: work_order_id(),
      revision_id: id(),
      floor_id: id(),
      root_item_id: work_item_id(),
      title: required_text(1_000),
      created_at: timestamp(),
      submitted_by: order_submitter(),
      state: item_state(),
      blocked: %{boolean() | description: "Whether the root Work Item has an open Blocker."},
      budget_nano: integer(1),
      spent_nano: integer(0)
    })
  end

  defp order_submitter, do: object(%{kind: enum(["user"]), id: id()})

  def work_item_input do
    %{
      title: required_text(1_000),
      request: required_text(100_000),
      acceptance: nullable(text(100_000)),
      profile: nullable(%{text(64) | pattern: "^[a-z][a-z0-9-]*$"}),
      budget_nano: integer(1),
      attachments: attachments()
    }
  end

  def attachments, do: %{array(attachment()) | maxItems: 100}

  defp attachment do
    url = %{
      text()
      | maxLength: 2_048,
        format: :uri,
        description: "An absolute HTTP or HTTPS URL."
    }

    digest = %{text() | minLength: 64, maxLength: 64, pattern: "^[0-9a-f]{64}$"}
    label = required_text(200)
    null_only = %{nullable(text()) | enum: [nil]}

    %Schema{
      type: :object,
      oneOf: [
        object(%{label: label, url: url, file_sha256: null_only}, [:label, :url]),
        object(%{label: label, file_sha256: digest, url: null_only}, [:label, :file_sha256])
      ]
    }
  end

  defp run_entry do
    object(%{
      work_item_id: work_item_id(),
      supplying_station_id: id(),
      station_name: key(),
      desired_state:
        object(%{
          value: desired_state_value(),
          reason: nullable(desired_state_reason()),
          detail: nullable(text(2_000)),
          since: timestamp(),
          run: counter(0)
        }),
      state: run_fields().state,
      image: nullable(text()),
      profile: selected_profile()
    })
  end

  defp selected_profile do
    profile_fields()
    |> Map.take([:name, :harness, :model, :effort, :harness_settings])
    |> object()
    |> nullable()
  end

  defp runner_work_item(item) do
    station = station_fields()
    station_fields = Map.take(station, [:name, :title, :job])
    peer_profile = profile_fields() |> Map.delete(:harness_settings) |> object()

    shared_fields =
      ~w(order_id title acceptance state attempt commitment result budget_nano spent_nano)a

    item
    |> Map.take(shared_fields)
    |> Map.merge(%{
      work_item_id: work_item_id(),
      floor_id: id(),
      floor_name: text(),
      revision_id: id(),
      revision_number: integer(1),
      kind: enum(~w(work_order work_item)),
      customer_id: nullable(id()),
      submitted_by: nullable(order_submitter()),
      customer_station_name: nullable(station.name),
      request: required_text(100_000),
      handoff_rounds: integer(0),
      push_back_round: item.push_back_count,
      pending: integer(0),
      attachments:
        array(
          object(%{
            label: required_text(200),
            url: text(),
            sha256: nullable(text(64)),
            size: nullable(integer(0)),
            media_type: nullable(text())
          })
        ),
      station:
        object(
          Map.merge(station_fields, %{
            id: id(),
            prompt: station.prompt,
            setup: nullable(text()),
            mcp_servers: array(object(%{name: key()}))
          })
        ),
      profile: selected_profile(),
      stations:
        array(
          object(Map.merge(station_fields, %{load: integer(0), profiles: array(peer_profile)}))
        )
    })
    |> object()
  end

  defp item_detail(item) do
    fields = Map.merge(item, %{request: required_text(100_000), approval_waiting: boolean()})

    object(Map.put(fields, :setup_output, setup_output()), Map.keys(fields))
  end

  defp setup_output do
    %{
      nullable(text(2_000))
      | description: "Null unless the Runtime raised a gave_up Blocker."
    }
  end

  defp run_fields do
    %{
      heard: nullable(object(%{at: timestamp(), run: nullable(counter(0))})),
      parked_since: nullable(timestamp()),
      not_responding:
        nullable(object(%{since: timestamp(), run: counter(0), heard_at: nullable(timestamp())})),
      silences: counter(0),
      state:
        nullable(
          object(%{
            value: run_state_value(),
            waiting_for: nullable(required_text(200)),
            reason: nullable(text(2_000)),
            since: timestamp(),
            crashes: counter(0),
            run: counter(0)
          })
        ),
      session:
        nullable(
          object(%{
            status: enum(~w(working idle waiting retrying gave_up)),
            waiting_for: nullable(required_text(200)),
            until: nullable(timestamp()),
            reason: nullable(text(2_000)),
            retry: nullable(counter(1)),
            retries: nullable(counter(1)),
            turn: nullable(counter(1)),
            run: nullable(counter(0)),
            since: timestamp()
          })
        )
    }
  end

  defp item_fields do
    work_item_input()
    |> Map.delete(:request)
    |> Map.merge(%{
      id: work_item_id(),
      order_id: work_order_id(),
      parent_id: nullable(work_item_id()),
      station_id: id(),
      customer_station_id: nullable(id()),
      returned_attempt: nullable(integer(1)),
      returned_attachments: attachments(),
      state: item_state(),
      attempt: integer(1),
      own_spend_nano: integer(0),
      spent_nano: integer(0),
      blockers: %{array(blocker()) | description: "The open Blockers of the Work Item."},
      push_back_count: integer(0),
      commitment: nullable(text(100_000)),
      run: nullable(object(Map.put(run_fields(), :number, counter(0)))),
      result: nullable(text())
    })
  end

  def key, do: %{text(64) | minLength: 1, pattern: "^[a-z][a-z0-9-]*$"}

  defp keys(max), do: %{array(key()) | maxItems: max, uniqueItems: true}

  defp position, do: integer(0)

  defp configuration_object do
    %Schema{type: :object, description: "Opaque JSON object of up to 65,536 bytes."}
  end

  def revision_fields,
    do: %{runtime: configuration_object(), handoff_rounds: integer(0), load_on_start: keys(25)}

  def group_fields do
    %{
      name: key(),
      parent_group_id: nullable(id()),
      root_station_id: nullable(id()),
      position: position()
    }
  end

  def workbench_provider_fields,
    do: %{name: required_text(200), floor_grants: array(object(%{floor_id: id()}))}

  defp workbench_provider_token_fields,
    do: %{id: id(), name: required_text(200), issued_at: timestamp()}

  defp extension_identifier do
    %Schema{type: :string, minLength: 1, maxLength: 253, pattern: Extensions.identifier_pattern()}
  end

  defp extension_fields do
    %{
      identifier: ref("ExtensionIdentifier"),
      address: ref("ExtensionAddress"),
      registered_at: timestamp()
    }
  end

  defp extension_page(resource) do
    object(%{data: array(ref(resource)), next_after: nullable(extension_identifier())})
  end

  defp station_response do
    fields =
      Map.merge(station_fields(), %{
        id: id(),
        revision_id: id(),
        profiles: array(ref("Profile")),
        mcp_servers: array(mcp_server([:name, :url, :headers]))
      })

    object(fields, Map.keys(fields) -- [:prompt])
  end

  def station_fields do
    %{
      group_id: id(),
      name: key(),
      title: nullable(text(200)),
      job: nullable(text(500)),
      prompt: nullable(text(10_000)),
      position: position(),
      skills: keys(100),
      mcp_servers: array(mcp_server([:name, :url])),
      extensions: %Schema{
        type: :object,
        additionalProperties: %Schema{type: :object},
        description:
          "Opaque JSON objects keyed by Extension identifier. Each key must satisfy the " <>
            "ExtensionIdentifier schema. Replaces the whole map on update. " <>
            "Unsupported with any remote-acp Profile except to clear existing data."
      },
      setup: %Schema{
        type: :string,
        nullable: true,
        description:
          "UTF-8 shell script without NUL. An empty string is a no-op script. " <>
            "Null clears the script. Strings are unsupported with any remote-acp Profile. " <>
            "Setup can pass environment values to the harness as NAME=value lines in MATARA_ENV_FILE."
      },
      profiles: array(object(profile_fields(), [:name, :harness, :model, :when]))
    }
  end

  defp mcp_server(required) do
    headers = %Schema{
      type: :object,
      additionalProperties: %Schema{oneOf: [text(), object(%{secret: key()})]}
    }

    object(
      %{
        name: key(),
        url: %Schema{
          type: :string,
          format: :uri,
          description: "Absolute HTTP(S) URL without userinfo or a fragment."
        },
        headers: headers
      },
      required
    )
  end

  defp profile_fields do
    %{
      name: key(),
      harness: required_text(64),
      model: required_text(200),
      when: required_text(500),
      effort: nullable(text(32)),
      cost_hint: nullable(text(200)),
      recommended: boolean(),
      harness_settings: configuration_object()
    }
  end

  def user_role, do: enum(~w(owner admin member viewer))
  def token_kind, do: enum(~w(user runtime runner workbench_provider))
end
