defmodule Matara.Extensions do
  @moduledoc "Installation Extension registration."

  @behaviour Bodyguard.Policy

  import Ecto.Query
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Encryption
  alias Matara.Extensions.Extension
  alias Matara.Page
  alias Matara.Repo

  defdelegate authorize(action, scope, params), to: Matara.Extensions.Policy

  @topic "extensions"
  @salt "extension-key:v1"
  @metadata [:identifier, :address, :registered_at]
  @private_query [log: false, telemetry_event: nil]

  defdelegate identifier?(value), to: Extension
  defdelegate identifier_pattern, to: Extension

  def encrypted_keys, do: Repo.all(from e in Extension, select: {e, @salt})

  def replace_key_ciphertext(%Extension{} = extension, ciphertext) do
    extension |> Ecto.Changeset.change(ciphertext: ciphertext) |> Repo.update!()
  end

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, @topic)

  def list(scope, page) do
    with :ok <- Bodyguard.permit(__MODULE__, :list, scope) do
      Page.paginate(
        from(extension in Extension, select: map(extension, ^@metadata)),
        :identifier,
        page,
        &Function.identity/1,
        Extension.identifier_regex()
      )
    end
  end

  def register(scope, identifier, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :register, scope) do
      key = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

      changeset =
        %Extension{}
        |> Extension.changeset(Map.put(attrs, "identifier", identifier))
        |> Ecto.Changeset.change(
          ciphertext: Encryption.encrypt(key, @salt),
          registered_at: DateTime.utc_now(:microsecond)
        )

      options = [
        conflict_target: :identifier,
        on_conflict: {:replace, [:address, :ciphertext, :registered_at]}
      ]

      with {:ok, saved} <- Repo.insert(changeset, options ++ @private_query) do
        notify({:ok, saved |> Map.take(@metadata) |> Map.put(:key, key)})
      end
    end
  end

  def get_extension!(scope, identifier),
    do: Extension |> readable_by(scope) |> Repo.get!(identifier)

  defp readable_by(queryable, scope) when is_owner(scope), do: queryable
  defp readable_by(queryable, _scope), do: where(queryable, false)

  def delete_extension(scope, %Extension{} = extension) do
    with :ok <- Bodyguard.permit(__MODULE__, :delete_extension, scope, extension),
         {:ok, deleted} <- Repo.delete(extension) do
      notify({:ok, deleted})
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
        case Encryption.decrypt(ciphertext, @salt) do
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

  defp notify({:ok, _} = result) do
    Phoenix.PubSub.broadcast(Matara.PubSub, @topic, :extensions_changed)
    result
  end
end
