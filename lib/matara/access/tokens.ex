defmodule Matara.Access.Tokens do
  @moduledoc false
  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query
  import Matara.Access.Scope, only: [is_admin: 1]

  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Repo

  def access_tokens(scope),
    do: from(token in readable_by(AccessToken, scope), where: is_nil(token.revoked_at))

  def revoked_access_tokens(scope),
    do: from(token in readable_by(AccessToken, scope), where: not is_nil(token.revoked_at))

  defp readable_by(queryable, %Scope{kind: :system}), do: queryable
  defp readable_by(queryable, scope) when is_admin(scope), do: queryable

  defp readable_by(queryable, %Scope{kind: :user, subject_id: id}),
    do: where(queryable, principal: ^%Principal{kind: "user", id: id})

  defp readable_by(queryable, _scope), do: where(queryable, false)

  def valid_token?(%AccessToken{revoked_at: %DateTime{}}), do: false
  def valid_token?(%AccessToken{expires_at: nil}), do: true

  def valid_token?(%AccessToken{expires_at: expires_at}),
    do: DateTime.before?(DateTime.utc_now(), expires_at)

  def fetch_by_raw(raw) do
    case Repo.get_by(access_tokens(Scope.system()), digest: digest(raw)) do
      %AccessToken{} = token -> {:ok, token}
      nil -> {:error, :not_found}
    end
  end

  def fetch(scope, id) do
    with {:ok, token} <- Repo.fetch(access_tokens(scope), id),
         do: {:ok, AccessToken.derive(token)}
  end

  def list_for(scope, principal) do
    Repo.all(
      from token in access_tokens(scope), where: token.principal == ^principal, order_by: token.id
    )
  end

  def create_token(attrs) do
    raw = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    %AccessToken{}
    |> AccessToken.changeset(attrs)
    |> change(token: raw, digest: digest(raw))
    |> Repo.insert()
  end

  def revoke_token(%AccessToken{id: id}) do
    case revoke_all(from token in access_tokens(Scope.system()), where: token.id == ^id) do
      [_id] -> :ok
      [] -> {:error, :not_found}
    end
  end

  def revoke_for(principal) do
    revoke_all(from token in access_tokens(Scope.system()), where: token.principal == ^principal)
  end

  defp revoke_all(tokens) do
    now = DateTime.utc_now()

    {_count, ids} =
      Repo.update_all(select(tokens, [token], token.id), set: [revoked_at: now, updated_at: now])

    ids
  end

  def subscribe(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(id))
  def unsubscribe(id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(id))
  def notify_revoked(id), do: Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), :token_revoked)

  defp topic(id), do: "access-token:#{id}"
  defp digest(raw), do: :crypto.hash(:sha256, raw)
end
