defmodule Matara.Work.Queries.Events do
  import Ecto.Query
  import Matara.Repo, only: [one: 1]

  alias Matara.Work.Event

  @approval_revision_kinds ~w(approval_request_answered approval_request_closed)

  def approval_revision(item_id) do
    one(
      from event in Event,
        where: event.item_id == ^item_id and event.kind in ^@approval_revision_kinds,
        order_by: [desc: event.seq],
        limit: 1,
        select: event.seq
    ) || 0
  end

  def approval_diagnostic_tool(item_id, request_id) do
    one(
      from event in Event,
        where: event.item_id == ^item_id and event.kind == "approval_untranslatable",
        where: fragment("?->>'request_id'", event.detail) == ^request_id,
        select: fragment("?->>'tool_name'", event.detail)
    )
  end

  def latest_root_transition do
    from e in Event,
      where: e.item_id == parent_as(:root).id and not is_nil(e.to_state),
      where: is_nil(e.from_state) or e.from_state != e.to_state,
      order_by: [desc: e.seq],
      limit: 1,
      select: %{at: e.at, state: e.to_state}
  end

  def root_push_back_detail(order) do
    one(
      from event in Event,
        where:
          event.order_id == ^order.id and event.item_id == ^order.root_item_id and
            event.kind == "pushed_back",
        order_by: [desc: event.seq],
        limit: 1,
        select: event.detail
    )
  end
end
