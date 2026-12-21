defmodule Matara.Work.UseCases.Asks do
  @moduledoc false

  import Ecto.Query

  alias Matara.Ids
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Policy
  alias Matara.Work.Queries
  alias Matara.Work.Text
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Params

  def ask_recipient_name(%Views.Ask{asked_to_kind: :station, asked_to_id: id} = ask) do
    names = UseCases.WorkOrders.station_names(ask.work_order_id)
    Map.get(names, id, "Station #{id}")
  end

  def ask_recipient_name(%Views.Ask{asked_to_id: id}), do: "User #{id}"

  def list_asks(scope, work_order_id, page) do
    with {:ok, %{id: id}} <-
           UseCases.WorkOrders.authorize_work_order(scope, :list_asks, work_order_id),
         {:ok, filters} <-
           Input.parse_input(
             page,
             [state: ~w(open answered closed), addressed_to: ["me"]],
             [:state, :addressed_to]
           ),
         {:ok, page} <-
           Views.Ask
           |> where([ask], ask.work_order_id == ^id)
           |> where_state(filters[:state])
           |> where_addressed(filters[:addressed_to], scope)
           |> preload([:text, :answer_text])
           |> Page.paginate(:id, page, &Views.Ask.derive/1, Ids.ask_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def list_addressed_open_asks(scope, work_order_id, page) do
    with {:ok, %{id: work_order_id}} <-
           UseCases.WorkOrders.authorize_work_order(
             scope,
             :list_addressed_open_asks,
             work_order_id
           ),
         {:ok, page} <-
           scope
           |> Queries.Asks.open_addressed()
           |> where([ask], ask.work_order_id == ^work_order_id)
           |> preload(:text)
           |> Page.paginate(:id, page, & &1, Ids.ask_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def post_ask(scope, work_item_id, attrs) do
    with {:ok, params} <- Params.ask(attrs),
         {:ok, item} <- Repo.fetch(Views.WorkItem, work_item_id),
         {:ok, ask_to} <- ask_to(scope, item) do
      {params, texts} =
        params
        |> Map.delete(:id)
        |> Map.merge(%{
          work_item_id: item.id,
          work_order_id: item.work_order_id,
          ask_id: params.id || Ids.new_ask_id(),
          ask_to: ask_to,
          asked_at: DateTime.utc_now()
        })
        |> Text.refer(item.work_order_id, [:text])

      UseCases.WorkOrders.append(item.work_order_id, &WorkOrder.ask(&1, params), texts, [])
    end
  end

  def fetch_ask(scope, ask_id) do
    with {:ok, ask} <- Repo.fetch(Views.Ask, ask_id),
         :ok <- Bodyguard.permit(Work, :fetch_ask, scope, ask),
         do: {:ok, ask |> Repo.preload([:text, :answer_text]) |> Views.Ask.derive()}
  end

  def answer_ask(scope, ask_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.answer_ask(attrs),
         {:ok, ask} <- Repo.fetch(Views.Ask, ask_id),
         :ok <- Bodyguard.permit(Work, :answer, scope, ask) do
      {params, texts} =
        params
        |> Map.merge(%{
          ask_id: ask.id,
          answered_by_user_id: UseCases.WorkItems.user_id(scope),
          answered_at: DateTime.utc_now()
        })
        |> Text.refer(ask.work_order_id, [:answer])

      UseCases.WorkOrders.append(
        ask.work_order_id,
        &WorkOrder.answer_ask(&1, params),
        texts,
        opts
      )
    end
  end

  defp where_state(query, nil), do: query
  defp where_state(query, state), do: where(query, [ask], ask.state == ^state)

  defp where_addressed(query, nil, _scope), do: query
  defp where_addressed(query, "me", scope), do: Queries.Asks.addressed(query, scope)

  defp ask_to(scope, item) do
    with :ok <- Bodyguard.permit(Work, :post_ask, scope, item) do
      {:ok, if(Policy.worker?(item, scope), do: :customer, else: :supplier)}
    end
  end
end
