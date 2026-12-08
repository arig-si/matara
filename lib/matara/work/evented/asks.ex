defmodule Matara.Work.Evented.Asks do
  @moduledoc """
  Who an Ask waits on, read from `Matara.Work.Views.Ask`.

  An Ask to a user is addressed to that user and to every owner. An Ask to a
  Station is addressed to the runner of the Work Item it names in
  `asked_to_work_item_id`. `addressed_to?/2` tells it for one Ask and
  `addressed/2` narrows a query of Asks to those addressed to a reader.
  """

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.{Page, Repo, Revisions}
  alias Matara.Work.{Ids, Views}

  def recipient(%Views.Ask{asked_to_kind: :station} = ask),
    do: %{kind: :station, id: ask.asked_to_id, work_item_id: ask.asked_to_work_item_id}

  def recipient(%Views.Ask{} = ask), do: %{kind: ask.asked_to_kind, id: ask.asked_to_id}

  def recipient_name(%Views.Ask{asked_to_kind: :station, asked_to_id: id}) do
    case Repo.get(Revisions.stations(), id) do
      %{name: name} -> name
      nil -> "Station #{id}"
    end
  end

  def recipient_name(%Views.Ask{asked_to_id: id}), do: "User #{id}"

  def addressed_to?(%{asked_to_kind: :station} = ask, %Scope{kind: :runner} = scope),
    do:
      scope.station_id == ask.asked_to_id and
        scope.subject_id == to_string(ask.asked_to_work_item_id)

  def addressed_to?(%{asked_to_kind: :user}, %Scope{kind: :person, role: :owner}), do: true

  def addressed_to?(%{asked_to_kind: :user} = ask, %Scope{kind: :person} = scope),
    do: scope.subject_id == ask.asked_to_id

  def addressed_to?(_ask, _scope), do: false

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

  def get(scope, id) do
    with {:ok, id} <- Ids.parse_ask_id(id),
         %Views.Ask{} = ask <-
           scope
           |> readable()
           |> where([ask], ask.id == ^id)
           |> preload([:text, :answer_text])
           |> Repo.one() do
      {:ok, ask}
    else
      _ -> {:error, :not_found}
    end
  end

  defp readable(%Scope{kind: :person}), do: Views.Ask

  defp readable(%Scope{kind: :runner, subject_id: item_id} = scope) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from(ask in Views.Ask,
          join: item in Views.WorkItem,
          on: item.id == ask.work_item_id,
          where: item.id == ^item_id or item.parent_id == ^item_id
        )
        |> addressed(scope)

      :error ->
        from(ask in Views.Ask, where: false)
    end
  end

  defp readable(_scope), do: from(ask in Views.Ask, where: false)

  def open_addressed(scope),
    do: addressed(from(ask in Views.Ask, where: ask.state == :open), scope)

  def list_open_addressed(scope, work_order_id, page) do
    with {:ok, page} <-
           scope
           |> open_addressed()
           |> where([ask], ask.work_order_id == ^work_order_id)
           |> preload(:text)
           |> Page.paginate(:id, page, & &1, Ids.ask_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def open_addressed_counts(scope, work_order_id) do
    Repo.all(
      from ask in open_addressed(scope),
        join: item in Views.WorkItem,
        on: item.id == ask.work_item_id,
        where: ask.work_order_id == ^work_order_id,
        group_by: item.station_id,
        select: {item.station_id, count()}
    )
    |> Map.new()
  end

  def open_addressed_by_work_order(%Scope{kind: :person} = scope) do
    from ask in open_addressed(scope),
      group_by: ask.work_order_id,
      select: %{work_order_id: ask.work_order_id, count: count(), oldest_at: min(ask.asked_at)}
  end

  def open_addressed_by_work_order(_scope),
    do: from(ask in Views.Ask, where: false, select: %{work_order_id: ask.work_order_id})
end
