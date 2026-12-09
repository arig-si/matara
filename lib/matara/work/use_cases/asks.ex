defmodule Matara.Work.UseCases.Asks do
  @moduledoc """
  Asking about a Work Item and answering an Ask.

  The supplier of a Work Item may ask its customer, and the runner of its
  parent may ask its supplier; a member may not ask. Only the one an Ask is
  addressed to may answer it: the runner of that Work Item on that Station, or
  the person, where an owner answers for every person.
  """

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Work.{Ids, Queries, Text, Views, WorkOrder}
  alias Matara.Work.UseCases
  alias Matara.Work.WorkOrder.Params

  def post_ask(scope, work_item_id, attrs) do
    id = Ids.new_ask_id()
    with {:ok, _work_order} <- ask(scope, work_item_id, attrs, id), do: {:ok, read_ask(id)}
  end

  def post_answer(scope, ask_id, attrs) do
    with {:ok, _work_order} <- answer_ask(scope, ask_id, attrs),
         {:ok, id} <- Ids.parse_ask_id(ask_id),
         do: {:ok, read_ask(id)}
  end

  def answer_ask(scope, ask_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.answer_ask(attrs),
         {:ok, ask} <- find_ask(ask_id),
         :ok <- authorize(scope, :answer, ask) do
      {params, texts} =
        params
        |> Map.merge(%{ask_id: ask.id, answered_by_user_id: UseCases.WorkItems.user_id(scope)})
        |> Text.refer(ask.work_order_id, [:answer])

      UseCases.WorkOrders.append(
        ask.work_order_id,
        &WorkOrder.answer_ask(&1, params),
        texts,
        opts
      )
    end
  end

  defp ask(scope, work_item_id, attrs, ask_id) do
    with {:ok, params} <- Params.ask(attrs),
         {:ok, item, _revision} <- Queries.WorkItems.find_with_revision(scope, work_item_id),
         {:ok, ask_to} <- ask_to(scope, item) do
      {params, texts} =
        params
        |> Map.merge(%{
          work_item_id: item.id,
          work_order_id: item.work_order_id,
          ask_id: ask_id,
          ask_to: ask_to
        })
        |> Text.refer(item.work_order_id, [:text])

      UseCases.WorkOrders.append(item.work_order_id, &WorkOrder.ask(&1, params), texts, [])
    end
  end

  defp read_ask(id), do: Views.Ask |> Repo.get!(id) |> Repo.preload([:text, :answer_text])

  defp find_ask(ask_id) do
    with {:ok, id} <- Ids.parse_ask_id(ask_id),
         %Views.Ask{} = ask <- Repo.get(Views.Ask, id) do
      {:ok, ask}
    else
      _ -> {:error, :not_found}
    end
  end

  defp ask_to(scope, item) do
    cond do
      UseCases.WorkItems.supplier?(item, scope) ->
        {:ok, :customer}

      match?(%Scope{kind: :runner}, scope) and UseCases.WorkItems.customer?(item, scope) ->
        {:ok, :supplier}

      true ->
        forbidden(
          "Only the supplier of Work Item #{item.id} or the runner of its parent can ask about it."
        )
    end
  end

  defp authorize(scope, :answer, ask) do
    if Queries.Asks.ask_addressed_to?(ask, scope),
      do: :ok,
      else: forbidden("Ask #{ask.id} is not addressed to you.")
  end

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
