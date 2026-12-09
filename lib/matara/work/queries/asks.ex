defmodule Matara.Work.Queries.Asks do
  @moduledoc """
  The reads of Asks, from `Matara.Work.Views.Ask`, and who an Ask waits on.

  A person lists the Asks of every Work Order. A runner lists the Asks its
  Work Item asked or was asked.

  An Ask to a user is addressed to that user and to every owner. An Ask to a
  Station is addressed to the runner of the Work Item it names in
  `asked_to_work_item_id`. `ask_addressed_to?/2` tells it for one Ask and
  `addressed/2` narrows a query of Asks to those addressed to a reader.
  """

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.{Input, Page, Repo, Revisions}
  alias Matara.Work.{Ids, Queries, Views}

  def ask_recipient_name(%Views.Ask{asked_to_kind: :station, asked_to_id: id}) do
    case Repo.get(Revisions.stations(), id) do
      %{name: name} -> name
      nil -> "Station #{id}"
    end
  end

  def ask_recipient_name(%Views.Ask{asked_to_id: id}), do: "User #{id}"

  def ask_addressed_to?(%{asked_to_kind: :station} = ask, %Scope{kind: :runner} = scope),
    do:
      scope.station_id == ask.asked_to_id and
        scope.subject_id == to_string(ask.asked_to_work_item_id)

  def ask_addressed_to?(%{asked_to_kind: :user}, %Scope{kind: :person, role: :owner}), do: true

  def ask_addressed_to?(%{asked_to_kind: :user} = ask, %Scope{kind: :person} = scope),
    do: scope.subject_id == ask.asked_to_id

  def ask_addressed_to?(_ask, _scope), do: false

  def addressed(query, %Scope{kind: :runner, station_id: station_id, subject_id: item_id})
      when is_binary(station_id) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        where(
          query,
          [ask],
          ask.asked_to_kind == :station and ask.asked_to_id == ^station_id and
            ask.asked_to_work_item_id == ^item_id
        )

      :error ->
        where(query, false)
    end
  end

  def addressed(query, %Scope{kind: :person, role: :owner}),
    do: where(query, [ask], ask.asked_to_kind == :user)

  def addressed(query, %Scope{kind: :person, subject_id: user_id}),
    do: where(query, [ask], ask.asked_to_kind == :user and ask.asked_to_id == ^user_id)

  def addressed(query, _scope), do: where(query, false)

  def open_addressed(scope),
    do: addressed(from(ask in Views.Ask, where: ask.state == :open), scope)

  def list_asks(scope, work_order_id, page) do
    with {:ok, id} <- Queries.WorkOrders.visible_work_order_id(scope, work_order_id),
         {:ok, filters} <-
           Input.parse_input(
             page,
             [state: ~w(open answered closed), addressed_to: ["me"]],
             [:state, :addressed_to]
           ),
         {:ok, page} <-
           scope
           |> listable()
           |> where([ask], ask.work_order_id == ^id)
           |> where_state(filters[:state])
           |> where_addressed(filters[:addressed_to], scope)
           |> preload([:text, :answer_text])
           |> Page.paginate(:id, page, & &1, Ids.ask_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def list_addressed_open_asks(scope, work_order_id, page) do
    with {:ok, work_order_id} <- Queries.WorkOrders.visible_work_order_id(scope, work_order_id),
         {:ok, page} <-
           scope
           |> open_addressed()
           |> where([ask], ask.work_order_id == ^work_order_id)
           |> preload(:text)
           |> Page.paginate(:id, page, & &1, Ids.ask_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def open_addressed_by_work_order(%Scope{kind: :person} = scope) do
    from ask in open_addressed(scope),
      group_by: ask.work_order_id,
      select: %{work_order_id: ask.work_order_id, count: count(), oldest_at: min(ask.asked_at)}
  end

  def open_addressed_by_work_order(_scope),
    do: from(ask in Views.Ask, where: false, select: %{work_order_id: ask.work_order_id})

  defp listable(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from ask in Views.Ask,
          where: ask.work_item_id == ^item_id or ask.asked_to_work_item_id == ^item_id

      :error ->
        from(ask in Views.Ask, where: false)
    end
  end

  defp listable(_scope), do: Views.Ask

  defp where_state(query, nil), do: query
  defp where_state(query, state), do: where(query, [ask], ask.state == ^state)

  defp where_addressed(query, nil, _scope), do: query
  defp where_addressed(query, "me", scope), do: addressed(query, scope)
end
