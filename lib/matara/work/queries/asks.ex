defmodule Matara.Work.Queries.Asks do
  @moduledoc false

  import Ecto.Query
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Access.Scope
  alias Matara.Work.Views

  def addressed(query, scope) when is_owner(scope),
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
