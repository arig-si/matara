defmodule Matara.Access.Tokens do
  import Ecto.Query
  alias Matara.Repo
  alias Matara.Access.AccessToken
  alias Matara.Input

  def get_by_raw(raw) when is_binary(raw) and byte_size(raw) == 43,
    do: Repo.get_by(AccessToken, digest: digest(raw))

  def get_by_raw(_raw), do: nil

  def get(id) do
    case Input.parse_uuid(id) do
      {:ok, id} -> Repo.get(AccessToken, id)
      :error -> nil
    end
  end

  def insert(kind, id) do
    raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    with {:ok, token} <-
           Repo.insert(%AccessToken{principal: principal(kind, id), digest: digest(raw)}) do
      {:ok, %{id: token.id, token: raw}}
    end
  end

  def principal(kind, id), do: "#{kind}:#{id}"

  def split(%AccessToken{principal: principal}) do
    [kind, id] = String.split(principal, ":", parts: 2)
    {kind, id}
  end

  def delete(id) do
    query =
      from token in AccessToken,
        where: token.id == ^id,
        select: struct(token, [:id, :principal])

    case Repo.delete_all(query) do
      {1, [token]} -> {:ok, token}
      {0, _} -> {:error, :not_found}
    end
  end

  def subscribe(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(id))
  def unsubscribe(id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(id))
  def notify_revoked(id), do: Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), :token_revoked)

  defp topic(id), do: "access-token:#{id}"
  defp digest(raw), do: :crypto.hash(:sha256, raw)
end
