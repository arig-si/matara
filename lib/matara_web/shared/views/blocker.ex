defmodule MataraWeb.Shared.Views.Blocker do
  @moduledoc """
  The wire shape of a Blocker, with a `blk_` id.
  """

  import MataraWeb.Shared.Views.Id
  import MataraWeb.Shared.Views.Loaded

  def show(blocker) do
    %{
      id: id(blocker.id),
      item_id: id(blocker.work_item_id),
      reason: blocker.reason,
      detail: blocker.detail,
      raised_by: blocker.raised_by,
      raised_at: blocker.raised_at,
      cleared_at: blocker.cleared_at
    }
  end

  def of_item(item), do: Enum.map(loaded(item.blockers) || [], &show/1)
end
