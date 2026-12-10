defmodule Matara.Work.UseCases.Asks do
  @moduledoc false

  import Ecto.Query

  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Ids
  alias Matara.Work.Policy
  alias Matara.Work.Queries
  alias Matara.Work.Text
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Params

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
           scope
           |> Queries.Asks.listable()
           |> where([ask], ask.work_order_id == ^id)
           |> where_state(filters[:state])
           |> where_addressed(filters[:addressed_to], scope)
           |> preload([:text, :answer_text])
           |> Page.paginate(:id, page, & &1, Ids.ask_id_format()) do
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
         :ok <- Bodyguard.permit(Work, :answer, scope, ask) do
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
         {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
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

  defp where_state(query, nil), do: query
  defp where_state(query, state), do: where(query, [ask], ask.state == ^state)

  defp where_addressed(query, nil, _scope), do: query
  defp where_addressed(query, "me", scope), do: Queries.Asks.addressed(query, scope)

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
    with :ok <- Bodyguard.permit(Work, :post_ask, scope, item) do
      {:ok, if(Policy.supplier?(item, scope), do: :customer, else: :supplier)}
    end
  end
end
