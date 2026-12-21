defmodule MataraWeb.Rest.Schemas do
  @moduledoc false
  alias Matara.Extensions
  alias Matara.OpenApi
  alias Matara.OpenApiSchema.ApprovalHistoryEntryResponse
  alias Matara.OpenApiSchema.ApprovalRequestResponse
  alias Matara.OpenApiSchema.AskResponse
  alias Matara.OpenApiSchema.BlockerResponse
  alias Matara.OpenApiSchema.ChildWorkItemResponse
  alias Matara.OpenApiSchema.CurrentRunResponse
  alias Matara.OpenApiSchema.FloorResponse
  alias Matara.OpenApiSchema.FloorSecretResponse
  alias Matara.OpenApiSchema.ProfileResponse
  alias Matara.OpenApiSchema.RevisionResponse
  alias Matara.OpenApiSchema.RunnerApprovalRequestResponse
  alias Matara.OpenApiSchema.SecretReferenceStatusResponse
  alias Matara.OpenApiSchema.StationGroupResponse
  alias Matara.OpenApiSchema.StationResponse
  alias Matara.OpenApiSchema.StationSetupResponse
  alias Matara.OpenApiSchema.WorkItemAttachmentResponse
  alias Matara.OpenApiSchema.WorkItemDetailResponse
  alias Matara.OpenApiSchema.WorkItemListEntryResponse
  alias Matara.OpenApiSchema.WorkItemResponse
  alias Matara.OpenApiSchema.WorkOrderHistoryEntryResponse
  alias Matara.OpenApiSchema.WorkOrderResponse
  alias OpenApiSpex.Reference
  alias OpenApiSpex.Schema

  @domain [
    ApprovalHistoryEntryResponse,
    ApprovalRequestResponse,
    AskResponse,
    BlockerResponse,
    ChildWorkItemResponse,
    CurrentRunResponse,
    FloorResponse,
    FloorSecretResponse,
    ProfileResponse,
    RevisionResponse,
    RunnerApprovalRequestResponse,
    SecretReferenceStatusResponse,
    StationGroupResponse,
    StationResponse,
    StationSetupResponse,
    WorkItemAttachmentResponse,
    WorkItemDetailResponse,
    WorkItemListEntryResponse,
    WorkItemResponse,
    WorkOrderHistoryEntryResponse,
    WorkOrderResponse
  ]

  def components do
    names = Map.new(@domain, &{&1, name(&1)})
    domain = Map.new(@domain, &{name(&1), %{&1.schema() | additionalProperties: false}})

    defined()
    |> Map.merge(domain)
    |> Map.new(fn {name, schema} -> {name, refs(schema, names)} end)
  end

  defp name(response), do: String.replace_suffix(response.schema().title, "Response", "")

  defp refs(%Schema{} = schema, names), do: struct(Schema, refs(Map.from_struct(schema), names))

  defp refs(%_{} = struct, _names), do: struct

  defp refs(map, names) when is_map(map),
    do: Map.new(map, fn {key, value} -> {key, refs(value, names)} end)

  defp refs(list, names) when is_list(list), do: Enum.map(list, &refs(&1, names))

  defp refs(module, names) when is_map_key(names, module),
    do: %Reference{"$ref": "#/components/schemas/" <> Map.fetch!(names, module)}

  defp refs(value, _names), do: value

  defp defined do
    item = WorkItemResponse.schema().properties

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
      "RunnerWorkItem" => runner_work_item(item),
      "Error" => object(%{errors: object(%{detail: text()})}),
      "ValidationError" =>
        object(%{
          errors: %Schema{type: :object, additionalProperties: array(text()), minProperties: 1}
        })
    }
  end

  def ref(name), do: %Reference{"$ref": "#/components/schemas/" <> name}

  defdelegate array(items), to: OpenApi
  defdelegate boolean, to: OpenApi
  defdelegate counter(minimum), to: OpenApi
  defdelegate enum(values), to: OpenApi
  defdelegate id, to: OpenApi, as: :uuid
  defdelegate integer(minimum), to: OpenApi
  defdelegate key, to: OpenApi
  defdelegate nullable(schema), to: OpenApi
  defdelegate object(properties, required \\ nil), to: OpenApi
  defdelegate required_text(max), to: OpenApi
  defdelegate text, to: OpenApi
  defdelegate text(max), to: OpenApi
  defdelegate timestamp, to: OpenApi
  defdelegate work_id(prefix), to: OpenApi, as: :id

  def data_schema(resource), do: object(%{data: resource})
  def work_order_id, do: work_id("wo")
  def work_item_id, do: work_id("wi")

  defp desired_state_value, do: enum(~w(running idle stopped))

  defp desired_state_reason,
    do:
      enum(
        ~w(customer budget held_gave_up held_crashes held_not_responding held_image_incompatible)
      )

  def signed_integer, do: integer(-9_223_372_036_854_775_808)

  def order_owner_fields do
    %{customer_id: nullable(id()), due_on: nullable(%Schema{type: :string, format: :date})}
  end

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
      ~w(work_order_id title acceptance state attempt commitment result budget_nano spent_nano)a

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
      submitted_by: nullable(WorkOrderResponse.schema().properties.submitted_by),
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

  defp run_fields do
    Map.take(CurrentRunResponse.schema().properties, [
      :heard,
      :parked_since,
      :not_responding,
      :silences,
      :state,
      :session
    ])
  end

  def group_fields, do: Map.drop(StationGroupResponse.schema().properties, [:id, :revision_id])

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

  def station_input do
    properties = StationResponse.schema().properties
    mcp_server = properties.mcp_servers.items
    profile = ProfileResponse.schema().properties

    properties
    |> Map.drop([:id, :revision_id])
    |> Map.put(:mcp_servers, array(%{mcp_server | required: [:name, :url]}))
    |> Map.put(:profiles, array(object(profile, [:harness, :model, :name, :when])))
  end

  defp station_fields, do: StationResponse.schema().properties
  defp profile_fields, do: ProfileResponse.schema().properties

  def user_role, do: enum(~w(owner admin member viewer))
  def token_kind, do: enum(~w(user runtime runner workbench_provider))
end
