defmodule Matara.Work.Ask do
  @moduledoc false
  use Matara.Schema
  import Ecto.Query

  alias Matara.Revisions
  alias Matara.Repo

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
    case Repo.get(Revisions.stations(), id) do
      %{name: name} -> Map.put(recipient(ask), :name, name)
      nil -> recipient(ask)
    end
  end

  def named_recipient(ask), do: recipient(ask)

  def recipient_fields(%{kind: :runner, station_id: station_id, subject_id: item_id}),
    do: [asked_to_kind: "station", asked_to_id: station_id, asked_to_item_id: item_id]

  def recipient_fields(%{kind: :person, role: :owner}),
    do: [asked_to_kind: "user"]

  def recipient_fields(%{kind: :person, subject_id: id}),
    do: [asked_to_kind: "user", asked_to_id: id]

  def addressed_to?(%{asked_to: %{kind: kind, id: id}}, %{kind: :person} = scope) do
    addressed_to?(%{asked_to_kind: kind, asked_to_id: id}, scope)
  end

  def addressed_to?(%{asked_to_kind: _} = ask, %{kind: kind} = scope)
      when kind in [:runner, :person] do
    Enum.all?(recipient_fields(scope), fn {key, value} -> Map.fetch!(ask, key) == value end)
  end

  def addressed_to?(_ask, _scope), do: false
end
