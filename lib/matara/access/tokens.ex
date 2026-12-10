defmodule Matara.Access.Tokens do
  import Ecto.Query
  alias Matara.Repo
  alias Matara.Access.AccessToken

  def fetch_by_raw(raw) when is_binary(raw) and byte_size(raw) == 43 do
    case Repo.get_by(AccessToken, digest: digest(raw)) do
      %AccessToken{} = token -> {:ok, token}
      nil -> {:error, :token_not_found}
    end
  end

  def fetch_by_raw(_raw), do: {:error, :malformed_token}

  def fetch(id) do
    case Repo.fetch(AccessToken, id) do
      {:error, :not_found} -> {:error, :token_not_found}
      result -> result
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

  defp topic(id), do: "access-token:#{id}"
  defp digest(raw), do: :crypto.hash(:sha256, raw)
end
