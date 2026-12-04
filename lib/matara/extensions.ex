defmodule Matara.Extensions do
  @moduledoc "Installation Extension registration."

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Access.Scope
  alias Matara.Extensions.Extension
  alias Matara.Floors.Secrets
  alias Matara.Work.{Input, Page}

  @topic "extensions"
  @salt "extension-key:v1"
  @metadata [:identifier, :address, :registered_at]
  @private_query [log: false, telemetry_event: nil]

  @doc false
  def salt, do: @salt

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, @topic)

  def list(scope, page) do
    with :ok <- require_owner(scope) do
      from(extension in Extension, select: map(extension, ^@metadata))
      |> Page.list(:identifier, page, &Function.identity/1, Extension.identifier_regex())
    end
  end

  def register(scope, identifier, attrs) do
    with :ok <- require_owner(scope),
         :ok <- validate_identifier(identifier),
         address = attrs["address"],
         :ok <- validate_address(address) do
      key = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

      row = %Extension{
        identifier: identifier,
        address: address,
        ciphertext: Secrets.encrypt(key, @salt),
        registered_at: DateTime.utc_now(:microsecond)
      }

      options = [
        conflict_target: :identifier,
        on_conflict: {:replace, [:address, :ciphertext, :registered_at]}
      ]

      with {:ok, saved} <- Repo.insert(row, options ++ @private_query) do
        notify({:ok, saved |> Map.take(@metadata) |> Map.put(:key, key)})
      end
    end
  end

  def delete(scope, identifier) do
    with :ok <- require_owner(scope),
         :ok <- validate_identifier(identifier) do
      query =
        from extension in Extension,
          where: extension.identifier == ^identifier,
          select: map(extension, ^@metadata)

      case Repo.delete_all(query) do
        {1, [metadata]} -> notify({:ok, metadata})
        {0, []} -> {:error, :not_found}
      end
    end
  end

  @doc false
  def resolve(identifier) do
    query =
      from extension in Extension,
        where: extension.identifier == ^identifier,
        select: {extension.address, extension.ciphertext}

    case Repo.one(query, @private_query) do
      nil ->
        {:error, :unregistered_extension}

      {address, ciphertext} ->
        case Secrets.decrypt(ciphertext, @salt) do
          {:ok, key} -> resolve_key(address, key)
          :error -> {:error, :extension_unavailable}
        end
    end
  end

  defp resolve_key(address, key) do
    case Base.url_decode64(key, padding: false) do
      {:ok, <<_::256>>} when byte_size(key) == 43 -> {:ok, %{address: address, key: key}}
      _ -> {:error, :extension_unavailable}
    end
  end

  defp require_owner(%Scope{kind: :person, role: :owner}), do: :ok
  defp require_owner(_scope), do: {:error, :forbidden}

  defp validate_identifier(identifier),
    do:
      if(Extension.identifier?(identifier),
        do: :ok,
        else: Input.invalid(:identifier, "is invalid")
      )

  defp validate_address(address) do
    if Extension.address?(address) do
      :ok
    else
      Input.invalid(
        :address,
        "must be an absolute HTTP(S) URL without credentials, a query, or a fragment"
      )
    end
  end

  defp notify({:ok, _} = result) do
    unless Repo.in_transaction?(),
      do: Phoenix.PubSub.broadcast(Matara.PubSub, @topic, :extensions_changed)

    result
  end
end
