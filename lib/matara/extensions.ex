defmodule Matara.Extensions do
  @moduledoc "Installation Extension registration, and the connections Matara keeps with the registered Extensions."

  @behaviour Bodyguard.Policy

  alias Matara.Extensions.Client
  alias Matara.Extensions.Connections
  alias Matara.Extensions.Connections.Manager
  alias Matara.Extensions.Extension
  alias Matara.Extensions.Health
  alias Matara.Extensions.Registrations
  alias Matara.Extensions.Storage
  alias Matara.Extensions.Timers

  def connection_manager, do: Manager
  defdelegate child_spec(options), to: Connections.Supervisor
  defdelegate authorize(action, scope, params), to: Matara.Extensions.Policy

  defdelegate identifier?(value), to: Extension

  defdelegate parse_ui_fragment(fragment, identifier),
    to: Matara.Extensions.UiFragment,
    as: :parse

  defdelegate encrypted_keys, to: Registrations
  defdelegate replace_key_ciphertext(extension, ciphertext), to: Registrations
  defdelegate list(scope, page), to: Registrations
  defdelegate list_titles(scope), to: Registrations
  defdelegate register(scope, identifier, attrs), to: Registrations
  defdelegate get_extension!(scope, identifier), to: Registrations
  defdelegate set_enabled(scope, extension, attrs), to: Registrations
  defdelegate delete_extension(scope, extension), to: Registrations
  defdelegate enabled_by_identifier(identifiers), to: Registrations
  defdelegate subscribe_to_registrations, to: Registrations

  def route_target(scope, identifier, connection_manager \\ Manager) do
    with :ok <- Bodyguard.permit(__MODULE__, :use_routes, scope),
         {:ok, target} <- Registrations.route_target(identifier),
         {:ok, _connection} <- Connections.connection(connection_manager, identifier),
         do: {:ok, target}
  end

  defdelegate encrypted_storage_values, to: Storage, as: :encrypted_values
  defdelegate replace_storage_ciphertext(entry, ciphertext), to: Storage, as: :replace_ciphertext

  def list_storage(scope, identifier) do
    with :ok <- Bodyguard.permit(__MODULE__, :list_storage, scope) do
      extension = get_extension!(scope, identifier)
      {:ok, Storage.entries(extension.identifier)}
    end
  end

  defdelegate set_storage_entry(identifier, params), to: Storage, as: :set
  defdelegate get_storage_entry(identifier, params), to: Storage, as: :get
  defdelegate delete_storage_entry(identifier, params), to: Storage, as: :delete
  defdelegate list_storage_keys(identifier, prefix), to: Storage, as: :list

  defdelegate create_timer(identifier, params), to: Timers, as: :create
  defdelegate cancel_timer(identifier, timer_id), to: Timers, as: :cancel

  defdelegate unavailable?(faults, identifier), to: Health
  defdelegate public_route?(identifier, path, connection_manager \\ Manager), to: Connections
  defdelegate subscribe_to_faults(connection_manager \\ Manager), to: Connections
  defdelegate subscribe_to_statuses(connection_manager \\ Manager), to: Connections
  defdelegate statuses(connection_manager \\ Manager), to: Connections
  defdelegate healthy?(connection_manager \\ Manager), to: Connections
  defdelegate faults(connection_manager \\ Manager), to: Connections
  defdelegate connected(connection_manager \\ Manager), to: Connections
  defdelegate media_model_extensions(connection_manager \\ Manager), to: Connections
  defdelegate web_provider_extensions(connection_manager \\ Manager), to: Connections
  defdelegate decision_provider_extensions(connection_manager \\ Manager), to: Connections
  defdelegate tool_extensions(connection_manager \\ Manager), to: Connections
  defdelegate healthy_connected(connection_manager \\ Manager), to: Connections

  defdelegate list_web_providers(identifier), to: Client.Web
  defdelegate search_web(provider, query, limit), to: Client.Web
  defdelegate fetch_web_page(provider, workbench_id, url), to: Client.Web
  defdelegate list_decision_providers(identifier), to: Client.Decisions
  defdelegate decide(provider, workbench_id, request), to: Client.Decisions
  defdelegate list_tools(extension), to: Client.Tools
  defdelegate call_tool(workbench_id, tool, arguments), to: Client.Tools
  defdelegate list_media_models(identifier, handle, cursor, params), to: Client.Media
  defdelegate get_media_model(identifier, name), to: Client.Media
  defdelegate generate_media(identifier, workbench_id, name, input, folder), to: Client.Media
  defdelegate prepares_workbench?(announcement), to: Client.Workbench
  defdelegate prepare_workbench(identifier, context, connection_manager), to: Client.Workbench
  defdelegate workbench_destroyed(workbench_id, connection_manager), to: Client.Workbench

  defdelegate get_inference(identifier, work_item_id, model, timeout, connection_manager),
    to: Client.Inference
end
