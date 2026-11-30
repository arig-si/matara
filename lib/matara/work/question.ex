defmodule Matara.Work.Question do
  @moduledoc false
  use Matara.Schema
  import Ecto.Query

  alias Matara.Floors.Station
  alias Matara.Repo
  alias Matara.Work.{Access, Actions, Input, Item}

  @states ~w(open answered closed)
  @text {:nonempty_string, 20_000}

  schema "work_questions" do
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
           Input.parse(params, [state: @states, addressed_to: ["me"]], [:state, :addressed_to]) do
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
      join: item in ^Access.items(scope),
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

  defp readable_items(scope, _recipient), do: Access.items(scope)

  def ask(scope, order, item, attrs) do
    with {:ok, kind, id, recipient_item_id} <- recipient(scope, order, item),
         :ok <- Actions.require_open_state(item, "ask", scope.subject_id != item.id),
         {:ok, values} <-
           Input.parse(attrs, [text: @text, regarding_id: :id], [:regarding_id]),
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

  def answer(question, scope, attrs) do
    with true <- addressed_to?(question, scope) || {:error, :forbidden},
         :ok <- require_open(question),
         {:ok, %{answer: answer}} <- Input.parse(attrs, answer: @text) do
      question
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
    do: {:error, {:rule, "Question #{id} is #{state}. You can only answer an open Question."}}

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
      {"question_closed", [item],
       %{
         question_id: id,
         reason: reason,
         target_station_id: station_id,
         refresh_wanted: wait,
         wanted_item_id: asking_item_id,
         actor: :system
       }}
    end
  end

  def project(question) do
    asked_to = recipient(question)

    question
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
      answered_by: if(question.state == "answered", do: answered_by(question, asked_to))
    })
  end

  defp answered_by(%{answered_by_user_id: nil}, asked_to), do: asked_to
  defp answered_by(%{answered_by_user_id: id}, _asked_to), do: %{kind: "user", id: id}

  def recipient(question), do: %{kind: question.asked_to_kind, id: question.asked_to_id}

  def named_recipient(%{asked_to_kind: "station", asked_to_id: id} = question) do
    case Repo.get(Station, id) do
      %{name: name} -> Map.put(recipient(question), :name, name)
      nil -> recipient(question)
    end
  end

  def named_recipient(question), do: recipient(question)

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

  defp recipient(%{kind: :runner} = scope, _order, item) do
    with :ok <- Access.action_customer(scope, item) do
      {:ok, "station", item.station_id, item.id}
    end
  end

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

  def addressed_to?(%{asked_to_kind: _} = question, %{kind: kind} = scope)
      when kind in [:runner, :person] do
    Enum.all?(recipient_fields(scope), fn {key, value} -> Map.fetch!(question, key) == value end)
  end

  def addressed_to?(_question, _scope), do: false

  defp validate_forward(nil, _scope, _item), do: :ok

  defp validate_forward(id, scope, item) do
    if scope.subject_id == item.id and
         Repo.exists?(where(__MODULE__, ^([id: id, state: "open"] ++ recipient_fields(scope)))) do
      :ok
    else
      Input.invalid(
        :regarding_id,
        "must refer to an open Question addressed to you when asking your customer"
      )
    end
  end

  defp wait(nil), do: {:ok, false}
  defp wait(value) when is_boolean(value), do: {:ok, value}
  defp wait(_value), do: Input.invalid(:wait, "must be a boolean")
end
