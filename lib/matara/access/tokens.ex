defmodule Matara.Access.Tokens do
  @moduledoc false
  import Ecto.Query

  alias Matara.Access.AccessToken
  alias Matara.Repo

  def fetch_by_raw(raw) when is_binary(raw) and byte_size(raw) == 43 do
    case Repo.get_by(AccessToken, digest: digest(raw)) do
      %AccessToken{} = token -> {:ok, token}
      nil -> {:error, :not_found}
    end
  end

  def fetch_by_raw(_raw), do: {:error, :not_found}

  def fetch(id), do: Repo.fetch(AccessToken, id)

  def create(%AccessToken{} = token) do
    raw = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    token
    |> AccessToken.changeset(%{token: raw, digest: digest(raw)})
    |> Repo.insert()
  end

  def delete(id) do
    case Repo.delete_all(from token in AccessToken, where: token.id == ^id) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  def ids_for(principal) do
    Repo.all(from token in AccessToken, where: token.principal == ^principal, select: token.id)
  end

  def delete_for(principal),
    do: delete_tokens(from token in AccessToken, where: token.principal == ^principal)

  def delete_ids(ids), do: delete_tokens(from token in AccessToken, where: token.id in ^ids)

  defp delete_tokens(query) do
    {_count, deleted} = Repo.delete_all(select(query, [token], token.id))
    deleted
  end

  def subscribe(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(id))
  def unsubscribe(id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(id))
  def notify_revoked(id), do: Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), :token_revoked)

  defp topic(id), do: "access-token:#{id}"
  defp digest(raw), do: :crypto.hash(:sha256, raw)
end
