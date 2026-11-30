defmodule Matara.Work.Access do
  @moduledoc false
  import Ecto.Query

  alias Matara.Accounts.Scope
  alias Matara.Work.{Input, Item, Order, Question}
  alias Matara.{Accounts, Repo}

  def refresh(scope), do: Accounts.refresh_scope(scope)

  def runner_command_allowed(scope, item \\ nil)

  def runner_command_allowed(%Scope{kind: :runner, subject_id: id}, %{id: id, state: "paused"}) do
    {:error,
     {:rule,
      "Work Item #{id} is paused because its budget ran out. Its customer must raise its budget above its current spend before you can make changes."}}
  end

  def runner_command_allowed(%Scope{kind: :runner, subject_id: id}, %{id: id}), do: :ok

  def runner_command_allowed(%Scope{kind: :runner, subject_id: id} = scope, _target) do
    with {:ok, own_item} <- item(scope, id), do: runner_command_allowed(scope, own_item)
  end

  def runner_command_allowed(_scope, _item), do: :ok

  def orders(%Scope{kind: :runner} = scope) do
    readable = from item in items(scope), select: item.id
    from order in Order, where: order.root_item_id in subquery(readable)
  end

  def orders(%Scope{kind: :person}), do: Order

  def orders(%Scope{kind: :runtime}), do: from(order in Order, where: false)

  def items(%Scope{kind: :runner, subject_id: item_id}) do
    from item in Item, where: item.id == ^item_id
  end

  def items(%Scope{kind: :person}), do: Item

  def items(%Scope{kind: :runtime}), do: from(item in Item, where: false)

  def order(scope, id), do: fetch(order_lookup(scope), id)
  def item(scope, id), do: fetch(items(scope), id)

  def item_for(%Scope{kind: :runtime}, id, :runtime), do: fetch(Item, id)

  def item_for(%Scope{kind: :runner, subject_id: item_id} = scope, id, :own_or_child) do
    case Input.parse_id(id) do
      {:ok, ^item_id} -> item(scope, item_id)
      _ -> item_for(scope, id, :child)
    end
  end

  def item_for(%Scope{kind: :runner, subject_id: parent_id}, id, :child) when is_binary(id) do
    case fetch(from(item in Item, where: item.parent_id == ^parent_id), id) do
      {:ok, child} ->
        {:ok, child}

      {:error, :not_found} ->
        {:error,
         {:rule, "item_id must identify a Work Item you created from Work Item #{parent_id}."}}
    end
  end

  def item_for(%Scope{kind: :runner}, _id, :child), do: {:error, :not_found}

  def item_for(scope, id, _mode), do: item(scope, id)

  defp order_lookup(%Scope{kind: :runner} = scope) do
    readable = from item in items(scope), select: item.order_id
    from order in Order, where: order.id in subquery(readable)
  end

  defp order_lookup(scope), do: orders(scope)

  defp fetch(query, id) do
    case Input.parse_id(id) do
      {:ok, id} -> found(Repo.get(query, id))
      :error -> {:error, :not_found}
    end
  end

  def question(%Scope{kind: :runner, subject_id: item_id, station_id: station_id}, id)
      when is_binary(id) do
    query =
      from question in Question,
        join: item in Item,
        on: item.id == question.item_id,
        where:
          question.asked_to_kind == "station" and question.asked_to_id == ^station_id and
            question.asked_to_item_id == ^item_id and
            (item.id == ^item_id or item.parent_id == ^item_id),
        select: {question, item}

    with {:ok, id} <- Input.parse_id(id),
         {_, _} = result <- Repo.one(where(query, [question], question.id == ^id)) do
      {:ok, result}
    else
      _ ->
        {:error,
         {:rule,
          "question_id must identify a Question asked of you about Work Item #{item_id} or a Work Item you created."}}
    end
  end

  def question(%Scope{kind: :runner}, _id), do: {:error, :not_found}

  def question(scope, id) do
    with {:ok, question} <- fetch(Question, id),
         {:ok, item} <- item(scope, question.item_id) do
      {:ok, {question, item}}
    end
  end

  def person_writer(scope) do
    if Scope.member?(scope), do: :ok, else: {:error, :forbidden}
  end

  def supplier(%Scope{kind: :runner, subject_id: id, station_id: station_id}, %{
        id: id,
        station_id: station_id
      }),
      do: :ok

  def supplier(_, _), do: {:error, :forbidden}

  def runtime(%Scope{kind: :runtime}), do: :ok
  def runtime(_), do: {:error, :forbidden}

  def action_customer(
        %Scope{kind: :runner, subject_id: parent_id, station_id: station_id},
        %{parent_id: parent_id, customer_station_id: station_id}
      ),
      do: :ok

  def action_customer(scope, %{parent_id: nil}), do: person_writer(scope)

  def action_customer(_scope, _item), do: {:error, :forbidden}

  def retry(%Scope{kind: :person, role: :owner}, %{held_kind: kind}) when not is_nil(kind),
    do: :ok

  def retry(scope, item), do: action_customer(scope, item)

  defp found(nil), do: {:error, :not_found}
  defp found(value), do: {:ok, value}
end
