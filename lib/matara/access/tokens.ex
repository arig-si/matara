defmodule Matara.Access.Tokens do
  import Ecto.Query
  alias Matara.Repo
  alias Matara.Access.AccessToken
  alias Matara.Input

  def fetch_by_raw(raw) when is_binary(raw) and byte_size(raw) == 43,
    do: found(Repo.get_by(AccessToken, digest: digest(raw)))

  def fetch_by_raw(_raw), do: {:error, :malformed_token}

  def fetch(id) do
    case Input.parse_uuid(id) do
      {:ok, id} -> found(Repo.get(AccessToken, id))
      :error -> {:error, :token_not_found}
    end
  end

  def create(%AccessToken{} = token) do
    raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    token
    |> AccessToken.changeset(%{token: raw, digest: digest(raw)})
    |> Repo.insert()
  end

  def delete(id) do
    case Repo.delete_all(from token in AccessToken, where: token.id == ^id) do
      {1, _} -> :ok
      {0, _} -> {:error, :token_not_found}
    end
  end

  def subscribe(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(id))
  def unsubscribe(id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(id))
  def notify_revoked(id), do: Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), :token_revoked)

  defp found(%AccessToken{} = token), do: {:ok, token}
  defp found(nil), do: {:error, :token_not_found}

  defp topic(id), do: "access-token:#{id}"
  defp digest(raw), do: :crypto.hash(:sha256, raw)
end
