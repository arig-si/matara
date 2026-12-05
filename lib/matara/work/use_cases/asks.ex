defmodule Matara.Work.UseCases.Asks do
  import Ecto.Query, only: [where: 2]
  import Matara.Input, only: [parse_input: 2, parse_input: 3]
  import Matara.Work.Ask, only: [project: 1]
  import Matara.Work.Item, only: [is_customer: 2]

  alias Matara.{Input, Page, Repo}
  alias Matara.Work.{Access, Ask, Item, Queries, Transaction}

  @text {:nonempty_string, 20_000}

  def list_asks(scope, order_id, page) do
    with {:ok, order} <- Queries.Orders.fetch_visible_order(scope, order_id),
         {:ok, query} <- Queries.Asks.filter(scope, order.id, page) do
      Page.paginate(query, :id, page, &project/1)
    end
  end

  def ask(scope, item_id, attrs) do
    Transaction.item(scope, item_id, "ask_asked", :own_or_child, fn scope, order, item ->
      with :ok <- Access.runner_command_allowed(scope, item),
           {:ok, ask} <- insert_ask(scope, order, item, attrs) do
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
           {:ok, ask} <- answer(ask, scope, attrs) do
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

  defp insert_ask(scope, order, item, attrs) do
    with :ok <- authorize(scope, :ask, item),
         {:ok, kind, id, recipient_item_id} <- recipient(scope, order, item),
         :ok <- Item.require_open_state(item, "ask", scope.subject_id != item.id),
         {:ok, values} <-
           parse_input(attrs, [text: @text, regarding_id: :id], [:regarding_id]),
         {:ok, wait} <- wait(Map.get(attrs, "wait")),
         :ok <- validate_forward(values[:regarding_id], scope, item) do
      Repo.insert(%Ask{
        item_id: item.id,
        asking_station_id: scope.station_id,
        asking_item_id: scope.subject_id,
        asked_to_item_id: recipient_item_id,
        asked_to_kind: kind,
        asked_to_id: id,
        text: values.text,
        wait: wait,
        regarding_id: values[:regarding_id]
      })
    end
  end

  defp answer(ask, scope, attrs) do
    with :ok <- authorize(scope, :answer, ask),
         :ok <- require_open(ask),
         {:ok, %{answer: answer}} <- parse_input(attrs, answer: @text) do
      ask
      |> Ecto.Changeset.change(
        state: "answered",
        answer: answer,
        answered_by_user_id: if(scope.kind == :person, do: scope.subject_id),
        answered_at: DateTime.utc_now()
      )
      |> Repo.update()
    end
  end

  defp require_open(%{state: "open"}), do: :ok

  defp require_open(%{id: id, state: state}),
    do: {:error, {:rule, "Ask #{id} is #{state}. You can only answer an open Ask."}}

  defp recipient(
         %{kind: :runner, subject_id: item_id, station_id: station_id},
         order,
         %{id: item_id, station_id: station_id} = item
       ) do
    case item.customer_station_id do
      nil -> {:ok, "user", order.submitted_by_user_id, nil}
      customer_id -> {:ok, "station", customer_id, item.parent_id}
    end
  end

  defp recipient(%{kind: :runner} = scope, _order, item) when is_customer(scope, item),
    do: {:ok, "station", item.station_id, item.id}

  defp validate_forward(nil, _scope, _item), do: :ok

  defp validate_forward(id, scope, item) do
    if scope.subject_id == item.id and
         Repo.exists?(where(Ask, ^([id: id, state: "open"] ++ Ask.recipient_fields(scope)))) do
      :ok
    else
      Input.invalid_input(
        :regarding_id,
        "must refer to an open Ask addressed to you when asking your customer"
      )
    end
  end

  defp wait(nil), do: {:ok, false}
  defp wait(value) when is_boolean(value), do: {:ok, value}
  defp wait(_value), do: Input.invalid_input(:wait, "must be a boolean")

  defp authorize(
         %{kind: :runner, subject_id: item_id, station_id: station_id},
         :ask,
         %{id: item_id, station_id: station_id}
       ),
       do: :ok

  defp authorize(%{kind: :runner} = scope, :ask, item) when is_customer(scope, item), do: :ok

  defp authorize(scope, :answer, ask) do
    if Ask.addressed_to?(ask, scope), do: :ok, else: {:error, :forbidden}
  end

  defp authorize(_scope, _action, _subject), do: {:error, :forbidden}
end
