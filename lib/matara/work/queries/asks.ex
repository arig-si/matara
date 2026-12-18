defmodule Matara.Work.Queries.Asks do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Work.Queries
  alias Matara.Work.Views

  def ask_recipient_name(%Views.Ask{asked_to_kind: :station, asked_to_id: id} = ask) do
    names = Queries.WorkOrders.station_names(ask.work_order_id)
    Map.get(names, id, "Station #{id}")
  end

  def ask_recipient_name(%Views.Ask{asked_to_id: id}), do: "User #{id}"

  def addressed(query, %Scope{kind: :user, role: :owner}),
    do: where(query, [ask], ask.asked_to_kind == :user)

  def addressed(query, %Scope{kind: :user, subject_id: user_id}),
    do: where(query, [ask], ask.asked_to_kind == :user and ask.asked_to_id == ^user_id)

  def open_addressed(scope),
    do: addressed(from(ask in Views.Ask, where: ask.state == :open), scope)

  def open_addressed_by_work_order(%Scope{kind: :user} = scope) do
    from ask in open_addressed(scope),
      group_by: ask.work_order_id,
      select: %{work_order_id: ask.work_order_id, count: count()}
  end
end
