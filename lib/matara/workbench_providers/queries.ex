defmodule Matara.WorkbenchProviders.Queries do
  @moduledoc false
  import Ecto.Query

  alias Matara.Repo
  alias Matara.WorkbenchProviders.FloorGrant
  alias Matara.WorkbenchProviders.WorkbenchProvider

  def list_providers do
    providers =
      Repo.all(from provider in WorkbenchProvider, order_by: provider.name, preload: [:grants])

    for provider <- providers do
      %{id: provider.id, name: provider.name, floor_ids: Enum.map(provider.grants, & &1.floor_id)}
    end
  end

  def credential_id(name, digest) do
    query =
      from provider in WorkbenchProvider,
        where: provider.name == ^name and provider.key_digest == ^digest,
        select: provider.credential_id

    Repo.one(query, log: false, telemetry_event: nil)
  end

  def floor_grant(provider_id, floor_id) do
    from grant in FloorGrant,
      where: grant.provider_id == ^provider_id and grant.floor_id == ^floor_id
  end

  def granted?(credential_id, floor_id) do
    Repo.exists?(
      from provider in WorkbenchProvider,
        join: grant in assoc(provider, :grants),
        where: provider.credential_id == ^credential_id and grant.floor_id == ^floor_id
    )
  end
end
