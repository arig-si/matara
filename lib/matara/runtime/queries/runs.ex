defmodule Matara.Runtime.Queries.Runs do
  @moduledoc false

  import Ecto.Query

  alias Matara.Runtime.Views.CurrentRun

  def unsettled_ids do
    from run in CurrentRun,
      where: is_nil(run.state) or fragment("?->>'value' != 'stopped'", run.state),
      select: run.id
  end

  def current_runs(work_item_ids), do: from(run in CurrentRun, where: run.id in ^work_item_ids)
end
