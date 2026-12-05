defmodule Matara.Work.Ask do
  @moduledoc false
  use Matara.Schema
  import Ecto.Query

  alias Matara.Revisions.Station
  alias Matara.Repo
  alias Matara.Input
  import Matara.Input, only: [parse_input: 2, parse_input: 3]
  import Matara.Work.Item, only: [is_customer: 2]
  alias Matara.Work.{Actions, Item, Queries}

  @states ~w(open answered closed)
  @text {:nonempty_string, 20_000}

  schema "work_asks" do
    field :item_id, :binary_id
    field :asking_station_id, :binary_id
    field :asking_item_id, :binary_id
    field :asked_to_item_id, :binary_id
    field :asked_to_kind, :string
    field :asked_to_id, :binary_id
    field :text, :string
    field :wait, :boolean, default: false
    field :regarding_id, :binary_id
    field :state, :string, default: "open"
    field :answer, :string
    field :answered_by_user_id, :binary_id
    field :answered_at, :utc_datetime_usec
  end

  def filter(scope, order_id, params) do
    with {:ok, values} <-
           parse_input(params, [state: @states, addressed_to: ["me"]], [:state, :addressed_to]) do
      filters = if values[:addressed_to], do: recipient_fields(scope), else: []
      filters = if state = values[:state], do: [state: state] ++ filters, else: filters
      items = readable_items(scope, values[:addressed_to])
      readable = from i in items, where: i.order_id == ^order_id, select: i.id
      {:ok, where(__MODULE__, [q], q.item_id in subquery(readable)) |> where(^filters)}
    end
  end

  def open_order_count(%{kind: :person} = scope) do
    from(order in subquery(open_orders(scope)), select: count(order.order_id, :distinct))
    |> Repo.one()
  end

  def open_order_count(_scope), do: 0

  def open_orders(%{kind: :person} = scope) do
    from(q in __MODULE__,
      join: item in ^Queries.Items.visible_items(scope),
      on: item.id == q.item_id,
      where: q.state == "open",
      where: ^recipient_fields(scope),
      select: %{order_id: item.order_id}
    )
  end

  def addressed_open_by_order(%{kind: :person} = scope) do
    from q in __MODULE__,
      join: item in ^readable_items(scope, "me"),
      on: item.id == q.item_id,
      where: q.state == "open",
      where: ^recipient_fields(scope),
      group_by: item.order_id,
      select: %{
        order_id: item.order_id,
        count: count(),
        oldest_at: type(min(fragment("uuid_extract_timestamp(?)", q.id)), :utc_datetime_usec)
      }
  end

  defp readable_items(%{kind: :runner, subject_id: id}, "me"),
    do: from(i in Item, where: i.id == ^id or i.parent_id == ^id)

  defp readable_items(scope, _recipient), do: Queries.Items.visible_items(scope)

  def ask(scope, order, item, attrs) do
    with {:ok, kind, id, recipient_item_id} <- recipient(scope, order, item),
         :ok <- Actions.require_open_state(item, "ask", scope.subject_id != item.id),
         {:ok, values} <-
           parse_input(attrs, [text: @text, regarding_id: :id], [:regarding_id]),
         {:ok, wait} <- wait(Map.get(attrs, "wait")),
         :ok <- validate_forward(values[:regarding_id], scope, item) do
      Repo.insert(%__MODULE__{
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

  def answer(ask, scope, attrs) do
    with true <- addressed_to?(ask, scope) || {:error, :forbidden},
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

  def waited_id(%{id: nil}), do: nil

  def waited_id(item) do
    Repo.one(
      from q in __MODULE__,
        where: q.asking_item_id == ^item.id and q.state == "open" and q.wait,
        order_by: q.id,
        limit: 1,
        select: q.id
    )
  end

  def close_open(item, reason) do
    query =
      from q in __MODULE__,
        where: q.item_id == ^item.id and q.state == "open",
        select: {q.id, q.asking_station_id, q.asking_item_id, q.wait}

    {_count, ids} = Repo.update_all(query, set: [state: "closed"])

    for {id, station_id, asking_item_id, wait} <- Enum.sort(ids) do
      {"ask_closed", [item],
       %{
         ask_id: id,
         reason: reason,
         target_station_id: station_id,
         refresh_wanted: wait,
         wanted_item_id: asking_item_id,
         actor: :system
       }}
    end
  end

  def project(ask) do
    asked_to = recipient(ask)

    ask
    |> Map.take([
      :id,
      :item_id,
      :asking_station_id,
      :text,
      :wait,
      :regarding_id,
      :state,
      :answer,
      :answered_at
    ])
    |> Map.merge(%{
      asked_to: asked_to,
      answered_by: if(ask.state == "answered", do: answered_by(ask, asked_to))
    })
  end

  defp answered_by(%{answered_by_user_id: nil}, asked_to), do: asked_to
  defp answered_by(%{answered_by_user_id: id}, _asked_to), do: %{kind: "user", id: id}

  def recipient(ask), do: %{kind: ask.asked_to_kind, id: ask.asked_to_id}

  def named_recipient(%{asked_to_kind: "station", asked_to_id: id} = ask) do
    case Repo.get(Station, id) do
      %{name: name} -> Map.put(recipient(ask), :name, name)
      nil -> recipient(ask)
    end
  end

  def named_recipient(ask), do: recipient(ask)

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

  defp recipient(_scope, _order, _item), do: {:error, :forbidden}

  defp recipient_fields(%{kind: :runner, station_id: station_id, subject_id: item_id}),
    do: [asked_to_kind: "station", asked_to_id: station_id, asked_to_item_id: item_id]

  defp recipient_fields(%{kind: :person, role: :owner}),
    do: [asked_to_kind: "user"]

  defp recipient_fields(%{kind: :person, subject_id: id}),
    do: [asked_to_kind: "user", asked_to_id: id]

  def addressed_to?(%{asked_to: %{kind: kind, id: id}}, %{kind: :person} = scope) do
    addressed_to?(%{asked_to_kind: kind, asked_to_id: id}, scope)
  end

  def addressed_to?(%{asked_to_kind: _} = ask, %{kind: kind} = scope)
      when kind in [:runner, :person] do
    Enum.all?(recipient_fields(scope), fn {key, value} -> Map.fetch!(ask, key) == value end)
  end

  def addressed_to?(_ask, _scope), do: false

  defp validate_forward(nil, _scope, _item), do: :ok

  defp validate_forward(id, scope, item) do
    if scope.subject_id == item.id and
         Repo.exists?(where(__MODULE__, ^([id: id, state: "open"] ++ recipient_fields(scope)))) do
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
end
