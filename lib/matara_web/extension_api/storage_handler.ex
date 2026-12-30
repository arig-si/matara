defmodule MataraWeb.ExtensionAPI.StorageHandler do
  @moduledoc false
  @behaviour MataraWeb.ExtensionAPI.RequestHandler

  alias Matara.Extensions
  alias MataraWeb.ExtensionAPI.Errors

  @impl true
  def methods, do: ~w(storage/set storage/get storage/delete storage/list)

  @impl true
  def handle_request(identifier, "storage/set", %{} = params),
    do: reply(Extensions.set_storage_entry(identifier, params))

  def handle_request(identifier, "storage/get", %{} = params),
    do: reply(Extensions.get_storage_entry(identifier, params))

  def handle_request(identifier, "storage/delete", %{} = params),
    do: reply(Extensions.delete_storage_entry(identifier, params))

  def handle_request(identifier, "storage/list", %{} = params),
    do: reply(Extensions.list_storage_keys(identifier, Map.get(params, "prefix", "")))

  def handle_request(_identifier, _method, _params), do: Errors.invalid_params()

  defp reply(:ok), do: {:ok, %{}}
  defp reply(:not_found), do: {:ok, nil}
  defp reply({:ok, value, secret}), do: {:ok, %{value: value, secret: secret}}
  defp reply({:ok, entries}), do: {:ok, %{entries: entries}}

  defp reply({:error, %Ecto.Changeset{} = changeset}) do
    Errors.invalid_params(changeset)
  end
end
