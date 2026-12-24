defmodule MataraWeb.Rest.Schemas do
  @moduledoc false
  alias Matara.OpenApi
  alias Matara.OpenApiSchema.ApprovalHistoryEntryResponse
  alias Matara.OpenApiSchema.ApprovalRequestResponse
  alias Matara.OpenApiSchema.AskResponse
  alias Matara.OpenApiSchema.BlockerResponse
  alias Matara.OpenApiSchema.ChildWorkItemResponse
  alias Matara.OpenApiSchema.CreatedUserResponse
  alias Matara.OpenApiSchema.CurrentRunResponse
  alias Matara.OpenApiSchema.ExtensionReferenceStatusResponse
  alias Matara.OpenApiSchema.ExtensionRegistrationResponse
  alias Matara.OpenApiSchema.ExtensionResponse
  alias Matara.OpenApiSchema.ExtensionStorageEntryResponse
  alias Matara.OpenApiSchema.FloorResponse
  alias Matara.OpenApiSchema.FloorSecretResponse
  alias Matara.OpenApiSchema.HandoffDestinationResponse
  alias Matara.OpenApiSchema.IssuedTokenResponse
  alias Matara.OpenApiSchema.IssuedWorkbenchProviderTokenResponse
  alias Matara.OpenApiSchema.ProfileResponse
  alias Matara.OpenApiSchema.RevisionResponse
  alias Matara.OpenApiSchema.RunnerApprovalRequestResponse
  alias Matara.OpenApiSchema.RunResponse
  alias Matara.OpenApiSchema.RuntimeStationResponse
  alias Matara.OpenApiSchema.SecretReferenceStatusResponse
  alias Matara.OpenApiSchema.StationGroupResponse
  alias Matara.OpenApiSchema.StationResponse
  alias Matara.OpenApiSchema.StationSetupResponse
  alias Matara.OpenApiSchema.TokenResponse
  alias Matara.OpenApiSchema.UserResponse
  alias Matara.OpenApiSchema.WorkbenchProviderResponse
  alias Matara.OpenApiSchema.WorkbenchProviderTokenResponse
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
    CreatedUserResponse,
    CurrentRunResponse,
    ExtensionReferenceStatusResponse,
    ExtensionRegistrationResponse,
    ExtensionResponse,
    ExtensionStorageEntryResponse,
    FloorResponse,
    FloorSecretResponse,
    HandoffDestinationResponse,
    IssuedTokenResponse,
    IssuedWorkbenchProviderTokenResponse,
    ProfileResponse,
    RevisionResponse,
    RunResponse,
    RunnerApprovalRequestResponse,
    RuntimeStationResponse,
    SecretReferenceStatusResponse,
    StationGroupResponse,
    StationResponse,
    StationSetupResponse,
    TokenResponse,
    UserResponse,
    WorkItemAttachmentResponse,
    WorkItemDetailResponse,
    WorkItemListEntryResponse,
    WorkItemResponse,
    WorkOrderHistoryEntryResponse,
    WorkOrderResponse,
    WorkbenchProviderResponse,
    WorkbenchProviderTokenResponse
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
    %{
      "ExtensionIdentifier" => ExtensionResponse.schema().properties.identifier,
      "SetFloorSecret" =>
        object(%{
          value: %{
            text(8192)
            | minLength: 1,
              writeOnly: true,
              description: "Complete ASCII HTTP header value, at most 8192 bytes."
          }
        }),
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
  def floor_id, do: work_id("flr")
  def revision_id, do: work_id("rev")
  def work_order_id, do: work_id("wo")
  def work_item_id, do: work_id("wi")
  def workbench_provider_id, do: work_id("wprv")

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

  def group_fields, do: Map.drop(StationGroupResponse.schema().properties, [:id, :revision_id])

  def station_input do
    properties = StationResponse.schema().properties
    mcp_server = properties.mcp_servers.items
    profile = ProfileResponse.schema().properties

    properties
    |> Map.drop([:id, :revision_id])
    |> Map.put(:mcp_servers, array(%{mcp_server | required: [:name, :url]}))
    |> Map.put(:profiles, array(object(profile, [:harness, :model, :name, :when])))
    |> Map.put(:worker, writable(properties.worker))
  end

  defp writable(%Schema{} = schema) do
    %{
      schema
      | readOnly: nil,
        example: nil,
        properties:
          schema.properties && Map.new(schema.properties, fn {k, v} -> {k, writable(v)} end)
    }
  end

  defp writable(other), do: other
end
