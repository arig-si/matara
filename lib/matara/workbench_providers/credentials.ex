defmodule Matara.WorkbenchProviders.Credentials do
  @moduledoc false
  import Ecto.Query

  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Tokens
  alias Matara.Repo
  alias Matara.WorkbenchProviders.FloorGrant
  alias Matara.WorkbenchProviders.WorkbenchProvider

  def issue(provider), do: Tokens.create(%AccessToken{principal: principal(provider)})

  def authenticate(name, raw) do
    with {:ok,
          %AccessToken{id: token_id, principal: %Principal{kind: "workbench_provider", id: id}}} <-
           Tokens.fetch_by_raw(raw),
         %WorkbenchProvider{name: ^name} <- Repo.get(WorkbenchProvider, id) do
      {:ok, token_id}
    else
      _ -> :error
    end
  end

  def floor_access?(token_id, floor_id) do
    case Tokens.fetch(token_id) do
      {:ok, %AccessToken{principal: %Principal{kind: "workbench_provider", id: id}}} ->
        Repo.exists?(
          from floor_grant in FloorGrant,
            where: floor_grant.workbench_provider_id == ^id and floor_grant.floor_id == ^floor_id
        )

      _ ->
        false
    end
  end

  def rotate(provider), do: revoke_tokens_and(provider, &issue/1)
  def revoke_and_delete(provider), do: revoke_tokens_and(provider, &Repo.delete/1)

  defp revoke_tokens_and(provider, operation) do
    notify? = not Repo.in_transaction?()

    with {:ok, {result, revoked_ids}} <-
           Repo.transact(fn -> change_credentials(provider, operation) end) do
      if notify?, do: Enum.each(revoked_ids, &Tokens.notify_revoked/1)
      {:ok, result}
    end
  end

  defp change_credentials(provider, operation) do
    query = from workbench_provider in WorkbenchProvider, lock: "FOR UPDATE"

    with {:ok, current} <- Repo.fetch(query, provider.id),
         revoked_ids = Tokens.delete_for(principal(current)),
         {:ok, result} <- operation.(current) do
      {:ok, {result, revoked_ids}}
    end
  end

  defp principal(%WorkbenchProvider{id: id}), do: %Principal{kind: "workbench_provider", id: id}
end
