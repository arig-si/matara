defmodule Matara.Work.UseCases.Repositories do
  import Matara.Work.Item, only: [is_supplier: 2]
  import Matara.Work.Queries.Orders, only: [fetch_visible_order: 2]

  alias Matara.{Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.{Access, Actions, GitStorage, Repository, Queries, Transaction}

  def list_repositories(scope, order_id, page) do
    with {:ok, order} <- fetch_visible_order(scope, order_id) do
      Repository.list(order.id, page)
    end
  end

  def access_repository(scope, order_id, name, service) do
    action = if service == "upload-pack", do: :fetch_repository, else: :push_repository

    with :ok <- authorize(scope, action),
         {:ok, order} <- fetch_visible_order(scope, order_id),
         {:ok, repository} <- Repository.fetch(order.id, name),
         {:ok, %{floor_id: floor_id}} <- Revisions.get_revision(scope, order.revision_id) do
      {:ok, %{repository | floor_id: floor_id}}
    end
  end

  def create_repository(scope, item_id, attrs) do
    with {:ok, item} <- Queries.Items.fetch_visible_item(scope, item_id),
         :ok <- authorize(scope, :create_repository, item),
         :ok <- Access.runner_command_allowed(scope, item),
         :ok <- Actions.require_open_state(item, "create_repository", false),
         {:ok, changeset} <- Repository.prepare(item.order_id, attrs),
         {:ok, order} <- fetch_visible_order(scope, item.order_id),
         {:ok, %{floor_id: floor_id}} <- Revisions.get_revision(scope, order.revision_id) do
      storage = GitStorage.backend()
      repository = %{Ecto.Changeset.apply_changes(changeset) | floor_id: floor_id}

      case storage.create(repository, fn ->
             record_repository(scope, item_id, changeset)
           end) do
        {:error, why} when is_binary(why) ->
          {:error,
           {:rule,
            "Could not create Repository #{Ecto.Changeset.get_field(changeset, :name)}: #{why}"}}

        result ->
          result
      end
    end
  end

  defp record_repository(scope, item_id, changeset) do
    Transaction.item(scope, item_id, "repository_created", fn scope, order, item ->
      with :ok <- authorize(scope, :create_repository, item),
           :ok <- Access.runner_command_allowed(scope, item),
           :ok <- Actions.require_open_state(item, "create_repository", false),
           {:ok, repository} <- Repo.insert(changeset) do
        detail = %{
          repository_id: repository.id,
          name: repository.name,
          deliverable: repository.deliverable
        }

        {:ok, order, Repository.project(repository), [item], detail}
      end
    end)
  end

  defp authorize(%Scope{kind: :runner}, :fetch_repository), do: :ok
  defp authorize(%Scope{kind: :runner}, :push_repository), do: :ok
  defp authorize(%Scope{kind: :person}, :fetch_repository), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, :create_repository, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
