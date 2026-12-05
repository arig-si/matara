defmodule Matara.Work.UseCases.Asks do
  import Matara.Work.Ask, only: [project: 1]

  alias Matara.Page
  alias Matara.Work.{Access, Ask, Queries, Transaction}

  def list_asks(scope, order_id, page) do
    with {:ok, order} <- Queries.Orders.fetch_visible_order(scope, order_id),
         {:ok, query} <- Ask.filter(scope, order.id, page) do
      Page.paginate(query, :id, page, &project/1)
    end
  end

  def ask(scope, item_id, attrs) do
    Transaction.item(scope, item_id, "ask_asked", :own_or_child, fn scope, order, item ->
      with :ok <- Access.runner_command_allowed(scope, item),
           {:ok, ask} <- Ask.ask(scope, order, item, attrs) do
        data = %{
          ask_id: ask.id,
          text: ask.text,
          wait: ask.wait,
          refresh_wanted: ask.wait,
          wanted_item_id: ask.asking_item_id,
          target_item_id: ask.asked_to_item_id,
          asked_to: Ask.recipient(ask),
          regarding_id: ask.regarding_id
        }

        data =
          if ask.asked_to_kind == "station",
            do: Map.put(data, :target_station_id, ask.asked_to_id),
            else: data

        value = Map.put(project(ask), :asked_to, Ask.named_recipient(ask))
        {:ok, order, value, [item], data}
      end
    end)
  end

  def answer_ask(scope, ask_id, attrs) do
    Transaction.run(scope, "ask_answered", fn ->
      with {:ok, {_ask, item}} <- Queries.Asks.fetch_visible_ask(scope, ask_id),
           {:ok, order} <- Transaction.lock(item.order_id),
           {:ok, {ask, item}} <- Queries.Asks.fetch_visible_ask(scope, ask_id),
           :ok <- Access.runner_command_allowed(scope, item),
           {:ok, ask} <- Ask.answer(ask, scope, attrs) do
        data = %{
          answer: ask.answer,
          refresh_wanted: ask.wait,
          wanted_item_id: ask.asking_item_id,
          ask_id: ask.id,
          target_item_id: ask.asking_item_id,
          target_station_id: ask.asking_station_id
        }

        {:ok, order, project(ask), [item], data}
      end
    end)
  end
end
