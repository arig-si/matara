defmodule Matara.Extensions.Protocol.StorageHandler do
  @moduledoc false
  @behaviour Matara.Extensions.RequestHandler

  alias Matara.Extensions.Storage
  alias Matara.ValidationErrors

  @methods ~w(storage/set storage/get storage/delete storage/list)

  def handlers, do: Map.new(@methods, &{&1, __MODULE__})

  @impl true
  def handle_request(identifier, "storage/set", %{} = params),
    do: reply(Storage.set(identifier, params))

  def handle_request(identifier, "storage/get", %{} = params),
    do: reply(Storage.get(identifier, params))

  def handle_request(identifier, "storage/delete", %{} = params),
    do: reply(Storage.delete(identifier, params))

  def handle_request(identifier, "storage/list", %{} = params),
    do: reply(Storage.list(identifier, Map.get(params, "prefix", "")))

  def handle_request(_identifier, _method, _params), do: {:error, -32_602, "Invalid params"}

  defp reply(:ok), do: {:ok, %{}}
  defp reply(:not_found), do: {:ok, nil}
  defp reply({:ok, value, secret}), do: {:ok, %{value: value, secret: secret}}
  defp reply({:ok, entries}), do: {:ok, %{entries: entries}}

  defp reply({:error, %Ecto.Changeset{} = changeset}) do
    {:error, -32_602, "Invalid params", %{errors: ValidationErrors.traverse_errors(changeset)}}
  end
end
