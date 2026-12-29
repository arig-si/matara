defmodule ACP2.Client do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.FieldNames
  alias ACP2.PendingRequest
  alias JSONRPC.Request

  @methods %{
    initialize: "initialize",
    new_session: "session/new",
    resume_session: "session/resume",
    set_config_option: "session/set_config_option",
    prompt: "session/prompt"
  }

  @primary_key false
  embedded_schema do
    field :phase, Ecto.Enum,
      values: [:initializing, :initialized, :opening_session, :session_open],
      default: :initializing

    field :next_request_id, :integer, default: 1
    field :session_id, :string

    field :state, ACP2.OpenEnum,
      values: [:running, :idle, :requires_action, :unknown],
      default: :idle

    field :mcp_server_ids, {:array, :string}, default: []

    embeds_one :background, ACP2.Background
    embeds_one :capabilities, ACP2.Capabilities
    embeds_many :config_options, ACP2.ConfigOption
    embeds_many :pending_requests, PendingRequest
    embeds_many :mcp_requests, ACP2.McpRequest
    embeds_many :permission_requests, ACP2.PermissionRequest
  end

  def request(%__MODULE__{next_request_id: id} = client, method, params, config_id \\ nil) do
    pending = %PendingRequest{id: id, method: method, config_id: config_id}

    client = %{
      client
      | next_request_id: id + 1,
        pending_requests: [pending | client.pending_requests]
    }

    {client, %Request{id: id, method: @methods[method], params: FieldNames.to_acp(params)}}
  end

  def take(%__MODULE__{} = client, list, id) do
    requests = Map.fetch!(client, list)

    case Enum.find(requests, &(&1.id === id)) do
      nil -> :error
      request -> {:ok, request, Map.put(client, list, List.delete(requests, request))}
    end
  end
end
