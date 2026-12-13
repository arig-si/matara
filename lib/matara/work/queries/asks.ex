defmodule Matara.Work.Queries.Asks do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work.Views
  alias Matara.Work.Worker

  def ask_recipient_name(%Views.Ask{asked_to_kind: :station, asked_to_id: id}) do
    case Repo.get(Revisions.stations(), id) do
      %{name: name} -> name
      nil -> "Station #{id}"
    end
  end

  def ask_recipient_name(%Views.Ask{asked_to_id: id}), do: "User #{id}"

  def ask_addressed_to?(%{asked_to_kind: :user}, %Scope{kind: :user, role: :owner}), do: true

  def ask_addressed_to?(%{asked_to_kind: :user} = ask, %Scope{kind: :user} = scope),
    do: scope.subject_id == ask.asked_to_id

  def ask_addressed_to?(%{asked_to_kind: :user}, _scope), do: false

  def ask_addressed_to?(%{asked_to_kind: :station} = ask, scope),
    do: Worker.worker_of?(ask.asked_to_work_item_id, scope)

  def addressed(query, %Scope{kind: :user, role: :owner}),
    do: where(query, [ask], ask.asked_to_kind == :user)

  def addressed(query, %Scope{kind: :user, subject_id: user_id}),
    do: where(query, [ask], ask.asked_to_kind == :user and ask.asked_to_id == ^user_id)

  def open_addressed(scope),
    do: addressed(from(ask in Views.Ask, where: ask.state == :open), scope)

  def open_addressed_by_work_order(%Scope{kind: :user} = scope) do
    from ask in open_addressed(scope),
      group_by: ask.work_order_id,
      select: %{work_order_id: ask.work_order_id, count: count(), oldest_at: min(ask.asked_at)}
  end
end
